#Requires -Version 5.1
<#
.SYNOPSIS
  Build-prerequisite detection and size estimates for the M2TW Windows manager.

.DESCRIPTION
  Detects the toolchain the Windows build engine (pipeline\guest\
  provision-and-build.ps1 + build.ps1) needs on a plain Windows machine:

    Git for Windows, Python 3, 7-Zip, Visual Studio 2026 with the C++ desktop
    workload + Windows SDK 10.0.26100.0, the NuGet CLI and the vcpkg state.

  Visual Studio 2026 has two profiles: 'minimal' (build-only, the default and
  what the pipeline has been validated with) and 'readme' (an attempt to mirror
  the m2tw repository README step 3: Insiders channel + full workload/component
  list; upstream can change). The profile decides which components count as
  installed. GitHub Desktop is an optional tool: detected and offered, never
  required and never installed during a build.

  Each entry carries an approximate download size and approximate installed
  size so the GUI can tell the user what installing the missing pieces costs.
  The estimates are deliberately approximate (Microsoft feeds change); they are
  labelled as estimates in the UI.

  Installation is not reimplemented here: the manager runs the existing
  provisioner with -PrerequisitesOnly, and the provisioner keeps owning the
  official installer URLs, SHA-256 values and silent-install arguments.

.NOTES
  Part of the M2TW build tool (Windows-only, no VM/SSH). PowerShell 5.1+.
  Windows-only detection functions return a descriptive state object instead of
  throwing so the GUI can show exactly what is missing.
#>

$script:WindowsSdkPinnedVersion = '10.0.26100.0'
$script:WindowsSdkIncludeRoot = 'C:\Program Files (x86)\Windows Kits\10\Include'
$script:GitDefaultPath = 'C:\Program Files\Git\cmd\git.exe'
$script:SevenZipDefaultPath = 'C:\Program Files\7-Zip\7z.exe'
$script:VswhereDefaultPaths = @(
    'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe',
    'C:\Program Files\Microsoft Visual Studio\Installer\vswhere.exe'
)
$script:VsInstallerSetupPaths = @(
    'C:\Program Files (x86)\Microsoft Visual Studio\Installer\setup.exe',
    'C:\Program Files\Microsoft Visual Studio\Installer\setup.exe'
)
$script:VsInsidersChannelUri = 'https://aka.ms/vs/18/insiders/channel'
# Visual Studio 2026 profiles, kept consistent with the provisioner
# (pipeline\guest\provision-and-build.ps1). 'minimal' is the build-only set the
# pipeline has been validated with; 'readme' is an attempt to mirror the m2tw
# repository README step 3 workload/component list (Insiders channel). The
# upstream README can change, so this is a best-effort mapping.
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
$script:GitHubDesktopExePaths = @(
    '%LOCALAPPDATA%\GitHubDesktop\GitHubDesktop.exe',
    '%ProgramFiles%\GitHub Desktop\GitHubDesktop.exe',
    '%ProgramFiles(x86)%\GitHub Desktop\GitHubDesktop.exe'
)
$script:GitHubDesktopUninstallKeys = @(
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

function Test-PrerequisiteWindows {
    if ($env:OS -eq 'Windows_NT') { return $true }
    try { return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) } catch { return $false }
}

function Invoke-PrereqCommand {
    <#
    .SYNOPSIS
      Runs a short command and captures merged stdout/stderr plus exit code.
      Stderr is merged on purpose: version tools write banners to either stream.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @()
    )
    $result = [pscustomobject]@{ ExitCode = $null; Output = ''; Error = '' }
    if (-not $FilePath -or -not (Test-Path -LiteralPath $FilePath)) {
        $result.Error = "not found: $FilePath"
        return $result
    }
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $FilePath @Arguments 2>&1
        $result.ExitCode = $LASTEXITCODE
        $result.Output = (($output | Out-String).Trim())
    } catch {
        $result.Error = $_.Exception.Message
    } finally {
        $ErrorActionPreference = $previousPreference
    }
    return $result
}

function Find-PrereqCommandPath {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [string[]]$Fallbacks = @()
    )
    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if ($command -and $command.Source) { return [string]$command.Source }
    foreach ($candidate in @($Fallbacks)) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return [string]$candidate }
    }
    return ''
}

function Get-ToolVersionText {
    param(
        [string]$FilePath,
        [string[]]$Arguments = @('--version')
    )
    if (-not $FilePath) { return '' }
    $result = Invoke-PrereqCommand -FilePath $FilePath -Arguments $Arguments
    if ($result.Output) {
        $firstLine = @($result.Output -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 1)
        if ($firstLine.Count -gt 0) { return ([string]$firstLine[0]).Trim() }
    }
    return ''
}

function Get-VsProfileComponents {
    <#
    .SYNOPSIS
      Component/workload IDs for a Visual Studio 2026 profile ('minimal' or
      'readme'). Pure: no detection, no filesystem access.
    #>
    param([ValidateSet('minimal', 'readme')][string]$Profile = 'minimal')
    if (-not $script:VsProfileComponents.ContainsKey($Profile)) { return @() }
    return @($script:VsProfileComponents[$Profile])
}

function Get-VisualStudioProfileEstimate {
    <#
    .SYNOPSIS
      Approximate download/installed sizes for a Visual Studio 2026 profile.
      Estimates only (Microsoft feeds and caches change). 'readme' attempts to
      mirror the m2tw repository README step 3, which can change upstream.
    #>
    param([ValidateSet('minimal', 'readme')][string]$Profile = 'minimal')
    if ($Profile -eq 'readme') {
        return [pscustomobject]@{
            Profile    = 'readme'
            DownloadMB = 9000
            InstallMB  = 23000
            Note       = "Estimates only. The 'readme' profile is an attempt to mirror the workload/component list that the m2tw repository README step 3 asks for (Insiders channel); the upstream README can change. Actual sizes depend on Microsoft feeds, caches and the existing installation."
        }
    }
    return [pscustomobject]@{
        Profile    = 'minimal'
        DownloadMB = 4500
        InstallMB  = 15000
        Note       = "Estimates only. The 'minimal' profile is build-only: C++ desktop workload, v145 x64 toolset, Windows SDK 10.0.26100.0 and ATL/MFC. Actual sizes depend on Microsoft feeds, caches and the existing installation."
    }
}

function New-VsInstallArguments {
    <#
    .SYNOPSIS
      Argument list for a fresh Visual Studio 2026 bootstrapper install for the
      given profile (or an explicit component list). Pure.
    #>
    param(
        [ValidateSet('minimal', 'readme')][string]$Profile = 'minimal',
        [string[]]$Components = @()
    )
    $list = @($Components)
    if ($list.Count -eq 0) { $list = @(Get-VsProfileComponents -Profile $Profile) }
    $arguments = @('--quiet', '--wait', '--norestart', '--nocache', '--includeRecommended')
    foreach ($component in $list) { $arguments += @('--add', $component) }
    return $arguments
}

function New-VsModifyArguments {
    <#
    .SYNOPSIS
      Argument list for 'setup.exe modify' adding missing components to an
      existing Visual Studio 2026 installation. Pure.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$InstallPath,
        [string[]]$Components = @(),
        [ValidateSet('minimal', 'readme')][string]$Profile = 'minimal'
    )
    $list = @($Components)
    if ($list.Count -eq 0) { $list = @(Get-VsProfileComponents -Profile $Profile) }
    $arguments = @('modify', '--installPath', $InstallPath)
    foreach ($component in $list) { $arguments += @('--add', $component) }
    $arguments += @('--includeRecommended', '--quiet', '--norestart')
    return $arguments
}

function New-VsChannelSwitchArguments {
    <#
    .SYNOPSIS
      Argument list for 'setup.exe modifySettings --newChannelUri' switching an
      existing Visual Studio 2026 installation to the Insiders channel. Pure.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$InstallPath,
        [string]$ChannelUri = ''
    )
    if (-not $ChannelUri) { $ChannelUri = $script:VsInsidersChannelUri }
    return @('modifySettings', '--installPath', $InstallPath, '--newChannelUri', $ChannelUri, '--quiet')
}

function New-VsChannelUpdateArguments {
    <#
    .SYNOPSIS
      Argument list for 'setup.exe update' after a channel switch. Pure.
    #>
    param([Parameter(Mandatory = $true)][string]$InstallPath)
    return @('update', '--installPath', $InstallPath, '--quiet', '--norestart')
}

function Test-VsComponentInstalled {
    <#
    .SYNOPSIS
      True when the given component/workload ID is installed (vswhere
      -requires). Read-only; returns $false when detection is not possible.
    #>
    param([string]$Vswhere = '', [string]$ComponentId = '')
    if (-not $Vswhere -or -not $ComponentId) { return $false }
    $result = Invoke-PrereqCommand -FilePath $Vswhere -Arguments @(
        '-latest', '-prerelease', '-products', '*', '-requires', $ComponentId, '-property', 'installationPath')
    if ($result.ExitCode -ne 0) { return $false }
    return [bool]($result.Output -and $result.Output.Trim())
}

function Find-VsInstallerPath {
    <#
    .SYNOPSIS
      Locates the Visual Studio Installer (setup.exe) used for channel switches
      and component additions. Returns '' when not found.
    #>
    param([string]$Vswhere = '')
    $candidates = @()
    if ($Vswhere) { $candidates += (Join-Path (Split-Path -Parent $Vswhere) 'setup.exe') }
    $candidates += $script:VsInstallerSetupPaths
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    return ''
}

function Get-VsChannelFromInstallerState {
    <#
    .SYNOPSIS
      Secondary channel heuristic for an in-place channel switch: reads the
      channel URI that the Visual Studio Installer records in the instance state
      file (%ProgramData%\Microsoft\Visual Studio\Packages\_Instances\<id>\
      state.json). Returns 'Insiders', 'Stable' or '' when unknown. Read-only.
    #>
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

function Get-GitHubDesktopState {
    <#
    .SYNOPSIS
      Optional tool: GitHub Desktop detection (read-only). Checks the documented
      install paths and the uninstall registry keys; returns a descriptive
      "requires Windows" state on non-Windows hosts. Never throws.
    #>
    $state = [ordered]@{
        Present     = $false
        Path        = ''
        Version     = ''
        Detail      = ''
        UninstallKey = ''
    }
    if (-not (Test-PrerequisiteWindows)) {
        $state.Detail = 'GitHub Desktop detection requires Windows.'
        return [pscustomobject]$state
    }
    foreach ($template in $script:GitHubDesktopExePaths) {
        $candidate = ''
        try { $candidate = [Environment]::ExpandEnvironmentVariables($template) } catch { $candidate = '' }
        if ($candidate -and ($candidate -notmatch '%') -and (Test-Path -LiteralPath $candidate)) {
            $state.Present = $true
            $state.Path = $candidate
            try {
                $versionInfo = (Get-Item -LiteralPath $candidate -ErrorAction Stop).VersionInfo
                if ($versionInfo.FileVersion) { $state.Version = [string]$versionInfo.FileVersion }
                elseif ($versionInfo.ProductVersion) { $state.Version = [string]$versionInfo.ProductVersion }
            } catch { }
            $state.Detail = 'GitHub Desktop is installed (optional tool; not needed for a build).'
            return [pscustomobject]$state
        }
    }
    foreach ($key in $script:GitHubDesktopUninstallKeys) {
        $entries = @()
        try {
            $entries = @(Get-ItemProperty -Path $key -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -and ([string]$_.DisplayName -like 'GitHub Desktop*') })
        } catch { $entries = @() }
        if ($entries.Count -eq 0) { continue }
        $state.Present = $true
        $state.UninstallKey = [string]$entries[0].PSPath
        if ($entries[0].DisplayVersion) { $state.Version = [string]$entries[0].DisplayVersion }
        $installLocation = [string]$entries[0].InstallLocation
        if ($installLocation) {
            $exe = Join-Path $installLocation 'GitHubDesktop.exe'
            if (Test-Path -LiteralPath $exe) { $state.Path = $exe } else { $state.Path = $installLocation }
        }
        $state.Detail = 'GitHub Desktop is installed (optional tool; not needed for a build).'
        return [pscustomobject]$state
    }
    $state.Detail = 'GitHub Desktop is not installed (optional GUI; installed only when requested).'
    return [pscustomobject]$state
}

function Get-VisualStudioState {
    <#
    .SYNOPSIS
      State of the Visual Studio 2026 / Build Tools C++ toolchain and the pinned
      Windows SDK, via vswhere (stable or Insiders). Never throws.
    .DESCRIPTION
      -Profile selects the workload/component set that ProfileComplete and
      ProfileMissing report ('minimal' = build-only, 'readme' = repository-README
      parity). Every pre-existing field keeps its previous meaning.
    #>
    param([ValidateSet('minimal', 'readme')][string]$Profile = 'minimal')
    $state = [ordered]@{
        Found           = $false
        Complete        = $false
        Vswhere         = ''
        MsBuild         = ''
        InstallPath     = ''
        Version         = ''
        DisplayName     = ''
        Channel         = ''
        SdkPinned       = $false
        SdkPinnedPath   = ''
        SdkVersions     = @()
        ToolsetMode     = ''
        ToolsetVersion  = ''
        Detail          = ''
        Profile         = $Profile
        ProfileComplete = $false
        ProfileMissing  = @()
        PreviewToolset  = $false
        MfcPresent      = $false
        InstallerPath   = ''
    }
    if (-not (Test-PrerequisiteWindows)) {
        $state.Detail = 'Visual Studio detection requires Windows.'
        return [pscustomobject]$state
    }
    $vswhere = Find-PrereqCommandPath -Name 'vswhere.exe' -Fallbacks $script:VswhereDefaultPaths
    $state.Vswhere = $vswhere
    if (-not $vswhere) {
        $state.Detail = 'vswhere.exe not found: Visual Studio 2026 / Build Tools are not installed.'
        return [pscustomobject]$state
    }
    $state.Found = $true
    $state.InstallerPath = Find-VsInstallerPath -Vswhere $vswhere
    $commonArguments = @('-latest', '-prerelease', '-products', '*')

    $msbuildResult = Invoke-PrereqCommand -FilePath $vswhere -Arguments ($commonArguments + @(
            '-requires', 'Microsoft.Component.MSBuild', '-find', 'MSBuild\**\Bin\amd64\MSBuild.exe'))
    $msbuild = ($msbuildResult.Output -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 1)
    if ($msbuild) { $state.MsBuild = ([string]$msbuild).Trim() }

    $installResult = Invoke-PrereqCommand -FilePath $vswhere -Arguments ($commonArguments + @('-property', 'installationPath'))
    $installPath = ($installResult.Output -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 1)
    if ($installPath) { $state.InstallPath = ([string]$installPath).Trim() }

    $versionResult = Invoke-PrereqCommand -FilePath $vswhere -Arguments ($commonArguments + @('-property', 'installationVersion'))
    $version = ($versionResult.Output -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 1)
    if ($version) { $state.Version = ([string]$version).Trim() }

    $nameResult = Invoke-PrereqCommand -FilePath $vswhere -Arguments ($commonArguments + @('-property', 'displayName'))
    $displayName = ($nameResult.Output -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 1)
    if ($displayName) { $state.DisplayName = ([string]$displayName).Trim() }

    # Documented heuristic: an Insiders installation lives under a path
    # containing 'Insiders'; for an in-place channel switch the installer state
    # file is consulted as a second heuristic (see Get-VsChannelFromInstallerState).
    if ($state.InstallPath) {
        if ($state.InstallPath -match 'Insiders') { $state.Channel = 'Insiders' } else { $state.Channel = 'Stable' }
        if ($state.Channel -ne 'Insiders') {
            $instanceIdResult = Invoke-PrereqCommand -FilePath $vswhere -Arguments ($commonArguments + @('-property', 'instanceId'))
            $instanceId = ($instanceIdResult.Output -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 1)
            if ($instanceId) {
                if ((Get-VsChannelFromInstallerState -InstanceId ([string]$instanceId).Trim()) -eq 'Insiders') { $state.Channel = 'Insiders' }
            }
        }
    }

    if (Test-Path -LiteralPath $script:WindowsSdkIncludeRoot) {
        $state.SdkVersions = @(Get-ChildItem -LiteralPath $script:WindowsSdkIncludeRoot -Directory -ErrorAction SilentlyContinue |
            Sort-Object -Property Name -Descending | ForEach-Object { $_.Name })
    }
    $pinnedPath = Join-Path $script:WindowsSdkIncludeRoot $script:WindowsSdkPinnedVersion
    if (Test-Path -LiteralPath $pinnedPath) {
        $state.SdkPinned = $true
        $state.SdkPinnedPath = $pinnedPath
    }

    if ($state.InstallPath) {
        $buildRoot = Join-Path $state.InstallPath 'VC\Auxiliary\Build'
        $previewFile = Join-Path $buildRoot 'Microsoft.VCToolsVersion.Preview.txt'
        $defaultFile = Join-Path $buildRoot 'Microsoft.VCToolsVersion.v145.default.txt'
        if (-not (Test-Path -LiteralPath $defaultFile)) { $defaultFile = Join-Path $buildRoot 'Microsoft.VCToolsVersion.default.txt' }
        if (Test-Path -LiteralPath $previewFile) {
            $state.ToolsetMode = 'preview'
            try { $state.ToolsetVersion = ([string](Get-Content -LiteralPath $previewFile -Raw -ErrorAction Stop)).Trim() } catch { }
        } elseif (Test-Path -LiteralPath $defaultFile) {
            $state.ToolsetMode = 'stable-fallback'
            try { $state.ToolsetVersion = ([string](Get-Content -LiteralPath $defaultFile -Raw -ErrorAction Stop)).Trim() } catch { }
        } else {
            $state.ToolsetMode = 'unknown'
        }

        # Profile component detection (read-only vswhere -requires calls; the
        # readme profile costs about 23 invocations but changes nothing).
        $missingComponents = @()
        foreach ($component in @(Get-VsProfileComponents -Profile $Profile)) {
            if (-not (Test-VsComponentInstalled -Vswhere $vswhere -ComponentId $component)) { $missingComponents += $component }
        }
        $state.ProfileMissing = @($missingComponents)
        $state.ProfileComplete = [bool]($missingComponents.Count -eq 0)
        foreach ($component in $script:VsMfcComponents) {
            if (Test-VsComponentInstalled -Vswhere $vswhere -ComponentId $component) { $state.MfcPresent = $true; break }
        }
        $state.PreviewToolset = [bool]($state.ToolsetMode -eq 'preview')
        if (-not $state.PreviewToolset) {
            $state.PreviewToolset = Test-VsComponentInstalled -Vswhere $vswhere -ComponentId $script:VsPreviewToolsetComponent
        }
    }

    $state.Complete = [bool]($state.MsBuild -and $state.InstallPath -and $state.SdkPinned)
    $missingParts = @()
    if (-not $state.MsBuild) { $missingParts += 'MSBuild not found (C++ workload missing?)' }
    if (-not $state.InstallPath) { $missingParts += 'Visual Studio installation not found' }
    if (-not $state.SdkPinned) {
        if ($state.SdkVersions.Count -gt 0) {
            $missingParts += ("Windows SDK {0} not found (installed: {1})" -f $script:WindowsSdkPinnedVersion, ($state.SdkVersions -join ', '))
        } else {
            $missingParts += ("Windows SDK {0} not found" -f $script:WindowsSdkPinnedVersion)
        }
    }
    if ($state.InstallPath -and -not $state.ProfileComplete) {
        $profileMissingIds = @($state.ProfileMissing)
        $profileHint = (@($profileMissingIds | Select-Object -First 5) -join ', ')
        if ($profileMissingIds.Count -gt 5) { $profileHint = $profileHint + (' (+{0} more)' -f ($profileMissingIds.Count - 5)) }
        $missingParts += ("Visual Studio profile '{0}' is missing {1} component(s): {2}" -f $Profile, $profileMissingIds.Count, $profileHint)
    }
    if ($missingParts.Count -gt 0) { $state.Detail = ($missingParts -join '; ') }
    else { $state.Detail = 'C++ toolchain and Windows SDK look complete.' }
    return [pscustomobject]$state
}

function Get-NuGetState {
    param([string]$ToolsDir = '', [string]$RepoPath = '')
    $state = [ordered]@{ Exe = ''; Present = $false; PackagesPresent = $false; Detail = '' }
    if ($ToolsDir) {
        $candidate = Join-Path $ToolsDir 'nuget.exe'
        if (Test-Path -LiteralPath $candidate) { $state.Exe = $candidate }
    }
    if (-not $state.Exe) { $state.Exe = Find-PrereqCommandPath -Name 'nuget.exe' -Fallbacks @() }
    $state.Present = [bool]$state.Exe
    if ($RepoPath) {
        $packages = Join-Path $RepoPath 'packages\Microsoft.DXSDK.D3DX.9.29.952.8'
        $state.PackagesPresent = Test-Path -LiteralPath $packages
    }
    if (-not $state.Present) {
        $state.Detail = 'Not present yet; the build engine downloads it into ToolsDir.'
    } elseif (-not $state.PackagesPresent) {
        $state.Detail = 'CLI present; NuGet packages are restored on the first build.'
    } else {
        $state.Detail = 'CLI present; NuGet packages restored.'
    }
    return [pscustomobject]$state
}

function Get-VcpkgState {
    param([string]$RepoPath = '')
    $state = [ordered]@{
        RepoPresent       = $false
        Exe               = ''
        ExePresent        = $false
        InstalledDir      = $false
        CacheMarker       = $false
        Detail            = ''
    }
    if (-not $RepoPath -or -not (Test-Path -LiteralPath $RepoPath)) {
        $state.Detail = 'Source not staged yet; vcpkg is bootstrapped on the first build.'
        return [pscustomobject]$state
    }
    $state.RepoPresent = $true
    $exe = Join-Path $RepoPath 'vcpkg\vcpkg.exe'
    if (Test-Path -LiteralPath $exe) {
        $state.Exe = $exe
        $state.ExePresent = $true
    }
    $state.InstalledDir = Test-Path -LiteralPath (Join-Path $RepoPath 'vcpkg_installed')
    $state.CacheMarker = Test-Path -LiteralPath (Join-Path $RepoPath 'vcpkg_installed\x64-windows-static-md\include\luajit\lua.hpp')
    if ($state.CacheMarker) {
        $state.Detail = 'vcpkg dependency cache present (luajit header found).'
    } elseif ($state.ExePresent) {
        $state.Detail = 'vcpkg bootstrapped; dependencies are installed on the next build.'
    } else {
        $state.Detail = 'Will be bootstrapped from the source tree on the first build (needs network).'
    }
    return [pscustomobject]$state
}

function Get-PrerequisiteSpecs {
    <#
    .SYNOPSIS
      The prerequisite table shown in the Dependencies tab. Sizes are
      approximate first-install estimates in megabytes (download / installed).
    #>
    return @(
        [pscustomobject]@{
            Id = 'git'; Name = 'Git for Windows'; Required = $true
            DownloadMB = 65; InstallMB = 380
            Note = 'Needed to import/stamp the source tree and to clone a branch from the private repository.'
        }
        [pscustomobject]@{
            Id = 'python'; Name = 'Python 3 (x64)'; Required = $true
            DownloadMB = 28; InstallMB = 150
            Note = 'The repository packager (build.py) produces REX.7z / M2EX.7z.'
        }
        [pscustomobject]@{
            Id = 'sevenzip'; Name = '7-Zip'; Required = $true
            DownloadMB = 2; InstallMB = 5
            Note = 'Used for packaging and for the managed-copy game installs.'
        }
        [pscustomobject]@{
            Id = 'visual_studio'; Name = 'Visual Studio 2026 C++ toolchain + Windows SDK'; Required = $true
            DownloadMB = 4500; InstallMB = 15000
            Note = 'C++ desktop workload, v145 toolset and Windows SDK 10.0.26100.0 (minimal profile). The selected Visual Studio profile decides the actual component set and size; see Get-VisualStudioProfileEstimate. Unattended install can take 30-60 minutes and may request a reboot.'
        }
        [pscustomobject]@{
            Id = 'nuget'; Name = 'NuGet CLI'; Required = $false
            DownloadMB = 8; InstallMB = 8
            Note = 'Downloaded into the tools directory automatically by the build engine.'
        }
        [pscustomobject]@{
            Id = 'vcpkg'; Name = 'vcpkg + dependency cache'; Required = $false
            DownloadMB = 2500; InstallMB = 6000
            Note = 'Bootstrapped from the source tree on the first build. Sizes are rough: the dependency cache is built from source.'
        }
        [pscustomobject]@{
            Id = 'github_desktop'; Name = 'GitHub Desktop'; Required = $false
            DownloadMB = 270; InstallMB = 750
            Note = 'Optional: a GUI for cloning and browsing the private repository. It does not provide credentials to the build engine, which uses its own git.exe. Installed only when requested (-InstallOptionalTools github_desktop); never needed for a build.'
        }
    )
}

function Get-PrerequisiteStatus {
    <#
    .SYNOPSIS
      Detects every prerequisite and returns one row per component with
      Status present|missing|incomplete, version, path and detail text.
    .DESCRIPTION
      -Profile is passed to the Visual Studio detection: a found Visual Studio
      only reports Status 'present' when the selected profile's workload and
      component set is installed as well ('minimal' build-only or 'readme'
      repository-README parity). The github_desktop row is optional and never
      affects the required summary.
    #>
    param(
        [string]$RepoPath = '',
        [string]$ToolsDir = '',
        [ValidateSet('minimal', 'readme')][string]$Profile = 'minimal'
    )
    $onWindows = Test-PrerequisiteWindows
    $rows = @()
    foreach ($spec in @(Get-PrerequisiteSpecs)) {
        $row = [ordered]@{
            Id          = $spec.Id
            Name        = $spec.Name
            Required    = [bool]$spec.Required
            Status      = 'missing'
            Version     = ''
            Path        = ''
            Detail      = ''
            DownloadMB  = [long]$spec.DownloadMB
            InstallMB   = [long]$spec.InstallMB
            DownloadText = (Format-MegabyteSize -Megabytes ([long]$spec.DownloadMB))
            InstallText  = (Format-MegabyteSize -Megabytes ([long]$spec.InstallMB))
            Note        = [string]$spec.Note
        }
        switch ($spec.Id) {
            'git' {
                $path = if ($onWindows) { Find-PrereqCommandPath -Name 'git.exe' -Fallbacks @($script:GitDefaultPath) } else { Find-PrereqCommandPath -Name 'git.exe' -Fallbacks @() }
                if ($path) {
                    $row.Status = 'present'
                    $row.Path = $path
                    $row.Version = Get-ToolVersionText -FilePath $path -Arguments @('--version')
                    $row.Detail = 'Git is available.'
                } else {
                    $row.Detail = 'git.exe not found on PATH or in the default install location.'
                }
            }
            'python' {
                $path = ''
                if ($onWindows) {
                    $path = Find-PrereqCommandPath -Name 'py.exe' -Fallbacks @()
                    if (-not $path) { $path = Find-PrereqCommandPath -Name 'python.exe' -Fallbacks @() }
                } else {
                    $path = Find-PrereqCommandPath -Name 'python3' -Fallbacks @()
                }
                if ($path) {
                    $row.Path = $path
                    $version = Get-ToolVersionText -FilePath $path -Arguments @('--version')
                    $row.Version = $version
                    if ($version -match 'Python\s+3\.') {
                        $row.Status = 'present'
                        $row.Detail = 'Python 3 is available.'
                    } else {
                        $row.Status = 'incomplete'
                        $row.Detail = "Found '$version', but the packager needs Python 3."
                    }
                } else {
                    $row.Detail = 'py.exe/python.exe not found on PATH.'
                }
            }
            'sevenzip' {
                $path = ''
                if ($onWindows) {
                    $path = Find-PrereqCommandPath -Name '7z.exe' -Fallbacks @($script:SevenZipDefaultPath)
                } else {
                    $path = Find-PrereqCommandPath -Name '7z' -Fallbacks @()
                }
                if ($path) {
                    $row.Status = 'present'
                    $row.Path = $path
                    $row.Detail = '7-Zip is available.'
                } else {
                    $row.Detail = '7z.exe not found in the default install location or on PATH.'
                }
            }
            'visual_studio' {
                $vs = Get-VisualStudioState -Profile $Profile
                $row.Path = $vs.InstallPath
                $row.Version = $vs.Version
                if ($vs.Complete -and $vs.ProfileComplete) {
                    $row.Status = 'present'
                    $row.Detail = $vs.Detail.TrimEnd('.')
                    if ($vs.DisplayName) { $row.Detail = ('{0} ({1})' -f $row.Detail, $vs.DisplayName) }
                    if ($vs.ToolsetVersion) {
                        $row.Detail = ('{0}; toolset {1} ({2})' -f $row.Detail, $vs.ToolsetVersion, $vs.ToolsetMode)
                    }
                } elseif ($vs.Found -or $vs.InstallPath) {
                    $row.Status = 'incomplete'
                    $row.Detail = $vs.Detail
                } else {
                    $row.Detail = $vs.Detail
                }
            }
            'nuget' {
                $nuget = Get-NuGetState -ToolsDir $ToolsDir -RepoPath $RepoPath
                $row.Path = $nuget.Exe
                if ($nuget.Present) { $row.Status = 'present' } else { $row.Status = 'missing' }
                $row.Detail = $nuget.Detail
            }
            'vcpkg' {
                $vcpkg = Get-VcpkgState -RepoPath $RepoPath
                $row.Path = $vcpkg.Exe
                if ($vcpkg.CacheMarker -or $vcpkg.ExePresent) { $row.Status = 'present' } elseif ($vcpkg.RepoPresent) { $row.Status = 'incomplete' } else { $row.Status = 'missing' }
                $row.Detail = $vcpkg.Detail
            }
            'github_desktop' {
                $desktop = Get-GitHubDesktopState
                $row.Path = $desktop.Path
                $row.Version = $desktop.Version
                if ($desktop.Present) { $row.Status = 'present' } else { $row.Status = 'missing' }
                $row.Detail = $desktop.Detail
            }
        }
        if ($row.Status -eq 'present' -and -not $row.Detail) { $row.Detail = 'Present.' }
        $rows += [pscustomobject]$row
    }
    return $rows
}

function Format-MegabyteSize {
    param([long]$Megabytes)
    if ($Megabytes -le 0) { return '0 MB' }
    if ($Megabytes -ge 1024) { return ('{0:N1} GB' -f ($Megabytes / 1024)) }
    return ('{0:N0} MB' -f $Megabytes)
}

function Get-PrerequisiteSummary {
    <#
    .SYNOPSIS
      Aggregates the prerequisite rows: what is missing, and the approximate
      download/installed bytes needed to install it.
    #>
    param([Parameter(Mandatory = $true)]$Status)
    $rows = @($Status)
    $missingRequired = @($rows | Where-Object { $_.Required -and $_.Status -ne 'present' })
    $missingOptional = @($rows | Where-Object { (-not $_.Required) -and $_.Status -ne 'present' })
    $downloadMb = [long]0
    $installMb = [long]0
    foreach ($row in @($missingRequired + $missingOptional)) {
        $downloadMb += [long]$row.DownloadMB
        $installMb += [long]$row.InstallMB
    }
    return [pscustomobject]@{
        AllRequiredPresent = ($missingRequired.Count -eq 0)
        MissingRequired    = $missingRequired
        MissingOptional    = $missingOptional
        DownloadMB         = $downloadMb
        InstallMB          = $installMb
        DownloadText       = (Format-MegabyteSize -Megabytes $downloadMb)
        InstallText        = (Format-MegabyteSize -Megabytes $installMb)
        Note               = 'Estimates only: actual download/installed sizes depend on Microsoft and tool feeds, caches and the selected Visual Studio channel.'
    }
}

function Test-IsElevatedSession {
    <#
    .SYNOPSIS
      True when the current process runs with an administrator token.
    #>
    if (-not (Test-PrerequisiteWindows)) { return $false }
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function New-PrerequisiteInstallArguments {
    <#
    .SYNOPSIS
      Argument list for the existing provisioner in -PrerequisitesOnly mode.
    .DESCRIPTION
      -VsProfile, -ModifyExistingVs and -InstallOptionalTools are forwarded to
      the provisioner's optional switches (all additive; the provisioner defaults
      to the minimal profile and no optional tools when they are omitted).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ProvisionScript,
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string]$PipelineRoot,
        [Parameter(Mandatory = $true)][string]$ToolsDir,
        [string]$DownloadCache = '',
        [ValidateSet('Stable', 'Insiders')][string]$VsChannel = 'Stable',
        [ValidateSet('minimal', 'readme')][string]$VsProfile = 'minimal',
        [switch]$ModifyExistingVs,
        [string[]]$InstallOptionalTools = @(),
        [Parameter(Mandatory = $true)][string]$PreflightReportPath
    )
    if (-not (Test-Path -LiteralPath $ProvisionScript)) { throw "build engine not found: $ProvisionScript" }
    $arguments = @(
        '-PrerequisitesOnly',
        '-RepoPath', $RepoPath,
        '-PipelineRoot', $PipelineRoot,
        '-ToolsDir', $ToolsDir,
        '-VsChannel', $VsChannel,
        '-VsProfile', $VsProfile,
        '-PreflightReportPath', $PreflightReportPath
    )
    if ($DownloadCache) { $arguments += @('-DownloadCache', $DownloadCache) }
    if ($ModifyExistingVs) { $arguments += @('-ModifyExistingVs') }
    $optionalTools = @($InstallOptionalTools | Where-Object { $_ })
    if ($optionalTools.Count -gt 0) { $arguments += @('-InstallOptionalTools', ($optionalTools -join ',')) }
    return $arguments
}

function Start-PrerequisiteInstall {
    <#
    .SYNOPSIS
      Starts the provisioner with -PrerequisitesOnly in the background and
      returns a Runner object (stdout/stderr streamed to the given files).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ProvisionScript,
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string]$PipelineRoot,
        [Parameter(Mandatory = $true)][string]$ToolsDir,
        [string]$DownloadCache = '',
        [ValidateSet('Stable', 'Insiders')][string]$VsChannel = 'Stable',
        [ValidateSet('minimal', 'readme')][string]$VsProfile = 'minimal',
        [switch]$ModifyExistingVs,
        [string[]]$InstallOptionalTools = @(),
        [Parameter(Mandatory = $true)][string]$PreflightReportPath,
        [Parameter(Mandatory = $true)][string]$StdOutPath,
        [Parameter(Mandatory = $true)][string]$StdErrPath,
        [string]$WorkingDirectory = '',
        $Tag
    )
    $arguments = New-PrerequisiteInstallArguments -ProvisionScript $ProvisionScript -RepoPath $RepoPath `
        -PipelineRoot $PipelineRoot -ToolsDir $ToolsDir -DownloadCache $DownloadCache `
        -VsChannel $VsChannel -VsProfile $VsProfile -ModifyExistingVs:$ModifyExistingVs `
        -InstallOptionalTools $InstallOptionalTools -PreflightReportPath $PreflightReportPath
    return Start-EngineScriptProcess -Name 'prerequisites' -ScriptPath $ProvisionScript -ScriptArguments $arguments `
        -StdOutPath $StdOutPath -StdErrPath $StdErrPath -WorkingDirectory $WorkingDirectory `
        -Environment @{ GIT_TERMINAL_PROMPT = '0' } -Tag $Tag
}

function Read-PreflightReport {
    <#
    .SYNOPSIS
      Reads the JSON report written by provision-and-build.ps1 -PreflightReportPath.
    .DESCRIPTION
      Existing fields keep their meaning. GithubDesktop exposes the report's
      top-level github_desktop object (ok/path/version); it is optional and
      never affects Ok/Missing.
    #>
    param([string]$Path)
    $result = [pscustomobject]@{
        Loaded        = $false
        Ok            = $false
        Missing       = @()
        Checks        = $null
        GeneratedUtc  = ''
        Mode          = ''
        GithubDesktop = $null
        Error         = ''
    }
    if (-not $Path) { $result.Error = 'no report path'; return $result }
    if (-not (Test-Path -LiteralPath $Path)) { $result.Error = "report not found: $Path"; return $result }
    try {
        $json = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $Path -Raw -ErrorAction Stop) -ErrorAction Stop
        $result.Loaded = $true
        $result.Ok = [bool]$json.ok
        if ($json.missing) { $result.Missing = @($json.missing) }
        $result.Checks = $json.checks
        if ($json.generated_utc) { $result.GeneratedUtc = [string]$json.generated_utc }
        if ($json.mode) { $result.Mode = [string]$json.mode }
        if ($json.github_desktop) { $result.GithubDesktop = $json.github_desktop }
    } catch {
        $result.Error = $_.Exception.Message
    }
    return $result
}
