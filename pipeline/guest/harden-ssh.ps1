<#
.SYNOPSIS
  Harden the REX/M2EX guest OpenSSH Server after key-only access is verified.

.DESCRIPTION
  Run this over the newly established key-based SSH connection, elevated.
  It backs up sshd_config, enforces key-only authentication, restricts allowed
  users, validates the configuration, and restarts sshd.

  The script writes C:\ProgramData\m2tw-ci\harden-report.json before restarting
  the service (the SSH session will normally drop during the restart; the Linux
  host reconnects and verifies the effective configuration afterwards).

  It must only be run after sshd has accepted the pipeline key. On any failure
  before restart it restores the backup and restarts sshd with the old config.
#>
[CmdletBinding()]
param(
    [string]$User = $env:USERNAME,
    [switch]$NoRestart
)

$ErrorActionPreference = 'Stop'

$script:BootstrapRoot = 'C:\ProgramData\m2tw-ci'
$script:ReportPath = Join-Path $script:BootstrapRoot 'harden-report.json'
$script:ConfigPath = Join-Path $env:ProgramData 'ssh\sshd_config'
$script:BackupPath = $null
$script:SshdExe = $null

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Find-SshdExe {
    $candidates = @(
        (Join-Path $env:SystemRoot 'System32\OpenSSH\sshd.exe'),
        (Join-Path $env:ProgramFiles 'OpenSSH\sshd.exe'),
        (Join-Path $env:ProgramFiles 'OpenSSH-Win64\sshd.exe')
    )
    foreach ($path in $candidates) {
        if (Test-Path -LiteralPath $path) { return $path }
    }
    $command = Get-Command sshd.exe -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    return $null
}

function Write-HardenReport {
    param(
        [string]$Status,
        [string]$ErrorText,
        [string[]]$EffectiveSettings
    )
    if (-not (Test-Path -LiteralPath $script:BootstrapRoot)) {
        New-Item -ItemType Directory -Path $script:BootstrapRoot -Force | Out-Null
    }
    $report = [ordered]@{
        schema = 1
        created_utc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        status = $Status
        error = $ErrorText
        user = $User
        sshd_path = $script:SshdExe
        config_path = $script:ConfigPath
        backup_path = $script:BackupPath
        effective_settings = $EffectiveSettings
    }
    ($report | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $script:ReportPath -Encoding UTF8
}

function Restore-Backup {
    param([string]$Reason)
    if ($script:BackupPath -and (Test-Path -LiteralPath $script:BackupPath)) {
        Copy-Item -LiteralPath $script:BackupPath -Destination $script:ConfigPath -Force
        Write-Host "Restored sshd_config backup after failure: $Reason"
        try { Restart-Service -Name sshd -Force -ErrorAction Stop } catch { }
    }
}

try {
    if (-not (Test-IsAdmin)) {
        throw 'harden-ssh.ps1 must run elevated (over SSH as an administrator).'
    }
    if (-not (Test-Path -LiteralPath $script:ConfigPath)) {
        throw "sshd_config not found: $($script:ConfigPath)"
    }
    if ([string]::IsNullOrWhiteSpace($User)) {
        throw 'Could not determine the SSH user for AllowUsers.'
    }

    $script:BackupPath = $script:ConfigPath + '.bak-' + (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss')
    Copy-Item -LiteralPath $script:ConfigPath -Destination $script:BackupPath -Force
    Write-Host "Backup: $($script:BackupPath)"

    $lines = @(Get-Content -LiteralPath $script:ConfigPath)
    $firstMatch = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*Match\s+') {
            $firstMatch = $i
            break
        }
    }
    if ($firstMatch -eq 0) {
        $globalPart = @()
    } elseif ($firstMatch -gt 0) {
        $globalPart = $lines[0..($firstMatch - 1)]
    } else {
        $globalPart = $lines
    }
    if ($firstMatch -ge 0) {
        $matchPart = $lines[$firstMatch..($lines.Count - 1)]
    } else {
        $matchPart = @()
    }

    $managedPattern = '^\s*(PasswordAuthentication|PubkeyAuthentication|PermitEmptyPasswords|KbdInteractiveAuthentication|AllowUsers)\b'
    $filtered = @($globalPart | Where-Object { $_ -notmatch $managedPattern })

    $managed = [ordered]@{
        'PubkeyAuthentication'         = 'yes'
        'PasswordAuthentication'       = 'no'
        'PermitEmptyPasswords'         = 'no'
        'KbdInteractiveAuthentication' = 'no'
        'AllowUsers'                   = $User
    }

    $newLines = @()
    $newLines += '# Hardened by the REX/M2EX pipeline on ' + (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $newLines += $filtered
    $newLines += ''
    foreach ($key in $managed.Keys) {
        $newLines += ("{0} {1}" -f $key, $managed[$key])
    }
    $newLines += ''
    $newLines += $matchPart

    Set-Content -LiteralPath $script:ConfigPath -Value $newLines -Encoding ASCII

    $script:SshdExe = Find-SshdExe
    if (-not $script:SshdExe) { throw 'sshd.exe not found' }

    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $testOutput = ''
    $testExit = 1
    $effective = @()
    try {
        $testOutput = & $script:SshdExe -t 2>&1
        $testExit = $LASTEXITCODE
        if ($testExit -eq 0) {
            $effective = @(& $script:SshdExe -T 2>$null |
                Select-String -Pattern '^(passwordauthentication|pubkeyauthentication|permitemptypasswords|kbdinteractiveauthentication|allowusers)\b' |
                ForEach-Object { $_.Line.Trim() })
        }
    } finally {
        $ErrorActionPreference = $previousEap
    }
    if ($testExit -ne 0) {
        Restore-Backup 'sshd_config validation failed'
        throw ('sshd -t failed: ' + (($testOutput | Out-String).Trim()))
    }
    Write-Host 'sshd -t: configuration valid'


    if ($NoRestart) {
        Write-HardenReport -Status 'validated-no-restart' -ErrorText $null -EffectiveSettings $effective
        Write-Host 'HARDEN VALIDATED (no restart requested)'
        foreach ($line in $effective) { Write-Host "  $line" }
        exit 0
    }

    Write-HardenReport -Status 'restarting' -ErrorText $null -EffectiveSettings $effective
    Write-Host 'HARDEN VALIDATED - restarting sshd (this SSH session will drop)...'
    Set-Service -Name sshd -StartupType Automatic
    Restart-Service -Name sshd -Force
    Start-Sleep -Seconds 2
    if ((Get-Service -Name sshd).Status -ne 'Running') {
        Restore-Backup 'sshd did not stay running'
        throw 'sshd is not running after restart'
    }
    Write-HardenReport -Status 'hardened' -ErrorText $null -EffectiveSettings $effective
    Write-Host 'HARDEN READY'
    foreach ($line in $effective) { Write-Host "  $line" }
    exit 0
} catch {
    $message = $_.Exception.Message
    Write-Host "HARDEN FAILED: $message" -ForegroundColor Red
    try { Write-HardenReport -Status 'failed' -ErrorText $message -EffectiveSettings @() } catch { }
    Restore-Backup $message
    exit 1
}
