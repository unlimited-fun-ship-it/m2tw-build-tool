#Requires -Version 5.1
<#
.SYNOPSIS
  Settings and build-output retention helpers for the M2TW Windows build manager.

.DESCRIPTION
  This module is dot-sourced by windows/M2TW-Build-Manager.ps1. It owns:

    * the per-user settings file
      %APPDATA%\M2TW-Build-Manager\settings.json
      (override the directory with M2TW_WINDOWS_MANAGER_CONFIG_DIR or pass -Path/-Root
      explicitly; tests use explicit paths under a temporary directory);
    * defensive loading: a broken settings file never stops the GUI, the defaults
      are used and a warning is returned instead;
    * the build-output retention helpers used by the Storage tab (list the run
      directories under <PipelineRoot>\outbox, decide which ones to keep);
    * pure build-orchestration helpers shared with the tests: the managed-clone
      vs local-clone source plan, the source staging helper script/arguments,
      the stage-log commit parser and the build-engine argument list.

  Nothing here talks to Windows-only APIs until a path needs one, so the pure
  helpers (defaults, merge, normalisation, retention planning, size formatting,
  source planning, stage script/arguments, engine argument lists) can be
  exercised on any platform by windows/tests/validate.ps1.

.NOTES
  Part of the M2TW build tool (Windows-only, no VM/SSH). PowerShell 5.1+.
#>

function Test-HostIsWindows {
    # Deliberately avoids $IsWindows (Windows PowerShell 5.1 does not define it).
    if ($env:OS -eq 'Windows_NT') { return $true }
    try { return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) } catch { return $false }
}

function Get-SettingsDirectory {
    <#
    .SYNOPSIS
      Returns the per-user directory that stores settings.json and installs.json.
    #>
    param([string]$Root = '')
    if ($Root) { return [IO.Path]::GetFullPath($Root) }
    if ($env:M2TW_WINDOWS_MANAGER_CONFIG_DIR) { return [IO.Path]::GetFullPath($env:M2TW_WINDOWS_MANAGER_CONFIG_DIR) }
    if ($env:APPDATA) { return (Join-Path $env:APPDATA 'M2TW-Build-Manager') }
    # Fallback keeps the cross-platform tests and self-test usable on non-Windows hosts.
    $base = ''
    if ($env:XDG_CONFIG_HOME) { $base = $env:XDG_CONFIG_HOME }
    elseif ($env:HOME) { $base = Join-Path $env:HOME '.config' }
    else { $base = [IO.Path]::GetTempPath() }
    return (Join-Path $base 'M2TW-Build-Manager')
}

function Get-SettingsFilePath {
    param([string]$Root = '')
    return (Join-Path (Get-SettingsDirectory -Root $Root) 'settings.json')
}

function Get-PreferredDriveLetter {
    <#
    .SYNOPSIS
      Prefer F: (the pipeline's documented build volume) when it exists, else the
      Windows system drive. Used only for the default paths of a fresh install.
    #>
    if (Test-Path -LiteralPath 'F:\') { return 'F:' }
    if ($env:SystemDrive) { return ([string]$env:SystemDrive).TrimEnd('\') }
    return 'C:'
}

function Get-DefaultInstallRoot {
    <#
    .SYNOPSIS
      Default parent directory for managed-copy game installs.
    #>
    if ($env:LOCALAPPDATA) { return (Join-Path $env:LOCALAPPDATA 'M2TW-Build-Manager\installs') }
    return (Join-Path (Get-SettingsDirectory) 'installs')
}

function Get-DefaultSettings {
    <#
    .SYNOPSIS
      Complete default settings tree. Save-ManagerSettings persists this shape in
      %APPDATA%\M2TW-Build-Manager\settings.json.
    #>
    $drive = Get-PreferredDriveLetter
    # Plain string composition (not Join-Path) so the defaults can also be
    # produced while cross-platform tests run on a host without Windows drives.
    $programData = ''
    if ($env:ProgramData) { $programData = ([string]$env:ProgramData).TrimEnd('\') } else { $programData = ('{0}\ProgramData' -f $drive) }
    return [ordered]@{
        schema             = 1
        # Override for pipeline\guest\provision-and-build.ps1; empty = auto-discover
        # relative to this windows\ directory.
        EngineScriptPath   = ''
        RepoPath           = ('{0}\m2tw' -f $drive)
        # v0.0028: tool-managed BARE git repository holding LOCAL branches
        # (created/merged in the Branches tab).  Local only: never pushed.
        BranchRepoPath     = ('{0}\m2tw-branches' -f $drive)
        PipelineRoot       = ('{0}\m2tw-ci' -f $drive)
        ToolsDir           = ('{0}\tools' -f $drive)
        DownloadCache      = ('{0}\m2tw-ci\cache' -f $programData)
        ManagedInstallRoot = ''
        # Source selection: zip | folder | branch. The default is the managed
        # clone of the private repository branch 2022: every Build fetches the
        # latest commit first (UpdateSourceBeforeBuild), unless the user picks
        # their own local clone below.
        SourceMode         = 'branch'
        # branch source: managed = the tool owns the clone at RepoPath and
        # fetches/checks it out; local = the user owns the clone at
        # LocalClonePath and the tool NEVER fetches/checks out/cleans it.
        SourceRepoMode     = 'managed'
        LocalClonePath     = ''
        SourceZip          = ''
        SourceDir          = ''
        SourceRepoUrl      = 'https://github.com/<owner>/<game-repo>.git'
        SourceBranch       = '2022'
        BranchList         = @()
        UpdateSourceBeforeBuild = $true
        # UI config values: Fast | Debug | Release | Bench | Retail (the five
        # upstream MSBuild configurations; Fast/Bench are packaged by the native
        # zip packager because upstream build.py cannot select them).
        # Engine target: rex | m2ex | all.
        Config             = 'Release'
        Target             = 'all'
        # Visual Studio 2026 setup: Stable|Insiders is used only by the minimal
        # profile; the README-parity profile installs the Insiders channel.
        VsChannel          = 'Stable'
        # '' = ask on first prerequisite install | minimal | readme
        VsProfile          = ''
        # ask|never: whether to ask before modifying an already-installed Visual
        # Studio for the chosen profile. The explicit Apply button always works.
        VsProfilePrompt    = 'ask'
        SkipPrereqInstall  = $false
        ForceSourceCopy    = $false
        # Storage tab: keep the newest N run directories under <PipelineRoot>\outbox.
        KeepOutputDirs     = 2
        # Games tab.
        InstallAfterBuild  = $false
        AllowSteamWrites   = $false
        InstallTargets     = [ordered]@{ rex = ''; m2ex = '' }
        BaseCopySources    = [ordered]@{ rex = ''; m2ex = '' }
        ExtraGameRoots     = @()
        Window             = [ordered]@{ Width = 1080; Height = 780 }
    }
}

function ConvertTo-SettingsTree {
    <#
    .SYNOPSIS
      Converts arbitrary JSON output (PSCustomObject / arrays) into ordered
      dictionaries so it can be merged with the defaults tree.
    #>
    param([Parameter(Mandatory = $false)]$InputObject)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $result = [ordered]@{}
        foreach ($key in @($InputObject.Keys)) {
            $result[[string]$key] = ConvertTo-SettingsTree -InputObject $InputObject[$key]
        }
        return $result
    }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $result = [ordered]@{}
        foreach ($prop in $InputObject.PSObject.Properties) {
            $result[$prop.Name] = ConvertTo-SettingsTree -InputObject $prop.Value
        }
        return $result
    }
    if (($InputObject -is [System.Collections.IEnumerable]) -and ($InputObject -isnot [string])) {
        $items = @()
        foreach ($item in $InputObject) { $items += ,(ConvertTo-SettingsTree -InputObject $item) }
        return ,$items
    }
    return $InputObject
}

function Merge-SettingsTree {
    <#
    .SYNOPSIS
      Recursively merges persisted overrides over the defaults. Unknown keys from
      the file are preserved (forward compatibility across tool versions).
    #>
    param(
        [Parameter(Mandatory = $true)]$Defaults,
        [Parameter(Mandatory = $false)]$Overrides
    )
    $result = [ordered]@{}
    if ($Defaults -is [System.Collections.IDictionary]) {
        foreach ($key in @($Defaults.Keys)) { $result[[string]$key] = $Defaults[$key] }
    }
    if ($null -eq $Overrides) { return $result }
    if (-not ($Overrides -is [System.Collections.IDictionary])) { return $result }
    foreach ($key in @($Overrides.Keys)) {
        $value = $Overrides[$key]
        if ($null -eq $value) { continue }
        $hasDefault = $false
        if ($Defaults -is [System.Collections.IDictionary]) { $hasDefault = @($Defaults.Keys) -contains $key }
        if ($hasDefault -and ($Defaults[$key] -is [System.Collections.IDictionary]) -and ($value -is [System.Collections.IDictionary])) {
            $result[$key] = Merge-SettingsTree -Defaults $Defaults[$key] -Overrides $value
        } else {
            $result[$key] = $value
        }
    }
    return $result
}

function Normalize-ManagerSettings {
    <#
    .SYNOPSIS
      Coerces a merged settings tree into the shape the GUI expects (valid enum
      values, clamped retention count, boolean flags, nested per-game maps).
    #>
    param([Parameter(Mandatory = $false)]$Settings)
    $defaults = Get-DefaultSettings
    $merged = Merge-SettingsTree -Defaults $defaults -Overrides $Settings

    foreach ($key in @(
            'EngineScriptPath', 'RepoPath', 'BranchRepoPath', 'PipelineRoot', 'ToolsDir', 'DownloadCache',
            'ManagedInstallRoot', 'SourceZip', 'SourceDir', 'SourceRepoUrl', 'SourceBranch',
            'LocalClonePath', 'SourceRepoMode', 'VsChannel', 'VsProfile', 'VsProfilePrompt',
            'Config', 'Target', 'SourceMode')) {
        if ($null -ne $merged[$key]) { $merged[$key] = ([string]$merged[$key]).Trim() }
    }

    if ($merged.SourceMode -notin @('zip', 'folder', 'branch')) { $merged.SourceMode = 'branch' }
    if ($merged.SourceRepoMode -notin @('managed', 'local')) { $merged.SourceRepoMode = 'managed' }
    if ($merged.VsProfile -notin @('', 'minimal', 'readme')) { $merged.VsProfile = '' }
    if ($merged.VsProfilePrompt -notin @('ask', 'never')) { $merged.VsProfilePrompt = 'ask' }
    if ($merged.Config -notin @('Fast', 'Debug', 'Release', 'Bench', 'Retail')) { $merged.Config = 'Release' }
    if ($merged.Target -notin @('rex', 'm2ex', 'all')) { $merged.Target = 'all' }
    if ($merged.VsChannel -notin @('Stable', 'Insiders')) { $merged.VsChannel = 'Stable' }

    $keep = 0
    if (-not [int]::TryParse([string]$merged.KeepOutputDirs, [ref]$keep)) { $keep = 0 }
    if ($keep -lt 1) { $keep = [int]$defaults.KeepOutputDirs }
    if ($keep -gt 100) { $keep = 100 }
    $merged.KeepOutputDirs = $keep

    foreach ($flag in @('AllowSteamWrites', 'InstallAfterBuild', 'ForceSourceCopy', 'SkipPrereqInstall', 'UpdateSourceBeforeBuild')) {
        $merged[$flag] = [bool]$merged[$flag]
    }

    if (-not $merged.SourceRepoUrl) { $merged.SourceRepoUrl = [string]$defaults.SourceRepoUrl }
    if (-not $merged.SourceBranch) { $merged.SourceBranch = [string]$defaults.SourceBranch }

    $branches = @()
    foreach ($item in @($merged.BranchList)) {
        $name = ([string]$item).Trim()
        if ($name) { $branches += $name }
    }
    $merged.BranchList = $branches

    $roots = @()
    foreach ($item in @($merged.ExtraGameRoots)) {
        $root = ([string]$item).Trim()
        if ($root) { $roots += $root }
    }
    $merged.ExtraGameRoots = $roots

    foreach ($name in @('InstallTargets', 'BaseCopySources')) {
        $value = $merged[$name]
        $tree = [ordered]@{ rex = ''; m2ex = '' }
        if ($value -is [System.Collections.IDictionary]) {
            foreach ($game in @('rex', 'm2ex')) {
                if ((@($value.Keys) -contains $game) -and ($null -ne $value[$game])) {
                    $tree[$game] = ([string]$value[$game]).Trim()
                }
            }
        }
        $merged[$name] = $tree
    }

    $window = $merged.Window
    $width = 1080
    $height = 780
    if ($window -is [System.Collections.IDictionary]) {
        try { $width = [int]$window.Width } catch { $width = 1080 }
        try { $height = [int]$window.Height } catch { $height = 780 }
    }
    if ($width -lt 900) { $width = 900 }
    if ($height -lt 600) { $height = 600 }
    $merged.Window = [ordered]@{ Width = $width; Height = $height }

    return $merged
}

function Read-ManagerSettings {
    <#
    .SYNOPSIS
      Loads settings.json, merging it over the defaults. Never throws: a missing
      or malformed file yields the defaults plus a Warning string.
    .OUTPUTS
      PSCustomObject with Settings (ordered dict), Path, Loaded (bool), Warning.
    #>
    param([string]$Path = '')
    if (-not $Path) { $Path = Get-SettingsFilePath }
    $state = [pscustomobject]@{
        Settings = (Normalize-ManagerSettings -Settings (Get-DefaultSettings))
        Path     = $Path
        Loaded   = $false
        Warning  = ''
    }
    if (-not (Test-Path -LiteralPath $Path)) { return $state }
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
        if ($raw -and $raw.Trim()) {
            $parsed = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
            $tree = ConvertTo-SettingsTree -InputObject $parsed
            $state.Settings = Normalize-ManagerSettings -Settings $tree
            $state.Loaded = $true
        }
    } catch {
        $state.Warning = "settings file could not be read ($($_.Exception.Message)); using defaults"
    }
    return $state
}

function Save-ManagerSettings {
    <#
    .SYNOPSIS
      Persists settings atomically (write temp file, then move over the target).
    #>
    param(
        [Parameter(Mandatory = $true)]$Settings,
        [string]$Path = ''
    )
    if (-not $Path) { $Path = Get-SettingsFilePath }
    $normalized = Normalize-ManagerSettings -Settings $Settings
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = $normalized | ConvertTo-Json -Depth 10
    $temp = "$Path.tmp-$([guid]::NewGuid().ToString('N'))"
    Set-Content -LiteralPath $temp -Value $json -Encoding UTF8
    Move-Item -LiteralPath $temp -Destination $Path -Force
    return $Path
}

function Get-FreeDiskBytes {
    <#
    .SYNOPSIS
      Free bytes on the volume that contains Path (0 when it cannot be known).
    #>
    param([string]$Path)
    if (-not $Path) { return [long]0 }
    try {
        $full = [IO.Path]::GetFullPath($Path)
        $root = [IO.Path]::GetPathRoot($full)
        if (-not $root) { return [long]0 }
        $drive = New-Object System.IO.DriveInfo($root)
        return [long]$drive.AvailableFreeSpace
    } catch { return [long]0 }
}

function Format-ByteSize {
    param([long]$Bytes)
    if ($Bytes -le 0) { return '0 B' }
    if ($Bytes -ge 1GB) { return ('{0:N1} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return ("$Bytes B")
}

# --------------------------------------------------------------------------
# Build source / Visual Studio profile helpers (pure; cross-platform tested)
# --------------------------------------------------------------------------

function Get-RepositoryReadmeUrl {
    <#
    .SYNOPSIS
      The m2tw repository README the "Repository README parity" Visual Studio
      profile attempts to mirror (upstream may change, so this is an attempt).
    #>
    return 'https://github.com/<owner>/<game-repo>/blob/2022/README.md'
}

function Get-VsProfileDisplayValues {
    <#
    .SYNOPSIS
      Labels of the Visual Studio profile combo box. The two profile names are
      user-visible contract: "Minimal build-only" and "Repository README parity".
    #>
    return @('Ask me', 'Minimal build-only', 'Repository README parity')
}

function Get-VsProfileDisplayName {
    param([string]$Profile)
    if ($Profile -eq 'minimal') { return 'Minimal build-only' }
    if ($Profile -eq 'readme') { return 'Repository README parity' }
    return 'Ask me'
}

function Get-VsProfileKeyFromDisplay {
    param([string]$Display)
    if ($Display -eq 'Minimal build-only') { return 'minimal' }
    if ($Display -eq 'Repository README parity') { return 'readme' }
    return ''
}

function Get-BuildSourcePlan {
    <#
    .SYNOPSIS
      Pure decision for a build: stage the managed clone first (fetch the latest
      branch commit), build from an existing repo, or report that the source is
      not available yet (dry runs never fetch).

    .DESCRIPTION
      Rules:
        * source mode zip/folder: nothing is staged here (the engine imports it).
        * branch + managed: Build fetches/checks out the selected branch first
          when UpdateSourceBeforeBuild is on; a dry run NEVER fetches.
        * branch + local: build as-is from the user's own clone at
          LocalClonePath; the manager NEVER fetches/checks out/cleans it.
    .OUTPUTS
      PSCustomObject with Mode, RepoPath (path the engine should build from),
      StageManagedClone, BuildFromExisting, FetchBeforeBuild, Commit,
      NeedSourceMessage and Note.
    #>
    param(
        [string]$SourceMode = 'branch',
        [string]$SourceRepoMode = 'managed',
        [bool]$UpdateSourceBeforeBuild = $true,
        [string]$SourceBranch = '2022',
        [string]$RepoPath = '',
        [string]$LocalClonePath = '',
        [bool]$RepoHasGit = $false,
        [bool]$LocalCloneHasGit = $true,
        [bool]$DryRun = $false
    )
    $plan = [ordered]@{
        Mode              = 'branch'
        RepoPath          = $RepoPath
        StageManagedClone = $false
        BuildFromExisting = $false
        FetchBeforeBuild  = $false
        Commit            = ''
        NeedSourceMessage = ''
        Note              = ''
    }
    if (-not $UpdateSourceBeforeBuild) { $UpdateSourceBeforeBuild = $false }

    if ($SourceMode -eq 'zip' -or $SourceMode -eq 'folder') {
        $plan.Mode = $SourceMode
        return [pscustomobject]$plan
    }

    $plan.Mode = 'branch'
    if ($SourceRepoMode -eq 'local') {
        $plan.RepoPath = $LocalClonePath
        $plan.BuildFromExisting = $true
        $plan.Note = 'local clone: you manage git updates yourself; the manager never fetches, checks out, resets or cleans it'
        if (-not $LocalClonePath) {
            $plan.NeedSourceMessage = 'No local clone folder is configured. Choose "Local clone..." on the Build tab (or use the managed clone / zip / folder source).'
        } elseif (-not $LocalCloneHasGit) {
            $plan.NeedSourceMessage = ('The local clone folder does not look like a git clone (no .git folder): ' + $LocalClonePath + '. Choose another folder, or use the managed clone / zip / folder source.')
        }
        return [pscustomobject]$plan
    }

    $plan.RepoPath = $RepoPath
    $plan.BuildFromExisting = $true
    if ($DryRun) {
        $plan.Note = 'dry run: the managed clone is never fetched or updated by a dry run'
        if (-not $RepoHasGit) {
            $plan.NeedSourceMessage = ('A dry run never fetches. A real Build first clones/updates the managed clone from branch ' + $SourceBranch + ', then builds it. Run Build once, choose "Local clone...", or use the zip/folder source.')
        }
        return [pscustomobject]$plan
    }
    if ($UpdateSourceBeforeBuild) {
        $plan.StageManagedClone = $true
        $plan.FetchBeforeBuild = $true
        $plan.Note = ('managed clone: the tool fetches the latest ' + $SourceBranch + ' commit before every build')
    } else {
        $plan.Note = 'managed clone: "update before build" is off, so the existing clone is built as-is'
        if (-not $RepoHasGit) {
            $plan.NeedSourceMessage = ('The managed clone does not exist yet and "Update the managed clone before building" is off. Enable it, choose "Local clone...", or use the zip/folder source.')
        }
    }
    return [pscustomobject]$plan
}

function New-SourceStageScriptText {
    <#
    .SYNOPSIS
      Text of the helper script that prepares the managed clone: set the
      upstream checkout hygiene (core.autocrlf=false before cloning and
      persisted in the clone, core.longpaths=true), fetch the selected branch,
      force-checkout it, clean untracked files and print the previous/new HEAD
      commit. Runs as a separate elevated child PowerShell. A local clone is
      never passed through this helper.
    #>
    return @'
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$GitExe,
    [Parameter(Mandatory = $true)][string]$RepoPath,
    [Parameter(Mandatory = $true)][string]$RepoUrl,
    [Parameter(Mandatory = $true)][string]$Branch,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
function Fail([string]$Message) {
    Write-Host ''
    Write-Host ('STAGE_FAILED: ' + $Message)
    exit 1
}
function Set-RepoCheckoutHygiene {
    # The upstream repository mixes CRLF and LF on purpose and .gitattributes
    # pins the files that care: git must not do line-ending conversion.
    Write-Host 'ensuring checkout hygiene: core.autocrlf=false, core.longpaths=true'
    & $GitExe -C $RepoPath config core.autocrlf false
    if ($LASTEXITCODE -ne 0) { Fail ('git config core.autocrlf failed (exit ' + $LASTEXITCODE + ')') }
    & $GitExe -C $RepoPath config core.longpaths true
    if ($LASTEXITCODE -ne 0) { Write-Host ('WARNING: git config core.longpaths failed (exit ' + $LASTEXITCODE + ')') }
}
function Get-RepoHead {
    $head = ((& $GitExe -C $RepoPath rev-parse HEAD 2>$null | Out-String).Trim())
    if ($LASTEXITCODE -ne 0) { return '' }
    return $head
}
function Format-ShortHash([string]$Hash) {
    if (-not $Hash) { return 'unknown' }
    if ($Hash.Length -le 12) { return $Hash }
    return $Hash.Substring(0, 12)
}
try {
    if (-not (Test-Path -LiteralPath $GitExe)) { Fail ('git not found: ' + $GitExe) }
    $gitDirectory = Join-Path $RepoPath '.git'
    if (Test-Path -LiteralPath $gitDirectory) {
        Set-RepoCheckoutHygiene
        $oldHead = Get-RepoHead
        if ($oldHead) { Write-Host ('source HEAD before update: ' + $oldHead) }
        else { Write-Host 'source HEAD before update: unknown (the clone has no HEAD yet)' }
        # v0.0028: a local branch is staged from the local branch repository
        # (BranchRepoPath), a remote branch from the source repository URL.
        # Keep the managed clone's origin pointing at the effective source.
        $currentUrl = ((& $GitExe -C $RepoPath remote get-url origin 2>$null | Out-String).Trim())
        $urlExit = $LASTEXITCODE
        if ($urlExit -ne 0 -or -not $currentUrl) {
            & $GitExe -C $RepoPath remote add origin $RepoUrl
            if ($LASTEXITCODE -ne 0) { Fail ('git remote add origin failed (exit ' + $LASTEXITCODE + ')') }
        } elseif ($currentUrl -ne $RepoUrl) {
            Write-Host ('updating origin URL to ' + $RepoUrl)
            & $GitExe -C $RepoPath remote set-url origin $RepoUrl
            if ($LASTEXITCODE -ne 0) { Fail ('git remote set-url origin failed (exit ' + $LASTEXITCODE + ')') }
        }
        Write-Host ('fetching origin/' + $Branch + ' ...')
        & $GitExe -C $RepoPath fetch --force --no-tags --prune origin ('+refs/heads/{0}:refs/remotes/origin/{0}' -f $Branch)
        if ($LASTEXITCODE -ne 0) { Fail ('git fetch failed (exit ' + $LASTEXITCODE + '); if this is an authentication error sign in to GitHub (Git Credential Manager or ''gh auth login'') and retry') }
        & $GitExe -C $RepoPath checkout -f -B $Branch ('origin/' + $Branch)
        if ($LASTEXITCODE -ne 0) { Fail ('git checkout failed (exit ' + $LASTEXITCODE + ')') }
        & $GitExe -C $RepoPath clean -fdq
        if ($LASTEXITCODE -ne 0) { Write-Host ('WARNING: git clean failed (exit ' + $LASTEXITCODE + ')') }
        $newHead = Get-RepoHead
        if (-not $newHead) { Fail ('cannot resolve HEAD in ' + $RepoPath) }
        if ($oldHead -eq $newHead) {
            Write-Host ('source already at ' + $newHead)
        } elseif ($oldHead) {
            Write-Host ('source updated ' + (Format-ShortHash $oldHead) + ' -> ' + (Format-ShortHash $newHead))
        } else {
            Write-Host ('source now at ' + $newHead)
        }
    } else {
        if (Test-Path -LiteralPath $RepoPath) {
            $existing = @(Get-ChildItem -LiteralPath $RepoPath -Force -ErrorAction SilentlyContinue)
            if ($existing.Count -gt 0) {
                $looksLikeSource = (Test-Path -LiteralPath (Join-Path $RepoPath 'romans.sln')) -or (Test-Path -LiteralPath (Join-Path $RepoPath 'medieval2.sln'))
                if (-not $looksLikeSource) { Fail ('repo path exists, is not a git clone and does not look like an m2tw source tree: ' + $RepoPath) }
                if (-not $Force) { Fail ('repo path is not empty: ' + $RepoPath + ' (enable the Force checkbox to replace it)') }
                Write-Host ('removing the previous source tree (Force): ' + $RepoPath)
                Remove-Item -LiteralPath $RepoPath -Recurse -Force
            }
        }
        $parent = Split-Path -Parent $RepoPath
        if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        Write-Host ('cloning ' + $RepoUrl + ' (branch ' + $Branch + ') -> ' + $RepoPath)
        Write-Host 'the first clone downloads several GB; later runs only fetch changes'
        & $GitExe -c core.autocrlf=false clone --progress --no-tags --branch $Branch --single-branch $RepoUrl $RepoPath
        if ($LASTEXITCODE -ne 0) { Fail ('git clone failed (exit ' + $LASTEXITCODE + '); check network access and GitHub credentials for the private repository') }
        Set-RepoCheckoutHygiene
    }
    $head = Get-RepoHead
    if (-not $head) { Fail ('cannot resolve HEAD in ' + $RepoPath) }
    Write-Host ('commit: ' + $head)
    Write-Host 'STAGE_OK'
    exit 0
} catch {
    Fail $_.Exception.Message
}
'@
}

function New-SourceStageArgumentList {
    <#
    .SYNOPSIS
      Argument list for the managed-clone staging helper script.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string]$RepoUrl,
        [Parameter(Mandatory = $true)][string]$Branch,
        [bool]$Force = $false
    )
    $arguments = @('-GitExe', $GitExe, '-RepoPath', $RepoPath, '-RepoUrl', $RepoUrl, '-Branch', $Branch)
    if ($Force) { $arguments += '-Force' }
    return $arguments
}

function Get-StagedCommitFromText {
    <#
    .SYNOPSIS
      Parses the new HEAD commit from the staging helper output ("commit: <sha>",
      "source updated <old> -> <new>" or "source already at <sha>"). Returns ''
      when no 40-hex commit is printed.
    #>
    param([string]$Text)
    if (-not $Text) { return '' }
    $patterns = @(
        '(?im)^\s*commit:\s*([0-9a-f]{40})\s*$',
        '(?im)^\s*source updated\s+[0-9a-f]{4,40}\s*->\s*([0-9a-f]{40})\s*$',
        '(?im)^\s*source already at\s+([0-9a-f]{40})\s*$'
    )
    foreach ($pattern in $patterns) {
        $match = [regex]::Match($Text, $pattern)
        if ($match.Success) { return $match.Groups[1].Value }
    }
    return ''
}

function New-BuildEngineArgumentList {
    <#
    .SYNOPSIS
      Pure argument list for pipeline\guest\provision-and-build.ps1 in the
      normal build/dry-run flow (source zip/folder, managed branch clone or the
      user's local clone). Appends -Commit only for a fetched managed-clone
      HEAD, -VsProfile when a profile was chosen, and the existing flags.
    #>
    param(
        [Parameter(Mandatory = $true)]$Settings,
        [Parameter(Mandatory = $true)]
        [ValidateSet('Fast', 'Debug', 'Release', 'Bench', 'Retail')][string]$UiConfig,
        [Parameter(Mandatory = $true)][string]$Target,
        [Parameter(Mandatory = $true)][string]$RunId,
        [Parameter(Mandatory = $true)][string]$ReportPath,
        [switch]$CheckOnly,
        [string]$Commit = ''
    )
    # All five configurations are passed to the engine truthfully: the engine
    # resolves the package mode (Fast/Bench -> native zip packager).
    $engineConfig = $UiConfig
    $sourceMode = [string]$Settings['SourceMode']
    $sourceRepoMode = [string]$Settings['SourceRepoMode']
    if (-not $sourceRepoMode) { $sourceRepoMode = 'managed' }
    $repoPath = [string]$Settings['RepoPath']
    if ($sourceMode -eq 'branch' -and $sourceRepoMode -eq 'local') {
        $repoPath = [string]$Settings['LocalClonePath']
    }
    $arguments = @()
    switch ($sourceMode) {
        'zip' {
            $arguments += @('-SourceZip', [string]$Settings['SourceZip'])
            if ([bool]$Settings['ForceSourceCopy']) { $arguments += '-ForceSourceCopy' }
        }
        'folder' {
            $arguments += @('-SourceDir', [string]$Settings['SourceDir'])
            if ([bool]$Settings['ForceSourceCopy']) { $arguments += '-ForceSourceCopy' }
        }
        default {
            $arguments += '-ReuseExistingRepo'
            if ($Commit -and ($Commit -match '^[0-9a-fA-F]{40}$')) {
                $arguments += @('-Commit', $Commit.ToLowerInvariant())
            }
        }
    }
    $arguments += @(
        '-RunId', $RunId,
        '-Config', $engineConfig,
        '-Target', $Target,
        '-RepoPath', $repoPath,
        '-PipelineRoot', [string]$Settings['PipelineRoot'],
        '-ToolsDir', [string]$Settings['ToolsDir'],
        '-VsChannel', [string]$Settings['VsChannel'],
        '-PreflightReportPath', $ReportPath
    )
    if ([string]$Settings['DownloadCache']) { $arguments += @('-DownloadCache', [string]$Settings['DownloadCache']) }
    if ([bool]$Settings['SkipPrereqInstall']) { $arguments += '-SkipInstall' }
    $vsProfile = [string]$Settings['VsProfile']
    if ($vsProfile -eq 'minimal' -or $vsProfile -eq 'readme') {
        $arguments += @('-VsProfile', $vsProfile)
    }
    if ($CheckOnly) { $arguments += '-CheckOnly' }
    return $arguments
}

function Add-ProvisionerProfileArguments {
    <#
    .SYNOPSIS
      Appends the Visual Studio profile / existing-install modification / optional
      tool switches to a provisioner -PrerequisitesOnly argument list.
    #>
    param(
        [Parameter(Mandatory = $false)][string[]]$Arguments = @(),
        [string]$VsProfile = '',
        [bool]$ModifyExistingVs = $false,
        [string[]]$InstallOptionalTools = @()
    )
    $result = @($Arguments)
    if ($VsProfile -eq 'minimal' -or $VsProfile -eq 'readme') {
        $result += @('-VsProfile', $VsProfile)
    }
    if ($ModifyExistingVs) { $result += '-ModifyExistingVs' }
    $tools = @()
    foreach ($tool in @($InstallOptionalTools)) {
        $name = ([string]$tool).Trim()
        if ($name) { $tools += $name }
    }
    if ($tools.Count -gt 0) {
        $result += @('-InstallOptionalTools', ($tools -join ','))
    }
    return $result
}

# --------------------------------------------------------------------------
# Build-output retention (state under <PipelineRoot>\outbox)
# --------------------------------------------------------------------------

function Get-BuildOutputDirectories {
    <#
    .SYNOPSIS
      Lists the build output/run directories under <PipelineRoot>\outbox newest
      first, with their size, which game packages they contain and their
      result.json status. Read-only.
    #>
    param([Parameter(Mandatory = $true)][string]$PipelineRoot)
    $outbox = Join-Path $PipelineRoot 'outbox'
    if (-not (Test-Path -LiteralPath $outbox)) { return @() }
    $dirs = @(Get-ChildItem -LiteralPath $outbox -Directory -ErrorAction SilentlyContinue |
        Sort-Object -Property LastWriteTimeUtc -Descending)
    $outputs = @()
    foreach ($dir in $dirs) {
        $files = @(Get-ChildItem -LiteralPath $dir.FullName -File -Recurse -ErrorAction SilentlyContinue)
        $bytes = [long]0
        foreach ($file in $files) { $bytes += [long]$file.Length }
        $games = @()
        if (@($files | Where-Object { $_.Name -like 'REX-*.7z' -or $_.Name -like 'REX-*.zip' }).Count -gt 0) { $games += 'REX' }
        if (@($files | Where-Object { $_.Name -like 'M2EX-*.7z' -or $_.Name -like 'M2EX-*.zip' }).Count -gt 0) { $games += 'M2EX' }
        $status = 'unknown'
        $resultPath = Join-Path $dir.FullName 'result.json'
        if (Test-Path -LiteralPath $resultPath) {
            try {
                $result = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $resultPath -Raw -ErrorAction Stop) -ErrorAction Stop
                if ($result.status) { $status = [string]$result.status }
            } catch { $status = 'unreadable' }
        }
        $outputs += [pscustomobject]@{
            Name         = $dir.Name
            Path         = $dir.FullName
            LastWriteUtc = $dir.LastWriteTimeUtc
            SizeBytes    = $bytes
            Games        = $games
            Status       = $status
        }
    }
    return $outputs
}

function Get-RetentionPlan {
    <#
    .SYNOPSIS
      Splits build output directories into keep-newest-N and prune-the-rest.
    #>
    param(
        [Parameter(Mandatory = $true)]$Directories,
        [Parameter(Mandatory = $true)][int]$Keep
    )
    if ($Keep -lt 1) { $Keep = 1 }
    $sorted = @($Directories | Sort-Object -Property LastWriteUtc -Descending)
    $keepItems = @($sorted | Select-Object -First $Keep)
    $pruneItems = @($sorted | Select-Object -Skip $Keep)
    $pruneBytes = [long]0
    foreach ($item in $pruneItems) { $pruneBytes += [long]$item.SizeBytes }
    return [pscustomobject]@{
        Keep       = $keepItems
        Prune      = $pruneItems
        KeepCount  = $keepItems.Count
        PruneCount = $pruneItems.Count
        PruneBytes = $pruneBytes
    }
}

function Invoke-RetentionPrune {
    <#
    .SYNOPSIS
      Deletes the directories selected by Get-RetentionPlan. Every deletion is
      guarded: the directory must sit directly inside <PipelineRoot>\outbox.
    .PARAMETER DryRun
      Report what would be removed without deleting anything.
    #>
    param(
        [Parameter(Mandatory = $true)]$Plan,
        [Parameter(Mandatory = $true)][string]$PipelineRoot,
        [switch]$DryRun
    )
    $outbox = [IO.Path]::GetFullPath((Join-Path $PipelineRoot 'outbox')).TrimEnd('\', '/')
    $removed = @()
    $removedBytes = [long]0
    foreach ($item in @($Plan.Prune)) {
        if (-not $item -or -not $item.Path) { continue }
        $full = [IO.Path]::GetFullPath([string]$item.Path)
        $parent = [IO.Path]::GetFullPath((Split-Path -Parent $full)).TrimEnd('\', '/')
        if ($parent -ne $outbox) {
            throw "refusing to delete a directory outside ${outbox}: $full"
        }
        if (-not $DryRun) {
            if (-not (Test-Path -LiteralPath $full)) { continue }
            Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop
        }
        $removed += [pscustomobject]@{
            Name      = $item.Name
            Path      = $full
            SizeBytes = [long]$item.SizeBytes
        }
        $removedBytes += [long]$item.SizeBytes
    }
    return [pscustomobject]@{
        DryRun       = [bool]$DryRun
        Removed      = $removed
        RemovedCount = $removed.Count
        RemovedBytes = $removedBytes
    }
}
