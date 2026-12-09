#Requires -Version 5.1
<#
.SYNOPSIS
  Cross-platform tests for windows/lib/GameLoadTests.ps1 (opt-in headless
  REX/M2EX game-load smoke tests, v0.0021).

.DESCRIPTION
  These tests run on Linux/macOS PowerShell 7 (as used in the authoring
  session) and on Windows PowerShell 5.1. They NEVER launch a real game, never
  need Steam and never touch the Windows GUI/WinForms. Everything is exercised
  through the pure helpers with fake game directories and engine-log fixtures
  under a temporary directory:

    * manager/launcher/README static wiring (the -Test* parameters, the early
      dispatch BEFORE the WinForms requirement, the module dot-source list);
    * engine launch-argument matrix per engine/case/mod (proven recipes) and
      the command-line quoting;
    * per-case timeout defaults/overrides;
    * engine-log marker detection (menu DataBuild+FrameStats+settle, campaign
      DataBuild->CampaignStart, battle Conflict Phase), no-marker/timeout/
      early-exit verdicts and the last-log-lines tail;
    * before/after system.log.txt preservation (copy semantics, missing log,
      original untouched) and the run-directory file names;
    * the schema-1 JSON report and the exit-code mapping (0/1/2);
    * game-directory resolution with fixture settings targets, managed install
      root, installs.json record and Steam-fixture detection, plus -TestRexDir
      override semantics;
    * option parsing (cases, -TestGame, defaults, invalid values) and the
      Steam check (including the M2TW_TEST_SKIP_STEAM=1 test hook).

  The temporary fixture directory is removed afterwards. Nothing is installed,
  built, launched or extracted.

.PARAMETER Root
  windows\ directory to test. Defaults to the parent of this tests\ folder.

.EXAMPLE
  pwsh -NoProfile -File windows/tests/game-load-tests.ps1

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File windows\tests\game-load-tests.ps1
#>
[CmdletBinding()]
param([string]$Root = '')

$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
$script:WindowsRoot = [IO.Path]::GetFullPath($Root)
$script:Tests = 0
$script:Failures = 0
$script:FailureNames = @()

foreach ($moduleName in @('Settings', 'GameDirs', 'GameLoadTests')) {
    $modulePath = [IO.Path]::Combine($script:WindowsRoot, 'lib', ($moduleName + '.ps1'))
    if (-not (Test-Path -LiteralPath $modulePath)) { throw "missing module: $modulePath" }
    . $modulePath
}

function Test-Check {
    param([string]$Name, [bool]$Condition, [string]$Detail = '')
    $script:Tests++
    if ($Condition) {
        Write-Host ('  ok   ' + $Name)
    } else {
        $script:Failures++
        $script:FailureNames += $Name
        Write-Host ('  FAIL ' + $Name + $(if ($Detail) { '  [' + $Detail + ']' } else { '' }))
    }
}

function Test-Section {
    param([string]$Title)
    Write-Host ''
    Write-Host ('== ' + $Title)
}

function New-TempFixture {
    $path = [IO.Path]::Combine([IO.Path]::GetTempPath(), ('m2tw-gameload-' + [guid]::NewGuid().ToString('N')))
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    return $path
}

function New-FakeGameDirectory {
    <#
    .SYNOPSIS
      Creates a fake game directory containing the given build executable(s)
      (plain text files; never executed by these tests).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string[]]$ExeNames = @()
    )
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -ItemType Directory -Path $Path -Force | Out-Null }
    foreach ($exeName in @($ExeNames)) {
        if (-not $exeName) { continue }
        Set-Content -LiteralPath ([IO.Path]::Combine($Path, $exeName)) -Value 'fake build executable for the game-load tests' -Encoding UTF8
    }
    return $Path
}

function Join-Arguments {
    param([string[]]$Arguments = @())
    return (@($Arguments) -join '|')
}

function New-PassResultsFixture {
    $entries = @()
    $entries += (New-GameLoadTestResultEntry -Game 'rex' -Case 'menu' -Status 'pass' -Marker 'phase ProcessInit -> DataBuild + FrameStats' -DurationSeconds 12.34)
    $entries += (New-GameLoadTestResultEntry -Game 'rex' -Case 'campaign' -Status 'pass' -Marker 'phase DataBuild -> CampaignStart' -DurationSeconds 30.1)
    return $entries
}

$script:FixtureRoot = New-TempFixture
try {
    # ------------------------------------------------------------------
    Test-Section 'Manager, launcher and README static wiring'
    $guiPath = [IO.Path]::Combine($script:WindowsRoot, 'M2TW-Build-Manager.ps1')
    $cmdPath = [IO.Path]::Combine($script:WindowsRoot, 'M2TW-Build-Manager.cmd')
    $readmePath = [IO.Path]::Combine($script:WindowsRoot, 'README.md')
    $modulePath = [IO.Path]::Combine($script:WindowsRoot, 'lib', 'GameLoadTests.ps1')
    Test-Check 'game-load module exists' (Test-Path -LiteralPath $modulePath)
    Test-Check 'manager exists' (Test-Path -LiteralPath $guiPath)
    Test-Check 'launcher .cmd exists' (Test-Path -LiteralPath $cmdPath)
    Test-Check 'README exists' (Test-Path -LiteralPath $readmePath)
    if (Test-Path -LiteralPath $guiPath) {
        $guiText = [IO.File]::ReadAllText($guiPath)
        Test-Check 'manager dot-sources GameLoadTests' ($guiText -match "'Settings', 'Runner', 'Prereqs', 'GameDirs', 'Space', 'GameLoadTests'")
        foreach ($parameterName in @(
                'TestMenu', 'TestCampaign', 'TestBattle', 'TestAll', 'TestGame', 'TestRexDir',
                'TestM2exDir', 'TestMod', 'TestCampaignName', 'TestBattleName', 'TestTimeoutSec',
                'TestOutDir', 'TestJson')) {
            Test-Check ('manager exposes -' + $parameterName) ($guiText -match ('\$' + $parameterName + '\b'))
        }
        $dispatchIndex = $guiText.IndexOf('Invoke-GameLoadTestCommand')
        $winFormsIndex = $guiText.IndexOf('Add-Type -AssemblyName System.Windows.Forms')
        Test-Check 'test dispatch exists in the manager' ($dispatchIndex -ge 0)
        Test-Check 'test dispatch runs BEFORE the WinForms requirement' (($dispatchIndex -ge 0) -and ($winFormsIndex -ge 0) -and ($dispatchIndex -lt $winFormsIndex)) ('dispatch=' + $dispatchIndex + ' winforms=' + $winFormsIndex)
        Test-Check 'test dispatch is gated by the -Test* switches' ($guiText -match '\$gameLoadTestRequested\s*=\s*\(\$TestMenu')
        Test-Check 'test dispatch exits without the GUI' ($guiText -match 'exit \$testExitCode')
    }
    if (Test-Path -LiteralPath $cmdPath) {
        $cmdText = [IO.File]::ReadAllText($cmdPath)
        Test-Check 'launcher documents the -Test* switches' (($cmdText -match '-TestAll') -and ($cmdText -match '-TestMenu') -and ($cmdText -match '-TestJson'))
        Test-Check 'launcher still self-elevates and runs the manager' (($cmdText -match 'net session') -and ($cmdText -match 'RunAs') -and ($cmdText -match 'M2TW-Build-Manager\.ps1'))
    }
    if (Test-Path -LiteralPath $readmePath) {
        $readmeText = [IO.File]::ReadAllText($readmePath)
        Test-Check 'README documents the opt-in game-load section' (($readmeText -match 'Headless game load tests \(opt-in\)') -and ($readmeText -match 'M2TW-Build-Manager\.cmd -TestAll'))
        Test-Check 'README documents the Steam requirement' ($readmeText -match 'Steam must already be running')
        Test-Check 'README documents the game-load exit codes' (($readmeText -match 'setup error') -and ($readmeText -match 'all requested cases passed'))
    }

    # ------------------------------------------------------------------
    Test-Section 'Engine recipes: definitions and launch arguments'
    $rex = Get-GameLoadTestDefinition -Game 'rex'
    $m2ex = Get-GameLoadTestDefinition -Game 'm2ex'
    Test-Check 'REX definition executable/process' (($rex.BuildExe -eq 'REX.exe') -and ($rex.ProcessName -eq 'REX'))
    Test-Check 'REX base arguments are the proven recipe' ((Join-Arguments -Arguments $rex.BaseArguments) -eq '-ne|-nm|-screen_res:1024,768')
    Test-Check 'REX default campaign/battle names' (($rex.DefaultCampaignName -eq 'imperial_campaign') -and ($rex.DefaultBattleName -eq 'custom/Battle_of_Asculum'))
    Test-Check 'M2EX definition executable/process' (($m2ex.BuildExe -eq 'M2EX.exe') -and ($m2ex.ProcessName -eq 'M2EX'))
    Test-Check 'M2EX base arguments are the proven recipe' ((Join-Arguments -Arguments $m2ex.BaseArguments) -eq '--video.windowed')
    Test-Check 'M2EX default battle name is agincourt' ($m2ex.DefaultBattleName -eq 'agincourt')

    $argumentMatrix = @(
        @{ Name = 'rex menu'; Game = 'rex'; Case = 'menu'; Expected = '-ne|-nm|-screen_res:1024,768' },
        @{ Name = 'rex campaign default'; Game = 'rex'; Case = 'campaign'; Expected = '-ne|-nm|-screen_res:1024,768|-strat:imperial_campaign' },
        @{ Name = 'rex campaign custom'; Game = 'rex'; Case = 'campaign'; Campaign = 'my_campaign'; Expected = '-ne|-nm|-screen_res:1024,768|-strat:my_campaign' },
        @{ Name = 'rex battle default'; Game = 'rex'; Case = 'battle'; Expected = '-ne|-nm|-screen_res:1024,768|-battle:custom/Battle_of_Asculum|-ai' },
        @{ Name = 'rex battle custom'; Game = 'rex'; Case = 'battle'; Battle = 'custom/MyBattle'; Expected = '-ne|-nm|-screen_res:1024,768|-battle:custom/MyBattle|-ai' },
        @{ Name = 'rex menu with mod'; Game = 'rex'; Case = 'menu'; Mod = 'mods/R2'; Expected = '-ne|-nm|-screen_res:1024,768|-mod:mods/R2' },
        @{ Name = 'rex campaign with mod'; Game = 'rex'; Case = 'campaign'; Mod = 'mods/R2'; Campaign = 'my_campaign'; Expected = '-ne|-nm|-screen_res:1024,768|-mod:mods/R2|-strat:my_campaign' },
        @{ Name = 'm2ex menu'; Game = 'm2ex'; Case = 'menu'; Expected = '--video.windowed' },
        @{ Name = 'm2ex campaign default'; Game = 'm2ex'; Case = 'campaign'; Expected = '--video.windowed|--misc.bypass_to_strategy=imperial_campaign' },
        @{ Name = 'm2ex campaign custom'; Game = 'm2ex'; Case = 'campaign'; Campaign = 'my_campaign'; Expected = '--video.windowed|--misc.bypass_to_strategy=my_campaign' },
        @{ Name = 'm2ex battle default'; Game = 'm2ex'; Case = 'battle'; Expected = '--video.windowed|--debug.bypass_to_battle=agincourt|--ai.debug' },
        @{ Name = 'm2ex battle custom + mod'; Game = 'm2ex'; Case = 'battle'; Battle = 'custom/MyBattle'; Mod = 'mods/EngineVariantsTest'; Expected = '--video.windowed|--features.mod=mods/EngineVariantsTest|--debug.bypass_to_battle=custom/MyBattle|--ai.debug' }
    )
    foreach ($case in $argumentMatrix) {
        $actual = Join-Arguments -Arguments (New-GameLoadTestLaunchArguments -Game $case.Game -Case $case.Case `
                -Mod ([string]$case.Mod) -CampaignName ([string]$case.Campaign) -BattleName ([string]$case.Battle))
        Test-Check ('launch arguments: ' + $case.Name) ($actual -eq $case.Expected) ('expected [' + $case.Expected + '] got [' + $actual + ']')
    }
    $rexBattle = @(New-GameLoadTestLaunchArguments -Game 'rex' -Case 'battle')
    $m2exBattle = @(New-GameLoadTestLaunchArguments -Game 'm2ex' -Case 'battle')
    Test-Check 'no audio-disable argument is passed (REX)' (-not (($rexBattle -contains '-na') -or ($rexBattle -contains '--audio.disabled')))
    Test-Check 'no audio-disable argument is passed (M2EX)' (-not (($m2exBattle -contains '-na') -or ($m2exBattle -contains '--audio.disabled')))

    Test-Section 'Command-line quoting for Start-Process'
    Test-Check 'plain arguments are joined with spaces' ((New-GameLoadTestArgumentString -Arguments @('simple', '-ai')) -eq 'simple -ai')
    Test-Check 'arguments with spaces are quoted' ((New-GameLoadTestArgumentString -Arguments @('simple', 'has space')) -eq 'simple "has space"')
    Test-Check 'mod paths with spaces are quoted' ((New-GameLoadTestArgumentString -Arguments @('-mod:C:\my mods\R2')) -eq '"-mod:C:\my mods\R2"')
    Test-Check 'empty arguments are preserved as ""' ((New-GameLoadTestArgumentString -Arguments @('')) -eq '""')

    # ------------------------------------------------------------------
    Test-Section 'Per-case timeouts'
    Test-Check 'menu default timeout is 90 s' ((Get-GameLoadTestCaseTimeout -Case 'menu') -eq 90)
    Test-Check 'campaign default timeout is 150 s' ((Get-GameLoadTestCaseTimeout -Case 'campaign') -eq 150)
    Test-Check 'battle default timeout is 150 s' ((Get-GameLoadTestCaseTimeout -Case 'battle') -eq 150)
    Test-Check 'explicit timeout overrides every case' (((Get-GameLoadTestCaseTimeout -Case 'menu' -TimeoutSec 42) -eq 42) -and ((Get-GameLoadTestCaseTimeout -Case 'battle' -TimeoutSec 42) -eq 42))

    # ------------------------------------------------------------------
    Test-Section 'Engine-log markers and verdicts'
    $menuLog = @(
        '[core.assert] [error] DATA: benign engine assert lines appear on success too',
        'phase ProcessInit -> DataBuild',
        'FrameStats: 60 fps'
    ) -join [Environment]::NewLine
    $campaignLog = @(
        'phase ProcessInit -> DataBuild',
        'phase DataBuild -> CampaignStart'
    ) -join [Environment]::NewLine
    $battleLog = @(
        'Battle Setup',
        'Deployment Phase',
        '[core.assert] [error] DATA: benign',
        'Conflict Phase started'
    ) -join [Environment]::NewLine

    $menuMarker = Test-GameLoadTestMarker -Case 'menu' -LogText $menuLog -AliveSeconds 10.2
    Test-Check 'menu marker matches after the settle' ([bool]$menuMarker.Matched)
    Test-Check 'menu marker needs the 10 s alive settle' (((Test-GameLoadTestMarker -Case 'menu' -LogText $menuLog -AliveSeconds 4).NeedsSettle) -and (-not (Test-GameLoadTestMarker -Case 'menu' -LogText $menuLog -AliveSeconds 4).Matched))
    $campaignMarker = Test-GameLoadTestMarker -Case 'campaign' -LogText $campaignLog -AliveSeconds 20
    Test-Check 'campaign marker matches DataBuild -> CampaignStart' ([bool]$campaignMarker.Matched)
    Test-Check 'campaign marker name is the contract string' ($campaignMarker.Marker -eq 'phase DataBuild -> CampaignStart')
    $battleMarker = Test-GameLoadTestMarker -Case 'battle' -LogText $battleLog -AliveSeconds 20
    Test-Check 'battle marker matches Conflict Phase' ([bool]$battleMarker.Matched)
    Test-Check 'battle marker name is the contract string' ($battleMarker.Marker -eq 'Conflict Phase')
    Test-Check 'benign [core.assert] errors alone do not match a marker' (-not (Test-GameLoadTestMarker -Case 'campaign' -LogText '[core.assert] [error] DATA: benign').Matched)
    Test-Check 'missing campaign marker is reported as missing' (-not (Test-GameLoadTestMarker -Case 'campaign' -LogText 'phase ProcessInit -> DataBuild').Matched)

    $passVerdict = Get-GameLoadTestVerdict -Case 'campaign' -LogText $campaignLog -AliveSeconds 25 -ProcessExited $false -TimedOut $false
    Test-Check 'verdict passes when the marker appears and the process is alive' ($passVerdict.Status -eq 'pass')
    $waitVerdict = Get-GameLoadTestVerdict -Case 'campaign' -LogText 'phase ProcessInit -> DataBuild' -AliveSeconds 5 -ProcessExited $false -TimedOut $false
    Test-Check 'verdict waits while the marker is missing and the timeout is not reached' ($waitVerdict.Status -eq 'wait')
    $menuWaitVerdict = Get-GameLoadTestVerdict -Case 'menu' -LogText $menuLog -AliveSeconds 5 -ProcessExited $false -TimedOut $false
    Test-Check 'menu verdict waits for the alive settle even with both markers' ($menuWaitVerdict.Status -eq 'wait')
    $timeoutVerdict = Get-GameLoadTestVerdict -Case 'battle' -LogText 'Battle Setup' -AliveSeconds 150.3 -ProcessExited $false -TimedOut $true
    Test-Check 'verdict fails on timeout' (($timeoutVerdict.Status -eq 'fail') -and ($timeoutVerdict.Detail -match 'timeout'))
    $earlyExitVerdict = Get-GameLoadTestVerdict -Case 'campaign' -LogText 'phase ProcessInit -> DataBuild' -AliveSeconds 4 -ProcessExited $true -TimedOut $false -ExitCode 7
    Test-Check 'verdict fails when the process exits before the marker' (($earlyExitVerdict.Status -eq 'fail') -and ($earlyExitVerdict.Detail -match 'exit code 7'))
    $postMarkerExitVerdict = Get-GameLoadTestVerdict -Case 'battle' -LogText $battleLog -AliveSeconds 6 -ProcessExited $true -TimedOut $false -ExitCode 1
    Test-Check 'verdict fails when the process exits after the marker but before the verdict' (($postMarkerExitVerdict.Status -eq 'fail') -and ($postMarkerExitVerdict.Detail -match 'after the battle marker'))
    $tailText = (@(1..60 | ForEach-Object { 'line ' + $_ }) -join [Environment]::NewLine)
    $tail = Get-GameLoadTestLogTail -Text $tailText -Lines 40
    $tailLines = @($tail -split "\r?\n")
    Test-Check 'log tail keeps the last 40 lines' (($tailLines.Count -eq 40) -and ($tailLines[39] -eq 'line 60'))

    # ------------------------------------------------------------------
    Test-Section 'Before/after system.log.txt preservation and file names'
    $rexGameDir = New-FakeGameDirectory -Path ([IO.Path]::Combine($script:FixtureRoot, 'logs', 'rex-game')) -ExeNames @('REX.exe')
    $rexLogPath = [IO.Path]::Combine($rexGameDir, 'system.log.txt')
    [IO.File]::WriteAllText($rexLogPath, 'BEFORE-LAUNCH original content')
    $outDir = [IO.Path]::Combine($script:FixtureRoot, 'logs', 'out')
    $beforeNames = Get-GameLoadTestCaseFileNames -Game 'rex' -Case 'menu'
    Test-Check 'per-case console log name' ($beforeNames.ConsoleLog -eq 'rex-menu-console.log')
    Test-Check 'per-case system log name' ($beforeNames.SystemLog -eq 'rex-menu-system.log.txt')
    Test-Check 'per-game before-log name' ($beforeNames.BeforeLog -eq 'rex-before-system.log.txt')
    Test-Check 'M2EX file names use the m2ex prefix' (((Get-GameLoadTestCaseFileNames -Game 'm2ex' -Case 'battle').SystemLog -eq 'm2ex-battle-system.log.txt'))
    $beforeCopy = Copy-GameLoadTestLog -SourcePath $rexLogPath -DestinationPath ([IO.Path]::Combine($outDir, $beforeNames.BeforeLog))
    Test-Check 'before-launch log is copied to the run dir' ([bool]$beforeCopy.Copied)
    Test-Check 'before-launch copy keeps the original bytes' (([IO.File]::ReadAllText([IO.Path]::Combine($outDir, 'rex-before-system.log.txt'))) -eq 'BEFORE-LAUNCH original content')
    Test-Check 'the game system.log.txt is not moved or deleted' ((Test-Path -LiteralPath $rexLogPath) -and (([IO.File]::ReadAllText($rexLogPath)) -eq 'BEFORE-LAUNCH original content'))
    [IO.File]::WriteAllText($rexLogPath, 'AFTER-LAUNCH new content')
    $afterCopy = Copy-GameLoadTestLog -SourcePath $rexLogPath -DestinationPath ([IO.Path]::Combine($outDir, $beforeNames.SystemLog))
    Test-Check 'after-launch log is copied under the per-case name' (([bool]$afterCopy.Copied) -and (([IO.File]::ReadAllText([IO.Path]::Combine($outDir, 'rex-menu-system.log.txt'))) -eq 'AFTER-LAUNCH new content'))
    $missingCopy = Copy-GameLoadTestLog -SourcePath ([IO.Path]::Combine($rexGameDir, 'missing.log.txt')) -DestinationPath ([IO.Path]::Combine($outDir, 'missing-copy.log'))
    Test-Check 'a missing engine log is reported, not treated as an error' ((-not [bool]$missingCopy.Copied) -and ([string]$missingCopy.Detail -match 'no existing system.log.txt'))
    Test-Check 'a missing engine log creates no destination file' (-not (Test-Path -LiteralPath ([IO.Path]::Combine($outDir, 'missing-copy.log'))))
    Test-Check 'reading a missing engine log returns an empty string' ((Read-GameLoadTestLogText -Path ([IO.Path]::Combine($rexGameDir, 'nope.log.txt'))) -eq '')
    Test-Check 'reading an existing engine log returns its text' ((Read-GameLoadTestLogText -Path $rexLogPath) -eq 'AFTER-LAUNCH new content')

    # ------------------------------------------------------------------
    Test-Section 'Run output directory defaults and overrides'
    $explicitOut = [IO.Path]::Combine($script:FixtureRoot, 'runs', 'custom-run')
    Test-Check 'explicit -TestOutDir is normalised to a full path' ((Get-GameLoadTestOutputDirectory -OutDir $explicitOut) -eq [IO.Path]::GetFullPath($explicitOut))
    $defaultOut = Get-GameLoadTestOutputDirectory -Timestamp '20260101T010203'
    Test-Check 'default run dir uses the UTC timestamp folder' ($defaultOut.EndsWith('20260101T010203'))
    Test-Check 'default run dir sits under the default out root' ($defaultOut.StartsWith((Get-GameLoadTestDefaultOutRoot)))
    Test-Check 'default out root ends with game-tests' ((Get-GameLoadTestDefaultOutRoot).EndsWith('game-tests'))

    # ------------------------------------------------------------------
    Test-Section 'JSON report schema and exit-code mapping'
    $started = [DateTime]::UtcNow.AddSeconds(-30)
    $finished = [DateTime]::UtcNow
    $reportResults = @()
    $reportResults += (New-GameLoadTestResultEntry -Game 'rex' -Case 'menu' -Status 'pass' -Marker 'phase ProcessInit -> DataBuild + FrameStats' -DurationSeconds 12.34 -ConsoleLog 'rex-menu-console.log' -SystemLog 'rex-menu-system.log.txt')
    $reportResults += (New-GameLoadTestResultEntry -Game 'rex' -Case 'campaign' -Status 'fail' -DurationSeconds 150.2 -ExitCode 1 -Detail 'timeout waiting for the campaign marker')
    $reportResults += (New-GameLoadTestResultEntry -Game 'm2ex' -Case 'battle' -Status 'skipped' -Detail 'no M2EX game directory was configured or detected')
    $fakeResolution = [pscustomobject]@{
        Games = @(
            [pscustomobject]@{ Game = 'rex'; Ok = $true; Directory = '/fixtures/rex' },
            [pscustomobject]@{ Game = 'm2ex'; Ok = $false; Directory = '' }
        )
    }
    $report = New-GameLoadTestReport -Options $null -GameDirs $fakeResolution -Results $reportResults `
        -StartedAt $started -FinishedAt $finished -Version '1.0.0' -ToolName 'M2TW-Build-Manager'
    Test-Check 'report schema is 1' ($report['schema'] -eq 1)
    Test-Check 'report tool/version are set' (($report['tool'] -eq 'M2TW-Build-Manager') -and ($report['version'] -eq '1.0.0'))
    Test-Check 'report timestamps are ISO-8601 UTC' (($report['startedAt'] -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$') -and ($report['finishedAt'] -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$'))
    Test-Check 'report gameDirs uses the resolved dirs' (($report['gameDirs']['rex'] -eq '/fixtures/rex') -and ($report['gameDirs']['m2ex'] -eq ''))
    Test-Check 'report keeps every result' (@($report['results']).Count -eq 3)
    Test-Check 'report summary counts pass/fail/skipped/error' (($report['summary']['pass'] -eq 1) -and ($report['summary']['fail'] -eq 1) -and ($report['summary']['skipped'] -eq 1) -and ($report['summary']['error'] -eq 0))
    $resultKeys = @($reportResults[0].Keys)
    Test-Check 'result entries carry the contract fields' ((($resultKeys -contains 'game') -and ($resultKeys -contains 'case') -and ($resultKeys -contains 'status') -and ($resultKeys -contains 'marker') -and ($resultKeys -contains 'durationSeconds') -and ($resultKeys -contains 'exitCode') -and ($resultKeys -contains 'consoleLog') -and ($resultKeys -contains 'systemLog') -and ($resultKeys -contains 'detail')))
    Test-Check 'durations are rounded to one decimal' ([double]$reportResults[0]['durationSeconds'] -eq 12.3)
    $jsonText = ConvertTo-GameLoadTestJson -Report $report
    $jsonOk = $false
    $parsed = $null
    try { $parsed = ConvertFrom-Json -InputObject $jsonText -ErrorAction Stop; $jsonOk = $true } catch { $jsonOk = $false }
    Test-Check 'report serialises to valid JSON' ($jsonOk)
    if ($jsonOk) {
        Test-Check 'JSON round-trip keeps the schema and results' (($parsed.schema -eq 1) -and (@($parsed.results).Count -eq 3) -and ($parsed.results[0].case -eq 'menu'))
        Test-Check 'JSON round-trip keeps the summary' (($parsed.summary.fail -eq 1) -and ($parsed.summary.skipped -eq 1))
    }
    $passOnly = New-PassResultsFixture
    Test-Check 'exit 0 for all-pass results' ((Get-GameLoadTestExitCode -Results $passOnly) -eq 0)
    Test-Check 'exit 0 when only skipped results remain' (((Get-GameLoadTestExitCode -Results @($reportResults[2])) -eq 0))
    Test-Check 'exit 1 when at least one case fails' ((Get-GameLoadTestExitCode -Results $reportResults) -eq 1)
    Test-Check 'exit 2 for a setup error flag' ((Get-GameLoadTestExitCode -Results $passOnly -SetupError $true) -eq 2)
    Test-Check 'exit 2 when a result is an error' ((Get-GameLoadTestExitCode -Results @(New-GameLoadTestResultEntry -Game 'rex' -Case 'menu' -Status 'error' -Detail 'could not start')) -eq 2)

    # ------------------------------------------------------------------
    Test-Section 'Option parsing and test-request detection'
    $options = New-GameLoadTestOptions
    Test-Check 'no switches means the tests are not requested' ((-not [bool]$options['Requested']) -and (@($options['Cases']).Count -eq 0))
    Test-Check 'default -TestGame is both' ($options['Game'] -eq 'both')
    Test-Check 'default campaign name is imperial_campaign' ($options['CampaignName'] -eq 'imperial_campaign')
    Test-Check 'default timeout is per-case (0 = engine defaults)' ([int]$options['TimeoutSec'] -eq 0)
    Test-Check 'no -TestJson by default' (-not [bool]$options['Json'])
    $optionsAll = New-GameLoadTestOptions -All
    Test-Check '-TestAll selects menu, campaign, battle in order' ((@($optionsAll['Cases']) -join '|') -eq 'menu|campaign|battle')
    Test-Check 'test request detected from a case switch' ([bool]$optionsAll['Requested'])
    Test-Check 'only -TestCampaign selects just the campaign case' ((@((New-GameLoadTestOptions -Campaign)['Cases']) -join '|') -eq 'campaign')
    Test-Check '-TestMenu -TestBattle keeps execution order' ((@((New-GameLoadTestOptions -Menu -Battle)['Cases']) -join '|') -eq 'menu|battle')
    Test-Check 'campaign name is trimmed' ((New-GameLoadTestOptions -Campaign -CampaignName '  my_campaign  ')['CampaignName'] -eq 'my_campaign')
    Test-Check 'timeout override is kept' ([int](New-GameLoadTestOptions -Menu -TimeoutSec 42)['TimeoutSec'] -eq 42)
    Test-Check 'game selection and dirs are kept' (((New-GameLoadTestOptions -Menu -Game 'rex' -RexDir ' /tmp/rex ')['Game'] -eq 'rex') -and ((New-GameLoadTestOptions -Menu -RexDir ' /tmp/rex ')['RexDir'] -eq '/tmp/rex'))
    $badGameThrew = $false
    try { $null = New-GameLoadTestOptions -Menu -Game 'bogus' } catch { $badGameThrew = $true }
    Test-Check 'invalid -TestGame is rejected' ($badGameThrew)
    $badTimeoutThrew = $false
    try { $null = New-GameLoadTestOptions -Menu -TimeoutSec -5 } catch { $badTimeoutThrew = $true }
    Test-Check 'negative -TestTimeoutSec is rejected' ($badTimeoutThrew)
    Test-Check 'test-request helper is false with no switches' (-not (Test-GameLoadTestRequested))
    Test-Check 'test-request helper is true with -TestBattle' ([bool](Test-GameLoadTestRequested -Battle))

    # ------------------------------------------------------------------
    Test-Section 'Game-directory resolution (fixture settings/install records/detection)'
    $resolveRoot = [IO.Path]::Combine($script:FixtureRoot, 'resolve')
    $explicitRexDir = New-FakeGameDirectory -Path ([IO.Path]::Combine($resolveRoot, 'explicit-rex')) -ExeNames @('REX.exe')
    $settingsRexDir = New-FakeGameDirectory -Path ([IO.Path]::Combine($resolveRoot, 'settings-rex')) -ExeNames @('REX.exe')
    $settingsM2exDir = New-FakeGameDirectory -Path ([IO.Path]::Combine($resolveRoot, 'settings-m2ex')) -ExeNames @('M2EX.exe')
    $managedRoot = [IO.Path]::Combine($resolveRoot, 'managed')
    $managedRexDir = New-FakeGameDirectory -Path ([IO.Path]::Combine($managedRoot, 'rex')) -ExeNames @('REX.exe')
    $managedM2exDir = New-FakeGameDirectory -Path ([IO.Path]::Combine($managedRoot, 'm2ex')) -ExeNames @('M2EX.exe')
    $recordConfigDir = [IO.Path]::Combine($resolveRoot, 'config')
    New-Item -ItemType Directory -Path $recordConfigDir -Force | Out-Null
    $recordPayload = [ordered]@{
        schema   = 1
        installs = @([ordered]@{ game = 'rex'; target = $explicitRexDir; installed_utc = '2026-12-01T00:00:00Z' })
    }
    [IO.File]::WriteAllText([IO.Path]::Combine($recordConfigDir, 'installs.json'), ($recordPayload | ConvertTo-Json -Depth 5))
    $steamRoot = [IO.Path]::Combine($resolveRoot, 'steam')
    $steamM2exDir = [IO.Path]::Combine($steamRoot, 'steamapps', 'common', 'Medieval II Total War')
    New-Item -ItemType Directory -Path $steamM2exDir -Force | Out-Null
    Set-Content -LiteralPath ([IO.Path]::Combine($steamM2exDir, 'medieval2.exe')) -Value 'fake base game exe' -Encoding UTF8
    Set-Content -LiteralPath ([IO.Path]::Combine($steamM2exDir, 'M2EX.exe')) -Value 'fake build exe' -Encoding UTF8

    $emptySettings = [ordered]@{
        InstallTargets     = [ordered]@{ rex = ''; m2ex = '' }
        ManagedInstallRoot = ''
        ExtraGameRoots     = @()
    }
    $explicitResolution = Resolve-GameLoadTestGameDirs -Settings $emptySettings -RexDir $explicitRexDir -M2exDir $settingsM2exDir -SkipDetection
    Test-Check 'explicit dirs resolve the games' (([bool]$explicitResolution.Rex.Ok) -and ([bool]$explicitResolution.M2ex.Ok))
    Test-Check 'explicit dir source is recorded' ($explicitResolution.Rex.Source -eq 'argument')

    $badExplicitDir = [IO.Path]::Combine($resolveRoot, 'does-not-exist')
    $badExplicitResolution = Resolve-GameLoadTestGameDirs -Settings ([ordered]@{ InstallTargets = [ordered]@{ rex = $settingsRexDir; m2ex = '' }; ManagedInstallRoot = ''; ExtraGameRoots = @() }) -RexDir $badExplicitDir -SkipDetection
    Test-Check 'a wrong explicit -TestRexDir does not fall back silently' ((-not [bool]$badExplicitResolution.Rex.Ok) -and ([string]$badExplicitResolution.Rex.Reason -ne ''))

    $settingsResolution = Resolve-GameLoadTestGameDirs -Settings ([ordered]@{ InstallTargets = [ordered]@{ rex = $settingsRexDir; m2ex = $settingsM2exDir }; ManagedInstallRoot = ''; ExtraGameRoots = @() }) -SkipDetection
    Test-Check 'settings InstallTargets resolve both games' (([bool]$settingsResolution.Rex.Ok) -and ([bool]$settingsResolution.M2ex.Ok))
    Test-Check 'settings InstallTargets source is recorded' (($settingsResolution.Rex.Source -eq 'settings InstallTargets') -and ($settingsResolution.M2ex.Source -eq 'settings InstallTargets'))

    $managedResolution = Resolve-GameLoadTestGameDirs -Settings ([ordered]@{ InstallTargets = [ordered]@{ rex = ''; m2ex = '' }; ManagedInstallRoot = $managedRoot; ExtraGameRoots = @() }) -SkipDetection
    Test-Check 'managed install root resolves both games' (([bool]$managedResolution.Rex.Ok) -and ([bool]$managedResolution.M2ex.Ok))
    Test-Check 'managed install root source is recorded' ($managedResolution.Rex.Source -eq 'managed install root')

    $savedConfigDir = $env:M2TW_WINDOWS_MANAGER_CONFIG_DIR
    try {
        $env:M2TW_WINDOWS_MANAGER_CONFIG_DIR = $recordConfigDir
        $recordResolution = Resolve-GameLoadTestGameDirs -Settings $emptySettings -SkipDetection
        Test-Check 'installs.json record resolves the game' (([bool]$recordResolution.Rex.Ok) -and ($recordResolution.Rex.Directory -eq [IO.Path]::GetFullPath($explicitRexDir)))
        Test-Check 'installs.json record source is recorded' ($recordResolution.Rex.Source -eq 'install record')
    } finally {
        if ($null -eq $savedConfigDir) { Remove-Item Env:M2TW_WINDOWS_MANAGER_CONFIG_DIR -ErrorAction SilentlyContinue }
        else { $env:M2TW_WINDOWS_MANAGER_CONFIG_DIR = $savedConfigDir }
    }

    $detectionResolution = Resolve-GameLoadTestGameDirs -Settings $emptySettings -SteamRoots @($steamRoot)
    Test-Check 'Steam-fixture detection finds the patched M2EX build' (([bool]$detectionResolution.M2ex.Ok) -and ($detectionResolution.M2ex.Directory -eq [IO.Path]::GetFullPath($steamM2exDir)))
    Test-Check 'detection source is recorded' ($detectionResolution.M2ex.Source -like 'game detection (*')

    $rexOnlySettings = [ordered]@{ InstallTargets = [ordered]@{ rex = $settingsRexDir; m2ex = '' }; ManagedInstallRoot = ''; ExtraGameRoots = @() }
    $rexOnlyResolution = Resolve-GameLoadTestGameDirs -Settings $rexOnlySettings -SkipDetection
    $bothPlan = New-GameLoadTestPlan -Options (New-GameLoadTestOptions -All) -Resolution $rexOnlyResolution
    Test-Check 'both mode runs the resolved game and skips the unresolved one' ((@($bothPlan.Planned).Count -eq 1) -and (@($bothPlan.Skipped).Count -eq 1) -and (@($bothPlan.SetupErrors).Count -eq 0))
    Test-Check 'skipped game reason names the missing game' ([string]$bothPlan.Skipped[0].Reason -match 'M2EX')
    $singlePlan = New-GameLoadTestPlan -Options (New-GameLoadTestOptions -Menu -Game 'm2ex') -Resolution $rexOnlyResolution
    Test-Check 'explicitly selecting an unresolved game is a setup error' ((@($singlePlan.SetupErrors).Count -eq 1) -and ([string]$singlePlan.SetupErrors[0] -match '^m2ex:'))
    $emptyResolution = Resolve-GameLoadTestGameDirs -Settings $emptySettings -SkipDetection
    $emptyPlan = New-GameLoadTestPlan -Options (New-GameLoadTestOptions -All) -Resolution $emptyResolution
    Test-Check 'no resolvable game is a setup error' (((@($emptyPlan.SetupErrors).Count -ge 1)) -and ([string]$emptyPlan.SetupErrors -match 'no game directory could be resolved'))

    # ------------------------------------------------------------------
    Test-Section 'Steam check and the M2TW_TEST_SKIP_STEAM test hook'
    $savedSkipSteam = $env:M2TW_TEST_SKIP_STEAM
    try {
        $env:M2TW_TEST_SKIP_STEAM = '1'
        $steamSkipped = Test-GameLoadTestSteamRunning
        Test-Check 'M2TW_TEST_SKIP_STEAM=1 skips the Steam check' (([bool]$steamSkipped.Running) -and ([bool]$steamSkipped.Skipped))
        Test-Check 'skipped Steam check says so in the detail' ([string]$steamSkipped.Detail -match 'M2TW_TEST_SKIP_STEAM')
    } finally {
        if ($null -eq $savedSkipSteam) { Remove-Item Env:M2TW_TEST_SKIP_STEAM -ErrorAction SilentlyContinue }
        else { $env:M2TW_TEST_SKIP_STEAM = $savedSkipSteam }
    }
    $steamState = Test-GameLoadTestSteamRunning
    Test-Check 'Steam check returns a state object' (($null -ne $steamState) -and ($null -ne $steamState.PSObject.Properties['Running']))
    if (-not [bool]$steamState.Running) {
        Test-Check 'missing Steam explains what to do' ([string]$steamState.Detail -match 'Start Steam')
    } else {
        Test-Check 'running Steam reports its process id' ([string]$steamState.Detail -match 'pid')
    }
    # ------------------------------------------------------------------
    Test-Section 'Setup-error aggregation (plan + Steam + running game)'
    $cleanPlan = [pscustomobject]@{ Planned = @(); Skipped = @(); SetupErrors = @() }
    $steamDown = [pscustomobject]@{ Running = $false; Skipped = $false; Detail = 'Steam is not running. Start Steam, sign in, then rerun the game load tests.' }
    $steamUp = [pscustomobject]@{ Running = $true; Skipped = $false; Detail = 'Steam is running (pid 1).' }
    $steamErrors = @(Get-GameLoadTestSetupErrors -Plan $cleanPlan -SteamState $steamDown)
    Test-Check 'missing Steam is a setup error' (($steamErrors.Count -eq 1) -and ([string]$steamErrors[0] -match 'Steam is not running'))
    Test-Check 'clean setup with Steam running has no setup errors' ((@(Get-GameLoadTestSetupErrors -Plan $cleanPlan -SteamState $steamUp)).Count -eq 0)
    $planWithError = [pscustomobject]@{ Planned = @(); Skipped = @(); SetupErrors = @('no game directory could be resolved for either engine') }
    $planErrors = @(Get-GameLoadTestSetupErrors -Plan $planWithError -SteamState $steamUp)
    Test-Check 'plan errors are part of the setup errors' (($planErrors.Count -eq 1) -and ([string]$planErrors[0] -match 'no game directory'))
    $runningErrors = @(Get-GameLoadTestSetupErrors -Plan $cleanPlan -SteamState $steamUp -RunningProcessNames @('REX.exe'))
    Test-Check 'an already running game is a setup error' (($runningErrors.Count -eq 1) -and ([string]$runningErrors[0] -match 'close the running game first'))
    $multiErrors = @(Get-GameLoadTestSetupErrors -Plan $planWithError -SteamState $steamDown -RunningProcessNames @('REX.exe', 'M2EX.exe'))
    Test-Check 'setup errors combine plan, Steam and running-game checks' ($multiErrors.Count -eq 4)
} finally {
    if ($script:FixtureRoot -and (Test-Path -LiteralPath $script:FixtureRoot)) {
        Remove-Item -LiteralPath $script:FixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host ('game-load tests: ' + ($script:Tests - $script:Failures) + '/' + $script:Tests + ' checks passed')
if ($script:Failures -gt 0) {
    Write-Host ('FAILED checks: ' + ($script:FailureNames -join ', '))
    exit 1
}
Write-Host 'GAME_LOAD_TESTS_OK'
exit 0
