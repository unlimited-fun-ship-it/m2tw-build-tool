#Requires -Version 5.1
<#
.SYNOPSIS
  Predicted build-space planner for the M2TW Windows build manager.

.DESCRIPTION
  `Get-BuildSpacePlan` answers one question before a build starts: "is there
  theoretically enough free disk space for what is about to happen?" It is a
  pure function: no filesystem access, no Windows APIs, every input is an
  explicit parameter (configuration, target, source kind/size, retention,
  prerequisite download/install sizes and the free bytes of the relevant
  paths/volumes). That makes it deterministically testable with injected
  numbers (windows/tests/validate.ps1 does exactly that).

  Estimates (binary units; 1 GB = 1 GiB here):
    prerequisites   download + installed size when prerequisites are missing
                    (0 when everything required is present)
    source          ~25 GB for a fresh zip/folder/branch stage,
                    0 for an existing in-place repository
    build workspace 15 GB for Debug, 8 GB for Fast/Release/Bench/Retail
    packages        REX + M2EX ~0.5 GB (REX only ~0.16 GB, M2EX only ~0.28 GB)
    packaging temp  ~1 GB for packaging/verification scratch space
    retention       keep the newest N build output folders at ~0.5 GB each
    safety          2 GB kept free after the build

  Each component is assigned to one of three locations:
    repo      - RepoPath       (source stage, build workspace, safety reserve)
    pipeline  - PipelineRoot   (packages, packaging temp, retention)
    tools     - ToolsDir       (prerequisite downloads/installers)
  The free bytes are grouped by volume, so paths that live on the same drive
  are budgeted together (the normal case: F:\m2tw, F:\m2tw-ci, F:\tools).

.NOTES
  Part of the M2TW build tool (Windows-only, no VM/SSH). PowerShell 5.1+.
  The function never reads or writes the disk; callers pass Get-FreeDiskBytes
  values in. Estimates are approximate and deliberately conservative.
#>

# Estimate constants (bytes). Kept in one place so the README, the GUI and the
# tests can all refer to the same numbers.
$script:SpaceMiB = [long]1048576
$script:SpaceGiB = [long]1073741824
$script:SpaceSourceStageBytes = [long]25 * $script:SpaceGiB
$script:SpaceWorkspaceDebugBytes = [long]15 * $script:SpaceGiB
$script:SpaceWorkspaceOtherBytes = [long]8 * $script:SpaceGiB
$script:SpacePackageBothBytes = [long]512 * $script:SpaceMiB
$script:SpacePackageRexBytes = [long]160 * $script:SpaceMiB
$script:SpacePackageM2exBytes = [long]288 * $script:SpaceMiB
$script:SpacePackagingTempBytes = [long]1 * $script:SpaceGiB
$script:SpaceRetentionPerBuildBytes = [long]512 * $script:SpaceMiB
$script:SpaceSafetyReserveBytes = [long]2 * $script:SpaceGiB

function Get-SpaceEstimateDefaults {
    <#
    .SYNOPSIS
      The estimate table used by Get-BuildSpacePlan (bytes and the friendly
      GiB numbers from the v0.0005 contract).
    #>
    return [ordered]@{
        SourceStageBytes         = $script:SpaceSourceStageBytes
        SourceStageGiB           = 25
        WorkspaceDebugBytes      = $script:SpaceWorkspaceDebugBytes
        WorkspaceDebugGiB        = 15
        WorkspaceOtherBytes      = $script:SpaceWorkspaceOtherBytes
        WorkspaceReleaseGiB      = 8
        PackageBothBytes         = $script:SpacePackageBothBytes
        PackageBothGiB           = 0.5
        PackageRexBytes          = $script:SpacePackageRexBytes
        PackageM2exBytes         = $script:SpacePackageM2exBytes
        PackagingTempBytes       = $script:SpacePackagingTempBytes
        PackagingTempGiB         = 1
        RetentionPerBuildBytes   = $script:SpaceRetentionPerBuildBytes
        RetentionPerBuildGiB     = 0.5
        SafetyReserveBytes       = $script:SpaceSafetyReserveBytes
        SafetyReserveGiB         = 2
    }
}

function Get-SpaceVolumeKey {
    <#
    .SYNOPSIS
      Pure, filesystem-free volume identity for a path:
        F:\m2tw          -> F:
        f:/m2tw-ci       -> F:
        \\server\share\x -> \\server\share
        /home/user/m2tw   -> /home/user   (POSIX paths)
        other/relative   -> other
    #>
    param([string]$Path)
    $trimmed = ([string]$Path).Trim().Trim('"')
    if (-not $trimmed) { return '' }
    if ($trimmed -match '^([A-Za-z]):[\\/]?') { return ($matches[1].ToUpperInvariant() + ':') }
    if ($trimmed -match '^(\\\\[^\\/]+[\\/][^\\/]+)') { return $matches[1].ToLowerInvariant() }
    $normalized = $trimmed -replace '\\', '/'
    if ($normalized.StartsWith('/')) {
        $parts = @($normalized.TrimStart('/') -split '/' | Where-Object { $_ })
        if ($parts.Count -ge 2) { return ('/' + $parts[0] + '/' + $parts[1]) }
        if ($parts.Count -eq 1) { return ('/' + $parts[0]) }
        return '/'
    }
    $parts = @($normalized -split '/' | Where-Object { $_ })
    if ($parts.Count -ge 1) { return [string]$parts[0] }
    return $trimmed
}

function Format-SpaceSize {
    <#
    .SYNOPSIS
      Human-readable byte size used by the planner output ("37.5 GB",
      "512 MB"). Binary units; deterministic for tests.
    #>
    param([long]$Bytes)
    if ($Bytes -lt 0) { return ('-' + (Format-SpaceSize -Bytes (0 - $Bytes))) }
    if ($Bytes -eq 0) { return '0 MB' }
    if ($Bytes -ge 1GB) { return ('{0:N1} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N0} MB' -f ($Bytes / 1MB)) }
    return ('{0} B' -f $Bytes)
}

function Get-BuildSpacePlan {
    <#
    .SYNOPSIS
      Pure predicted-space plan for one build/install run.

    .DESCRIPTION
      Returns an object with:
        Ok               - $true when every used volume has enough free space
        RequiredBytes    - sum of all component estimates
        AvailableBytes   - sum of the free bytes of the distinct volumes used
        ShortfallBytes   - sum of the per-volume shortfalls (0 when Ok)
        Items            - component breakdown (Name, Kind, Location, Path,
                           Volume, RequiredBytes, AvailableBytes, FreeAfterBytes,
                           Ok, Note)
        Volumes          - per-volume budget (Volume, Paths, RequiredBytes,
                           AvailableBytes, FreeAfterBytes, Ok, ShortfallBytes)
        Config/Target/SourceKind/RetentionCount/SafetyReserveBytes/Notes

    .PARAMETER Config
      Fast, Debug, Release, Bench or Retail. Fast/Bench are development
      configurations estimated like Release for the build workspace.

    .PARAMETER Target
      rex, m2ex, all (or the alias both).

    .PARAMETER SourceKind
      existing (in-place repository, no source copy), zip, folder or branch.
      zip/folder/branch use the fresh-source estimate unless -SourceBytes > 0.

    .PARAMETER SourceBytes
      Optional explicit source size in bytes (used instead of the ~25 GB fresh
      estimate for zip/folder/branch). Ignored for SourceKind=existing.

    .PARAMETER RetentionCount
      How many build output folders are kept (0.5 GB each).

    .PARAMETER PrerequisiteDownloadBytes
      Installer download bytes still needed (0 when prerequisites are present).

    .PARAMETER PrerequisiteInstallBytes
      Installed-size bytes still needed (0 when prerequisites are present).

    .PARAMETER RepoPath / PipelinePath / ToolsPath
      The three paths whose volumes are budgeted (only used for volume identity
      and display; the function itself does no filesystem access).

    .PARAMETER RepoFreeBytes / PipelineFreeBytes / ToolsFreeBytes
      Current free bytes of those paths (normally from Get-FreeDiskBytes).
      When several paths share one volume the smallest value is used.

    .PARAMETER SafetyReserveBytes
      Space kept free after the build (default 2 GB).
    .#>
    [CmdletBinding()]
    param(
        [ValidateSet('Fast', 'Debug', 'Release', 'Bench', 'Retail')][string]$Config = 'Release',
        [ValidateSet('rex', 'm2ex', 'all', 'both')][string]$Target = 'all',
        [ValidateSet('existing', 'zip', 'folder', 'branch')][string]$SourceKind = 'zip',
        [long]$SourceBytes = 0,
        [int]$RetentionCount = 2,
        [long]$PrerequisiteDownloadBytes = 0,
        [long]$PrerequisiteInstallBytes = 0,
        [string]$RepoPath = 'F:\m2tw',
        [string]$PipelinePath = 'F:\m2tw-ci',
        [string]$ToolsPath = 'F:\tools',
        [long]$RepoFreeBytes = 0,
        [long]$PipelineFreeBytes = 0,
        [long]$ToolsFreeBytes = 0,
        [long]$SafetyReserveBytes = 2147483648
    )

    $normalizedTarget = [string]$Target
    if ($normalizedTarget -eq 'both') { $normalizedTarget = 'all' }
    $retentionClamped = [Math]::Max(0, [int]$RetentionCount)
    $download = [Math]::Max([long]0, [long]$PrerequisiteDownloadBytes)
    $install = [Math]::Max([long]0, [long]$PrerequisiteInstallBytes)
    $safety = [Math]::Max([long]0, [long]$SafetyReserveBytes)

    # ---- component estimates -------------------------------------------
    $itemDefinitions = @()

    $prerequisiteRequired = $download + $install
    $prerequisiteNote = 'all required prerequisites present: no install space needed'
    if ($prerequisiteRequired -gt 0) {
        $prerequisiteNote = ('missing prerequisites: {0} download + {1} installed' -f (Format-SpaceSize $download), (Format-SpaceSize $install))
    }
    $itemDefinitions += [pscustomobject]@{
        Name = 'prerequisites'; Kind = 'prerequisite'; Location = 'tools'
        RequiredBytes = $prerequisiteRequired; Note = $prerequisiteNote
    }

    $sourceRequired = [long]0
    $sourceNote = ''
    if ($SourceKind -eq 'existing') {
        $sourceNote = 'existing in-place repository reused: no source copy needed'
    } elseif ($SourceBytes -gt 0) {
        $sourceRequired = [long]$SourceBytes
        $sourceNote = ('explicit source size input; the default fresh-source estimate is {0}' -f (Format-SpaceSize $script:SpaceSourceStageBytes))
    } else {
        $sourceRequired = $script:SpaceSourceStageBytes
        $sourceNote = ('fresh {0} source stage estimate' -f $SourceKind)
    }
    $itemDefinitions += [pscustomobject]@{
        Name = 'source'; Kind = 'source'; Location = 'repo'
        RequiredBytes = $sourceRequired; Note = $sourceNote
    }

    if ($Config -eq 'Debug') {
        $workspaceRequired = $script:SpaceWorkspaceDebugBytes
        $workspaceNote = 'build workspace (Debug: objects and PDBs are larger)'
    } else {
        $workspaceRequired = $script:SpaceWorkspaceOtherBytes
        if ($Config -eq 'Fast' -or $Config -eq 'Bench') {
            $workspaceNote = ('build workspace ({0}: development configuration estimated like Release; packages are native .zip)' -f $Config)
        } else { $workspaceNote = ('build workspace for a {0} build' -f $Config) }
    }
    $itemDefinitions += [pscustomobject]@{
        Name = 'build_workspace'; Kind = 'build'; Location = 'repo'
        RequiredBytes = $workspaceRequired; Note = $workspaceNote
    }

    $packagesRequired = $script:SpacePackageBothBytes
    $packagesNote = 'REX + M2EX packages (previous matching build sizes)'
    if ($normalizedTarget -eq 'rex') {
        $packagesRequired = $script:SpacePackageRexBytes
        $packagesNote = 'REX package only (previous matching build size)'
    } elseif ($normalizedTarget -eq 'm2ex') {
        $packagesRequired = $script:SpacePackageM2exBytes
        $packagesNote = 'M2EX package only (previous matching build size)'
    }
    $itemDefinitions += [pscustomobject]@{
        Name = 'packages'; Kind = 'artifact'; Location = 'pipeline'
        RequiredBytes = $packagesRequired; Note = $packagesNote
    }

    $itemDefinitions += [pscustomobject]@{
        Name = 'packaging_temp'; Kind = 'temp'; Location = 'pipeline'
        RequiredBytes = $script:SpacePackagingTempBytes; Note = 'packaging/verification temporary space'
    }

    $retentionRequired = [long]$retentionClamped * $script:SpaceRetentionPerBuildBytes
    $retentionNote = ('retention: keep the newest {0} build output folder(s) at ~{1} each' -f $retentionClamped, (Format-SpaceSize $script:SpaceRetentionPerBuildBytes))
    $itemDefinitions += [pscustomobject]@{
        Name = 'retention'; Kind = 'retention'; Location = 'pipeline'
        RequiredBytes = $retentionRequired; Note = $retentionNote
    }

    $itemDefinitions += [pscustomobject]@{
        Name = 'safety_reserve'; Kind = 'safety'; Location = 'repo'
        RequiredBytes = $safety; Note = 'space kept free after the build'
    }

    # ---- free space grouped by volume ----------------------------------
    $locationMap = [ordered]@{
        repo     = [pscustomobject]@{ Name = 'repo'; Path = [string]$RepoPath; FreeBytes = [Math]::Max([long]0, [long]$RepoFreeBytes) }
        pipeline = [pscustomobject]@{ Name = 'pipeline'; Path = [string]$PipelinePath; FreeBytes = [Math]::Max([long]0, [long]$PipelineFreeBytes) }
        tools    = [pscustomobject]@{ Name = 'tools'; Path = [string]$ToolsPath; FreeBytes = [Math]::Max([long]0, [long]$ToolsFreeBytes) }
    }

    $volumeGroups = [ordered]@{}
    foreach ($definition in $itemDefinitions) {
        $location = $locationMap[[string]$definition.Location]
        $volumeKey = Get-SpaceVolumeKey -Path ([string]$location.Path)
        if (-not $volumeKey) { $volumeKey = [string]$definition.Location }
        if (-not $volumeGroups.Contains($volumeKey)) {
            $volumeGroups[$volumeKey] = [ordered]@{
                Volume         = $volumeKey
                Paths          = @()
                RequiredBytes  = [long]0
                AvailableBytes = [long]$location.FreeBytes
                FreeAfterBytes = [long]0
                Ok             = $true
                ShortfallBytes = [long]0
            }
        }
        $group = $volumeGroups[$volumeKey]
        $paths = @($group['Paths'])
        if ($paths -notcontains [string]$location.Path) { $paths += [string]$location.Path }
        $group['Paths'] = $paths
        $group['RequiredBytes'] = [long]$group['RequiredBytes'] + [long]$definition.RequiredBytes
        # A volume can be referenced through several paths; be conservative and
        # keep the smallest free-space figure reported for it.
        if ([long]$location.FreeBytes -lt [long]$group['AvailableBytes']) { $group['AvailableBytes'] = [long]$location.FreeBytes }
    }

    foreach ($key in @($volumeGroups.Keys)) {
        $group = $volumeGroups[$key]
        $group['FreeAfterBytes'] = [long]$group['AvailableBytes'] - [long]$group['RequiredBytes']
        if ([long]$group['FreeAfterBytes'] -lt 0) {
            $group['Ok'] = $false
            $group['ShortfallBytes'] = [long](0 - [long]$group['FreeAfterBytes'])
        } else {
            $group['Ok'] = $true
            $group['ShortfallBytes'] = [long]0
        }
    }

    # ---- flatten items and volumes -------------------------------------
    $items = @()
    foreach ($definition in $itemDefinitions) {
        $location = $locationMap[[string]$definition.Location]
        $volumeKey = Get-SpaceVolumeKey -Path ([string]$location.Path)
        if (-not $volumeKey) { $volumeKey = [string]$definition.Location }
        $group = $volumeGroups[$volumeKey]
        $items += [pscustomobject]@{
            Name           = [string]$definition.Name
            Kind           = [string]$definition.Kind
            Location       = [string]$definition.Location
            Path           = [string]$location.Path
            Volume         = [string]$group['Volume']
            RequiredBytes  = [long]$definition.RequiredBytes
            AvailableBytes = [long]$group['AvailableBytes']
            FreeAfterBytes = [long]$group['FreeAfterBytes']
            Ok             = [bool]$group['Ok']
            Note           = [string]$definition.Note
        }
    }

    $volumes = @()
    $availableTotal = [long]0
    $shortfallTotal = [long]0
    $requiredTotal = [long]0
    foreach ($definition in $itemDefinitions) { $requiredTotal += [long]$definition.RequiredBytes }
    foreach ($key in @($volumeGroups.Keys)) {
        $group = $volumeGroups[$key]
        $availableTotal += [long]$group['AvailableBytes']
        $shortfallTotal += [long]$group['ShortfallBytes']
        $volumes += [pscustomobject]@{
            Volume         = [string]$group['Volume']
            Paths          = @($group['Paths'])
            RequiredBytes  = [long]$group['RequiredBytes']
            AvailableBytes = [long]$group['AvailableBytes']
            FreeAfterBytes = [long]$group['FreeAfterBytes']
            Ok             = [bool]$group['Ok']
            ShortfallBytes = [long]$group['ShortfallBytes']
        }
    }

    $ok = (@($volumes | Where-Object { -not $_.Ok }).Count -eq 0)

    # ---- human notes ----------------------------------------------------
    $notes = @()
    $notes += 'Estimates are approximate and conservative; they are based on the selected configuration/target, the retention setting and known package sizes.'
    if ($volumes.Count -eq 1) {
        $notes += ('RepoPath, PipelineRoot and ToolsDir are on the same volume ({0}); their requirements are combined for that volume.' -f $volumes[0].Volume)
    } elseif ($volumes.Count -gt 1) {
        $notes += 'Requirements are checked per volume because RepoPath, PipelineRoot and ToolsDir are on different volumes.'
    }
    if ($prerequisiteRequired -gt 0) {
        $notes += 'Prerequisite figures include installer downloads and installed size; Visual Studio itself installs on the system drive (C:), which is not part of this comparison.'
    }
    if ($SourceKind -eq 'existing') {
        $notes += 'Source staging is 0 because the existing in-place repository will be reused.'
    }
    if ($Config -eq 'Fast' -or $Config -eq 'Bench') {
        $notes += ($Config + ' is a development configuration: estimated like Release for the build workspace; packages are produced by the tool''s native zip packager (<GAME>-' + $Config + '.zip).')
    }
    if (-not $ok) {
        foreach ($volume in @($volumes | Where-Object { -not $_.Ok })) {
            $notes += ('Free up about {0} on volume {1} ({2}) or choose a smaller configuration/target and prune older builds.' -f `
                    (Format-SpaceSize ([long]$volume.ShortfallBytes)), $volume.Volume, (@($volume.Paths) -join ', '))
        }
    }

    return [pscustomobject]@{
        Schema             = 1
        Ok                 = $ok
        Config             = $Config
        Target             = $normalizedTarget
        SourceKind         = $SourceKind
        SourceBytes        = [long]$SourceBytes
        RetentionCount     = $retentionClamped
        SafetyReserveBytes = $safety
        RequiredBytes      = $requiredTotal
        AvailableBytes     = $availableTotal
        ShortfallBytes     = $shortfallTotal
        Items              = @($items)
        Volumes            = @($volumes)
        Notes              = @($notes)
    }
}

function Format-BuildSpacePlan {
    <#
    .SYNOPSIS
      Renders a Get-BuildSpacePlan result as short human-readable lines
      (headline + per-volume budget + component breakdown + notes). The first
      line starts with "SPACE OK" or "WARNING: theoretically not enough free
      space ..." so callers/tests can key off it.
    #>
    param([Parameter(Mandatory = $true)]$Plan)
    $statusLine = 'SPACE OK'
    if (-not $Plan.Ok) {
        $statusLine = ('WARNING: theoretically not enough free space (short by {0})' -f (Format-SpaceSize ([long]$Plan.ShortfallBytes)))
    }
    $volumesText = (@($Plan.Volumes) | ForEach-Object { $_.Volume }) -join ', '
    $lines = @()
    $lines += ('{0} - predicted need {1}, free {2} on {3}' -f $statusLine, (Format-SpaceSize ([long]$Plan.RequiredBytes)), (Format-SpaceSize ([long]$Plan.AvailableBytes)), $volumesText)
    foreach ($volume in @($Plan.Volumes)) {
        $marker = 'ok'
        if (-not $volume.Ok) { $marker = ('SHORT {0}' -f (Format-SpaceSize ([long]$volume.ShortfallBytes))) }
        $lines += ('  volume {0} - need {1}, free {2}, after {3} ({4})' -f `
                $volume.Volume, (Format-SpaceSize ([long]$volume.RequiredBytes)), (Format-SpaceSize ([long]$volume.AvailableBytes)), (Format-SpaceSize ([long]$volume.FreeAfterBytes)), $marker)
    }
    $pathParts = @()
    foreach ($locationName in @('repo', 'pipeline', 'tools')) {
        $locationItem = @($Plan.Items | Where-Object { $_.Location -eq $locationName })[0]
        if ($null -eq $locationItem) { continue }
        $pathText = [string]$locationItem.Path
        if (-not $pathText) { $pathText = '(not set)' }
        $pathParts += ('{0} {1} ({2} free)' -f $locationName, $pathText, (Format-SpaceSize ([long]$locationItem.AvailableBytes)))
    }
    if ($pathParts.Count -gt 0) { $lines += ('  paths: ' + ($pathParts -join '; ')) }
    $itemParts = @()
    foreach ($item in @($Plan.Items)) {
        if ([long]$item.RequiredBytes -le 0) { continue }
        $itemParts += ('{0} {1}' -f $item.Name, (Format-SpaceSize ([long]$item.RequiredBytes)))
    }
    if ($itemParts.Count -gt 0) { $lines += ('  includes: ' + ($itemParts -join ' + ')) }
    else { $lines += '  includes: nothing to predict (all prerequisites present)' }
    foreach ($note in @($Plan.Notes)) {
        if ($note) { $lines += ('  note: ' + $note) }
    }
    return ($lines -join "`r`n")
}
