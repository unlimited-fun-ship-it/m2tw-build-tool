<#
.SYNOPSIS
  One-time OpenSSH Server bootstrap for the REX/M2EX build pipeline.

.DESCRIPTION
  Run this once, elevated, from the REX_BOOTSTRAP ISO inside the Windows VM.
  It installs/enables OpenSSH Server, installs the pipeline public key for the
  Administrators group, opens TCP 22 in the firewall, starts sshd, copies the
  hardening script to C:\ProgramData\m2tw-ci\bin, and writes a status report.

  It deliberately leaves interactive authentication enabled until the Linux
  host has verified key-only SSH. harden-ssh.ps1 disables interactive
  authentication afterwards.

  No account data is read, written, or transmitted by this script.
#>
[CmdletBinding()]
param(
    [string]$SourceDir = $PSScriptRoot,
    [string]$BootstrapRoot = 'C:\ProgramData\m2tw-ci',
    [string]$ReportCopyDir = 'D:\m2tw-ci\bootstrap',
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'

$script:BinDir = Join-Path $BootstrapRoot 'bin'
$script:ReportPath = Join-Path $BootstrapRoot 'bootstrap-report.json'
$script:LogPath = Join-Path $BootstrapRoot 'bootstrap.log'
$script:Report = [ordered]@{}
$script:SshdExe = $null
$script:Pause = -not $NoPause

function Write-Log {
    param([string]$Message)
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $line = "[$stamp] $Message"
    Write-Host $line
    try {
        if (-not (Test-Path -LiteralPath $BootstrapRoot)) {
            New-Item -ItemType Directory -Path $BootstrapRoot -Force | Out-Null
        }
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8
    } catch { }
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Start-ElevatedSelf {
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'))
    if ($NoPause) { $arguments += '-NoPause' }
    Write-Host 'Administrator rights are required; requesting elevation (UAC)...'
    try {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $arguments -ErrorAction Stop
    } catch {
        Write-Host "Could not elevate: $($_.Exception.Message)"
        Write-Host 'Right-click RUN-BOOTSTRAP-AS-ADMIN.cmd and choose "Run as administrator".'
        exit 1
    }
    exit 0
}

function Find-SshdExe {
    $candidates = @(
        (Join-Path $env:SystemRoot 'System32\OpenSSH\sshd.exe'),
        (Join-Path $env:ProgramFiles 'OpenSSH\sshd.exe'),
        (Join-Path $env:ProgramFiles 'OpenSSH-Win64\sshd.exe'),
        'C:\Program Files\OpenSSH\sshd.exe',
        'C:\Program Files\OpenSSH-Win64\sshd.exe'
    )
    foreach ($path in $candidates) {
        if ($path -and (Test-Path -LiteralPath $path)) { return $path }
    }
    $command = Get-Command sshd.exe -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }

    # Last resort: ask the registered service where its binary lives.
    $service = Get-CimInstance Win32_Service -Filter "Name='sshd'" -ErrorAction SilentlyContinue
    if ($service -and $service.PathName) {
        $exe = $service.PathName.Trim()
        if ($exe.StartsWith('"')) {
            $end = $exe.IndexOf('"', 1)
            if ($end -gt 1) { $exe = $exe.Substring(1, $end - 1) }
        } else {
            $exe = ($exe -split ' ')[0]
        }
        if ($exe -and (Test-Path -LiteralPath $exe)) { return $exe }
    }
    return $null
}

function Resolve-SourceDir {
    param([string]$Requested)
    $candidates = @()
    if ($Requested) { $candidates += $Requested }
    if ($PSScriptRoot) { $candidates += $PSScriptRoot }
    try {
        Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=5' -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.DeviceID) { $candidates += ($_.DeviceID + '\') }
        }
    } catch { }
    foreach ($candidate in $candidates) {
        if (-not $candidate) { continue }
        if (Test-Path -LiteralPath (Join-Path $candidate 'authorized_keys')) { return $candidate }
    }
    throw "Could not locate the bootstrap media (authorized_keys not found). Tried: $($candidates -join ', ')"
}

function Install-OpenSshFallbackZip {
    $zip = Join-Path $SourceDir 'OpenSSH-Win64.zip'
    if (-not (Test-Path -LiteralPath $zip)) { return $false }
    Write-Log "Bundled OpenSSH package found: $zip"
    $extractRoot = Join-Path $env:ProgramFiles 'OpenSSH-Win64'
    if (-not (Test-Path -LiteralPath $extractRoot)) {
        New-Item -ItemType Directory -Path $extractRoot -Force | Out-Null
    }
    Expand-Archive -LiteralPath $zip -DestinationPath $env:ProgramFiles -Force
    $installScript = Get-ChildItem -Path $extractRoot -Filter 'Install-sshd.ps1' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $installScript) { return $false }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installScript.FullName
    return $true
}

function Ensure-OpenSshServer {
    $existing = Find-SshdExe
    if ($existing) {
        Write-Log "OpenSSH Server binary already present: $existing"
        return $existing
    }

    $zip = Join-Path $SourceDir 'OpenSSH-Win64.zip'
    $capabilityError = $null

    # Prefer the bundled package when present. Windows Update can stall for a
    # very long time on some guests, while the bundled package is deterministic.
    if (Test-Path -LiteralPath $zip) {
        Write-Log 'Bundled OpenSSH-Win64.zip present; installing from the bootstrap media...'
        if (Install-OpenSshFallbackZip) {
            $existing = Find-SshdExe
            if ($existing) {
                Write-Log "OpenSSH Server installed from bundled package: $existing"
                return $existing
            }
        }
        Write-Log 'Bundled package did not produce sshd.exe; trying the Windows optional feature...'
    }

    Write-Log 'Installing the Windows optional feature OpenSSH.Server...'
    try {
        $result = Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' -ErrorAction Stop
        Write-Log "Add-WindowsCapability result (restart needed: $($result.RestartNeeded))"
    } catch {
        $capabilityError = $_.Exception.Message
        Write-Log "Optional feature installation failed: $capabilityError"
    }

    $existing = Find-SshdExe
    if ($existing) { return $existing }

    if (-not (Test-Path -LiteralPath $zip)) {
        Write-Log 'Trying the bundled OpenSSH-Win64.zip fallback...'
        if (Install-OpenSshFallbackZip) {
            $existing = Find-SshdExe
            if ($existing) { return $existing }
        }
    }

    if ($capabilityError) {
        throw "OpenSSH Server could not be installed. In-box error: $capabilityError"
    }
    throw 'OpenSSH Server could not be installed and no bundled fallback is present.'
}

function Ensure-SshdService {
    param([string]$SshdExe)
    $service = Get-Service -Name sshd -ErrorAction SilentlyContinue
    if (-not $service) {
        if (-not $SshdExe) { $SshdExe = Find-SshdExe }
        if (-not $SshdExe) { throw 'sshd service is missing and sshd.exe could not be located' }
        $installScript = Join-Path (Split-Path -Parent $SshdExe) 'Install-sshd.ps1'
        if (Test-Path -LiteralPath $installScript) {
            Write-Log "Registering sshd via $installScript"
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installScript
        } else {
            Write-Log 'Registering sshd service directly'
            $binary = '"' + $SshdExe + '" -D'
            New-Service -Name 'sshd' -BinaryPathName $binary -StartupType Automatic -DisplayName 'OpenSSH SSH Server' | Out-Null
        }
    }
    Set-Service -Name sshd -StartupType Automatic
    Start-Service -Name sshd
    $service = Get-Service -Name sshd
    if ($service.Status -ne 'Running') { throw "sshd service is $($service.Status), expected Running" }
    Write-Log 'sshd service running (startup: Automatic)'
}

function Ensure-AuthorizedKey {
    $pubSource = Join-Path $SourceDir 'authorized_keys'
    if (-not (Test-Path -LiteralPath $pubSource)) {
        throw "Bootstrap media is missing authorized_keys (expected $pubSource)"
    }
    $keyLine = (Get-Content -LiteralPath $pubSource -Raw).Trim()
    if ([string]::IsNullOrWhiteSpace($keyLine)) { throw 'authorized_keys is empty' }

    $sshDir = Join-Path $env:ProgramData 'ssh'
    if (-not (Test-Path -LiteralPath $sshDir)) {
        New-Item -ItemType Directory -Path $sshDir -Force | Out-Null
    }
    $authKeys = Join-Path $sshDir 'administrators_authorized_keys'
    if (-not (Test-Path -LiteralPath $authKeys)) {
        New-Item -ItemType File -Path $authKeys -Force | Out-Null
    }
    $existing = Get-Content -LiteralPath $authKeys -ErrorAction SilentlyContinue
    if (-not ($existing -contains $keyLine)) {
        Add-Content -LiteralPath $authKeys -Value $keyLine -Encoding ASCII
        Write-Log 'Pipeline public key added to administrators_authorized_keys'
    } else {
        Write-Log 'Pipeline public key already present in administrators_authorized_keys'
    }

    # Windows sshd refuses administrator keys unless the file is writable only by
    # Administrators and SYSTEM.
    & icacls.exe $authKeys /inheritance:r | Out-Null
    & icacls.exe $authKeys /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' | Out-Null
    & icacls.exe $authKeys /setowner '*S-1-5-32-544' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls failed on $authKeys" }
    Write-Log 'administrators_authorized_keys ACL restricted to Administrators + SYSTEM'

    $configPath = Join-Path $sshDir 'sshd_config'
    if (-not (Test-Path -LiteralPath $configPath)) {
        New-Item -ItemType File -Path $configPath -Force | Out-Null
    }
    $config = Get-Content -LiteralPath $configPath -Raw
    if ($config -notmatch '(?im)^\s*Match\s+Group\s+administrators\s*$') {
        Add-Content -LiteralPath $configPath -Value "`r`nMatch Group administrators`r`n       AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`r`n" -Encoding ASCII
        Write-Log 'Added the administrators Match block to sshd_config'
    }
    if ($config -notmatch '(?im)^\s*Subsystem\s+sftp\b') {
        Add-Content -LiteralPath $configPath -Value "`r`nSubsystem sftp sftp-server.exe`r`n" -Encoding ASCII
        Write-Log 'Added the sftp subsystem to sshd_config'
    }
}

function Ensure-FirewallRule {
    $ruleName = 'REX-M2EX-OpenSSH-Server-TCP22'
    $rule = Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue
    if (-not $rule) {
        New-NetFirewallRule -Name $ruleName -DisplayName 'REX/M2EX OpenSSH Server (TCP 22)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 -Profile Any | Out-Null
        Write-Log "Firewall rule created: $ruleName"
    } else {
        Enable-NetFirewallRule -Name $ruleName | Out-Null
        Write-Log "Firewall rule already present: $ruleName"
    }
}

function Copy-BootstrapScripts {
    if (-not (Test-Path -LiteralPath $script:BinDir)) {
        New-Item -ItemType Directory -Path $script:BinDir -Force | Out-Null
    }
    $files = @('bootstrap-ssh.ps1', 'harden-ssh.ps1', 'RUN-BOOTSTRAP-AS-ADMIN.cmd', 'README.txt')
    foreach ($name in $files) {
        $src = Join-Path $SourceDir $name
        if (Test-Path -LiteralPath $src) {
            $dest = Join-Path $script:BinDir $name
            Copy-Item -LiteralPath $src -Destination $dest -Force
            try { (Get-Item -LiteralPath $dest).IsReadOnly = $false } catch { }
        }
    }
    Write-Log "Bootstrap scripts copied to $script:BinDir"
}

function Get-HostKeyFingerprints {
    $sshDir = Join-Path $env:ProgramData 'ssh'
    $keygen = $null
    if ($script:SshdExe) {
        $sshdDir = Split-Path -Parent $script:SshdExe
        if ($sshdDir) { $keygen = Join-Path $sshdDir 'ssh-keygen.exe' }
    }
    if (-not $keygen -or -not (Test-Path -LiteralPath $keygen)) {
        $command = Get-Command ssh-keygen.exe -ErrorAction SilentlyContinue
        if ($command) { $keygen = $command.Source } else { $keygen = 'ssh-keygen.exe' }
    }
    $fingerprints = @()
    Get-ChildItem -LiteralPath $sshDir -Filter 'ssh_host_*_key.pub' -ErrorAction SilentlyContinue | ForEach-Object {
        $line = & $keygen -lf $_.FullName 2>$null
        if ($line) { $fingerprints += ($line | Out-String).Trim() }
    }
    return $fingerprints
}

function Write-Report {
    param([string]$Status, [string]$ErrorText)
    $script:Report = [ordered]@{
        schema = 1
        created_utc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        status = $Status
        error = $ErrorText
        hostname = $env:COMPUTERNAME
        username = $env:USERNAME
        is_admin = (Test-IsAdmin)
        sshd_path = $script:SshdExe
        sshd_version = ''
        ssh_port = 22
        host_key_fingerprints = @()
        scripts_dir = $script:BinDir
        report_path = $script:ReportPath
        bootstrap_media = $SourceDir
    }
    if ($script:SshdExe -and (Test-Path -LiteralPath $script:SshdExe)) {
        $versionText = 'unknown'
        try {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $script:SshdExe
            $psi.Arguments = '-V'
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $proc = [System.Diagnostics.Process]::Start($psi)
            $proc.WaitForExit()
            $versionText = (($proc.StandardOutput.ReadToEnd() + $proc.StandardError.ReadToEnd()).Trim())
        } catch { $versionText = 'unknown' }
        $script:Report.sshd_version = $versionText
        $script:Report.host_key_fingerprints = @(Get-HostKeyFingerprints)
    }
    $json = $script:Report | ConvertTo-Json -Depth 6
    Set-Content -LiteralPath $script:ReportPath -Value $json -Encoding UTF8
    if (Test-Path -LiteralPath 'D:\') {
        try {
            if (-not (Test-Path -LiteralPath $ReportCopyDir)) {
                New-Item -ItemType Directory -Path $ReportCopyDir -Force | Out-Null
            }
            Copy-Item -LiteralPath $script:ReportPath -Destination (Join-Path $ReportCopyDir 'bootstrap-report.json') -Force
            Copy-Item -LiteralPath $script:LogPath -Destination (Join-Path $ReportCopyDir 'bootstrap.log') -Force -ErrorAction SilentlyContinue
        } catch { }
    }
}

function Pause-IfInteractive {
    if ($script:Pause) {
        Write-Host ''
        Read-Host 'Press Enter to close this window' | Out-Null
    }
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
try {
    if (-not (Test-IsAdmin)) {
        Write-Host 'This bootstrap needs administrator rights.'
        Start-ElevatedSelf
    }

    if (-not (Test-Path -LiteralPath $BootstrapRoot)) {
        New-Item -ItemType Directory -Path $BootstrapRoot -Force | Out-Null
    }
    $SourceDir = Resolve-SourceDir -Requested $SourceDir
    Write-Log '=== REX/M2EX OpenSSH bootstrap starting ==='
    Write-Log "Media: $SourceDir (PSScriptRoot: $PSScriptRoot)"
    Write-Log "Host: $env:COMPUTERNAME  User: $env:USERNAME"

    $script:SshdExe = Ensure-OpenSshServer
    if (-not $script:SshdExe) { $script:SshdExe = Find-SshdExe }
    Ensure-SshdService -SshdExe $script:SshdExe
    if (-not $script:SshdExe) { $script:SshdExe = Find-SshdExe }
    if (-not $script:SshdExe) { Write-Log 'Warning: sshd.exe path could not be resolved; continuing with the service' }
    Ensure-AuthorizedKey
    Ensure-FirewallRule
    Copy-BootstrapScripts

    Restart-Service -Name sshd -Force
    Start-Sleep -Seconds 2
    if ((Get-Service -Name sshd).Status -ne 'Running') { throw 'sshd did not restart' }

    Write-Report -Status 'ready' -ErrorText $null

    $fingerprints = @(Get-HostKeyFingerprints)
    Write-Host ''
    Write-Host '======================================================'
    Write-Host ' SSH READY'
    Write-Host " Host: $env:COMPUTERNAME    User: $env:USERNAME"
    Write-Host " sshd: $script:SshdExe"
    Write-Host ' Host key fingerprints:'
    if ($fingerprints.Count -eq 0) {
        Write-Host '   (none found yet; check C:\ProgramData\ssh)'
    } else {
        foreach ($line in $fingerprints) { Write-Host "   $line" }
    }
    Write-Host ''
    Write-Host " Report: $script:ReportPath"
    Write-Host ' Leave this window open. The Linux host will verify key-only'
    Write-Host ' access next and then disable interactive authentication.'
    Write-Host '======================================================'
    Write-Host ''
    Pause-IfInteractive
    exit 0
} catch {
    $message = $_.Exception.Message
    Write-Log "FAILED: $message"
    if ($_.ScriptStackTrace) { Write-Log "Stack: $($_.ScriptStackTrace)" }
    try { Write-Report -Status 'failed' -ErrorText $message } catch { }
    Write-Host ''
    Write-Host '======================================================'
    Write-Host ' BOOTSTRAP FAILED'
    Write-Host " $message"
    Write-Host ''
    Write-Host " Log: $script:LogPath"
    Write-Host ' Copy the text above to the Linux host so it can be fixed.'
    Write-Host '======================================================'
    Write-Host ''
    Pause-IfInteractive
    exit 1
}
