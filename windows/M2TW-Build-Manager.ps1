#Requires -Version 5.1
<#
.SYNOPSIS
  M2TW Build Manager - Windows-only, no-VM build GUI for REX and M2EX.

.DESCRIPTION
  A WinForms front end for the existing Windows build engine
  (pipeline\guest\provision-and-build.ps1 + build.ps1). It never builds by
  itself: it prepares the source (a managed clone of the private repository
  branch 2022 that is fetched before every Build, the user's own local clone
  that is never updated, a zip, or a folder), passes the
  configuration/target/paths to the provisioner, streams the log, and can
  install a finished package into a game directory as a managed copy.

  There is no VirtualBox, no SSH and no VM code anywhere in this tool. The
  manager runs elevated (M2TW-Build-Manager.cmd asks for elevation) because the
  provisioner installs prerequisites and builds.

  The opt-in -TestMenu / -TestCampaign / -TestBattle / -TestAll switches run
  headless game-load smoke tests in the console (no GUI): they launch the
  installed REX/M2EX build, wait for engine-log evidence that the requested
  screen loaded, close the game and report PASS/FAIL. They are disabled by
  default and never run during a build or install.

  Tabs:
    * Build         - source selection (managed 2022 branch clone by default,
                      or local clone / zip / folder), config, target, force/skip
                      flags, Build / Dry run / Stop, live log. A real Build
                      fetches the latest managed-clone commit first and builds
                      that commit (-Commit <sha>); a dry run never fetches.
    * Dependencies  - prerequisite detection (Git, Python 3, 7-Zip, Visual
                      Studio 2026 C++ + Windows SDK, NuGet, vcpkg state) with
                      approximate download/installed sizes, an
                      "Install / repair missing" action that runs the
                      provisioner with -PrerequisitesOnly and the chosen Visual
                      Studio profile, plus the optional GitHub Desktop install
                      action (never required, never installed during a build).
    * Storage       - build output/run folders under <PipelineRoot>\outbox,
                      keep the newest N and prune the rest.
    * Games         - read-only game directory detection (Steam registry +
                      libraryfolders.vdf + appmanifest 4700/4760 + common dirs),
                      managed-copy install of the newest REX/M2EX package,
                      optional install-after-build. Steam libraries are blocked
                      as install targets by default; the advanced opt-in is off
                      by default and clearly warned.
    * Settings      - paths, engine location, maintenance (stale lock), the
                      Visual Studio 2026 profile (Minimal build-only or
                      Repository README parity, with the repository README link
                      and the explicit apply-to-existing-install action), and
                      the validation status note.

  Settings live in %APPDATA%\M2TW-Build-Manager\settings.json.

.PARAMETER SelfTest
  Build the window, run internal checks and exit without showing the GUI
  (validation helper; requires Windows + an STA PowerShell host).

.PARAMETER LogFile
  Also append the manager log pane to this file.

.PARAMETER TestMenu
  Opt-in game-load smoke test (v0.0021): launch the resolved installed
  game(s), wait for the menu engine-log markers ("phase ProcessInit ->
  DataBuild" + "FrameStats") plus the 10 s alive settle, close the game
  automatically and exit WITHOUT opening the GUI. Off by default: without any
  -Test* switch the manager starts the GUI exactly as before.

.PARAMETER TestCampaign
  Opt-in game-load smoke test for a campaign: launch with -strat:<name> (REX)
  or --misc.bypass_to_strategy=<name> (M2EX) and wait for the
  "phase DataBuild -> CampaignStart" engine-log marker.

.PARAMETER TestBattle
  Opt-in game-load smoke test for a battle: launch with -battle:<name> -ai
  (REX) or --debug.bypass_to_battle=<name> --ai.debug (M2EX) and wait for the
  "Conflict Phase" engine-log marker.

.PARAMETER TestAll
  Run the menu, campaign and battle cases in that order for the selected
  game(s).

.PARAMETER TestGame
  Which engine(s) the -Test* switches exercise: rex, m2ex or both (default
  both). An unresolvable game is skipped with a warning in both mode; an
  explicitly selected game that cannot be resolved is a setup error (exit 2).

.PARAMETER TestRexDir
  Game directory containing REX.exe for the tests. Defaults to the Games-tab
  install target, the managed install root, an installs.json record or a
  detected patched build.

.PARAMETER TestM2exDir
  Game directory containing M2EX.exe for the tests (same defaults as
  -TestRexDir).

.PARAMETER TestMod
  Optional mod path for both engines (-mod:<mod> for REX,
  --features.mod=<mod> for M2EX).

.PARAMETER TestCampaignName
  Campaign name for the campaign case (default imperial_campaign).

.PARAMETER TestBattleName
  Battle name override for the battle case. Defaults: REX
  custom/Battle_of_Asculum, M2EX agincourt.

.PARAMETER TestTimeoutSec
  Per-case timeout in seconds override. Defaults: menu 90, campaign 150,
  battle 150.

.PARAMETER TestOutDir
  Output directory for the run logs (default
  %LOCALAPPDATA%\M2TW-Build-Manager\game-tests\<UTC timestamp>\).

.PARAMETER TestJson
  Print a single JSON report document on stdout; progress lines go to stderr.

.EXAMPLE
  powershell -STA -NoProfile -ExecutionPolicy Bypass -File .\M2TW-Build-Manager.ps1

.EXAMPLE
  powershell -STA -NoProfile -ExecutionPolicy Bypass -File .\M2TW-Build-Manager.ps1 -SelfTest

.EXAMPLE
  M2TW-Build-Manager.cmd -TestAll
  Opt-in headless game-load smoke tests (menu, campaign, battle for both
  engines); the GUI never opens and the exit code is 0 (pass), 1 (fail) or
  2 (setup error).

.EXAMPLE
  M2TW-Build-Manager.cmd -TestMenu -TestGame rex -TestJson -TestTimeoutSec 120
  Run only the REX menu case and print the JSON report.

.NOTES
  Part of the M2TW build tool (Windows-only, no VM/SSH), version 1.0.
  v0.0012: the managed 2022 branch clone is fetched before every real Build
  (the fetched HEAD is passed to the engine as -Commit); a local clone chosen
  by the user is never fetched/checked out/cleaned. Visual Studio 2026 uses two
  profiles (Minimal build-only, the recommended default, or Repository README
  parity, an attempt to mirror the m2tw README that can change upstream); an
  existing Visual Studio install is only modified with consent. GitHub Desktop
  is optional and never required.
  v0.0013: the Build tab exposes the five real upstream configurations
  (Fast/Debug/Release/Bench/Retail) and passes them to the engine truthfully;
  Fast/Bench are development configurations packaged by the tool's native zip
  packager (upstream build.py cannot select them). The managed clone is created
  with core.autocrlf=false (and the setting is persisted in the clone), plus
  core.longpaths=true.
  Validation: this authoring session validated the scripts statically with the
  PowerShell 7 parser, ran the extended cross-platform validation suite
  (windows/tests/validate.ps1) on Linux PowerShell 7, and static-reviewed the
  WinForms prompts; there was no new real-Windows execution for v0.0012. The
  previous real-Windows run (v0.0006-v0.0011) is recorded in windows\README.md.
  The first v0.0012 run on Windows is the end-to-end validation run.
  v0.0021: opt-in headless game-load smoke tests. -TestMenu / -TestCampaign /
  -TestBattle / -TestAll (with -TestGame, -TestRexDir, -TestM2exDir, -TestMod,
  -TestCampaignName, -TestBattleName, -TestTimeoutSec, -TestOutDir, -TestJson)
  run after module loading and exit before the WinForms requirement, so no GUI
  opens; with no -Test* switch the manager behaves exactly as before. The
  runner lives in lib\GameLoadTests.ps1 and preserves the before/after game
  system.log.txt files in the run output directory.
#>
[CmdletBinding()]
param(
    [switch]$SelfTest,
    [string]$LogFile = '',
    # Opt-in headless game-load smoke tests (v0.0021). With no -Test* switch the
    # manager starts the GUI exactly as before; any -Test* switch runs the
    # console tests after module loading and exits before WinForms is required.
    [switch]$TestMenu,
    [switch]$TestCampaign,
    [switch]$TestBattle,
    [switch]$TestAll,
    # Deliberately not [ValidateSet]: an invalid -TestGame must exit with the
    # contract setup-error code 2 (handled by lib\GameLoadTests.ps1), not with a
    # PowerShell parameter-binding error.
    [string]$TestGame = 'both',
    [string]$TestRexDir = '',
    [string]$TestM2exDir = '',
    [string]$TestMod = '',
    [string]$TestCampaignName = 'imperial_campaign',
    [string]$TestBattleName = '',
    [int]$TestTimeoutSec = 0,
    [string]$TestOutDir = '',
    [switch]$TestJson
)

$ErrorActionPreference = 'Stop'
$script:WindowsDir = $PSScriptRoot
$script:ManagerName = 'M2TW Build Manager'
$script:ManagerVersion = '1.3.0'

# ---------------------------------------------------------------------------
# Module loading (order matters only for the comment blocks; PowerShell
# resolves functions at call time).
# ---------------------------------------------------------------------------
foreach ($moduleName in @('Settings', 'Runner', 'Prereqs', 'GameDirs', 'Space', 'Branches', 'GameLoadTests')) {
    $modulePath = Join-Path $script:WindowsDir ('lib\' + $moduleName + '.ps1')
    if (-not (Test-Path -LiteralPath $modulePath)) { throw "missing module: $modulePath" }
    . $modulePath
}

# ---------------------------------------------------------------------------
# Opt-in headless game-load smoke tests (v0.0021).
# They run after module loading and BEFORE the WinForms requirement, so they
# work in a plain console session and exit without ever creating the GUI.
# With no -Test* switch nothing here runs and the GUI below is unchanged.
# ---------------------------------------------------------------------------
$gameLoadTestRequested = ($TestMenu -or $TestCampaign -or $TestBattle -or $TestAll)
if ($gameLoadTestRequested) {
    try {
        $testExitCode = Invoke-GameLoadTestCommand -Menu:$TestMenu -Campaign:$TestCampaign -Battle:$TestBattle -All:$TestAll `
            -Game $TestGame -RexDir $TestRexDir -M2exDir $TestM2exDir -Mod $TestMod -CampaignName $TestCampaignName `
            -BattleName $TestBattleName -TimeoutSec $TestTimeoutSec -OutDir $TestOutDir -Json:$TestJson `
            -Version $script:ManagerVersion -ToolName 'M2TW-Build-Manager'
    } catch {
        Write-Host ('[' + $script:ManagerName + '] ERROR: the game load tests could not run: ' + $_.Exception.Message) -ForegroundColor Red
        exit 2
    }
    exit $testExitCode
}

if (-not ('System.Windows.Forms.Form' -as [type])) {
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    } catch {
        Write-Host ('[' + $script:ManagerName + '] ERROR: System.Windows.Forms is not available.') -ForegroundColor Red
        Write-Host 'This is a Windows-only tool (Windows 10/11, Windows PowerShell 5.1 or PowerShell 7).'
        exit 3
    }
}

# ---------------------------------------------------------------------------
# Manager state
# ---------------------------------------------------------------------------
$script:SettingsState = $null
$script:Settings = $null
$script:Engine = $null
$script:Ui = @{}
$script:ActiveRunner = $null
$script:Timer = $null
$script:GameCandidates = @()
$script:GameCandidateIndex = @{}
$script:SteamLibraries = @()
$script:BuildOutputs = @()
$script:LogDirectory = ''
$script:LogFilePath = $LogFile
$script:PrereqRows = @()
$script:LastRunId = ''
$script:ApplyingSettings = $false
$script:LastPrereqSummary = $null
$script:LastSpacePlan = $null
$script:BranchCatalog = @{ Local = @(); Remote = @(); RemoteError = ''; PrError = ''; Loaded = $false }
$script:PendingSelectBranch = ''
$script:BranchLocalNames = @()
$script:BranchRemoteNames = @()
$script:BranchDetailsWhich = 'local'
$script:SpaceDialogForm = $null
$script:SpaceDialogChoice = 'cancel'
$script:VsProfileDialogForm = $null
$script:VsProfileDialogChoice = 'minimal'
$script:ExistingVsDialogForm = $null
$script:ExistingVsDialogChoice = 'no'
$script:ExistingVsDialogDontAsk = $false

function Get-GameUiPrefix {
    param([ValidateSet('rex', 'm2ex')][string]$Game)
    if ($Game -eq 'rex') { return 'Rex' }
    return 'Mex'
}

function New-RunId {
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmss')
    $suffix = ('{0:x4}' -f (Get-Random -Minimum 0 -Maximum 65536))
    return ('win-{0}-{1}' -f $stamp, $suffix)
}

function Get-ManagerLogDirectory {
    if (-not $script:LogDirectory) {
        $script:LogDirectory = [IO.Path]::Combine((Get-SettingsDirectory), 'logs')
        if (-not (Test-Path -LiteralPath $script:LogDirectory)) {
            New-Item -ItemType Directory -Path $script:LogDirectory -Force | Out-Null
        }
    }
    return $script:LogDirectory
}

function Save-SettingsQuietly {
    try {
        Save-ManagerSettings -Settings $script:Settings | Out-Null
    } catch {
        Write-ManagerEvent ('could not save settings: ' + $_.Exception.Message)
    }
}

# ---------------------------------------------------------------------------
# Log pane and status helpers
# ---------------------------------------------------------------------------
function Append-LogText {
    param([string]$Text)
    if (-not $Text) { return }
    $box = $script:Ui['logBox']
    if (-not $box) { return }
    try {
        $box.AppendText($Text + "`r`n")
        if ($box.TextLength -gt 400000) {
            $keep = [Math]::Max(0, $box.TextLength - 300000)
            $box.Text = $box.Text.Substring($keep)
        }
        $box.SelectionStart = $box.TextLength
        $box.ScrollToCaret()
    } catch { }
    $target = $script:LogFilePath
    if ($target) {
        try {
            $directory = Split-Path -Parent $target
            if ($directory -and -not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
            Add-Content -LiteralPath $target -Value $Text -Encoding UTF8
        } catch { }
    }
}

function Append-LogLines {
    param($Lines)
    $items = @($Lines)
    if ($items.Count -eq 0) { return }
    Append-LogText (($items | ForEach-Object { [string]$_ }) -join "`r`n")
}

function Write-ManagerEvent {
    param([string]$Message)
    Append-LogText ('[manager] ' + $Message)
}

function Set-ManagerStatus {
    param([string]$Text)
    $label = $script:Ui['statusLabel']
    if ($label) { $label.Text = $Text }
}

function Set-ManagerRunningUi {
    param([string]$StatusText)
    $progress = $script:Ui['progress']
    if ($progress) {
        $progress.Style = [System.Windows.Forms.ProgressBarStyle]::Marquee
        try { $progress.MarqueeAnimationSpeed = 60 } catch { }
    }
    foreach ($name in @('btnBuild', 'btnDryRun', 'btnInstallPrereqs', 'btnInstallGithubDesktop', 'btnApplyVsProfile', 'btnRefreshBranches', 'btnRefreshBranchCatalog', 'btnCreateLocalBranch', 'btnMergeBranches', 'btnPushLocalBranch', 'btnMergeRemoteBranches', 'btnEditLocalDescription', 'btnEditRemoteDescription', 'btnPruneOutputs', 'btnDetectGames', 'btnRefreshSpace')) {
        if ($script:Ui[$name]) { $script:Ui[$name].Enabled = $false }
    }
    if ($script:Ui['btnStop']) { $script:Ui['btnStop'].Enabled = $true }
    Set-ManagerStatus $StatusText
}

function Set-ManagerIdleUi {
    $progress = $script:Ui['progress']
    if ($progress) {
        $progress.Style = [System.Windows.Forms.ProgressBarStyle]::Blocks
        try { $progress.Value = 0 } catch { }
    }
    foreach ($name in @('btnBuild', 'btnDryRun', 'btnInstallPrereqs', 'btnInstallGithubDesktop', 'btnApplyVsProfile', 'btnRefreshBranches', 'btnRefreshBranchCatalog', 'btnCreateLocalBranch', 'btnMergeBranches', 'btnPushLocalBranch', 'btnMergeRemoteBranches', 'btnEditLocalDescription', 'btnEditRemoteDescription', 'btnPruneOutputs', 'btnDetectGames', 'btnRefreshSpace')) {
        if ($script:Ui[$name]) { $script:Ui[$name].Enabled = $true }
    }
    if ($script:Ui['btnStop']) { $script:Ui['btnStop'].Enabled = $false }
    Set-ManagerStatus 'Ready.'
}

function Show-ManagerError {
    param([string]$Message, [string]$Caption = '')
    if (-not $Caption) { $Caption = $script:ManagerName }
    Write-ManagerEvent ('error: ' + $Message)
    try {
        [void][System.Windows.Forms.MessageBox]::Show($Message, $Caption, [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
    } catch { }
}

function Show-ManagerInfo {
    param([string]$Message, [string]$Caption = '')
    if (-not $Caption) { $Caption = $script:ManagerName }
    try {
        [void][System.Windows.Forms.MessageBox]::Show($Message, $Caption, [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
    } catch { }
}

function Confirm-ManagerAction {
    param([string]$Message, [string]$Caption = '', [string]$Icon = 'Warning')
    if (-not $Caption) { $Caption = $script:ManagerName }
    try {
        $result = [System.Windows.Forms.MessageBox]::Show($Message, $Caption,
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]$Icon)
        return ($result -eq [System.Windows.Forms.DialogResult]::Yes)
    } catch { return $false }
}

function Invoke-UiAction {
    param([scriptblock]$Action, [string]$Context = '')
    try {
        & $Action
    } catch {
        $caption = if ($Context) { $Context } else { $script:ManagerName }
        Show-ManagerError -Message $_.Exception.Message -Caption $caption
    }
}

# ---------------------------------------------------------------------------
# Engine discovery
# ---------------------------------------------------------------------------
function Resolve-ManagerPaths {
    param($Settings)
    $windowsDirectory = $script:WindowsDir
    $repoRoot = Split-Path -Parent $windowsDirectory
    $result = [ordered]@{
        WindowsDir   = $windowsDirectory
        RepoRoot     = $repoRoot
        EngineScript = ''
        EngineDir    = ''
        BuildScript  = ''
        PowerShell   = (Get-EnginePowerShellPath)
        Source       = ''
    }
    $candidates = @()
    if ($Settings -and $Settings['EngineScriptPath']) {
        $override = [string]$Settings['EngineScriptPath']
        if (-not [IO.Path]::IsPathRooted($override)) { $override = [IO.Path]::Combine($windowsDirectory, $override) }
        $candidates += [pscustomobject]@{ Path = $override; Source = 'settings override' }
    }
    if ($repoRoot) {
        $candidates += [pscustomobject]@{ Path = [IO.Path]::Combine($repoRoot, 'pipeline', 'guest', 'provision-and-build.ps1'); Source = 'repo layout (windows\ next to pipeline\)' }
    }
    $candidates += [pscustomobject]@{ Path = [IO.Path]::Combine($windowsDirectory, 'guest', 'provision-and-build.ps1'); Source = 'windows\guest' }
    $candidates += [pscustomobject]@{ Path = [IO.Path]::Combine($windowsDirectory, 'pipeline', 'guest', 'provision-and-build.ps1'); Source = 'windows\pipeline' }
    $probe = $windowsDirectory
    for ($depth = 1; $depth -le 4; $depth++) {
        $probe = Split-Path -Parent $probe
        if (-not $probe) { break }
        $candidates += [pscustomobject]@{ Path = [IO.Path]::Combine($probe, 'pipeline', 'guest', 'provision-and-build.ps1'); Source = ('parent folder {0}' -f $depth) }
    }
    foreach ($candidate in $candidates) {
        $path = ''
        try { $path = [IO.Path]::GetFullPath([string]$candidate.Path) } catch { continue }
        if (Test-Path -LiteralPath $path) {
            $result.EngineScript = $path
            $result.EngineDir = Split-Path -Parent $path
            $result.Source = $candidate.Source
            $buildScript = [IO.Path]::Combine($result.EngineDir, 'build.ps1')
            if (Test-Path -LiteralPath $buildScript) { $result.BuildScript = $buildScript }
            break
        }
    }
    return [pscustomobject]$result
}

function Initialize-ManagerState {
    $state = Read-ManagerSettings
    $script:SettingsState = $state
    $script:Settings = $state.Settings
    $script:Engine = Resolve-ManagerPaths -Settings $script:Settings
}

# ---------------------------------------------------------------------------
# Settings <-> UI binding
# ---------------------------------------------------------------------------
function Update-SettingsFromUi {
    $settings = $script:Settings
    if ($script:Ui['rbZip'] -and $script:Ui['rbZip'].Checked) { $settings['SourceMode'] = 'zip' }
    elseif ($script:Ui['rbFolder'] -and $script:Ui['rbFolder'].Checked) { $settings['SourceMode'] = 'folder' }
    elseif ($script:Ui['rbBranch'] -and $script:Ui['rbBranch'].Checked) { $settings['SourceMode'] = 'branch' }
    if ($script:Ui['txtRepoUrl']) { $settings['SourceRepoUrl'] = ([string]$script:Ui['txtRepoUrl'].Text).Trim() }
    if ($script:Ui['txtZip']) { $settings['SourceZip'] = ([string]$script:Ui['txtZip'].Text).Trim() }
    if ($script:Ui['txtFolder']) { $settings['SourceDir'] = ([string]$script:Ui['txtFolder'].Text).Trim() }
    if ($script:Ui['cmbBranch']) {
        $branch = ([string]$script:Ui['cmbBranch'].Text).Trim()
        if ($branch) { $settings['SourceBranch'] = $branch }
    }
    if ($script:Ui['chkLocalClone']) {
        if ($script:Ui['chkLocalClone'].Checked) { $settings['SourceRepoMode'] = 'local' }
        else { $settings['SourceRepoMode'] = 'managed' }
    }
    if ($script:Ui['txtLocalClonePath']) { $settings['LocalClonePath'] = ([string]$script:Ui['txtLocalClonePath'].Text).Trim() }
    if ($script:Ui['chkUpdateBeforeBuild']) { $settings['UpdateSourceBeforeBuild'] = [bool]$script:Ui['chkUpdateBeforeBuild'].Checked }
    if ($script:Ui['cmbConfig']) { $settings['Config'] = (Get-UiConfigValue) }
    if ($script:Ui['cmbTarget']) { $settings['Target'] = (Get-UiTargetValue) }
    if ($script:Ui['cmbVsChannel']) {
        $channel = ([string]$script:Ui['cmbVsChannel'].Text).Trim()
        if ($channel) { $settings['VsChannel'] = $channel }
    }
    if ($script:Ui['cmbVsProfile']) {
        $profileDisplay = ([string]$script:Ui['cmbVsProfile'].Text).Trim()
        if ($profileDisplay) { $settings['VsProfile'] = (Get-VsProfileKeyFromDisplay -Display $profileDisplay) }
    }
    if ($script:Ui['chkVsPrompt']) {
        if ($script:Ui['chkVsPrompt'].Checked) { $settings['VsProfilePrompt'] = 'ask' }
        else { $settings['VsProfilePrompt'] = 'never' }
    }
    if ($script:Ui['chkForce']) { $settings['ForceSourceCopy'] = [bool]$script:Ui['chkForce'].Checked }
    if ($script:Ui['chkSkipInstall']) { $settings['SkipPrereqInstall'] = [bool]$script:Ui['chkSkipInstall'].Checked }
    if ($script:Ui['numKeep']) { $settings['KeepOutputDirs'] = [int]$script:Ui['numKeep'].Value }
    if ($script:Ui['chkAllowSteam']) { $settings['AllowSteamWrites'] = [bool]$script:Ui['chkAllowSteam'].Checked }
    if ($script:Ui['chkInstallAfterBuild']) { $settings['InstallAfterBuild'] = [bool]$script:Ui['chkInstallAfterBuild'].Checked }
    if ($script:Ui['txtRepoPath']) { $settings['RepoPath'] = ([string]$script:Ui['txtRepoPath'].Text).Trim() }
    if ($script:Ui['txtBranchRepoPath']) { $settings['BranchRepoPath'] = ([string]$script:Ui['txtBranchRepoPath'].Text).Trim() }
    if ($script:Ui['txtPipelineRoot']) { $settings['PipelineRoot'] = ([string]$script:Ui['txtPipelineRoot'].Text).Trim() }
    if ($script:Ui['txtToolsDir']) { $settings['ToolsDir'] = ([string]$script:Ui['txtToolsDir'].Text).Trim() }
    if ($script:Ui['txtDownloadCache']) { $settings['DownloadCache'] = ([string]$script:Ui['txtDownloadCache'].Text).Trim() }
    if ($script:Ui['txtManagedRoot']) { $settings['ManagedInstallRoot'] = ([string]$script:Ui['txtManagedRoot'].Text).Trim() }
    foreach ($game in @('rex', 'm2ex')) {
        $prefix = Get-GameUiPrefix -Game $game
        $targetKey = 'txt' + $prefix + 'Target'
        if ($script:Ui[$targetKey]) { $settings['InstallTargets'][$game] = ([string]$script:Ui[$targetKey].Text).Trim() }
        $baseKey = 'cmb' + $prefix + 'Base'
        if ($script:Ui[$baseKey]) {
            $baseText = ([string]$script:Ui[$baseKey].Text).Trim()
            if ($baseText -eq '(none)' -or $baseText.StartsWith('(no candidates')) { $baseText = '' }
            $settings['BaseCopySources'][$game] = $baseText
        }
    }
    return $settings
}

function Get-UiConfigValue {
    $values = @('Fast', 'Debug', 'Release', 'Bench', 'Retail')
    $index = 2
    if ($script:Ui['cmbConfig']) { $index = [int]$script:Ui['cmbConfig'].SelectedIndex }
    if ($index -lt 0 -or $index -ge $values.Count) { $index = 2 }
    return $values[$index]
}

function Get-UiTargetValue {
    $values = @('rex', 'm2ex', 'all')
    $index = 2
    if ($script:Ui['cmbTarget']) { $index = [int]$script:Ui['cmbTarget'].SelectedIndex }
    if ($index -lt 0 -or $index -ge $values.Count) { $index = 2 }
    return $values[$index]
}

function Get-UiSourceMode {
    if ($script:Ui['rbFolder'] -and $script:Ui['rbFolder'].Checked) { return 'folder' }
    if ($script:Ui['rbBranch'] -and $script:Ui['rbBranch'].Checked) { return 'branch' }
    return 'zip'
}

function Get-UiSourceRepoMode {
    if ($script:Ui['chkLocalClone']) {
        if ($script:Ui['chkLocalClone'].Checked) { return 'local' }
        return 'managed'
    }
    if ($script:Settings -and [string]$script:Settings['SourceRepoMode'] -eq 'local') { return 'local' }
    return 'managed'
}

function Get-UiRepoPath {
    # The repo path the engine builds from: the user's own clone in local mode,
    # otherwise the managed clone the manager owns.
    if ((Get-UiSourceMode) -eq 'branch' -and (Get-UiSourceRepoMode) -eq 'local') {
        if ($script:Settings) { return [string]$script:Settings['LocalClonePath'] }
    }
    if ($script:Settings) { return [string]$script:Settings['RepoPath'] }
    return ''
}

function Apply-SettingsToUi {
    # Setting control values raises their change events; suppress the settings
    # writers (and the Steam opt-in confirmation) while the UI is being synced.
    $script:ApplyingSettings = $true
    try { Apply-SettingsToUiCore }
    finally { $script:ApplyingSettings = $false }
}

function Apply-SettingsToUiCore {
    $settings = $script:Settings
    if ($script:Ui['txtRepoUrl']) { $script:Ui['txtRepoUrl'].Text = [string]$settings['SourceRepoUrl'] }
    if ($script:Ui['txtZip']) { $script:Ui['txtZip'].Text = [string]$settings['SourceZip'] }
    if ($script:Ui['txtFolder']) { $script:Ui['txtFolder'].Text = [string]$settings['SourceDir'] }
    if ($script:Ui['rbZip']) { $script:Ui['rbZip'].Checked = ($settings['SourceMode'] -eq 'zip') }
    if ($script:Ui['rbFolder']) { $script:Ui['rbFolder'].Checked = ($settings['SourceMode'] -eq 'folder') }
    if ($script:Ui['rbBranch']) { $script:Ui['rbBranch'].Checked = ($settings['SourceMode'] -eq 'branch') }
    if ($script:Ui['chkLocalClone']) { $script:Ui['chkLocalClone'].Checked = ([string]$settings['SourceRepoMode'] -eq 'local') }
    if ($script:Ui['txtLocalClonePath']) { $script:Ui['txtLocalClonePath'].Text = [string]$settings['LocalClonePath'] }
    if ($script:Ui['chkUpdateBeforeBuild']) { $script:Ui['chkUpdateBeforeBuild'].Checked = [bool]$settings['UpdateSourceBeforeBuild'] }
    if ($script:Ui['cmbBranch']) {
        $script:Ui['cmbBranch'].Items.Clear()
        $branches = @()
        foreach ($item in @($settings['BranchList'])) { if ($item) { $branches += [string]$item } }
        if ($branches.Count -eq 0) { $branches += [string]$settings['SourceBranch'] }
        foreach ($branch in $branches) { [void]$script:Ui['cmbBranch'].Items.Add($branch) }
        $script:Ui['cmbBranch'].Text = [string]$settings['SourceBranch']
    }
    $configValues = @('Fast', 'Debug', 'Release', 'Bench', 'Retail')
    if ($script:Ui['cmbConfig']) { $script:Ui['cmbConfig'].SelectedIndex = [Math]::Max(0, [Array]::IndexOf($configValues, [string]$settings['Config'])) }
    $targetValues = @('rex', 'm2ex', 'all')
    if ($script:Ui['cmbTarget']) { $script:Ui['cmbTarget'].SelectedIndex = [Math]::Max(0, [Array]::IndexOf($targetValues, [string]$settings['Target'])) }
    if ($script:Ui['cmbVsChannel']) {
        $channelValues = @('Stable', 'Insiders')
        $script:Ui['cmbVsChannel'].SelectedIndex = [Math]::Max(0, [Array]::IndexOf($channelValues, [string]$settings['VsChannel']))
    }
    if ($script:Ui['cmbVsProfile']) {
        $profileDisplayValues = @(Get-VsProfileDisplayValues)
        $profileDisplay = Get-VsProfileDisplayName -Profile ([string]$settings['VsProfile'])
        $profileIndex = [Array]::IndexOf($profileDisplayValues, $profileDisplay)
        $script:Ui['cmbVsProfile'].Items.Clear()
        foreach ($display in $profileDisplayValues) { [void]$script:Ui['cmbVsProfile'].Items.Add($display) }
        if ($profileIndex -lt 0) { $profileIndex = 0 }
        $script:Ui['cmbVsProfile'].SelectedIndex = $profileIndex
    }
    if ($script:Ui['chkVsPrompt']) { $script:Ui['chkVsPrompt'].Checked = ([string]$settings['VsProfilePrompt'] -ne 'never') }
    if ($script:Ui['chkForce']) { $script:Ui['chkForce'].Checked = [bool]$settings['ForceSourceCopy'] }
    if ($script:Ui['chkSkipInstall']) { $script:Ui['chkSkipInstall'].Checked = [bool]$settings['SkipPrereqInstall'] }
    if ($script:Ui['numKeep']) { $script:Ui['numKeep'].Value = [Math]::Min(100, [Math]::Max(1, [int]$settings['KeepOutputDirs'])) }
    if ($script:Ui['chkAllowSteam']) { $script:Ui['chkAllowSteam'].Checked = [bool]$settings['AllowSteamWrites'] }
    if ($script:Ui['chkInstallAfterBuild']) { $script:Ui['chkInstallAfterBuild'].Checked = [bool]$settings['InstallAfterBuild'] }
    if ($script:Ui['txtRepoPath']) { $script:Ui['txtRepoPath'].Text = [string]$settings['RepoPath'] }
    if ($script:Ui['txtBranchRepoPath']) { $script:Ui['txtBranchRepoPath'].Text = [string]$settings['BranchRepoPath'] }
    if ($script:Ui['txtPipelineRoot']) { $script:Ui['txtPipelineRoot'].Text = [string]$settings['PipelineRoot'] }
    if ($script:Ui['txtToolsDir']) { $script:Ui['txtToolsDir'].Text = [string]$settings['ToolsDir'] }
    if ($script:Ui['txtDownloadCache']) { $script:Ui['txtDownloadCache'].Text = [string]$settings['DownloadCache'] }
    if ($script:Ui['txtManagedRoot']) { $script:Ui['txtManagedRoot'].Text = [string]$settings['ManagedInstallRoot'] }
    if ($script:Ui['txtEngine']) { $script:Ui['txtEngine'].Text = [string]$script:Engine.EngineScript }
    foreach ($game in @('rex', 'm2ex')) {
        $prefix = Get-GameUiPrefix -Game $game
        $target = [string]$settings['InstallTargets'][$game]
        if (-not $target) { $target = Get-ManagedInstallRoot -Game $game -Settings $settings }
        $targetBox = $script:Ui['txt' + $prefix + 'Target']
        if ($targetBox) { $targetBox.Text = $target }
        $baseBox = $script:Ui['cmb' + $prefix + 'Base']
        if ($baseBox) { $baseBox.Text = [string]$settings['BaseCopySources'][$game] }
    }
    Update-SourceUiState
    Update-VsProfileUiState
    Update-EngineInfoUi
    Update-BranchTabLocalOnly
    if ($script:Ui['lblBranchCatalogInfo']) { $script:Ui['lblBranchCatalogInfo'].Text = 'Local branches loaded from the branch repository; press "Refresh branches" to list remote branches and descriptions too.' }
    if ($script:Ui['lblBranchTabStatus']) { $script:Ui['lblBranchTabStatus'].Text = 'Press "Refresh branches" to list local and remote branches.' }
    Update-AllSpaceUi
}

function Update-SourceUiState {
    $mode = Get-UiSourceMode
    $repoMode = Get-UiSourceRepoMode
    $isBranch = ($mode -eq 'branch')
    $isLocal = ($isBranch -and ($repoMode -eq 'local'))
    if ($script:Ui['txtRepoUrl']) {
        $script:Ui['txtRepoUrl'].Enabled = ($isBranch -and -not $isLocal)
        if ($script:Ui['txtRepoUrl'].Enabled) {
            $script:Ui['txtRepoUrl'].BackColor = [System.Drawing.SystemColors]::Window
        } else {
            $script:Ui['txtRepoUrl'].BackColor = [System.Drawing.Color]::WhiteSmoke
        }
    }
    if ($script:Ui['txtZip']) { $script:Ui['txtZip'].Enabled = ($mode -eq 'zip') }
    if ($script:Ui['btnBrowseZip']) { $script:Ui['btnBrowseZip'].Enabled = ($mode -eq 'zip') }
    if ($script:Ui['txtFolder']) { $script:Ui['txtFolder'].Enabled = ($mode -eq 'folder') }
    if ($script:Ui['btnBrowseFolder']) { $script:Ui['btnBrowseFolder'].Enabled = ($mode -eq 'folder') }
    if ($script:Ui['cmbBranch']) { $script:Ui['cmbBranch'].Enabled = ($isBranch -and -not $isLocal) }
    if ($script:Ui['btnRefreshBranches']) { $script:Ui['btnRefreshBranches'].Enabled = ($isBranch -and -not $isLocal) }
    if ($script:Ui['btnBrowseBranch']) { $script:Ui['btnBrowseBranch'].Enabled = $isBranch }
    if ($script:Ui['chkLocalClone']) {
        $script:Ui['chkLocalClone'].Visible = $isBranch
        $script:Ui['chkLocalClone'].Enabled = $isBranch
    }
    if ($script:Ui['chkUpdateBeforeBuild']) {
        $script:Ui['chkUpdateBeforeBuild'].Visible = $isBranch
        $script:Ui['chkUpdateBeforeBuild'].Enabled = ($isBranch -and -not $isLocal)
        $branch = ''
        if ($script:Ui['cmbBranch']) { $branch = ([string]$script:Ui['cmbBranch'].Text).Trim() }
        if (-not $branch -and $script:Settings) { $branch = [string]$script:Settings['SourceBranch'] }
        if (-not $branch) { $branch = '2022' }
        $script:Ui['chkUpdateBeforeBuild'].Text = ('Update the managed clone to the latest ' + $branch + ' commit before building')
    }
    if ($script:Ui['txtLocalClonePath']) {
        $script:Ui['txtLocalClonePath'].Visible = $isBranch
        $script:Ui['txtLocalClonePath'].Enabled = $isLocal
    }
    if ($script:Ui['btnBrowseLocalClone']) {
        $script:Ui['btnBrowseLocalClone'].Visible = $isBranch
        $script:Ui['btnBrowseLocalClone'].Enabled = $isLocal
    }
    if ($script:Ui['lblBranchInfo']) {
        if ($isLocal) {
            $script:Ui['lblBranchInfo'].Text = 'Local clone: this clone is never auto-updated; you manage git updates yourself. The manager never fetches, checks out, resets or cleans it.'
            $script:Ui['lblBranchInfo'].ForeColor = [System.Drawing.Color]::FromArgb(170, 100, 0)
        } else {
            $script:Ui['lblBranchInfo'].Text = 'Git + access to the private repository required (GitHub Desktop is optional, never required); otherwise use the zip/folder source.'
            $script:Ui['lblBranchInfo'].ForeColor = [System.Drawing.Color]::DimGray
        }
    }
    if ($script:Ui['lblBranchHint']) {
        if ($isLocal) {
            $script:Ui['lblBranchHint'].Text = 'The engine builds your clone as-is from its current git HEAD; update it yourself (git pull) when you want newer code.'
        } else {
            $script:Ui['lblBranchHint'].Text = 'Managed clone: the tool fetches the latest branch commit before every Build (the first clone downloads several GB); a dry run never fetches.'
        }
        $script:Ui['lblBranchHint'].ForeColor = [System.Drawing.Color]::DimGray
    }
}

function Get-VsProfileDescriptionText {
    param([string]$Profile)
    if ($Profile -eq 'minimal') {
        return 'Minimal build-only: installs only the C++ desktop components and Windows SDK the build needs, from the Stable channel. Smallest download/time; this is the recommended default because it has been at least somewhat bug-checked.'
    }
    if ($Profile -eq 'readme') {
        return ('Repository README parity: an attempt to mirror the Visual Studio 2026 workload list requested by the m2tw repository README step 3 (' + (Get-RepositoryReadmeUrl) + '): Insiders channel, .NET/C++/Game workloads, Preview MSVC/ATL/MFC and more. Bigger download and longer install; the upstream README may change, so this is an attempt, not a guarantee.')
    }
    return 'Ask me: the manager asks before the first prerequisite install; the recommended default is Minimal build-only.'
}

function Get-VsProfileEstimateText {
    param([string]$Profile)
    $estimate = Get-ManagerVsProfileEstimate -Profile $Profile
    if (-not $estimate) { return '' }
    $download = [long]$estimate.DownloadMB
    $install = [long]$estimate.InstallMB
    if ($download -le 0 -and $install -le 0) { return '' }
    return ('Approximate: ' + (Format-MegabyteSize -Megabytes $download) + ' download / ' + (Format-MegabyteSize -Megabytes $install) + ' installed.')
}

function Update-VsProfileUiState {
    $profile = ''
    if ($script:Settings) { $profile = ([string]$script:Settings['VsProfile']).Trim() }
    if ($profile -ne 'minimal' -and $profile -ne 'readme') { $profile = '' }
    if ($script:Ui['cmbVsProfile'] -and $script:ApplyingSettings -eq $false) {
        $displayValues = @(Get-VsProfileDisplayValues)
        $display = Get-VsProfileDisplayName -Profile $profile
        $index = [Array]::IndexOf($displayValues, $display)
        if ($index -ge 0 -and $script:Ui['cmbVsProfile'].SelectedIndex -ne $index) { $script:Ui['cmbVsProfile'].SelectedIndex = $index }
    }
    if ($script:Ui['lblVsDescription']) {
        $description = Get-VsProfileDescriptionText -Profile $profile
        $estimateText = ''
        if ($profile) { $estimateText = '  ' + (Get-VsProfileEstimateText -Profile $profile) }
        $script:Ui['lblVsDescription'].Text = ($description + $estimateText).Trim()
    }
    if ($script:Ui['chkVsPrompt']) {
        $promptEnabled = $true
        if ($script:Settings -and [string]$script:Settings['VsProfilePrompt'] -eq 'never') { $promptEnabled = $false }
        if ($script:Ui['chkVsPrompt'].Checked -ne $promptEnabled) { $script:Ui['chkVsPrompt'].Checked = $promptEnabled }
    }
    if ($script:Ui['lblVsProfileInfo']) {
        $display = Get-VsProfileDisplayName -Profile $profile
        $modifyText = 'asks before modifying an existing Visual Studio install'
        if ($script:Settings -and [string]$script:Settings['VsProfilePrompt'] -eq 'never') {
            $modifyText = 'prompts for modifying an existing Visual Studio install are DISABLED (Settings: re-enable, or use "Apply profile to existing Visual Studio...")'
        }
        $script:Ui['lblVsProfileInfo'].Text = ('Visual Studio 2026 profile: ' + $display + '   |   manager ' + $modifyText + '.')
    }
    Update-OptionalToolsUi
}

function Get-ManagerPrerequisiteSpecById {
    param([string]$Id)
    try {
        foreach ($spec in @(Get-PrerequisiteSpecs)) {
            if ($spec.Id -eq $Id) { return $spec }
        }
    } catch { }
    return $null
}

function Update-OptionalToolsUi {
    $label = $script:Ui['lblGithubDesktopInfo']
    if (-not $label) { return }
    $text = 'GitHub Desktop (optional, never required): not installed automatically during a build.'
    $spec = Get-ManagerPrerequisiteSpecById -Id 'github_desktop'
    if ($spec) {
        $text += ('  Approximate install: ' + (Format-MegabyteSize -Megabytes ([long]$spec.DownloadMB)) + ' download / ' + (Format-MegabyteSize -Megabytes ([long]$spec.InstallMB)) + ' installed.')
    }
    $row = $null
    foreach ($candidate in @($script:PrereqRows)) {
        if ($candidate -and [string]$candidate.Id -eq 'github_desktop') { $row = $candidate; break }
    }
    if ($row) {
        $text += ('  Detected: ' + [string]$row.Status + '.')
    } elseif (-not $spec) {
        $text += '  Detection appears after the next prerequisite check.'
    }
    $label.Text = $text
}

function Update-EngineInfoUi {
    if (-not $script:Ui['lblEngineInfo']) { return }
    if ($script:Engine.EngineScript) {
        $text = 'Build engine: ' + $script:Engine.EngineScript
        if (-not $script:Engine.BuildScript) { $text += '   WARNING: build.ps1 not found next to the engine' }
        $script:Ui['lblEngineInfo'].Text = $text
        $script:Ui['lblEngineInfo'].ForeColor = [System.Drawing.Color]::FromArgb(0, 110, 0)
    } else {
        $script:Ui['lblEngineInfo'].Text = 'Build engine NOT FOUND: expected pipeline\guest\provision-and-build.ps1 next to the windows\ folder, or set it in Settings.'
        $script:Ui['lblEngineInfo'].ForeColor = [System.Drawing.Color]::Firebrick
    }
    $diskText = 'Free disk space unknown.'
    if ($script:Settings['PipelineRoot']) {
        $free = Get-FreeDiskBytes -Path ([string]$script:Settings['PipelineRoot'])
        if ($free -gt 0) {
            $diskText = 'Free space on the build volume: ' + (Format-ByteSize $free) + '  (a full Visual Studio + build setup wants roughly 45-60 GB free).'
        }
    }
    if ($script:Ui['lblDiskInfo']) { $script:Ui['lblDiskInfo'].Text = $diskText }
    if ($script:Ui['engineLabel']) {
        if ($script:Engine.EngineScript) {
            $script:Ui['engineLabel'].Text = 'engine: found'
            $script:Ui['engineLabel'].ForeColor = [System.Drawing.Color]::FromArgb(0, 110, 0)
        } else {
            $script:Ui['engineLabel'].Text = 'engine: NOT FOUND'
            $script:Ui['engineLabel'].ForeColor = [System.Drawing.Color]::Firebrick
        }
    }
}

# ---------------------------------------------------------------------------
# Space budgeting (windows/lib/Space.ps1)
# ---------------------------------------------------------------------------
function Get-UiSourceKind {
    switch (Get-UiSourceMode) {
        'folder' { return 'folder' }
        'branch' {
            $repoPath = Get-UiRepoPath
            $gitDirectory = ''
            if ($repoPath) { $gitDirectory = [IO.Path]::Combine($repoPath, '.git') }
            if ($gitDirectory -and (Test-Path -LiteralPath $gitDirectory)) { return 'existing' }
            return 'branch'
        }
        default { return 'zip' }
    }
}

function Get-SourcePlanFromUi {
    <#
    .SYNOPSIS
      Builds the pure Get-BuildSourcePlan decision from the current UI/settings.
      A dry run never stages/fetches the managed clone.
    #>
    param([switch]$DryRun)
    if (-not $script:Settings) { return $null }
    $repoPath = [string]$script:Settings['RepoPath']
    $localClonePath = [string]$script:Settings['LocalClonePath']
    $repoHasGit = $false
    $localCloneHasGit = $false
    if ($repoPath) { $repoHasGit = Test-Path -LiteralPath ([IO.Path]::Combine($repoPath, '.git')) }
    if ($localClonePath) { $localCloneHasGit = Test-Path -LiteralPath ([IO.Path]::Combine($localClonePath, '.git')) }
    return Get-BuildSourcePlan -SourceMode (Get-UiSourceMode) -SourceRepoMode (Get-UiSourceRepoMode) `
        -UpdateSourceBeforeBuild ([bool]$script:Settings['UpdateSourceBeforeBuild']) `
        -SourceBranch ([string]$script:Settings['SourceBranch']) `
        -RepoPath $repoPath -LocalClonePath $localClonePath `
        -RepoHasGit $repoHasGit -LocalCloneHasGit $localCloneHasGit -DryRun:$DryRun
}

function New-BuildSpacePlanFromUi {
    $settings = $script:Settings
    $downloadBytes = [long]0
    $installBytes = [long]0
    if ($script:LastPrereqSummary) {
        $downloadBytes = [long]$script:LastPrereqSummary.DownloadMB * 1MB
        $installBytes = [long]$script:LastPrereqSummary.InstallMB * 1MB
    }
    $repoPath = Get-UiRepoPath
    $pipelinePath = [string]$settings['PipelineRoot']
    $toolsPath = [string]$settings['ToolsDir']
    return Get-BuildSpacePlan -Config (Get-UiConfigValue) -Target (Get-UiTargetValue) `
        -SourceKind (Get-UiSourceKind) -RetentionCount ([int]$settings['KeepOutputDirs']) `
        -PrerequisiteDownloadBytes $downloadBytes -PrerequisiteInstallBytes $installBytes `
        -RepoPath $repoPath -PipelinePath $pipelinePath -ToolsPath $toolsPath `
        -RepoFreeBytes (Get-FreeDiskBytes -Path $repoPath) `
        -PipelineFreeBytes (Get-FreeDiskBytes -Path $pipelinePath) `
        -ToolsFreeBytes (Get-FreeDiskBytes -Path $toolsPath)
}

function Update-SpaceEstimateUi {
    $label = $script:Ui['lblBuildSpace']
    if (-not $label -or -not $script:Settings) { return }
    try {
        $plan = New-BuildSpacePlanFromUi
        $script:LastSpacePlan = $plan
        $label.Text = Format-BuildSpacePlan -Plan $plan
        if ($plan.Ok) { $label.ForeColor = [System.Drawing.Color]::FromArgb(0, 110, 0) }
        else { $label.ForeColor = [System.Drawing.Color]::Firebrick }
    } catch {
        $label.Text = ('Space estimate unavailable: ' + $_.Exception.Message)
        $label.ForeColor = [System.Drawing.Color]::FromArgb(170, 100, 0)
    }
}

function Update-DependenciesSpaceUi {
    $label = $script:Ui['lblDepsSpaceInfo']
    if (-not $label -or -not $script:Settings) { return }
    try {
        $plan = New-BuildSpacePlanFromUi
        $script:LastSpacePlan = $plan
        $prereqLine = 'Prerequisite download/install (missing): none - all required tools are present.'
        if ($script:LastPrereqSummary -and (([long]$script:LastPrereqSummary.DownloadMB -gt 0) -or ([long]$script:LastPrereqSummary.InstallMB -gt 0))) {
            $prereqLine = ('Prerequisite download/install (missing): {0} download + {1} installed.' -f [string]$script:LastPrereqSummary.DownloadText, [string]$script:LastPrereqSummary.InstallText)
        }
        $label.Text = ($prereqLine + "`r`n" + (Format-BuildSpacePlan -Plan $plan))
        if ($plan.Ok) { $label.ForeColor = [System.Drawing.Color]::FromArgb(0, 110, 0) }
        else { $label.ForeColor = [System.Drawing.Color]::Firebrick }
    } catch {
        $label.Text = ('Space estimate unavailable: ' + $_.Exception.Message)
        $label.ForeColor = [System.Drawing.Color]::FromArgb(170, 100, 0)
    }
}

function Update-AllSpaceUi {
    Update-SpaceEstimateUi
    Update-DependenciesSpaceUi
}

function Refresh-SpaceEstimates {
    $rows = @(Get-ManagerPrerequisiteRows)
    $script:PrereqRows = $rows
    $script:LastPrereqSummary = Get-PrerequisiteSummary -Status $rows
    Update-AllSpaceUi
    try { Update-OptionalToolsUi } catch { }
    Write-ManagerEvent 'space estimate refreshed'
}

function Show-InsufficientSpaceDialog {
    <#
    .SYNOPSIS
      Blocking confirmation dialog for a predicted disk-space shortfall.
      "Cancel (recommended)" is the default (AcceptButton/CancelButton/Esc);
      the user must click "Build anyway" explicitly to continue.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Plan)
    $script:SpaceDialogChoice = 'cancel'
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'Not enough disk space (estimated)'
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.ShowInTaskbar = $false
    $dialog.ClientSize = New-Object System.Drawing.Size(720, 460)
    $dialog.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $warning = New-Object System.Windows.Forms.Label
    $warning.Text = 'The predicted build needs more space than is currently free. This is an estimate: the build may still succeed, or it may fail part-way. Freeing space or choosing a smaller configuration/target is recommended.'
    $warning.Location = New-Object System.Drawing.Point(12, 12)
    $warning.Size = New-Object System.Drawing.Size(696, 52)
    $warning.ForeColor = [System.Drawing.Color]::Firebrick
    [void]$dialog.Controls.Add($warning)

    $details = New-Object System.Windows.Forms.TextBox
    $details.Multiline = $true
    $details.ReadOnly = $true
    $details.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $details.WordWrap = $false
    $details.Font = New-Object System.Drawing.Font('Consolas', 8.5)
    $details.BackColor = [System.Drawing.Color]::White
    $details.Location = New-Object System.Drawing.Point(12, 70)
    $details.Size = New-Object System.Drawing.Size(696, 330)
    $details.Text = (Format-BuildSpacePlan -Plan $Plan)
    [void]$dialog.Controls.Add($details)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = 'Cancel (recommended)'
    $cancelButton.Location = New-Object System.Drawing.Point(392, 414)
    $cancelButton.Size = New-Object System.Drawing.Size(160, 32)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    [void]$dialog.Controls.Add($cancelButton)

    $buildAnywayButton = New-Object System.Windows.Forms.Button
    $buildAnywayButton.Text = 'Build anyway'
    $buildAnywayButton.Location = New-Object System.Drawing.Point(564, 414)
    $buildAnywayButton.Size = New-Object System.Drawing.Size(144, 32)
    [void]$dialog.Controls.Add($buildAnywayButton)

    $dialog.AcceptButton = $cancelButton
    $dialog.CancelButton = $cancelButton
    $script:SpaceDialogForm = $dialog
    $buildAnywayButton.Add_Click({
            $script:SpaceDialogChoice = 'build'
            if ($script:SpaceDialogForm) { $script:SpaceDialogForm.Close() }
        })
    try {
        $owner = $script:Ui['form']
        if ($owner) { [void]$dialog.ShowDialog($owner) } else { [void]$dialog.ShowDialog() }
    } finally {
        try { $dialog.Dispose() } catch { }
        $script:SpaceDialogForm = $null
    }
    return ($script:SpaceDialogChoice -eq 'build')
}

# ---------------------------------------------------------------------------
# Visual Studio profile prompts (MessageBox cannot host a "don't ask again"
# checkbox, so these two questions use small modal WinForms dialogs)
# ---------------------------------------------------------------------------
function Show-VsProfileDialog {
    <#
    .SYNOPSIS
      First-use question: which Visual Studio 2026 profile should the manager
      install? "Minimal build-only" is the default/recommended (AcceptButton)
      because it has been at least somewhat bug-checked; "Repository README
      parity" is the opt-in attempt to mirror the repository README.
    .OUTPUTS
      'minimal', 'readme' or 'cancel' (cancel = use minimal for this run only).
    #>
    $script:VsProfileDialogChoice = 'minimal'
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'Visual Studio 2026 profile'
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.ShowInTaskbar = $false
    $dialog.ClientSize = New-Object System.Drawing.Size(700, 320)
    $dialog.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $intro = New-Object System.Windows.Forms.Label
    $intro.Text = 'This machine needs a Visual Studio 2026 setup. The build manager asks once which profile to install (you can change it later on the Settings tab).' + "`r`n`r`n" + 'Minimal build-only is recommended: it is smaller/faster and has been at least somewhat bug-checked.'
    $intro.Location = New-Object System.Drawing.Point(12, 12)
    $intro.Size = New-Object System.Drawing.Size(676, 52)
    [void]$dialog.Controls.Add($intro)

    $minimalHeading = New-Object System.Windows.Forms.Label
    $minimalHeading.Text = 'Minimal build-only (default / recommended)'
    $minimalHeading.Location = New-Object System.Drawing.Point(16, 74)
    $minimalHeading.Size = New-Object System.Drawing.Size(660, 20)
    $minimalHeading.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    [void]$dialog.Controls.Add($minimalHeading)

    $minimalText = New-Object System.Windows.Forms.Label
    $minimalText.Text = 'Installs only the C++ desktop components + Windows SDK the build needs (Stable channel). Smallest download and install time.'
    $minimalText.Location = New-Object System.Drawing.Point(36, 96)
    $minimalText.Size = New-Object System.Drawing.Size(640, 34)
    $minimalText.ForeColor = [System.Drawing.Color]::DimGray
    [void]$dialog.Controls.Add($minimalText)

    $readmeHeading = New-Object System.Windows.Forms.Label
    $readmeHeading.Text = 'Repository README parity'
    $readmeHeading.Location = New-Object System.Drawing.Point(16, 140)
    $readmeHeading.Size = New-Object System.Drawing.Size(660, 20)
    $readmeHeading.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    [void]$dialog.Controls.Add($readmeHeading)

    $readmeText = New-Object System.Windows.Forms.Label
    $readmeText.Text = ('Attempts to mirror the Visual Studio 2026 workload list requested by the m2tw repository README step 3 (Insiders channel, .NET/C++/Game workloads, Preview MSVC/ATL/MFC and more). Bigger download and longer install; the upstream README may change, so this is an attempt, not a guarantee.' + "`r`n" + (Get-RepositoryReadmeUrl))
    $readmeText.Location = New-Object System.Drawing.Point(36, 162)
    $readmeText.Size = New-Object System.Drawing.Size(640, 64)
    $readmeText.ForeColor = [System.Drawing.Color]::DimGray
    [void]$dialog.Controls.Add($readmeText)

    $minimalButton = New-Object System.Windows.Forms.Button
    $minimalButton.Text = 'Use Minimal build-only (default)'
    $minimalButton.Location = New-Object System.Drawing.Point(12, 268)
    $minimalButton.Size = New-Object System.Drawing.Size(214, 32)
    [void]$dialog.Controls.Add($minimalButton)

    $readmeButton = New-Object System.Windows.Forms.Button
    $readmeButton.Text = 'Use Repository README parity'
    $readmeButton.Location = New-Object System.Drawing.Point(234, 268)
    $readmeButton.Size = New-Object System.Drawing.Size(214, 32)
    [void]$dialog.Controls.Add($readmeButton)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = 'Cancel (use Minimal for this run)'
    $cancelButton.Location = New-Object System.Drawing.Point(456, 268)
    $cancelButton.Size = New-Object System.Drawing.Size(232, 32)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    [void]$dialog.Controls.Add($cancelButton)

    $dialog.AcceptButton = $minimalButton
    $dialog.CancelButton = $cancelButton
    $script:VsProfileDialogForm = $dialog
    $minimalButton.Add_Click({
            $script:VsProfileDialogChoice = 'minimal'
            if ($script:VsProfileDialogForm) { $script:VsProfileDialogForm.Close() }
        })
    $readmeButton.Add_Click({
            $script:VsProfileDialogChoice = 'readme'
            if ($script:VsProfileDialogForm) { $script:VsProfileDialogForm.Close() }
        })
    $cancelButton.Add_Click({
            $script:VsProfileDialogChoice = 'cancel'
            if ($script:VsProfileDialogForm) { $script:VsProfileDialogForm.Close() }
        })
    try {
        $owner = $script:Ui['form']
        if ($owner) { [void]$dialog.ShowDialog($owner) } else { [void]$dialog.ShowDialog() }
    } finally {
        try { $dialog.Dispose() } catch { }
        $script:VsProfileDialogForm = $null
    }
    return $script:VsProfileDialogChoice
}

function Show-ExistingVsModifyDialog {
    <#
    .SYNOPSIS
      Consent question before modifying an already-installed Visual Studio.
      Yes = modify now and continue, No = continue without modifying (or abort
      when the build cannot work without the repair), Cancel = abort the pending
      action. The checkbox sets VsProfilePrompt=never (the explicit Settings
      Apply button still works).
    .OUTPUTS
      PSCustomObject with Choice ('yes'|'no'|'cancel') and DontAskAgain (bool).
    #>
    param($State = $null, [string]$Profile = 'readme')
    if ($Profile -ne 'minimal' -and $Profile -ne 'readme') { $Profile = 'minimal' }
    $script:ExistingVsDialogChoice = 'no'
    $script:ExistingVsDialogDontAsk = $false
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'Modify the existing Visual Studio?'
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.ShowInTaskbar = $false
    $dialog.ClientSize = New-Object System.Drawing.Size(680, 330)
    $dialog.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $warning = New-Object System.Windows.Forms.Label
    if ($Profile -eq 'minimal') {
        $warning.Text = 'A Visual Studio 2026 installation already exists, but it is missing components the build needs. Modifying it will:' + "`r`n" + '  - add the missing C++ desktop workload / MSVC / Windows SDK / MFC components;' + "`r`n" + '  - download and install them (this can take 30+ minutes);' + "`r`n" + '  - request a reboot when it finishes.' + "`r`n`r`n" + 'The build cannot continue with the missing components unless they are added manually in the Visual Studio Installer.'
    } else {
        $warning.Text = 'A Visual Studio 2026 installation already exists, but it is missing components requested by the "Repository README parity" profile. Modifying it may:' + "`r`n" + '  - switch/update the installation to the Insiders channel;' + "`r`n" + '  - download and add several GB of components (30+ minutes);' + "`r`n" + '  - request a reboot when it finishes.' + "`r`n`r`n" + 'Only modify it if you want the README-parity setup.'
    }
    $warning.Location = New-Object System.Drawing.Point(12, 12)
    $warning.Size = New-Object System.Drawing.Size(656, 122)
    $warning.ForeColor = [System.Drawing.Color]::Firebrick
    [void]$dialog.Controls.Add($warning)

    $missing = New-Object System.Windows.Forms.Label
    $missing.Text = ''
    $missing.Location = New-Object System.Drawing.Point(12, 140)
    $missing.Size = New-Object System.Drawing.Size(656, 60)
    $missing.ForeColor = [System.Drawing.Color]::DimGray
    [void]$dialog.Controls.Add($missing)

    $dontAsk = New-Object System.Windows.Forms.CheckBox
    $dontAsk.Text = "Don't ask me again (never modify an existing install automatically; the Settings > Apply profile button still works)"
    $dontAsk.Location = New-Object System.Drawing.Point(12, 208)
    $dontAsk.Size = New-Object System.Drawing.Size(656, 42)
    [void]$dialog.Controls.Add($dontAsk)

    $yesButton = New-Object System.Windows.Forms.Button
    $yesButton.Text = 'Modify now and continue'
    $yesButton.Location = New-Object System.Drawing.Point(12, 282)
    $yesButton.Size = New-Object System.Drawing.Size(190, 32)
    [void]$dialog.Controls.Add($yesButton)

    $noButton = New-Object System.Windows.Forms.Button
    $noButton.Text = 'Continue without modifying'
    $noButton.Location = New-Object System.Drawing.Point(210, 282)
    $noButton.Size = New-Object System.Drawing.Size(214, 32)
    [void]$dialog.Controls.Add($noButton)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = 'Cancel'
    $cancelButton.Location = New-Object System.Drawing.Point(432, 282)
    $cancelButton.Size = New-Object System.Drawing.Size(236, 32)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    [void]$dialog.Controls.Add($cancelButton)

    $dialog.AcceptButton = $noButton
    $dialog.CancelButton = $cancelButton
    $script:ExistingVsDialogForm = $dialog
    if (-not $State) { $State = Get-ManagerVsProfileState -Profile $Profile }
    $missingLabel = 'Missing profile pieces: '
    if ($Profile -eq 'minimal') { $missingLabel = 'Missing build components: ' }
    $missing.Text = ($missingLabel + (Get-ManagerVsProfileMissingText -State $State))
    $yesButton.Add_Click({
            $script:ExistingVsDialogChoice = 'yes'
            if ($script:ExistingVsDialogForm) { $script:ExistingVsDialogForm.Close() }
        })
    $noButton.Add_Click({
            $script:ExistingVsDialogChoice = 'no'
            if ($script:ExistingVsDialogForm) { $script:ExistingVsDialogForm.Close() }
        })
    $cancelButton.Add_Click({
            $script:ExistingVsDialogChoice = 'cancel'
            if ($script:ExistingVsDialogForm) { $script:ExistingVsDialogForm.Close() }
        })
    try {
        $owner = $script:Ui['form']
        if ($owner) { [void]$dialog.ShowDialog($owner) } else { [void]$dialog.ShowDialog() }
    } finally {
        $script:ExistingVsDialogDontAsk = [bool]$dontAsk.Checked
        try { $dialog.Dispose() } catch { }
        $script:ExistingVsDialogForm = $null
    }
    return [pscustomobject]@{
        Choice        = $script:ExistingVsDialogChoice
        DontAskAgain  = $script:ExistingVsDialogDontAsk
    }
}

function Get-ManagerVsProfileState {
    <#
    .SYNOPSIS
      Visual Studio state (profile-aware when the engine's Prereqs.ps1 supports
      Get-VisualStudioState -Profile; feature-detected so an older Prereqs.ps1
      still works). Never throws; returns $null when detection is unavailable.
    #>
    param([string]$Profile = '')
    try {
        $command = Get-Command Get-VisualStudioState -ErrorAction SilentlyContinue
        $supportsProfile = $false
        if ($command -and $command.Parameters) { $supportsProfile = $command.Parameters.ContainsKey('Profile') }
        if ($supportsProfile -and ($Profile -eq 'minimal' -or $Profile -eq 'readme')) {
            return (Get-VisualStudioState -Profile $Profile)
        }
        return (Get-VisualStudioState)
    } catch {
        return $null
    }
}

function Get-ManagerVsProfileMissingText {
    <#
    .SYNOPSIS
      Renders the missing profile component list (strings or objects) from a
      feature-detected Visual Studio state object.
    #>
    param($State)
    if (-not $State) { return 'unknown (Visual Studio profile detection is not available).' }
    $parts = @()
    try {
        if (@($State.PSObject.Properties | ForEach-Object { $_.Name }) -contains 'ProfileMissing') {
            foreach ($item in @($State.ProfileMissing)) {
                if ($null -eq $item) { continue }
                if ($item -is [string]) { $parts += $item; continue }
                $label = ''
                try { if ($item.PSObject.Properties.Name -contains 'Id') { $label = [string]$item.Id } } catch { }
                if (-not $label) { try { if ($item.PSObject.Properties.Name -contains 'Name') { $label = [string]$item.Name } } catch { } }
                if (-not $label) { $label = [string]$item }
                if ($label) { $parts += $label }
            }
        }
    } catch { }
    if ($parts.Count -eq 0) { return 'none reported (only the overall C++ toolchain/SDK state is available).' }
    return ($parts -join ', ')
}

function Test-ExistingVsNeedsModification {
    <#
    .SYNOPSIS
      True when a Visual Studio install exists and is missing pieces of the
      selected profile or of the build requirements (based on the
      feature-detected Prereqs.ps1 state).
    #>
    param([string]$Profile = 'readme', $State = $null)
    if ($Profile -ne 'minimal' -and $Profile -ne 'readme') { $Profile = 'minimal' }
    $vsState = $State
    if (-not $vsState) { $vsState = Get-ManagerVsProfileState -Profile $Profile }
    if (-not $vsState) { return $false }
    if (-not [bool]$vsState.Found) { return $false }
    $names = @()
    try { $names = @($vsState.PSObject.Properties | ForEach-Object { $_.Name }) } catch { $names = @() }
    if (($names -contains 'ProfileComplete') -and ($names -contains 'ProfileMissing')) {
        if (-not [bool]$vsState.ProfileComplete) { return $true }
    }
    if ($names -contains 'Complete') { return (-not [bool]$vsState.Complete) }
    return (-not [bool]$vsState.Complete)
}

function Get-ManagerVsProfileEstimate {
    <#
    .SYNOPSIS
      Download/install estimate for a Visual Studio profile: the engine's
      Get-VisualStudioProfileEstimate when available, else a rough fallback so
      the UI still shows honest approximate numbers.
    #>
    param([string]$Profile)
    if ($Profile -ne 'minimal' -and $Profile -ne 'readme') { $Profile = 'minimal' }
    try {
        if (Get-Command Get-VisualStudioProfileEstimate -ErrorAction SilentlyContinue) {
            $estimate = Get-VisualStudioProfileEstimate -Profile $Profile
            if ($estimate) {
                $download = [long]0
                $install = [long]0
                $note = ''
                try { $download = [long]$estimate.DownloadMB } catch { }
                try { $install = [long]$estimate.InstallMB } catch { }
                try { $note = [string]$estimate.Note } catch { }
                return [pscustomobject]@{ DownloadMB = $download; InstallMB = $install; Note = $note }
            }
        }
    } catch { }
    if ($Profile -eq 'readme') {
        return [pscustomobject]@{ DownloadMB = [long]6500; InstallMB = [long]22000; Note = 'Rough fallback estimate: full README-parity workload set.' }
    }
    return [pscustomobject]@{ DownloadMB = [long]4500; InstallMB = [long]15000; Note = 'Rough fallback estimate: C++ desktop toolchain + Windows SDK.' }
}

function Get-EffectiveVsProfile {
    <#
    .SYNOPSIS
      The remembered profile, or the first-use question when it is unset.
      Cancel = use minimal for this run WITHOUT saving the choice.
    #>
    $profile = ''
    if ($script:Settings) { $profile = ([string]$script:Settings['VsProfile']).Trim() }
    if ($profile -eq 'minimal' -or $profile -eq 'readme') { return $profile }
    $choice = Show-VsProfileDialog
    if ($choice -eq 'cancel') {
        Write-ManagerEvent 'Visual Studio profile: using Minimal build-only for this run (choice not saved)'
        return 'minimal'
    }
    if ($script:Settings) { $script:Settings['VsProfile'] = $choice }
    Save-SettingsQuietly
    Write-ManagerEvent ('Visual Studio 2026 profile saved: ' + (Get-VsProfileDisplayName -Profile $choice))
    try { Update-VsProfileUiState } catch { }
    return $choice
}

function Resolve-PrerequisiteInstallOptions {
    <#
    .SYNOPSIS
      Resolves the profile for a prerequisite install, and (existing incomplete
      Visual Studio: missing build components for either profile, or missing
      README-parity pieces) asks for consent before modifying it.
    .OUTPUTS
      PSCustomObject with Aborted, AbortedReason, VsProfile, ModifyExistingVs
      and SkippedModification.
    #>
    param([switch]$ApplyExistingVs)
    $result = [pscustomobject]@{
        Aborted             = $false
        AbortedReason       = ''
        VsProfile           = 'minimal'
        ModifyExistingVs    = $false
        SkippedModification = $false
    }
    $result.VsProfile = Get-EffectiveVsProfile
    if ($ApplyExistingVs) {
        # Explicit Settings action: the user already saw and confirmed the warning.
        $result.ModifyExistingVs = $true
        return $result
    }
    $vsState = Get-ManagerVsProfileState -Profile $result.VsProfile
    if (-not (Test-ExistingVsNeedsModification -Profile $result.VsProfile -State $vsState)) { return $result }
    $buildReady = $true
    try {
        if (@($vsState.PSObject.Properties | ForEach-Object { $_.Name }) -contains 'Complete') { $buildReady = [bool]$vsState.Complete }
    } catch { }
    $profileLabel = Get-VsProfileDisplayName -Profile $result.VsProfile
    if (([string]$script:Settings['VsProfilePrompt']) -eq 'never') {
        if ($buildReady) {
            Write-ManagerEvent ('existing Visual Studio is missing "' + $profileLabel + '" pieces, but the modify prompt is disabled (Settings); continuing without modifying it')
            $result.SkippedModification = $true
        } else {
            $result.Aborted = $true
            $result.AbortedReason = 'The existing Visual Studio 2026 installation is missing components the build needs, but the "modify an existing Visual Studio" prompt is disabled. Repair it in the Visual Studio Installer (Settings > Modify), or re-enable the prompt on the Settings tab, then try again.'
            Write-ManagerEvent ('existing Visual Studio needs repair but the modify prompt is disabled (Settings): ' + $result.AbortedReason)
        }
        return $result
    }
    $answer = Show-ExistingVsModifyDialog -State $vsState -Profile $result.VsProfile
    if ($answer.DontAskAgain) {
        $script:Settings['VsProfilePrompt'] = 'never'
        Save-SettingsQuietly
        Write-ManagerEvent 'existing Visual Studio modification prompt disabled ("don''t ask me again"); the Settings > Apply profile button still works'
        try { Update-VsProfileUiState } catch { }
    }
    if ($answer.Choice -eq 'cancel') { $result.Aborted = $true; return $result }
    if ($answer.Choice -eq 'yes') { $result.ModifyExistingVs = $true; return $result }
    if ($buildReady) {
        $result.SkippedModification = $true
    } else {
        $result.Aborted = $true
        $result.AbortedReason = 'The existing Visual Studio 2026 installation is still missing components the build needs. Repair it in the Visual Studio Installer (Settings > Modify) and try again.'
    }
    return $result
}

function Invoke-VsProfileBeforeBuild {
    <#
    .SYNOPSIS
      Before a real build: when the remembered profile is the repository-README
      parity profile and an existing Visual Studio is missing profile pieces,
      ask before modifying it ("ask every time", unless the user unticked the
      Settings prompt). Returns $true to continue the build; $false to stop
      (either the user cancelled, or a consenting install/modify run was started
      and will chain back into the build when it finishes).
    #>
    if (-not $script:Settings) { return $true }
    $profile = ([string]$script:Settings['VsProfile']).Trim()
    if ($profile -ne 'readme') { return $true }
    $vsState = Get-ManagerVsProfileState -Profile 'readme'
    if (-not $vsState -or -not [bool]$vsState.Found) { return $true }
    if (-not (Test-ExistingVsNeedsModification -Profile 'readme' -State $vsState)) { return $true }
    if (([string]$script:Settings['VsProfilePrompt']) -eq 'never') {
        Write-ManagerEvent 'README-parity profile: the existing Visual Studio is missing profile pieces, but the modify prompt is disabled (Settings); continuing the build without modifying it'
        return $true
    }
    $answer = Show-ExistingVsModifyDialog -State $vsState -Profile 'readme'
    if ($answer.DontAskAgain) {
        $script:Settings['VsProfilePrompt'] = 'never'
        Save-SettingsQuietly
        Write-ManagerEvent 'existing Visual Studio modification prompt disabled ("don''t ask me again"); the Settings > Apply profile button still works'
        try { Update-VsProfileUiState } catch { }
    }
    if ($answer.Choice -eq 'cancel') { return $false }
    if ($answer.Choice -eq 'yes') {
        [void](Start-PrerequisiteInstallRun -ChainBuild -OptionsResolved -VsProfile 'readme' -ModifyExistingVs:$true)
        return $false
    }
    Write-ManagerEvent 'README-parity profile: continuing the build without modifying the existing Visual Studio'
    return $true
}

function Invoke-ApplyVsProfileToExisting {
    <#
    .SYNOPSIS
      Settings tab action: explicitly apply the chosen profile to an existing
      Visual Studio install. Always available, even when the automatic question
      has been disabled with "Don't ask me again".
    #>
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build or installation is already running.'; return }
    if (-not $script:Engine.EngineScript) { Show-ManagerError 'The build engine was not found. See the Settings tab / distribute windows\ together with pipeline\guest\.'; return }
    $profile = Get-EffectiveVsProfile
    $display = Get-VsProfileDisplayName -Profile $profile
    $estimateText = Get-VsProfileEstimateText -Profile $profile
    $message = "Apply the '" + $display + "' Visual Studio 2026 profile to the existing Visual Studio installation?" +
        "`r`n`r`nThis modifies the existing installation in place: it may switch/update to the Insiders channel, download several GB of components, take 30+ minutes and may request a reboot.`r`n`r`n" +
        $estimateText + "`r`n`r`nOnly continue if you intentionally want this. Continue?"
    if (-not (Confirm-ManagerAction -Message $message -Caption 'Apply Visual Studio profile')) { return }
    [void](Start-PrerequisiteInstallRun -ApplyExistingVs)
}

function Open-RepositoryReadme {
    $url = Get-RepositoryReadmeUrl
    Write-ManagerEvent ('opening the repository README: ' + $url)
    try {
        Start-Process -FilePath $url | Out-Null
    } catch {
        Show-ManagerError ('Could not open the repository README: ' + $_.Exception.Message)
    }
}

function Get-ManagerPrerequisiteRows {
    <#
    .SYNOPSIS
      Prerequisite rows, profile-aware when Prereqs.ps1 supports
      Get-PrerequisiteStatus -Profile (feature-detected).
    .PARAMETER BuildRequirementsOnly
      Use the minimal build-only profile for the pre-build gate: completeness of
      a larger IDE profile is asked separately (Invoke-VsProfileBeforeBuild), so
      an incomplete README-parity profile must not block or nag every build.
    #>
    param([switch]$BuildRequirementsOnly)
    $repoPath = ''
    $toolsDir = ''
    $profile = ''
    if ($script:Settings) {
        $repoPath = [string]$script:Settings['RepoPath']
        $toolsDir = [string]$script:Settings['ToolsDir']
        $profile = ([string]$script:Settings['VsProfile']).Trim()
    }
    if ($BuildRequirementsOnly) { $profile = 'minimal' }
    try {
        $command = Get-Command Get-PrerequisiteStatus -ErrorAction SilentlyContinue
        $supportsProfile = $false
        if ($command -and $command.Parameters) { $supportsProfile = $command.Parameters.ContainsKey('Profile') }
        if ($profile -and $supportsProfile) {
            return @(Get-PrerequisiteStatus -RepoPath $repoPath -ToolsDir $toolsDir -Profile $profile)
        }
    } catch { }
    return @(Get-PrerequisiteStatus -RepoPath $repoPath -ToolsDir $toolsDir)
}

function Start-GitHubDesktopInstallRun {
    <#
    .SYNOPSIS
      Optional Dependencies-tab action: install GitHub Desktop via the engine
      (-PrerequisitesOnly -InstallOptionalTools github_desktop). Never required
      and never installed automatically during a build.
    #>
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build or installation is already running.'; return $false }
    if (-not $script:Engine.EngineScript) { Show-ManagerError 'The build engine was not found.'; return $false }
    $row = $null
    foreach ($candidate in @($script:PrereqRows)) {
        if ($candidate -and [string]$candidate.Id -eq 'github_desktop') { $row = $candidate; break }
    }
    if ($row -and [string]$row.Status -eq 'present') {
        Show-ManagerInfo -Message ('GitHub Desktop is already installed (' + [string]$row.Version + '). Nothing to do.') -Caption 'GitHub Desktop (optional)'
        return $false
    }
    $sizeText = ''
    $spec = Get-ManagerPrerequisiteSpecById -Id 'github_desktop'
    if ($spec) {
        $sizeText = 'Approximate install: ' + (Format-MegabyteSize -Megabytes ([long]$spec.DownloadMB)) + ' download / ' + (Format-MegabyteSize -Megabytes ([long]$spec.InstallMB)) + ' installed. '
    }
    $message = "GitHub Desktop is optional: nothing in this build tool requires it, and it is never installed automatically during a build.`r`n`r`nInstall it now? This runs the build engine with -PrerequisitesOnly -InstallOptionalTools github_desktop (official GitHub installer; can take a few minutes). " + $sizeText
    if (-not (Confirm-ManagerAction -Message $message -Caption 'GitHub Desktop (optional)')) { return $false }
    return (Start-PrerequisiteInstallRun -InstallOptionalTools @('github_desktop'))
}

# ---------------------------------------------------------------------------
# Build orchestration
# ---------------------------------------------------------------------------
function Restart-ManagerElevated {
    $powerShell = Get-EnginePowerShellPath
    if (-not $powerShell) { Show-ManagerError 'Could not find powershell.exe to restart elevated.'; return $false }
    $scriptPath = Join-Path $script:WindowsDir 'M2TW-Build-Manager.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath)) { Show-ManagerError ('Manager script not found: ' + $scriptPath); return $false }
    $argumentLine = '-STA -NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $scriptPath
    try {
        Start-Process -FilePath $powerShell -ArgumentList $argumentLine -Verb RunAs | Out-Null
        Write-ManagerEvent 'launched an elevated copy of the manager; closing this window'
        if ($script:Ui['form']) { $script:Ui['form'].Close() }
        return $true
    } catch {
        Show-ManagerError ('Could not restart elevated: ' + $_.Exception.Message)
        return $false
    }
}

function Assert-ElevationForEngine {
    if (Test-IsElevatedSession) { return $true }
    $answer = Confirm-ManagerAction -Message ("The Windows build engine must run elevated (it installs prerequisites and builds).`r`n`r`nRestart the manager elevated now?") -Caption 'Administrator rights required'
    if (-not $answer) { return $false }
    return (Restart-ManagerElevated)
}

function Start-BuildUiRun {
    param([switch]$CheckOnly)
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build or installation is already running.'; return }
    if (-not $script:Engine.EngineScript) { Show-ManagerError 'The build engine was not found. See the Settings tab / distribute windows\ together with pipeline\guest\.'; return }
    if (-not (Assert-ElevationForEngine)) { return }
    Update-SettingsFromUi
    Save-SettingsQuietly
    if (-not $CheckOnly) {
        # Predicted-space guard: warn before a long build starts. Default is
        # cancel; continuing requires clicking "Build anyway" explicitly.
        $spacePlan = New-BuildSpacePlanFromUi
        $script:LastSpacePlan = $spacePlan
        Update-SpaceEstimateUi
        Write-ManagerEvent ('predicted build space: need ' + (Format-SpaceSize ([long]$spacePlan.RequiredBytes)) + ', free ' + (Format-SpaceSize ([long]$spacePlan.AvailableBytes)))
        if (-not $spacePlan.Ok) {
            Write-ManagerEvent ('WARNING: predicted disk-space shortfall of ' + (Format-SpaceSize ([long]$spacePlan.ShortfallBytes)) + ' - asking for confirmation')
            if (-not (Show-InsufficientSpaceDialog -Plan $spacePlan)) {
                Write-ManagerEvent 'build cancelled by the user because the predicted disk space is insufficient'
                Set-ManagerStatus 'Build cancelled (predicted insufficient disk space).'
                return
            }
            Write-ManagerEvent 'user chose "Build anyway" despite the predicted disk-space shortfall'
        }
    }
    if (-not $CheckOnly -and -not [bool]$script:Settings['SkipPrereqInstall']) {
        $go = Test-BuildPrerequisitesGate
        if (-not $go) { return }
    }
    if (-not $CheckOnly) {
        if (-not (Invoke-VsProfileBeforeBuild)) {
            Set-ManagerStatus 'Build stopped by the Visual Studio profile prompt.'
            return
        }
    }
    $sourcePlan = Get-SourcePlanFromUi -DryRun:$CheckOnly
    if (-not $sourcePlan) { Show-ManagerError 'Could not work out the source selection.'; return }
    if ($sourcePlan.NeedSourceMessage) {
        if ($CheckOnly) {
            Write-ManagerEvent ('dry run: source not prepared yet: ' + $sourcePlan.NeedSourceMessage)
            Set-ManagerStatus 'Dry run: source not prepared yet.'
        } else {
            Write-ManagerEvent ('build cancelled: source not ready: ' + $sourcePlan.NeedSourceMessage)
            Set-ManagerStatus 'Build cancelled: source not ready.'
        }
        Show-ManagerInfo -Message $sourcePlan.NeedSourceMessage -Caption 'Source not prepared yet'
        return
    }
    if ($sourcePlan.StageManagedClone) {
        # v0.0012: in managed branch mode every real Build fetches the latest
        # branch commit first, even when RepoPath\.git already exists. The
        # staging run chains to Start-BuildRun with the fetched HEAD commit.
        Write-ManagerEvent ('source plan: ' + $sourcePlan.Note)
        Start-SourceStageRun
        return
    }
    if ($sourcePlan.Note) { Write-ManagerEvent ('source plan: ' + $sourcePlan.Note) }
    Start-BuildRun -CheckOnly:$CheckOnly
}

function Test-BuildPrerequisitesGate {
    # Gate on what the build itself needs (minimal build-only toolchain): an
    # incomplete larger IDE profile is handled separately by
    # Invoke-VsProfileBeforeBuild so it neither blocks nor nags every build.
    $rows = @(Get-ManagerPrerequisiteRows -BuildRequirementsOnly)
    $script:PrereqRows = $rows
    $summary = Get-PrerequisiteSummary -Status $rows
    if ($summary.AllRequiredPresent) { return $true }
    $names = (@($summary.MissingRequired) | ForEach-Object { $_.Name }) -join ', '
    $profileLine = ''
    if ($script:Settings) {
        $currentProfile = ([string]$script:Settings['VsProfile']).Trim()
        if ($currentProfile) {
            $profileLine = 'Visual Studio profile: ' + (Get-VsProfileDisplayName -Profile $currentProfile) + ".`r`n`r`n"
        }
    }
    $message = ("Missing prerequisites: $names`r`n`r`n" + $profileLine + "Approximate download: $($summary.DownloadText)`r`nApproximate installed: $($summary.InstallText)`r`n`r`nYes = install the missing prerequisites first (elevated, can take 30-60 minutes), then continue building.`r`nNo = try to build with what is installed.`r`nCancel = stop.")
    try {
        $result = [System.Windows.Forms.MessageBox]::Show($message, 'Missing prerequisites', [System.Windows.Forms.MessageBoxButtons]::YesNoCancel, [System.Windows.Forms.MessageBoxIcon]::Warning)
    } catch { return $false }
    if ($result -eq [System.Windows.Forms.DialogResult]::Cancel) { return $false }
    if ($result -eq [System.Windows.Forms.DialogResult]::No) { return $true }
    $options = Resolve-PrerequisiteInstallOptions
    if ($options.Aborted) {
        Write-ManagerEvent 'prerequisite installation cancelled by the user (Visual Studio repair declined or prompt disabled)'
        if ($options.AbortedReason) { Show-ManagerInfo -Message $options.AbortedReason -Caption 'Visual Studio needs repair' }
        return $false
    }
    if ($options.SkippedModification) {
        # The existing Visual Studio is left alone (declined, or "don't ask
        # again" is active): continue the pending action, the build.
        Write-ManagerEvent 'existing Visual Studio will not be modified; continuing to build with the installed toolchain'
        Set-ManagerStatus 'Continuing without modifying Visual Studio.'
        return $true
    }
    [void](Start-PrerequisiteInstallRun -ChainBuild -OptionsResolved -VsProfile $options.VsProfile -ModifyExistingVs:$options.ModifyExistingVs)
    return $false
}

function Start-PrerequisiteInstallRun {
    param(
        [switch]$ChainBuild,
        [string[]]$InstallOptionalTools = @(),
        [switch]$ApplyExistingVs,
        [switch]$OptionsResolved,
        [string]$VsProfile = '',
        [bool]$ModifyExistingVs = $false
    )
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build or installation is already running.'; return $false }
    if (-not $script:Engine.EngineScript) { Show-ManagerError 'The build engine was not found.'; return $false }
    if (-not (Assert-ElevationForEngine)) { return $false }
    Update-SettingsFromUi
    Save-SettingsQuietly
    if (-not $OptionsResolved) {
        $options = Resolve-PrerequisiteInstallOptions -ApplyExistingVs:$ApplyExistingVs
        if ($options.Aborted) {
            Write-ManagerEvent 'prerequisite installation cancelled by the user (Visual Studio repair declined or prompt disabled)'
            if ($options.AbortedReason) { Show-ManagerInfo -Message $options.AbortedReason -Caption 'Visual Studio needs repair' }
            Set-ManagerStatus 'Prerequisite installation cancelled.'
            return $false
        }
        $VsProfile = [string]$options.VsProfile
        $ModifyExistingVs = [bool]$options.ModifyExistingVs
    }
    if (-not $VsProfile) { $VsProfile = 'minimal' }
    $optionalTools = @()
    foreach ($tool in @($InstallOptionalTools)) {
        $toolName = ([string]$tool).Trim()
        if ($toolName) { $optionalTools += $toolName }
    }
    $isOptional = ($optionalTools.Count -gt 0)
    $name = 'prerequisites'
    $statusText = 'Installing prerequisites (this can take 30-60 minutes)...'
    $eventText = 'installing/verifying prerequisites with the build engine (-PrerequisitesOnly)'
    if ($isOptional) {
        $name = 'optional-tools'
        $statusText = ('Installing optional tool(s): ' + ($optionalTools -join ', ') + '...')
        $eventText = ('installing optional tool(s) with the build engine (-PrerequisitesOnly -InstallOptionalTools ' + ($optionalTools -join ',') + ')')
    }
    $logDirectory = Get-ManagerLogDirectory
    $reportPath = [IO.Path]::Combine($logDirectory, ('preflight-' + $name + '-' + (New-RunId) + '.json'))
    $logPaths = New-ManagedProcessLogPaths -Name $name -LogDirectory $logDirectory
    try {
        # Feature-detection: a newer windows\lib\Prereqs.ps1 forwards the profile
        # switches itself; with the older helper the manager appends them.
        $installArgumentsCommand = Get-Command New-PrerequisiteInstallArguments -ErrorAction SilentlyContinue
        $supportsProfileArguments = $false
        if ($installArgumentsCommand -and $installArgumentsCommand.Parameters) {
            $supportsProfileArguments = $installArgumentsCommand.Parameters.ContainsKey('VsProfile')
        }
        if ($supportsProfileArguments) {
            $arguments = @(New-PrerequisiteInstallArguments -ProvisionScript $script:Engine.EngineScript `
                -RepoPath ([string]$script:Settings['RepoPath']) -PipelineRoot ([string]$script:Settings['PipelineRoot']) `
                -ToolsDir ([string]$script:Settings['ToolsDir']) -DownloadCache ([string]$script:Settings['DownloadCache']) `
                -VsChannel ([string]$script:Settings['VsChannel']) -VsProfile $VsProfile -ModifyExistingVs:$ModifyExistingVs `
                -InstallOptionalTools $optionalTools -PreflightReportPath $reportPath)
        } else {
            $arguments = @(New-PrerequisiteInstallArguments -ProvisionScript $script:Engine.EngineScript `
                -RepoPath ([string]$script:Settings['RepoPath']) -PipelineRoot ([string]$script:Settings['PipelineRoot']) `
                -ToolsDir ([string]$script:Settings['ToolsDir']) -DownloadCache ([string]$script:Settings['DownloadCache']) `
                -VsChannel ([string]$script:Settings['VsChannel']) -PreflightReportPath $reportPath)
            $arguments = @(Add-ProvisionerProfileArguments -Arguments $arguments -VsProfile $VsProfile -ModifyExistingVs $ModifyExistingVs -InstallOptionalTools $optionalTools)
        }
        $runner = Start-EngineScriptProcess -Name $name -ScriptPath $script:Engine.EngineScript -ScriptArguments $arguments `
            -StdOutPath $logPaths.StdOutPath -StdErrPath $logPaths.StdErrPath -WorkingDirectory $script:WindowsDir `
            -Environment @{ GIT_TERMINAL_PROMPT = '0' } `
            -Tag @{
                Kind = 'prereqs'; ReportPath = $reportPath; ThenBuild = [bool]$ChainBuild
                VsProfile = $VsProfile; ModifyExistingVs = [bool]$ModifyExistingVs; InstallOptionalTools = $optionalTools
            }
    } catch {
        Show-ManagerError ('Could not start the prerequisite installer: ' + $_.Exception.Message)
        return $false
    }
    Write-ManagerEvent $eventText
    Write-ManagerEvent ('Visual Studio profile for this install: ' + (Get-VsProfileDisplayName -Profile $VsProfile) + $(if ($ModifyExistingVs) { ' (existing install modification was approved)' } else { '' }))
    Set-ActiveRunner -Runner $runner -StatusText $statusText
    return $true
}

function Start-SourceStageRun {
    param([switch]$ThenCheckOnly)
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build or installation is already running.'; return }
    if ((Get-UiSourceMode) -eq 'branch' -and (Get-UiSourceRepoMode) -eq 'local') {
        Show-ManagerError 'The local clone mode never fetches or updates the repository: you own that clone. Switch to the managed branch mode if you want the tool to update it.'
        return
    }
    $git = Find-PrereqCommandPath -Name 'git.exe' -Fallbacks @('C:\Program Files\Git\cmd\git.exe')
    if (-not $git) {
        Show-ManagerError 'Git is not installed, so the managed clone cannot be fetched. Use the zip/folder source or your own local clone, or install the prerequisites first. (GitHub Desktop is optional and never required.)'
        return
    }
    $branch = ''
    if ($script:Ui['cmbBranch']) { $branch = ([string]$script:Ui['cmbBranch'].Text).Trim() }
    if (-not $branch -and $script:Settings) { $branch = [string]$script:Settings['SourceBranch'] }
    if (-not $branch) { Show-ManagerError 'Choose a branch (or refresh the branch list) first.'; return }
    $settings = $script:Settings
    $repoPath = [string]$settings['RepoPath']
    if (-not $repoPath) { Show-ManagerError 'The repository path (Settings tab) is empty.'; return }
    $logDirectory = Get-ManagerLogDirectory
    $stageScript = [IO.Path]::Combine($logDirectory, ('stage-source-' + (New-RunId) + '.ps1'))
    Set-Content -LiteralPath $stageScript -Value (New-SourceStageScriptText) -Encoding UTF8
    # v0.0028: a selected LOCAL branch (in the tool-managed branch repository)
    # is staged from BranchRepoPath; any other branch from SourceRepoUrl.
    $effectiveRepoUrl = [string]$settings['SourceRepoUrl']
    $localBranch = $false
    $branchRepoPath = ([string]$settings['BranchRepoPath']).Trim()
    if ($branchRepoPath) {
        try {
            $localBranches = @(Get-LocalBranches -GitExe $git -BranchRepoPath $branchRepoPath)
            foreach ($entry in $localBranches) {
                if ([string]::Equals([string]$entry.Name, $branch, [StringComparison]::OrdinalIgnoreCase)) { $localBranch = $true; break }
            }
        } catch { $localBranch = $false }
    }
    if ($localBranch) { $effectiveRepoUrl = $branchRepoPath }
    $arguments = @(New-SourceStageArgumentList -GitExe $git -RepoPath $repoPath -RepoUrl $effectiveRepoUrl -Branch $branch -Force:([bool]$settings['ForceSourceCopy']))
    $logPaths = New-ManagedProcessLogPaths -Name 'stage' -LogDirectory $logDirectory
    try {
        $runner = Start-EngineScriptProcess -Name 'stage' -ScriptPath $stageScript -ScriptArguments $arguments `
            -StdOutPath $logPaths.StdOutPath -StdErrPath $logPaths.StdErrPath -WorkingDirectory $script:WindowsDir `
            -Environment @{ GIT_TERMINAL_PROMPT = '0' } `
            -Tag @{ Kind = 'stage'; ThenBuild = $true; ThenCheckOnly = [bool]$ThenCheckOnly; Branch = $branch; RepoPath = $repoPath }
    } catch {
        Show-ManagerError ('Could not start the source staging step: ' + $_.Exception.Message)
        return
    }
    if ($localBranch) {
        Write-ManagerEvent ('updating the managed clone: fetching LOCAL branch ' + $branch + ' from ' + $branchRepoPath + ' -> ' + $repoPath)
        Set-ActiveRunner -Runner $runner -StatusText ('Fetching local branch ' + $branch + ' (source update before build)...')
    } else {
        Write-ManagerEvent ('updating the managed clone: fetching the latest ' + $branch + ' commit -> ' + $repoPath)
        Set-ActiveRunner -Runner $runner -StatusText ('Fetching the latest ' + $branch + ' commit (source update before build)...')
    }
}

function Start-BuildRun {
    param([switch]$CheckOnly, [string]$Commit = '')
    Update-SettingsFromUi
    $uiConfig = Get-UiConfigValue
    # v0.0013: pass every configuration to the engine truthfully. The engine
    # resolves Fast/Bench to the native zip packager in its preflight.
    $engineConfig = $uiConfig
    $target = Get-UiTargetValue
    $runId = New-RunId
    $logDirectory = Get-ManagerLogDirectory
    $reportPath = [IO.Path]::Combine($logDirectory, ('preflight-build-' + $runId + '.json'))
    $settings = $script:Settings
    $sourceMode = [string]$settings['SourceMode']
    if ($sourceMode -eq 'zip' -and -not $settings['SourceZip']) { Show-ManagerError 'Choose a source zip file first (Build tab).'; return }
    if ($sourceMode -eq 'folder' -and -not $settings['SourceDir']) { Show-ManagerError 'Choose a source folder first (Build tab).'; return }
    if ($sourceMode -eq 'branch' -and [string]$settings['SourceRepoMode'] -eq 'local') {
        if (-not [string]$settings['LocalClonePath']) { Show-ManagerError 'Choose your local clone folder first (Build tab: Local clone...).'; return }
    }
    $arguments = @(New-BuildEngineArgumentList -Settings $settings -UiConfig $uiConfig -Target $target -RunId $runId -ReportPath $reportPath -CheckOnly:$CheckOnly -Commit $Commit)
    $name = 'build'
    if ($CheckOnly) { $name = 'check' }
    $logPaths = New-ManagedProcessLogPaths -Name $name -LogDirectory $logDirectory
    try {
        $runner = Start-EngineScriptProcess -Name $name -ScriptPath $script:Engine.EngineScript -ScriptArguments $arguments `
            -StdOutPath $logPaths.StdOutPath -StdErrPath $logPaths.StdErrPath -WorkingDirectory $script:WindowsDir `
            -Environment @{ GIT_TERMINAL_PROMPT = '0' } `
            -Tag @{
                Kind = $name; RunId = $runId; Config = $engineConfig; UiConfig = $uiConfig
                Target = $target; ReportPath = $reportPath; Commit = $Commit; VsProfile = [string]$settings['VsProfile']
            }
    } catch {
        Show-ManagerError ('Could not start the build engine: ' + $_.Exception.Message)
        return
    }
    $script:LastRunId = $runId
    if ($Commit) { Write-ManagerEvent ('building the fetched managed-clone commit: ' + $Commit) }
    if ($CheckOnly) {
        Write-ManagerEvent ('dry run (readiness check, nothing is installed or built): run ' + $runId)
        Set-ActiveRunner -Runner $runner -StatusText 'Checking build readiness...'
    } else {
        Write-ManagerEvent ('build started: run ' + $runId + ', config ' + $engineConfig + ', target ' + $target + ', ui config ' + $uiConfig + $(if ($uiConfig -eq 'Fast' -or $uiConfig -eq 'Bench') { ' (native zip packager: <GAME>-' + $uiConfig + '.zip)' } else { '' }))
        Set-ActiveRunner -Runner $runner -StatusText ('Building (' + $engineConfig + ', target ' + $target + ')...')
    }
}

function Set-ActiveRunner {
    param($Runner, [string]$StatusText)
    $script:ActiveRunner = $Runner
    Set-ManagerRunningUi -StatusText $StatusText
    $processId = 'unknown'
    try { $processId = [string]$Runner.Process.Id } catch { }
    Write-ManagerEvent ('started ' + $Runner.Name + ' (PID ' + $processId + ')')
    Write-ManagerEvent ('command: ' + $Runner.FilePath + ' ' + $Runner.ArgumentString)
    if ($script:Timer) { $script:Timer.Start() }
}

# ---------------------------------------------------------------------------
# Local branches (v0.0028): Branches tab, catalog refresh, create + auto-merge
# ---------------------------------------------------------------------------
function Get-ManagerGitExe {
    return (Find-PrereqCommandPath -Name 'git.exe' -Fallbacks @('C:\Program Files\Git\cmd\git.exe'))
}

function Get-ManagerBranchRepoPath {
    if ($script:Settings) { return ([string]$script:Settings['BranchRepoPath']).Trim() }
    return ''
}

function Get-ManagerGhExe {
    # GitHub CLI is optional: only used for PR titles/markers in descriptions.
    return (Find-PrereqCommandPath -Name 'gh.exe' -Fallbacks @('C:\Program Files\GitHub CLI\gh.exe', 'C:\Program Files (x86)\GitHub CLI\gh.exe'))
}

function Test-BranchValueInList {
    param([string]$Value, [string[]]$Values = @())
    foreach ($item in @($Values)) {
        if ([string]::Equals([string]$item, $Value, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Set-BranchComboBoxValues {
    param($ComboBox, [string[]]$Values = @(), [string]$Preferred = '')
    if (-not $ComboBox) { return }
    $current = ([string]$ComboBox.Text).Trim()
    $ComboBox.Items.Clear()
    foreach ($value in @($Values)) { [void]$ComboBox.Items.Add([string]$value) }
    $selection = ''
    if ($current -and (Test-BranchValueInList -Value $current -Values @($Values))) { $selection = $current }
    elseif ($Preferred -and (Test-BranchValueInList -Value $Preferred -Values @($Values))) { $selection = $Preferred }
    elseif (@($Values).Count -gt 0) { $selection = [string]$Values[0] }
    # DropDownList combos must be driven by SelectedIndex: assigning .Text to a
    # value that is not in the list (including '' on an empty list) throws.
    if ($ComboBox.DropDownStyle -eq [System.Windows.Forms.ComboBoxStyle]::DropDownList) {
        if (-not $selection) { $ComboBox.SelectedIndex = -1; return }
        $index = -1
        for ($i = 0; $i -lt $ComboBox.Items.Count; $i++) {
            if ([string]::Equals([string]$ComboBox.Items[$i], $selection, [StringComparison]::OrdinalIgnoreCase)) { $index = $i; break }
        }
        if ($index -ge 0) { $ComboBox.SelectedIndex = $index }
        return
    }
    $ComboBox.Text = $selection
}

function Get-CheckedListValues {
    param($List)
    $values = @()
    if (-not $List) { return @() }
    for ($i = 0; $i -lt $List.Items.Count; $i++) {
        if ($List.GetItemChecked($i)) { $values += [string]$List.Items[$i] }
    }
    return @($values)
}

function Set-BranchCheckedList {
    param($List, [string[]]$Values = @(), [string[]]$Checked = @())
    if (-not $List) { return }
    $keep = @($Checked)
    $List.Items.Clear()
    foreach ($value in @($Values)) {
        $index = $List.Items.Add([string]$value)
        foreach ($item in $keep) {
            if ([string]::Equals([string]$item, [string]$value, [StringComparison]::OrdinalIgnoreCase)) {
                $List.SetItemChecked($index, $true)
                break
            }
        }
    }
}

function Get-ManagerLocalBranches {
    $git = Get-ManagerGitExe
    $branchRepo = Get-ManagerBranchRepoPath
    if (-not $git -or -not $branchRepo) { return @() }
    try { return @(Get-LocalBranches -GitExe $git -BranchRepoPath $branchRepo) }
    catch { return @() }
}

function Update-BranchSourceChecklists {
    $catalog = $script:BranchCatalog
    if (-not $catalog) { $catalog = @{ Local = @(); Remote = @() } }
    $localNames = @()
    foreach ($entry in @($catalog.Local)) { $localNames += [string]$entry.Name }
    $remoteNames = @()
    foreach ($entry in @($catalog.Remote)) { $remoteNames += [string]$entry.Name }
    $all = @()
    foreach ($name in $localNames) { $all += $name }
    foreach ($name in $remoteNames) { $all += ('origin/' + $name) }
    if ($script:Ui['clbNewBranchMerge']) {
        $keep = @(Get-CheckedListValues -List $script:Ui['clbNewBranchMerge'])
        Set-BranchCheckedList -List $script:Ui['clbNewBranchMerge'] -Values $all -Checked $keep
    }
    if ($script:Ui['clbMergeSources']) {
        $target = ''
        if ($script:Ui['cmbMergeTarget']) { $target = ([string]$script:Ui['cmbMergeTarget'].Text).Trim() }
        $values = @()
        foreach ($value in $all) {
            $plain = $value
            if ($plain.StartsWith('origin/')) { $plain = $plain.Substring(7) }
            if ($target -and [string]::Equals($plain, $target, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $values += $value
        }
        $keep = @(Get-CheckedListValues -List $script:Ui['clbMergeSources'])
        Set-BranchCheckedList -List $script:Ui['clbMergeSources'] -Values $values -Checked $keep
    }
    if ($script:Ui['clbRemoteMergeSources']) {
        # Remote -> remote merge: sources are remote branch names (plain); the
        # selected target is excluded.
        $remoteTarget = ''
        if ($script:Ui['cmbRemoteMergeTarget']) { $remoteTarget = ([string]$script:Ui['cmbRemoteMergeTarget'].Text).Trim() }
        $remoteValues = @()
        foreach ($name in $remoteNames) {
            if ($remoteTarget -and [string]::Equals($name, $remoteTarget, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $remoteValues += $name
        }
        $keep = @(Get-CheckedListValues -List $script:Ui['clbRemoteMergeSources'])
        Set-BranchCheckedList -List $script:Ui['clbRemoteMergeSources'] -Values $remoteValues -Checked $keep
    }
}

function Get-BranchDescriptionForDisplay {
    param($Entry)
    $description = ''
    if ($Entry) { $description = ([string]$Entry.Description).Trim() }
    if (-not $description -and $Entry) { $description = ([string]$Entry.Subject).Trim() }
    if (-not $description) { $description = '(no description)' }
    $single = ($description -replace '\s+', ' ').Trim()
    if ($single.Length -gt 90) { $single = $single.Substring(0, 87) + '...' }
    return $single
}

function Get-BranchEntryByIndex {
    param([string]$Kind, [int]$Index)
    $catalog = $script:BranchCatalog
    if (-not $catalog -or $Index -lt 0) { return $null }
    if ($Kind -eq 'remote') { $list = @($catalog.Remote) } else { $list = @($catalog.Local) }
    if ($Index -ge $list.Count) { return $null }
    return $list[$Index]
}

function Update-BranchDetailsLabel {
    <#
    .SYNOPSIS
      Shows the selected branch's full description (with source), automatic
      commit summary, local note and GitHub PR info (remote branches).
    #>
    if (-not $script:Ui['lblBranchDetails']) { return }
    $label = $script:Ui['lblBranchDetails']
    $kind = [string]$script:BranchDetailsWhich
    if ($kind -ne 'remote') { $kind = 'local' }
    $index = -1
    if ($kind -eq 'remote' -and $script:Ui['lstRemoteBranches']) { $index = [int]$script:Ui['lstRemoteBranches'].SelectedIndex }
    elseif ($script:Ui['lstLocalBranches']) { $index = [int]$script:Ui['lstLocalBranches'].SelectedIndex }
    $entry = Get-BranchEntryByIndex -Kind $kind -Index $index
    if (-not $entry) {
        if ($script:Ui['lstLocalBranches'] -and [int]$script:Ui['lstLocalBranches'].SelectedIndex -ge 0) {
            $kind = 'local'
            $entry = Get-BranchEntryByIndex -Kind 'local' -Index ([int]$script:Ui['lstLocalBranches'].SelectedIndex)
        }
        if (-not $entry -and $script:Ui['lstRemoteBranches'] -and [int]$script:Ui['lstRemoteBranches'].SelectedIndex -ge 0) {
            $kind = 'remote'
            $entry = Get-BranchEntryByIndex -Kind 'remote' -Index ([int]$script:Ui['lstRemoteBranches'].SelectedIndex)
        }
    }
    if (-not $entry) {
        $label.Text = 'Select a local or remote branch to see its description, commit summary and GitHub PR info.'
        return
    }
    $source = [string]$entry.DescriptionSource
    if (-not $source) { $source = 'none' }
    $description = ([string]$entry.Description -replace "`r?`n", ' ').Trim()
    if (-not $description) { $description = '(no description)' }
    $lines = @()
    if ($kind -eq 'remote') {
        $lines += ('Remote branch ''{0}'' — description ({1}): {2}' -f [string]$entry.Name, $source, $description)
        if ([string]$entry.DescriptionFile) { $lines += ('Description file: ' + [string]$entry.DescriptionFile) }
        if ([string]$entry.Note) { $lines += ('Local note: ' + [string]$entry.Note) }
        if ([string]$entry.Subject) { $lines += ('Commit: {0} — {1} ({2})' -f [string]$entry.Short, [string]$entry.Subject, [string]$entry.Author) }
        else { $lines += ('Commit: {0} (summary unavailable)' -f [string]$entry.Short) }
        if ($entry.Pr) {
            $draft = ''
            if ([bool]$entry.Pr.is_draft) { $draft = ' draft' }
            $lines += ('GitHub PR #{0} ({1}{2}): {3}' -f [int]$entry.Pr.number, [string]$entry.Pr.state, $draft, [string]$entry.Pr.title)
            $lines += ('  ' + [string]$entry.Pr.url)
        } elseif ($script:BranchCatalog -and [string]$script:BranchCatalog['PrError']) {
            $lines += ('GitHub PR: unavailable (' + [string]$script:BranchCatalog['PrError'] + ')')
        } else {
            $lines += 'GitHub PR: none found for this branch.'
        }
    } else {
        $lines += ('Local branch ''{0}'' — description ({1}): {2}' -f [string]$entry.Name, $source, $description)
        if ([string]$entry.DescriptionFile) { $lines += ('Description file: ' + [string]$entry.DescriptionFile) }
        if ([string]$entry.Note) { $lines += ('Local note: ' + [string]$entry.Note) }
        if ([string]$entry.Subject) { $lines += ('Commit: {0} — {1} ({2})' -f [string]$entry.Short, [string]$entry.Subject, [string]$entry.Author) }
        else { $lines += ('Commit: {0}' -f [string]$entry.Short) }
    }
    $label.Text = ($lines -join "`r`n")
}

function Set-BranchTabLists {
    param([object[]]$Local = @(), [object[]]$Remote = @())
    $localNames = @()
    foreach ($entry in @($Local)) { $localNames += [string]$entry.Name }
    $remoteNames = @()
    foreach ($entry in @($Remote)) { $remoteNames += [string]$entry.Name }
    # Indexes used by the selection actions (ListBox items are display text).
    $script:BranchLocalNames = @($localNames)
    $script:BranchRemoteNames = @($remoteNames)
    if ($script:Ui['lstLocalBranches']) {
        $list = $script:Ui['lstLocalBranches']
        $list.Items.Clear()
        foreach ($entry in @($Local)) {
            [void]$list.Items.Add(('{0}  {1}  {2}' -f [string]$entry.Name, [string]$entry.Short, (Get-BranchDescriptionForDisplay -Entry $entry)))
        }
    }
    if ($script:Ui['lstRemoteBranches']) {
        $list = $script:Ui['lstRemoteBranches']
        $list.Items.Clear()
        foreach ($entry in @($Remote)) {
            [void]$list.Items.Add(('{0}  {1}  {2}' -f [string]$entry.Name, [string]$entry.Short, (Get-BranchDescriptionForDisplay -Entry $entry)))
        }
    }
    $baseValues = @()
    foreach ($name in $localNames) { $baseValues += $name }
    foreach ($name in $remoteNames) { $baseValues += ('origin/' + $name) }
    if ($script:Ui['cmbNewBranchBase']) {
        $preferredBase = ''
        if (Test-BranchValueInList -Value '2022' -Values $baseValues) { $preferredBase = '2022' }
        elseif (Test-BranchValueInList -Value 'origin/2022' -Values $baseValues) { $preferredBase = 'origin/2022' }
        elseif ($script:Settings) { $preferredBase = [string]$script:Settings['SourceBranch'] }
        Set-BranchComboBoxValues -ComboBox $script:Ui['cmbNewBranchBase'] -Values $baseValues -Preferred $preferredBase
    }
    if ($script:Ui['cmbMergeTarget']) {
        Set-BranchComboBoxValues -ComboBox $script:Ui['cmbMergeTarget'] -Values $localNames -Preferred ''
    }
    if ($script:Ui['cmbRemoteMergeTarget']) {
        Set-BranchComboBoxValues -ComboBox $script:Ui['cmbRemoteMergeTarget'] -Values $remoteNames -Preferred ''
    }
    Update-BranchSourceChecklists
    Update-BranchDetailsLabel
}

function Update-BranchTabLocalOnly {
    $local = @(Get-ManagerLocalBranches)
    $remote = @()
    if ($script:BranchCatalog -and $script:BranchCatalog.ContainsKey('Remote')) { $remote = @($script:BranchCatalog.Remote) }
    $prError = ''
    if ($script:BranchCatalog -and $script:BranchCatalog.ContainsKey('PrError')) { $prError = [string]$script:BranchCatalog['PrError'] }
    $script:BranchCatalog = @{ Local = @($local); Remote = @($remote); RemoteError = ''; PrError = $prError; Loaded = $false }
    Set-BranchTabLists -Local @($local) -Remote @($remote)
}

function Update-ManagerBranchCatalog {
    param(
        [object[]]$Local = @(),
        [object[]]$Remote = @(),
        [string]$RemoteErrorText = '',
        [string]$PrErrorText = '',
        [bool]$Loaded = $true
    )
    $local = @($Local)
    $remote = @($Remote)
    $remoteError = [string]$RemoteErrorText
    $prError = [string]$PrErrorText
    $localNames = @()
    foreach ($entry in @($local)) { $localNames += [string]$entry.Name }
    $remoteNames = @()
    foreach ($entry in @($remote)) { $remoteNames += [string]$entry.Name }
    $script:BranchCatalog = @{ Local = @($local); Remote = @($remote); RemoteError = $remoteError; PrError = $prError; Loaded = $Loaded }
    $names = @(Get-BranchCatalogNames -LocalNames $localNames -RemoteNames $remoteNames)
    if ($script:Settings) {
        $script:Settings['BranchList'] = $names
        Save-SettingsQuietly
    }
    # Build tab combo: plain names (local wins over a same-named remote branch).
    $pending = [string]$script:PendingSelectBranch
    $script:PendingSelectBranch = ''
    $preferred = ''
    if ($pending) { $preferred = $pending }
    elseif ($script:Settings) { $preferred = [string]$script:Settings['SourceBranch'] }
    if ($script:Ui['cmbBranch']) {
        Set-BranchComboBoxValues -ComboBox $script:Ui['cmbBranch'] -Values $names -Preferred $preferred
    }
    Set-BranchTabLists -Local @($local) -Remote @($remote)
    $described = 0
    foreach ($entry in @($local)) { if ([string]$entry.Description) { $described++ } }
    foreach ($entry in @($remote)) { if ([string]$entry.Description) { $described++ } }
    $prCount = 0
    foreach ($entry in @($remote)) { if ($entry.Pr) { $prCount++ } }
    if ($script:Ui['lblBranchCatalogInfo']) {
        $info = ('Local branches in {0}; {1} remote branch(es) from {2}; {3} described; {4} with GitHub PR info.' -f (Get-ManagerBranchRepoPath), @($remote).Count, [string]$script:Settings['SourceRepoUrl'], $described, $prCount)
        if ($remoteError) {
            $detail = $remoteError
            if ($detail.Length -gt 140) { $detail = $detail.Substring(0, 137) + '...' }
            $info += (' Remote warning: ' + $detail)
        }
        if ($prError) {
            $detail = $prError
            if ($detail.Length -gt 120) { $detail = $detail.Substring(0, 117) + '...' }
            $info += (' PR warning: ' + $detail)
        }
        $script:Ui['lblBranchCatalogInfo'].Text = $info
    }
    $summary = ('{0} local, {1} remote branch(es); {2} described.' -f @($local).Count, @($remote).Count, $described)
    if ($prCount -gt 0) { $summary += (' {0} GitHub PR(s).' -f $prCount) }
    if ($remoteError) { $summary = 'Remote branches unavailable; ' + $summary }
    if ($prError) { $summary += ' PR info unavailable.' }
    if ($script:Ui['lblBranchTabStatus']) { $script:Ui['lblBranchTabStatus'].Text = $summary }
    return [pscustomobject]@{
        Local = @($local)
        Remote = @($remote)
        RemoteError = $remoteError
        PrError = $prError
        Names = @($names)
        Described = $described
        PrCount = $prCount
    }
}

function Start-BranchCreateAction {
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build, installation or branch operation is already running.'; return }
    if (-not $script:Settings) { return }
    $name = ''
    if ($script:Ui['txtNewBranchName']) { $name = ([string]$script:Ui['txtNewBranchName'].Text).Trim() }
    if (-not $name) { Show-ManagerError 'Enter a name for the new local branch.'; return }
    if (-not (Test-BranchNameValid -Name $name)) {
        Show-ManagerError ("Invalid branch name: $name. Use [A-Za-z0-9._/-], no '..', no leading '-'/'.'/'/', no trailing '/', and not HEAD.")
        return
    }
    $base = ''
    if ($script:Ui['cmbNewBranchBase']) { $base = ([string]$script:Ui['cmbNewBranchBase'].Text).Trim() }
    if (-not $base) { Show-ManagerError 'Choose a base branch for the new local branch (press "Refresh branches" if the list is empty).'; return }
    $merge = @(Get-CheckedListValues -List $script:Ui['clbNewBranchMerge'])
    foreach ($source in @($merge)) {
        if ([string]::Equals([string]$source, $name, [StringComparison]::OrdinalIgnoreCase)) {
            Show-ManagerError ("Cannot merge the new branch '$name' into itself; untick it in the source list."); return
        }
    }
    $git = Get-ManagerGitExe
    if (-not $git) { Show-ManagerError 'Git is not installed, so local branches cannot be created. Install the prerequisites first.'; return }
    Update-SettingsFromUi
    Save-SettingsQuietly
    $branchRepo = Get-ManagerBranchRepoPath
    if (-not $branchRepo) { Show-ManagerError 'The local branch repository path (Branches tab) is empty.'; return }
    $branchOps = [IO.Path]::Combine($script:WindowsDir, 'lib', 'BranchOps.ps1')
    if (-not (Test-Path -LiteralPath $branchOps)) { Show-ManagerError ('Branch helper not found: ' + $branchOps); return }
    $pushNew = $false
    if ($script:Ui['chkPushNewBranch']) { $pushNew = [bool]$script:Ui['chkPushNewBranch'].Checked }
    if ($pushNew) {
        $remoteUrl = [string]$script:Settings['SourceRepoUrl']
        $mergePart = ''
        if (@($merge).Count -gt 0) { $mergePart = (' (merging ' + (@($merge) -join ', ') + ')') }
        $ok = Confirm-ManagerAction -Message ("Create local branch '$name' from '$base'$mergePart AND create the remote branch '$name' on:`r`n$remoteUrl`r`n`r`nThe push is fast-forward only and never force-pushes. If the push fails, the local branch is kept and the remote branch is not created. Continue?") -Caption 'Create remote branch?'
        if (-not $ok) { Set-ManagerStatus 'Create cancelled.'; return }
    }
    $logDirectory = Get-ManagerLogDirectory
    $logPaths = New-ManagedProcessLogPaths -Name 'branch-create' -LogDirectory $logDirectory
    $arguments = @('-Operation', 'create', '-GitExe', $git, '-BranchRepoPath', $branchRepo, '-RepoUrl', ([string]$script:Settings['SourceRepoUrl']), '-Name', $name, '-Base', $base)
    # One -Merge value, comma-separated: BranchOps.ps1 splits it (a repeated
    # named parameter would not bind reliably for a [string[]] parameter).
    if (@($merge).Count -gt 0) { $arguments += @('-Merge', (@($merge) -join ',')) }
    if ($pushNew) { $arguments += '-Push' }
    try {
        $runner = Start-EngineScriptProcess -Name 'branch-create' -ScriptPath $branchOps -ScriptArguments $arguments `
            -StdOutPath $logPaths.StdOutPath -StdErrPath $logPaths.StdErrPath -WorkingDirectory $script:WindowsDir `
            -Environment @{ GIT_TERMINAL_PROMPT = '0' } `
            -Tag @{ Kind = 'branchop'; Operation = 'create'; Name = $name; Base = $base; Merge = @($merge); BranchRepo = $branchRepo; Push = $pushNew }
    } catch {
        Show-ManagerError ('Could not start the local branch creation: ' + $_.Exception.Message)
        return
    }
    $mergeNote = ''
    if (@($merge).Count -gt 0) { $mergeNote = (' and merging ' + (@($merge) -join ', ') + ' into it (auto-merge only)') }
    $pushNote = ''
    if ($pushNew) { $pushNote = ' and pushing it to create the remote branch (fast-forward only)' }
    Write-ManagerEvent ('creating local branch ' + $name + ' from ' + $base + $mergeNote + $pushNote)
    Set-ActiveRunner -Runner $runner -StatusText ('Creating local branch ' + $name + $pushNote + '...')
}

function Start-BranchMergeAction {
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build, installation or branch operation is already running.'; return }
    if (-not $script:Settings) { return }
    $target = ''
    if ($script:Ui['cmbMergeTarget']) { $target = ([string]$script:Ui['cmbMergeTarget'].Text).Trim() }
    if (-not $target) { Show-ManagerError 'No local branch to merge into. Create a local branch first (Branches tab).'; return }
    $merge = @(Get-CheckedListValues -List $script:Ui['clbMergeSources'])
    $selected = @()
    foreach ($source in @($merge)) {
        $plain = [string]$source
        if ($plain.StartsWith('origin/')) { $plain = $plain.Substring(7) }
        if ([string]::Equals($plain, $target, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $selected += [string]$source
    }
    if (@($selected).Count -eq 0) { Show-ManagerError ('Tick at least one source branch to merge into ' + $target + '.'); return }
    $git = Get-ManagerGitExe
    if (-not $git) { Show-ManagerError 'Git is not installed, so local branches cannot be merged. Install the prerequisites first.'; return }
    Update-SettingsFromUi
    Save-SettingsQuietly
    $branchRepo = Get-ManagerBranchRepoPath
    if (-not $branchRepo) { Show-ManagerError 'The local branch repository path (Branches tab) is empty.'; return }
    $branchOps = [IO.Path]::Combine($script:WindowsDir, 'lib', 'BranchOps.ps1')
    if (-not (Test-Path -LiteralPath $branchOps)) { Show-ManagerError ('Branch helper not found: ' + $branchOps); return }
    $logDirectory = Get-ManagerLogDirectory
    $logPaths = New-ManagedProcessLogPaths -Name 'branch-merge' -LogDirectory $logDirectory
    $arguments = @('-Operation', 'merge', '-GitExe', $git, '-BranchRepoPath', $branchRepo, '-RepoUrl', ([string]$script:Settings['SourceRepoUrl']), '-Target', $target)
    $arguments += @('-Merge', (@($selected) -join ','))
    try {
        $runner = Start-EngineScriptProcess -Name 'branch-merge' -ScriptPath $branchOps -ScriptArguments $arguments `
            -StdOutPath $logPaths.StdOutPath -StdErrPath $logPaths.StdErrPath -WorkingDirectory $script:WindowsDir `
            -Environment @{ GIT_TERMINAL_PROMPT = '0' } `
            -Tag @{ Kind = 'branchop'; Operation = 'merge'; Target = $target; Merge = @($selected); BranchRepo = $branchRepo }
    } catch {
        Show-ManagerError ('Could not start the local branch merge: ' + $_.Exception.Message)
        return
    }
    Write-ManagerEvent ('auto-merging ' + (@($selected) -join ', ') + ' into local branch ' + $target + ' (auto-merge only; conflict cancels everything)')
    Set-ActiveRunner -Runner $runner -StatusText ('Merging ' + (@($selected) -join ', ') + ' into ' + $target + ' (auto-merge only)...')
}

function Start-BranchPushAction {
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build, installation or branch operation is already running.'; return }
    if (-not $script:Settings) { return }
    $name = ''
    $index = -1
    if ($script:Ui['lstLocalBranches']) { $index = [int]$script:Ui['lstLocalBranches'].SelectedIndex }
    if ($index -lt 0 -or $index -ge @($script:BranchLocalNames).Count) {
        Show-ManagerError 'Select a local branch in the Local branches list first, then press "Push selected local branch to remote...".'
        return
    }
    $name = [string]@($script:BranchLocalNames)[$index]
    $git = Get-ManagerGitExe
    if (-not $git) { Show-ManagerError 'Git is not installed, so local branches cannot be pushed. Install the prerequisites first.'; return }
    Update-SettingsFromUi
    Save-SettingsQuietly
    $remoteUrl = [string]$script:Settings['SourceRepoUrl']
    if (-not $remoteUrl) { Show-ManagerError 'The Repository URL (Build tab) is empty; nowhere to upload the branch.'; return }
    $branchRepo = Get-ManagerBranchRepoPath
    if (-not $branchRepo) { Show-ManagerError 'The local branch repository path (Branches tab) is empty.'; return }
    $ok = Confirm-ManagerAction -Message ("Upload local branch '$name' to remote branch '$name' on:`r`n$remoteUrl`r`n`r`nFast-forward only, never force-pushed: a missing remote branch is created; if the remote has commits your local branch does not, the upload is refused. Nothing else is pushed. Continue?") -Caption 'Push local branch to remote?'
    if (-not $ok) { Set-ManagerStatus 'Push cancelled.'; return }
    $branchOps = [IO.Path]::Combine($script:WindowsDir, 'lib', 'BranchOps.ps1')
    if (-not (Test-Path -LiteralPath $branchOps)) { Show-ManagerError ('Branch helper not found: ' + $branchOps); return }
    $logDirectory = Get-ManagerLogDirectory
    $logPaths = New-ManagedProcessLogPaths -Name 'branch-push' -LogDirectory $logDirectory
    $arguments = @('-Operation', 'push', '-GitExe', $git, '-BranchRepoPath', $branchRepo, '-RepoUrl', $remoteUrl, '-Name', $name)
    try {
        $runner = Start-EngineScriptProcess -Name 'branch-push' -ScriptPath $branchOps -ScriptArguments $arguments `
            -StdOutPath $logPaths.StdOutPath -StdErrPath $logPaths.StdErrPath -WorkingDirectory $script:WindowsDir `
            -Environment @{ GIT_TERMINAL_PROMPT = '0' } `
            -Tag @{ Kind = 'branchop'; Operation = 'push'; Name = $name; BranchRepo = $branchRepo; RemoteUrl = $remoteUrl }
    } catch {
        Show-ManagerError ('Could not start the branch upload: ' + $_.Exception.Message)
        return
    }
    Write-ManagerEvent ('uploading local branch ' + $name + ' to remote ' + $remoteUrl + ' (fast-forward only, no force)')
    Set-ActiveRunner -Runner $runner -StatusText ('Uploading local branch ' + $name + ' to the remote (fast-forward only)...')
}

function Start-BranchRemoteMergeAction {
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build, installation or branch operation is already running.'; return }
    if (-not $script:Settings) { return }
    $target = ''
    if ($script:Ui['cmbRemoteMergeTarget']) { $target = ([string]$script:Ui['cmbRemoteMergeTarget'].Text).Trim() }
    if (-not $target) { Show-ManagerError 'No remote target branch selected. Press "Refresh branches" first, then choose a remote target branch.'; return }
    $sources = @()
    foreach ($source in @(Get-CheckedListValues -List $script:Ui['clbRemoteMergeSources'])) {
        $trimmed = ([string]$source).Trim()
        if (-not $trimmed) { continue }
        if ([string]::Equals($trimmed, $target, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $sources += $trimmed
    }
    if (@($sources).Count -eq 0) { Show-ManagerError ('Tick at least one remote source branch to merge into ' + $target + '.'); return }
    $git = Get-ManagerGitExe
    if (-not $git) { Show-ManagerError 'Git is not installed, so remote branches cannot be merged. Install the prerequisites first.'; return }
    Update-SettingsFromUi
    Save-SettingsQuietly
    $remoteUrl = [string]$script:Settings['SourceRepoUrl']
    if (-not $remoteUrl) { Show-ManagerError 'The Repository URL (Build tab) is empty; nowhere to merge/push.'; return }
    $branchRepo = Get-ManagerBranchRepoPath
    if (-not $branchRepo) { Show-ManagerError 'The local branch repository path (Branches tab) is empty.'; return }
    $ok = Confirm-ManagerAction -Message ("Merge remote branch(es):`r`n  " + (@($sources) -join "`r`n  ") + "`r`ninto remote branch '$target' on:`r`n$remoteUrl`r`n`r`nAuto-merge only (fast-forward allowed) and never force-pushed. ONLY remote branch '$target' is pushed. A conflict or any failure leaves the remote branch unchanged and restores/removes the local branch '$target'. Continue?") -Caption 'Merge remote branches?'
    if (-not $ok) { Set-ManagerStatus 'Remote merge cancelled.'; return }
    $branchOps = [IO.Path]::Combine($script:WindowsDir, 'lib', 'BranchOps.ps1')
    if (-not (Test-Path -LiteralPath $branchOps)) { Show-ManagerError ('Branch helper not found: ' + $branchOps); return }
    $logDirectory = Get-ManagerLogDirectory
    $logPaths = New-ManagedProcessLogPaths -Name 'branch-merge-remote' -LogDirectory $logDirectory
    $arguments = @('-Operation', 'merge-remote', '-GitExe', $git, '-BranchRepoPath', $branchRepo, '-RepoUrl', $remoteUrl, '-Target', $target, '-Merge', (@($sources) -join ','))
    try {
        $runner = Start-EngineScriptProcess -Name 'branch-merge-remote' -ScriptPath $branchOps -ScriptArguments $arguments `
            -StdOutPath $logPaths.StdOutPath -StdErrPath $logPaths.StdErrPath -WorkingDirectory $script:WindowsDir `
            -Environment @{ GIT_TERMINAL_PROMPT = '0' } `
            -Tag @{ Kind = 'branchop'; Operation = 'merge-remote'; Target = $target; Merge = @($sources); BranchRepo = $branchRepo; RemoteUrl = $remoteUrl }
    } catch {
        Show-ManagerError ('Could not start the remote branch merge: ' + $_.Exception.Message)
        return
    }
    Write-ManagerEvent ('merging remote branch(es) ' + (@($sources) -join ', ') + ' into remote branch ' + $target + ' (auto-merge only; pushing only ' + $target + ')')
    Set-ActiveRunner -Runner $runner -StatusText ('Merging remote branches into ' + $target + ' and pushing only that branch...')
}

function Show-ManagerDescriptionPrompt {
    <#
    .SYNOPSIS
      Small single-line text prompt for branch description notes. Returns the
      text on OK ('' = clear), or $null when cancelled.
    #>
    param([string]$Title = 'Edit description', [string]$Initial = '')
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = $Title
    $dialog.ClientSize = New-Object System.Drawing.Size(560, 132)
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $label = New-Object System.Windows.Forms.Label
    $label.Text = 'Description note for this branch (optional; shown in the branch lists and the details panel). Leave empty and press OK to clear it. Notes are stored locally in the branch repository: nothing is pushed.'
    $label.Location = New-Object System.Drawing.Point(12, 10)
    $label.Size = New-Object System.Drawing.Size(536, 40)
    [void]$dialog.Controls.Add($label)
    $box = New-Object System.Windows.Forms.TextBox
    $box.Location = New-Object System.Drawing.Point(12, 54)
    $box.Size = New-Object System.Drawing.Size(536, 24)
    $box.MaxLength = 4000
    $box.Text = [string]$Initial
    [void]$dialog.Controls.Add($box)
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'OK'
    $ok.Location = New-Object System.Drawing.Point(356, 92)
    $ok.Size = New-Object System.Drawing.Size(90, 28)
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    [void]$dialog.Controls.Add($ok)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'
    $cancel.Location = New-Object System.Drawing.Point(458, 92)
    $cancel.Size = New-Object System.Drawing.Size(90, 28)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    [void]$dialog.Controls.Add($cancel)
    $dialog.AcceptButton = $ok
    $dialog.CancelButton = $cancel
    $outcome = $dialog.ShowDialog()
    $result = $null
    if ($outcome -eq [System.Windows.Forms.DialogResult]::OK) { $result = [string]$box.Text }
    $dialog.Dispose()
    return $result
}

function Start-BranchEditDescriptionAction {
    param([switch]$Remote)
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build, installation or branch operation is already running.'; return }
    if (-not $script:Settings) { return }
    $kind = 'local'
    $listKey = 'lstLocalBranches'
    $names = $script:BranchLocalNames
    if ($Remote) { $kind = 'remote'; $listKey = 'lstRemoteBranches'; $names = $script:BranchRemoteNames }
    $index = -1
    if ($script:Ui[$listKey]) { $index = [int]$script:Ui[$listKey].SelectedIndex }
    $name = ''
    if ($index -ge 0 -and $index -lt @($names).Count) { $name = [string]@($names)[$index] }
    if (-not $name) {
        Show-ManagerError ('Select a ' + $kind + ' branch in the list first, then press "Edit ' + $kind + ' description...".')
        return
    }
    $entry = $null
    if ($script:BranchCatalog) {
        if ($Remote) { $entries = @($script:BranchCatalog.Remote) } else { $entries = @($script:BranchCatalog.Local) }
        $match = @($entries | Where-Object { [string]::Equals([string]$_.Name, $name, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
        if ($match.Count -gt 0) { $entry = $match[0] }
    }
    $initial = ''
    if ($entry) { $initial = [string]$entry.Note }
    $text = Show-ManagerDescriptionPrompt -Title ('Edit ' + $kind + ' branch description — ' + $name) -Initial $initial
    if ($null -eq $text) { return }   # cancelled: nothing changes
    $text = (([string]$text) -replace "`r?`n", ' ').Trim()
    $git = Get-ManagerGitExe
    if (-not $git) { Show-ManagerError 'Git is not installed, so description notes cannot be saved.'; return }
    $branchRepo = Get-ManagerBranchRepoPath
    if (-not $branchRepo) { Show-ManagerError 'The local branch repository path is empty.'; return }
    $branchOps = [IO.Path]::Combine($script:WindowsDir, 'lib', 'BranchOps.ps1')
    if (-not (Test-Path -LiteralPath $branchOps)) { Show-ManagerError ('Branch helper not found: ' + $branchOps); return }
    $logDirectory = Get-ManagerLogDirectory
    $logPaths = New-ManagedProcessLogPaths -Name 'branch-set-description' -LogDirectory $logDirectory
    $arguments = @('-Operation', 'set-description', '-GitExe', $git, '-BranchRepoPath', $branchRepo, '-Name', $name, '-Description', $text)
    if ($Remote) { $arguments += '-Remote' }
    try {
        $runner = Start-EngineScriptProcess -Name 'branch-set-description' -ScriptPath $branchOps -ScriptArguments $arguments `
            -StdOutPath $logPaths.StdOutPath -StdErrPath $logPaths.StdErrPath -WorkingDirectory $script:WindowsDir `
            -Environment @{ GIT_TERMINAL_PROMPT = '0' } -Tag @{ Kind = 'branchop'; Operation = 'set-description'; Name = $name; Remote = [bool]$Remote; BranchRepo = $branchRepo }
    } catch {
        Show-ManagerError ('Could not save the description: ' + $_.Exception.Message)
        return
    }
    $verb = 'set'
    if (-not $text) { $verb = 'cleared' }
    Write-ManagerEvent ('description ' + $verb + ' for ' + $kind + ' branch ' + $name + ' (local note only; nothing is pushed)')
    Set-ActiveRunner -Runner $runner -StatusText ('Saving the ' + $kind + ' branch description (local note)...')
}

function Complete-BranchOpRun {
    param($Runner, $ExitCode)
    $tag = $Runner.Tag
    $operation = ''
    $name = ''
    $target = ''
    $pushed = $false
    if ($tag) {
        if ($tag['Operation']) { $operation = [string]$tag['Operation'] }
        if ($tag['Name']) { $name = [string]$tag['Name'] }
        if ($tag['Target']) { $target = [string]$tag['Target'] }
        if ($tag.ContainsKey('Push')) { $pushed = [bool]$tag['Push'] }
    }
    if ($ExitCode -eq 0) {
        if ($operation -eq 'create') {
            if ($pushed) {
                Write-ManagerEvent ('local branch ' + $name + ' created and pushed to the remote (remote branch created/updated); refreshing the branch lists')
                Set-ManagerStatus ('Local branch ' + $name + ' created and pushed to the remote.')
            } else {
                Write-ManagerEvent ('local branch ' + $name + ' created (and any selected sources merged); refreshing the branch lists')
                Set-ManagerStatus ('Local branch ' + $name + ' created.')
            }
            $script:PendingSelectBranch = $name
            if ($script:Ui['txtNewBranchName']) { $script:Ui['txtNewBranchName'].Text = '' }
        } elseif ($operation -eq 'push') {
            Write-ManagerEvent ('local branch ' + $name + ' uploaded to the remote; refreshing the branch lists')
            Set-ManagerStatus ('Local branch ' + $name + ' uploaded to the remote.')
        } elseif ($operation -eq 'merge-remote') {
            Write-ManagerEvent ('remote branch ' + $target + ' merged and pushed; refreshing the branch lists')
            Set-ManagerStatus ('Remote branch ' + $target + ' merged and pushed.')
        } elseif ($operation -eq 'set-description') {
            $kind = 'local'
            if ($tag -and $tag.ContainsKey('Remote') -and [bool]$tag['Remote']) { $kind = 'remote' }
            Write-ManagerEvent ('description note saved for ' + $kind + ' branch ' + $name + '; refreshing the branch lists')
            Set-ManagerStatus ('Description for ' + $kind + ' branch ' + $name + ' saved (local note; nothing was pushed).')
        } else {
            Write-ManagerEvent ('merged into local branch ' + $target + '; refreshing the branch lists')
            Set-ManagerStatus ('Local branch ' + $target + ' updated.')
        }
        if (-not $script:ActiveRunner) { Start-BranchRefresh }
        return
    }
    $hint = ''
    if ($ExitCode -eq 75) {
        $hint = 'Another local branch operation is running; wait for it to finish and try again.'
    } elseif ($operation -eq 'push') {
        $hint = 'The remote branch is unchanged (nothing was pushed). Your local branch is unchanged too.'
    } elseif ($operation -eq 'merge-remote') {
        $hint = 'The remote branch is unchanged (nothing was pushed); the local branch named like the target was restored, or removed if it had just been created.'
    } elseif ($operation -eq 'set-description') {
        $hint = 'The description note was not changed (the branch and the remote are unchanged).'
    } elseif ($operation -eq 'create' -and $pushed) {
        $hint = 'If the local branch was created it is still local; the remote branch was NOT created. See the log for whether the local create succeeded.'
    } elseif ($operation -eq 'create') {
        $hint = 'No local branch was created (a conflict or any other failure cancels the whole create+merge operation).'
    } else {
        $hint = 'The target local branch is unchanged (auto-merge only: a conflict or any other failure cancels the whole merge).'
    }
    $label = $name
    if ($operation -eq 'merge' -or $operation -eq 'merge-remote') { $label = $target }
    Write-ManagerEvent ('branch operation failed (exit ' + $ExitCode + '): ' + $operation + ' ' + $label)
    Set-ManagerStatus ('Branch operation failed (exit ' + $ExitCode + ').')
    Show-ManagerError -Message ("The branch operation failed (exit $ExitCode).`r`n`r`n$hint`r`n`r`nSee the log pane for the git output and hints.") -Caption 'Branch operation failed'
}

function Start-BranchRefresh {
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build or installation is already running.'; return }
    $git = Get-ManagerGitExe
    if (-not $git) {
        if ($script:Ui['lblBranchInfo']) { $script:Ui['lblBranchInfo'].Text = 'Git is not installed: use the zip/folder source mode.' }
        return
    }
    $url = [string]$script:Settings['SourceRepoUrl']
    if (-not $url) { Show-ManagerError 'The repository URL is empty.'; return }
    $branchRepo = Get-ManagerBranchRepoPath
    if (-not $branchRepo) { Show-ManagerError 'The local branch repository path is empty.'; return }
    $branchOps = [IO.Path]::Combine($script:WindowsDir, 'lib', 'BranchOps.ps1')
    if (-not (Test-Path -LiteralPath $branchOps)) { Show-ManagerError ('Branch helper not found: ' + $branchOps); return }
    $gh = Get-ManagerGhExe
    # v0.0030: BranchOps list -Json returns local + remote branches with commit
    # summaries, descriptions (notes / branch file / PR marker / PR title) and
    # GitHub PR info.  It runs asynchronously like any other branch operation.
    $arguments = @('-Operation', 'list', '-Json', '-GitExe', $git, '-BranchRepoPath', $branchRepo, '-RepoUrl', $url)
    if ($gh) { $arguments += @('-GhExe', $gh) }
    $logDirectory = Get-ManagerLogDirectory
    $logPaths = New-ManagedProcessLogPaths -Name 'branches' -LogDirectory $logDirectory
    try {
        $runner = Start-EngineScriptProcess -Name 'branches' -ScriptPath $branchOps -ScriptArguments $arguments `
            -StdOutPath $logPaths.StdOutPath -StdErrPath $logPaths.StdErrPath -WorkingDirectory $script:WindowsDir `
            -Environment @{ GIT_TERMINAL_PROMPT = '0' } -Tag @{ Kind = 'branches'; RepoUrl = $url }
    } catch {
        Show-ManagerError ('Could not query the repository: ' + $_.Exception.Message)
        return
    }
    Write-ManagerEvent ('listing branches with descriptions: ' + $url + ' (commit summaries' + $(if ($gh) { ', GitHub PR info' } else { '' }) + ')')
    Set-ActiveRunner -Runner $runner -StatusText 'Listing branches and descriptions...'
}

function Start-AutoBranchRefresh {
    <#
    .SYNOPSIS
      One background branch-list refresh at startup (non-blocking: it uses the
      normal runner/timer machinery). Only for the default branch + managed
      clone mode; it preselects the remembered branch (2022) when it exists.
    #>
    if ($script:ActiveRunner) { return }
    if (-not $script:Settings) { return }
    if ([string]$script:Settings['SourceMode'] -ne 'branch') { return }
    if ([string]$script:Settings['SourceRepoMode'] -eq 'local') { return }
    $git = Find-PrereqCommandPath -Name 'git.exe' -Fallbacks @('C:\Program Files\Git\cmd\git.exe')
    if (-not $git) {
        if ($script:Ui['lblBranchInfo']) { $script:Ui['lblBranchInfo'].Text = 'Git is not installed: use the zip/folder source or a local clone, or install the prerequisites (Dependencies tab).' }
        return
    }
    Write-ManagerEvent 'auto-refreshing the branch list once at startup (default managed-clone source)'
    Start-BranchRefresh
}

function Start-StopActiveRun {
    if (-not $script:ActiveRunner) { Set-ManagerIdleUi; return }
    $name = $script:ActiveRunner.Name
    if (-not (Confirm-ManagerAction -Message ("Stop the running step ('" + $name + "')?`r`n`r`nThis terminates PowerShell/msbuild child processes. Do not stop a build unless you need to.") -Caption 'Stop?')) { return }
    try { Stop-ManagedProcess -Runner $script:ActiveRunner } catch { }
    Write-ManagerEvent ('stop requested for ' + $name)
}

# ---------------------------------------------------------------------------
# Completion handlers
# ---------------------------------------------------------------------------
function Complete-BranchRefresh {
    param($Runner, $ExitCode)
    $payload = $null
    if ($ExitCode -eq 0) {
        # Parse stdout only (stderr may contain git warnings); tolerate leading/
        # trailing noise by taking the outermost JSON object.
        $text = Get-RunnerCapturedText -Runner $Runner
        if ($text) {
            $startJson = $text.IndexOf('{')
            $endJson = $text.LastIndexOf('}')
            if ($startJson -ge 0 -and $endJson -gt $startJson) {
                try { $payload = ($text.Substring($startJson, $endJson - $startJson + 1) | ConvertFrom-Json) } catch { $payload = $null }
            }
        }
    }
    if ($null -eq $payload) {
        # Fallback: show local branches only (from the branch repo) and report
        # the failed refresh; local descriptions still work.
        $local = @(Get-ManagerLocalBranches)
        $remoteError = ('branch list refresh failed (exit ' + $ExitCode + ')')
        $result = Update-ManagerBranchCatalog -Local @($local) -Remote @() -RemoteErrorText $remoteError -PrErrorText '' -Loaded $false
        if (@($local).Count -eq 0) {
            if ($script:Ui['lblBranchInfo']) { $script:Ui['lblBranchInfo'].Text = 'Could not list branches (auth/network?). Use zip/folder or a local clone, or check GitHub access.' }
            Write-ManagerEvent ('branch list refresh failed (exit ' + $ExitCode + '); see the log above')
            Set-ManagerStatus 'Branch list refresh failed.'
            return
        }
        if ($script:Ui['lblBranchInfo']) { $script:Ui['lblBranchInfo'].Text = ('Local branches only ({0}); remote branches unavailable.' -f @($local).Count) }
        Write-ManagerEvent ('branch list refresh failed (exit ' + $ExitCode + '); showing ' + @($local).Count + ' local branch(es) only; see the log above')
        Set-ManagerStatus 'Branch list refresh failed (showing local branches only).'
        return
    }
    $local = @()
    foreach ($entry in @($payload.local)) {
        $local += [pscustomobject]@{
            Name = [string]$entry.name
            Commit = [string]$entry.commit
            Short = [string]$entry.short
            Subject = [string]$entry.subject
            Author = [string]$entry.author
            Date = [string]$entry.date
            Note = [string]$entry.note
            Description = [string]$entry.description
            DescriptionSource = [string]$entry.description_source
            DescriptionFile = [string]$entry.description_file
        }
    }
    $remote = @()
    foreach ($entry in @($payload.remote)) {
        $pr = $null
        if ($entry.pr) {
            $pr = [pscustomobject]@{
                number = [int]$entry.pr.number
                title = [string]$entry.pr.title
                state = [string]$entry.pr.state
                is_draft = [bool]$entry.pr.is_draft
                url = [string]$entry.pr.url
                branch_description = [string]$entry.pr.branch_description
            }
        }
        $remote += [pscustomobject]@{
            Name = [string]$entry.name
            Commit = [string]$entry.commit
            Short = [string]$entry.short
            Subject = [string]$entry.subject
            Author = [string]$entry.author
            Date = [string]$entry.date
            Note = [string]$entry.note
            Description = [string]$entry.description
            DescriptionSource = [string]$entry.description_source
            DescriptionFile = [string]$entry.description_file
            Pr = $pr
        }
    }
    $remoteError = [string]$payload.remote_error
    $prError = [string]$payload.pr_error
    $result = Update-ManagerBranchCatalog -Local @($local) -Remote @($remote) -RemoteErrorText $remoteError -PrErrorText $prError -Loaded $true
    $names = @($result.Names)
    $localCount = @($local).Count
    $remoteCount = @($remote).Count
    $described = [int]$result.Described
    $prCount = [int]$result.PrCount
    if ($names.Count -eq 0) {
        if ($script:Ui['lblBranchInfo']) { $script:Ui['lblBranchInfo'].Text = 'No branches found (local or remote).' }
        Write-ManagerEvent 'branch list refreshed: no branches found (local or remote)'
        Set-ManagerStatus 'No branches found.'
        return
    }
    $selection = ''
    if ($script:Ui['cmbBranch']) { $selection = ([string]$script:Ui['cmbBranch'].Text).Trim() }
    if ($remoteError) {
        if ($script:Ui['lblBranchInfo']) { $script:Ui['lblBranchInfo'].Text = ('{0} local branch(es); remote branches unavailable.' -f $localCount) }
        Write-ManagerEvent ('branch list refreshed (local only: ' + $localCount + ' local; remote/metadata failed: ' + $remoteError + '); selected ' + $selection)
        Set-ManagerStatus 'Branch list refreshed (local branches only; remote failed).'
    } else {
        if ($script:Ui['lblBranchInfo']) { $script:Ui['lblBranchInfo'].Text = ('{0} local, {1} remote branch(es) found; {2} described.' -f $localCount, $remoteCount, $described) }
        Write-ManagerEvent ('branch list refreshed (' + $localCount + ' local, ' + $remoteCount + ' remote, ' + $described + ' described, ' + $prCount + ' PR(s)' + $(if ($prError) { '; PR info unavailable: ' + $prError } else { '' }) + '); selected ' + $selection)
        Set-ManagerStatus 'Branch list refreshed.'
    }
}

function Get-RepositoryHeadCommit {
    <#
    .SYNOPSIS
      Reads the current HEAD of a repository with git (fallback when the staging
      helper output could not be parsed). Returns '' when it cannot be read.
    #>
    param([string]$RepoPath)
    if (-not $RepoPath -or -not (Test-Path -LiteralPath $RepoPath)) { return '' }
    $git = Find-PrereqCommandPath -Name 'git.exe' -Fallbacks @('C:\Program Files\Git\cmd\git.exe')
    if (-not $git) { return '' }
    try {
        $previous = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { $output = & $git -C $RepoPath rev-parse HEAD 2>&1 } finally { $ErrorActionPreference = $previous }
        if ($LASTEXITCODE -ne 0) { return '' }
        $head = (([string]($output | Out-String)).Trim())
        if ($head -match '^[0-9a-f]{40}$') { return $head }
    } catch { }
    return ''
}

function Complete-StageRun {
    param($Runner, $ExitCode)
    $tag = $Runner.Tag
    if ($ExitCode -eq 0) {
        $text = Get-RunnerCapturedText -Runner $Runner -IncludeStdErr
        $head = Get-StagedCommitFromText -Text $text
        $repoPath = ''
        if ($tag -and $tag['RepoPath']) { $repoPath = [string]$tag['RepoPath'] }
        if (-not $head -and $repoPath) { $head = Get-RepositoryHeadCommit -RepoPath $repoPath }
        if ($head) {
            Write-ManagerEvent ('source ready at commit ' + $head)
            Set-ManagerStatus ('Source ready at ' + $head.Substring(0, 12) + '.')
        } else {
            Write-ManagerEvent 'source update finished, but the HEAD commit could not be read from the staging log'
            Set-ManagerStatus 'Source ready.'
        }
        if ($tag -and $tag['ThenBuild']) { Start-BuildRun -CheckOnly:([bool]$tag['ThenCheckOnly']) -Commit $head }
    } else {
        $missing = ' Git is required for branch builds; GitHub Desktop is optional and never required.'
        Show-ManagerError -Message ("Updating the managed source clone failed (exit $ExitCode). If this is an authentication error, sign in to GitHub (for example with Git Credential Manager or 'gh auth login') and retry. You can also use the zip/folder source, or choose your own local clone (the manager never updates that one)." + $missing) -Caption 'Source staging failed'
        Set-ManagerStatus 'Source staging failed.'
    }
}

function Complete-PrerequisiteRun {
    param($Runner, $ExitCode)
    $tag = $Runner.Tag
    $optionalTools = @()
    if ($tag -and $tag.ContainsKey('InstallOptionalTools')) { $optionalTools = @($tag['InstallOptionalTools']) }
    $isOptional = ($optionalTools.Count -gt 0)
    $report = $null
    if ($tag -and $tag['ReportPath']) { $report = Read-PreflightReport -Path ([string]$tag['ReportPath']) }
    if ($report -and $report.Loaded) {
        Write-PreflightDetails -Report $report
        if ($report.Missing.Count -gt 0) { Write-ManagerEvent ('preflight report missing: ' + (@($report.Missing) -join ', ')) }
        else { Write-ManagerEvent 'preflight report: everything present' }
    }
    if ($ExitCode -eq 0) {
        if ($isOptional) {
            # The engine keeps a failed optional install out of the exit code, so
            # report the preflight state honestly (builds never depend on it).
            $optionalProblem = ''
            if ($report -and $report.Loaded -and $null -ne $report.GithubDesktop) {
                try { if (-not [bool]$report.GithubDesktop.ok) { $optionalProblem = ' The preflight report still does not detect GitHub Desktop.' } } catch { }
            }
            Write-ManagerEvent ('optional tool install/verification finished: ' + ($optionalTools -join ', ') + $optionalProblem)
            Set-ManagerStatus 'Optional tools ready.'
            Refresh-PrerequisiteGrid
            Show-ManagerInfo -Message ('Optional tool install finished: ' + ($optionalTools -join ', ') + '.' + $optionalProblem + ' GitHub Desktop is optional: builds never require it and it is never installed automatically during a build.') -Caption 'Optional tools'
            if ($tag -and $tag['ThenBuild']) { Start-BuildUiRun }
            return
        }
        Write-ManagerEvent 'prerequisite installation/verification finished successfully'
        Set-ManagerStatus 'Prerequisites ready.'
        Refresh-PrerequisiteGrid
        if ($tag -and $tag['ThenBuild']) { Start-BuildUiRun }
    } else {
        if ($isOptional) {
            Set-ManagerStatus ('Optional tool install failed (exit ' + $ExitCode + ').')
            Show-ManagerError -Message ("Installing the optional tool(s) " + ($optionalTools -join ', ') + " failed (exit $ExitCode). This is optional: builds do not require it and you can still build. See the log pane.") -Caption 'Optional tool failed'
            Refresh-PrerequisiteGrid
            return
        }
        Set-ManagerStatus ('Prerequisite installation failed (exit ' + $ExitCode + ').')
        Show-ManagerError -Message ("Installing/verifying the prerequisites failed (exit $ExitCode). See the log pane for the failing installer. Visual Studio installation may request a reboot: restart Windows and press 'Install / repair missing' again.") -Caption 'Prerequisites failed'
    }
}

function Write-PreflightDetails {
    <#
    .SYNOPSIS
      Renders the optional v0.0012 preflight report fields (Visual Studio
      profile/channel/Preview/MFC/installer, GitHub Desktop) when the engine
      writes them. Feature-detected: older reports are ignored gracefully.
    #>
    param($Report)
    if (-not $Report -or -not $Report.Loaded) { return }
    $checks = $Report.Checks
    if (-not $checks) { return }
    $names = @()
    try { $names = @($checks.PSObject.Properties | ForEach-Object { $_.Name }) } catch { $names = @() }
    if ($names -contains 'visual_studio') {
        $vs = $checks.visual_studio
        $parts = @()
        foreach ($field in @('profile', 'profile_ok', 'channel', 'preview_toolset', 'mfc', 'installer')) {
            $fieldNames = @()
            try { $fieldNames = @($vs.PSObject.Properties | ForEach-Object { $_.Name }) } catch { $fieldNames = @() }
            if ($fieldNames -contains $field) { $parts += ($field + '=' + [string]$vs.$field) }
        }
        $missing = @()
        try { $missing = @($vs.profile_missing) } catch { $missing = @() }
        if ($missing.Count -gt 0) { $parts += ('profile_missing=' + ($missing -join ',')) }
        if ($parts.Count -gt 0) { Write-ManagerEvent ('preflight Visual Studio: ' + ($parts -join ' ')) }
    }
    if ($names -contains 'github_desktop') {
        $desktop = $checks.github_desktop
        if ($null -ne $desktop) {
            $stateText = 'unknown'
            try {
                if (@($desktop.PSObject.Properties | ForEach-Object { $_.Name }) -contains 'ok') {
                    if ([bool]$desktop.ok) { $stateText = 'present' } else { $stateText = 'not installed (optional)' }
                }
            } catch { }
            Write-ManagerEvent ('preflight GitHub Desktop (optional): ' + $stateText)
        }
    } elseif ($null -ne $Report.GithubDesktop) {
        $desktop = $Report.GithubDesktop
        $stateText = 'not installed (optional)'
        try { if ([bool]$desktop.ok) { $stateText = 'present' } } catch { }
        Write-ManagerEvent ('preflight GitHub Desktop (optional): ' + $stateText)
    }
}

function Complete-BuildRun {
    param($Runner, $ExitCode)
    $tag = $Runner.Tag
    $runId = ''
    $target = ''
    if ($tag) { $runId = [string]$tag['RunId']; $target = [string]$tag['Target'] }
    $pipelineRoot = [string]$script:Settings['PipelineRoot']
    $outbox = [IO.Path]::Combine($pipelineRoot, 'outbox', $runId)
    if ($ExitCode -eq 0) {
        if ($tag -and $tag['ReportPath']) {
            $report = Read-PreflightReport -Path ([string]$tag['ReportPath'])
            Write-PreflightDetails -Report $report
        }
        Write-ManagerEvent ('build succeeded: ' + $runId)
        Write-ManagerEvent ('output: ' + $outbox)
        Set-ManagerStatus ('Build finished: ' + $runId)
        Refresh-BuildOutputs
        Update-AllSpaceUi
        if ([bool]$script:Settings['InstallAfterBuild']) { Invoke-AfterBuildInstall -RunId $runId -Target $target }
        # v0.0013: Fast/Bench are packaged by the native zip packager (.zip),
        # Debug/Release/Retail by upstream build.py (.7z) - name the real files.
        $packageConfig = ''
        if ($tag) {
            $packageConfig = [string]$tag['UiConfig']
            if (-not $packageConfig) { $packageConfig = [string]$tag['Config'] }
        }
        $packageExtension = '.7z'
        if ($packageConfig -eq 'Fast' -or $packageConfig -eq 'Bench') { $packageExtension = '.zip' }
        $packageSummary = ('The packages are <GAME>-<config>' + $packageExtension + ' (depending on the target; .7z for Debug/Release/Retail, .zip for Fast/Bench).')
        if ($packageConfig) {
            $packageSummary = ('The packages are REX-' + $packageConfig + $packageExtension + ' / M2EX-' + $packageConfig + $packageExtension + ' (depending on the target).')
        }
        Show-ManagerInfo -Message ("Build finished successfully.`r`n`r`nRun: $runId`r`nOutput folder: $outbox`r`n`r`n" + $packageSummary) -Caption 'Build succeeded'
    } else {
        Write-ManagerEvent ('build failed (exit ' + $ExitCode + '): ' + $runId)
        Set-ManagerStatus ('Build failed (exit ' + $ExitCode + ').')
        $hint = ''
        if ($tag -and $tag['ReportPath']) {
            $report = Read-PreflightReport -Path ([string]$tag['ReportPath'])
            Write-PreflightDetails -Report $report
            if ($report.Loaded -and @($report.Missing).Count -gt 0) { $hint = "`r`n`r`nMissing prerequisites from the preflight report: " + (@($report.Missing) -join ', ') }
        }
        Show-ManagerError -Message ("The build failed (exit $ExitCode). See the log pane / <PipelineRoot>\logs for the failing step.$hint") -Caption 'Build failed'
    }
}

function Complete-CheckRun {
    param($Runner, $ExitCode)
    $tag = $Runner.Tag
    $report = $null
    if ($tag -and $tag['ReportPath']) { $report = Read-PreflightReport -Path ([string]$tag['ReportPath']) }
    if ($ExitCode -eq 0) {
        Write-ManagerEvent 'readiness check passed: the engine reports the machine can build'
        Set-ManagerStatus 'Readiness check passed.'
        Show-ManagerInfo -Message 'Readiness check passed: the build engine reports the source and toolchain it needs. Nothing was installed or built.'
    } else {
        $detail = ''
        if ($report -and $report.Loaded -and @($report.Missing).Count -gt 0) { $detail = "`r`n`r`nMissing: " + (@($report.Missing) -join ', ') }
        Write-ManagerEvent ('readiness check failed (exit ' + $ExitCode + ')')
        Set-ManagerStatus 'Readiness check failed.'
        Show-ManagerError -Message ("Readiness check failed (exit $ExitCode). The log above lists what the engine did not accept.$detail") -Caption 'Dry run failed'
    }
}

function Invoke-ManagerTimerTick {
    $runner = $script:ActiveRunner
    if (-not $runner) {
        if ($script:Timer) { $script:Timer.Stop() }
        return
    }
    try {
        $output = Read-ManagedProcessOutput -Runner $runner
        if (@($output.Lines).Count -gt 0) { Append-LogLines -Lines $output.Lines }
        if (Test-ManagedProcessRunning -Runner $runner) { return }
        $tail = Read-ManagedProcessOutput -Runner $runner -Flush
        if (@($tail.Lines).Count -gt 0) { Append-LogLines -Lines $tail.Lines }
        $exitCode = Get-ManagedProcessExitCode -Runner $runner
        if ($script:Timer) { $script:Timer.Stop() }
        $script:ActiveRunner = $null
        Set-ManagerIdleUi
        Write-ManagerEvent ($runner.Name + ' finished with exit code ' + $exitCode)
        $kind = ''
        if ($runner.Tag -and $runner.Tag.ContainsKey('Kind')) { $kind = [string]$runner.Tag['Kind'] }
        switch ($kind) {
            'branches' { Complete-BranchRefresh -Runner $runner -ExitCode $exitCode }
            'stage' { Complete-StageRun -Runner $runner -ExitCode $exitCode }
            'prereqs' { Complete-PrerequisiteRun -Runner $runner -ExitCode $exitCode }
            'build' { Complete-BuildRun -Runner $runner -ExitCode $exitCode }
            'check' { Complete-CheckRun -Runner $runner -ExitCode $exitCode }
            'branchop' { Complete-BranchOpRun -Runner $runner -ExitCode $exitCode }
            default { Write-ManagerEvent ('unhandled run kind: ' + $kind) }
        }
    } catch {
        if ($script:Timer) { $script:Timer.Stop() }
        $script:ActiveRunner = $null
        Set-ManagerIdleUi
        Write-ManagerEvent ('error while watching the process: ' + $_.Exception.Message)
        Show-ManagerError -Message ('Error while watching the child process: ' + $_.Exception.Message)
    }
}

# ---------------------------------------------------------------------------
# Dependencies tab
# ---------------------------------------------------------------------------
function Refresh-PrerequisiteGrid {
    $grid = $script:Ui['gridPrereqs']
    if (-not $grid) { return }
    Update-SettingsFromUi
    $rows = @(Get-ManagerPrerequisiteRows)
    $script:PrereqRows = $rows
    $grid.Rows.Clear()
    foreach ($row in $rows) {
        $index = $grid.Rows.Add()
        $grid.Rows[$index].Cells['component'].Value = $row.Name
        $requiredText = 'optional'
        if ($row.Required) { $requiredText = 'required' }
        $grid.Rows[$index].Cells['required'].Value = $requiredText
        $grid.Rows[$index].Cells['status'].Value = $row.Status
        $grid.Rows[$index].Cells['version'].Value = $row.Version
        $grid.Rows[$index].Cells['componentpath'].Value = $row.Path
        $grid.Rows[$index].Cells['download'].Value = $row.DownloadText
        $grid.Rows[$index].Cells['install'].Value = $row.InstallText
        $grid.Rows[$index].Cells['detail'].Value = $row.Detail
        $color = [System.Drawing.Color]::FromArgb(0, 110, 0)
        if ($row.Status -eq 'missing') { $color = [System.Drawing.Color]::Firebrick }
        elseif ($row.Status -eq 'incomplete') { $color = [System.Drawing.Color]::FromArgb(170, 100, 0) }
        $grid.Rows[$index].DefaultCellStyle.ForeColor = $color
    }
    $summary = Get-PrerequisiteSummary -Status $rows
    $summaryText = ''
    if ($summary.AllRequiredPresent) {
        $summaryText = 'All required prerequisites are present.'
    } else {
        $names = (@($summary.MissingRequired) | ForEach-Object { $_.Name }) -join ', '
        $summaryText = ('Missing required: ' + $names + "`r`n" + 'Approximate download: ' + $summary.DownloadText + '   approximate installed: ' + $summary.InstallText)
    }
    if ($script:Ui['lblPrereqSummary']) { $script:Ui['lblPrereqSummary'].Text = $summaryText }
    $script:LastPrereqSummary = $summary
    try { Update-VsProfileUiState } catch { }
    Update-AllSpaceUi
    Write-ManagerEvent ('prerequisite check: ' + $(if ($summary.AllRequiredPresent) { 'all required tools present' } else { 'missing: ' + ((@($summary.MissingRequired) | ForEach-Object { $_.Id }) -join ', ') }))
}

# ---------------------------------------------------------------------------
# Storage tab (retention)
# ---------------------------------------------------------------------------
function Refresh-BuildOutputs {
    $list = $script:Ui['listOutputs']
    if (-not $list) { return }
    Update-SettingsFromUi
    $pipelineRoot = [string]$script:Settings['PipelineRoot']
    $outputs = @(Get-BuildOutputDirectories -PipelineRoot $pipelineRoot)
    $script:BuildOutputs = $outputs
    $list.Items.Clear()
    $totalBytes = [long]0
    foreach ($output in $outputs) {
        $totalBytes += [long]$output.SizeBytes
        $finished = $output.LastWriteUtc.ToLocalTime().ToString('yyyy-MM-dd HH:mm')
        $games = (@($output.Games) -join '+')
        if (-not $games) { $games = '-' }
        $item = New-Object System.Windows.Forms.ListViewItem([string]$output.Name)
        [void]$item.SubItems.Add($finished)
        [void]$item.SubItems.Add($games)
        [void]$item.SubItems.Add([string]$output.Status)
        [void]$item.SubItems.Add((Format-ByteSize ([long]$output.SizeBytes)))
        [void]$list.Items.Add($item)
    }
    $outbox = [IO.Path]::Combine($pipelineRoot, 'outbox')
    $free = Get-FreeDiskBytes -Path $pipelineRoot
    $freeText = if ($free -gt 0) { Format-ByteSize $free } else { 'unknown' }
    if ($script:Ui['lblStorageInfo']) {
        $script:Ui['lblStorageInfo'].Text = ('Build output folders: {0}   total size: {1}   free disk: {2}' -f $outputs.Count, (Format-ByteSize $totalBytes), $freeText)
    }
    if ($script:Ui['lblPruneNote']) {
        $script:Ui['lblPruneNote'].Text = ('Folders come from: ' + $outbox + '   (newest first). Pruning only deletes folders directly inside that "outbox" directory.')
    }
}

function Invoke-PruneUi {
    Update-SettingsFromUi
    $pipelineRoot = [string]$script:Settings['PipelineRoot']
    $keep = [int]$script:Settings['KeepOutputDirs']
    $outputs = @(Get-BuildOutputDirectories -PipelineRoot $pipelineRoot)
    if ($outputs.Count -eq 0) { Show-ManagerInfo 'No build output folders found under the configured pipeline root.'; return }
    $plan = Get-RetentionPlan -Directories $outputs -Keep $keep
    if ($plan.PruneCount -eq 0) {
        Show-ManagerInfo ('Nothing to prune: ' + $outputs.Count + ' folder(s) and the retention setting keeps the newest ' + $keep + '.')
        return
    }
    $lines = @($plan.Prune | ForEach-Object { '  ' + $_.Name + '   (' + (Format-ByteSize ([long]$_.SizeBytes)) + ')' })
    if ($lines.Count -gt 12) { $lines = @($lines[0..11]) + @('  ...') }
    $message = ("Prune {0} older build output folder(s), freeing {1}?`r`n`r`n{2}`r`n`r`nThis permanently deletes those run folders under:`r`n{3}`r`n`r`nKeep the newest {4} folder(s).`r`n`r`nContinue?" -f $plan.PruneCount, (Format-ByteSize $plan.PruneBytes), ($lines -join "`r`n"), ([IO.Path]::Combine($pipelineRoot, 'outbox')), $keep)
    if (-not (Confirm-ManagerAction -Message $message -Caption 'Prune build outputs')) { return }
    try {
        $result = Invoke-RetentionPrune -Plan $plan -PipelineRoot $pipelineRoot
        foreach ($removed in @($result.Removed)) { Write-ManagerEvent ('pruned ' + $removed.Name + ' (' + (Format-ByteSize ([long]$removed.SizeBytes)) + ')') }
        Write-ManagerEvent ('pruned ' + $result.RemovedCount + ' folder(s), freed ' + (Format-ByteSize $result.RemovedBytes))
        Set-ManagerStatus ('Pruned ' + $result.RemovedCount + ' folder(s).')
        Refresh-BuildOutputs
        Show-ManagerInfo ('Pruned ' + $result.RemovedCount + ' folder(s), freeing ' + (Format-ByteSize $result.RemovedBytes) + '.')
    } catch {
        Show-ManagerError ('Pruning failed: ' + $_.Exception.Message)
    }
}

# ---------------------------------------------------------------------------
# Games tab
# ---------------------------------------------------------------------------
function Refresh-GameDetection {
    $candidates = @(Find-GameDirectories -ExtraRoots @($script:Settings['ExtraGameRoots']))
    $libraries = @(Get-SteamLibraries)
    $script:GameCandidates = $candidates
    $script:SteamLibraries = @($libraries | ForEach-Object { $_.Path })
    if ($script:Ui['lblSteamInfo']) {
        if ($libraries.Count -gt 0) {
            $script:Ui['lblSteamInfo'].Text = ('Steam libraries (read-only): ' + (@($script:SteamLibraries) -join '   |   ') + '   -   detection is read-only; installs into Steam libraries are blocked by default.')
        } else {
            $script:Ui['lblSteamInfo'].Text = 'No Steam installation detected (that is fine: you can still choose a folder manually).'
        }
    }
    foreach ($game in @('rex', 'm2ex')) {
        $prefix = Get-GameUiPrefix -Game $game
        $comboDetected = $script:Ui['cmb' + $prefix + 'Detected']
        $comboBase = $script:Ui['cmb' + $prefix + 'Base']
        $gameCandidates = @($candidates | Where-Object { $_.Game -eq $game })
        $script:GameCandidateIndex[$game] = $gameCandidates
        if ($comboDetected) {
            $comboDetected.Items.Clear()
            [void]$comboDetected.Items.Add('(choose a detected folder...)')
            foreach ($candidate in $gameCandidates) { [void]$comboDetected.Items.Add([string]$candidate.Display) }
            $comboDetected.SelectedIndex = 0
        }
        if ($comboBase) {
            $previousBase = [string]$comboBase.Text
            $comboBase.Items.Clear()
            [void]$comboBase.Items.Add('(none)')
            foreach ($candidate in $gameCandidates) {
                $baseLabel = [string]$candidate.Display
                if ($candidate.Kind -eq 'steam') { $baseLabel += ' [read-only base copy]' }
                [void]$comboBase.Items.Add($baseLabel)
            }
            if ($previousBase) { $comboBase.Text = $previousBase } else { $comboBase.Text = '(none)' }
        }
        $managedRoot = Get-ManagedInstallRoot -Game $game -Settings $script:Settings
        $targetBox = $script:Ui['txt' + $prefix + 'Target']
        if ($targetBox -and -not ([string]$targetBox.Text).Trim()) { $targetBox.Text = $managedRoot }
        $package = Get-LatestBuildPackage -PipelineRoot ([string]$script:Settings['PipelineRoot']) -Game $game
        $infoLabel = $script:Ui['lbl' + $prefix + 'InstallInfo']
        if ($infoLabel) {
            if ($package) {
                $infoLabel.Text = ('Newest package: ' + (Split-Path -Leaf $package.PackagePath) + '  (' + (Format-ByteSize ([long]$package.SizeBytes)) + ', run ' + $package.RunId + ')')
            } else {
                $infoLabel.Text = 'No built package found yet under the configured outbox; run a build first.'
            }
        }
    }
    Write-ManagerEvent ('game detection: ' + $candidates.Count + ' candidate folder(s), ' + $libraries.Count + ' Steam library/libraries')
    Set-ManagerStatus ('Detected ' + $candidates.Count + ' game folder candidate(s).')
}

function Set-GameTargetFromDetection {
    param([ValidateSet('rex', 'm2ex')][string]$Game, [int]$Index)
    $prefix = Get-GameUiPrefix -Game $Game
    $gameCandidates = @($script:GameCandidateIndex[$Game])
    if ($Index -le 0 -or $Index -gt $gameCandidates.Count) { return }
    $candidate = $gameCandidates[$Index - 1]
    if ($candidate.Kind -eq 'steam' -and -not [bool]$script:Settings['AllowSteamWrites']) {
        Show-ManagerInfo -Message ('That folder is inside a Steam library and Steam-library writes are blocked by default.' + "`r`n`r`n" + $candidate.Path + "`r`n`r`nUse Browse to pick a normal folder, or enable the advanced opt-in below (not recommended).")
        return
    }
    $targetBox = $script:Ui['txt' + $prefix + 'Target']
    if ($targetBox) { $targetBox.Text = $candidate.Path }
    $script:Settings['InstallTargets'][$Game] = $candidate.Path
    Save-SettingsQuietly
}

function Start-GameInstallUi {
    param([ValidateSet('rex', 'm2ex')][string]$Game)
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build or installation is already running.'; return }
    Update-SettingsFromUi
    $prefix = Get-GameUiPrefix -Game $Game
    $targetBox = $script:Ui['txt' + $prefix + 'Target']
    $targetDir = ''
    if ($targetBox) { $targetDir = ([string]$targetBox.Text).Trim() }
    if (-not $targetDir) { Show-ManagerError 'Choose an install target folder first (Browse...).'; return }
    $baseCombo = $script:Ui['cmb' + $prefix + 'Base']
    $baseCopy = ''
    if ($baseCombo) {
        $baseCopy = ([string]$baseCombo.Text).Trim()
        if ($baseCopy -eq '(none)' -or $baseCopy.StartsWith('(no candidates')) { $baseCopy = '' }
    }
    $package = Get-LatestBuildPackage -PipelineRoot ([string]$script:Settings['PipelineRoot']) -Game $Game
    if (-not $package) { Show-ManagerError ('No built ' + $Game.ToUpperInvariant() + ' package was found under the configured outbox. Run a build first.'); return }
    $allowSteam = [bool]$script:Settings['AllowSteamWrites']
    $sevenZip = Find-SevenZip
    $plan = Install-GamePackage -Game $Game -PackagePath $package.PackagePath -TargetDir $targetDir `
        -SevenZipPath $sevenZip -BaseCopySource $baseCopy -SteamLibraries $script:SteamLibraries `
        -AllowSteam:$allowSteam -DryRun
    if (-not $plan.Ok) { Show-ManagerError ('The install plan was rejected: ' + $plan.Error) -Caption 'Install plan'; return }
    $steamLine = 'no'
    if ($plan.UnderSteam) { $steamLine = 'YES - advanced opt-in is enabled' }
    $baseLine = '(none: the package is overlaid as-is)'
    if ($plan.BaseCopySource) { $baseLine = $plan.BaseCopySource }
    $message = 'Install this package?{0}{0}Package: {1}  ({2}){0}Target: {3}{0}Base copy: {4}{0}Steam library target: {5}{0}7-Zip: {6}{0}{0}Only the chosen target folder is written. Continue?' -f `
        "`r`n", $package.PackagePath, (Format-ByteSize ([long]$package.SizeBytes)), $plan.TargetDir, $baseLine, $steamLine, $plan.SevenZip
    if (-not (Confirm-ManagerAction -Message $message -Caption 'Managed-copy install')) { return }
    Write-ManagerEvent ('installing ' + $Game + ' from ' + $package.PackagePath + ' -> ' + $plan.TargetDir)
    $result = $null
    $previousCursor = [System.Windows.Forms.Cursor]::Current
    try {
        [System.Windows.Forms.Cursor]::Current = [System.Windows.Forms.Cursors]::WaitCursor
        Set-ManagerStatus ('Installing ' + $Game + ' (the window can look busy while files are copied/extracted)...')
        $result = Install-GamePackage -Game $Game -PackagePath $package.PackagePath -TargetDir $targetDir `
            -SevenZipPath $sevenZip -BaseCopySource $baseCopy -SteamLibraries $script:SteamLibraries `
            -AllowSteam:$allowSteam
    } finally {
        [System.Windows.Forms.Cursor]::Current = $previousCursor
        Set-ManagerIdleUi
    }
    if (-not $result) { Show-ManagerError 'The install did not report a result (see the log).'; return }
    foreach ($step in @($result.Steps)) { Write-ManagerEvent ('install: ' + $step) }
    foreach ($warning in @($result.Warnings)) { Write-ManagerEvent ('install warning: ' + $warning) }
    if ($result.Ok) {
        Set-ManagerStatus ('Installed ' + $Game + ' into ' + $result.TargetDir)
        Show-ManagerInfo -Message ('Install finished successfully.' + "`r`n`r`n" + $result.TargetDir)
    } else {
        Set-ManagerStatus ('Install failed for ' + $Game)
        Show-ManagerError -Message ('Install failed: ' + $result.Error)
    }
    Update-AllSpaceUi
}

function Invoke-AfterBuildInstall {
    param([string]$RunId, [string]$Target)
    $games = @()
    if ($Target -eq 'rex') { $games = @('rex') }
    elseif ($Target -eq 'm2ex') { $games = @('m2ex') }
    else { $games = @('rex', 'm2ex') }
    foreach ($game in $games) {
        try {
            Update-SettingsFromUi
            $prefix = Get-GameUiPrefix -Game $game
            $targetDir = [string]$script:Settings['InstallTargets'][$game]
            $targetBox = $script:Ui['txt' + $prefix + 'Target']
            if (-not $targetDir -and $targetBox) { $targetDir = ([string]$targetBox.Text).Trim() }
            if (-not $targetDir) { Write-ManagerEvent ('install-after-build: no target folder for ' + $game + '; skipping'); continue }
            $package = Get-LatestBuildPackage -PipelineRoot ([string]$script:Settings['PipelineRoot']) -Game $game -RunId $RunId
            if (-not $package) { Write-ManagerEvent ('install-after-build: no ' + $game + ' package in run ' + $RunId + '; skipping'); continue }
            $baseCopy = ''
            if ($script:Settings['BaseCopySources'][$game]) { $baseCopy = [string]$script:Settings['BaseCopySources'][$game] }
            Write-ManagerEvent ('install-after-build: ' + $game + ' -> ' + $targetDir)
            $result = Install-GamePackage -Game $game -PackagePath $package.PackagePath -TargetDir $targetDir `
                -SevenZipPath (Find-SevenZip) -BaseCopySource $baseCopy -SteamLibraries $script:SteamLibraries `
                -AllowSteam:([bool]$script:Settings['AllowSteamWrites'])
            if ($result.Ok) {
                Write-ManagerEvent ('install-after-build: ' + $game + ' installed into ' + $result.TargetDir)
                foreach ($warning in @($result.Warnings)) { Write-ManagerEvent ('install-after-build warning: ' + $warning) }
            } else {
                Write-ManagerEvent ('install-after-build: ' + $game + ' failed: ' + $result.Error)
            }
        } catch {
            Write-ManagerEvent ('install-after-build: ' + $game + ' failed: ' + $_.Exception.Message)
        }
    }
}

function Confirm-SteamOptIn {
    $box = $script:Ui['chkAllowSteam']
    if (-not $box) { return }
    if ($script:ApplyingSettings) {
        # Programmatic sync of an already-saved opt-in: no confirmation dialog.
        if ($script:Settings) { $script:Settings['AllowSteamWrites'] = [bool]$box.Checked }
        return
    }
    if (-not $box.Checked) {
        $script:Settings['AllowSteamWrites'] = $false
        Save-SettingsQuietly
        return
    }
    $answer = Confirm-ManagerAction -Message ("Advanced option: allow managed-copy installs into folders that are inside a Steam library.`r`n`r`nThis can break the game or the Steam installation, and Steam updates may overwrite or repair those files. Managed-copy installs into a normal folder are always available and recommended.`r`n`r`nReally enable Steam-library writes?") -Caption 'Steam-library writes'
    if ($answer) {
        $script:Settings['AllowSteamWrites'] = $true
        Save-SettingsQuietly
        Write-ManagerEvent 'advanced Steam-library install opt-in enabled by the user'
    } else {
        $box.Checked = $false
        $script:Settings['AllowSteamWrites'] = $false
        Save-SettingsQuietly
    }
}

# ---------------------------------------------------------------------------
# Settings tab helpers
# ---------------------------------------------------------------------------
function Save-SettingsFromUi {
    Update-SettingsFromUi
    try {
        Save-ManagerSettings -Settings $script:Settings | Out-Null
        Write-ManagerEvent ('settings saved: ' + (Get-SettingsFilePath))
        $script:Engine = Resolve-ManagerPaths -Settings $script:Settings
        if ($script:Ui['txtEngine']) { $script:Ui['txtEngine'].Text = [string]$script:Engine.EngineScript }
        Update-EngineInfoUi
        Update-AllSpaceUi
        Refresh-BuildOutputs
        Set-ManagerStatus 'Settings saved.'
    } catch {
        Show-ManagerError ('Could not save settings: ' + $_.Exception.Message)
    }
}

function Reload-SettingsFromDisk {
    try {
        $state = Read-ManagerSettings
        $script:SettingsState = $state
        $script:Settings = $state.Settings
        $script:Engine = Resolve-ManagerPaths -Settings $script:Settings
        Apply-SettingsToUi
        Refresh-PrerequisiteGrid
        Refresh-BuildOutputs
        if ($state.Warning) { Write-ManagerEvent ('settings warning: ' + $state.Warning) }
        Write-ManagerEvent 'settings reloaded from disk'
        Set-ManagerStatus 'Settings reloaded.'
    } catch {
        Show-ManagerError ('Could not reload settings: ' + $_.Exception.Message)
    }
}

function Reset-SettingsToDefaults {
    if (-not (Confirm-ManagerAction -Message 'Reset every setting to the built-in defaults and save them?' -Caption 'Reset settings')) { return }
    try {
        $script:Settings = Normalize-ManagerSettings -Settings (Get-DefaultSettings)
        $script:Engine = Resolve-ManagerPaths -Settings $script:Settings
        Apply-SettingsToUi
        Save-ManagerSettings -Settings $script:Settings | Out-Null
        Refresh-BuildOutputs
        Write-ManagerEvent 'settings reset to defaults'
        Set-ManagerStatus 'Settings reset to defaults.'
    } catch {
        Show-ManagerError ('Could not reset settings: ' + $_.Exception.Message)
    }
}

function Open-FolderSafe {
    param([string]$Path)
    if (-not $Path) { return }
    try {
        if (-not (Test-Path -LiteralPath $Path)) {
            New-Item -ItemType Directory -Path $Path -Force | Out-Null
        }
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $Path + '"') | Out-Null
    } catch {
        Show-ManagerError ('Could not open the folder: ' + $_.Exception.Message)
    }
}

function Remove-StaleBuildLock {
    $stateDirectory = [IO.Path]::Combine([string]$script:Settings['PipelineRoot'], 'state')
    $lockPath = [IO.Path]::Combine($stateDirectory, 'build.lock')
    if (-not (Test-Path -LiteralPath $lockPath)) {
        Show-ManagerInfo 'No build lock file exists (nothing to clean up).'
        return
    }
    if ($script:ActiveRunner) { Show-ManagerInfo 'A build is running in this manager; stop it before touching the lock.'; return }
    $content = ''
    try { $content = [string](Get-Content -LiteralPath $lockPath -Raw -ErrorAction SilentlyContinue) } catch { $content = '' }
    $message = ("A build lock file exists:`r`n`r`n$lockPath`r`n`r`n" + $content + "`r`n`r`nA lock is only left behind when a build process was killed or the machine restarted mid-build; it then blocks the next build. Delete it?`r`n`r`nDo not delete it if another build is still running elsewhere.")
    if (-not (Confirm-ManagerAction -Message $message -Caption 'Remove stale build lock')) { return }
    try {
        Remove-Item -LiteralPath $lockPath -Force
        Write-ManagerEvent ('removed build lock: ' + $lockPath)
        Set-ManagerStatus 'Build lock removed.'
    } catch {
        Show-ManagerError ('Could not remove the lock: ' + $_.Exception.Message)
    }
}

function Update-LockInfoUi {
    if (-not $script:Ui['lblLockInfo']) { return }
    $lockPath = [IO.Path]::Combine([string]$script:Settings['PipelineRoot'], 'state', 'build.lock')
    if (Test-Path -LiteralPath $lockPath) {
        $script:Ui['lblLockInfo'].Text = 'Lock file present: ' + $lockPath
        $script:Ui['lblLockInfo'].ForeColor = [System.Drawing.Color]::FromArgb(170, 100, 0)
    } else {
        $script:Ui['lblLockInfo'].Text = 'No build lock file (normal).'
        $script:Ui['lblLockInfo'].ForeColor = [System.Drawing.Color]::DimGray
    }
}

# ---------------------------------------------------------------------------
# WinForms UI construction
# ---------------------------------------------------------------------------
function Set-ControlPlacement {
    param($Control, [int]$X, [int]$Y, [int]$Width = 0, [int]$Height = 0)
    $Control.Location = New-Object System.Drawing.Point($X, $Y)
    if ($Width -gt 0 -and $Height -gt 0) { $Control.Size = New-Object System.Drawing.Size($Width, $Height) }
    return $Control
}

function Add-UiLabel {
    param($Parent, [string]$Text = '', [int]$X = 0, [int]$Y = 0, [int]$Width = 200, [int]$Height = 20)
    $control = New-Object System.Windows.Forms.Label
    $control.Text = $Text
    $control.AutoSize = $false
    $control.Size = New-Object System.Drawing.Size($Width, $Height)
    $control.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    [void]$Parent.Controls.Add((Set-ControlPlacement $control $X $Y))
    return $control
}

function Add-UiTextBox {
    param($Parent, [string]$Text = '', [int]$X = 0, [int]$Y = 0, [int]$Width = 200)
    $control = New-Object System.Windows.Forms.TextBox
    $control.Text = $Text
    $control.Width = $Width
    $control.Location = New-Object System.Drawing.Point($X, $Y)
    [void]$Parent.Controls.Add($control)
    return $control
}

function Add-UiButton {
    param($Parent, [string]$Text = '', [int]$X = 0, [int]$Y = 0, [int]$Width = 110, [int]$Height = 26)
    $control = New-Object System.Windows.Forms.Button
    $control.Text = $Text
    $control.Size = New-Object System.Drawing.Size($Width, $Height)
    $control.Location = New-Object System.Drawing.Point($X, $Y)
    $control.UseVisualStyleBackColor = $true
    [void]$Parent.Controls.Add($control)
    return $control
}

function Add-UiCheckBox {
    param($Parent, [string]$Text = '', [int]$X = 0, [int]$Y = 0, [int]$Width = 300, [int]$Height = 22)
    $control = New-Object System.Windows.Forms.CheckBox
    $control.Text = $Text
    $control.Size = New-Object System.Drawing.Size($Width, $Height)
    $control.Location = New-Object System.Drawing.Point($X, $Y)
    $control.UseVisualStyleBackColor = $true
    [void]$Parent.Controls.Add($control)
    return $control
}

function Add-UiRadio {
    param($Parent, [string]$Text = '', [int]$X = 0, [int]$Y = 0, [int]$Width = 200, [int]$Height = 22)
    $control = New-Object System.Windows.Forms.RadioButton
    $control.Text = $Text
    $control.Size = New-Object System.Drawing.Size($Width, $Height)
    $control.Location = New-Object System.Drawing.Point($X, $Y)
    $control.UseVisualStyleBackColor = $true
    [void]$Parent.Controls.Add($control)
    return $control
}

function Add-UiComboBox {
    param($Parent, [int]$X = 0, [int]$Y = 0, [int]$Width = 200, [switch]$Editable)
    $control = New-Object System.Windows.Forms.ComboBox
    $control.Width = $Width
    $control.Location = New-Object System.Drawing.Point($X, $Y)
    if ($Editable) { $control.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDown }
    else { $control.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList }
    [void]$Parent.Controls.Add($control)
    return $control
}

function Add-UiGroupBox {
    param($Parent, [string]$Text = '', [int]$X = 0, [int]$Y = 0, [int]$Width = 300, [int]$Height = 150)
    $control = New-Object System.Windows.Forms.GroupBox
    $control.Text = $Text
    $control.Size = New-Object System.Drawing.Size($Width, $Height)
    $control.Location = New-Object System.Drawing.Point($X, $Y)
    [void]$Parent.Controls.Add($control)
    return $control
}

function Add-GridColumn {
    param($Grid, [string]$Name, [string]$Header, [int]$Weight)
    $index = $Grid.Columns.Add($Name, $Header)
    $Grid.Columns[$index].FillWeight = $Weight
    $Grid.Columns[$index].SortMode = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable
    return $Grid.Columns[$index]
}

function Build-BuildTab {
    param($Page)
    $script:Ui['lblEngineInfo'] = Add-UiLabel -Parent $Page -Text '' -X 12 -Y 8 -Width 1040 -Height 20
    $script:Ui['lblEngineInfo'].Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $script:Ui['lblDiskInfo'] = Add-UiLabel -Parent $Page -Text '' -X 12 -Y 30 -Width 1040 -Height 20
    $script:Ui['lblDiskInfo'].ForeColor = [System.Drawing.Color]::DimGray

    $sourceGroup = Add-UiGroupBox -Parent $Page -Text 'Source' -X 12 -Y 58 -Width 1044 -Height 232
    [void](Add-UiLabel -Parent $sourceGroup -Text 'Repository URL:' -X 16 -Y 28 -Width 116)
    $script:Ui['txtRepoUrl'] = Add-UiTextBox -Parent $sourceGroup -X 138 -Y 25 -Width 762
    $script:Ui['rbZip'] = Add-UiRadio -Parent $sourceGroup -Text 'Zip file' -X 16 -Y 56 -Width 116
    $script:Ui['txtZip'] = Add-UiTextBox -Parent $sourceGroup -X 138 -Y 55 -Width 762
    $script:Ui['btnBrowseZip'] = Add-UiButton -Parent $sourceGroup -Text 'Browse...' -X 910 -Y 54 -Width 112
    $script:Ui['rbFolder'] = Add-UiRadio -Parent $sourceGroup -Text 'Source folder' -X 16 -Y 86 -Width 116
    $script:Ui['txtFolder'] = Add-UiTextBox -Parent $sourceGroup -X 138 -Y 85 -Width 762
    $script:Ui['btnBrowseFolder'] = Add-UiButton -Parent $sourceGroup -Text 'Browse...' -X 910 -Y 84 -Width 112
    $script:Ui['rbBranch'] = Add-UiRadio -Parent $sourceGroup -Text 'Git branch (managed clone)' -X 16 -Y 116 -Width 250
    $script:Ui['cmbBranch'] = Add-UiComboBox -Parent $sourceGroup -X 268 -Y 115 -Width 300 -Editable
    $script:Ui['btnRefreshBranches'] = Add-UiButton -Parent $sourceGroup -Text 'Refresh list' -X 578 -Y 114 -Width 112
    $script:Ui['btnBrowseBranch'] = Add-UiButton -Parent $sourceGroup -Text 'Local clone...' -X 698 -Y 114 -Width 130
    $script:Ui['chkUpdateBeforeBuild'] = Add-UiCheckBox -Parent $sourceGroup -Text 'Update the managed clone to the latest 2022 commit before building' -X 138 -Y 140 -Width 430
    $script:Ui['chkLocalClone'] = Add-UiCheckBox -Parent $sourceGroup -Text 'Use my own local clone (never auto-fetched/updated by this tool)' -X 580 -Y 140 -Width 452
    $script:Ui['txtLocalClonePath'] = Add-UiTextBox -Parent $sourceGroup -X 138 -Y 164 -Width 762
    $script:Ui['btnBrowseLocalClone'] = Add-UiButton -Parent $sourceGroup -Text 'Browse...' -X 910 -Y 162 -Width 112
    $script:Ui['lblBranchInfo'] = Add-UiLabel -Parent $sourceGroup -Text 'Git + access to the private repository required (GitHub Desktop is optional); otherwise use the zip/folder source.' -X 138 -Y 188 -Width 862 -Height 18
    $script:Ui['lblBranchInfo'].ForeColor = [System.Drawing.Color]::DimGray
    $script:Ui['lblBranchHint'] = Add-UiLabel -Parent $sourceGroup -Text 'Repository URL: any branch with the dual-game layout (romans.sln + medieval2.sln). Managed clone: the tool fetches the latest branch commit before every Build; a dry run never fetches.' -X 138 -Y 208 -Width 862 -Height 18
    $script:Ui['lblBranchHint'].ForeColor = [System.Drawing.Color]::DimGray

    $optionsGroup = Add-UiGroupBox -Parent $Page -Text 'Build options' -X 12 -Y 298 -Width 1044 -Height 126
    [void](Add-UiLabel -Parent $optionsGroup -Text 'Configuration:' -X 16 -Y 26 -Width 96)
    $script:Ui['cmbConfig'] = Add-UiComboBox -Parent $optionsGroup -X 116 -Y 24 -Width 150
    foreach ($item in @('Fast', 'Debug', 'Release', 'Bench', 'Retail')) { [void]$script:Ui['cmbConfig'].Items.Add($item) }
    [void](Add-UiLabel -Parent $optionsGroup -Text 'Target:' -X 290 -Y 26 -Width 60)
    $script:Ui['cmbTarget'] = Add-UiComboBox -Parent $optionsGroup -X 350 -Y 24 -Width 210
    foreach ($item in @('REX only', 'M2EX only', 'Both (REX + M2EX)')) { [void]$script:Ui['cmbTarget'].Items.Add($item) }
    [void](Add-UiLabel -Parent $optionsGroup -Text 'VS channel (minimal profile):' -X 584 -Y 26 -Width 180)
    $script:Ui['cmbVsChannel'] = Add-UiComboBox -Parent $optionsGroup -X 766 -Y 24 -Width 110
    foreach ($item in @('Stable', 'Insiders')) { [void]$script:Ui['cmbVsChannel'].Items.Add($item) }
    $script:Ui['chkForce'] = Add-UiCheckBox -Parent $optionsGroup -Text 'Force: replace/refresh an existing source tree' -X 16 -Y 54 -Width 370
    $script:Ui['chkSkipInstall'] = Add-UiCheckBox -Parent $optionsGroup -Text 'Skip prerequisite installation (tools already present)' -X 400 -Y 54 -Width 420
    $fastHint = Add-UiLabel -Parent $optionsGroup -Text 'Fast = quickest compile check, Bench = profiling, Debug = stepping, Release = optimised test build, Retail = shipping. Fast/Bench are development configurations: upstream build.py cannot select them, so the engine packages them with the tool''s native zip packager (<GAME>-<Config>.zip). The VS channel is used only by the Minimal build-only profile; Repository README parity installs the Insiders channel.' -X 16 -Y 80 -Width 1010 -Height 40
    $fastHint.ForeColor = [System.Drawing.Color]::DimGray

    $actionsGroup = Add-UiGroupBox -Parent $Page -Text 'Actions' -X 12 -Y 432 -Width 1044 -Height 74
    $script:Ui['btnBuild'] = Add-UiButton -Parent $actionsGroup -Text 'Build' -X 16 -Y 24 -Width 140 -Height 32
    $script:Ui['btnBuild'].Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $script:Ui['btnDryRun'] = Add-UiButton -Parent $actionsGroup -Text 'Dry run (readiness check)' -X 166 -Y 24 -Width 190 -Height 32
    $script:Ui['btnStop'] = Add-UiButton -Parent $actionsGroup -Text 'Stop' -X 366 -Y 24 -Width 90 -Height 32
    $script:Ui['btnStop'].Enabled = $false
    $script:Ui['btnOpenOutput'] = Add-UiButton -Parent $actionsGroup -Text 'Open output folder' -X 466 -Y 24 -Width 150 -Height 32
    $script:Ui['lblRunState'] = Add-UiLabel -Parent $actionsGroup -Text '' -X 630 -Y 28 -Width 398 -Height 22
    $script:Ui['lblRunState'].ForeColor = [System.Drawing.Color]::DimGray

    $spaceGroup = Add-UiGroupBox -Parent $Page -Text 'Estimated space (predicted need vs free space)' -X 12 -Y 514 -Width 1044 -Height 68
    $spaceBox = New-Object System.Windows.Forms.TextBox
    $spaceBox.Multiline = $true
    $spaceBox.ReadOnly = $true
    $spaceBox.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $spaceBox.WordWrap = $false
    $spaceBox.Font = New-Object System.Drawing.Font('Consolas', 8.5)
    $spaceBox.BackColor = [System.Drawing.Color]::White
    $spaceBox.Location = New-Object System.Drawing.Point(16, 16)
    $spaceBox.Size = New-Object System.Drawing.Size(890, 44)
    $spaceBox.Text = 'Checking free space...'
    [void]$spaceGroup.Controls.Add($spaceBox)
    $script:Ui['lblBuildSpace'] = $spaceBox
    $script:Ui['btnRefreshSpace'] = Add-UiButton -Parent $spaceGroup -Text 'Refresh estimate' -X 912 -Y 16 -Width 116 -Height 28
}

function Build-BranchesTab {
    param($Page)
    $info = Add-UiLabel -Parent $Page -Text 'Local branch repository — LOCAL ONLY for create/merge; remote writes are explicit, fast-forward-only and confirmed (no force-push). Create remote branches, merge remote branches into a remote branch, and upload local branches to the configured remote repository.' -X 12 -Y 8 -Width 1044 -Height 34
    $info.ForeColor = [System.Drawing.Color]::DimGray
    [void](Add-UiLabel -Parent $Page -Text 'Branch repository (bare):' -X 12 -Y 50 -Width 170)
    $script:Ui['txtBranchRepoPath'] = Add-UiTextBox -Parent $Page -X 182 -Y 47 -Width 600
    $script:Ui['btnBrowseBranchRepo'] = Add-UiButton -Parent $Page -Text 'Browse...' -X 792 -Y 46 -Width 100
    $script:Ui['btnRefreshBranchCatalog'] = Add-UiButton -Parent $Page -Text 'Refresh branches' -X 902 -Y 46 -Width 150
    $script:Ui['lblBranchCatalogInfo'] = Add-UiLabel -Parent $Page -Text 'Press "Refresh branches" to list local and remote branches and their descriptions (latest commit, note, .github/branch-description.md, GitHub PR info).' -X 12 -Y 78 -Width 1044 -Height 32
    $script:Ui['lblBranchCatalogInfo'].ForeColor = [System.Drawing.Color]::DimGray

    $localGroup = Add-UiGroupBox -Parent $Page -Text 'Local branches (local only; description shown)' -X 12 -Y 114 -Width 510 -Height 188
    $localList = New-Object System.Windows.Forms.ListBox
    $localList.Location = New-Object System.Drawing.Point(12, 22)
    $localList.Size = New-Object System.Drawing.Size(486, 118)
    [void]$localGroup.Controls.Add($localList)
    $script:Ui['lstLocalBranches'] = $localList
    $script:Ui['btnPushLocalBranch'] = Add-UiButton -Parent $localGroup -Text 'Push selected local branch to remote...' -X 12 -Y 148 -Width 230 -Height 28
    $script:Ui['btnEditLocalDescription'] = Add-UiButton -Parent $localGroup -Text 'Edit local description...' -X 248 -Y 148 -Width 220 -Height 28
    $remoteGroup = Add-UiGroupBox -Parent $Page -Text 'Remote branches (source repository; description shown)' -X 530 -Y 114 -Width 526 -Height 188
    $remoteList = New-Object System.Windows.Forms.ListBox
    $remoteList.Location = New-Object System.Drawing.Point(12, 22)
    $remoteList.Size = New-Object System.Drawing.Size(502, 118)
    [void]$remoteGroup.Controls.Add($remoteList)
    $script:Ui['lstRemoteBranches'] = $remoteList
    $script:Ui['btnEditRemoteDescription'] = Add-UiButton -Parent $remoteGroup -Text 'Edit remote description...' -X 12 -Y 148 -Width 200 -Height 28
    $remoteHint = Add-UiLabel -Parent $remoteGroup -Text 'Remote branches are used as bases/sources and are only written by the confirmed push / remote-merge actions (fast-forward only). Descriptions come from your note, the branch file, or a GitHub PR.' -X 222 -Y 146 -Width 292 -Height 34
    $remoteHint.ForeColor = [System.Drawing.Color]::DimGray

    $createGroup = Add-UiGroupBox -Parent $Page -Text 'Create local branch (from a base; optional auto-merge of sources into the new branch; optional push)' -X 12 -Y 314 -Width 1044 -Height 198
    [void](Add-UiLabel -Parent $createGroup -Text 'New branch name:' -X 16 -Y 28 -Width 104)
    $script:Ui['txtNewBranchName'] = Add-UiTextBox -Parent $createGroup -X 124 -Y 25 -Width 210
    [void](Add-UiLabel -Parent $createGroup -Text 'Base branch:' -X 352 -Y 28 -Width 76)
    $script:Ui['cmbNewBranchBase'] = Add-UiComboBox -Parent $createGroup -X 432 -Y 25 -Width 290 -Editable
    [void](Add-UiLabel -Parent $createGroup -Text 'Also merge these branches into the new branch (optional; local names, remote entries start with origin/):' -X 16 -Y 58 -Width 800)
    $newMerge = New-Object System.Windows.Forms.CheckedListBox
    $newMerge.Location = New-Object System.Drawing.Point(16, 80)
    $newMerge.Size = New-Object System.Drawing.Size(430, 76)
    $newMerge.CheckOnClick = $true
    $newMerge.IntegralHeight = $false
    [void]$createGroup.Controls.Add($newMerge)
    $script:Ui['clbNewBranchMerge'] = $newMerge
    $script:Ui['chkPushNewBranch'] = Add-UiCheckBox -Parent $createGroup -Text 'Also create the remote branch (push the new branch to the remote)' -X 16 -Y 162 -Width 470 -Height 24
    $script:Ui['btnCreateLocalBranch'] = Add-UiButton -Parent $createGroup -Text 'Create local branch' -X 470 -Y 80 -Width 200 -Height 30
    $createHint = Add-UiLabel -Parent $createGroup -Text 'Creates a local branch only unless the push box is ticked (then the remote branch is created too; confirmed first). All ticked sources are merged (auto-merge only): a conflict cancels the whole operation and no new branch is created. A failed push keeps the local branch and reports the remote was not created.' -X 470 -Y 116 -Width 556 -Height 60
    $createHint.ForeColor = [System.Drawing.Color]::DimGray

    $mergeGroup = Add-UiGroupBox -Parent $Page -Text 'Merge into existing local branch (auto-merge only)' -X 12 -Y 524 -Width 1044 -Height 202
    [void](Add-UiLabel -Parent $mergeGroup -Text 'Target local branch:' -X 16 -Y 28 -Width 130)
    $script:Ui['cmbMergeTarget'] = Add-UiComboBox -Parent $mergeGroup -X 150 -Y 25 -Width 280
    [void](Add-UiLabel -Parent $mergeGroup -Text 'Sources to merge into the target (local + remote; the target itself is excluded):' -X 16 -Y 58 -Width 700)
    $sources = New-Object System.Windows.Forms.CheckedListBox
    $sources.Location = New-Object System.Drawing.Point(16, 80)
    $sources.Size = New-Object System.Drawing.Size(430, 108)
    $sources.CheckOnClick = $true
    $sources.IntegralHeight = $false
    [void]$mergeGroup.Controls.Add($sources)
    $script:Ui['clbMergeSources'] = $sources
    $script:Ui['btnMergeBranches'] = Add-UiButton -Parent $mergeGroup -Text 'Merge into target' -X 470 -Y 80 -Width 200 -Height 30
    $mergeHint = Add-UiLabel -Parent $mergeGroup -Text 'Auto-merge only: a conflict or any merge failure cancels the whole merge and leaves the target unchanged (no partial merge, no conflict markers). Fast-forward merges are allowed. This merges into a LOCAL branch (nothing is pushed); use the remote merge below to push.' -X 470 -Y 116 -Width 556 -Height 76
    $mergeHint.ForeColor = [System.Drawing.Color]::DimGray

    $remoteMergeGroup = Add-UiGroupBox -Parent $Page -Text 'Merge remote branches into a remote branch (push; confirmed, fast-forward only)' -X 12 -Y 738 -Width 1044 -Height 214
    [void](Add-UiLabel -Parent $remoteMergeGroup -Text 'Remote target branch:' -X 16 -Y 28 -Width 150)
    $script:Ui['cmbRemoteMergeTarget'] = Add-UiComboBox -Parent $remoteMergeGroup -X 176 -Y 25 -Width 300
    [void](Add-UiLabel -Parent $remoteMergeGroup -Text 'Remote sources to merge into the target (remote branch names; the target itself is excluded):' -X 16 -Y 58 -Width 700)
    $remoteSources = New-Object System.Windows.Forms.CheckedListBox
    $remoteSources.Location = New-Object System.Drawing.Point(16, 80)
    $remoteSources.Size = New-Object System.Drawing.Size(430, 86)
    $remoteSources.CheckOnClick = $true
    $remoteSources.IntegralHeight = $false
    [void]$remoteMergeGroup.Controls.Add($remoteSources)
    $script:Ui['clbRemoteMergeSources'] = $remoteSources
    $script:Ui['btnMergeRemoteBranches'] = Add-UiButton -Parent $remoteMergeGroup -Text 'Merge remote branches...' -X 470 -Y 80 -Width 230 -Height 30
    $remoteMergeHint = Add-UiLabel -Parent $remoteMergeGroup -Text 'Confirmed first. Fetches the remote target and sources, merges (auto-merge only, fast-forward allowed) and pushes ONLY the target branch (never force). A conflict or push failure leaves the remote branch unchanged and restores (or removes) the local target. The local branch named like the target is created or fast-forwarded to match; a local target ahead of the remote is refused.' -X 470 -Y 114 -Width 556 -Height 90
    $remoteMergeHint.ForeColor = [System.Drawing.Color]::DimGray

    $script:Ui['lblBranchDetails'] = Add-UiLabel -Parent $Page -Text 'Select a local or remote branch to see its description, commit summary and GitHub PR info.' -X 12 -Y 958 -Width 1044 -Height 68
    $script:Ui['lblBranchDetails'].ForeColor = [System.Drawing.Color]::DimGray
    $script:Ui['lblBranchDetails'].Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $script:Ui['lblBranchTabStatus'] = Add-UiLabel -Parent $Page -Text 'Branches not loaded yet — press "Refresh branches".' -X 12 -Y 1032 -Width 1044 -Height 34
    $script:Ui['lblBranchTabStatus'].ForeColor = [System.Drawing.Color]::DimGray
}

function Build-DependenciesTab {
    param($Page)
    $script:Ui['btnCheckPrereqs'] = Add-UiButton -Parent $Page -Text 'Check again' -X 12 -Y 10 -Width 130 -Height 28
    $script:Ui['btnInstallPrereqs'] = Add-UiButton -Parent $Page -Text 'Install / repair missing...' -X 150 -Y 10 -Width 210 -Height 28
    $note = Add-UiLabel -Parent $Page -Text 'Installs use the existing build engine (-PrerequisitesOnly) with official installers; sizes are approximate first-install estimates.' -X 372 -Y 14 -Width 690 -Height 20
    $note.ForeColor = [System.Drawing.Color]::DimGray
    $script:Ui['lblPrereqSummary'] = Add-UiLabel -Parent $Page -Text '' -X 12 -Y 44 -Width 1044 -Height 34
    $script:Ui['lblPrereqSummary'].Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $script:Ui['lblVsProfileInfo'] = Add-UiLabel -Parent $Page -Text '' -X 12 -Y 80 -Width 1044 -Height 18
    $script:Ui['lblVsProfileInfo'].ForeColor = [System.Drawing.Color]::DimGray
    $script:Ui['lblGithubDesktopInfo'] = Add-UiLabel -Parent $Page -Text 'GitHub Desktop (optional, never required): not installed automatically during a build.' -X 12 -Y 104 -Width 770 -Height 32
    $script:Ui['lblGithubDesktopInfo'].ForeColor = [System.Drawing.Color]::DimGray
    $script:Ui['btnInstallGithubDesktop'] = Add-UiButton -Parent $Page -Text 'Install GitHub Desktop (optional)...' -X 800 -Y 102 -Width 256 -Height 28
    $depsSpaceBox = New-Object System.Windows.Forms.TextBox
    $depsSpaceBox.Multiline = $true
    $depsSpaceBox.ReadOnly = $true
    $depsSpaceBox.ScrollBars = [System.Windows.Forms.ScrollBars]::Both
    $depsSpaceBox.WordWrap = $false
    $depsSpaceBox.Font = New-Object System.Drawing.Font('Consolas', 8.5)
    $depsSpaceBox.BackColor = [System.Drawing.Color]::White
    $depsSpaceBox.Location = New-Object System.Drawing.Point(12, 140)
    $depsSpaceBox.Size = New-Object System.Drawing.Size(1044, 64)
    [void]$Page.Controls.Add($depsSpaceBox)
    $script:Ui['lblDepsSpaceInfo'] = $depsSpaceBox

    $grid = New-Object System.Windows.Forms.DataGridView
    $grid.Location = New-Object System.Drawing.Point(12, 210)
    $grid.Size = New-Object System.Drawing.Size(1044, 280)
    $grid.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right -bor [System.Windows.Forms.AnchorStyles]::Bottom
    $grid.AllowUserToAddRows = $false
    $grid.AllowUserToDeleteRows = $false
    $grid.AllowUserToResizeRows = $false
    $grid.ReadOnly = $true
    $grid.RowHeadersVisible = $false
    $grid.SelectionMode = [System.Windows.Forms.DataGridViewSelectionMode]::FullRowSelect
    $grid.MultiSelect = $false
    $grid.AutoSizeColumnsMode = [System.Windows.Forms.DataGridViewAutoSizeColumnsMode]::Fill
    $grid.BackgroundColor = [System.Drawing.Color]::White
    [void]$Page.Controls.Add($grid)
    $script:Ui['gridPrereqs'] = $grid
    [void](Add-GridColumn -Grid $grid -Name 'component' -Header 'Component' -Weight 190)
    [void](Add-GridColumn -Grid $grid -Name 'required' -Header 'Required' -Weight 65)
    [void](Add-GridColumn -Grid $grid -Name 'status' -Header 'Status' -Weight 70)
    [void](Add-GridColumn -Grid $grid -Name 'version' -Header 'Version' -Weight 120)
    [void](Add-GridColumn -Grid $grid -Name 'componentpath' -Header 'Path' -Weight 230)
    [void](Add-GridColumn -Grid $grid -Name 'download' -Header 'Download' -Weight 70)
    [void](Add-GridColumn -Grid $grid -Name 'install' -Header 'Installed' -Weight 70)
    [void](Add-GridColumn -Grid $grid -Name 'detail' -Header 'Detail' -Weight 300)

    $note2 = Add-UiLabel -Parent $Page -Text ("Sizes are estimates only (Visual Studio and vcpkg vary with the feeds and caches). Visual Studio installation can take 30-60 minutes and may request a reboot." + "`r`n" + 'The manager runs elevated; the buttons are disabled while another step is running. GitHub Desktop is optional and never required for a build.') -X 12 -Y 496 -Width 1044 -Height 40
    $note2.ForeColor = [System.Drawing.Color]::DimGray
}

function Build-StorageTab {
    param($Page)
    $script:Ui['lblStorageInfo'] = Add-UiLabel -Parent $Page -Text '' -X 12 -Y 8 -Width 1044 -Height 20
    $script:Ui['lblStorageInfo'].Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    [void](Add-UiLabel -Parent $Page -Text 'Keep the newest' -X 12 -Y 38 -Width 100)
    $numKeep = New-Object System.Windows.Forms.NumericUpDown
    $numKeep.Location = New-Object System.Drawing.Point(116, 36)
    $numKeep.Size = New-Object System.Drawing.Size(64, 24)
    $numKeep.Minimum = [decimal]1
    $numKeep.Maximum = [decimal]100
    $numKeep.Value = [decimal]2
    [void]$Page.Controls.Add($numKeep)
    $script:Ui['numKeep'] = $numKeep
    [void](Add-UiLabel -Parent $Page -Text 'build output folders; older folders can be pruned.' -X 190 -Y 38 -Width 360)
    $script:Ui['btnRefreshOutputs'] = Add-UiButton -Parent $Page -Text 'Refresh' -X 570 -Y 34 -Width 100 -Height 28
    $script:Ui['btnPruneOutputs'] = Add-UiButton -Parent $Page -Text 'Prune older folders...' -X 680 -Y 34 -Width 180 -Height 28
    $script:Ui['btnOpenOutbox'] = Add-UiButton -Parent $Page -Text 'Open outbox folder' -X 870 -Y 34 -Width 170 -Height 28

    $list = New-Object System.Windows.Forms.ListView
    $list.Location = New-Object System.Drawing.Point(12, 72)
    $list.Size = New-Object System.Drawing.Size(1044, 330)
    $list.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right -bor [System.Windows.Forms.AnchorStyles]::Bottom
    $list.View = [System.Windows.Forms.View]::Details
    $list.FullRowSelect = $true
    $list.MultiSelect = $false
    [void]$list.Columns.Add('Run ID', 340)
    [void]$list.Columns.Add('Finished (local)', 170)
    [void]$list.Columns.Add('Games', 110)
    [void]$list.Columns.Add('Result', 100)
    [void]$list.Columns.Add('Size', 100)
    [void]$Page.Controls.Add($list)
    $script:Ui['listOutputs'] = $list
    $script:Ui['lblPruneNote'] = Add-UiLabel -Parent $Page -Text '' -X 12 -Y 412 -Width 1044 -Height 40
    $script:Ui['lblPruneNote'].ForeColor = [System.Drawing.Color]::DimGray
}

function Build-GamesTab {
    param($Page)
    $script:Ui['btnDetectGames'] = Add-UiButton -Parent $Page -Text 'Detect game folders' -X 12 -Y 8 -Width 170 -Height 28
    $script:Ui['lblSteamInfo'] = Add-UiLabel -Parent $Page -Text 'Steam detection has not run yet.' -X 190 -Y 12 -Width 866 -Height 22
    $script:Ui['lblSteamInfo'].ForeColor = [System.Drawing.Color]::DimGray
    $script:Ui['chkAllowSteam'] = Add-UiCheckBox -Parent $Page -Text 'Advanced: allow managed-copy installs into a Steam library (NOT recommended; off by default)' -X 12 -Y 38 -Width 800
    $script:Ui['chkAllowSteam'].ForeColor = [System.Drawing.Color]::Firebrick

    foreach ($game in @('rex', 'm2ex')) {
        $prefix = Get-GameUiPrefix -Game $game
        $display = if ($game -eq 'rex') { 'REX (Rome: Total War) installation' } else { 'M2EX (Medieval II: Total War) installation' }
        $top = if ($game -eq 'rex') { 68 } else { 250 }
        $group = Add-UiGroupBox -Parent $Page -Text $display -X 12 -Y $top -Width 1044 -Height 172
        [void](Add-UiLabel -Parent $group -Text 'Detected folder:' -X 16 -Y 26 -Width 120)
        $detected = Add-UiComboBox -Parent $group -X 140 -Y 24 -Width 860
        $script:Ui['cmb' + $prefix + 'Detected'] = $detected
        [void](Add-UiLabel -Parent $group -Text 'Install target:' -X 16 -Y 56 -Width 120)
        $targetBox = Add-UiTextBox -Parent $group -X 140 -Y 55 -Width 740
        $script:Ui['txt' + $prefix + 'Target'] = $targetBox
        $script:Ui['btn' + $prefix + 'TargetBrowse'] = Add-UiButton -Parent $group -Text 'Browse...' -X 888 -Y 53 -Width 112
        [void](Add-UiLabel -Parent $group -Text 'Base copy from (optional):' -X 16 -Y 88 -Width 160)
        $baseCombo = Add-UiComboBox -Parent $group -X 180 -Y 86 -Width 700 -Editable
        $script:Ui['cmb' + $prefix + 'Base'] = $baseCombo
        $script:Ui['btn' + $prefix + 'BaseBrowse'] = Add-UiButton -Parent $group -Text 'Browse...' -X 888 -Y 84 -Width 112
        $script:Ui['btn' + $prefix + 'Install'] = Add-UiButton -Parent $group -Text 'Install latest now...' -X 16 -Y 122 -Width 190 -Height 30
        $info = Add-UiLabel -Parent $group -Text 'No built package found yet.' -X 220 -Y 126 -Width 810 -Height 22
        $info.ForeColor = [System.Drawing.Color]::DimGray
        $script:Ui['lbl' + $prefix + 'InstallInfo'] = $info
    }

    $script:Ui['chkInstallAfterBuild'] = Add-UiCheckBox -Parent $Page -Text 'Install the latest package into these targets after each successful build' -X 12 -Y 432 -Width 760
    $note = Add-UiLabel -Parent $Page -Text ("Installs are managed copies: the chosen target folder receives the package (optionally over a base-copy of a vanilla game folder). A target is only written after confirmation." + "`r`n" + 'Steam libraries are detected read-only and refused as install targets unless the advanced opt-in above is enabled.') -X 12 -Y 458 -Width 1044 -Height 40
    $note.ForeColor = [System.Drawing.Color]::DimGray
}

function Build-SettingsTab {
    param($Page)
    $pathsGroup = Add-UiGroupBox -Parent $Page -Text 'Paths and build engine' -X 12 -Y 8 -Width 1044 -Height 230
    $rows = @(
        @{ Label = 'Build engine:'; Key = 'txtEngine'; Browse = 'btnBrowseEngine'; ReadOnly = $true },
        @{ Label = 'Repo path:'; Key = 'txtRepoPath'; Browse = 'btnBrowseRepo'; ReadOnly = $false },
        @{ Label = 'Pipeline root:'; Key = 'txtPipelineRoot'; Browse = 'btnBrowsePipeline'; ReadOnly = $false },
        @{ Label = 'Tools dir:'; Key = 'txtToolsDir'; Browse = 'btnBrowseTools'; ReadOnly = $false },
        @{ Label = 'Download cache:'; Key = 'txtDownloadCache'; Browse = 'btnBrowseDownloadCache'; ReadOnly = $false },
        @{ Label = 'Managed install root:'; Key = 'txtManagedRoot'; Browse = 'btnBrowseManagedRoot'; ReadOnly = $false }
    )
    $y = 26
    foreach ($row in $rows) {
        [void](Add-UiLabel -Parent $pathsGroup -Text $row.Label -X 16 -Y $y -Width 160)
        $box = Add-UiTextBox -Parent $pathsGroup -X 182 -Y ($y - 1) -Width 720
        if ($row.ReadOnly) { $box.ReadOnly = $true; $box.BackColor = [System.Drawing.Color]::WhiteSmoke }
        $script:Ui[$row.Key] = $box
        $script:Ui[$row.Browse] = Add-UiButton -Parent $pathsGroup -Text 'Browse...' -X 914 -Y ($y - 2) -Width 112
        $y += 32
    }
    $hint = Add-UiLabel -Parent $pathsGroup -Text 'The manager finds the build engine next to the windows\ folder by default; override it here only if you keep the files elsewhere. Empty Managed install root = %LOCALAPPDATA%\M2TW-Build-Manager\installs.' -X 16 -Y 206 -Width 1010 -Height 20
    $hint.ForeColor = [System.Drawing.Color]::DimGray

    $maintenanceGroup = Add-UiGroupBox -Parent $Page -Text 'Maintenance' -X 12 -Y 248 -Width 1044 -Height 110
    $script:Ui['btnSaveSettings'] = Add-UiButton -Parent $maintenanceGroup -Text 'Save settings' -X 16 -Y 22 -Width 130 -Height 28
    $script:Ui['btnReloadSettings'] = Add-UiButton -Parent $maintenanceGroup -Text 'Reload from disk' -X 156 -Y 22 -Width 140 -Height 28
    $script:Ui['btnResetDefaults'] = Add-UiButton -Parent $maintenanceGroup -Text 'Reset to defaults' -X 306 -Y 22 -Width 140 -Height 28
    $script:Ui['btnOpenSettingsFolder'] = Add-UiButton -Parent $maintenanceGroup -Text 'Open settings folder' -X 456 -Y 22 -Width 160 -Height 28
    $script:Ui['btnOpenLogFolder'] = Add-UiButton -Parent $maintenanceGroup -Text 'Open log folder' -X 626 -Y 22 -Width 130 -Height 28
    $script:Ui['btnRemoveLock'] = Add-UiButton -Parent $maintenanceGroup -Text 'Remove stale build lock...' -X 766 -Y 22 -Width 190 -Height 28
    $script:Ui['lblLockInfo'] = Add-UiLabel -Parent $maintenanceGroup -Text '' -X 16 -Y 62 -Width 1010 -Height 20
    $script:Ui['lblLockInfo'].ForeColor = [System.Drawing.Color]::DimGray

    $vsGroup = Add-UiGroupBox -Parent $Page -Text 'Visual Studio 2026 profile' -X 12 -Y 368 -Width 1044 -Height 150
    [void](Add-UiLabel -Parent $vsGroup -Text 'Profile:' -X 16 -Y 28 -Width 64)
    $script:Ui['cmbVsProfile'] = Add-UiComboBox -Parent $vsGroup -X 84 -Y 26 -Width 260
    foreach ($item in @(Get-VsProfileDisplayValues)) { [void]$script:Ui['cmbVsProfile'].Items.Add($item) }
    $script:Ui['lblVsDescription'] = Add-UiLabel -Parent $vsGroup -Text '' -X 16 -Y 56 -Width 1010 -Height 42
    $script:Ui['lblVsDescription'].ForeColor = [System.Drawing.Color]::DimGray
    $script:Ui['btnOpenRepoReadme'] = Add-UiButton -Parent $vsGroup -Text 'Open the repository README' -X 16 -Y 104 -Width 200 -Height 28
    $script:Ui['btnApplyVsProfile'] = Add-UiButton -Parent $vsGroup -Text 'Apply profile to existing Visual Studio...' -X 226 -Y 104 -Width 270 -Height 28
    $script:Ui['chkVsPrompt'] = Add-UiCheckBox -Parent $vsGroup -Text 'Ask before modifying an existing Visual Studio install (re-enable prompts)' -X 506 -Y 106 -Width 520 -Height 24

    $aboutGroup = Add-UiGroupBox -Parent $Page -Text 'About / validation status' -X 12 -Y 526 -Width 1044 -Height 210
    $about = New-Object System.Windows.Forms.TextBox
    $about.Location = New-Object System.Drawing.Point(16, 24)
    $about.Size = New-Object System.Drawing.Size(1010, 172)
    $about.Multiline = $true
    $about.ReadOnly = $true
    $about.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $about.BackColor = [System.Drawing.Color]::White
    $about.Font = New-Object System.Drawing.Font('Consolas', 8.5)
    [void]$aboutGroup.Controls.Add($about)
    $script:Ui['txtAbout'] = $about
}

function Build-LogPanel {
    param($Parent)
    $group = New-Object System.Windows.Forms.GroupBox
    $group.Text = 'Log'
    $group.Dock = [System.Windows.Forms.DockStyle]::Fill
    $table = New-Object System.Windows.Forms.TableLayoutPanel
    $table.Dock = [System.Windows.Forms.DockStyle]::Fill
    $table.ColumnCount = 1
    $table.RowCount = 2
    [void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 30)))
    [void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    $toolbar = New-Object System.Windows.Forms.Panel
    $toolbar.Dock = [System.Windows.Forms.DockStyle]::Fill
    $script:Ui['btnClearLog'] = Add-UiButton -Parent $toolbar -Text 'Clear' -X 8 -Y 2 -Width 80 -Height 24
    $script:Ui['btnOpenLogFolder2'] = Add-UiButton -Parent $toolbar -Text 'Open log folder' -X 96 -Y 2 -Width 130 -Height 24
    $logHint = Add-UiLabel -Parent $toolbar -Text 'Build output streams here. Long output is trimmed; the full engine logs stay under <PipelineRoot>\logs.' -X 236 -Y 4 -Width 780 -Height 20
    $logHint.ForeColor = [System.Drawing.Color]::DimGray
    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.ReadOnly = $true
    $box.ScrollBars = [System.Windows.Forms.ScrollBars]::Both
    $box.WordWrap = $false
    $box.Dock = [System.Windows.Forms.DockStyle]::Fill
    $box.BackColor = [System.Drawing.Color]::White
    $box.Font = New-Object System.Drawing.Font('Consolas', 8.5)
    $script:Ui['logBox'] = $box
    [void]$table.Controls.Add($toolbar, 0, 0)
    [void]$table.Controls.Add($box, 0, 1)
    [void]$group.Controls.Add($table)
    [void]$Parent.Controls.Add($group)
}

function New-ManagerForm {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = $script:ManagerName + ' ' + $script:ManagerVersion + ' - REX/M2EX (Windows, no VM)'
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.MinimumSize = New-Object System.Drawing.Size(980, 700)
    $form.Size = New-Object System.Drawing.Size(1100, 820)
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $root = New-Object System.Windows.Forms.TableLayoutPanel
    $root.Dock = [System.Windows.Forms.DockStyle]::Fill
    $root.ColumnCount = 1
    $root.RowCount = 3
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 220)))
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
    [void]$form.Controls.Add($root)

    $tabs = New-Object System.Windows.Forms.TabControl
    $tabs.Dock = [System.Windows.Forms.DockStyle]::Fill
    $script:Ui['tabs'] = $tabs
    [void]$root.Controls.Add($tabs, 0, 0)

    $buildPage = New-Object System.Windows.Forms.TabPage
    $buildPage.Text = 'Build'
    $buildPage.UseVisualStyleBackColor = $true
    $buildPage.AutoScroll = $true
    [void]$tabs.TabPages.Add($buildPage)
    Build-BuildTab -Page $buildPage

    $branchesPage = New-Object System.Windows.Forms.TabPage
    $branchesPage.Text = 'Branches'
    $branchesPage.UseVisualStyleBackColor = $true
    $branchesPage.AutoScroll = $true
    [void]$tabs.TabPages.Add($branchesPage)
    Build-BranchesTab -Page $branchesPage

    $depsPage = New-Object System.Windows.Forms.TabPage
    $depsPage.Text = 'Dependencies'
    $depsPage.UseVisualStyleBackColor = $true
    $depsPage.AutoScroll = $true
    [void]$tabs.TabPages.Add($depsPage)
    Build-DependenciesTab -Page $depsPage

    $storagePage = New-Object System.Windows.Forms.TabPage
    $storagePage.Text = 'Storage'
    $storagePage.UseVisualStyleBackColor = $true
    [void]$tabs.TabPages.Add($storagePage)
    Build-StorageTab -Page $storagePage

    $gamesPage = New-Object System.Windows.Forms.TabPage
    $gamesPage.Text = 'Games'
    $gamesPage.UseVisualStyleBackColor = $true
    $gamesPage.AutoScroll = $true
    [void]$tabs.TabPages.Add($gamesPage)
    Build-GamesTab -Page $gamesPage

    $settingsPage = New-Object System.Windows.Forms.TabPage
    $settingsPage.Text = 'Settings / About'
    $settingsPage.UseVisualStyleBackColor = $true
    $settingsPage.AutoScroll = $true
    [void]$tabs.TabPages.Add($settingsPage)
    Build-SettingsTab -Page $settingsPage

    $logHost = New-Object System.Windows.Forms.Panel
    $logHost.Dock = [System.Windows.Forms.DockStyle]::Fill
    [void]$root.Controls.Add($logHost, 0, 1)
    Build-LogPanel -Parent $logHost

    $statusStrip = New-Object System.Windows.Forms.StatusStrip
    $statusLabel = New-Object System.Windows.Forms.ToolStripStatusLabel
    $statusLabel.Text = 'Ready.'
    $statusLabel.Spring = $true
    $statusLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $progress = New-Object System.Windows.Forms.ToolStripProgressBar
    $progress.Width = 160
    if ($env:COMPUTERNAME) { $computer = $env:COMPUTERNAME } else { $computer = 'unknown host' }
    $elevatedText = 'not elevated'
    if (Test-IsElevatedSession) { $elevatedText = 'elevated' }
    $elevationLabel = New-Object System.Windows.Forms.ToolStripStatusLabel
    $elevationLabel.Text = ('{0} | {1}' -f $computer, $elevatedText)
    $engineLabel = New-Object System.Windows.Forms.ToolStripStatusLabel
    $engineLabel.Text = ''
    foreach ($item in @($statusLabel, $progress, $elevationLabel, $engineLabel)) { [void]$statusStrip.Items.Add($item) }
    [void]$root.Controls.Add($statusStrip, 0, 2)
    $script:Ui['statusLabel'] = $statusLabel
    $script:Ui['progress'] = $progress
    $script:Ui['engineLabel'] = $engineLabel

    # ---- event wiring -----------------------------------------------------
    $script:Ui['txtEngine'].ReadOnly = $true
    $script:Ui['btnBrowseZip'].Add_Click({ Invoke-UiAction -Context 'Choose source zip' -Action { Browse-SourceZip } })
    $script:Ui['btnBrowseFolder'].Add_Click({ Invoke-UiAction -Context 'Choose source folder' -Action { Browse-SourceFolder } })
    $script:Ui['btnBrowseBranch'].Add_Click({ Invoke-UiAction -Context 'Choose local clone' -Action { Browse-LocalClone } })
    $script:Ui['btnBrowseLocalClone'].Add_Click({ Invoke-UiAction -Context 'Choose local clone' -Action { Browse-LocalClone } })
    $script:Ui['btnRefreshBranches'].Add_Click({ Invoke-UiAction -Context 'Refresh branches' -Action { Start-BranchRefresh } })
    $script:Ui['rbZip'].Add_CheckedChanged({ Invoke-UiAction -Action { Update-SourceUiState; if (-not $script:ApplyingSettings) { Update-AllSpaceUi } } })
    $script:Ui['rbFolder'].Add_CheckedChanged({ Invoke-UiAction -Action { Update-SourceUiState; if (-not $script:ApplyingSettings) { Update-AllSpaceUi } } })
    $script:Ui['rbBranch'].Add_CheckedChanged({ Invoke-UiAction -Action { Update-SourceUiState; if (-not $script:ApplyingSettings) { Update-AllSpaceUi } } })
    $script:Ui['cmbBranch'].Add_TextChanged({ Invoke-UiAction -Action { if (-not $script:ApplyingSettings) { Update-SourceUiState } } })
    $script:Ui['txtRepoUrl'].Add_TextChanged({ Invoke-UiAction -Action { if ($script:ApplyingSettings) { return }; if ($script:Settings) { $script:Settings['SourceRepoUrl'] = ([string]$script:Ui['txtRepoUrl'].Text).Trim(); Save-SettingsQuietly; Update-SourceUiState } } })
    $script:Ui['chkLocalClone'].Add_CheckedChanged({ Invoke-UiAction -Action { if ($script:ApplyingSettings) { return }; Update-SourceUiState; Update-AllSpaceUi; if ($script:Settings) { if ($script:Ui['chkLocalClone'].Checked) { $script:Settings['SourceRepoMode'] = 'local' } else { $script:Settings['SourceRepoMode'] = 'managed' }; Save-SettingsQuietly } } })
    $script:Ui['chkUpdateBeforeBuild'].Add_CheckedChanged({ Invoke-UiAction -Action { if ($script:ApplyingSettings) { return }; if ($script:Settings) { $script:Settings['UpdateSourceBeforeBuild'] = [bool]$script:Ui['chkUpdateBeforeBuild'].Checked; Save-SettingsQuietly; Update-AllSpaceUi } } })
    $script:Ui['btnBrowseBranchRepo'].Add_Click({ Invoke-UiAction -Context 'Choose branch repository' -Action { Browse-FolderInto -TextBox $script:Ui['txtBranchRepoPath'] -Description 'Choose the local branch repository folder (tool-managed bare repo; an empty/new folder is initialised on first use)' } })
    $script:Ui['txtBranchRepoPath'].Add_TextChanged({ Invoke-UiAction -Action { if ($script:ApplyingSettings) { return }; if ($script:Settings) { $script:Settings['BranchRepoPath'] = ([string]$script:Ui['txtBranchRepoPath'].Text).Trim(); Save-SettingsQuietly } } })
    $script:Ui['btnRefreshBranchCatalog'].Add_Click({ Invoke-UiAction -Context 'Refresh branches' -Action { Start-BranchRefresh } })
    $script:Ui['cmbMergeTarget'].Add_SelectedIndexChanged({ Invoke-UiAction -Action { if (-not $script:ApplyingSettings) { Update-BranchSourceChecklists } } })
    $script:Ui['btnCreateLocalBranch'].Add_Click({ Invoke-UiAction -Context 'Create local branch' -Action { Start-BranchCreateAction } })
    $script:Ui['btnMergeBranches'].Add_Click({ Invoke-UiAction -Context 'Merge local branches' -Action { Start-BranchMergeAction } })
    $script:Ui['btnPushLocalBranch'].Add_Click({ Invoke-UiAction -Context 'Push local branch to remote' -Action { Start-BranchPushAction } })
    $script:Ui['cmbRemoteMergeTarget'].Add_SelectedIndexChanged({ Invoke-UiAction -Action { if (-not $script:ApplyingSettings) { Update-BranchSourceChecklists } } })
    $script:Ui['btnMergeRemoteBranches'].Add_Click({ Invoke-UiAction -Context 'Merge remote branches' -Action { Start-BranchRemoteMergeAction } })
    $script:Ui['lstLocalBranches'].Add_SelectedIndexChanged({ Invoke-UiAction -Action { if (-not $script:ApplyingSettings) { $script:BranchDetailsWhich = 'local'; Update-BranchDetailsLabel } } })
    $script:Ui['lstRemoteBranches'].Add_SelectedIndexChanged({ Invoke-UiAction -Action { if (-not $script:ApplyingSettings) { $script:BranchDetailsWhich = 'remote'; Update-BranchDetailsLabel } } })
    $script:Ui['btnEditLocalDescription'].Add_Click({ Invoke-UiAction -Context 'Edit local branch description' -Action { Start-BranchEditDescriptionAction } })
    $script:Ui['btnEditRemoteDescription'].Add_Click({ Invoke-UiAction -Context 'Edit remote branch description' -Action { Start-BranchEditDescriptionAction -Remote } })
    $script:Ui['btnBuild'].Add_Click({ Invoke-UiAction -Context 'Build' -Action { Start-BuildUiRun } })
    $script:Ui['btnDryRun'].Add_Click({ Invoke-UiAction -Context 'Dry run' -Action { Start-BuildUiRun -CheckOnly } })
    $script:Ui['btnStop'].Add_Click({ Invoke-UiAction -Context 'Stop' -Action { Start-StopActiveRun } })
    $script:Ui['btnOpenOutput'].Add_Click({ Invoke-UiAction -Context 'Open output folder' -Action { Open-OutputFolder } })
    $script:Ui['btnRefreshSpace'].Add_Click({ Invoke-UiAction -Context 'Refresh space estimate' -Action { Refresh-SpaceEstimates } })
    $script:Ui['cmbConfig'].Add_SelectedIndexChanged({ Invoke-UiAction -Action { if (-not $script:ApplyingSettings) { Update-AllSpaceUi } } })
    $script:Ui['cmbTarget'].Add_SelectedIndexChanged({ Invoke-UiAction -Action { if (-not $script:ApplyingSettings) { Update-AllSpaceUi } } })
    $script:Ui['btnCheckPrereqs'].Add_Click({ Invoke-UiAction -Context 'Check prerequisites' -Action { Refresh-PrerequisiteGrid } })
    $script:Ui['btnInstallPrereqs'].Add_Click({ Invoke-UiAction -Context 'Install prerequisites' -Action { Start-PrerequisiteInstallRun } })
    $script:Ui['btnInstallGithubDesktop'].Add_Click({ Invoke-UiAction -Context 'GitHub Desktop (optional)' -Action { Start-GitHubDesktopInstallRun } })
    $script:Ui['btnRefreshOutputs'].Add_Click({ Invoke-UiAction -Context 'Refresh build outputs' -Action { Refresh-BuildOutputs } })
    $script:Ui['btnPruneOutputs'].Add_Click({ Invoke-UiAction -Context 'Prune build outputs' -Action { Invoke-PruneUi } })
    $script:Ui['btnOpenOutbox'].Add_Click({ Invoke-UiAction -Context 'Open outbox' -Action { Open-OutboxFolder } })
    $script:Ui['numKeep'].Add_ValueChanged({ Invoke-UiAction -Action { if ($script:ApplyingSettings) { return }; if ($script:Settings) { $script:Settings['KeepOutputDirs'] = [int]$script:Ui['numKeep'].Value; Save-SettingsQuietly; Update-AllSpaceUi } } })
    $script:Ui['btnDetectGames'].Add_Click({ Invoke-UiAction -Context 'Detect game folders' -Action { Refresh-GameDetection } })
    $script:Ui['chkAllowSteam'].Add_CheckedChanged({ Invoke-UiAction -Context 'Steam opt-in' -Action { Confirm-SteamOptIn } })
    $script:Ui['chkInstallAfterBuild'].Add_CheckedChanged({ Invoke-UiAction -Action { if ($script:ApplyingSettings) { return }; if ($script:Settings) { $script:Settings['InstallAfterBuild'] = [bool]$script:Ui['chkInstallAfterBuild'].Checked; Save-SettingsQuietly } } })
    foreach ($game in @('rex', 'm2ex')) {
        $prefix = Get-GameUiPrefix -Game $game
        $detected = $script:Ui['cmb' + $prefix + 'Detected']
        if ($detected) {
            $detected.Add_SelectedIndexChanged({
                    param($sender, $eventArgs)
                    try {
                        if ($sender.SelectedIndex -gt 0) {
                            $gameName = if ($script:Ui['cmbRexDetected'] -eq $sender) { 'rex' } else { 'm2ex' }
                            Set-GameTargetFromDetection -Game $gameName -Index $sender.SelectedIndex
                        }
                    } catch { Show-ManagerError -Message $_.Exception.Message }
                })
        }
    }
    $script:Ui['btnRexTargetBrowse'].Add_Click({ Invoke-UiAction -Action { Browse-FolderInto -TextBox $script:Ui['txtRexTarget'] -Description 'Choose the REX install target folder' } })
    $script:Ui['btnMexTargetBrowse'].Add_Click({ Invoke-UiAction -Action { Browse-FolderInto -TextBox $script:Ui['txtMexTarget'] -Description 'Choose the M2EX install target folder' } })
    $script:Ui['btnRexBaseBrowse'].Add_Click({ Invoke-UiAction -Action { Browse-FolderInto -ComboBox $script:Ui['cmbRexBase'] -Description 'Choose a vanilla Rome: Total War folder to copy as the base' } })
    $script:Ui['btnMexBaseBrowse'].Add_Click({ Invoke-UiAction -Action { Browse-FolderInto -ComboBox $script:Ui['cmbMexBase'] -Description 'Choose a vanilla Medieval II folder to copy as the base' } })
    $script:Ui['btnRexInstall'].Add_Click({ Invoke-UiAction -Context 'Install REX' -Action { Start-GameInstallUi -Game 'rex' } })
    $script:Ui['btnMexInstall'].Add_Click({ Invoke-UiAction -Context 'Install M2EX' -Action { Start-GameInstallUi -Game 'm2ex' } })
    $script:Ui['btnSaveSettings'].Add_Click({ Invoke-UiAction -Context 'Save settings' -Action { Save-SettingsFromUi } })
    $script:Ui['btnReloadSettings'].Add_Click({ Invoke-UiAction -Action { Reload-SettingsFromDisk } })
    $script:Ui['btnResetDefaults'].Add_Click({ Invoke-UiAction -Action { Reset-SettingsToDefaults } })
    $script:Ui['cmbVsProfile'].Add_SelectedIndexChanged({ Invoke-UiAction -Action { if ($script:ApplyingSettings) { return }; if ($script:Settings) { $script:Settings['VsProfile'] = (Get-VsProfileKeyFromDisplay -Display ([string]$script:Ui['cmbVsProfile'].Text)); Save-SettingsQuietly; Update-VsProfileUiState; Write-ManagerEvent ('Visual Studio 2026 profile set to: ' + ([string]$script:Ui['cmbVsProfile'].Text)); Refresh-PrerequisiteGrid } } })
    $script:Ui['chkVsPrompt'].Add_CheckedChanged({ Invoke-UiAction -Action { if ($script:ApplyingSettings) { return }; if ($script:Settings) { if ($script:Ui['chkVsPrompt'].Checked) { $script:Settings['VsProfilePrompt'] = 'ask' } else { $script:Settings['VsProfilePrompt'] = 'never' }; Save-SettingsQuietly; Update-VsProfileUiState } } })
    $script:Ui['btnOpenRepoReadme'].Add_Click({ Invoke-UiAction -Action { Open-RepositoryReadme } })
    $script:Ui['btnApplyVsProfile'].Add_Click({ Invoke-UiAction -Context 'Apply Visual Studio profile' -Action { Invoke-ApplyVsProfileToExisting } })
    $script:Ui['btnOpenSettingsFolder'].Add_Click({ Invoke-UiAction -Action { Open-FolderSafe -Path (Get-SettingsDirectory) } })
    $script:Ui['btnOpenLogFolder'].Add_Click({ Invoke-UiAction -Action { Open-FolderSafe -Path (Get-ManagerLogDirectory) } })
    $script:Ui['btnOpenLogFolder2'].Add_Click({ Invoke-UiAction -Action { Open-FolderSafe -Path (Get-ManagerLogDirectory) } })
    $script:Ui['btnRemoveLock'].Add_Click({ Invoke-UiAction -Context 'Build lock' -Action { Remove-StaleBuildLock; Update-LockInfoUi } })
    $script:Ui['btnClearLog'].Add_Click({ Invoke-UiAction -Action { if ($script:Ui['logBox']) { $script:Ui['logBox'].Clear() } } })
    $script:Ui['btnBrowseEngine'].Add_Click({ Invoke-UiAction -Action { Browse-EngineScript } })
    $script:Ui['btnBrowseRepo'].Add_Click({ Invoke-UiAction -Action { Browse-FolderInto -TextBox $script:Ui['txtRepoPath'] -Description 'Choose the m2tw source/build tree (repo path)' } })
    $script:Ui['btnBrowsePipeline'].Add_Click({ Invoke-UiAction -Action { Browse-FolderInto -TextBox $script:Ui['txtPipelineRoot'] -Description 'Choose the pipeline work root (logs/outbox/state)' } })
    $script:Ui['btnBrowseTools'].Add_Click({ Invoke-UiAction -Action { Browse-FolderInto -TextBox $script:Ui['txtToolsDir'] -Description 'Choose the tools directory (nuget.exe etc.)' } })
    $script:Ui['btnBrowseDownloadCache'].Add_Click({ Invoke-UiAction -Action { Browse-FolderInto -TextBox $script:Ui['txtDownloadCache'] -Description 'Choose the installer download cache' } })
    $script:Ui['btnBrowseManagedRoot'].Add_Click({ Invoke-UiAction -Action { Browse-FolderInto -TextBox $script:Ui['txtManagedRoot'] -Description 'Choose the parent folder for managed-copy installs' } })

    $form.Add_FormClosing({
            param($sender, $eventArgs)
            try {
                if ($script:Settings) { Update-SettingsFromUi; Save-SettingsQuietly }
            } catch { }
            if ($script:ActiveRunner) {
                # A background branch listing (e.g. the startup auto-refresh) is
                # safe to stop silently; a build/installation asks first.
                $runningKind = ''
                try {
                    if ($script:ActiveRunner.Tag -and $script:ActiveRunner.Tag.ContainsKey('Kind')) { $runningKind = [string]$script:ActiveRunner.Tag['Kind'] }
                } catch { $runningKind = '' }
                if ($runningKind -ne 'branches') {
                    $answer = [System.Windows.Forms.MessageBox]::Show('A build, installation or branch operation is still running. Stop it and exit?', 'Operation running', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
                    if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { $eventArgs.Cancel = $true; return }
                }
                try { Stop-ManagedProcess -Runner $script:ActiveRunner } catch { }
                $script:ActiveRunner = $null
            }
            if ($script:Timer) { $script:Timer.Stop() }
        })
    return $form
}

# ---------------------------------------------------------------------------
# Browse helpers
# ---------------------------------------------------------------------------
function Browse-SourceZip {
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = 'Choose the m2tw source zip'
    $dialog.Filter = 'Zip archives (*.zip)|*.zip|All files (*.*)|*.*'
    $dialog.CheckFileExists = $true
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:Ui['txtZip'].Text = $dialog.FileName
        $script:Ui['rbZip'].Checked = $true
        Update-SourceUiState
    }
}

function Browse-SourceFolder {
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Choose the extracted m2tw source folder (contains romans.sln + medieval2.sln)'
    $dialog.ShowNewFolderButton = $false
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:Ui['txtFolder'].Text = $dialog.SelectedPath
        $script:Ui['rbFolder'].Checked = $true
        Update-SourceUiState
    }
}

function Browse-LocalClone {
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Choose your own m2tw git clone. The manager builds it as-is and NEVER fetches, checks out, resets or cleans it.'
    $dialog.ShowNewFolderButton = $false
    if ($script:Ui['txtLocalClonePath'] -and $script:Ui['txtLocalClonePath'].Text) {
        try { $dialog.SelectedPath = [string]$script:Ui['txtLocalClonePath'].Text } catch { }
    }
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        if ($script:Ui['txtLocalClonePath']) { $script:Ui['txtLocalClonePath'].Text = $dialog.SelectedPath }
        if ($script:Ui['chkLocalClone']) { $script:Ui['chkLocalClone'].Checked = $true }
        if ($script:Ui['rbBranch']) { $script:Ui['rbBranch'].Checked = $true }
        if ($script:Settings) { $script:Settings['LocalClonePath'] = $dialog.SelectedPath }
        Update-SourceUiState
        Update-AllSpaceUi
        Write-ManagerEvent ('local clone selected (never auto-updated): ' + $dialog.SelectedPath)
    }
}

function Browse-FolderInto {
    param($TextBox = $null, $ComboBox = $null, [string]$Description = 'Choose a folder')
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = $Description
    $dialog.ShowNewFolderButton = $true
    if ($TextBox) { try { if ($TextBox.Text) { $dialog.SelectedPath = [string]$TextBox.Text } } catch { } }
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        if ($TextBox) { $TextBox.Text = $dialog.SelectedPath }
        if ($ComboBox) {
            $ComboBox.Text = $dialog.SelectedPath
            if (-not $ComboBox.Items.Contains($dialog.SelectedPath)) { [void]$ComboBox.Items.Add($dialog.SelectedPath) }
        }
    }
}

function Browse-EngineScript {
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = 'Choose pipeline\guest\provision-and-build.ps1'
    $dialog.Filter = 'PowerShell scripts (*.ps1)|*.ps1|All files (*.*)|*.*'
    $dialog.CheckFileExists = $true
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:Settings['EngineScriptPath'] = $dialog.FileName
        $script:Engine = Resolve-ManagerPaths -Settings $script:Settings
        $script:Ui['txtEngine'].Text = [string]$script:Engine.EngineScript
        Update-EngineInfoUi
        Save-SettingsQuietly
        Write-ManagerEvent ('build engine set to: ' + $dialog.FileName)
    }
}

function Open-OutputFolder {
    $runId = $script:LastRunId
    $pipelineRoot = [string]$script:Settings['PipelineRoot']
    if ($runId) {
        $folder = [IO.Path]::Combine($pipelineRoot, 'outbox', $runId)
        if (Test-Path -LiteralPath $folder) { Open-FolderSafe -Path $folder; return }
    }
    Open-OutboxFolder
}

function Open-OutboxFolder {
    Open-FolderSafe -Path ([IO.Path]::Combine([string]$script:Settings['PipelineRoot'], 'outbox'))
}

# ---------------------------------------------------------------------------
# About text
# ---------------------------------------------------------------------------
function Update-AboutText {
    if (-not $script:Ui['txtAbout']) { return }
    $elevated = 'no'
    if (Test-IsElevatedSession) { $elevated = 'yes' }
    $settingsPath = ''
    try { $settingsPath = Get-SettingsFilePath } catch { $settingsPath = 'unknown' }
    $engineLine = 'NOT FOUND'
    if ($script:Engine.EngineScript) { $engineLine = $script:Engine.EngineScript }
    elseif ($script:Engine) { $engineLine = 'not found (expected pipeline\guest\provision-and-build.ps1)' }
    $lines = @(
        ('{0} version {1} - Windows-only, no VM/SSH.' -f $script:ManagerName, $script:ManagerVersion),
        'License: CC BY-NC-SA 4.0 + source availability (share-alike, open source, no charge; do not sell it or charge for access); see LICENSE.md in the tool folder.',
        'Privacy: the tool ships no game data and no personal data; it is safe to pass on.',
        ('PowerShell: ' + $PSVersionTable.PSVersion.ToString() + '   OS: ' + [Environment]::OSVersion.VersionString + '   elevated: ' + $elevated),
        ('Build engine: ' + $engineLine),
        ('Build engine found via: ' + $(if ($script:Engine) { $script:Engine.Source } else { 'n/a' })),
        ('Repo path: ' + [string]$script:Settings['RepoPath']),
        ('Pipeline root: ' + [string]$script:Settings['PipelineRoot']),
        ('Settings file: ' + $settingsPath),
        ('Log folder: ' + (Get-ManagerLogDirectory)),
        ('Install records: ' + (Get-InstallRecordsPath)),
        (''),
        'v0.0013 behaviour: the Build tab offers the five real upstream configurations (Fast, Debug, Release, Bench,',
        'Retail) and passes them to the engine truthfully. Fast/Bench are development configurations: upstream',
        'build.py cannot select them, so the engine packages them with the native zip packager',
        '(<GAME>-Fast.zip / <GAME>-Bench.zip); Debug/Release/Retail keep the upstream build.py packaging. The managed',
        'clone is created with core.autocrlf=false and the setting is persisted in the clone (plus core.longpaths=true).',
        '',
        'v0.0012 behaviour: the default source is the managed clone of branch 2022; every real Build fetches the',
        'newest 2022 commit before building (dry runs never fetch). A local clone chosen on the Build tab is built',
        'as-is and is NEVER fetched/checked out/reset/cleaned by the manager.',
        'Visual Studio 2026 profiles: Minimal build-only (default/recommended, Stable channel) or Repository README',
        'parity (an attempt to mirror the m2tw repository README step 3: Insiders channel + full workload list;',
        'upstream may change). The profile is asked once; an existing installation is only modified with consent,',
        'and Settings > Apply profile to existing Visual Studio... is always available.',
        'GitHub Desktop is optional: never required and never installed automatically during a build.',
        (''),
        'v0.0013 validation status: no new real-Windows execution was done in the authoring session. The',
        'cross-platform suite (windows/tests/validate.ps1) was extended for the five-configuration matrix, the',
        'removed fake Fast-to-Release mapping and its unused engine flag, the autocrlf-safe managed clone, the',
        'tracked guest build engine package-mode/stale-unity helper checks and the updated README; it passed',
        '376/376 checks on Linux PowerShell 7 (v0.0013 run). The fixed self-test now defines 18 checks (v0.0030 adds a',
        'branch-description precedence check), including the configuration-matrix check.',
        'The real Windows-VM validation build runs separately through the Linux host pipeline; a WinForms run on a',
        'real Windows machine remains the end-to-end validation step for the manager GUI.',
        '',
        'Validation status: no new real-Windows execution was done for v0.0012 in the authoring session.',
        'The GUI and its WinForms prompts were validated statically (PowerShell 7 parser, static review) and the',
        'cross-platform validation suite (windows/tests/validate.ps1) was extended for the source staging plan,',
        'stage script/HEAD parser, engine argument lists, Visual Studio profile labels/README link and the',
        'optional github_desktop prerequisite row; it was run on Linux PowerShell 7 here.',
        'The earlier real-Windows run (v0.0006-v0.0011) recorded 184/184 checks and -SelfTest 9/9; the first run',
        'of v0.0012 on Windows is the end-to-end validation run. The build engine logs every step.',
        '',
        'Steam-library installs are blocked by default (advanced opt-in, off, clearly warned). No VirtualBox/SSH/VM code.'
    )
    $script:Ui['txtAbout'].Text = ($lines -join "`r`n")
}

# ---------------------------------------------------------------------------
# Self-test
# ---------------------------------------------------------------------------
function Invoke-ManagerSelfTest {
    $checks = @()
    $checks += [pscustomobject]@{ Name = 'STA apartment'; Ok = ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA); Detail = '' }
    $settingsState = Read-ManagerSettings
    $checks += [pscustomobject]@{ Name = 'settings load'; Ok = ($null -ne $settingsState.Settings); Detail = '' }
    $engine = Resolve-ManagerPaths -Settings $settingsState.Settings
    $checks += [pscustomobject]@{ Name = 'engine resolution ran'; Ok = $true; Detail = $engine.EngineScript }
    $argumentString = ConvertTo-ProcessArgumentString -Arguments @('a b', 'c')
    $checks += [pscustomobject]@{ Name = 'argument quoting'; Ok = ($argumentString -eq '"a b" c'); Detail = $argumentString }
    $vdf = '"libraryfolders" { "0" { "path" "D:\\SteamLibrary" } }'
    $paths = @(ConvertFrom-SteamLibraryFoldersVdf -Content $vdf)
    $checks += [pscustomobject]@{ Name = 'steam vdf parse'; Ok = ($paths.Count -eq 1 -and $paths[0] -eq 'D:\SteamLibrary'); Detail = ($paths -join ',') }
    $tempRoot = [IO.Path]::Combine([IO.Path]::GetTempPath(), ('m2tw-selftest-' + [guid]::NewGuid().ToString('N')))
    try {
        New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
        $settingsFile = [IO.Path]::Combine($tempRoot, 'settings.json')
        Save-ManagerSettings -Settings ([ordered]@{ Config = 'Retail'; KeepOutputDirs = 3 }) -Path $settingsFile | Out-Null
        $loaded = Read-ManagerSettings -Path $settingsFile
        $checks += [pscustomobject]@{ Name = 'settings round-trip'; Ok = ($loaded.Loaded -and $loaded.Settings['Config'] -eq 'Retail' -and [int]$loaded.Settings['KeepOutputDirs'] -eq 3); Detail = '' }
    } finally {
        if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }
    $spaceDefaults = Get-SpaceEstimateDefaults
    $spacePlan = Get-BuildSpacePlan -Config 'Release' -Target 'all' -SourceKind 'zip' -RetentionCount 2 `
        -RepoPath 'F:\m2tw' -PipelinePath 'F:\m2tw-ci' -ToolsPath 'F:\tools' `
        -RepoFreeBytes ([long]100 * 1GB) -PipelineFreeBytes ([long]100 * 1GB) -ToolsFreeBytes ([long]100 * 1GB)
    $expectedSpace = ([long]25 * 1GB) + ([long]8 * 1GB) + ([long]512 * 1MB) + ([long]1 * 1GB) + ([long](2 * 512) * 1MB) + ([long]2 * 1GB)
    $spacePlannerOk = ($spacePlan.Ok -and ([long]$spacePlan.RequiredBytes -eq [long]$expectedSpace) -and ([int]$spaceDefaults['SourceStageGiB'] -eq 25))
    $checks += [pscustomobject]@{ Name = 'space planner'; Ok = $spacePlannerOk; Detail = (Format-SpaceSize ([long]$spacePlan.RequiredBytes)) }
    $smallSpacePlan = Get-BuildSpacePlan -RepoFreeBytes ([long]10 * 1GB) -PipelineFreeBytes ([long]10 * 1GB) -ToolsFreeBytes ([long]10 * 1GB)
    $checks += [pscustomobject]@{ Name = 'space planner shortfall'; Ok = ((-not $smallSpacePlan.Ok) -and ([long]$smallSpacePlan.ShortfallBytes -gt 0)); Detail = (Format-SpaceSize ([long]$smallSpacePlan.ShortfallBytes)) }
    $managedPlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'managed' -UpdateSourceBeforeBuild $true -RepoHasGit $true
    $checks += [pscustomobject]@{ Name = 'source plan managed clone'; Ok = ($managedPlan.StageManagedClone -and $managedPlan.FetchBeforeBuild); Detail = $managedPlan.Note }
    $localPlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'local' -LocalClonePath 'D:\m2tw-clone' -LocalCloneHasGit $true
    $checks += [pscustomobject]@{ Name = 'source plan local clone never staged'; Ok = ((-not $localPlan.StageManagedClone) -and ($localPlan.RepoPath -eq 'D:\m2tw-clone')); Detail = $localPlan.Note }
    $dryPlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'managed' -DryRun $true -RepoHasGit $false
    $checks += [pscustomobject]@{ Name = 'source plan dry run never fetches'; Ok = ((-not $dryPlan.StageManagedClone) -and [bool]$dryPlan.NeedSourceMessage); Detail = '' }
    $profileLabelsOk = ((Get-VsProfileDisplayName -Profile 'minimal') -eq 'Minimal build-only') -and ((Get-VsProfileDisplayName -Profile 'readme') -eq 'Repository README parity')
    $checks += [pscustomobject]@{ Name = 'VS profile labels'; Ok = ($profileLabelsOk -and ((Get-VsProfileKeyFromDisplay -Display 'Minimal build-only') -eq 'minimal')); Detail = '' }
    $checks += [pscustomobject]@{ Name = 'repository README link'; Ok = ((Get-RepositoryReadmeUrl) -match '<owner>/<game-repo>/blob/2022/README.md'); Detail = (Get-RepositoryReadmeUrl) }
    $form = New-ManagerForm
    $branchNameOk = ((Test-BranchNameValid -Name 'feature/x') -and (-not (Test-BranchNameValid -Name '-bad')) -and (-not (Test-BranchNameValid -Name 'bad.lock')) -and (-not (Test-BranchNameValid -Name 'HEAD')))
    $hierarchyOk = (((Get-BranchHierarchyConflict -Name 'foo' -LocalNames @('foo/bar')) -eq 'foo/bar') -and (-not (Get-BranchHierarchyConflict -Name 'feature/x' -LocalNames @('other'))))
    $branchCatalogNames = @(Get-BranchCatalogNames -LocalNames @('Foo') -RemoteNames @('foo', '2022'))
    $branchCatalogOk = (($branchCatalogNames -join ',') -eq '2022,Foo')
    $checks += [pscustomobject]@{ Name = 'branch name rules'; Ok = $branchNameOk; Detail = '' }
    $checks += [pscustomobject]@{ Name = 'branch hierarchy + catalog'; Ok = ($hierarchyOk -and $branchCatalogOk); Detail = ($branchCatalogNames -join ',') }
    $descriptionOk = (@(
            (Select-BranchDescription -Note 'n' -PrMarker 'm' -File 'f' -PrTitle 't' -Subject 's').Source -eq 'note',
            (Select-BranchDescription -PrMarker 'm' -File 'f' -PrTitle 't' -Subject 's').Source -eq 'pr-marker',
            (Select-BranchDescription -File 'f' -PrTitle 't' -Subject 's').Source -eq 'file',
            (Select-BranchDescription -PrTitle 't' -Subject 's').Source -eq 'pr-title',
            (Select-BranchDescription -Subject 's').Source -eq 'commit',
            (Select-BranchDescription).Source -eq '',
            (Select-BranchDescription -Note 'n' -PrMarker 'm' -File 'f' -PrTitle 't' -Subject 's' -Local).Source -eq 'note',
            (Select-BranchDescription -PrMarker 'm' -File 'f' -PrTitle 't' -Subject 's' -Local).Source -eq 'file',
            (Select-BranchDescription -Subject 's' -Local).Source -eq 'commit'
        ) -notcontains $false)
    $checks += [pscustomobject]@{ Name = 'branch description precedence'; Ok = $descriptionOk; Detail = 'note > pr-marker > file > pr-title > commit; local: note > file > commit' }
    $checks += [pscustomobject]@{ Name = 'window constructs'; Ok = ($form.Controls.Count -gt 0 -and $script:Ui['tabs'].TabPages.Count -eq 6 -and $script:Ui.ContainsKey('btnCreateLocalBranch') -and $script:Ui.ContainsKey('btnMergeBranches') -and $script:Ui.ContainsKey('txtBranchRepoPath') -and $script:Ui.ContainsKey('chkPushNewBranch') -and $script:Ui.ContainsKey('btnPushLocalBranch') -and $script:Ui.ContainsKey('cmbRemoteMergeTarget') -and $script:Ui.ContainsKey('clbRemoteMergeSources') -and $script:Ui.ContainsKey('btnMergeRemoteBranches') -and $script:Ui.ContainsKey('btnEditLocalDescription') -and $script:Ui.ContainsKey('btnEditRemoteDescription') -and $script:Ui.ContainsKey('lblBranchDetails')); Detail = ('tabs=' + $script:Ui['tabs'].TabPages.Count) }
    $configItems = @()
    if ($script:Ui['cmbConfig']) { $configItems = @($script:Ui['cmbConfig'].Items | ForEach-Object { [string]$_ }) }
    $checks += [pscustomobject]@{ Name = 'five build configurations'; Ok = (($configItems -join ',') -eq 'Fast,Debug,Release,Bench,Retail'); Detail = ($configItems -join ',') }
    $form.Dispose()
    $failed = @($checks | Where-Object { -not $_.Ok })
    $ok = ($failed.Count -eq 0)
    $message = if ($ok) { ('all ' + $checks.Count + ' checks passed') } else { ('failed: ' + (($failed | ForEach-Object { $_.Name }) -join ', ')) }
    return [pscustomobject]@{ Ok = $ok; Message = $message; Checks = $checks }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
try {
    Initialize-ManagerState
    if ($SelfTest) {
        $result = Invoke-ManagerSelfTest
        foreach ($check in @($result.Checks)) {
            $state = 'ok  '
            if (-not $check.Ok) { $state = 'FAIL' }
            Write-Host ('{0} {1} {2}' -f $state, $check.Name, $(if ($check.Detail) { '(' + $check.Detail + ')' } else { '' }))
        }
        if ($result.Ok) {
            Write-Host ('SELFTEST_OK: ' + $result.Message)
            exit 0
        }
        Write-Host ('SELFTEST_FAILED: ' + $result.Message)
        exit 1
    }

    $form = New-ManagerForm
    $script:Ui['form'] = $form
    Apply-SettingsToUi
    Refresh-PrerequisiteGrid
    Refresh-BuildOutputs
    Update-LockInfoUi
    Update-AboutText
    Set-ManagerIdleUi
    $script:Timer = New-Object System.Windows.Forms.Timer
    $script:Timer.Interval = 300
    $script:Timer.Add_Tick({ Invoke-ManagerTimerTick })

    $form.Add_Shown({
            try {
                Write-ManagerEvent ($script:ManagerName + ' ' + $script:ManagerVersion + ' started - Windows-only, no VM/SSH')
                if (-not $script:Engine.EngineScript) {
                    Write-ManagerEvent 'WARNING: build engine not found; distribute windows\ next to pipeline\guest\ or set it in Settings.'
                }
                if (-not (Test-IsElevatedSession)) {
                    Write-ManagerEvent 'WARNING: the manager is not elevated; the build engine requires administrator rights.'
                }
                if ($script:SettingsState.Warning) { Write-ManagerEvent ('settings warning: ' + $script:SettingsState.Warning) }
                Write-ManagerEvent 'ready: choose a source, then press Build. Dependencies tab installs missing prerequisites.'
                # One non-blocking branch-list refresh for the default managed-clone source.
                try { Start-AutoBranchRefresh } catch { Write-ManagerEvent ('branch list auto-refresh skipped: ' + $_.Exception.Message) }
            } catch { }
        })

    [void]$form.ShowDialog()
    exit 0
} catch {
    $message = $_.Exception.Message
    try {
        if ($script:Ui.ContainsKey('form') -and $script:Ui['form']) {
            Show-ManagerError -Message ('Unexpected error: ' + $message)
        } else {
            Write-Host ('[' + $script:ManagerName + '] ERROR: ' + $message) -ForegroundColor Red
        }
    } catch { }
    exit 1
} finally {
    try { if ($script:Timer) { $script:Timer.Stop() } } catch { }
    try { if ($script:ActiveRunner) { Stop-ManagedProcess -Runner $script:ActiveRunner } } catch { }
}
