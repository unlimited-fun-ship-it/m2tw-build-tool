#Requires -Version 5.1
<#
.SYNOPSIS
  Game-directory detection and managed-copy installation for the M2TW Windows
  build manager.

.DESCRIPTION
  Detection is read-only and combines, in order:

    * the Steam install path from HKCU/HKLM \Software\Valve\Steam (SteamPath /
      InstallPath, including the WOW6432Node view);
    * every Steam library in <Steam>\steamapps\libraryfolders.vdf (current
      "path" format and the older numeric-key format);
    * appmanifest_4700.acf (Medieval II) / appmanifest_4760.acf (Rome) under
      each library -> <library>\steamapps\common\<installdir>;
    * a shallow scan of the Steam "common" folders and of configurable extra
      roots for medieval2.exe / RomeTW.exe.

  Candidates are classified vanilla (no REX.exe/M2EX.exe), patched (the build
  executable is present) or steam (under a Steam library, always read-only).
  Steam libraries can be *read* (base-copy source) but are refused as install
  targets unless the caller passes -AllowSteam (advanced opt-in, off by default
  in the GUI).

  Installation is "managed copy": optionally copy a vanilla game directory to
  the chosen target first (robocopy, extra target files are kept), then unpack
  the built REX-*.7z / M2EX-*.7z with 7z.exe into the target, verify the
  executable and steam_appid.txt, and append a record to installs.json.

.NOTES
  Part of the M2TW build tool (Windows-only, no VM/SSH). PowerShell 5.1+.
  Windows-only pieces (registry, robocopy, 7z.exe) return descriptive results
  instead of throwing when they are unavailable so the GUI can report them.
#>

function Test-GameDirsWindows {
    if ($env:OS -eq 'Windows_NT') { return $true }
    try { return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) } catch { return $false }
}

function Get-GameDefinition {
    <#
    .SYNOPSIS
      Static per-game facts: executable names, Steam app id, package prefix.
    #>
    param([Parameter(Mandatory = $true)][ValidateSet('rex', 'm2ex')][string]$Game)
    switch ($Game) {
        'rex' {
            return [pscustomobject]@{
                Game          = 'rex'
                DisplayName   = 'REX (Rome: Total War)'
                ShortName     = 'REX'
                Solution      = 'romans'
                BaseExe       = 'RomeTW.exe'
                BuildExe      = 'REX.exe'
                SteamAppId    = '4760'
                PackagePrefix = 'REX-'
                DataDir       = 'data_rtw'
            }
        }
        'm2ex' {
            return [pscustomobject]@{
                Game          = 'm2ex'
                DisplayName   = 'M2EX (Medieval II: Total War)'
                ShortName     = 'M2EX'
                Solution      = 'medieval2'
                BaseExe       = 'medieval2.exe'
                BuildExe      = 'M2EX.exe'
                SteamAppId    = '4700'
                PackagePrefix = 'M2EX-'
                DataDir       = 'data_m2tw'
            }
        }
    }
    throw "unknown game: $Game"
}

function ConvertFrom-VdfEscapedString {
    param([string]$Value)
    if (-not $Value) { return '' }
    $result = $Value -replace '\\\\', '\'
    $result = $result -replace '\\"', '"'
    return $result
}

function ConvertFrom-SteamLibraryFoldersVdf {
    <#
    .SYNOPSIS
      Extracts library paths from the content of Steam's libraryfolders.vdf.
      Handles the current format:

          "libraryfolders" { "0" { "path" "D:\\SteamLibrary" ... } }

      and the older format:

          "libraryfolders" { "1" "D:\\SteamLibrary" }
    .OUTPUTS
      String array of library paths (VDF escapes resolved).
    #>
    param([string]$Content)
    if (-not $Content) { return @() }
    $paths = @()
    $regexOptions = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    foreach ($match in [regex]::Matches($Content, '"path"\s*"((?:[^"\\]|\\.)*)"', $regexOptions)) {
        $value = ConvertFrom-VdfEscapedString -Value $match.Groups[1].Value
        if ($value) { $paths += $value }
    }
    # Older format: numeric keys map directly to paths, e.g. "1" "D:\\Games\\Steam".
    foreach ($match in [regex]::Matches($Content, '"(?<key>\d+)"\s*"(?<value>[A-Za-z]:[^"]*)"', $regexOptions)) {
        $value = ConvertFrom-VdfEscapedString -Value $match.Groups['value'].Value
        if ($value) { $paths += $value }
    }
    $seen = @{}
    $unique = @()
    foreach ($path in $paths) {
        $key = ([string]$path).ToLowerInvariant().TrimEnd('\', '/')
        if (-not $key -or $seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $unique += $path
    }
    return $unique
}

function Get-SteamInstallPaths {
    <#
    .SYNOPSIS
      Steam installation roots (read-only) from the registry plus the usual
      Program Files locations. Empty array on non-Windows hosts / missing Steam.
    #>
    $paths = @()
    if (-not (Test-GameDirsWindows)) { return @() }
    $registryKeys = @(
        'HKCU:\Software\Valve\Steam',
        'HKLM:\SOFTWARE\Valve\Steam',
        'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam'
    )
    foreach ($key in $registryKeys) {
        try {
            $item = Get-ItemProperty -Path $key -ErrorAction Stop
            foreach ($name in @('SteamPath', 'InstallPath')) {
                try {
                    $value = $item.$name
                    if ($value) { $paths += ([string]$value) }
                } catch { }
            }
        } catch { }
    }
    $defaults = @()
    if ($env:ProgramFiles) { $defaults += [IO.Path]::Combine($env:ProgramFiles, 'Steam') }
    if (${env:ProgramFiles(x86)}) { $defaults += [IO.Path]::Combine(${env:ProgramFiles(x86)}, 'Steam') }
    foreach ($default in $defaults) {
        if ($default -and (Test-Path -LiteralPath $default)) { $paths += $default }
    }
    $seen = @{}
    $unique = @()
    foreach ($path in $paths) {
        $full = ''
        try { $full = [IO.Path]::GetFullPath(([string]$path).Trim()) } catch { continue }
        $key = $full.ToLowerInvariant().TrimEnd('\', '/')
        if (-not $key -or $seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $unique += $full
    }
    return $unique
}

function Get-SteamLibraries {
    <#
    .SYNOPSIS
      Every Steam library: the roots themselves plus libraryfolders.vdf entries.
      Read-only. Pass -SteamRoots to inspect a fixture instead of the registry.
    #>
    param([string[]]$SteamRoots = @())
    $roots = @()
    if (@($SteamRoots).Count -gt 0) { $roots = @($SteamRoots) } else { $roots = @(Get-SteamInstallPaths) }
    $libraries = @()
    $seen = @{}
    foreach ($root in $roots) {
        if (-not $root) { continue }
        $rootFull = ''
        try { $rootFull = [IO.Path]::GetFullPath(([string]$root).Trim()) } catch { continue }
        if (-not (Test-Path -LiteralPath $rootFull)) { continue }
        $libraryPaths = @($rootFull)
        $vdfPath = [IO.Path]::Combine($rootFull, 'steamapps', 'libraryfolders.vdf')
        if (-not (Test-Path -LiteralPath $vdfPath)) {
            $alternative = [IO.Path]::Combine($rootFull, 'libraryfolders.vdf')
            if (Test-Path -LiteralPath $alternative) { $vdfPath = $alternative } else { $vdfPath = '' }
        }
        if ($vdfPath) {
            $content = ''
            try { $content = [string](Get-Content -LiteralPath $vdfPath -Raw -ErrorAction Stop) } catch { $content = '' }
            foreach ($library in @(ConvertFrom-SteamLibraryFoldersVdf -Content $content)) {
                $libraryPaths += $library
            }
        }
        foreach ($libraryPath in $libraryPaths) {
            $full = ''
            try { $full = [IO.Path]::GetFullPath(([string]$libraryPath).Trim()) } catch { continue }
            if (-not (Test-Path -LiteralPath $full)) { continue }
            $key = $full.ToLowerInvariant().TrimEnd('\', '/')
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $libraries += [pscustomobject]@{
                Path              = $full
                LibraryFoldersVdf = $vdfPath
                HasSteamApps      = (Test-Path -LiteralPath ([IO.Path]::Combine($full, 'steamapps')))
                Default           = ($full -eq $rootFull)
            }
        }
    }
    return $libraries
}

function Get-AppManifestValue {
    <#
    .SYNOPSIS
      Reads one quoted value (for example "installdir") from a Steam
      appmanifest_*.acf file. Returns '' when absent.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Key
    )
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $content = ''
    try { $content = [string](Get-Content -LiteralPath $Path -Raw -ErrorAction Stop) } catch { return '' }
    $pattern = '"{0}"\s*"((?:[^"\\]|\\.)*)"' -f [regex]::Escape($Key)
    $regexOptions = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    $match = [regex]::Match($content, $pattern, $regexOptions)
    if (-not $match.Success) { return '' }
    return (ConvertFrom-VdfEscapedString -Value $match.Groups[1].Value)
}

function Get-CommonGameRootCandidates {
    <#
    .SYNOPSIS
      Conventional places a non-Steam copy of the games may live (shallow scan
      only). Users can add more roots in the settings file (ExtraGameRoots).
    #>
    $roots = @()
    if ($env:ProgramFiles) { $roots += [IO.Path]::Combine($env:ProgramFiles, 'Steam', 'steamapps', 'common') }
    if (${env:ProgramFiles(x86)}) { $roots += [IO.Path]::Combine(${env:ProgramFiles(x86)}, 'Steam', 'steamapps', 'common') }
    $result = @()
    foreach ($root in $roots) {
        if ($root -and (Test-Path -LiteralPath $root)) { $result += $root }
    }
    return $result
}

function Get-ScannedGameDirectoryPaths {
    <#
    .SYNOPSIS
      Returns the root itself and its immediate subdirectories that contain the
      given base executable (shallow, read-only scan).
    #>
    param(
        [string]$Root,
        [Parameter(Mandatory = $true)][string]$BaseExe
    )
    $found = @()
    if (-not $Root -or -not (Test-Path -LiteralPath $Root)) { return $found }
    if (Test-Path -LiteralPath ([IO.Path]::Combine($Root, $BaseExe))) { $found += $Root }
    try {
        foreach ($child in @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue)) {
            if ($child.Name -in @('steamapps', 'vcpkg_installed', 'bin', '.git', 'packages')) { continue }
            if (Test-Path -LiteralPath ([IO.Path]::Combine($child.FullName, $BaseExe))) { $found += $child.FullName }
        }
    } catch { }
    return $found
}

function Test-UnderSteamLibrary {
    <#
    .SYNOPSIS
      True when Path is a Steam library root or lives inside one.
    #>
    param(
        [string]$Path,
        [string[]]$SteamLibraries = @()
    )
    if (-not $Path) { return $false }
    $full = ''
    try { $full = [IO.Path]::GetFullPath(([string]$Path).Trim()) } catch { return $false }
    $normalized = $full.ToLowerInvariant().TrimEnd('\', '/')
    foreach ($library in @($SteamLibraries)) {
        if (-not $library) { continue }
        $libraryFull = ''
        try { $libraryFull = [IO.Path]::GetFullPath(([string]$library).Trim()) } catch { continue }
        $libraryKey = $libraryFull.ToLowerInvariant().TrimEnd('\', '/')
        if (-not $libraryKey) { continue }
        if ($normalized -eq $libraryKey) { return $true }
        if ($normalized.StartsWith($libraryKey + '\')) { return $true }
        if ($normalized.StartsWith($libraryKey + '/')) { return $true }
    }
    return $false
}

function Add-GameDirectoryCandidate {
    <#
    .SYNOPSIS
      Adds one detected candidate (deduplicated by game + path).
    #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.ArrayList]$Candidates,
        [Parameter(Mandatory = $true)][hashtable]$Seen,
        [Parameter(Mandatory = $true)][ValidateSet('rex', 'm2ex')][string]$Game,
        [Parameter(Mandatory = $true)][string]$Path,
        [switch]$Steam,
        [ValidateSet('steam', 'scan')][string]$Source = 'scan',
        [string]$SteamAppId = ''
    )
    $full = ''
    try { $full = [IO.Path]::GetFullPath(([string]$Path).Trim()) } catch { return }
    if (-not (Test-Path -LiteralPath $full)) { return }
    if (-not (Test-Path -LiteralPath ([IO.Path]::Combine($full, (Get-GameDefinition -Game $Game).BaseExe)))) { return }
    $key = $Game + '|' + $full.ToLowerInvariant().TrimEnd('\', '/')
    if ($Seen.ContainsKey($key)) { return }
    $Seen[$key] = $true
    $definition = Get-GameDefinition -Game $Game
    $hasBuild = Test-Path -LiteralPath ([IO.Path]::Combine($full, $definition.BuildExe))
    $kind = 'vanilla'
    if ($Steam) { $kind = 'steam' } elseif ($hasBuild) { $kind = 'patched' }
    $label = '{0}  ({1})' -f $full, $kind
    if ($Steam) { $label = '{0}  [Steam - read-only]' -f $full }
    elseif ($hasBuild) { $label = '{0}  [patched: {1}]' -f $full, $definition.BuildExe }
    [void]$Candidates.Add([pscustomobject]@{
            Game       = $Game
            GameName   = $definition.DisplayName
            Path       = $full
            Kind       = $kind
            Source     = $Source
            Writable   = (-not $Steam)
            HasBuild   = $hasBuild
            BaseExe    = $definition.BaseExe
            BuildExe   = $definition.BuildExe
            SteamAppId = $SteamAppId
            Display    = $label
        })
}

function Find-GameDirectories {
    <#
    .SYNOPSIS
      Read-only detection of REX (Rome) and M2EX (Medieval II) game
      directories from Steam + configured/common roots.
    .PARAMETER SteamRoots
      Inspect these Steam roots instead of the registry (tests use a fixture).
    .PARAMETER ExtraRoots
      Additional directories to shallow-scan (settings ExtraGameRoots).
    .OUTPUTS
      Array of candidates: Game, Path, Kind steam|vanilla|patched, Source,
      Writable, HasBuild, BaseExe, BuildExe, SteamAppId, Display.
    #>
    param(
        [string[]]$SteamRoots = @(),
        [string[]]$ExtraRoots = @()
    )
    $libraries = @(Get-SteamLibraries -SteamRoots $SteamRoots)
    $steamLibraryPaths = @($libraries | ForEach-Object { $_.Path })
    $candidates = New-Object System.Collections.ArrayList
    $seen = @{}

    foreach ($game in @('rex', 'm2ex')) {
        $definition = Get-GameDefinition -Game $game
        # 1. Steam app manifests: authoritative install directory per library.
        foreach ($library in $libraries) {
            $manifest = [IO.Path]::Combine($library.Path, 'steamapps', ('appmanifest_' + $definition.SteamAppId + '.acf'))
            if (-not (Test-Path -LiteralPath $manifest)) { continue }
            $installDir = Get-AppManifestValue -Path $manifest -Key 'installdir'
            if (-not $installDir) { continue }
            $gamePath = [IO.Path]::Combine($library.Path, 'steamapps', 'common', $installDir)
            Add-GameDirectoryCandidate -Candidates $candidates -Seen $seen -Game $game -Path $gamePath `
                -Steam -Source 'steam' -SteamAppId $definition.SteamAppId
        }
        # 2. Steam common folders (manifest may be missing or stale).
        foreach ($library in $libraries) {
            $common = [IO.Path]::Combine($library.Path, 'steamapps', 'common')
            foreach ($gamePath in @(Get-ScannedGameDirectoryPaths -Root $common -BaseExe $definition.BaseExe)) {
                Add-GameDirectoryCandidate -Candidates $candidates -Seen $seen -Game $game -Path $gamePath `
                    -Steam -Source 'scan' -SteamAppId $definition.SteamAppId
            }
        }
        # 3. User-configured and conventional non-Steam roots.
        $scanRoots = @()
        foreach ($root in @($ExtraRoots)) { if ($root) { $scanRoots += $root } }
        foreach ($root in @(Get-CommonGameRootCandidates)) { $scanRoots += $root }
        foreach ($root in $scanRoots) {
            foreach ($gamePath in @(Get-ScannedGameDirectoryPaths -Root $root -BaseExe $definition.BaseExe)) {
                $isSteam = Test-UnderSteamLibrary -Path $gamePath -SteamLibraries $steamLibraryPaths
                if ($isSteam) {
                    Add-GameDirectoryCandidate -Candidates $candidates -Seen $seen -Game $game -Path $gamePath `
                        -Steam -Source 'scan' -SteamAppId $definition.SteamAppId
                } else {
                    Add-GameDirectoryCandidate -Candidates $candidates -Seen $seen -Game $game -Path $gamePath `
                        -Source 'scan'
                }
            }
        }
    }
    return @($candidates)
}

function Assert-SafeInstallTarget {
    <#
    .SYNOPSIS
      Validates an install target directory. Refuses drive roots, the user
      profile root, the Windows directory and (unless -AllowSteam) anything
      inside a Steam library.
    .OUTPUTS
      PSCustomObject: Ok, Path (normalised), UnderSteam, Reason.
    #>
    param(
        [string]$Path,
        [string[]]$SteamLibraries = @(),
        [switch]$AllowSteam
    )
    $result = [ordered]@{ Ok = $false; Path = ''; UnderSteam = $false; Reason = '' }
    $trimmed = ([string]$Path).Trim().Trim('"')
    if (-not $trimmed) {
        $result.Reason = 'no install target directory was chosen'
        return [pscustomobject]$result
    }
    if ($trimmed -match '^\\\\') {
        $result.Reason = 'UNC/network paths are not supported as install targets'
        return [pscustomobject]$result
    }
    $full = ''
    try { $full = [IO.Path]::GetFullPath($trimmed) } catch {
        $result.Reason = "invalid install target path: $trimmed"
        return [pscustomobject]$result
    }
    $result.Path = $full
    $normalized = $full.ToLowerInvariant().TrimEnd('\', '/')
    $root = [IO.Path]::GetPathRoot($full)
    if ($root) {
        $rootKey = $root.ToLowerInvariant().TrimEnd('\', '/')
        if ($normalized -eq $rootKey) {
            $result.Reason = 'refusing to install into a drive root'
            return [pscustomobject]$result
        }
    }
    if ($env:USERPROFILE) {
        try {
            $profileKey = ([IO.Path]::GetFullPath($env:USERPROFILE)).ToLowerInvariant().TrimEnd('\', '/')
            if ($profileKey -and $normalized -eq $profileKey) {
                $result.Reason = 'refusing to install into the user profile root'
                return [pscustomobject]$result
            }
        } catch { }
    }
    if ($env:SystemRoot) {
        try {
            $systemKey = ([IO.Path]::GetFullPath($env:SystemRoot)).ToLowerInvariant().TrimEnd('\', '/')
            if ($systemKey -and ($normalized -eq $systemKey -or $normalized.StartsWith($systemKey + '\'))) {
                $result.Reason = 'refusing to install into the Windows directory'
                return [pscustomobject]$result
            }
        } catch { }
    }
    $result.UnderSteam = Test-UnderSteamLibrary -Path $full -SteamLibraries $SteamLibraries
    if ($result.UnderSteam) {
        if (-not $AllowSteam) {
            $result.Reason = "target is inside a Steam library and Steam-library writes are blocked by default: $full"
            return [pscustomobject]$result
        }
        $result.Reason = 'target is inside a Steam library (allowed by the advanced opt-in)'
    }
    $result.Ok = $true
    return [pscustomobject]$result
}

function Get-ManagedInstallRoot {
    <#
    .SYNOPSIS
      Default directory for a managed-copy install of one game
      (<ManagedInstallRoot or %LOCALAPPDATA%\M2TW-Build-Manager\installs>\<game>).
    #>
    param(
        [Parameter(Mandatory = $true)][ValidateSet('rex', 'm2ex')][string]$Game,
        $Settings = $null
    )
    $base = ''
    if ($Settings -and ($Settings -is [System.Collections.IDictionary]) -and $Settings['ManagedInstallRoot']) {
        $base = [string]$Settings['ManagedInstallRoot']
    }
    if (-not $base) {
        if ($env:LOCALAPPDATA) {
            $base = [IO.Path]::Combine($env:LOCALAPPDATA, 'M2TW-Build-Manager', 'installs')
        } else {
            $settingsDirectory = ''
            if (Get-Command Get-SettingsDirectory -ErrorAction SilentlyContinue) { $settingsDirectory = Get-SettingsDirectory }
            else { $settingsDirectory = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'M2TW-Build-Manager') }
            $base = [IO.Path]::Combine($settingsDirectory, 'installs')
        }
    }
    return [IO.Path]::Combine($base, $Game)
}

function Find-SevenZip {
    <#
    .SYNOPSIS
      Locates 7z.exe (default install location first, then PATH).
    #>
    $candidates = @()
    if ($env:ProgramFiles) { $candidates += [IO.Path]::Combine($env:ProgramFiles, '7-Zip', '7z.exe') }
    if (${env:ProgramFiles(x86)}) { $candidates += [IO.Path]::Combine(${env:ProgramFiles(x86)}, '7-Zip', '7z.exe') }
    $candidates += 'C:\Program Files\7-Zip\7z.exe'
    $candidates += 'C:\Program Files (x86)\7-Zip\7z.exe'
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return [string]$candidate }
    }
    foreach ($name in @('7z.exe', '7z')) {
        $command = Get-Command $name -ErrorAction SilentlyContinue
        if ($command -and $command.Source) { return [string]$command.Source }
    }
    return ''
}

function Get-LatestBuildPackage {
    <#
    .SYNOPSIS
      Finds the newest REX-*.7z / M2EX-*.7z (or .zip) under
      <PipelineRoot>\outbox, optionally restricted to one -RunId.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$PipelineRoot,
        [Parameter(Mandatory = $true)][ValidateSet('rex', 'm2ex')][string]$Game,
        [string]$RunId = ''
    )
    $definition = Get-GameDefinition -Game $Game
    $outbox = [IO.Path]::Combine($PipelineRoot, 'outbox')
    $directories = @()
    if ($RunId) {
        $specific = [IO.Path]::Combine($outbox, $RunId)
        if (Test-Path -LiteralPath $specific) { $directories = @(Get-Item -LiteralPath $specific) }
    } else {
        if (-not (Test-Path -LiteralPath $outbox)) { return $null }
        $directories = @(Get-ChildItem -LiteralPath $outbox -Directory -ErrorAction SilentlyContinue |
            Sort-Object -Property LastWriteTimeUtc -Descending)
    }
    foreach ($directory in $directories) {
        foreach ($extension in @('.7z', '.zip')) {
            $pattern = $definition.PackagePrefix + '*' + $extension
            $file = @(Get-ChildItem -LiteralPath $directory.FullName -File -Filter $pattern -ErrorAction SilentlyContinue |
                Sort-Object -Property LastWriteTimeUtc -Descending | Select-Object -First 1)
            if ($file.Count -eq 0) { continue }
            return [pscustomobject]@{
                Game         = $Game
                GameName     = $definition.DisplayName
                PackagePath  = $file[0].FullName
                SizeBytes    = [long]$file[0].Length
                Format       = $extension
                RunDir       = $directory.FullName
                RunId        = $directory.Name
                LastWriteUtc = $file[0].LastWriteTimeUtc
            }
        }
    }
    return $null
}

function Get-InstallRecordsPath {
    param([string]$SettingsDirectory = '')
    if (-not $SettingsDirectory) {
        if (Get-Command Get-SettingsDirectory -ErrorAction SilentlyContinue) { $SettingsDirectory = Get-SettingsDirectory }
        else { $SettingsDirectory = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'M2TW-Build-Manager') }
    }
    return [IO.Path]::Combine($SettingsDirectory, 'installs.json')
}

function Get-InstallRecords {
    <#
    .SYNOPSIS
      Reads installs.json (managed-copy install history). Returns an array.
    #>
    param([string]$Path = '')
    if (-not $Path) { $Path = Get-InstallRecordsPath }
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return @() }
    try {
        $json = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $Path -Raw -ErrorAction Stop) -ErrorAction Stop
        if ($json.installs) { return @($json.installs) }
    } catch { }
    return @()
}

function Add-InstallRecord {
    <#
    .SYNOPSIS
      Appends/replaces a managed-copy install record atomically.
    #>
    param(
        [Parameter(Mandatory = $true)]$Record,
        [string]$Path = ''
    )
    if (-not $Path) { $Path = Get-InstallRecordsPath }
    $existing = @(Get-InstallRecords -Path $Path)
    $game = ([string]$Record.game).ToLowerInvariant()
    $target = ([string]$Record.target).ToLowerInvariant().TrimEnd('\', '/')
    $kept = @()
    foreach ($item in $existing) {
        $sameGame = (([string]$item.game).ToLowerInvariant() -eq $game)
        $sameTarget = (([string]$item.target).ToLowerInvariant().TrimEnd('\', '/') -eq $target)
        if ($sameGame -and $sameTarget) { continue }
        $kept += $item
    }
    $installs = @($Record) + $kept
    if ($installs.Count -gt 100) { $installs = @($installs[0..99]) }
    $payload = [ordered]@{
        schema      = 1
        updated_utc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        installs    = $installs
    }
    $directory = Split-Path -Parent $Path
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    $json = $payload | ConvertTo-Json -Depth 8
    $temp = "$Path.tmp-$([guid]::NewGuid().ToString('N'))"
    Set-Content -LiteralPath $temp -Value $json -Encoding UTF8
    Move-Item -LiteralPath $temp -Destination $Path -Force
    return $Path
}

function Install-GamePackage {
    <#
    .SYNOPSIS
      Managed-copy installation of a built package: optional base copy from a
      vanilla game directory, then 7z.exe extraction into the target, then
      verification and an installs.json record.
    .PARAMETER DryRun
      Validate and return the plan without writing anything.
    .OUTPUTS
      PSCustomObject with Ok, Error, Steps, Warnings, PackagePath, TargetDir,
      BaseCopySource, SevenZip, UnderSteam, ExpectedExe, Record.
    #>
    param(
        [Parameter(Mandatory = $true)][ValidateSet('rex', 'm2ex')][string]$Game,
        [Parameter(Mandatory = $true)][string]$PackagePath,
        [Parameter(Mandatory = $true)][string]$TargetDir,
        [string]$SevenZipPath = '',
        [string]$BaseCopySource = '',
        [string[]]$SteamLibraries = @(),
        [switch]$AllowSteam,
        [switch]$DryRun,
        [string]$InstallRecordPath = ''
    )
    $definition = Get-GameDefinition -Game $Game
    $plan = [ordered]@{
        Ok             = $false
        Game           = $Game
        GameName       = $definition.DisplayName
        PackagePath    = $PackagePath
        PackageBytes   = [long]0
        PackageFormat  = ''
        TargetDir      = $TargetDir
        BaseCopySource = ''
        AllowSteam     = [bool]$AllowSteam
        ExpectedExe    = $definition.BuildExe
        SteamAppId     = $definition.SteamAppId
        SevenZip       = ''
        UnderSteam     = $false
        Warnings       = @()
        Steps          = @()
        Record         = $null
        Error          = ''
        DryRun         = [bool]$DryRun
    }
    try {
        if (-not $PackagePath -or -not (Test-Path -LiteralPath $PackagePath)) { throw "build package not found: $PackagePath" }
        $packageItem = Get-Item -LiteralPath $PackagePath
        $plan['PackageBytes'] = [long]$packageItem.Length
        $plan['PackageFormat'] = [IO.Path]::GetExtension($packageItem.Name).ToLowerInvariant()
        if ($plan['PackageFormat'] -notin @('.7z', '.zip')) { throw "unsupported package format: $($plan['PackageFormat']) (expected .7z or .zip)" }
        if ($plan['PackageBytes'] -le 0) { throw "build package is empty: $PackagePath" }

        $sevenZip = if ($SevenZipPath) { $SevenZipPath } else { Find-SevenZip }
        $plan['SevenZip'] = $sevenZip
        if (-not $sevenZip) {
            $plan['Warnings'] = @($plan['Warnings']) + @('7-Zip (7z.exe) was not found; extraction will fail.')
        } elseif (-not (Test-Path -LiteralPath $sevenZip)) {
            $plan['Warnings'] = @($plan['Warnings']) + @("7-Zip path does not exist: $sevenZip")
        }

        $safety = Assert-SafeInstallTarget -Path $TargetDir -SteamLibraries $SteamLibraries -AllowSteam:$AllowSteam
        $plan['TargetDir'] = $safety.Path
        $plan['UnderSteam'] = $safety.UnderSteam
        if (-not $safety.Ok) { throw $safety.Reason }
        if ($safety.Reason) { $plan['Warnings'] = @($plan['Warnings']) + @($safety.Reason) }
        $plan['Steps'] = @($plan['Steps']) + @('safety check passed')
        if ($safety.UnderSteam) { $plan['Steps'] = @($plan['Steps']) + @('target is inside a Steam library (advanced opt-in enabled)') }

        if ($BaseCopySource) {
            if (-not (Test-Path -LiteralPath $BaseCopySource)) { throw "base copy source not found: $BaseCopySource" }
            $baseItem = Get-Item -LiteralPath $BaseCopySource
            if (-not $baseItem.PSIsContainer) { throw "base copy source is not a directory: $BaseCopySource" }
            $baseFull = [IO.Path]::GetFullPath($BaseCopySource)
            if ($baseFull.ToLowerInvariant().TrimEnd('\', '/') -eq $plan['TargetDir'].ToLowerInvariant().TrimEnd('\', '/')) {
                throw 'base copy source and install target are the same directory'
            }
            $plan['BaseCopySource'] = $baseFull
            $plan['Steps'] = @($plan['Steps']) + @("base copy: $baseFull -> $($plan['TargetDir']) (extra files in the target are kept)")
        } else {
            $plan['Steps'] = @($plan['Steps']) + @('no base copy: only the built package is overlaid on the target')
        }
        $plan['Steps'] = @($plan['Steps']) + @("extract with 7-Zip into the target: $PackagePath")

        if ($DryRun) {
            if (-not $sevenZip -or -not (Test-Path -LiteralPath $sevenZip)) {
                $plan['Ok'] = $false
                $plan['Error'] = '7-Zip (7z.exe) is required for extraction'
                return [pscustomobject]$plan
            }
            $plan['Ok'] = $true
            return [pscustomobject]$plan
        }

        if (-not $sevenZip -or -not (Test-Path -LiteralPath $sevenZip)) { throw '7-Zip (7z.exe) is required to install the package' }

        if (-not (Test-Path -LiteralPath $plan['TargetDir'])) {
            New-Item -ItemType Directory -Path $plan['TargetDir'] -Force | Out-Null
            $plan['Steps'] = @($plan['Steps']) + @("created target directory: $($plan['TargetDir'])")
        }

        if ($plan['BaseCopySource']) {
            $copyResult = Invoke-CapturedProcess -FilePath 'robocopy.exe' `
                -Arguments @($plan['BaseCopySource'], $plan['TargetDir'], '/E', '/COPY:DAT', '/DCOPY:DAT', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH', '/NJS') `
                -TimeoutSeconds 3600
            if (($null -eq $copyResult.ExitCode) -or ([int]$copyResult.ExitCode -ge 8)) {
                throw ("base copy failed (robocopy exit {0})" -f $copyResult.ExitCode)
            }
            $plan['Steps'] = @($plan['Steps']) + @(('base copy done (robocopy exit {0})' -f $copyResult.ExitCode))
        }

        $extractResult = Invoke-CapturedProcess -FilePath $sevenZip `
            -Arguments @('x', '-y', ('-o' + $plan['TargetDir']), $PackagePath) -TimeoutSeconds 3600
        if (($null -eq $extractResult.ExitCode) -or ([int]$extractResult.ExitCode -ne 0)) {
            throw ("7-Zip extraction failed (exit {0})`n{1}" -f $extractResult.ExitCode, $extractResult.StdOut)
        }
        $plan['Steps'] = @($plan['Steps']) + @('extraction completed')

        $expectedPath = [IO.Path]::Combine($plan['TargetDir'], $definition.BuildExe)
        if (-not (Test-Path -LiteralPath $expectedPath)) {
            throw "install verification failed: $($definition.BuildExe) was not found in $($plan['TargetDir'])"
        }
        $plan['Steps'] = @($plan['Steps']) + @("verified executable: $expectedPath")

        $appIdPath = [IO.Path]::Combine($plan['TargetDir'], 'steam_appid.txt')
        if (Test-Path -LiteralPath $appIdPath) {
            $appId = ''
            try { $appId = ([string](Get-Content -LiteralPath $appIdPath -Raw -ErrorAction Stop)).Trim() } catch { $appId = '' }
            if ($appId -and ($appId -ne $definition.SteamAppId)) {
                $plan['Warnings'] = @($plan['Warnings']) + @("steam_appid.txt contains '$appId' but $Game expects $($definition.SteamAppId)")
            } else {
                $plan['Steps'] = @($plan['Steps']) + @('steam_appid.txt verified')
            }
        } else {
            $plan['Warnings'] = @($plan['Warnings']) + @('steam_appid.txt is missing from the extracted package')
        }

        $record = [ordered]@{
            schema         = 1
            game           = $Game
            game_name      = $definition.DisplayName
            target         = $plan['TargetDir']
            package        = [IO.Path]::GetFullPath($PackagePath)
            package_bytes  = $plan['PackageBytes']
            base_copy_from = $plan['BaseCopySource']
            allow_steam    = [bool]$AllowSteam
            under_steam    = [bool]$plan['UnderSteam']
            format         = $plan['PackageFormat']
            mode           = 'managed-copy'
            installed_utc  = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
        if (-not $InstallRecordPath) {
            if (Get-Command Get-InstallRecordsPath -ErrorAction SilentlyContinue) { $InstallRecordPath = Get-InstallRecordsPath }
        }
        if ($InstallRecordPath) {
            try {
                Add-InstallRecord -Record $record -Path $InstallRecordPath | Out-Null
                $plan['Steps'] = @($plan['Steps']) + @("install record written: $InstallRecordPath")
            } catch {
                $plan['Warnings'] = @($plan['Warnings']) + @("could not write the install record: $($_.Exception.Message)")
            }
        }
        $plan['Record'] = $record
        $plan['Ok'] = $true
        return [pscustomobject]$plan
    } catch {
        $plan['Ok'] = $false
        $plan['Error'] = $_.Exception.Message
        return [pscustomobject]$plan
    }
}
