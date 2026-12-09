<#
.SYNOPSIS
  Provision a fresh Windows x64 machine and build REX/M2EX from a source zip or folder.

.DESCRIPTION
  This is the "fresh machine" entry point for the REX/M2EX pipeline. It:
    1. verifies it is running elevated on 64-bit Windows;
    2. installs missing build prerequisites from official/public sources:
         Git for Windows, Python 3, 7-Zip, NuGet, Visual Studio 2026
         (C++ desktop workload, x64 toolset, Windows SDK 10.0.26100.0) and,
         only when requested, the optional GitHub Desktop;
       -VsProfile selects the Visual Studio 2026 profile:
         'minimal' (default; build-only, today's behaviour) or 'readme'
         (Insiders channel + the workload/component list that the m2tw
         repository README step 3 asks for - an attempt to mirror upstream,
         which may change). An existing Visual Studio 2026 installation is
         only modified when -ModifyExistingVs is passed;
    3. stages an m2tw source zip or folder into the repo path and validates it;
    4. creates a deterministic synthetic git commit when the source has no .git;
    5. bootstraps vcpkg and restores NuGet packages;
    6. invokes the existing build.ps1 to compile and package REX/M2EX.

  Defaults match the REX pipeline (F:\m2tw, F:\m2tw-ci, F:\tools). Everything is
  configurable so the script also works on a machine that only has C:.

  This script is intended to be run from an elevated PowerShell prompt. The
  companion INSTALL-AND-BUILD.cmd can self-elevate and pass the same arguments.

.PARAMETER SourceZip
  Path to m2tw-2022.zip (or any zip containing romans.sln + medieval2.sln).

.PARAMETER SourceDir
  Path to an extracted source folder containing romans.sln + medieval2.sln.

.PARAMETER ReuseExistingRepo
  Use an existing repo at -RepoPath instead of staging a source archive/folder.

.PARAMETER RepoPath
  Target source/build tree. Default F:\m2tw.

.PARAMETER PipelineRoot
  Work/log/state/outbox root. Default F:\m2tw-ci.

.PARAMETER ToolsDir
  Directory for nuget.exe. Default F:\tools.

.PARAMETER Config
  Fast, Debug, Release (default), Bench, or Retail. Forwarded to build.ps1.
  Fast and Bench are development configurations; upstream build.py cannot select
  them, so the tool's native zip packager is used for their packages.

.PARAMETER Target
  all (default), romans, medieval2, rex, m2ex, rtw, or m2.

.PARAMETER RunId
  Identifier for logs/outbox. Default provision-<UTC timestamp>.

.PARAMETER Commit
  Optional expected git commit. When omitted the HEAD after staging is used.

.PARAMETER PackageMode
  Auto (default), BuildPy, or Native. Forwarded to build.ps1.

.PARAMETER VsChannel
  Stable (default) or Insiders. Selects the Visual Studio 2026 channel for a
  fresh install with the 'minimal' profile. The 'readme' profile always uses
  the Insiders channel (the m2tw README asks for it).

.PARAMETER VsProfile
  Visual Studio 2026 profile: 'minimal' (default; build-only: C++ desktop
  workload, x64 toolset, Windows SDK 10.0.26100.0 and ATL/MFC) or 'readme'
  (Insiders channel plus the full workload/component list that the m2tw
  repository README step 3 asks for). 'readme' is an attempt to mirror the
  upstream README; the list can drift when upstream changes. Existing installs
  are only modified with -ModifyExistingVs.

.PARAMETER ModifyExistingVs
  Allow modifying an existing Visual Studio 2026 installation instead of only
  installing a new one: switch the channel to Insiders when the 'readme'
  profile needs it and add missing profile components. Without this switch an
  existing installation is never modified; the run warns and continues when the
  build requirements are already met and fails with a clear error when they are
  not.

.PARAMETER InstallOptionalTools
  Optional tools to install after the required prerequisites. The only accepted
  value is 'github_desktop' (an optional GUI for cloning/browsing the private
  repository; not needed for a build). Default: install no optional tools.
  Failing optional installs never fail the prerequisite run; they are recorded
  with ok=false.

.PARAMETER VsInstallerPath
  Local VS bootstrapper already downloaded. Overrides the channel/profile
  installer download (the bootstrapper still installs -VsProfile's components).

.PARAMETER BuildScriptPath
  Path to build.ps1. Defaults to build.ps1 next to this script or in PipelineRoot\bin.

.PARAMETER CheckOnly
  Do not install/copy/build. Check required tools, source path, and builder; report.

.PARAMETER PreflightOnly
  Install/stage dependencies, then run build.ps1 -PreflightOnly only.

.PARAMETER PrerequisitesOnly
  Install/verify only the build prerequisites (Git, Python, 7-Zip, NuGet,
  Visual Studio 2026 + Windows SDK, plus any -InstallOptionalTools) and exit 0.
  No source path is required and nothing is staged, copied or built. Used by the
  Windows build manager (windows/M2TW-Build-Manager.ps1) to install missing
  prerequisites.

.PARAMETER PreflightReportPath
  Optional JSON file. Writes a machine-readable present/missing snapshot of the
  prerequisites there. Works together with -CheckOnly (same checks),
  -PrerequisitesOnly (state after installation) and the normal install/build
  flow (state after the install stage). The normal behaviour is unchanged
  otherwise.

.PARAMETER SkipInstall
  Verify prerequisites but do not install them.

.PARAMETER SkipVcpkg
  Do not run vcpkg install/integrate (assume the source already contains vcpkg_installed).

.PARAMETER SkipBuild
  Stop after installation/source/dependency preparation.

.PARAMETER ForceSourceCopy
  Allow replacing an existing non-empty -RepoPath.

.PARAMETER RequirePreviewToolset
  Forwarded to build.ps1; fail if the Preview MSVC marker is absent.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\provision-and-build.ps1 `
    -SourceZip D:\m2tw-2022.zip -Config Release -Target all

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\provision-and-build.ps1 `
    -SourceDir D:\m2tw-2022 -SkipInstall -PreflightOnly

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\provision-and-build.ps1 `
    -PrerequisitesOnly -PreflightReportPath C:\Temp\m2tw-preflight.json

.NOTES
  Official installer URLs and SHA-256 values are recorded in the provision JSON
  and in the log. Only public tooling downloads are used; no private repository access.
#>
[CmdletBinding()]
param(
    [string]$SourceZip = '',
    [string]$SourceDir = '',
    [switch]$ReuseExistingRepo,
    [string]$RepoPath = 'F:\m2tw',
    [string]$PipelineRoot = 'F:\m2tw-ci',
    [string]$ToolsDir = 'F:\tools',
    [ValidateSet('Fast', 'Debug', 'Release', 'Bench', 'Retail')][string]$Config = 'Release',
    [ValidateSet('all', 'romans', 'medieval2', 'rex', 'm2ex', 'rtw', 'm2')][string]$Target = 'all',
    [string]$RunId = ('provision-' + (Get-Date -Format 'yyyyMMddTHHmmssZ')),
    [string]$Commit = '',
    [ValidateSet('Auto', 'BuildPy', 'Native')][string]$PackageMode = 'Auto',
    [ValidateSet('Stable', 'Insiders')][string]$VsChannel = 'Stable',
    [ValidateSet('minimal', 'readme')][string]$VsProfile = 'minimal',
    [switch]$ModifyExistingVs,
    [string[]]$InstallOptionalTools = @(),
    [string]$VsInstallerPath = '',
    [string]$BuildScriptPath = '',
    [string]$DownloadCache = '',
    [string]$GitInstallerUrl = 'https://github.com/git-for-windows/git/releases/download/v2.55.0.windows.1/Git-2.55.0-64-bit.exe',
    [string]$PythonInstallerUrl = 'https://www.python.org/ftp/python/3.15.0/python-3.15.0-amd64.exe',
    [string]$SevenZipUrl = 'https://www.7-zip.org/a/7z2605-x64.msi',
    [string]$NuGetUrl = 'https://dist.nuget.org/win-x86-commandline/latest/nuget.exe',
    [switch]$CheckOnly,
    [switch]$PrerequisitesOnly,
    [string]$PreflightReportPath = '',
    [switch]$PreflightOnly,
    [switch]$SkipInstall,
    [switch]$SkipVcpkg,
    [switch]$SkipBuild,
    [switch]$ForceSourceCopy,
    [switch]$RequirePreviewToolset,
    [switch]$SkipHashChecks
)

$ErrorActionPreference = 'Stop'
$script:StartUtc = (Get-Date).ToUniversalTime()
$script:RunId = ($RunId -replace '[^A-Za-z0-9._-]', '-')
$script:Result = [ordered]@{
    schema = 1
    program = 'provision-and-build.ps1'
    run_id = $script:RunId
    started_utc = $script:StartUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
    status = 'running'
    host = [ordered]@{}
    install = [ordered]@{}
    source = [ordered]@{}
    dependencies = [ordered]@{}
    build = [ordered]@{}
    error = ''
}
$script:Paths = [ordered]@{
    log = ''
    result = ''
    transcript = ''
}
$script:TranscriptStarted = $false

$script:GitDefaultPath = 'C:\Program Files\Git\cmd\git.exe'
$script:SevenZipDefaultPath = 'C:\Program Files\7-Zip\7z.exe'
$script:VswhereDefaultPath = 'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe'
$script:SdkIncludePath = 'C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0'
$script:VsInstallerSetupPaths = @(
    'C:\Program Files (x86)\Microsoft Visual Studio\Installer\setup.exe',
    'C:\Program Files\Microsoft Visual Studio\Installer\setup.exe'
)
$script:VsInsidersChannelUri = 'https://aka.ms/vs/18/insiders/channel'
# Stable stays pinned to the recorded bootstrapper URL + SHA-256. The Insiders
# bootstrapper URL is a rotating aka.ms redirect, so it is not pinned by hash:
# its Authenticode signature is verified and the observed SHA-256 is recorded.
$script:VsUrls = @{
    Stable = @{
        Url = 'https://download.visualstudio.microsoft.com/download/pr/e07fb79d-d4ec-45bc-b19d-200bc819ee8d/45d4b4df3c8d13fc89182e2d1d84599be99e719f2a652da316e38ad2b29ac7e6/vs_Community.exe'
        Sha256 = '45d4b4df3c8d13fc89182e2d1d84599be99e719f2a652da316e38ad2b29ac7e6'
        Channel = 'Visual Studio 2026 Community'
        Pinned = $true
    }
    Insiders = @{
        Url = 'https://aka.ms/vs/insiders/vs_community.exe'
        Sha256 = ''
        Channel = 'Visual Studio 2026 Community Insiders'
        Pinned = $false
    }
}
$script:SevenZipSha256 = '3fe4ab99fa15629c652944309a2b2bc6e41fc933fc6b63f5df1ebcf3aea68263'
# Visual Studio 2026 profiles. 'minimal' is the previous build-only component
# set; 'readme' is an attempt to mirror the m2tw repository README step 3
# (https://github.com/<owner>/<game-repo>/blob/2022/README.md), which asks for the
# Insiders channel and these workloads/components. Upstream may change the
# list. Component IDs are the documented VS 2026 workload/component IDs.
$script:VsProfileComponents = @{
    minimal = @(
        'Microsoft.VisualStudio.Workload.NativeDesktop',
        'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
        'Microsoft.VisualStudio.Component.Windows11SDK.26100',
        'Microsoft.VisualStudio.Component.VC.ATLMFC'
    )
    readme = @(
        'Microsoft.VisualStudio.Workload.ManagedDesktop',
        'Microsoft.VisualStudio.Workload.NativeDesktop',
        'Microsoft.VisualStudio.Workload.NativeGame',
        'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
        'Microsoft.VisualStudio.Component.VC.Preview.Tools.x86.x64',
        'Microsoft.VisualStudio.Component.Windows11SDK.26100',
        'Microsoft.VisualStudio.Component.VC.ATL',
        'Microsoft.VisualStudio.Component.VC.ATLMFC',
        'Microsoft.VisualStudio.Component.VC.Preview.ATL',
        'Microsoft.VisualStudio.Component.VC.Preview.MFC',
        'Microsoft.VisualStudio.Component.CppBuildInsights',
        'Microsoft.VisualStudio.Component.Debugger.JustInTime',
        'Microsoft.VisualStudio.Component.VC.DiagnosticTools',
        'Microsoft.VisualStudio.Component.VC.CMake.Project',
        'Microsoft.VisualStudio.Component.VC.TestAdapterForBoostTest',
        'Microsoft.VisualStudio.Component.VC.ASAN',
        'Microsoft.VisualStudio.Component.Vcpkg',
        'Microsoft.VisualStudio.Component.IntelliCode',
        'Microsoft.NetCore.Component.DevelopmentTools',
        'Microsoft.Net.ComponentGroup.4.8.DeveloperTools',
        'Microsoft.VisualStudio.Component.DiagnosticTools',
        'Microsoft.Component.CodeAnalysis.SDK',
        'Microsoft.VisualStudio.Component.Git'
    )
}
$script:VsPreviewToolsetComponent = 'Microsoft.VisualStudio.Component.VC.Preview.Tools.x86.x64'
$script:VsMfcComponents = @(
    'Microsoft.VisualStudio.Component.VC.ATLMFC',
    'Microsoft.VisualStudio.Component.VC.Preview.MFC'
)
$script:OptionalToolIds = @('github_desktop')
$script:GitHubDesktopUrl = 'https://central.github.com/deployments/desktop/desktop/latest/win32'
$script:RequestedOptionalTools = @()
$script:EffectiveVsChannel = 'Stable'
# Filled in by Ensure-VisualStudio and copied into the provision result JSON.
$script:VsInstallerRecord = [ordered]@{
    profile = ''
    channel = ''
    source = ''
    path = ''
    sha256 = ''
    signature = ''
}
$script:VsModificationRecord = [ordered]@{
    applied = $false
    installer = ''
    channel_before = ''
    channel_after = ''
    channel_switch_requested = $false
    components_added = @()
}

function Write-Step {
    param([string]$Message)
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $line = "[$stamp] $Message"
    Write-Host $line
    if ($script:Paths.log) {
        try { Add-Content -LiteralPath $script:Paths.log -Value $line -Encoding UTF8 } catch { }
    }
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-LocalAbsolutePath {
    param([string]$Path, [string]$Label)
    if (-not $Path -or -not [IO.Path]::IsPathRooted($Path)) { throw "$Label must be an absolute local path: '$Path'" }
    if ($Path.StartsWith('\\')) { throw "$Label must be local, not UNC: $Path" }
    $drive = (Split-Path -Qualifier $Path).TrimEnd(':')
    if (-not (Get-PSDrive -Name $drive -ErrorAction SilentlyContinue)) { throw "$Label drive ${drive}: does not exist: $Path" }
}

function Add-EnvPath {
    param([string[]]$Paths)
    foreach ($p in $Paths) {
        if ($p -and (Test-Path -LiteralPath $p)) {
            $parts = @($env:PATH -split ';' | Where-Object { $_ })
            if ($parts -notcontains $p) { $env:PATH = "$p;$env:PATH" }
        }
    }
}

function Get-CommandPath {
    param([string]$Name, [string[]]$Fallbacks = @())
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { return $cmd.Source }
    foreach ($p in $Fallbacks) { if (Test-Path -LiteralPath $p) { return $p } }
    return ''
}

function Get-VsEffectiveChannel {
    # The 'readme' profile mirrors the m2tw README, which asks for the Insiders
    # channel; the 'minimal' profile keeps the requested -VsChannel.
    param([string]$Profile = 'minimal', [string]$RequestedChannel = 'Stable')
    if ($Profile -eq 'readme') { return 'Insiders' }
    if ($RequestedChannel -eq 'Insiders') { return 'Insiders' }
    return 'Stable'
}

function Get-VsProfileComponents {
    param([string]$Profile = 'minimal')
    if (-not $script:VsProfileComponents.ContainsKey($Profile)) { return @() }
    return @($script:VsProfileComponents[$Profile])
}

function Get-NormalizedOptionalTools {
    # Accepts the -InstallOptionalTools values (including comma-separated ones),
    # warns about unknown ids and returns the supported ids only.
    param([string[]]$Values = @())
    $normalized = @()
    foreach ($value in @($Values)) {
        foreach ($part in ([string]$value -split ',')) {
            $trimmed = $part.Trim()
            if (-not $trimmed) { continue }
            if ($script:OptionalToolIds -contains $trimmed) {
                if ($normalized -notcontains $trimmed) { $normalized += $trimmed }
            } else {
                Write-Step "WARNING: ignoring unknown optional tool '$trimmed' (supported: $($script:OptionalToolIds -join ', '))"
            }
        }
    }
    return @($normalized)
}

function Get-VsMajorVersion {
    param([string]$Version)
    if (-not $Version) { return 0 }
    $parts = ([string]$Version).Trim() -split '\.'
    if ($parts.Count -eq 0) { return 0 }
    $major = 0
    if ([int]::TryParse($parts[0], [ref]$major)) { return $major }
    return 0
}

function Test-VsBuildReady {
    param($Vs)
    if (-not $Vs) { return $false }
    return [bool]($Vs.msbuild -and $Vs.vs_path -and $Vs.sdk)
}

function Get-VsBuildMissingText {
    param($Vs)
    $missing = @()
    if (-not $Vs) { return 'Visual Studio installation' }
    if (-not $Vs.msbuild) { $missing += 'MSBuild (C++ workload/toolset)' }
    if (-not $Vs.vs_path) { $missing += 'Visual Studio installation' }
    if (-not $Vs.sdk) { $missing += 'Windows SDK 10.0.26100.0' }
    if ($missing.Count -eq 0) { return 'none' }
    return ($missing -join ', ')
}

function Test-VsComponent {
    # Component/workload presence via vswhere -requires <id> (read-only).
    param([string]$Vswhere = '', [string]$ComponentId = '')
    if (-not $Vswhere -or -not $ComponentId) { return $false }
    $found = (& $Vswhere -latest -prerelease -products * -requires $ComponentId -property installationPath 2>$null | Out-String).Trim()
    return [bool]$found
}

function Find-VsInstallerPath {
    param([string]$Vswhere = '')
    $candidates = @()
    if ($Vswhere) {
        $candidates += (Join-Path (Split-Path -Parent $Vswhere) 'setup.exe')
    }
    $candidates += $script:VsInstallerSetupPaths
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    return ''
}

function Get-VsChannelFromInstallerState {
    # Secondary channel heuristic: the Visual Studio Installer records the
    # channel URI in the instance state file, so an in-place channel switch is
    # visible there even when the install path keeps its name.
    param([string]$InstanceId = '')
    if (-not $InstanceId) { return '' }
    $programData = [string]$env:ProgramData
    if (-not $programData) { return '' }
    $stateFile = Join-Path $programData ('Microsoft\Visual Studio\Packages\_Instances\' + $InstanceId + '\state.json')
    if (-not (Test-Path -LiteralPath $stateFile)) { return '' }
    try {
        $stateJson = Get-Content -LiteralPath $stateFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    } catch {
        return ''
    }
    $channelText = ''
    if ($stateJson.channelUri) { $channelText = [string]$stateJson.channelUri }
    if (-not $channelText -and $stateJson.channelId) { $channelText = [string]$stateJson.channelId }
    if ($channelText -match 'insiders') { return 'Insiders' }
    if ($channelText) { return 'Stable' }
    return ''
}

function New-VsInstallArguments {
    param([string]$Profile = 'minimal', [string[]]$Components = @())
    $list = @($Components)
    if ($list.Count -eq 0) { $list = @(Get-VsProfileComponents -Profile $Profile) }
    $arguments = @('--quiet', '--wait', '--norestart', '--nocache', '--includeRecommended')
    foreach ($component in $list) { $arguments += @('--add', $component) }
    return $arguments
}

function New-VsModifyArguments {
    param([string]$InstallPath, [string[]]$Components = @(), [string]$Profile = 'minimal')
    $list = @($Components)
    if ($list.Count -eq 0) { $list = @(Get-VsProfileComponents -Profile $Profile) }
    $arguments = @('modify', '--installPath', $InstallPath)
    foreach ($component in $list) { $arguments += @('--add', $component) }
    $arguments += @('--includeRecommended', '--quiet', '--norestart')
    return $arguments
}

function New-VsChannelSwitchArguments {
    param([string]$InstallPath, [string]$ChannelUri = '')
    if (-not $ChannelUri) { $ChannelUri = $script:VsInsidersChannelUri }
    return @('modifySettings', '--installPath', $InstallPath, '--newChannelUri', $ChannelUri, '--quiet')
}

function New-VsChannelUpdateArguments {
    param([string]$InstallPath)
    return @('update', '--installPath', $InstallPath, '--quiet', '--norestart')
}

function Get-FileSha256Text {
    param([string]$FilePath)
    if (-not $FilePath -or -not (Test-Path -LiteralPath $FilePath)) { return '' }
    try { return (Get-FileHash -LiteralPath $FilePath -Algorithm SHA256).Hash.ToLowerInvariant() } catch { return '' }
}

function Assert-AuthenticodeSignature {
    # Used for installers that are not pinned by SHA-256 (the rotating Insiders
    # bootstrapper and the GitHub Desktop installer). Throws when unsigned or
    # invalid so a tampered download is never executed.
    param([string]$FilePath, [string]$Label = 'installer')
    try {
        $signature = Get-AuthenticodeSignature -FilePath $FilePath -ErrorAction Stop
    } catch {
        throw "could not read the Authenticode signature of $Label ($FilePath): $($_.Exception.Message)"
    }
    $status = 'unknown'
    if ($signature) { $status = [string]$signature.Status }
    if ($status -ne 'Valid') {
        throw "$Label Authenticode signature is not valid (status: $status); refusing to run the downloaded file $FilePath"
    }
    $subject = ''
    if ($signature.SignerCertificate) { $subject = [string]$signature.SignerCertificate.Subject }
    Write-Step "$Label Authenticode signature valid ($subject)"
    return $subject
}

function Invoke-OptionalInstaller {
    # Runs an optional installer without throwing on exit codes: the caller
    # verifies the result by detection instead (winget uses many exit codes and
    # 'already installed' must not be a failure).
    param([string]$File, [string[]]$Arguments, [string]$Label = 'optional installer')
    if (-not (Test-Path -LiteralPath $File)) { return -1 }
    Write-Step "running $Label"
    try {
        $p = Start-Process -FilePath $File -ArgumentList $Arguments -Wait -PassThru -ErrorAction Stop
    } catch {
        Write-Step "$Label could not start: $($_.Exception.Message)"
        return -1
    }
    Write-Step "$Label exit=$($p.ExitCode)"
    return [int]$p.ExitCode
}

function Get-GitHubDesktopState {
    # Optional tool: GitHub Desktop (GUI git client). Read-only detection on the
    # documented install paths and the uninstall registry keys.
    $state = [ordered]@{ present = $false; path = ''; version = ''; detail = ''; source = '' }
    $candidates = @()
    if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'GitHubDesktop\GitHubDesktop.exe') }
    if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'GitHub Desktop\GitHubDesktop.exe') }
    $programFilesX86 = [string]${env:ProgramFiles(x86)}
    if ($programFilesX86) { $candidates += (Join-Path $programFilesX86 'GitHub Desktop\GitHubDesktop.exe') }
    foreach ($candidate in $candidates) {
        if (-not $candidate) { continue }
        if (Test-Path -LiteralPath $candidate) {
            $state.present = $true
            $state.path = $candidate
            $state.source = 'path'
            try {
                $versionInfo = (Get-Item -LiteralPath $candidate -ErrorAction Stop).VersionInfo
                if ($versionInfo.FileVersion) { $state.version = [string]$versionInfo.FileVersion }
                elseif ($versionInfo.ProductVersion) { $state.version = [string]$versionInfo.ProductVersion }
            } catch { }
            break
        }
    }
    if (-not $state.present) {
        $registryPaths = @(
            'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
        )
        foreach ($registryPath in $registryPaths) {
            $entries = @()
            try {
                $entries = @(Get-ItemProperty -Path $registryPath -ErrorAction SilentlyContinue |
                    Where-Object { $_.DisplayName -and ([string]$_.DisplayName -like 'GitHub Desktop*') })
            } catch { $entries = @() }
            if ($entries.Count -eq 0) { continue }
            $state.present = $true
            $state.source = 'registry'
            if ($entries[0].DisplayVersion) { $state.version = [string]$entries[0].DisplayVersion }
            $installLocation = [string]$entries[0].InstallLocation
            if ($installLocation) {
                $exe = Join-Path $installLocation 'GitHubDesktop.exe'
                if (Test-Path -LiteralPath $exe) { $state.path = $exe } else { $state.path = $installLocation }
            }
            break
        }
    }
    if ($state.present) {
        $state.detail = 'GitHub Desktop is installed (optional tool; not needed for a build).'
    } else {
        $state.detail = 'GitHub Desktop is not installed (optional GUI; installed only when requested).'
    }
    return $state
}

function Get-GitHubDesktopInstallRecord {
    # Detects GitHub Desktop and, only when requested, installs it (winget
    # first, then the direct installer from central.github.com). Optional tools
    # never fail the run: failures are recorded with ok=false.
    param([switch]$InstallRequested, [switch]$SkipInstall)
    $record = [ordered]@{
        ok = $false
        path = ''
        version = ''
        requested = [bool]$InstallRequested
        action = 'not-requested'
        detail = ''
        installer = ''
        sha256 = ''
        winget_exit = ''
    }
    $state = Get-GitHubDesktopState
    $record.path = $state.path
    $record.version = $state.version
    if ($state.present) {
        $record.ok = $true
        $record.action = 'already-present'
        $record.detail = $state.detail
        Write-Step "GitHub Desktop present (optional tool): $($state.path)"
        return $record
    }
    if (-not $InstallRequested) {
        $record.detail = $state.detail
        Write-Step 'GitHub Desktop not installed (optional; pass -InstallOptionalTools github_desktop to install it)'
        return $record
    }
    if ($SkipInstall) {
        $record.action = 'skipped'
        $record.detail = 'installation skipped (-SkipInstall)'
        Write-Step 'WARNING: optional tool installation skipped (-SkipInstall)'
        return $record
    }
    try {
        $wingetFallbacks = @()
        if ($env:LOCALAPPDATA) { $wingetFallbacks += (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe') }
        $winget = Get-CommandPath -Name 'winget.exe' -Fallbacks $wingetFallbacks
        if ($winget) {
            Write-Step "installing optional GitHub Desktop with winget: $winget"
            $wingetArguments = @('install', '--id', 'GitHub.GitHubDesktop', '--exact', '--silent',
                '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
            $wingetExit = Invoke-OptionalInstaller -File $winget -Arguments $wingetArguments -Label 'winget GitHub Desktop'
            $record.winget_exit = [string]$wingetExit
            $wingetState = Get-GitHubDesktopState
            if ($wingetState.present) {
                $record.ok = $true
                $record.action = 'installed-winget'
                $record.path = $wingetState.path
                $record.version = $wingetState.version
                $record.detail = 'Installed with winget.'
                Write-Step "GitHub Desktop installed with winget: $($wingetState.path)"
                return $record
            }
            Write-Step "WARNING: winget exited $wingetExit but GitHub Desktop is still not detected; trying the direct installer"
        } else {
            Write-Step 'winget.exe not found; using the direct GitHub Desktop installer'
        }
        $download = Get-CachedDownload -Uri $script:GitHubDesktopUrl -TargetName 'GitHubDesktopSetup-win32.exe' -Label 'GitHub Desktop' -Refresh
        Assert-AuthenticodeSignature -FilePath $download -Label 'GitHub Desktop installer' | Out-Null
        $record.installer = $download
        $record.sha256 = Get-FileSha256Text -FilePath $download
        Invoke-Installer -File $download -Arguments @('--silent') -AllowedExitCodes @(0, 3010) -Label 'GitHub Desktop installer' | Out-Null
        Start-Sleep -Seconds 3
        $installedState = Get-GitHubDesktopState
        $record.path = $installedState.path
        $record.version = $installedState.version
        if ($installedState.present) {
            $record.ok = $true
            $record.action = 'installed-download'
            $record.detail = ('Installed from the direct download (SHA-256 recorded).')
            Write-Step "GitHub Desktop installed: $($installedState.path)"
        } else {
            $record.action = 'failed'
            $record.detail = 'the installer completed but GitHub Desktop was not detected'
            Write-Step 'WARNING: GitHub Desktop installer completed but the installation was not detected'
        }
    } catch {
        $record.ok = $false
        $record.action = 'failed'
        $record.detail = $_.Exception.Message
        Write-Step "WARNING: optional GitHub Desktop install failed (continuing): $($_.Exception.Message)"
    }
    return $record
}

function Invoke-Installer {
    param(
        [string]$File,
        [string[]]$Arguments,
        [int[]]$AllowedExitCodes = @(0),
        [string]$Label = 'installer',
        [string]$WorkingDirectory = ''
    )
    if (-not (Test-Path -LiteralPath $File)) { throw "$Label installer not found: $File" }
    Write-Step "running $Label"
    $startArgs = @{ FilePath = $File; ArgumentList = $Arguments; Wait = $true; PassThru = $true }
    if ($WorkingDirectory) { $startArgs.WorkingDirectory = $WorkingDirectory }
    $p = Start-Process @startArgs
    if ($AllowedExitCodes -notcontains $p.ExitCode) {
        throw "$Label failed with exit code $($p.ExitCode) (allowed: $($AllowedExitCodes -join ','))"
    }
    Write-Step "$Label exit=$($p.ExitCode)"
    return $p.ExitCode
}

function Invoke-CommandLogged {
    param(
        [string]$File,
        [string[]]$Arguments,
        [int[]]$AllowedExitCodes = @(0),
        [string]$Label = 'command',
        [string]$WorkingDirectory = ''
    )
    Write-Step "running $Label"
    $startArgs = @{ FilePath = $File; ArgumentList = $Arguments; Wait = $true; PassThru = $true }
    if ($WorkingDirectory) { $startArgs.WorkingDirectory = $WorkingDirectory }
    $p = Start-Process @startArgs
    if ($AllowedExitCodes -notcontains $p.ExitCode) {
        throw "$Label failed with exit code $($p.ExitCode)"
    }
    return $p.ExitCode
}

function Get-CachedDownload {
    param(
        [string]$Uri,
        [string]$TargetName,
        [string]$ExpectedSha256 = '',
        [string]$Label = 'download',
        [switch]$Refresh
    )
    if (-not $script:Paths.cache) { throw 'download cache path not initialised' }
    if (-not (Test-Path -LiteralPath $script:Paths.cache)) { New-Item -ItemType Directory -Path $script:Paths.cache -Force | Out-Null }
    $path = Join-Path $script:Paths.cache $TargetName
    if ($Refresh -and (Test-Path -LiteralPath $path)) {
        Write-Step "$Label refreshing cached download"
        Remove-Item -LiteralPath $path -Force
    }
    if (Test-Path -LiteralPath $path) {
        if (-not $ExpectedSha256 -or $SkipHashChecks) { Write-Step "$Label cached: $path"; return $path }
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -eq $ExpectedSha256) { Write-Step "$Label cached and hash ok: $path"; return $path }
        Write-Step "$Label cached hash mismatch; re-downloading"
        Remove-Item -LiteralPath $path -Force
    }
    Write-Step "downloading $Label -> $path"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $Uri -OutFile $path -UseBasicParsing -TimeoutSec 1800
    if ($ExpectedSha256 -and -not $SkipHashChecks) {
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne $ExpectedSha256) { throw "$Label SHA-256 mismatch: expected $ExpectedSha256, got $hash" }
    }
    return $path
}

function Get-VsInstall {
    # Read-only Visual Studio 2026 state. Component/workload presence is checked
    # per profile component with 'vswhere -requires <id>'; a 'readme' profile
    # check costs ~23 vswhere invocations but needs no changes to the install.
    param([string]$Profile = 'minimal')
    $vswhere = Get-CommandPath -Name 'vswhere.exe' -Fallbacks @($script:VswhereDefaultPath)
    $msbuild = ''
    $vsPath = ''
    $version = ''
    $displayName = ''
    $instanceId = ''
    if ($vswhere) {
        $msbuild = (& $vswhere -latest -prerelease -products * -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\amd64\MSBuild.exe' 2>$null | Out-String).Trim()
        $vsPath = (& $vswhere -latest -prerelease -products * -property installationPath 2>$null | Out-String).Trim()
        $version = (& $vswhere -latest -prerelease -products * -property installationVersion 2>$null | Out-String).Trim()
        $displayName = (& $vswhere -latest -prerelease -products * -property displayName 2>$null | Out-String).Trim()
        $instanceId = (& $vswhere -latest -prerelease -products * -property instanceId 2>$null | Out-String).Trim()
    }
    $channel = ''
    if ($vsPath) {
        # Documented heuristic: an Insiders installation's path contains
        # 'Insiders'; for an in-place channel switch the installer state file is
        # consulted as a second heuristic. The requested profile/channel is the
        # authoritative record and is logged and copied into the result.
        if ($vsPath -match 'Insiders') { $channel = 'Insiders' } else { $channel = 'Stable' }
        if ((Get-VsChannelFromInstallerState -InstanceId $instanceId) -eq 'Insiders') { $channel = 'Insiders' }
    }
    $components = @(Get-VsProfileComponents -Profile $Profile)
    $profileMissing = @()
    if ($vswhere -and $vsPath) {
        foreach ($component in $components) {
            if (-not (Test-VsComponent -Vswhere $vswhere -ComponentId $component)) { $profileMissing += $component }
        }
    }
    $previewMarker = ''
    $previewToolset = $false
    if ($vsPath) {
        $previewMarker = Join-Path $vsPath 'VC\Auxiliary\Build\Microsoft.VCToolsVersion.Preview.txt'
        if (Test-Path -LiteralPath $previewMarker) { $previewToolset = $true }
        if (-not $previewToolset) {
            $previewToolset = Test-VsComponent -Vswhere $vswhere -ComponentId $script:VsPreviewToolsetComponent
        }
    }
    $mfc = $false
    if ($vswhere -and $vsPath) {
        foreach ($component in $script:VsMfcComponents) {
            if (Test-VsComponent -Vswhere $vswhere -ComponentId $component) { $mfc = $true; break }
        }
    }
    return [ordered]@{
        vswhere = $vswhere
        msbuild = $msbuild
        vs_path = $vsPath
        sdk = (Test-Path -LiteralPath $script:SdkIncludePath)
        version = $version
        display_name = $displayName
        channel = $channel
        profile = $Profile
        profile_missing = @($profileMissing)
        profile_complete = [bool]($vsPath -and ($profileMissing.Count -eq 0))
        preview_toolset = [bool]$previewToolset
        mfc = [bool]$mfc
        installer = (Find-VsInstallerPath -Vswhere $vswhere)
    }
}

function Get-PrerequisiteChecks {
    # Snapshot of the prerequisite tools (used by -PreflightReportPath and the
    # Windows build manager). Read-only: runs --version queries and path tests.
    param([string]$Profile = 'minimal')
    $checks = [ordered]@{}
    $git = Get-CommandPath -Name 'git.exe' -Fallbacks @($script:GitDefaultPath)
    $gitVersion = ''
    if ($git) { try { $gitVersion = ((& $git --version 2>&1 | Out-String).Trim()) } catch { $gitVersion = '' } }
    $checks.git = [ordered]@{ ok = [bool]$git; required = $true; path = $git; version = $gitVersion }
    $python = Get-CommandPath -Name 'py.exe' -Fallbacks @()
    if (-not $python) { $python = Get-CommandPath -Name 'python.exe' -Fallbacks @() }
    $pythonVersion = ''
    if ($python) { try { $pythonVersion = ((& $python --version 2>&1 | Out-String).Trim()) } catch { $pythonVersion = '' } }
    $checks.python = [ordered]@{ ok = [bool]$python; required = $true; path = $python; version = $pythonVersion }
    $checks.sevenzip = [ordered]@{ ok = (Test-Path -LiteralPath $script:SevenZipDefaultPath); required = $true; path = $script:SevenZipDefaultPath }
    $nuget = Join-Path $ToolsDir 'nuget.exe'
    if (-not (Test-Path -LiteralPath $nuget)) { $nuget = Get-CommandPath -Name 'nuget.exe' -Fallbacks @() }
    $checks.nuget = [ordered]@{ ok = [bool]$nuget; required = $true; path = $nuget }
    $vs = Get-VsInstall -Profile $Profile
    $checks.visual_studio = [ordered]@{
        ok = (Test-VsBuildReady -Vs $vs)
        required = $true
        msbuild = $vs.msbuild
        path = $vs.vs_path
        sdk_26100 = $vs.sdk
        channel = $vs.channel
        profile = $Profile
        profile_ok = [bool]$vs.profile_complete
        profile_missing = @($vs.profile_missing)
        preview_toolset = [bool]$vs.preview_toolset
        mfc = [bool]$vs.mfc
        installer = $vs.installer
    }
    $vcpkgExe = Join-Path $RepoPath 'vcpkg\vcpkg.exe'
    $checks.vcpkg = [ordered]@{
        ok = (Test-Path -LiteralPath $vcpkgExe)
        required = $true
        exe = $vcpkgExe
        repo_present = (Test-Path -LiteralPath $RepoPath)
        vcpkg_installed = (Test-Path -LiteralPath (Join-Path $RepoPath 'vcpkg_installed'))
    }
    $desktop = Get-GitHubDesktopState
    $checks.github_desktop = [ordered]@{
        ok = [bool]$desktop.present
        required = $false
        path = [string]$desktop.path
        version = [string]$desktop.version
        detail = [string]$desktop.detail
    }
    return $checks
}

function Write-PreflightReport {
    # Machine-readable prerequisite snapshot for the Windows build manager.
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Checks,
        [string]$Mode = 'install',
        $Ok = $null
    )
    $full = [IO.Path]::GetFullPath($Path)
    $directory = Split-Path -Parent $full
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    $missing = @()
    foreach ($key in @($Checks.Keys)) {
        $value = $Checks[$key]
        if ($value -is [System.Collections.IDictionary] -and (@($value.Keys) -contains 'ok')) {
            $isRequired = $true
            if (@($value.Keys) -contains 'required') { $isRequired = [bool]$value['required'] }
            if ($isRequired -and -not [bool]$value['ok']) { $missing += [string]$key }
        }
    }
    if ($null -eq $Ok) { $Ok = ($missing.Count -eq 0) }
    # Top-level github_desktop as required by the Windows manager contract; the
    # same data also stays under checks.github_desktop for uniform reporting.
    $githubDesktop = [ordered]@{ ok = $false; path = ''; version = '' }
    if (@($Checks.Keys) -contains 'github_desktop') {
        $desktopCheck = $Checks['github_desktop']
        $githubDesktop.ok = [bool]$desktopCheck['ok']
        $githubDesktop.path = [string]$desktopCheck['path']
        $githubDesktop.version = [string]$desktopCheck['version']
    }
    $report = [ordered]@{
        schema = 1
        program = 'provision-and-build.ps1'
        generated_utc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        mode = $Mode
        github_desktop = $githubDesktop
        host = [ordered]@{
            computer = $env:COMPUTERNAME
            user = $env:USERNAME
            os = [Environment]::OSVersion.VersionString
            ps = $PSVersionTable.PSVersion.ToString()
            repo_path = $RepoPath
            pipeline_root = $PipelineRoot
            tools_dir = $ToolsDir
        }
        ok = [bool]$Ok
        missing = $missing
        checks = $Checks
    }
    $report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $full -Encoding UTF8
    $missingText = if ($missing.Count -gt 0) { $missing -join ', ' } else { 'none' }
    Write-Step "preflight report: $full (ok=$([bool]$report.ok), missing: $missingText)"
    return $full
}

function Ensure-Git {
    $git = Get-CommandPath -Name 'git.exe' -Fallbacks @($script:GitDefaultPath)
    if ($git) {
        $ver = (& $git --version 2>$null | Out-String).Trim()
        Write-Step "Git present: $ver ($git)"
        return $git
    }
    $installer = Get-CachedDownload -Uri $GitInstallerUrl -TargetName 'Git-2.55.0-64-bit.exe' -Label 'Git for Windows'
    Invoke-Installer -File $installer -Arguments @('/VERYSILENT', '/NORESTART', '/NOCANCEL', '/SP-') -AllowedExitCodes @(0, 3010) -Label 'Git for Windows'
    Add-EnvPath @('C:\Program Files\Git\cmd')
    $git = Get-CommandPath -Name 'git.exe' -Fallbacks @($script:GitDefaultPath)
    if (-not $git) { throw 'Git installation completed but git.exe was not found' }
    return $git
}

function Ensure-Python {
    $python = Get-CommandPath -Name 'py.exe' -Fallbacks @()
    if (-not $python) { $python = Get-CommandPath -Name 'python.exe' -Fallbacks @() }
    if ($python) {
        Write-Step "Python present: $((& $python --version 2>&1 | Out-String).Trim()) ($python)"
        return $python
    }
    $installer = Get-CachedDownload -Uri $PythonInstallerUrl -TargetName 'python-3.15.0-amd64.exe' -Label 'Python 3.15'
    Invoke-Installer -File $installer -Arguments @('/quiet', 'InstallAllUsers=1', 'PrependPath=1', 'Include_pip=1', 'Include_launcher=1') -AllowedExitCodes @(0, 3010) -Label 'Python 3.15'
    $pythonDirs = @(Get-ChildItem 'C:\Program Files' -Directory -Filter 'Python*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending | ForEach-Object { $_.FullName })
    Add-EnvPath (@($pythonDirs) + @($pythonDirs | ForEach-Object { Join-Path $_ 'Scripts' }))
    $python = Get-CommandPath -Name 'py.exe' -Fallbacks @()
    if (-not $python) { $python = Get-CommandPath -Name 'python.exe' -Fallbacks @() }
    if (-not $python) { throw 'Python installation completed but python.exe was not found' }
    return $python
}

function Ensure-SevenZip {
    if (Test-Path -LiteralPath $script:SevenZipDefaultPath) {
        Write-Step "7-Zip present: $script:SevenZipDefaultPath"
        return $script:SevenZipDefaultPath
    }
    $msi = Get-CachedDownload -Uri $SevenZipUrl -TargetName '7z2605-x64.msi' -ExpectedSha256 $script:SevenZipSha256 -Label '7-Zip 26.05'
    Invoke-Installer -File 'msiexec.exe' -Arguments @('/i', $msi, '/qn', '/norestart') -AllowedExitCodes @(0, 3010) -Label '7-Zip MSI'
    if (-not (Test-Path -LiteralPath $script:SevenZipDefaultPath)) { throw '7-Zip installation completed but 7z.exe was not found' }
    return $script:SevenZipDefaultPath
}

function Ensure-NuGet {
    $nuget = Join-Path $ToolsDir 'nuget.exe'
    if (Test-Path -LiteralPath $nuget) {
        Write-Step "NuGet present: $nuget"
        return $nuget
    }
    $downloaded = Get-CachedDownload -Uri $NuGetUrl -TargetName 'nuget.exe' -Label 'NuGet CLI'
    New-Item -ItemType Directory -Path $ToolsDir -Force | Out-Null
    Copy-Item -LiteralPath $downloaded -Destination $nuget -Force
    return $nuget
}

function Install-VisualStudioFresh {
    # Fresh Visual Studio 2026 install: pinned Stable bootstrapper for the
    # minimal profile, rotating Insiders bootstrapper (Authenticode-verified,
    # SHA-256 recorded, not pinned) for the readme profile.
    param([string]$Profile, [string]$Channel, [string[]]$Components = @())
    $record = [ordered]@{
        profile = $Profile
        channel = $Channel
        source = ''
        path = ''
        sha256 = ''
        signature = ''
    }
    if ($VsInstallerPath) {
        if (-not (Test-Path -LiteralPath $VsInstallerPath)) { throw "VsInstallerPath not found: $VsInstallerPath" }
        $bootstrapper = (Resolve-Path -LiteralPath $VsInstallerPath).Path
        $record.source = 'VsInstallerPath'
        Write-Step "using the local Visual Studio bootstrapper: $bootstrapper"
    } else {
        $spec = $script:VsUrls[$Channel]
        if (-not $spec) { throw "no Visual Studio installer URL is configured for channel '$Channel'" }
        $targetName = 'vs_Community-' + $Channel + '.exe'
        if ($spec.Pinned) {
            $bootstrapper = Get-CachedDownload -Uri $spec.Url -TargetName $targetName -ExpectedSha256 $spec.Sha256 -Label $spec.Channel
        } else {
            # The Insiders bootstrapper is a rotating aka.ms redirect: no pinned
            # hash, but the download must be validly signed by Microsoft.
            $bootstrapper = Get-CachedDownload -Uri $spec.Url -TargetName $targetName -Label $spec.Channel -Refresh
            $record.signature = [string](Assert-AuthenticodeSignature -FilePath $bootstrapper -Label $spec.Channel)
        }
        $record.source = $spec.Url
    }
    $record.path = $bootstrapper
    $record.sha256 = Get-FileSha256Text -FilePath $bootstrapper
    if ($record.sha256) { Write-Step "Visual Studio bootstrapper SHA-256: $($record.sha256) ($bootstrapper)" }
    $vsArguments = New-VsInstallArguments -Profile $Profile -Components $Components
    Invoke-Installer -File $bootstrapper -Arguments $vsArguments -AllowedExitCodes @(0, 3010) -Label ("Visual Studio 2026 installer (" + $Channel + ')')
    Add-EnvPath @('C:\Program Files (x86)\Microsoft Visual Studio\Installer')
    Start-Sleep -Seconds 3
    return $record
}

function Invoke-VsExistingModification {
    # Only called with -ModifyExistingVs. Switches the channel to Insiders when
    # the readme profile needs it, then adds the missing profile components to
    # the existing installation.
    param($Vs, [string]$Profile, [string]$Channel)
    $record = [ordered]@{
        applied = $true
        installer = [string]$Vs.installer
        channel_before = [string]$Vs.channel
        channel_after = [string]$Vs.channel
        channel_switch_requested = $false
        components_added = @()
    }
    $installer = [string]$Vs.installer
    if (-not $installer) { $installer = Find-VsInstallerPath -Vswhere ([string]$Vs.vswhere) }
    if (-not $installer -or -not (Test-Path -LiteralPath $installer)) {
        throw ("Visual Studio is installed at '$($Vs.vs_path)' but the Visual Studio Installer (setup.exe) was not found, so the existing installation cannot be modified. Install the components manually with the Visual Studio Installer, or pass -VsInstallerPath to install a fresh side-by-side copy.")
    }
    $record.installer = $installer
    Write-Step "modifying the existing Visual Studio 2026 installation at $($Vs.vs_path) (-ModifyExistingVs)"
    if ($Channel -eq 'Insiders' -and $Vs.channel -ne 'Insiders') {
        Write-Step "switching the existing Visual Studio installation to the Insiders channel ($script:VsInsidersChannelUri)"
        Invoke-Installer -File $installer -Arguments (New-VsChannelSwitchArguments -InstallPath $Vs.vs_path) -AllowedExitCodes @(0, 3010) -Label 'Visual Studio setup.exe modifySettings (Insiders channel)'
        Invoke-Installer -File $installer -Arguments (New-VsChannelUpdateArguments -InstallPath $Vs.vs_path) -AllowedExitCodes @(0, 3010) -Label 'Visual Studio setup.exe update (Insiders channel)'
        $record.channel_switch_requested = $true
        Start-Sleep -Seconds 2
    }
    $missingComponents = @($Vs.profile_missing)
    if ($missingComponents.Count -gt 0) {
        Write-Step ("adding {0} missing Visual Studio profile component(s): {1}" -f $missingComponents.Count, ($missingComponents -join ', '))
        Invoke-Installer -File $installer -Arguments (New-VsModifyArguments -InstallPath $Vs.vs_path -Components $missingComponents) -AllowedExitCodes @(0, 3010) -Label 'Visual Studio setup.exe modify'
        $record.components_added = @($missingComponents)
    } else {
        Write-Step 'no missing Visual Studio profile components need to be added'
    }
    return $record
}

function Ensure-VisualStudio {
    $profile = $VsProfile
    $channel = $script:EffectiveVsChannel
    $components = @(Get-VsProfileComponents -Profile $profile)
    $vs = Get-VsInstall -Profile $profile
    $buildReady = Test-VsBuildReady -Vs $vs
    $profileComplete = [bool]$vs.profile_complete
    $isVs2026 = ((Get-VsMajorVersion -Version $vs.version) -ge 18)
    Write-Step "Visual Studio profile: $profile (channel: $channel); detected: path='$($vs.vs_path)' version='$($vs.version)' build_ready=$buildReady profile_complete=$profileComplete"
    if ($buildReady -and $profileComplete -and $isVs2026) {
        Write-Step "Visual Studio present: $($vs.vs_path)"
        return $vs
    }
    if ($vs.vs_path -and $isVs2026) {
        if (-not $ModifyExistingVs) {
            if ($buildReady) {
                Write-Step ("WARNING: the existing Visual Studio 2026 installation does not include the '{0}' profile (missing: {1}). The build requirements are met, so continuing. Re-run with -ModifyExistingVs to let the provisioner switch the channel and add the missing components." -f $profile, (@($vs.profile_missing) -join ', '))
                $script:VsModificationRecord.applied = $false
                $script:VsModificationRecord.installer = [string]$vs.installer
                $script:VsModificationRecord.channel_before = [string]$vs.channel
                $script:VsModificationRecord.channel_after = [string]$vs.channel
                return $vs
            }
            $missingBuild = Get-VsBuildMissingText -Vs $vs
            throw ("Visual Studio 2026 is already installed at '$($vs.vs_path)' but it does not meet the build requirements (missing: $missingBuild). Existing installations are only modified with -ModifyExistingVs: re-run with that switch to switch the channel to Insiders (for the readme profile) and add the missing components, or install/repair the components manually in the Visual Studio Installer and re-run without it.")
        }
        $modification = Invoke-VsExistingModification -Vs $vs -Profile $profile -Channel $channel
        $script:VsModificationRecord = $modification
        Add-EnvPath @('C:\Program Files (x86)\Microsoft Visual Studio\Installer')
        Start-Sleep -Seconds 3
        $vs = Get-VsInstall -Profile $profile
        $script:VsModificationRecord.channel_after = [string]$vs.channel
        Write-Step "Visual Studio after modification: channel='$($vs.channel)' profile_complete=$([bool]$vs.profile_complete) (channel detection is a heuristic)"
        if (-not (Test-VsBuildReady -Vs $vs)) {
            throw ("Visual Studio was modified but the build requirements are still missing (missing: $(Get-VsBuildMissingText -Vs $vs)). Check 'Visual Studio Installer > Modify' manually; a reboot may be required after an Insiders channel switch, then re-run.")
        }
        if (-not [bool]$vs.profile_complete) {
            Write-Step ("WARNING: the Visual Studio profile '{0}' still reports missing component(s): {1}. The build can continue; the preflight report records profile_ok=false." -f $profile, (@($vs.profile_missing) -join ', '))
        }
        return $vs
    }
    if ($vs.vs_path -and -not $isVs2026) {
        Write-Step ("Visual Studio {0} was found at {1}, but the build needs Visual Studio 2026 (v18 or newer). Installing Visual Studio 2026 alongside it; the existing installation is not modified." -f $vs.version, $vs.vs_path)
    } else {
        Write-Step 'Visual Studio 2026 C++ workload / SDK is incomplete; installing'
    }
    $script:VsInstallerRecord = Install-VisualStudioFresh -Profile $profile -Channel $channel -Components $components
    Add-EnvPath @('C:\Program Files (x86)\Microsoft Visual Studio\Installer')
    $vs = Get-VsInstall -Profile $profile
    if (-not $vs.msbuild) { throw 'Visual Studio installed but MSBuild was not found via vswhere' }
    if (-not $vs.sdk) { throw 'Visual Studio installed but Windows SDK 10.0.26100.0 was not found' }
    if (-not [bool]$vs.profile_complete) {
        Write-Step ("WARNING: the Visual Studio profile '{0}' was installed but {1} component(s) are still not detected: {2}. The build can continue; the preflight report records profile_ok=false." -f $profile, @($vs.profile_missing).Count, (@($vs.profile_missing) -join ', '))
    }
    return $vs
}

function Get-VsForSkipInstall {
    # -SkipInstall verification: never installs or modifies anything.
    $vs = Get-VsInstall -Profile $VsProfile
    if (-not (Test-VsBuildReady -Vs $vs)) {
        throw ("Visual Studio C++ toolchain/SDK is missing (-SkipInstall): " + (Get-VsBuildMissingText -Vs $vs) + ". Re-run without -SkipInstall to install it (add -ModifyExistingVs to repair an existing VS 2026 installation).")
    }
    if (-not [bool]$vs.profile_complete) {
        Write-Step ("WARNING: the Visual Studio profile '{0}' is incomplete (missing: {1}); the build requirements are met, so continuing (-SkipInstall never installs or modifies anything)." -f $VsProfile, (@($vs.profile_missing) -join ', '))
    }
    return $vs
}

function New-ProvisionInstallResult {
    param([string]$GitPath, [string]$PythonPath, [string]$NuGetPath, $Vs, $GitHubDesktop)
    return [ordered]@{
        git = $GitPath
        python = $PythonPath
        sevenzip = $script:SevenZipDefaultPath
        nuget = $NuGetPath
        visual_studio = $Vs.vs_path
        msbuild = $Vs.msbuild
        sdk_26100 = $Vs.sdk
        channel = $script:EffectiveVsChannel
        detected_channel = $Vs.channel
        profile = $VsProfile
        visual_studio_installer = $script:VsInstallerRecord
        visual_studio_modify = $script:VsModificationRecord
        github_desktop = $GitHubDesktop
    }
}

function Resolve-SourceRoot {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "source path not found: $Path" }
    if (Test-Path -LiteralPath (Join-Path $Path 'romans.sln')) { return (Resolve-Path -LiteralPath $Path).Path }
    $candidates = @(Get-ChildItem -LiteralPath $Path -Directory -Recurse -Depth 3 -ErrorAction SilentlyContinue |
        Where-Object { (Test-Path -LiteralPath (Join-Path $_.FullName 'romans.sln')) -and (Test-Path -LiteralPath (Join-Path $_.FullName 'medieval2.sln')) })
    if ($candidates.Count -eq 1) { return $candidates[0].FullName }
    if ($candidates.Count -eq 0) { throw "no source root (romans.sln + medieval2.sln) found under $Path" }
    throw "multiple candidate source roots found under ${Path}: $($candidates.FullName -join ', ')"
}

function Assert-SourceLayout {
    param([string]$Root)
    $requiredFiles = @('romans.sln', 'medieval2.sln', 'romans.vcxproj', 'medieval2.vcxproj', '.gitattributes')
    $requiredDirs = @('data_rtw', 'data_m2tw', 'runtime')
    foreach ($f in $requiredFiles) {
        if (-not (Test-Path -LiteralPath (Join-Path $Root $f))) { throw "source is missing required file: $f" }
    }
    foreach ($d in $requiredDirs) {
        $p = Join-Path $Root $d
        if (-not (Test-Path -LiteralPath $p)) { throw "source is missing required directory: $d" }
        if (@(Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue).Count -eq 0) { throw "source directory is empty: $d" }
    }
}

function Sync-Source {
    param([string]$SourceRoot)
    $sourceFull = (Resolve-Path -LiteralPath $SourceRoot).Path
    $repoFull = [IO.Path]::GetFullPath($RepoPath)
    if ($sourceFull -eq $repoFull) {
        Write-Step 'source is already at the repo path; reusing in place'
        return
    }
    if (Test-Path -LiteralPath $RepoPath) {
        $existing = @(Get-ChildItem -LiteralPath $RepoPath -Force -ErrorAction SilentlyContinue)
        if ($existing.Count -gt 0) {
            if (-not $ForceSourceCopy) { throw "repo path is not empty: $RepoPath (use -ForceSourceCopy to replace it)" }
            Write-Step "removing existing repo path (ForceSourceCopy): $RepoPath"
            Remove-Item -LiteralPath $RepoPath -Recurse -Force
        }
    }
    New-Item -ItemType Directory -Path $RepoPath -Force | Out-Null
    Write-Step "staging source -> $RepoPath"
    $rc = (robocopy $sourceFull $RepoPath /E /COPY:DAT /DCOPY:DAT /R:1 /W:1 /NFL /NDL /NP /NJH /NJS)
    if ($LASTEXITCODE -ge 8) { throw "robocopy source staging failed with exit $LASTEXITCODE" }
    & cmd.exe /c "attrib -R `"$RepoPath\*.*`" /S /D" 2>$null | Out-Null
}

function Invoke-GitSafe {
    param([string[]]$Arguments, [switch]$AllowFailure)
    $git = Get-CommandPath -Name 'git.exe' -Fallbacks @($script:GitDefaultPath)
    if (-not $git) { throw 'Git is not available' }
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $git @Arguments 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    if ($code -ne 0 -and -not $AllowFailure) {
        throw ("git {0} failed (exit {1}): {2}" -f ($Arguments -join ' '), $code, (($output | Out-String).Trim()))
    }
    return [ordered]@{ exit_code = $code; output = $output }
}

function Initialize-Or-CheckGit {
    param([string]$RepoRoot)
    $git = Get-CommandPath -Name 'git.exe' -Fallbacks @($script:GitDefaultPath)
    if (-not $git) { throw 'Git is not available; cannot create/check the source commit' }
    $gitDir = Join-Path $RepoRoot '.git'
    if (Test-Path -LiteralPath $gitDir) {
        # The upstream repo mixes CRLF/LF on purpose and its build guide requires
        # core.autocrlf=false. Set it for an existing .git as well, before any
        # check that could be confused by line-ending normalisation.
        Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'config', 'core.autocrlf', 'false') | Out-Null
        Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'config', 'core.longpaths', 'true') | Out-Null
        $existingHead = ((Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'rev-parse', 'HEAD') -AllowFailure).output | Out-String).Trim()
        if (-not $existingHead) { throw 'source contains .git but no HEAD commit' }
        $status = ((Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'status', '--porcelain') -AllowFailure).output | Out-String).Trim()
        if ($status) { throw "source .git worktree is dirty after staging; use a clean source archive or fix the checkout:`n$status" }
    } else {
        Write-Step 'source has no .git; creating a deterministic synthetic import commit'
        Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'init', '-b', 'main') | Out-Null
        Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'config', 'user.name', 'm2tw provisioner') | Out-Null
        Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'config', 'user.email', 'm2tw-provisioner@localhost') | Out-Null
        # Set core.autocrlf=false before the clone-like add/commit below, so the
        # synthetic import keeps the upstream line endings as-is.
        Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'config', 'core.autocrlf', 'false') | Out-Null
        Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'config', 'core.longpaths', 'true') | Out-Null
        $env:GIT_AUTHOR_NAME = 'm2tw provisioner'
        $env:GIT_AUTHOR_EMAIL = 'm2tw-provisioner@localhost'
        $env:GIT_AUTHOR_DATE = '2026-01-01T00:00:00Z'
        $env:GIT_COMMITTER_NAME = 'm2tw provisioner'
        $env:GIT_COMMITTER_EMAIL = 'm2tw-provisioner@localhost'
        $env:GIT_COMMITTER_DATE = '2026-01-01T00:00:00Z'
        Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'add', '-A') | Out-Null
        Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'commit', '-m', 'synthetic import from source archive', '--no-gpg-sign') | Out-Null
    }
    $head = ((Invoke-GitSafe -Arguments @('-C', $RepoRoot, 'rev-parse', 'HEAD')).output | Out-String).Trim()
    if ($Commit -and $head -ne $Commit) { throw "staged source HEAD is $head, expected -Commit $Commit" }
    return $head
}

function Ensure-BuildScript {
    $candidates = @()
    if ($BuildScriptPath) { $candidates += $BuildScriptPath }
    $candidates += @((Join-Path $PSScriptRoot 'build.ps1'), (Join-Path $PipelineRoot 'bin\build.ps1'))
    $script = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if (-not $script) { throw "build.ps1 not found; pass -BuildScriptPath or place build.ps1 next to this script" }
    $dest = Join-Path $PipelineRoot 'bin\build.ps1'
    New-Item -ItemType Directory -Path (Join-Path $PipelineRoot 'bin') -Force | Out-Null
    if ((Resolve-Path -LiteralPath $script).Path -ne [IO.Path]::GetFullPath($dest)) {
        Copy-Item -LiteralPath $script -Destination $dest -Force
    }
    return $dest
}

function Invoke-VcpkgBootstrap {
    param(
        [string]$RepoRoot,
        [int]$MaxAttempts = 3,
        [int]$RetryDelaySeconds = 30
    )
    # A fresh Windows machine bootstraps vcpkg by downloading it from GitHub.
    # Upstream CI retries that bootstrap 3 times, 30 s apart, because transient
    # 5xx responses are common; do the same here. The previous single-attempt
    # behaviour failed provisioning before build.ps1 could repair the cache.
    $vcpkg = Join-Path $RepoRoot 'vcpkg\vcpkg.exe'
    if (Test-Path -LiteralPath $vcpkg) { return }
    $bootstrap = Join-Path $RepoRoot 'bootstrap_vcpkg.bat'
    if (-not (Test-Path -LiteralPath $bootstrap)) { throw 'vcpkg.exe is missing and bootstrap_vcpkg.bat was not found in the source' }
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        Write-Step "bootstrapping vcpkg (attempt $attempt of $MaxAttempts)"
        try {
            Invoke-CommandLogged -File 'cmd.exe' -Arguments @('/c', $bootstrap) -AllowedExitCodes @(0) -Label "vcpkg bootstrap (attempt $attempt of $MaxAttempts)" -WorkingDirectory $RepoRoot | Out-Null
        } catch {
            Write-Step "WARNING: vcpkg bootstrap attempt $attempt failed: $($_.Exception.Message)"
        }
        if (Test-Path -LiteralPath $vcpkg) {
            Write-Step "vcpkg bootstrap succeeded on attempt $attempt of $MaxAttempts"
            return
        }
        if ($attempt -lt $MaxAttempts) {
            Write-Step "vcpkg bootstrap did not produce vcpkg.exe; retrying in $($RetryDelaySeconds)s"
            Start-Sleep -Seconds $RetryDelaySeconds
        }
    }
    throw 'vcpkg bootstrap completed but vcpkg.exe was not found'
}

function Ensure-BuildDependencies {
    param([string]$RepoRoot, [string]$NuGetPath)
    if ($SkipVcpkg) {
        Write-Step 'vcpkg preparation skipped (-SkipVcpkg)'
    } else {
        $vcpkg = Join-Path $RepoRoot 'vcpkg\vcpkg.exe'
        if (-not (Test-Path -LiteralPath $vcpkg)) {
            Invoke-VcpkgBootstrap -RepoRoot $RepoRoot
        }
        if (-not (Test-Path -LiteralPath $vcpkg)) { throw 'vcpkg bootstrap completed but vcpkg.exe was not found' }
        Invoke-CommandLogged -File $vcpkg -Arguments @('install', '--triplet', 'x64-windows-static-md') -AllowedExitCodes @(0) -Label 'vcpkg install' -WorkingDirectory $RepoRoot
        Invoke-CommandLogged -File $vcpkg -Arguments @('integrate', 'install') -AllowedExitCodes @(0) -Label 'vcpkg integrate install' -WorkingDirectory $RepoRoot
    }
    if (-not $NuGetPath) { throw 'NuGet path is missing' }
    $packages = Join-Path $RepoRoot 'packages\Microsoft.DXSDK.D3DX.9.29.952.8'
    if (-not (Test-Path -LiteralPath $packages)) {
        foreach ($sln in @('romans.sln', 'medieval2.sln')) {
            if (Test-Path -LiteralPath (Join-Path $RepoRoot $sln)) {
                Invoke-CommandLogged -File $NuGetPath -Arguments @('restore', $sln) -AllowedExitCodes @(0) -Label "nuget restore $sln" -WorkingDirectory $RepoRoot
            }
        }
    } else {
        Write-Step 'NuGet packages already present'
    }
}

function Invoke-Builder {
    param([string]$BuildScript, [string]$CommitHash)
    $psArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $BuildScript,
        '-RunId', $script:RunId,
        '-Config', $Config,
        '-Target', $Target,
        '-Commit', $CommitHash,
        '-PackageMode', $PackageMode,
        '-RepoPath', $RepoPath,
        '-PipelineRoot', $PipelineRoot,
        '-ToolsDir', $ToolsDir
    )
    if ($PreflightOnly) { $psArgs += '-PreflightOnly' }
    if ($RequirePreviewToolset) { $psArgs += '-RequirePreviewToolset' }
    Write-Step "starting build.ps1: $BuildScript"
    & powershell.exe @psArgs
    $code = $LASTEXITCODE
    if ($code -ne 0) { throw "build.ps1 failed with exit code $code" }
    return $code
}

function Save-ProvisionResult {
    param([string]$Status, [string]$ErrorText = '')
    $script:Result.status = $Status
    $script:Result.ended_utc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $script:Result.error = $ErrorText
    $script:Result.paths = $script:Paths
    if (-not $script:Paths.result) {
        $stateDir = Join-Path $PipelineRoot 'state'
        New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
        $script:Paths.result = Join-Path $stateDir ("provision-$($script:RunId).json")
    }
    try {
        $stateDir = Split-Path -Parent $script:Paths.result
        if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Path $stateDir -Force | Out-Null }
        Set-Content -LiteralPath $script:Paths.result -Value ($script:Result | ConvertTo-Json -Depth 10) -Encoding UTF8
    } catch { Write-Step "could not write provision result: $($_.Exception.Message)" }
}

try {
    if (-not (Test-IsAdmin)) {
        throw 'This program must run from an elevated PowerShell session. Use INSTALL-AND-BUILD.cmd or right-click PowerShell > Run as administrator.'
    }
    if (-not [Environment]::Is64BitOperatingSystem) { throw '64-bit Windows is required' }
    Assert-LocalAbsolutePath -Path $RepoPath -Label 'RepoPath'
    Assert-LocalAbsolutePath -Path $PipelineRoot -Label 'PipelineRoot'
    Assert-LocalAbsolutePath -Path $ToolsDir -Label 'ToolsDir'
    if (-not $DownloadCache) { $DownloadCache = Join-Path $env:ProgramData 'm2tw-ci\cache' }
    Assert-LocalAbsolutePath -Path $DownloadCache -Label 'DownloadCache'
    if ($CheckOnly -and $PrerequisitesOnly) { throw 'specify only one of -CheckOnly or -PrerequisitesOnly' }
    if (-not $PrerequisitesOnly) {
        if ($SourceZip -and $SourceDir) { throw 'specify only one of -SourceZip or -SourceDir' }
        if (-not $ReuseExistingRepo -and -not $SourceZip -and -not $SourceDir) { throw 'specify -SourceZip, -SourceDir, or -ReuseExistingRepo' }
    }
    if (-not $CheckOnly -and -not $SkipInstall) {
        $drive = (Split-Path -Qualifier $RepoPath).TrimEnd(':')
        $free = (Get-PSDrive $drive).Free
        if ($free -lt 45GB) { Write-Step ("WARNING: {0}: has only {1:N1} GiB free; installing Visual Studio + building needs roughly 45-60 GiB" -f $drive, ($free / 1GB)) }
    }

    New-Item -ItemType Directory -Path $PipelineRoot -Force | Out-Null
    $script:Paths.log = Join-Path $PipelineRoot ("logs\provision-$($script:RunId).log")
    $script:Paths.cache = $DownloadCache
    New-Item -ItemType Directory -Path (Split-Path -Parent $script:Paths.log) -Force | Out-Null
    New-Item -ItemType Directory -Path $script:Paths.cache -Force | Out-Null
    $script:Paths.transcript = Join-Path $PipelineRoot ("logs\provision-$($script:RunId).transcript.log")
    try { Start-Transcript -Path $script:Paths.transcript -Force | Out-Null; $script:TranscriptStarted = $true } catch { }
    Write-Step "provision-and-build start run=$($script:RunId)"
    Write-Step "repo=$RepoPath pipeline=$PipelineRoot tools=$ToolsDir"
    Write-Step "host=$env:COMPUTERNAME user=$env:USERNAME elevated=true"

    $script:Result.host = [ordered]@{
        computer = $env:COMPUTERNAME
        user = $env:USERNAME
        os = [Environment]::OSVersion.VersionString
        ps = $PSVersionTable.PSVersion.ToString()
        repo_path = $RepoPath
        pipeline_root = $PipelineRoot
        tools_dir = $ToolsDir
        download_cache = $DownloadCache
    }

    # Visual Studio profile/channel selection and the requested optional tools.
    $script:EffectiveVsChannel = Get-VsEffectiveChannel -Profile $VsProfile -RequestedChannel $VsChannel
    if ($VsProfile -eq 'readme' -and $VsChannel -ne 'Insiders') {
        Write-Step "note: the 'readme' Visual Studio profile mirrors the m2tw README and always uses the Insiders channel (requested -VsChannel was '$VsChannel')"
    }
    if ($VsInstallerPath -and $VsProfile -eq 'readme') {
        Write-Step 'note: -VsInstallerPath overrides the downloaded bootstrapper; the profile components are still requested from it'
    }
    $script:RequestedOptionalTools = @(Get-NormalizedOptionalTools -Values $InstallOptionalTools)
    Write-Step "Visual Studio profile=$VsProfile channel=$($script:EffectiveVsChannel); optional tools: $(if ($script:RequestedOptionalTools.Count -gt 0) { $script:RequestedOptionalTools -join ', ' } else { 'none' })"

    if ($PrerequisitesOnly) {
        Write-Step 'prerequisites-only: installing/verifying build prerequisites; no source staging and no build'
        $gitPath = ''
        $pythonPath = ''
        $nugetPath = ''
        $vs = $null
        $githubDesktop = $null
        if (-not $SkipInstall) {
            $gitPath = Ensure-Git
            $pythonPath = Ensure-Python
            $sevenZipPath = Ensure-SevenZip
            $nugetPath = Ensure-NuGet
            $vs = Ensure-VisualStudio
            $githubDesktop = Get-GitHubDesktopInstallRecord -InstallRequested:($script:RequestedOptionalTools -contains 'github_desktop')
        } else {
            Write-Step 'installation skipped (-SkipInstall); verifying tools'
            $gitPath = Get-CommandPath -Name 'git.exe' -Fallbacks @($script:GitDefaultPath)
            if (-not $gitPath) { throw 'Git is missing (-SkipInstall)' }
            $pythonPath = Get-CommandPath -Name 'py.exe' -Fallbacks @()
            if (-not $pythonPath) { $pythonPath = Get-CommandPath -Name 'python.exe' -Fallbacks @() }
            if (-not $pythonPath) { throw 'Python is missing (-SkipInstall)' }
            if (-not (Test-Path -LiteralPath $script:SevenZipDefaultPath)) { throw '7-Zip is missing (-SkipInstall)' }
            $nugetPath = Join-Path $ToolsDir 'nuget.exe'
            if (-not (Test-Path -LiteralPath $nugetPath)) { $nugetPath = Get-CommandPath -Name 'nuget.exe' -Fallbacks @() }
            if (-not $nugetPath) { throw 'NuGet is missing (-SkipInstall)' }
            $vs = Get-VsForSkipInstall
            $githubDesktop = Get-GitHubDesktopInstallRecord -InstallRequested:($script:RequestedOptionalTools -contains 'github_desktop') -SkipInstall
        }
        Add-EnvPath @('C:\Program Files\Git\cmd', $ToolsDir, 'C:\Program Files\7-Zip')
        $script:Result.install = New-ProvisionInstallResult -GitPath $gitPath -PythonPath $pythonPath -NuGetPath $nugetPath -Vs $vs -GitHubDesktop $githubDesktop
        $checks = Get-PrerequisiteChecks -Profile $VsProfile
        if ($PreflightReportPath) {
            try {
                Write-PreflightReport -Path $PreflightReportPath -Checks $checks -Mode 'prerequisites' | Out-Null
            } catch {
                Write-Step "could not write preflight report: $($_.Exception.Message)"
            }
        }
        Save-ProvisionResult -Status 'prerequisites-ok'
        Write-Step 'PREREQUISITES_OK'
        exit 0
    }

    if ($CheckOnly) {
        Write-Step 'check-only: no installation or source modification will be performed'
        # Same read-only checks as the preflight report; the vcpkg state is not
        # part of -CheckOnly because nothing is staged (it gets bootstrapped on
        # the first build).
        $checks = Get-PrerequisiteChecks -Profile $VsProfile
        $checks.Remove('vcpkg')
        $checks.source = [ordered]@{ ok = $false; required = $true; root = ''; reason = '' }
        try {
            if ($ReuseExistingRepo) {
                $root = Resolve-SourceRoot -Path $RepoPath
                Assert-SourceLayout -Root $root
                $checks.source.ok = $true
                $checks.source.root = $root
            } elseif ($SourceDir) {
                $root = Resolve-SourceRoot -Path $SourceDir
                Assert-SourceLayout -Root $root
                $checks.source.ok = $true
                $checks.source.root = $root
            } elseif ($SourceZip) {
                if (Test-Path -LiteralPath $SourceZip) {
                    $checks.source.ok = $true
                    $checks.source.root = (Resolve-Path -LiteralPath $SourceZip).Path
                    $checks.source.reason = 'zip contents are validated during staging'
                } else {
                    $checks.source.reason = "source zip not found: $SourceZip"
                }
            }
        } catch { $checks.source.ok = $false; $checks.source.reason = $_.Exception.Message }
        $builder = @()
        if ($BuildScriptPath) { $builder += $BuildScriptPath }
        $builder += @((Join-Path $PSScriptRoot 'build.ps1'), (Join-Path $PipelineRoot 'bin\build.ps1'))
        $foundBuilder = $builder | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
        $checks.build_script = [ordered]@{ ok = [bool]$foundBuilder; required = $true; path = $foundBuilder }
        $script:Result.install = $checks
        $failed = @()
        foreach ($entry in $checks.GetEnumerator()) {
            $isRequired = $true
            if ($entry.Value -is [System.Collections.IDictionary] -and (@($entry.Value.Keys) -contains 'required')) { $isRequired = [bool]$entry.Value['required'] }
            if ($isRequired -and -not [bool]$entry.Value.ok) { $failed += [string]$entry.Key }
        }
        if ($PreflightReportPath) {
            try {
                Write-PreflightReport -Path $PreflightReportPath -Checks $checks -Mode 'check' -Ok ($failed.Count -eq 0) | Out-Null
            } catch {
                Write-Step "could not write preflight report: $($_.Exception.Message)"
            }
        }
        if ($failed.Count -gt 0) { throw ("check-only failed: " + ($failed -join ', ')) }
        Save-ProvisionResult -Status 'check-passed'
        Write-Step 'CHECK_OK'
        exit 0
    }

    $gitPath = ''
    $pythonPath = ''
    $nugetPath = ''
    $githubDesktop = $null
    if (-not $SkipInstall) {
        $gitPath = Ensure-Git
        $pythonPath = Ensure-Python
        $sevenZipPath = Ensure-SevenZip
        $nugetPath = Ensure-NuGet
        $vs = Ensure-VisualStudio
        $githubDesktop = Get-GitHubDesktopInstallRecord -InstallRequested:($script:RequestedOptionalTools -contains 'github_desktop')
    } else {
        Write-Step 'installation skipped (-SkipInstall); verifying tools'
        $gitPath = Get-CommandPath -Name 'git.exe' -Fallbacks @($script:GitDefaultPath)
        if (-not $gitPath) { throw 'Git is missing (-SkipInstall)' }
        $pythonPath = Get-CommandPath -Name 'py.exe' -Fallbacks @(); if (-not $pythonPath) { $pythonPath = Get-CommandPath -Name 'python.exe' -Fallbacks @() }
        if (-not $pythonPath) { throw 'Python is missing (-SkipInstall)' }
        if (-not (Test-Path -LiteralPath $script:SevenZipDefaultPath)) { throw '7-Zip is missing (-SkipInstall)' }
        $nugetPath = Join-Path $ToolsDir 'nuget.exe'; if (-not (Test-Path -LiteralPath $nugetPath)) { $nugetPath = Get-CommandPath -Name 'nuget.exe' -Fallbacks @() }
        if (-not $nugetPath) { throw 'NuGet is missing (-SkipInstall)' }
        $vs = Get-VsForSkipInstall
        $githubDesktop = Get-GitHubDesktopInstallRecord -InstallRequested:($script:RequestedOptionalTools -contains 'github_desktop') -SkipInstall
    }
    Add-EnvPath @('C:\Program Files\Git\cmd', $ToolsDir, 'C:\Program Files\7-Zip')
    $script:Result.install = New-ProvisionInstallResult -GitPath $gitPath -PythonPath $pythonPath -NuGetPath $nugetPath -Vs $vs -GitHubDesktop $githubDesktop
    if ($PreflightReportPath) {
        try {
            Write-PreflightReport -Path $PreflightReportPath -Checks (Get-PrerequisiteChecks -Profile $VsProfile) -Mode 'install' | Out-Null
        } catch {
            Write-Step "could not write preflight report: $($_.Exception.Message)"
        }
    }

    $sourceRoot = ''
    $stagingRoot = ''
    if ($ReuseExistingRepo) {
        $sourceRoot = (Resolve-Path -LiteralPath $RepoPath).Path
        Write-Step "using existing source repo: $sourceRoot"
    } elseif ($SourceDir) {
        $sourceRoot = Resolve-SourceRoot -Path $SourceDir
        Assert-SourceLayout -Root $sourceRoot
        Sync-Source -SourceRoot $sourceRoot
    } else {
        if (-not (Test-Path -LiteralPath $SourceZip)) { throw "source zip not found: $SourceZip" }
        $stagingRoot = Join-Path $PipelineRoot 'src-staging'
        if (Test-Path -LiteralPath $stagingRoot) { Remove-Item -LiteralPath $stagingRoot -Recurse -Force }
        New-Item -ItemType Directory -Path $stagingRoot -Force | Out-Null
        Write-Step "expanding source zip -> $stagingRoot"
        Expand-Archive -LiteralPath $SourceZip -DestinationPath $stagingRoot -Force
        $sourceRoot = Resolve-SourceRoot -Path $stagingRoot
        Assert-SourceLayout -Root $sourceRoot
        Sync-Source -SourceRoot $sourceRoot
    }
    Assert-SourceLayout -Root $RepoPath
    $commitHash = Initialize-Or-CheckGit -RepoRoot $RepoPath
    $script:Result.source = [ordered]@{
        kind = if ($ReuseExistingRepo) { 'existing' } elseif ($SourceDir) { 'dir' } else { 'zip' }
        input = if ($ReuseExistingRepo) { $RepoPath } elseif ($SourceDir) { $SourceDir } else { $SourceZip }
        staged_root = $sourceRoot
        repo_path = $RepoPath
        commit = $commitHash
        status = 'clean'
    }
    Write-Step "source ready: $RepoPath HEAD=$commitHash"

    $buildScript = Ensure-BuildScript
    Write-Step "builder: $buildScript"
    Ensure-BuildDependencies -RepoRoot $RepoPath -NuGetPath $nugetPath
    $script:Result.dependencies = [ordered]@{
        vcpkg = if ($SkipVcpkg) { 'skipped' } else { (Join-Path $RepoPath 'vcpkg\vcpkg.exe') }
        vcpkg_installed = (Test-Path -LiteralPath (Join-Path $RepoPath 'vcpkg_installed'))
        packages = (Test-Path -LiteralPath (Join-Path $RepoPath 'packages'))
    }

    if ($SkipBuild) {
        Save-ProvisionResult -Status 'prepared'
        Write-Step 'PREPARE_OK (build skipped)'
        exit 0
    }
    $null = Invoke-Builder -BuildScript $buildScript -CommitHash $commitHash
    $script:Result.build = [ordered]@{
        exit_code = 0
        run_id = $script:RunId
        config = $Config
        target = $Target
        preflight_only = [bool]$PreflightOnly
        outbox = (Join-Path (Join-Path $PipelineRoot 'outbox') $script:RunId)
    }
    Save-ProvisionResult -Status 'success'
    Write-Step "PROVISION_BUILD_OK run=$($script:RunId)"
    if ($stagingRoot -and (Test-Path -LiteralPath $stagingRoot)) { Remove-Item -LiteralPath $stagingRoot -Recurse -Force -ErrorAction SilentlyContinue }
    exit 0
} catch {
    $message = $_.Exception.Message
    Write-Step "FAILED: $message"
    try { Save-ProvisionResult -Status 'failed' -ErrorText $message } catch { }
    try { if ($script:TranscriptStarted) { Stop-Transcript | Out-Null } } catch { }
    exit 1
} finally {
    try { if ($script:TranscriptStarted) { Stop-Transcript | Out-Null } } catch { }
}
