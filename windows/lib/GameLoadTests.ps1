#Requires -Version 5.1
<#
.SYNOPSIS
  Opt-in game-load smoke tests for the M2TW Windows build manager.

.DESCRIPTION
  This module is dot-sourced by windows/M2TW-Build-Manager.ps1 (after the
  Settings/GameDirs modules) and is also dot-sourceable on its own for the
  cross-platform test suite. It is completely inactive unless the manager is
  started with one of the -Test* switches: the tests are NEVER wired into
  builds, installs, timers or the GUI, and the default GUI behaviour is
  unchanged.

  What a test does for each requested engine + screen case:

    1. resolve the game directory (explicit switch > settings
       InstallTargets > managed install root > installs.json record > patched
       candidates from Find-GameDirectories; the directory must contain
       REX.exe / M2EX.exe);
    2. setup checks: Steam running (test hook M2TW_TEST_SKIP_STEAM=1), the
       same game executable not already running;
    3. copy an existing <game dir>\system.log.txt to the run output directory
       as <game>-before-system.log.txt (the game overwrites this log on every
       launch; the original is never moved/deleted);
    4. launch the game with the proven engine recipes, capture stdout/stderr
       to <game>-<case>-console.log, poll the engine log for the case marker
       and close the game window automatically;
    5. kill only the process tree this run started, copy the final
       system.log.txt to <game>-<case>-system.log.txt and report PASS/FAIL.

  Engine recipes (proven; do not change without new evidence):

    REX  (RTW engine, REX.exe)  base: -ne -nm -screen_res:1024,768
      menu     : (no bypass argument)
      campaign : -strat:<campaign-name>        (default imperial_campaign)
      battle   : -battle:<battle-name> -ai     (default custom/Battle_of_Asculum)
    M2EX (M2TW engine, M2EX.exe) base: --video.windowed
      menu     : (no bypass argument)
      campaign : --misc.bypass_to_strategy=<campaign-name>
      battle   : --debug.bypass_to_battle=<battle-name> --ai.debug
                 (default battle world agincourt)
    optional mod: -mod:<mod> (REX) / --features.mod=<mod> (M2EX)

  Markers (shared engine code; benign "[core.assert] [error] DATA:" lines
  appear even on success and are deliberately ignored):

    menu     : log contains "phase ProcessInit -> DataBuild" AND "FrameStats",
               and the process has been alive for the 10 s menu settle;
    campaign : log contains "phase DataBuild -> CampaignStart";
    battle   : log contains "Conflict Phase".

  Exit codes: 0 = all requested cases passed (or were skipped), 1 = at least
  one FAIL, 2 = setup error (no resolvable game dir, Steam missing, game
  already running, unreadable output dir, bad arguments).

  Windows PowerShell 5.1 compatible. The pure helpers (argument construction,
  marker/verdict detection, file names, game-dir resolution, report/exit-code
  mapping, option parsing, Steam hook) are exercised on any platform by
  windows/tests/game-load-tests.ps1 with fake game dirs and logs under temp
  directories; nothing here needs WinForms.

.NOTES
  Part of the M2TW build tool (Windows-only, no VM/SSH), v0.0021.
  Real game launches need Steam running and an installed patched build
  (REX.exe/M2EX.exe); the authoring/test environment never launches a game.
#>

# --------------------------------------------------------------------------
# Definitions, engine argument construction and case configuration (pure)
# --------------------------------------------------------------------------

function Get-GameLoadTestDefinition {
    <#
    .SYNOPSIS
      Static per-engine recipe used by the game-load tests.
    .OUTPUTS
      PSCustomObject: Game, ShortName, DisplayName, BuildExe, ProcessName,
      BaseArguments, CampaignSwitch, BattleSwitch, ModSwitch,
      BattleExtraArguments, DefaultCampaignName, DefaultBattleName.
    #>
    param([Parameter(Mandatory = $true)][ValidateSet('rex', 'm2ex')][string]$Game)
    switch ($Game) {
        'rex' {
            return [pscustomobject]@{
                Game                  = 'rex'
                ShortName             = 'REX'
                DisplayName           = 'REX (Rome: Total War)'
                BuildExe              = 'REX.exe'
                ProcessName           = 'REX'
                BaseArguments         = @('-ne', '-nm', '-screen_res:1024,768')
                CampaignSwitch        = '-strat:'
                BattleSwitch          = '-battle:'
                ModSwitch             = '-mod:'
                BattleExtraArguments  = @('-ai')
                DefaultCampaignName   = 'imperial_campaign'
                DefaultBattleName     = 'custom/Battle_of_Asculum'
            }
        }
        'm2ex' {
            return [pscustomobject]@{
                Game                  = 'm2ex'
                ShortName             = 'M2EX'
                DisplayName           = 'M2EX (Medieval II: Total War)'
                BuildExe              = 'M2EX.exe'
                ProcessName           = 'M2EX'
                BaseArguments         = @('--video.windowed')
                CampaignSwitch        = '--misc.bypass_to_strategy='
                BattleSwitch          = '--debug.bypass_to_battle='
                ModSwitch             = '--features.mod='
                BattleExtraArguments  = @('--ai.debug')
                DefaultCampaignName   = 'imperial_campaign'
                DefaultBattleName     = 'agincourt'
            }
        }
    }
    throw "unknown game: $Game"
}

function New-GameLoadTestLaunchArguments {
    <#
    .SYNOPSIS
      Pure engine launch-argument list for one game + case.
    .DESCRIPTION
      Base arguments first, then the optional mod switch, then the case
      bypass argument (and -ai/--ai.debug for battles). A missing campaign or
      battle name falls back to the recipe default.
    .EXAMPLE
      New-GameLoadTestLaunchArguments -Game rex -Case battle
      # -> -ne -nm -screen_res:1024,768 -battle:custom/Battle_of_Asculum -ai
    #>
    param(
        [Parameter(Mandatory = $true)][ValidateSet('rex', 'm2ex')][string]$Game,
        [Parameter(Mandatory = $true)][ValidateSet('menu', 'campaign', 'battle')][string]$Case,
        [string]$Mod = '',
        [string]$CampaignName = '',
        [string]$BattleName = ''
    )
    $definition = Get-GameLoadTestDefinition -Game $Game
    $arguments = @($definition.BaseArguments)
    $modName = ([string]$Mod).Trim()
    if ($modName) { $arguments += ($definition.ModSwitch + $modName) }
    switch ($Case) {
        'campaign' {
            $name = ([string]$CampaignName).Trim()
            if (-not $name) { $name = $definition.DefaultCampaignName }
            $arguments += ($definition.CampaignSwitch + $name)
        }
        'battle' {
            $name = ([string]$BattleName).Trim()
            if (-not $name) { $name = $definition.DefaultBattleName }
            $arguments += ($definition.BattleSwitch + $name)
            foreach ($extra in @($definition.BattleExtraArguments)) { $arguments += [string]$extra }
        }
    }
    return $arguments
}

function New-GameLoadTestArgumentString {
    <#
    .SYNOPSIS
      Formats an argument array as one Windows command line (same quoting rules
      as windows/lib/Runner.ps1 ConvertTo-ProcessArgumentString) so
      Start-Process -ArgumentList receives a correctly quoted string.
    #>
    param([string[]]$Arguments = @())
    $parts = @()
    foreach ($argument in @($Arguments)) {
        if ($null -eq $argument) { continue }
        $text = [string]$argument
        if ($text.Length -eq 0) { $parts += '""'; continue }
        if ($text -notmatch '[\s"]') { $parts += $text; continue }
        $builder = New-Object System.Text.StringBuilder
        [void]$builder.Append('"')
        $backslashes = 0
        foreach ($character in $text.ToCharArray()) {
            if ($character -eq [char]'\') {
                $backslashes++
                continue
            }
            if ($character -eq [char]'"') {
                if ($backslashes -gt 0) { [void]$builder.Append((('\' * (($backslashes * 2) + 1)) -join '')) }
                else { [void]$builder.Append('\') }
                [void]$builder.Append('"')
                $backslashes = 0
                continue
            }
            if ($backslashes -gt 0) {
                [void]$builder.Append((('\' * $backslashes) -join ''))
                $backslashes = 0
            }
            [void]$builder.Append($character)
        }
        if ($backslashes -gt 0) { [void]$builder.Append((('\' * ($backslashes * 2)) -join '')) }
        [void]$builder.Append('"')
        $parts += $builder.ToString()
    }
    return ($parts -join ' ')
}

function Get-GameLoadTestCaseTimeout {
    <#
    .SYNOPSIS
      Per-case timeout in seconds: menu 90, campaign 150, battle 150 by
      default; a positive -TimeoutSec overrides every case.
    #>
    param(
        [Parameter(Mandatory = $true)][ValidateSet('menu', 'campaign', 'battle')][string]$Case,
        [int]$TimeoutSec = 0
    )
    if ($TimeoutSec -gt 0) { return $TimeoutSec }
    switch ($Case) {
        'menu' { return 90 }
        'campaign' { return 150 }
        'battle' { return 150 }
    }
    return 150
}

function Get-GameLoadTestSelectedCases {
    <#
    .SYNOPSIS
      Selected cases in execution order (menu, campaign, battle).
    #>
    param(
        [switch]$Menu,
        [switch]$Campaign,
        [switch]$Battle,
        [switch]$All
    )
    $cases = @()
    if ($All -or $Menu) { $cases += 'menu' }
    if ($All -or $Campaign) { $cases += 'campaign' }
    if ($All -or $Battle) { $cases += 'battle' }
    return @($cases)
}

function Test-GameLoadTestRequested {
    <#
    .SYNOPSIS
      True when any of the game-load test switches was supplied.
    #>
    param(
        [switch]$Menu,
        [switch]$Campaign,
        [switch]$Battle,
        [switch]$All
    )
    return ((Get-GameLoadTestSelectedCases -Menu:$Menu -Campaign:$Campaign -Battle:$Battle -All:$All).Count -gt 0)
}

function New-GameLoadTestOptions {
    <#
    .SYNOPSIS
      Normalised options for one game-load test run (pure; the manager calls
      this after parameter binding, the tests call it directly).
    .OUTPUTS
      Ordered dictionary with Requested, Cases, Game, RexDir, M2exDir, Mod,
      CampaignName, BattleName, TimeoutSec, OutDir, Json, Settings.
    #>
    param(
        [switch]$Menu,
        [switch]$Campaign,
        [switch]$Battle,
        [switch]$All,
        [ValidateSet('rex', 'm2ex', 'both')][string]$Game = 'both',
        [string]$RexDir = '',
        [string]$M2exDir = '',
        [string]$Mod = '',
        [string]$CampaignName = '',
        [string]$BattleName = '',
        [int]$TimeoutSec = 0,
        [string]$OutDir = '',
        [switch]$Json,
        $Settings = $null
    )
    if ($Game -notin @('rex', 'm2ex', 'both')) { throw ("invalid -TestGame value: '{0}' (use rex, m2ex or both)" -f $Game) }
    if ($TimeoutSec -lt 0) { throw ("invalid -TestTimeoutSec value: {0} (must be 0 or a positive number of seconds)" -f $TimeoutSec) }
    $cases = @(Get-GameLoadTestSelectedCases -Menu:$Menu -Campaign:$Campaign -Battle:$Battle -All:$All)
    # Note: avoid a local named $campaign - PowerShell variables are
    # case-insensitive and it would collide with the [switch]$Campaign parameter.
    $campaignValue = ([string]$CampaignName).Trim()
    if (-not $campaignValue) { $campaignValue = 'imperial_campaign' }
    return [ordered]@{
        Requested    = ($cases.Count -gt 0)
        Cases        = @($cases)
        Game         = $Game
        RexDir       = ([string]$RexDir).Trim()
        M2exDir      = ([string]$M2exDir).Trim()
        Mod          = ([string]$Mod).Trim()
        CampaignName = $campaignValue
        BattleName   = ([string]$BattleName).Trim()
        TimeoutSec   = $TimeoutSec
        OutDir       = ([string]$OutDir).Trim()
        Json         = [bool]$Json
        Settings     = $Settings
    }
}

# --------------------------------------------------------------------------
# Output directory / file naming (pure)
# --------------------------------------------------------------------------

function Get-GameLoadTestDefaultOutRoot {
    <#
    .SYNOPSIS
      Default parent directory for game-load test runs:
      %LOCALAPPDATA%\M2TW-Build-Manager\game-tests (temp fallback for tests).
    #>
    if ($env:LOCALAPPDATA) {
        return [IO.Path]::Combine($env:LOCALAPPDATA, 'M2TW-Build-Manager', 'game-tests')
    }
    return [IO.Path]::Combine([IO.Path]::GetTempPath(), 'M2TW-Build-Manager', 'game-tests')
}

function Get-GameLoadTestOutputDirectory {
    <#
    .SYNOPSIS
      Resolves the run output directory: an explicit -TestOutDir or the
      default root plus a UTC timestamp folder.
    #>
    param(
        [string]$OutDir = '',
        [string]$Timestamp = ''
    )
    if ($OutDir) {
        try { return [IO.Path]::GetFullPath($OutDir) } catch { throw ("invalid -TestOutDir value: {0}" -f $OutDir) }
    }
    $stamp = ([string]$Timestamp).Trim()
    if (-not $stamp) { $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmss') }
    return [IO.Path]::Combine((Get-GameLoadTestDefaultOutRoot), $stamp)
}

function Get-GameLoadTestBeforeLogFileName {
    <#
    .SYNOPSIS
      Name of the per-game "log before the launch" copy in the run directory
      (the game overwrites system.log.txt on every launch).
    #>
    param([Parameter(Mandatory = $true)][ValidateSet('rex', 'm2ex')][string]$Game)
    return ($Game + '-before-system.log.txt')
}

function Get-GameLoadTestCaseFileNames {
    <#
    .SYNOPSIS
      Names of the per-case console/system logs and the per-game before-log
      copy inside the run output directory.
    #>
    param(
        [Parameter(Mandatory = $true)][ValidateSet('rex', 'm2ex')][string]$Game,
        [Parameter(Mandatory = $true)][ValidateSet('menu', 'campaign', 'battle')][string]$Case
    )
    return [pscustomobject]@{
        ConsoleLog = ($Game + '-' + $Case + '-console.log')
        SystemLog  = ($Game + '-' + $Case + '-system.log.txt')
        BeforeLog  = (Get-GameLoadTestBeforeLogFileName -Game $Game)
    }
}

# --------------------------------------------------------------------------
# Engine-log markers and verdicts (pure)
# --------------------------------------------------------------------------

function Get-GameLoadTestMarkerPatterns {
    <#
    .SYNOPSIS
      Regular expressions that prove the requested screen loaded. The menu
      case needs both markers (DataBuild phase + FrameStats).
    #>
    param([Parameter(Mandatory = $true)][ValidateSet('menu', 'campaign', 'battle')][string]$Case)
    switch ($Case) {
        'menu' { return @('phase\s+ProcessInit\s*->\s*DataBuild', 'FrameStats') }
        'campaign' { return @('phase\s+DataBuild\s*->\s*CampaignStart') }
        'battle' { return @('Conflict\s+Phase') }
    }
    return @()
}

function Get-GameLoadTestMarkerName {
    param([Parameter(Mandatory = $true)][ValidateSet('menu', 'campaign', 'battle')][string]$Case)
    switch ($Case) {
        'menu' { return 'phase ProcessInit -> DataBuild + FrameStats' }
        'campaign' { return 'phase DataBuild -> CampaignStart' }
        'battle' { return 'Conflict Phase' }
    }
    return $Case
}

function Test-GameLoadTestMarker {
    <#
    .SYNOPSIS
      Detects the case marker in the engine log text.
    .OUTPUTS
      PSCustomObject: Case, Matched, Marker (contract marker string),
      NeedsSettle (menu markers seen but the process has not been alive for
      the menu settle yet), Missing (unmatched patterns), MenuSettleSeconds.
    #>
    param(
        [Parameter(Mandatory = $true)][ValidateSet('menu', 'campaign', 'battle')][string]$Case,
        [string]$LogText = '',
        [double]$AliveSeconds = 0,
        [double]$MenuSettleSeconds = 10
    )
    $text = [string]$LogText
    $patterns = @(Get-GameLoadTestMarkerPatterns -Case $Case)
    $missing = @()
    foreach ($pattern in $patterns) {
        if ($text -notmatch $pattern) { $missing += $pattern }
    }
    $allMatched = ($missing.Count -eq 0)
    $needsSettle = $false
    if ($allMatched -and $Case -eq 'menu' -and $AliveSeconds -lt $MenuSettleSeconds) { $needsSettle = $true }
    $detail = ''
    if (-not $allMatched) {
        $detail = ('missing engine-log marker(s): ' + ($missing -join ', '))
    } elseif ($needsSettle) {
        $detail = ('menu markers seen; waiting for the {0} s alive settle' -f [int]$MenuSettleSeconds)
    }
    return [pscustomobject]@{
        Case              = $Case
        Matched           = ($allMatched -and (-not $needsSettle))
        Marker            = (Get-GameLoadTestMarkerName -Case $Case)
        NeedsSettle       = $needsSettle
        Missing           = @($missing)
        Detail            = $detail
        MenuSettleSeconds = $MenuSettleSeconds
    }
}

function Get-GameLoadTestLogTail {
    <#
    .SYNOPSIS
      Last N lines of the engine log (for FAIL details).
    #>
    param([string]$Text = '', [int]$Lines = 40)
    if (-not $Text) { return '' }
    if ($Lines -lt 1) { $Lines = 1 }
    $all = @([string]$Text -split "\r?\n")
    if ($all.Count -le $Lines) { return ($all -join [Environment]::NewLine) }
    $start = $all.Count - $Lines
    return (($all[$start..($all.Count - 1)]) -join [Environment]::NewLine)
}

function Get-GameLoadTestVerdict {
    <#
    .SYNOPSIS
      Turns one poll observation into a verdict: 'pass', 'fail' or 'wait'
      (keep polling). PASS requires the marker AND a live process; a menu PASS
      also requires the 10 s alive settle.
    .OUTPUTS
      PSCustomObject: Status pass|fail|wait, Marker, Detail, LogTail.
    #>
    param(
        [Parameter(Mandatory = $true)][ValidateSet('menu', 'campaign', 'battle')][string]$Case,
        [string]$LogText = '',
        [double]$AliveSeconds = 0,
        [bool]$ProcessExited = $false,
        [bool]$TimedOut = $false,
        $ExitCode = $null,
        [int]$LogTailLines = 40,
        [double]$MenuSettleSeconds = 10
    )
    $marker = Test-GameLoadTestMarker -Case $Case -LogText $LogText -AliveSeconds $AliveSeconds -MenuSettleSeconds $MenuSettleSeconds
    $tail = Get-GameLoadTestLogTail -Text $LogText -Lines $LogTailLines
    if ($ProcessExited) {
        $detail = ('the game exited before the {0} verdict' -f $Case)
        if ($marker.Matched) { $detail = ('the game exited after the {0} marker appeared but before the verdict' -f $Case) }
        if ($null -ne $ExitCode) { $detail = ($detail + ' (exit code ' + [string]$ExitCode + ')') }
        return [pscustomobject]@{ Status = 'fail'; Marker = ''; Detail = $detail; LogTail = $tail }
    }
    if ($TimedOut) {
        return [pscustomobject]@{
            Status   = 'fail'
            Marker   = ''
            Detail   = ('timeout after {0:N1} s waiting for the {1} marker' -f $AliveSeconds, $Case)
            LogTail  = $tail
        }
    }
    if ($marker.Matched) {
        return [pscustomobject]@{ Status = 'pass'; Marker = $marker.Marker; Detail = ''; LogTail = $tail }
    }
    return [pscustomobject]@{ Status = 'wait'; Marker = ''; Detail = $marker.Detail; LogTail = $tail }
}

# --------------------------------------------------------------------------
# Steam / game-directory resolution (mirrors the Games tab helpers)
# --------------------------------------------------------------------------

function Test-GameLoadTestSteamRunning {
    <#
    .SYNOPSIS
      True when a Steam process is running. The test hook
      M2TW_TEST_SKIP_STEAM=1 (or -Skip) bypasses the check for automated
      tests; a real run must have Steam running and signed in.
    #>
    param([switch]$Skip)
    if ($Skip -or $env:M2TW_TEST_SKIP_STEAM -eq '1') {
        return [pscustomobject]@{
            Running = $true
            Skipped = $true
            Detail  = 'Steam check skipped by the test hook (M2TW_TEST_SKIP_STEAM=1).'
        }
    }
    $processes = @()
    try { $processes = @(Get-Process -Name 'steam' -ErrorAction SilentlyContinue) } catch { $processes = @() }
    if ($processes.Count -gt 0) {
        return [pscustomobject]@{
            Running = $true
            Skipped = $false
            Detail  = ('Steam is running (pid {0}).' -f $processes[0].Id)
        }
    }
    return [pscustomobject]@{
        Running = $false
        Skipped = $false
        Detail  = 'Steam is not running. Start Steam, sign in, then rerun the game load tests.'
    }
}

function Get-GameLoadTestSetupErrors {
    <#
    .SYNOPSIS
      Pure setup-error list for a run: plan errors + Steam state + already
      running game executables. The runner passes the Steam state it detected
      (Test-GameLoadTestSteamRunning) so this stays testable without a Steam
      installation.
    .OUTPUTS
      String array (empty when the setup is clean).
    #>
    param(
        $Plan = $null,
        $SteamState = $null,
        [string[]]$RunningProcessNames = @(),
        [switch]$SkipSteamCheck
    )
    $errors = @()
    if ($null -ne $Plan) {
        foreach ($planError in @($Plan.SetupErrors)) {
            if ($planError) { $errors += [string]$planError }
        }
    }
    $state = $SteamState
    if ($null -eq $state) { $state = Test-GameLoadTestSteamRunning -Skip:$SkipSteamCheck }
    if (($null -ne $state) -and (-not [bool]$state.Running)) { $errors += [string]$state.Detail }
    foreach ($name in @($RunningProcessNames)) {
        if (-not $name) { continue }
        $errors += ('a copy of {0} is already running; close the running game first' -f [string]$name)
    }
    return @($errors)
}

function Add-GameLoadTestDirAttempt {
    <#
    .SYNOPSIS
      Adds one candidate directory to a resolution attempt list.
    #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.ArrayList]$Attempts,
        [Parameter(Mandatory = $true)][string]$Source,
        [string]$Directory = ''
    )
    $text = ([string]$Directory).Trim()
    if (-not $text) { return }
    $text = $text.Trim('"').Trim()
    $full = ''
    try { $full = [IO.Path]::GetFullPath($text) } catch { return }
    if (-not $full) { return }
    [void]$Attempts.Add([pscustomobject]@{ Source = $Source; Directory = $full })
}

function Resolve-GameLoadTestGameDirs {
    <#
    .SYNOPSIS
      Resolves the REX and M2EX game directories for the game-load tests.

    .DESCRIPTION
      Resolution order per game (first candidate that exists AND contains the
      build executable wins):

        explicit -TestRexDir/-TestM2exDir argument > settings InstallTargets >
        managed install root (Get-ManagedInstallRoot) > installs.json record
        (Get-InstallRecords) > patched candidates from Find-GameDirectories.

      A game is only usable when its directory contains REX.exe/M2EX.exe
      (an installed patched build). Nothing is written here.
    .PARAMETER SteamRoots
      Inspect these Steam roots instead of the registry (test fixtures).
    .PARAMETER ExtraRoots
      Extra directories to shallow-scan in addition to settings ExtraGameRoots.
    .PARAMETER SkipDetection
      Do not call Find-GameDirectories (tests / no-Steam machines).
    .OUTPUTS
      PSCustomObject: Games (array of per-game results: Game, ShortName,
      Directory, ExePath, Source, Ok, Reason, Attempts), Rex, M2ex.
    #>
    param(
        $Settings = $null,
        [string]$RexDir = '',
        [string]$M2exDir = '',
        [string[]]$SteamRoots = @(),
        [string[]]$ExtraRoots = @(),
        [switch]$SkipDetection
    )
    $settingsExtraRoots = @()
    if ($Settings -is [System.Collections.IDictionary]) {
        foreach ($root in @($Settings['ExtraGameRoots'])) { if ($root) { $settingsExtraRoots += [string]$root } }
    }
    $detected = @()
    if (-not $SkipDetection -and (Get-Command Find-GameDirectories -ErrorAction SilentlyContinue)) {
        $allExtraRoots = @($ExtraRoots) + @($settingsExtraRoots)
        $detected = @(Find-GameDirectories -SteamRoots @($SteamRoots) -ExtraRoots @($allExtraRoots))
    }
    $installRecords = @()
    if (Get-Command Get-InstallRecords -ErrorAction SilentlyContinue) {
        try { $installRecords = @(Get-InstallRecords) } catch { $installRecords = @() }
    }
    $games = @()
    $byGame = @{}
    foreach ($game in @('rex', 'm2ex')) {
        $definition = Get-GameLoadTestDefinition -Game $game
        $attempts = New-Object System.Collections.ArrayList
        $explicit = ''
        if ($game -eq 'rex') { $explicit = $RexDir } else { $explicit = $M2exDir }
        if ($explicit) {
            # An explicit -TestRexDir/-TestM2exDir is an override: when it does
            # not contain the build executable that is a setup error, not a
            # silent fallback to the other candidates.
            Add-GameLoadTestDirAttempt -Attempts $attempts -Source 'argument' -Directory $explicit
        } else {
            $settingsTarget = ''
            if ($Settings -is [System.Collections.IDictionary]) {
                $installTargets = $Settings['InstallTargets']
                if ($installTargets -is [System.Collections.IDictionary]) { $settingsTarget = [string]$installTargets[$game] }
            }
            if ($settingsTarget) { Add-GameLoadTestDirAttempt -Attempts $attempts -Source 'settings InstallTargets' -Directory $settingsTarget }
            if (Get-Command Get-ManagedInstallRoot -ErrorAction SilentlyContinue) {
                $managedRoot = Get-ManagedInstallRoot -Game $game -Settings $Settings
                if ($managedRoot) { Add-GameLoadTestDirAttempt -Attempts $attempts -Source 'managed install root' -Directory $managedRoot }
            }
            foreach ($record in @($installRecords)) {
                if ($null -eq $record) { continue }
                $recordGame = ''
                try { $recordGame = ([string]$record.game).ToLowerInvariant() } catch { $recordGame = '' }
                if ($recordGame -ne $game) { continue }
                Add-GameLoadTestDirAttempt -Attempts $attempts -Source 'install record' -Directory ([string]$record.target)
            }
            foreach ($candidate in @($detected)) {
                if ($null -eq $candidate) { continue }
                if ([string]$candidate.Game -ne $game) { continue }
                if (-not [bool]$candidate.HasBuild) { continue }
                Add-GameLoadTestDirAttempt -Attempts $attempts -Source ('game detection (' + [string]$candidate.Source + ')') -Directory ([string]$candidate.Path)
            }
        }
        $chosen = $null
        foreach ($attempt in $attempts) {
            if (-not (Test-Path -LiteralPath $attempt.Directory)) { continue }
            $exePath = [IO.Path]::Combine($attempt.Directory, $definition.BuildExe)
            if (-not (Test-Path -LiteralPath $exePath)) { continue }
            $chosen = [pscustomobject]@{
                Game      = $game
                ShortName = $definition.ShortName
                Directory = $attempt.Directory
                ExePath   = $exePath
                Source    = $attempt.Source
                Ok        = $true
                Reason    = ''
                Attempts  = @($attempts)
            }
            break
        }
        if ($null -eq $chosen) {
            $reason = ''
            if ($attempts.Count -eq 0) {
                $reason = ('no {0} game directory was configured or detected' -f $definition.ShortName)
            } else {
                $existing = @($attempts | Where-Object { Test-Path -LiteralPath $_.Directory })
                if ($existing.Count -eq 0) {
                    $reason = ('none of the configured {0} candidate directories exist' -f $definition.ShortName)
                } else {
                    $reason = ('no candidate {0} directory contains {1}' -f $definition.ShortName, $definition.BuildExe)
                }
            }
            $chosen = [pscustomobject]@{
                Game      = $game
                ShortName = $definition.ShortName
                Directory = ''
                ExePath   = ''
                Source    = ''
                Ok        = $false
                Reason    = $reason
                Attempts  = @($attempts)
            }
        }
        $games += $chosen
        $byGame[$game] = $chosen
    }
    return [pscustomobject]@{
        Games = @($games)
        Rex   = $byGame['rex']
        M2ex  = $byGame['m2ex']
    }
}

function New-GameLoadTestPlan {
    <#
    .SYNOPSIS
      Pure run plan from the options + resolved game dirs.
    .DESCRIPTION
      Default -TestGame both: an unresolvable game is skipped with a warning.
      Explicitly selecting one game that cannot be resolved is a setup error.
      No resolvable game at all is a setup error.
    .OUTPUTS
      PSCustomObject: Planned (resolved game infos to run), Skipped (game +
      reason), SetupErrors (strings).
    #>
    param(
        [Parameter(Mandatory = $true)]$Options,
        [Parameter(Mandatory = $true)]$Resolution
    )
    $selected = @()
    if ([string]$Options['Game'] -eq 'both') { $selected = @('rex', 'm2ex') } else { $selected = @([string]$Options['Game']) }
    $explicitSingle = ([string]$Options['Game'] -ne 'both')
    $planned = @()
    $skipped = @()
    $errors = @()
    foreach ($game in $selected) {
        $info = $null
        foreach ($candidate in @($Resolution.Games)) {
            if ([string]$candidate.Game -eq $game) { $info = $candidate; break }
        }
        if ($null -ne $info -and [bool]$info.Ok) { $planned += $info; continue }
        $reason = 'game directory could not be resolved'
        if ($null -ne $info -and $info.Reason) { $reason = [string]$info.Reason }
        if ($explicitSingle) {
            $errors += ('{0}: {1}' -f $game, $reason)
        } else {
            $skipped += [pscustomobject]@{ Game = $game; Reason = $reason }
        }
    }
    if ($planned.Count -eq 0 -and $errors.Count -eq 0) {
        $errors += 'no game directory could be resolved for either engine'
    }
    return [pscustomobject]@{
        Planned     = @($planned)
        Skipped     = @($skipped)
        SetupErrors = @($errors)
    }
}

# --------------------------------------------------------------------------
# Log preservation + safe reads (works while the game keeps the file open)
# --------------------------------------------------------------------------

function Read-GameLoadTestLogText {
    <#
    .SYNOPSIS
      Reads the engine log while the game keeps it open (FileShare.ReadWrite),
      with a normal read fallback. Returns '' when the log is absent/unreadable.
    #>
    param([string]$Path = '')
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return '' }
    $share = [System.IO.FileShare]([int][System.IO.FileShare]::ReadWrite -bor [int][System.IO.FileShare]::Delete)
    $stream = $null
    try {
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
        $reader = New-Object -TypeName System.IO.StreamReader -ArgumentList $stream
        try { return [string]$reader.ReadToEnd() } finally { $reader.Dispose() }
    } catch {
        try { return [string](Get-Content -LiteralPath $Path -Raw -ErrorAction Stop) } catch { return '' }
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function Copy-GameLoadTestLog {
    <#
    .SYNOPSIS
      Byte-copies a system.log.txt (possibly still open by the game) into the
      run output directory. Never moves/deletes/renames the original; a missing
      source is reported, not treated as an error.
    .OUTPUTS
      PSCustomObject: Copied, Source, Destination, Bytes, Detail.
    #>
    param(
        [string]$SourcePath = '',
        [Parameter(Mandatory = $true)][string]$DestinationPath
    )
    $result = [ordered]@{
        Copied      = $false
        Source      = [string]$SourcePath
        Destination = [string]$DestinationPath
        Bytes       = [long]0
        Detail      = ''
    }
    if (-not $SourcePath -or -not (Test-Path -LiteralPath $SourcePath)) {
        $result['Detail'] = 'no existing system.log.txt to preserve'
        return [pscustomobject]$result
    }
    $destinationDirectory = Split-Path -Parent $DestinationPath
    if ($destinationDirectory -and -not (Test-Path -LiteralPath $destinationDirectory)) {
        New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null
    }
    $share = [System.IO.FileShare]([int][System.IO.FileShare]::ReadWrite -bor [int][System.IO.FileShare]::Delete)
    $source = $null
    $destination = $null
    try {
        $source = [System.IO.File]::Open($SourcePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
        $destination = [System.IO.File]::Open($DestinationPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $source.CopyTo($destination)
        $result['Copied'] = $true
        $result['Bytes'] = [long]$source.Length
    } catch {
        $result['Detail'] = ('could not copy the engine log: ' + $_.Exception.Message)
    } finally {
        if ($null -ne $destination) { $destination.Dispose() }
        if ($null -ne $source) { $source.Dispose() }
    }
    return [pscustomobject]$result
}

# --------------------------------------------------------------------------
# Reporting (pure)
# --------------------------------------------------------------------------

function Get-GameLoadTestSummaryCounts {
    <#
    .SYNOPSIS
      Counts result statuses (pass/fail/skipped/error) for the report summary.
    #>
    param($Results = @())
    $pass = 0
    $fail = 0
    $skipped = 0
    $errorCount = 0
    foreach ($entry in @($Results)) {
        if ($null -eq $entry) { continue }
        $status = ''
        try { $status = ([string]$entry.status).ToLowerInvariant() } catch { $status = '' }
        switch ($status) {
            'pass' { $pass++ }
            'fail' { $fail++ }
            'skipped' { $skipped++ }
            'error' { $errorCount++ }
        }
    }
    return [ordered]@{ pass = $pass; fail = $fail; skipped = $skipped; error = $errorCount }
}

function New-GameLoadTestResultEntry {
    <#
    .SYNOPSIS
      One contract-shaped result object (ordered dictionary so the JSON keys
      keep their documented order).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Game,
        [Parameter(Mandatory = $true)][string]$Case,
        [Parameter(Mandatory = $true)][ValidateSet('pass', 'fail', 'skipped', 'error')][string]$Status,
        [string]$Marker = '',
        [double]$DurationSeconds = 0,
        $ExitCode = $null,
        [string]$ConsoleLog = '',
        [string]$SystemLog = '',
        [string]$Detail = ''
    )
    return [ordered]@{
        game            = $Game
        case            = $Case
        status          = $Status
        marker          = $Marker
        durationSeconds = [math]::Round([double]$DurationSeconds, 1)
        exitCode        = $ExitCode
        consoleLog      = $ConsoleLog
        systemLog       = $SystemLog
        detail          = $Detail
    }
}

function New-GameLoadTestReport {
    <#
    .SYNOPSIS
      Builds the schema-1 JSON report document (ordered dictionary).
    #>
    param(
        $Options = $null,
        $GameDirs = $null,
        $Results = @(),
        [DateTime]$StartedAt = ([DateTime]::UtcNow),
        [DateTime]$FinishedAt = ([DateTime]::UtcNow),
        [string]$Version = '',
        [string]$ToolName = 'M2TW-Build-Manager'
    )
    $rexDir = ''
    $m2exDir = ''
    if ($null -ne $GameDirs) {
        foreach ($item in @($GameDirs.Games)) {
            if ($null -eq $item) { continue }
            if ([string]$item.Game -eq 'rex' -and [bool]$item.Ok) { $rexDir = [string]$item.Directory }
            if ([string]$item.Game -eq 'm2ex' -and [bool]$item.Ok) { $m2exDir = [string]$item.Directory }
        }
    }
    $counts = Get-GameLoadTestSummaryCounts -Results $Results
    return [ordered]@{
        schema     = 1
        tool       = [string]$ToolName
        version    = [string]$Version
        startedAt  = $StartedAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        finishedAt = $FinishedAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        gameDirs   = [ordered]@{ rex = $rexDir; m2ex = $m2exDir }
        results    = @($Results)
        summary    = [ordered]@{
            pass    = [int]$counts['pass']
            fail    = [int]$counts['fail']
            skipped = [int]$counts['skipped']
            error   = [int]$counts['error']
        }
    }
}

function ConvertTo-GameLoadTestJson {
    <#
    .SYNOPSIS
      Serialises a report document (single JSON document, depth-safe).
    #>
    param([Parameter(Mandatory = $true)]$Report)
    return ($Report | ConvertTo-Json -Depth 12)
}

function Get-GameLoadTestExitCode {
    <#
    .SYNOPSIS
      Maps results to the contract exit codes: 0 all pass/skip, 1 any FAIL,
      2 setup/environment error.
    #>
    param($Results = @(), [bool]$SetupError = $false)
    if ($SetupError) { return 2 }
    $counts = Get-GameLoadTestSummaryCounts -Results $Results
    if ([int]$counts['error'] -gt 0) { return 2 }
    if ([int]$counts['fail'] -gt 0) { return 1 }
    return 0
}

# --------------------------------------------------------------------------
# Process/console helpers (Windows; the tests never launch a real game)
# --------------------------------------------------------------------------

function Write-GameLoadTestOutput {
    <#
    .SYNOPSIS
      Human progress line (stdout) or JSON-mode progress line (stderr; the
      JSON document itself is the only stdout output).
    #>
    param(
        [string]$Text = '',
        [bool]$JsonMode = $false,
        [switch]$IsError
    )
    if ($JsonMode) {
        [Console]::Error.WriteLine([string]$Text)
        return
    }
    if ($IsError) { Write-Host ([string]$Text) -ForegroundColor Yellow }
    else { Write-Host ([string]$Text) }
}

function Stop-GameLoadTestProcessTree {
    <#
    .SYNOPSIS
      Kills ONLY the process tree of the game this run started:
      taskkill /PID <pid> /T /F, then a Stop-Process fallback after a grace
      period. Never kills by image name (other games stay untouched).
    #>
    param(
        [int]$ProcessId = 0,
        [int]$WaitSeconds = 5
    )
    if ($ProcessId -le 0) { return }
    $isWindowsHost = ($env:OS -eq 'Windows_NT')
    if (-not $isWindowsHost) {
        try { $isWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) } catch { $isWindowsHost = $false }
    }
    if ($isWindowsHost) {
        try {
            & taskkill.exe /PID $ProcessId /T /F 2>$null | Out-Null
        } catch { }
    }
    $seconds = [Math]::Max(1, $WaitSeconds)
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        $running = $null
        try { $running = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue } catch { $running = $null }
        if ($null -eq $running) { return }
        Start-Sleep -Milliseconds 250
    }
    try { Stop-Process -Id $ProcessId -Force -ErrorAction SilentlyContinue } catch { }
}

function Join-GameLoadTestConsoleLog {
    <#
    .SYNOPSIS
      Merges the captured stdout/stderr temp files into the per-case
      <game>-<case>-console.log and removes the temp files.
    #>
    param(
        [string]$StandardOutputPath = '',
        [string]$StandardErrorPath = '',
        [Parameter(Mandatory = $true)][string]$ConsoleLogPath
    )
    $text = ''
    foreach ($path in @($StandardOutputPath, $StandardErrorPath)) {
        if (-not $path -or -not (Test-Path -LiteralPath $path)) { continue }
        try { $text += [string](Get-Content -LiteralPath $path -Raw -ErrorAction SilentlyContinue) } catch { }
    }
    $directory = Split-Path -Parent $ConsoleLogPath
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    Set-Content -LiteralPath $ConsoleLogPath -Value $text -Encoding UTF8
    foreach ($path in @($StandardOutputPath, $StandardErrorPath)) {
        if ($path -and (Test-Path -LiteralPath $path)) {
            try { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue } catch { }
        }
    }
}

# --------------------------------------------------------------------------
# One case runner + the whole run
# --------------------------------------------------------------------------

$script:GameLoadTestActiveProcessId = 0

function Invoke-GameLoadTestCase {
    <#
    .SYNOPSIS
      Runs one game + case: launch, poll the engine log up to the timeout,
      verdict, kill only this run's process tree, preserve the logs.
    .OUTPUTS
      Contract result entry (ordered dictionary).
    #>
    param(
        [Parameter(Mandatory = $true)]$Options,
        [Parameter(Mandatory = $true)][ValidateSet('rex', 'm2ex')][string]$Game,
        [Parameter(Mandatory = $true)]$Definition,
        [Parameter(Mandatory = $true)][ValidateSet('menu', 'campaign', 'battle')][string]$Case,
        [Parameter(Mandatory = $true)][string]$GameDir,
        [Parameter(Mandatory = $true)][string]$OutDir,
        [double]$MenuSettleSeconds = 10
    )
    $caseStart = [DateTime]::UtcNow
    $names = Get-GameLoadTestCaseFileNames -Game $Game -Case $Case
    $consoleLogPath = [IO.Path]::Combine($OutDir, $names.ConsoleLog)
    $systemLogPath = [IO.Path]::Combine($OutDir, $names.SystemLog)
    $engineLogPath = [IO.Path]::Combine($GameDir, 'system.log.txt')
    $stdoutTempPath = [IO.Path]::Combine($OutDir, ($names.ConsoleLog + '.stdout.tmp'))
    $stderrTempPath = [IO.Path]::Combine($OutDir, ($names.ConsoleLog + '.stderr.tmp'))
    $arguments = @(New-GameLoadTestLaunchArguments -Game $Game -Case $Case -Mod ([string]$Options['Mod']) `
            -CampaignName ([string]$Options['CampaignName']) -BattleName ([string]$Options['BattleName']))
    $argumentString = New-GameLoadTestArgumentString -Arguments $arguments
    $timeoutSeconds = Get-GameLoadTestCaseTimeout -Case $Case -TimeoutSec ([int]$Options['TimeoutSec'])
    $exePath = [IO.Path]::Combine($GameDir, $Definition.BuildExe)
    $status = 'fail'
    $marker = ''
    $detail = ''
    $exitCode = $null
    $process = $null
    try {
        try {
            $process = Start-Process -FilePath $exePath -WorkingDirectory $GameDir -ArgumentList $argumentString `
                -PassThru -RedirectStandardOutput $stdoutTempPath -RedirectStandardError $stderrTempPath
        } catch {
            $status = 'error'
            $detail = ('could not start the game executable: ' + $_.Exception.Message)
            return (New-GameLoadTestResultEntry -Game $Game -Case $Case -Status $status -Marker '' `
                    -DurationSeconds ((Get-Date).ToUniversalTime() - $caseStart).TotalSeconds -ExitCode $null `
                    -ConsoleLog $consoleLogPath -SystemLog $systemLogPath -Detail $detail)
        }
        if ($null -ne $process) { $script:GameLoadTestActiveProcessId = [int]$process.Id }
        $timedOut = $false
        while ($true) {
            Start-Sleep -Milliseconds 500
            $elapsed = ((Get-Date).ToUniversalTime() - $caseStart).TotalSeconds
            $exited = $false
            try {
                $process.Refresh()
                $exited = [bool]$process.HasExited
            } catch { $exited = $true }
            if ($exited) {
                try { $exitCode = [int]$process.ExitCode } catch { $exitCode = $null }
            }
            if ($elapsed -ge $timeoutSeconds) { $timedOut = $true }
            $logText = Read-GameLoadTestLogText -Path $engineLogPath
            $verdict = Get-GameLoadTestVerdict -Case $Case -LogText $logText -AliveSeconds $elapsed `
                -ProcessExited $exited -TimedOut $timedOut -ExitCode $exitCode -MenuSettleSeconds $MenuSettleSeconds
            if ($verdict.Status -eq 'wait') { continue }
            $status = $verdict.Status
            $marker = [string]$verdict.Marker
            $detail = [string]$verdict.Detail
            if ($status -eq 'fail' -and $verdict.LogTail) {
                $detail = ($detail + [Environment]::NewLine + 'last engine-log lines:' + [Environment]::NewLine + [string]$verdict.LogTail)
            }
            break
        }
        if ($status -eq 'pass') {
            # Short grace so the engine finishes writing the log before the kill.
            Start-Sleep -Seconds 2
        }
        Stop-GameLoadTestProcessTree -ProcessId ([int]$process.Id) -WaitSeconds 5
        $script:GameLoadTestActiveProcessId = 0
        $logCopy = Copy-GameLoadTestLog -SourcePath $engineLogPath -DestinationPath $systemLogPath
        if (-not $logCopy.Copied -and $logCopy.Detail) {
            if ($detail) { $detail = ($detail + '; ') }
            $detail = ($detail + 'system.log.txt copy: ' + [string]$logCopy.Detail)
        }
        return (New-GameLoadTestResultEntry -Game $Game -Case $Case -Status $status -Marker $marker `
                -DurationSeconds ((Get-Date).ToUniversalTime() - $caseStart).TotalSeconds -ExitCode $exitCode `
                -ConsoleLog $consoleLogPath -SystemLog $systemLogPath -Detail $detail)
    } finally {
        Join-GameLoadTestConsoleLog -StandardOutputPath $stdoutTempPath -StandardErrorPath $stderrTempPath -ConsoleLogPath $consoleLogPath
        if ($script:GameLoadTestActiveProcessId -gt 0) {
            Stop-GameLoadTestProcessTree -ProcessId ([int]$script:GameLoadTestActiveProcessId) -WaitSeconds 5
            $script:GameLoadTestActiveProcessId = 0
        }
    }
}

function Invoke-GameLoadTests {
    <#
    .SYNOPSIS
      Runs the requested menu/campaign/battle smoke tests for the resolved
      game(s). Console mode prints PASS/FAIL lines; -TestJson prints one JSON
      document on stdout (progress on stderr). Returns the contract exit code.
    #>
    param(
        [Parameter(Mandatory = $true)]$Options,
        $Settings = $null,
        [string]$Version = '',
        [string]$ToolName = 'M2TW-Build-Manager'
    )
    $startedAt = [DateTime]::UtcNow
    $jsonMode = [bool]$Options['Json']
    $resolution = Resolve-GameLoadTestGameDirs -Settings $Settings -RexDir ([string]$Options['RexDir']) -M2exDir ([string]$Options['M2exDir'])
    $plan = New-GameLoadTestPlan -Options $Options -Resolution $resolution
    $runningExeNames = @()
    foreach ($item in @($plan.Planned)) {
        $definition = Get-GameLoadTestDefinition -Game ([string]$item.Game)
        $running = @()
        try { $running = @(Get-Process -Name $definition.ProcessName -ErrorAction SilentlyContinue) } catch { $running = @() }
        if ($running.Count -gt 0) { $runningExeNames += [string]$definition.BuildExe }
    }
    $steam = Test-GameLoadTestSteamRunning
    $setupErrors = @(Get-GameLoadTestSetupErrors -Plan $plan -SteamState $steam -RunningProcessNames $runningExeNames)
    $results = @()
    $outDir = ''
    try {
        try { $outDir = Get-GameLoadTestOutputDirectory -OutDir ([string]$Options['OutDir']) } catch {
            $setupErrors += [string]$_.Exception.Message
            $outDir = ''
        }
        if ($setupErrors.Count -gt 0) {
            Write-GameLoadTestOutput -Text '' -JsonMode $jsonMode
            foreach ($setupError in @($setupErrors)) {
                Write-GameLoadTestOutput -Text ('ERROR setup: ' + $setupError) -JsonMode $jsonMode -IsError
                $results += (New-GameLoadTestResultEntry -Game 'setup' -Case 'setup' -Status 'error' -Detail ([string]$setupError))
            }
            if ($outDir) {
                try {
                    if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
                    $setupReport = New-GameLoadTestReport -Options $Options -GameDirs $resolution -Results $results `
                        -StartedAt $startedAt -FinishedAt ([DateTime]::UtcNow) -Version $Version -ToolName $ToolName
                    Set-Content -LiteralPath ([IO.Path]::Combine($outDir, 'summary.json')) -Value (ConvertTo-GameLoadTestJson -Report $setupReport) -Encoding UTF8
                    Write-GameLoadTestOutput -Text ('run directory: ' + $outDir) -JsonMode $jsonMode
                } catch { }
            }
            if ($jsonMode) {
                $report = New-GameLoadTestReport -Options $Options -GameDirs $resolution -Results $results `
                    -StartedAt $startedAt -FinishedAt ([DateTime]::UtcNow) -Version $Version -ToolName $ToolName
                [Console]::Out.WriteLine((ConvertTo-GameLoadTestJson -Report $report))
            }
            Write-GameLoadTestOutput -Text 'game load tests: setup error (exit 2)' -JsonMode $jsonMode
            return 2
        }
        if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
        Write-GameLoadTestOutput -Text ('M2TW game load tests (' + [string]$Options['Game'] + '; cases: ' + (@($Options['Cases']) -join ', ') + ')') -JsonMode $jsonMode
        Write-GameLoadTestOutput -Text ('run directory: ' + $outDir) -JsonMode $jsonMode
        foreach ($item in @($plan.Planned)) {
            Write-GameLoadTestOutput -Text ('game dir [' + [string]$item.Game + ']: ' + [string]$item.Directory + ' (' + [string]$item.Source + ')') -JsonMode $jsonMode
        }
        foreach ($skip in @($plan.Skipped)) {
            Write-GameLoadTestOutput -Text ('SKIP ' + [string]$skip.Game + ': ' + [string]$skip.Reason) -JsonMode $jsonMode -IsError
            foreach ($case in @($Options['Cases'])) {
                $results += (New-GameLoadTestResultEntry -Game ([string]$skip.Game) -Case ([string]$case) -Status 'skipped' -Detail ([string]$skip.Reason))
            }
        }
        $outDirFull = [IO.Path]::GetFullPath($outDir)
        foreach ($item in @($plan.Planned)) {
            $definition = Get-GameLoadTestDefinition -Game ([string]$item.Game)
            $beforeName = Get-GameLoadTestBeforeLogFileName -Game ([string]$item.Game)
            $before = Copy-GameLoadTestLog -SourcePath ([IO.Path]::Combine([string]$item.Directory, 'system.log.txt')) `
                -DestinationPath ([IO.Path]::Combine($outDirFull, $beforeName))
            if ($before.Copied) {
                Write-GameLoadTestOutput -Text ('preserved ' + [string]$item.Game + ' system.log.txt before launch (' + [string]$before.Bytes + ' bytes)') -JsonMode $jsonMode
            } else {
                Write-GameLoadTestOutput -Text ([string]$item.Game + ': ' + [string]$before.Detail) -JsonMode $jsonMode
            }
            foreach ($case in @($Options['Cases'])) {
                $entry = Invoke-GameLoadTestCase -Options $Options -Game ([string]$item.Game) -Definition $definition `
                    -Case ([string]$case) -GameDir ([string]$item.Directory) -OutDir $outDirFull
                $results += $entry
                $resultText = ('{0} {1} {2} ({3:N1} s)' -f ([string]$entry['status']).ToUpperInvariant(), [string]$entry['game'], [string]$entry['case'], [double]$entry['durationSeconds'])
                Write-GameLoadTestOutput -Text $resultText -JsonMode $jsonMode -IsError (([string]$entry['status']) -ne 'pass')
                if ($entry['detail']) { Write-GameLoadTestOutput -Text ('  ' + [string]$entry['detail']) -JsonMode $jsonMode -IsError (([string]$entry['status']) -ne 'pass') }
            }
        }
        $finishedAt = [DateTime]::UtcNow
        $report = New-GameLoadTestReport -Options $Options -GameDirs $resolution -Results $results `
            -StartedAt $startedAt -FinishedAt $finishedAt -Version $Version -ToolName $ToolName
        try {
            Set-Content -LiteralPath ([IO.Path]::Combine($outDirFull, 'summary.json')) -Value (ConvertTo-GameLoadTestJson -Report $report) -Encoding UTF8
        } catch { }
        $counts = Get-GameLoadTestSummaryCounts -Results $results
        $exitCode = Get-GameLoadTestExitCode -Results $results
        $summaryText = ('game load tests: {0} passed, {1} failed, {2} skipped, {3} error (exit {4})' -f `
                [int]$counts['pass'], [int]$counts['fail'], [int]$counts['skipped'], [int]$counts['error'], [int]$exitCode)
        Write-GameLoadTestOutput -Text $summaryText -JsonMode $jsonMode -IsError ([int]$exitCode -ne 0)
        if ($jsonMode) { [Console]::Out.WriteLine((ConvertTo-GameLoadTestJson -Report $report)) }
        return [int]$exitCode
    } finally {
        if ($script:GameLoadTestActiveProcessId -gt 0) {
            Stop-GameLoadTestProcessTree -ProcessId ([int]$script:GameLoadTestActiveProcessId) -WaitSeconds 5
            $script:GameLoadTestActiveProcessId = 0
        }
    }
}

function Invoke-GameLoadTestCommand {
    <#
    .SYNOPSIS
      Manager entry point for the console test mode (-TestMenu/-TestAll ...).
      Loads the saved manager settings, normalises the switches and runs the
      tests without ever touching WinForms. Returns the contract exit code.
    #>
    param(
        [switch]$Menu,
        [switch]$Campaign,
        [switch]$Battle,
        [switch]$All,
        [ValidateSet('rex', 'm2ex', 'both')][string]$Game = 'both',
        [string]$RexDir = '',
        [string]$M2exDir = '',
        [string]$Mod = '',
        [string]$CampaignName = '',
        [string]$BattleName = '',
        [int]$TimeoutSec = 0,
        [string]$OutDir = '',
        [switch]$Json,
        [string]$Version = '',
        [string]$ToolName = 'M2TW-Build-Manager'
    )
    $settings = $null
    if (Get-Command Read-ManagerSettings -ErrorAction SilentlyContinue) {
        $settingsState = Read-ManagerSettings
        if ($settingsState -and $settingsState.Settings) { $settings = $settingsState.Settings }
    }
    $options = New-GameLoadTestOptions -Menu:$Menu -Campaign:$Campaign -Battle:$Battle -All:$All -Game $Game `
        -RexDir $RexDir -M2exDir $M2exDir -Mod $Mod -CampaignName $CampaignName -BattleName $BattleName `
        -TimeoutSec $TimeoutSec -OutDir $OutDir -Json:$Json -Settings $settings
    return (Invoke-GameLoadTests -Options $options -Settings $settings -Version $Version -ToolName $ToolName)
}
