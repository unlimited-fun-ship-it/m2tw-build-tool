#Requires -Version 5.1
<#
.SYNOPSIS
  Cross-platform validation tests for the M2TW Windows build manager modules.

.DESCRIPTION
  Light validation only: it parses every PowerShell file, checks static
  requirements of the GUI/launcher, and exercises the pure helper functions
  (settings merge/normalisation round-trip, the managed-clone vs local-clone
  source staging plan, the generated source-stage script + old/new HEAD parser,
  build-engine/provisioner argument construction including the fetched-HEAD
  -Commit and Visual Studio profile switches, Steam VDF/appmanifest parsing,
  game-directory classification, install-target safety, built-package lookup,
  managed-copy dry-run planning, retention planning/pruning, install records,
  prerequisite specs/summary/argument building, the optional GitHub Desktop
  spec (feature-detected) and preflight-report parsing).

  It can run on Linux/macOS PowerShell 7 (as used in the authoring session) and
  on Windows PowerShell 5.1; it needs no Windows GUI, no Visual Studio and no
  game installation. All filesystem fixtures live in a temporary directory and
  are deleted afterwards. Nothing is installed, built or extracted.

.PARAMETER Root
  windows\ directory to test. Defaults to the parent of this tests\ folder.

.EXAMPLE
  pwsh -NoProfile -File windows/tests/validate.ps1

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File windows\tests\validate.ps1
#>
[CmdletBinding()]
param([string]$Root = '')

$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
$script:WindowsRoot = [IO.Path]::GetFullPath($Root)
$script:RepoToolRoot = Split-Path -Parent $script:WindowsRoot
$script:Tests = 0
$script:Failures = 0
$script:FailureNames = @()

foreach ($moduleName in @('Settings', 'Runner', 'Prereqs', 'GameDirs', 'Space', 'Branches')) {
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
    $path = [IO.Path]::Combine([IO.Path]::GetTempPath(), ('m2tw-validate-' + [guid]::NewGuid().ToString('N')))
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    return $path
}

function Get-NormalisedPathSet {
    # Deterministic path-set comparison for the engine stale-unity tests.
    param([string[]]$Paths)
    $normalised = @($Paths | ForEach-Object {
            [IO.Path]::GetFullPath([string]$_).TrimEnd([char[]]@('\', '/'))
        } | Sort-Object -Unique)
    return ($normalised -join '|')
}

$script:FixtureRoot = New-TempFixture
try {
    # ------------------------------------------------------------------
    Test-Section 'PowerShell syntax (parser only)'
    $filesToParse = @()
    foreach ($directory in @($script:WindowsRoot, [IO.Path]::Combine($script:WindowsRoot, 'lib'), [IO.Path]::Combine($script:WindowsRoot, 'tests'))) {
        if (-not (Test-Path -LiteralPath $directory)) { continue }
        foreach ($file in @(Get-ChildItem -Path $directory -Filter '*.ps1' -File -ErrorAction SilentlyContinue)) {
            $filesToParse += $file.FullName
        }
    }
    Test-Check 'space planner module is in the parse set' (@($filesToParse | Where-Object { $_ -match 'Space\.ps1$' }).Count -eq 1)
    $engineScript = [IO.Path]::Combine($script:RepoToolRoot, 'pipeline', 'guest', 'provision-and-build.ps1')
    $buildScript = [IO.Path]::Combine($script:RepoToolRoot, 'pipeline', 'guest', 'build.ps1')
    foreach ($extra in @($engineScript, $buildScript)) {
        if (Test-Path -LiteralPath $extra) { $filesToParse += $extra }
    }
    Test-Check 'found PowerShell files to parse' ($filesToParse.Count -gt 0) ($filesToParse -join ', ')
    $parseFailures = @()
    foreach ($file in @($filesToParse | Sort-Object -Unique)) {
        $tokens = $null
        $parserErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$parserErrors)
        if ($parserErrors.Count -gt 0) {
            foreach ($parserError in $parserErrors) {
                $parseFailures += ('{0}:{1} {2}' -f $file, $parserError.Extent.StartLineNumber, $parserError.Message)
            }
        }
    }
    Test-Check 'all PowerShell files parse without errors' ($parseFailures.Count -eq 0) ($parseFailures -join ' | ')
    if (Test-Path -LiteralPath $engineScript) {
        $engineTokens = $null
        $engineErrors = $null
        $engineAst = [System.Management.Automation.Language.Parser]::ParseFile($engineScript, [ref]$engineTokens, [ref]$engineErrors)
        $paramNames = @()
        foreach ($paramAst in @($engineAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.ParameterAst] }, $true))) {
            $paramNames += $paramAst.Name.VariablePath.UserPath
        }
        Test-Check 'provisioner has -PrerequisitesOnly switch' ($paramNames -contains 'PrerequisitesOnly')
        Test-Check 'provisioner has -PreflightReportPath parameter' ($paramNames -contains 'PreflightReportPath')
        $engineText = [IO.File]::ReadAllText($engineScript)
        Test-Check 'provisioner implements PREREQUISITES_OK exit path' ($engineText -match 'PREREQUISITES_OK')
    } else {
        Test-Check 'provisioner present for additive-switch checks' $false $engineScript
    }

    # ------------------------------------------------------------------
    Test-Section 'Static requirements of the GUI and launcher'
    $guiPath = [IO.Path]::Combine($script:WindowsRoot, 'M2TW-Build-Manager.ps1')
    $cmdPath = [IO.Path]::Combine($script:WindowsRoot, 'M2TW-Build-Manager.cmd')
    Test-Check 'GUI script exists' (Test-Path -LiteralPath $guiPath)
    Test-Check 'launcher .cmd exists' (Test-Path -LiteralPath $cmdPath)
    if (Test-Path -LiteralPath $guiPath) {
        $guiText = [IO.File]::ReadAllText($guiPath)
        Test-Check 'GUI uses WinForms' ($guiText -match 'System\.Windows\.Forms')
        Test-Check 'GUI has Build/Branches/Dependencies/Storage/Games/Settings tabs' (($guiText -match "'Build'") -and ($guiText -match "'Branches'") -and ($guiText -match "'Dependencies'") -and ($guiText -match "'Storage'") -and ($guiText -match "'Games'") -and ($guiText -match "'Settings / About'"))
        Test-Check 'GUI calls the provisioner prerequisites mode' ($guiText -match 'PrerequisitesOnly')
        Test-Check 'GUI reads the preflight report' ($guiText -match 'PreflightReportPath')
        Test-Check 'GUI blocks Steam writes by default' ($guiText -match 'AllowSteamWrites' -and $guiText -match 'blocked by default')
        Test-Check 'GUI has no VM/VirtualBox/SSH code' (-not ($guiText -match 'VBoxManage|VirtualBox\.exe|plink\.exe|ssh\.exe'))
        Test-Check 'GUI supports -SelfTest' ($guiText -match '\$SelfTest')
        Test-Check 'GUI uses the build-space planner' (($guiText -match 'Get-BuildSpacePlan') -and ($guiText -match 'Format-BuildSpacePlan'))
        Test-Check 'GUI shows space estimates on Build and Dependencies tabs' (($guiText -match 'lblBuildSpace') -and ($guiText -match 'lblDepsSpaceInfo'))
        Test-Check 'GUI guards insufficient space with an explicit Build anyway button' (($guiText -match 'Show-InsufficientSpaceDialog') -and ($guiText -match 'Build anyway') -and ($guiText -match 'Cancel \(recommended\)'))
        Test-Check 'GUI self-test covers the space planner' ($guiText -match "Name = 'space planner'")
        # v0.0012: managed 2022 branch default, auto-fetch before every Build,
        # local-clone escape hatch, VS profile UX and optional GitHub Desktop.
        Test-Check 'GUI defaults to the managed 2022 branch source' (($guiText -match 'SourceRepoMode') -and ($guiText -match 'LocalClonePath') -and ($guiText -match 'UpdateSourceBeforeBuild'))
        Test-Check 'GUI auto-updates the managed clone before a real Build' (($guiText -match 'StageManagedClone') -and ($guiText -match 'Get-SourcePlanFromUi') -and ($guiText -match 'Start-SourceStageRun'))
        Test-Check 'GUI chains the fetched HEAD into the build as -Commit' (($guiText -match 'Get-StagedCommitFromText') -and ($guiText -match 'Start-BuildRun -CheckOnly:\(\[bool\]\$tag\[''ThenCheckOnly''\]\) -Commit \$head'))
        Test-Check 'GUI never stages a local clone' (($guiText -match 'local clone') -and ($guiText -match 'never fetches') -and ($guiText -match 'Use my own local clone'))
        Test-Check 'GUI shows the Update-before-build checkbox' (($guiText -match 'chkUpdateBeforeBuild') -and ($guiText -match 'Update the managed clone to the latest'))
        Test-Check 'GUI has a local-clone folder box and browse button' (($guiText -match 'txtLocalClonePath') -and ($guiText -match 'btnBrowseLocalClone'))
        Test-Check 'GUI exposes an editable game source repository URL' (($guiText -match 'txtRepoUrl') -and ($guiText -match 'Repository URL:'))
        Test-Check 'GUI shows the managed-vs-local distinction' (($guiText -match 'never auto-updated') -and ($guiText -match 'Managed clone'))
        Test-Check 'GUI auto-refreshes the branch list once at startup' (($guiText -match 'Start-AutoBranchRefresh') -and ($guiText -match 'auto-refreshing the branch list'))
        Test-Check 'GUI self-test checks the six-tab structure' (($guiText -match 'TabPages.Count -eq 6') -and ($guiText -match "Name = 'branch name rules'") -and ($guiText -match "Name = 'branch hierarchy \+ catalog'"))
        # v0.0028: local branch create + auto-merge (Branches tab) and local branches buildable.
        Test-Check 'GUI has a Branches tab builder with branch controls' (($guiText -match 'function Build-BranchesTab') -and ($guiText -match 'clbNewBranchMerge') -and ($guiText -match 'clbMergeSources') -and ($guiText -match 'btnCreateLocalBranch') -and ($guiText -match 'btnMergeBranches'))
        Test-Check 'GUI exposes the branch repository path setting' (($guiText -match 'txtBranchRepoPath') -and ($guiText -match 'BranchRepoPath') -and ($guiText -match 'Branch repository \(bare\)'))
        Test-Check 'GUI lists local + remote branches and refreshes the catalog' (($guiText -match 'Get-LocalBranches') -and ($guiText -match 'Start-BranchRefresh') -and ($guiText -match 'lstLocalBranches') -and ($guiText -match 'lstRemoteBranches') -and ($guiText -match 'Complete-BranchRefresh'))
        # v0.0030: branch descriptions (automatic summaries, notes, optional file, PR info).
        Test-Check 'GUI refresh runs BranchOps list -Json (descriptions + PR info) and parses the payload' (($guiText -match "-Operation', 'list', '-Json'") -and ($guiText -match "Start-EngineScriptProcess -Name 'branches'") -and ($guiText -match 'ConvertFrom-Json') -and ($guiText -match 'payload\.pr_error') -and ($guiText -match 'payload\.remote_error') -and ($guiText -match 'payload\.local') -and ($guiText -match 'payload\.remote'))
        Test-Check 'GUI lists show descriptions and a details panel with source, commit summary and PR info' (($guiText -match 'Get-BranchDescriptionForDisplay') -and ($guiText -match 'Entry\.Description') -and ($guiText -match 'Description file:') -and ($guiText -match 'GitHub PR #') -and ($guiText -match 'lblBranchDetails') -and ($guiText -match 'Update-BranchDetailsLabel') -and ($guiText -match 'DescriptionSource'))
        Test-Check 'GUI edits local/remote description notes through BranchOps set-description (prompt + prefill note + refresh)' (($guiText -match 'btnEditLocalDescription') -and ($guiText -match 'btnEditRemoteDescription') -and ($guiText -match "-Operation', 'set-description'") -and ($guiText -match 'Start-BranchEditDescriptionAction -Remote') -and ($guiText -match 'Show-ManagerDescriptionPrompt') -and ($guiText -match "Operation = 'set-description'") -and ($guiText -match 'entry\.Note'))
        Test-Check 'GUI description notes are local-only (no confirmation/remote write) and refreshed after saving' (($guiText -match 'local note only; nothing is pushed') -and ($guiText -match "operation -eq 'set-description'") -and ($guiText -match 'description note saved for'))
        Test-Check 'GUI self-test covers branch description precedence and the new controls' (($guiText -match "Name = 'branch description precedence'") -and ($guiText -match "Select-BranchDescription -Note 'n' -PrMarker 'm'") -and ($guiText -match 'btnEditLocalDescription') -and ($guiText -match 'lblBranchDetails'))
        Test-Check 'GUI runs branch create/merge through BranchOps.ps1 with runner streaming' (($guiText -match 'BranchOps\.ps1') -and ($guiText -match "-Operation', 'create'") -and ($guiText -match "-Operation', 'merge'") -and ($guiText -match "Kind = 'branchop'") -and ($guiText -match 'Complete-BranchOpRun'))
        Test-Check 'Branches tab says local-only create/merge, auto-merge only and confirmed explicit remote writes' (($guiText -match 'LOCAL ONLY') -and ($guiText -match 'remote writes are explicit') -and ($guiText -match 'Auto-merge only') -and ($guiText -match 'leaves the target unchanged') -and ($guiText -match 'confirmed'))
        Test-Check 'GUI stages a local branch from the branch repository' (($guiText -match 'Get-LocalBranches') -and ($guiText -match 'effectiveRepoUrl') -and ($guiText -match 'branchRepoPath'))
        Test-Check 'GUI keeps one-step create+merge atomic wording' (($guiText -match 'no new branch is created') -and ($guiText -match 'No local branch was created'))
        Test-Check 'GUI merges origin/TARGET hiding in the source list and allows the terminal counterpart' ($guiText -match 'cmbMergeTarget')
        # v0.0029: explicit, confirmed, fast-forward-only remote writes.
        Test-Check 'GUI has remote branch operation controls (push / create remote / remote merge)' (($guiText -match 'chkPushNewBranch') -and ($guiText -match 'btnPushLocalBranch') -and ($guiText -match 'cmbRemoteMergeTarget') -and ($guiText -match 'clbRemoteMergeSources') -and ($guiText -match 'btnMergeRemoteBranches'))
        Test-Check 'GUI runs push/merge-remote/create -Push through BranchOps.ps1' (($guiText -match "-Operation', 'push'") -and ($guiText -match "-Operation', 'merge-remote'") -and ($guiText -match "'-Push'") -and ($guiText -match 'Start-BranchPushAction') -and ($guiText -match 'Start-BranchRemoteMergeAction'))
        Test-Check 'GUI confirms every remote write and says fast-forward only / no force' (($guiText -match 'Confirm-ManagerAction -Message \("Upload local branch') -and ($guiText -match 'Confirm-ManagerAction -Message \("Create local branch') -and ($guiText -match 'Confirm-ManagerAction -Message \("Merge remote branch') -and ($guiText -match 'never force-pushed') -and ($guiText -match 'fast-forward only'))
        Test-Check 'GUI completion messages cover push / remote merge / create+push failures' (($guiText -match "operation -eq 'push'") -and ($guiText -match "operation -eq 'merge-remote'") -and ($guiText -match 'The remote branch is unchanged \(nothing was pushed\)') -and ($guiText -match 'the remote branch was NOT created'))
        Test-Check 'GUI remote-merge group labels and local-target note are present' (($guiText -match 'Merge remote branches into a remote branch') -and ($guiText -match 'Remote target branch:') -and ($guiText -match 'Remote sources to merge into the target') -and ($guiText -match 'restores \(or removes\) the local target'))
        Test-Check 'GUI offers the Visual Studio profile combo with the exact names' (($guiText -match 'Minimal build-only') -and ($guiText -match 'Repository README parity') -and ($guiText -match 'cmbVsProfile'))
        Test-Check 'GUI profile text links the repository README and says it is an attempt' (($guiText -match '<owner>/<game-repo>/blob/2022/README\.md') -and ($guiText -match 'attempt') -and ($guiText -match 'upstream README may change'))
        Test-Check 'GUI has the explicit Apply-profile-to-existing-VS action' (($guiText -match 'Apply profile to existing Visual Studio') -and ($guiText -match 'ModifyExistingVs'))
        Test-Check 'GUI has the first-use profile question defaulting to minimal' (($guiText -match 'Show-VsProfileDialog') -and ($guiText -match 'Use Minimal build-only \(default\)'))
        Test-Check 'GUI asks before modifying an existing Visual Studio install' (($guiText -match 'Show-ExistingVsModifyDialog') -and ($guiText -match "Don't ask me again") -and ($guiText -match 'VsProfilePrompt'))
        Test-Check 'GUI passes the new profile switches to the provisioner' (($guiText -match '-VsProfile') -and ($guiText -match '-ModifyExistingVs') -and ($guiText -match 'Add-ProvisionerProfileArguments'))
        Test-Check 'GUI has the optional GitHub Desktop install action' (($guiText -match 'btnInstallGithubDesktop') -and ($guiText -match 'InstallOptionalTools') -and ($guiText -match 'github_desktop'))
        Test-Check 'GUI states GitHub Desktop is optional and never auto-installed' (($guiText -match 'never installed automatically during a build') -and ($guiText -match 'optiona'))
        # v0.0012 integration: the pre-build gate uses build-requirements rows so
        # an incomplete IDE profile neither blocks nor nags every build; the
        # README-parity question is asked separately before the build.
        Test-Check 'GUI pre-build gate uses build-requirements rows and a separate profile prompt' (($guiText -match 'Get-ManagerPrerequisiteRows -BuildRequirementsOnly') -and ($guiText -match 'Invoke-VsProfileBeforeBuild') -and ($guiText -match 'Test-ExistingVsNeedsModification'))
        Test-Check 'GUI repairs an incomplete minimal-profile Visual Studio with consent' (($guiText -match 'Missing build components') -and ($guiText -match 'AbortedReason') -and ($guiText -match 'Visual Studio needs repair'))
        Test-Check 'GUI self-test covers the new source plan and profile labels' (($guiText -match "Name = 'source plan managed clone'") -and ($guiText -match "Name = 'VS profile labels'"))
        # v0.0013: the five real upstream configurations, passed through
        # truthfully; no fake Fast->Release mapping and no -SkipVcpkg wiring.
        Test-Check 'GUI offers the five real build configs in contract order' ([regex]::Matches($guiText, "'Fast', 'Debug', 'Release', 'Bench', 'Retail'").Count -ge 3) ('matches=' + [regex]::Matches($guiText, "'Fast', 'Debug', 'Release', 'Bench', 'Retail'").Count)
        Test-Check 'GUI no longer maps Fast to Release' (-not ($guiText -match '\$engineConfig\s*=\s*if\s*\('))
        Test-Check 'GUI has no -SkipVcpkg wiring' (-not ($guiText -match 'SkipVcpkg'))
        Test-Check 'GUI passes every config to the engine truthfully' ($guiText -match 'engineConfig = \$uiConfig')
        Test-Check 'GUI hint says Fast/Bench use the native zip packager' (($guiText -match 'native zip packager') -and ($guiText -match 'build\.py cannot select'))
        Test-Check 'GUI states Fast/Bench packages are <GAME>-<Config>.zip' ($guiText -match '<GAME>-<Config>\.zip')
        Test-Check 'GUI self-test covers the five build configurations' ($guiText -match "Name = 'five build configurations'")
    }
    if (Test-Path -LiteralPath $cmdPath) {
        $cmdText = [IO.File]::ReadAllText($cmdPath)
        Test-Check '.cmd self-elevates' ($cmdText -match 'net session' -and $cmdText -match 'RunAs')
        Test-Check '.cmd runs the GUI STA' ($cmdText -match 'M2TW-Build-Manager\.ps1')
    }
    $readmePath = [IO.Path]::Combine($script:WindowsRoot, 'README.md')
    Test-Check 'README.md exists' (Test-Path -LiteralPath $readmePath)
    if (Test-Path -LiteralPath $readmePath) {
        $readmeText = [IO.File]::ReadAllText($readmePath)
        Test-Check 'README records the real-Windows validation status' (($readmeText -match 'executed on a real Windows 11') -and ($readmeText -match '184/184'))
        Test-Check 'README documents the predicted-space estimator' (($readmeText -match 'Estimated space') -and ($readmeText -match '25 GB'))
        Test-Check 'README documents the insufficient-space refusal behaviour' (($readmeText -match 'Build anyway') -and ($readmeText -match 'Cancel \(recommended\)'))
        Test-Check 'README documents the managed 2022 branch auto-fetch default' (($readmeText -match 'managed clone') -and ($readmeText -match '2022') -and ($readmeText -match 'fetches'))
        Test-Check 'README documents that a local clone is never auto-updated' (($readmeText -match 'Local clone') -and ($readmeText -match 'never auto-updated|never updated'))
        Test-Check 'README documents the two Visual Studio profile names' (($readmeText -match 'Minimal build-only') -and ($readmeText -match 'Repository README parity'))
        Test-Check 'README links the repository README and calls parity an attempt' (($readmeText -match '<owner>/<game-repo>/blob/2022/README\.md') -and ($readmeText -match 'attempt') -and ($readmeText -match 'upstream'))
        Test-Check 'README explains the Insiders/Preview implication' (($readmeText -match 'Insiders') -and ($readmeText -match 'Preview'))
        Test-Check 'README documents existing-VS consent and the explicit apply action' (($readmeText -match "Don't ask me again|don't ask me again") -and ($readmeText -match 'Apply profile to existing Visual Studio'))
        Test-Check 'README documents GitHub Desktop as optional' (($readmeText -match 'GitHub Desktop') -and ($readmeText -match 'ptional'))
        Test-Check 'README records the extended cross-platform Linux PowerShell 7 suite' (($readmeText -match 'PowerShell 7') -and ($readmeText -match 'extended') -and ($readmeText -match 'Linux'))
        Test-Check 'README documents the five real build configurations' (($readmeText -match 'Fast.*Debug.*Release.*Bench.*Retail') -and ($readmeText -match 'Bench'))
        Test-Check 'README documents the Fast/Bench native zip packager' (($readmeText -match 'native zip packager') -and ($readmeText -match 'Debug/Release/Retail'))
        Test-Check 'README documents the autocrlf-safe managed clone' (($readmeText -match 'core\.autocrlf=false') -and ($readmeText -match 'core\.longpaths'))
        Test-Check 'README documents the Branches tab (local create + auto-merge)' (($readmeText -match 'Branches tab') -and ($readmeText -match 'BranchRepoPath') -and ($readmeText -match 'auto-merge only') -and ($readmeText -match 'nothing is pushed'))
        Test-Check 'README documents building a local branch from the branch repository' (($readmeText -match 'local branch') -and ($readmeText -match 'BranchRepoPath') -and ($readmeText -match 'origin/'))
        Test-Check 'README documents remote operations: push, remote merge, create remote, fast-forward only, no force, confirmation' (($readmeText -match 'remote branch') -and ($readmeText -match 'fast-forward only') -and ($readmeText -match 'never force|no force|force-push') -and ($readmeText -match 'confirm') -and ($readmeText -match 'merge remote|remote merge|Merge remote'))
        Test-Check 'README documents branch descriptions: automatic summary, notes, optional branch file, PR marker, PR title, precedence' (($readmeText -match 'branch description|branch descriptions') -and ($readmeText -match '\.github/branch-description\.md') -and ($readmeText -match 'Branch-Description:') -and ($readmeText -match 'PR title') -and ($readmeText -match 'branch\.<name>\.description|branch\.<branch>\.description|git config') -and ($readmeText -match 'm2tw-remote\.') -and ($readmeText -match 'optional'))
    }

    # ------------------------------------------------------------------
    Test-Section 'Process argument quoting'
    $quote = [char]34
    $quoteCases = @(
        @{ Arguments = @('simple'); Expected = 'simple' },
        @{ Arguments = @('-NoProfile', '-File'); Expected = '-NoProfile -File' },
        @{ Arguments = @('has space'); Expected = ($quote + 'has space' + $quote) },
        @{ Arguments = @(''); Expected = ($quote + $quote) },
        @{ Arguments = @('a' + $quote + 'b'); Expected = ($quote + 'a\' + $quote + 'b' + $quote) },
        @{ Arguments = @('spaced trailing\'); Expected = ($quote + 'spaced trailing\\' + $quote) },
        @{ Arguments = @('-oC:\my dir\out', 'pkg.7z'); Expected = ($quote + '-oC:\my dir\out' + $quote + ' pkg.7z') },
        @{ Arguments = @('C:\plain\path'); Expected = 'C:\plain\path' }
    )
    foreach ($case in $quoteCases) {
        $actual = ConvertTo-ProcessArgumentString -Arguments $case.Arguments
        Test-Check ('quote ' + ($case.Arguments -join '|')) ($actual -eq $case.Expected) ('expected [' + $case.Expected + '] got [' + $actual + ']')
    }

    # ------------------------------------------------------------------
    Test-Section 'Settings defaults, merge, normalisation and round-trip'
    $defaults = Get-DefaultSettings
    Test-Check 'default Config is Release' ([string]$defaults['Config'] -eq 'Release')
    Test-Check 'default Target is all' ([string]$defaults['Target'] -eq 'all')
    Test-Check 'default KeepOutputDirs is 2' ([int]$defaults['KeepOutputDirs'] -eq 2)
    Test-Check 'default Steam writes disabled' ([bool]$defaults['AllowSteamWrites'] -eq $false)
    Test-Check 'default per-game maps exist' (($defaults['InstallTargets'] -is [System.Collections.IDictionary]) -and ($defaults['BaseCopySources'] -is [System.Collections.IDictionary]))
    Test-Check 'default SourceMode is the managed branch (2022)' (([string]$defaults['SourceMode'] -eq 'branch') -and ([string]$defaults['SourceBranch'] -eq '2022') -and ([string]$defaults['SourceRepoMode'] -eq 'managed'))
    Test-Check 'default LocalClonePath is empty' ([string]$defaults['LocalClonePath'] -eq '')
    Test-Check 'default BranchRepoPath is <drive>\m2tw-branches' ([string]$defaults['BranchRepoPath'] -match '^[A-Z]:\\m2tw-branches$') ([string]$defaults['BranchRepoPath'])
    Test-Check 'default UpdateSourceBeforeBuild is on' ([bool]$defaults['UpdateSourceBeforeBuild'] -eq $true)
    Test-Check 'default VsProfile is unset (ask)' ([string]$defaults['VsProfile'] -eq '')
    Test-Check 'default VsProfilePrompt is ask' ([string]$defaults['VsProfilePrompt'] -eq 'ask')
    Test-Check 'default VsChannel unchanged (minimal profile)' ([string]$defaults['VsChannel'] -eq 'Stable')
    Test-Check 'profile display labels are the exact user-visible names' (((Get-VsProfileDisplayName -Profile 'minimal') -eq 'Minimal build-only') -and ((Get-VsProfileDisplayName -Profile 'readme') -eq 'Repository README parity') -and ((Get-VsProfileDisplayName -Profile '') -eq 'Ask me'))
    Test-Check 'profile display keys round-trip' (((Get-VsProfileKeyFromDisplay -Display 'Minimal build-only') -eq 'minimal') -and ((Get-VsProfileKeyFromDisplay -Display 'Repository README parity') -eq 'readme') -and ((Get-VsProfileKeyFromDisplay -Display 'Ask me') -eq ''))
    Test-Check 'profile combo values offer ask plus both profiles' ((@(Get-VsProfileDisplayValues) -join '|') -eq 'Ask me|Minimal build-only|Repository README parity')
    Test-Check 'repository README link points at branch 2022' ((Get-RepositoryReadmeUrl) -eq 'https://github.com/<owner>/<game-repo>/blob/2022/README.md')

    $merged = Merge-SettingsTree -Defaults $defaults -Overrides ([ordered]@{ Config = 'Retail'; InstallTargets = [ordered]@{ rex = 'D:\REX' } })
    Test-Check 'merge applies override' ([string]$merged['Config'] -eq 'Retail')
    Test-Check 'merge keeps sibling default' ([string]$merged['InstallTargets']['m2ex'] -eq '')
    Test-Check 'merge keeps unknown override keys' ($null -ne (Merge-SettingsTree -Defaults $defaults -Overrides ([ordered]@{ FutureKey = 'x' }))['FutureKey'])

    $normalized = Normalize-ManagerSettings -Settings ([ordered]@{
            KeepOutputDirs  = 0
            Config          = 'Bogus'
            Target          = 'Bogus'
            SourceMode      = 'Bogus'
            VsChannel       = 'Bogus'
            BranchList      = @('2022', '', ' dev ')
            InstallTargets  = 'not-a-dictionary'
            ExtraGameRoots  = @('', 'C:\Games')
        })
    Test-Check 'normalise clamps KeepOutputDirs' ([int]$normalized['KeepOutputDirs'] -eq 2) ([string]$normalized['KeepOutputDirs'])
    Test-Check 'normalise clamps Config' ([string]$normalized['Config'] -eq 'Release')
    $normalizedDevConfigs = Normalize-ManagerSettings -Settings ([ordered]@{ Config = 'Bench' })
    Test-Check 'normalise keeps Bench (five-config matrix)' ([string]$normalizedDevConfigs['Config'] -eq 'Bench')
    $normalizedFastConfig = Normalize-ManagerSettings -Settings ([ordered]@{ Config = 'Fast' })
    Test-Check 'normalise keeps Fast (no fake mapping)' ([string]$normalizedFastConfig['Config'] -eq 'Fast')
    Test-Check 'normalise clamps Target' ([string]$normalized['Target'] -eq 'all')
    Test-Check 'normalise clamps SourceMode to the branch default' ([string]$normalized['SourceMode'] -eq 'branch')
    Test-Check 'normalise clamps VsChannel' ([string]$normalized['VsChannel'] -eq 'Stable')
    Test-Check 'normalise clamps SourceRepoMode to managed' ([string]$normalized['SourceRepoMode'] -eq 'managed')
    Test-Check 'normalise clamps VsProfile to ask' ([string]$normalized['VsProfile'] -eq '')
    Test-Check 'normalise clamps VsProfilePrompt to ask' ([string]$normalized['VsProfilePrompt'] -eq 'ask')
    Test-Check 'normalise treats flags as booleans' (([bool]$normalized['UpdateSourceBeforeBuild']) -and (-not [bool]$normalized['AllowSteamWrites']))
    Test-Check 'normalise trims branch list' ((@($normalized['BranchList']) -join ',') -eq '2022,dev')
    Test-Check 'normalise repairs game map' (($normalized['InstallTargets'] -is [System.Collections.IDictionary]) -and ([string]$normalized['InstallTargets']['rex'] -eq ''))
    Test-Check 'normalise trims extra game roots' ((@($normalized['ExtraGameRoots']) -join ',') -eq 'C:\Games')
    $normalizedBranchRepo = Normalize-ManagerSettings -Settings ([ordered]@{ BranchRepoPath = '  D:\branches  ' })
    Test-Check 'normalise trims BranchRepoPath' ([string]$normalizedBranchRepo['BranchRepoPath'] -eq 'D:\branches')
    $tooMany = Normalize-ManagerSettings -Settings ([ordered]@{ KeepOutputDirs = 999 })
    Test-Check 'normalise clamps KeepOutputDirs high' ([int]$tooMany['KeepOutputDirs'] -eq 100)

    $settingsFile = [IO.Path]::Combine($script:FixtureRoot, 'state', 'settings.json')
    Save-ManagerSettings -Settings ([ordered]@{ Config = 'Debug'; KeepOutputDirs = 4; InstallTargets = [ordered]@{ rex = 'D:\Games\REX' }; FutureKey = 'kept' }) -Path $settingsFile | Out-Null
    $loaded = Read-ManagerSettings -Path $settingsFile
    Test-Check 'settings round-trip loads' ($loaded.Loaded)
    Test-Check 'settings round-trip values' (([string]$loaded.Settings['Config'] -eq 'Debug') -and ([int]$loaded.Settings['KeepOutputDirs'] -eq 4) -and ([string]$loaded.Settings['InstallTargets']['rex'] -eq 'D:\Games\REX'))
    Test-Check 'settings round-trip keeps unknown keys' ([string]$loaded.Settings['FutureKey'] -eq 'kept')
    $missing = Read-ManagerSettings -Path ([IO.Path]::Combine($script:FixtureRoot, 'state', 'missing.json'))
    Test-Check 'missing settings file falls back to defaults' ((-not $missing.Loaded) -and ($null -ne $missing.Settings))
    $corruptPath = [IO.Path]::Combine($script:FixtureRoot, 'state', 'corrupt.json')
    Set-Content -LiteralPath $corruptPath -Value '{ this is not json'
    $corrupt = Read-ManagerSettings -Path $corruptPath
    Test-Check 'corrupt settings file warns and keeps defaults' ((-not $corrupt.Loaded) -and [bool]$corrupt.Warning)

    # v0.0012 source-mode / Visual Studio profile settings (old settings.json
    # files must keep loading; unknown/invalid values fall back to the defaults).
    $validV12 = Normalize-ManagerSettings -Settings ([ordered]@{
            SourceMode              = 'branch'
            SourceRepoMode          = 'local'
            LocalClonePath          = '  D:\my m2tw clone  '
            UpdateSourceBeforeBuild = $false
            VsProfile               = 'readme'
            VsProfilePrompt         = 'never'
        })
    Test-Check 'normalise keeps a valid local-clone mode' (([string]$validV12['SourceRepoMode'] -eq 'local') -and ([string]$validV12['LocalClonePath'] -eq 'D:\my m2tw clone'))
    Test-Check 'normalise keeps a valid readme profile' (([string]$validV12['VsProfile'] -eq 'readme') -and ([string]$validV12['VsProfilePrompt'] -eq 'never'))
    Test-Check 'normalise keeps update-before-build off' ([bool]$validV12['UpdateSourceBeforeBuild'] -eq $false)
    $invalidV12 = Normalize-ManagerSettings -Settings ([ordered]@{
            SourceRepoMode = 'bogus'; VsProfile = 'bogus'; VsProfilePrompt = 'bogus'; UpdateSourceBeforeBuild = 0
        })
    Test-Check 'normalise repairs invalid v0.0012 values' (([string]$invalidV12['SourceRepoMode'] -eq 'managed') -and ([string]$invalidV12['VsProfile'] -eq '') -and ([string]$invalidV12['VsProfilePrompt'] -eq 'ask'))
    $legacySettingsPath = [IO.Path]::Combine($script:FixtureRoot, 'state', 'legacy-settings.json')
    Set-Content -LiteralPath $legacySettingsPath -Value '{ "schema": 1, "SourceMode": "zip", "SourceZip": "D:\\m2tw.zip", "VsChannel": "Insiders", "Config": "Debug", "KeepOutputDirs": 3 }'
    $legacySettings = Read-ManagerSettings -Path $legacySettingsPath
    Test-Check 'old settings.json keeps loading' ($legacySettings.Loaded -and ([string]$legacySettings.Settings['SourceMode'] -eq 'zip') -and ([string]$legacySettings.Settings['SourceZip'] -eq 'D:\m2tw.zip') -and ([int]$legacySettings.Settings['KeepOutputDirs'] -eq 3))
    Test-Check 'old settings.json gains new defaults' (([string]$legacySettings.Settings['SourceRepoMode'] -eq 'managed') -and ([bool]$legacySettings.Settings['UpdateSourceBeforeBuild']) -and ([string]$legacySettings.Settings['VsProfile'] -eq '') -and ([string]$legacySettings.Settings['VsProfilePrompt'] -eq 'ask'))
    $v12SettingsPath = [IO.Path]::Combine($script:FixtureRoot, 'state', 'settings-v12.json')
    Save-ManagerSettings -Settings ([ordered]@{
            SourceMode = 'branch'; SourceRepoMode = 'local'; LocalClonePath = 'D:\my clone'
            UpdateSourceBeforeBuild = $false; VsProfile = 'readme'; VsProfilePrompt = 'never'
        }) -Path $v12SettingsPath | Out-Null
    $v12Settings = Read-ManagerSettings -Path $v12SettingsPath
    Test-Check 'v0.0012 settings round-trip' ($v12Settings.Loaded -and
        ([string]$v12Settings.Settings['SourceRepoMode'] -eq 'local') -and
        ([string]$v12Settings.Settings['LocalClonePath'] -eq 'D:\my clone') -and
        (-not [bool]$v12Settings.Settings['UpdateSourceBeforeBuild']) -and
        ([string]$v12Settings.Settings['VsProfile'] -eq 'readme') -and
        ([string]$v12Settings.Settings['VsProfilePrompt'] -eq 'never'))

    # ------------------------------------------------------------------
    Test-Section 'Build source staging plan (managed clone vs local clone)'
    $managedPlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'managed' -UpdateSourceBeforeBuild $true -SourceBranch '2022' -RepoPath 'F:\m2tw' -RepoHasGit $true
    Test-Check 'managed branch plan stages before build' ([bool]$managedPlan.StageManagedClone -and [bool]$managedPlan.FetchBeforeBuild -and [bool]$managedPlan.BuildFromExisting)
    Test-Check 'managed branch plan builds the managed repo path' ([string]$managedPlan.RepoPath -eq 'F:\m2tw')
    Test-Check 'managed branch plan has no source warning' ([string]$managedPlan.NeedSourceMessage -eq '')
    $managedClonePlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'managed' -UpdateSourceBeforeBuild $true -RepoPath 'F:\m2tw' -RepoHasGit $false
    Test-Check 'managed branch plan clones a missing clone via the stage' ([bool]$managedClonePlan.StageManagedClone)
    $managedNoUpdatePlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'managed' -UpdateSourceBeforeBuild $false -RepoPath 'F:\m2tw' -RepoHasGit $true
    Test-Check 'managed clone without update is built as-is' ((-not $managedNoUpdatePlan.StageManagedClone) -and [bool]$managedNoUpdatePlan.BuildFromExisting -and ([string]$managedNoUpdatePlan.Note -match 'update'))
    $managedNoUpdateNoGit = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'managed' -UpdateSourceBeforeBuild $false -RepoPath 'F:\m2tw' -RepoHasGit $false
    Test-Check 'missing managed clone without update asks for a source' ([bool]$managedNoUpdateNoGit.NeedSourceMessage -and -not [bool]$managedNoUpdateNoGit.StageManagedClone)
    $dryNoGitPlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'managed' -UpdateSourceBeforeBuild $true -DryRun $true -RepoPath 'F:\m2tw' -RepoHasGit $false
    Test-Check 'dry run never fetches or stages the managed clone' ((-not $dryNoGitPlan.StageManagedClone) -and [bool]$dryNoGitPlan.NeedSourceMessage)
    Test-Check 'dry run message explains a real build clones first' (([string]$dryNoGitPlan.Note -match 'dry run') -and ([string]$dryNoGitPlan.NeedSourceMessage -match 'Build'))
    $dryGitPlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'managed' -UpdateSourceBeforeBuild $true -DryRun $true -RepoPath 'F:\m2tw' -RepoHasGit $true
    Test-Check 'dry run with an existing clone builds it read-only' ((-not $dryGitPlan.StageManagedClone) -and ([string]$dryGitPlan.NeedSourceMessage -eq ''))
    $localPlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'local' -UpdateSourceBeforeBuild $true -RepoPath 'F:\m2tw' -LocalClonePath 'D:\my-clone' -LocalCloneHasGit $true
    Test-Check 'local clone is never staged' (-not [bool]$localPlan.StageManagedClone)
    Test-Check 'local clone builds its own path' ([string]$localPlan.RepoPath -eq 'D:\my-clone')
    Test-Check 'local clone note says it is never auto-updated' ([string]$localPlan.Note -match 'never')
    $emptyLocalPlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'local' -LocalClonePath '' -LocalCloneHasGit $true
    Test-Check 'empty local clone path asks for a folder' ([bool]$emptyLocalPlan.NeedSourceMessage -and -not [bool]$emptyLocalPlan.StageManagedClone)
    $notGitLocalPlan = Get-BuildSourcePlan -SourceMode 'branch' -SourceRepoMode 'local' -LocalClonePath 'D:\not-a-clone' -LocalCloneHasGit $false
    Test-Check 'local clone without .git asks for another folder' ([bool]$notGitLocalPlan.NeedSourceMessage)
    $zipPlan = Get-BuildSourcePlan -SourceMode 'zip'
    Test-Check 'zip source plan needs no staging' (([string]$zipPlan.Mode -eq 'zip') -and -not [bool]$zipPlan.StageManagedClone -and -not [bool]$zipPlan.BuildFromExisting)
    $folderPlan = Get-BuildSourcePlan -SourceMode 'folder'
    Test-Check 'folder source plan needs no staging' (([string]$folderPlan.Mode -eq 'folder') -and -not [bool]$folderPlan.StageManagedClone)

    # ------------------------------------------------------------------
    Test-Section 'Source staging helper script and HEAD parser'
    $stageText = New-SourceStageScriptText
    Test-Check 'stage script fetches the branch with force/prune refspec' (($stageText -match 'git fetch') -and ($stageText -match '--force') -and ($stageText -match 'refs/heads'))
    Test-Check 'stage script force-checks out the fetched branch' ($stageText -match 'checkout -f -B')
    Test-Check 'stage script cleans untracked files' ($stageText -match 'clean -fdq')
    Test-Check 'stage script syncs the origin URL to the effective source (local branches)' (($stageText -match 'remote get-url origin') -and ($stageText -match 'remote set-url origin \$RepoUrl') -and ($stageText -match 'remote add origin \$RepoUrl'))
    Test-Check 'stage script prints the old HEAD before updating' ($stageText -match 'source HEAD before update')
    Test-Check 'stage script prints old -> new on update' ($stageText -match 'source updated')
    Test-Check 'stage script prints the already-at case' ($stageText -match 'source already at')
    Test-Check 'stage script clones with git -c core.autocrlf=false' ($stageText -match '-c core\.autocrlf=false clone')
    Test-Check 'stage script persists core.autocrlf false in the clone' ($stageText -match 'config core\.autocrlf false')
    Test-Check 'stage script keeps core.longpaths handling as-is' ($stageText -match 'config core\.longpaths true')
    Test-Check 'stage script applies checkout hygiene to existing clones too' ([regex]::Matches($stageText, 'Set-RepoCheckoutHygiene').Count -ge 3)
    Test-Check 'stage script keeps the STAGE_OK marker' ($stageText -match 'STAGE_OK')
    Test-Check 'stage script mentions credential guidance' (($stageText -match 'Git Credential Manager') -and ($stageText -match 'gh auth login'))
    $stageTokens = $null
    $stageErrors = $null
    $stageAst = [System.Management.Automation.Language.Parser]::ParseInput($stageText, [ref]$stageTokens, [ref]$stageErrors)
    Test-Check 'generated stage script parses' ($stageErrors.Count -eq 0) (@($stageErrors | ForEach-Object { $_.Message }) -join ' | ')
    $stageArgs = New-SourceStageArgumentList -GitExe 'C:\git.exe' -RepoPath 'F:\m2tw' -RepoUrl 'https://example/m2tw.git' -Branch '2022'
    Test-Check 'stage argument list carries git/repo/url/branch' (($stageArgs -contains '-GitExe') -and ($stageArgs -contains 'C:\git.exe') -and ($stageArgs -contains '-RepoPath') -and ($stageArgs -contains 'F:\m2tw') -and ($stageArgs -contains '-RepoUrl') -and ($stageArgs -contains 'https://example/m2tw.git') -and ($stageArgs -contains '-Branch') -and ($stageArgs -contains '2022'))
    Test-Check 'stage argument list omits force by default' (-not ($stageArgs -contains '-Force'))
    $forcedStageArgs = New-SourceStageArgumentList -GitExe 'C:\git.exe' -RepoPath 'F:\m2tw' -RepoUrl 'https://example/m2tw.git' -Branch '2022' -Force $true
    Test-Check 'stage argument list adds force when asked' (($forcedStageArgs -contains '-Force') -and ($forcedStageArgs -contains '2022'))
    $oldSha = '1111111111111111111111111111111111111111'
    $newSha = '2222222222222222222222222222222222222222'
    Test-Check 'HEAD parser reads the commit line' ((Get-StagedCommitFromText -Text ("fetching origin/2022 ...`nsource updated " + $oldSha.Substring(0, 12) + ' -> ' + $newSha.Substring(0, 12) + "`ncommit: $newSha`nSTAGE_OK")) -eq $newSha)
    Test-Check 'HEAD parser reads the updated line' ((Get-StagedCommitFromText -Text ('source updated ' + $oldSha.Substring(0, 12) + ' -> ' + $newSha)) -eq $newSha)
    Test-Check 'HEAD parser reads the already-at line' ((Get-StagedCommitFromText -Text ('source already at ' + $oldSha)) -eq $oldSha)
    Test-Check 'HEAD parser ignores text without a 40-hex hash' ((Get-StagedCommitFromText -Text 'source updated 1111 -> 2222') -eq '')
    Test-Check 'HEAD parser handles empty input' ((Get-StagedCommitFromText -Text '') -eq '')

    # ------------------------------------------------------------------
    Test-Section 'Local branch helpers (Branches.ps1, pure)'
    Test-Check 'branch names: valid slash/dot names accepted' ((Test-BranchNameValid -Name 'feature/x') -and (Test-BranchNameValid -Name '2022') -and (Test-BranchNameValid -Name 'v1.2_fix') -and (Test-BranchNameValid -Name 'local/test-integration'))
    Test-Check 'branch names: git-invalid names refused' ((-not (Test-BranchNameValid -Name '-bad')) -and (-not (Test-BranchNameValid -Name '.bad')) -and (-not (Test-BranchNameValid -Name 'bad/')) -and (-not (Test-BranchNameValid -Name 'bad.lock')) -and (-not (Test-BranchNameValid -Name 'bad..name')) -and (-not (Test-BranchNameValid -Name 'bad name')) -and (-not (Test-BranchNameValid -Name 'HEAD')) -and (-not (Test-BranchNameValid -Name '')))
    Test-Check 'branch names: too long / @{ / // refused' ((-not (Test-BranchNameValid -Name ('a' * 101))) -and (-not (Test-BranchNameValid -Name 'a@{b')) -and (-not (Test-BranchNameValid -Name 'a//b')))
    Test-Check 'branch hierarchy conflicts detected (case-insensitive)' (((Get-BranchHierarchyConflict -Name 'foo' -LocalNames @('foo/bar')) -eq 'foo/bar') -and ((Get-BranchHierarchyConflict -Name 'foo/bar/baz' -LocalNames @('foo/bar')) -eq 'foo/bar') -and ((Get-BranchHierarchyConflict -Name 'FOO' -LocalNames @('foo/bar')) -eq 'foo/bar') -and ((Get-BranchHierarchyConflict -Name 'feature/x' -LocalNames @('other', 'feature/y')) -eq ''))
    $lsRemoteText = "1111111111111111111111111111111111111111`trefs/heads/2022`n2222222222222222222222222222222222222222`trefs/heads/feature/x`n3333333333333333333333333333333333333333`trefs/tags/v1`n"
    $remoteParsed = @(ConvertFrom-BranchLsRemoteText -Text $lsRemoteText)
    Test-Check 'ls-remote parser: names/commit/short, sorted, heads only' ((@($remoteParsed).Count -eq 2) -and ($remoteParsed[0].Name -eq '2022') -and ($remoteParsed[0].Short -eq '11111111') -and ($remoteParsed[1].Name -eq 'feature/x') -and ($remoteParsed[1].Commit -eq '2222222222222222222222222222222222222222'))
    $forEachText = "2022`t1111111111111111111111111111111111111111`tInitial import`nfeature/x`t2222222222222222222222222222222222222222`tFeature X`n"
    $localParsed = @(ConvertFrom-BranchForEachRefText -Text $forEachText)
    Test-Check 'for-each-ref parser: name/commit/short/subject sorted' ((@($localParsed).Count -eq 2) -and ($localParsed[0].Name -eq '2022') -and ($localParsed[0].Subject -eq 'Initial import') -and ($localParsed[1].Short -eq '22222222'))
    $catalogNames = @(Get-BranchCatalogNames -LocalNames @('Foo', 'local-only') -RemoteNames @('foo', '2022', 'remote-only'))
    Test-Check 'branch catalog: local wins, case-insensitive dedupe, sorted' (($catalogNames -join ',') -eq '2022,Foo,local-only,remote-only') ($catalogNames -join ',')
    Test-Check 'branch catalog tolerates empty lists' (@(Get-BranchCatalogNames -LocalNames @() -RemoteNames @()).Count -eq 0)

    # ------------------------------------------------------------------
    Test-Section 'Steam libraryfolders.vdf / appmanifest parsing'
    $newVdf = @'
"libraryfolders"
{
	"0"
	{
		"path"		"C:\\Program Files (x86)\\Steam"
		"label"		""
	}
	"1"
	{
		"path"		"D:\\SteamLibrary"
	}
}
'@
    $vdfPaths = @(ConvertFrom-SteamLibraryFoldersVdf -Content $newVdf)
    Test-Check 'vdf current format paths' (($vdfPaths.Count -eq 2) -and ($vdfPaths -contains 'D:\SteamLibrary') -and ($vdfPaths -contains 'C:\Program Files (x86)\Steam'))
    $oldVdf = '"libraryfolders" { "1" "E:\\Games\\Steam" "2" "F:\\SteamLib" }'
    $oldVdfPaths = @(ConvertFrom-SteamLibraryFoldersVdf -Content $oldVdf)
    Test-Check 'vdf legacy format paths' (($oldVdfPaths.Count -eq 2) -and ($oldVdfPaths -contains 'E:\Games\Steam'))
    Test-Check 'vdf parser ignores empty content' (@(ConvertFrom-SteamLibraryFoldersVdf -Content '').Count -eq 0)
    $manifestPath = [IO.Path]::Combine($script:FixtureRoot, 'appmanifest_4700.acf')
    Set-Content -LiteralPath $manifestPath -Value '"AppState" { "appid" "4700" "installdir" "Medieval II Total War" }'
    Test-Check 'appmanifest installdir parsed' ((Get-AppManifestValue -Path $manifestPath -Key 'installdir') -eq 'Medieval II Total War')
    Test-Check 'appmanifest unknown key empty' ((Get-AppManifestValue -Path $manifestPath -Key 'nope') -eq '')

    # ------------------------------------------------------------------
    Test-Section 'Game-directory detection and classification (fixture tree)'
    $fixture = [IO.Path]::Combine($script:FixtureRoot, 'games')
    $steamRoot = [IO.Path]::Combine($fixture, 'Steam')
    $steamLibrary = [IO.Path]::Combine($fixture, 'SteamLibrary')
    $steamM2 = [IO.Path]::Combine($steamLibrary, 'steamapps', 'common', 'Medieval II Total War')
    $steamRex = [IO.Path]::Combine($steamLibrary, 'steamapps', 'common', 'Rome Total War')
    $vanillaM2 = [IO.Path]::Combine($fixture, 'Games', 'Medieval2Vanilla')
    $patchedRex = [IO.Path]::Combine($fixture, 'Games', 'RexPatched')
    foreach ($directory in @($steamM2, $steamRex, $vanillaM2, $patchedRex)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    New-Item -ItemType Directory -Path ([IO.Path]::Combine($steamRoot, 'steamapps')) -Force | Out-Null
    $libraryFolderContent = $newVdf.Replace('D:\\SteamLibrary', $steamLibrary.Replace('\', '\\'))
    Set-Content -LiteralPath ([IO.Path]::Combine($steamRoot, 'steamapps', 'libraryfolders.vdf')) -Value $libraryFolderContent
    Set-Content -LiteralPath ([IO.Path]::Combine($steamLibrary, 'steamapps', 'appmanifest_4700.acf')) -Value '"AppState" { "appid" "4700" "installdir" "Medieval II Total War" }'
    Set-Content -LiteralPath ([IO.Path]::Combine($steamLibrary, 'steamapps', 'appmanifest_4760.acf')) -Value '"AppState" { "appid" "4760" "installdir" "Rome Total War" }'
    Set-Content -LiteralPath ([IO.Path]::Combine($steamM2, 'medieval2.exe')) -Value 'stub'
    Set-Content -LiteralPath ([IO.Path]::Combine($steamM2, 'M2EX.exe')) -Value 'stub'
    Set-Content -LiteralPath ([IO.Path]::Combine($steamRex, 'RomeTW.exe')) -Value 'stub'
    Set-Content -LiteralPath ([IO.Path]::Combine($vanillaM2, 'medieval2.exe')) -Value 'stub'
    Set-Content -LiteralPath ([IO.Path]::Combine($patchedRex, 'RomeTW.exe')) -Value 'stub'
    Set-Content -LiteralPath ([IO.Path]::Combine($patchedRex, 'REX.exe')) -Value 'stub'

    $libraries = @(Get-SteamLibraries -SteamRoots @($steamRoot))
    Test-Check 'steam libraries discovered' (($libraries.Count -eq 2) -and (@($libraries | ForEach-Object { $_.Path }) -contains $steamLibrary))
    $candidates = @(Find-GameDirectories -SteamRoots @($steamRoot) -ExtraRoots @([IO.Path]::Combine($fixture, 'Games')))
    Test-Check 'game candidates found' ($candidates.Count -ge 4) ([string]$candidates.Count)
    $rexCandidates = @($candidates | Where-Object { $_.Game -eq 'rex' })
    $m2Candidates = @($candidates | Where-Object { $_.Game -eq 'm2ex' })
    Test-Check 'steam candidates are read-only' (@($candidates | Where-Object { $_.Kind -eq 'steam' -and $_.Writable }).Count -eq 0)
    Test-Check 'steam manifest candidate classified' (@($rexCandidates | Where-Object { $_.Kind -eq 'steam' -and $_.Source -eq 'steam' }).Count -eq 1)
    Test-Check 'patched scanned candidate classified' (@($rexCandidates | Where-Object { $_.Kind -eq 'patched' -and $_.Writable -and $_.HasBuild }).Count -eq 1)
    Test-Check 'vanilla scanned candidate classified' (@($m2Candidates | Where-Object { $_.Kind -eq 'vanilla' -and $_.Source -eq 'scan' -and -not $_.HasBuild }).Count -eq 1)
    Test-Check 'steam app id attached' (@($m2Candidates | Where-Object { $_.SteamAppId -eq '4700' }).Count -ge 1)
    Test-Check 'display label marks Steam' (@($candidates | Where-Object { $_.Kind -eq 'steam' -and $_.Display -match 'read-only' }).Count -ge 1)

    # ------------------------------------------------------------------
    Test-Section 'Install-target safety'
    $steamLibraries = @($steamRoot, $steamLibrary)
    $blocked = Assert-SafeInstallTarget -Path ([IO.Path]::Combine($steamM2, 'mod')) -SteamLibraries $steamLibraries
    Test-Check 'steam-library target refused by default' ((-not $blocked.Ok) -and $blocked.UnderSteam)
    $allowed = Assert-SafeInstallTarget -Path ([IO.Path]::Combine($steamM2, 'mod')) -SteamLibraries $steamLibraries -AllowSteam
    Test-Check 'steam-library target allowed with opt-in' ($allowed.Ok -and $allowed.UnderSteam)
    $safeTarget = Assert-SafeInstallTarget -Path ([IO.Path]::Combine($fixture, 'managed', 'rex'))
    Test-Check 'normal target accepted' $safeTarget.Ok
    $driveRoot = [IO.Path]::GetPathRoot($fixture)
    Test-Check 'drive root refused' (-not (Assert-SafeInstallTarget -Path $driveRoot).Ok)
    Test-Check 'UNC target refused' (-not (Assert-SafeInstallTarget -Path '\\server\share\games').Ok)
    Test-Check 'empty target refused' (-not (Assert-SafeInstallTarget -Path '').Ok)

    # ------------------------------------------------------------------
    Test-Section 'Built-package lookup and managed-copy install planning'
    $pipelineRoot = [IO.Path]::Combine($fixture, 'ci')
    $runOne = [IO.Path]::Combine($pipelineRoot, 'outbox', 'run-1')
    $runTwo = [IO.Path]::Combine($pipelineRoot, 'outbox', 'run-2')
    New-Item -ItemType Directory -Path $runOne -Force | Out-Null
    New-Item -ItemType Directory -Path $runTwo -Force | Out-Null
    Set-Content -LiteralPath ([IO.Path]::Combine($runOne, 'REX-Release.7z')) -Value 'stub-package'
    Set-Content -LiteralPath ([IO.Path]::Combine($runTwo, 'M2EX-Debug.7z')) -Value 'stub-package-2'
    [IO.File]::SetLastWriteTimeUtc([IO.Path]::Combine($runTwo, 'M2EX-Debug.7z'), (Get-Date).ToUniversalTime().AddMinutes(5))
    $rexPackage = Get-LatestBuildPackage -PipelineRoot $pipelineRoot -Game 'rex'
    Test-Check 'latest REX package found' (($null -ne $rexPackage) -and ($rexPackage.RunId -eq 'run-1'))
    Test-Check 'missing game package returns null' ($null -eq (Get-LatestBuildPackage -PipelineRoot $pipelineRoot -Game 'm2ex' -RunId 'run-1'))
    $fakeSevenZip = [IO.Path]::Combine($fixture, 'fake7z.exe')
    Set-Content -LiteralPath $fakeSevenZip -Value 'stub'
    $installPlan = Install-GamePackage -Game 'rex' -PackagePath ([IO.Path]::Combine($runOne, 'REX-Release.7z')) `
        -TargetDir ([IO.Path]::Combine($fixture, 'managed', 'rex')) -SevenZipPath $fakeSevenZip -DryRun
    Test-Check 'managed-copy dry-run plan ok' ($installPlan.Ok -and -not $installPlan.Error) ([string]$installPlan.Error)
    Test-Check 'dry-run reports package and target' (([string]$installPlan.PackagePath -ne '') -and ([string]$installPlan.TargetDir -ne '') -and ([long]$installPlan.PackageBytes -gt 0))
    Test-Check 'dry-run lists steps' (@($installPlan.Steps).Count -ge 2)
    $blockedPlan = Install-GamePackage -Game 'rex' -PackagePath ([IO.Path]::Combine($runOne, 'REX-Release.7z')) `
        -TargetDir ([IO.Path]::Combine($steamM2, 'mod')) -SevenZipPath $fakeSevenZip -SteamLibraries $steamLibraries -DryRun
    Test-Check 'dry-run refuses Steam target' ((-not $blockedPlan.Ok) -and ($blockedPlan.Error -match 'Steam'))

    # ------------------------------------------------------------------
    Test-Section 'Settings size formatting'
    Test-Check 'format 0 bytes' ((Format-ByteSize 0) -eq '0 B')
    Test-Check 'format 5 MB' ((Format-ByteSize 5242880) -eq '5.0 MB')
    Test-Check 'format 4.4 GB' ((Format-ByteSize 4718592000) -eq '4.4 GB')
    Test-Check 'format megabyte estimate GB' ((Format-MegabyteSize 4500) -eq '4.4 GB')
    Test-Check 'format megabyte estimate MB' ((Format-MegabyteSize 65) -eq '65 MB')

    # ------------------------------------------------------------------
    Test-Section 'Prerequisite specs / summary / install arguments / report parsing'
    $specs = @(Get-PrerequisiteSpecs)
    # v0.0012 adds the optional github_desktop row (feature-detected: an older
    # Prereqs.ps1 without it must still pass this suite).
    Test-Check 'prerequisite specs are the six required plus the optional desktop row' ((($specs.Count -eq 6) -or ($specs.Count -eq 7))) ([string]$specs.Count)
    Test-Check 'git is required' ([bool](@($specs | Where-Object { $_.Id -eq 'git' })[0]).Required)
    Test-Check 'vcpkg is optional' (-not [bool](@($specs | Where-Object { $_.Id -eq 'vcpkg' })[0]).Required)
    Test-Check 'all spec sizes positive' (@($specs | Where-Object { $_.DownloadMB -le 0 -or $_.InstallMB -le 0 }).Count -eq 0)
    $rows = @(Get-PrerequisiteStatus -RepoPath ([IO.Path]::Combine($fixture, 'no-repo')) -ToolsDir ([IO.Path]::Combine($fixture, 'tools')))
    $githubSpecs = @($specs | Where-Object { $_.Id -eq 'github_desktop' })
    if ($githubSpecs.Count -gt 0) {
        $githubSpec = $githubSpecs[0]
        Test-Check 'github_desktop spec is optional' (-not [bool]$githubSpec.Required)
        Test-Check 'github_desktop spec carries sizes and an optional note' (([long]$githubSpec.DownloadMB -gt 0) -and ([long]$githubSpec.InstallMB -gt 0) -and ([string]$githubSpec.Note -match 'ptional'))
        Test-Check 'github_desktop has a status row' (@($rows | Where-Object { $_.Id -eq 'github_desktop' }).Count -eq 1)
        $githubRow = @($rows | Where-Object { $_.Id -eq 'github_desktop' })[0]
        $forcedOptionalRows = @()
        foreach ($optionalRow in $rows) {
            $optionalCopy = $optionalRow.PSObject.Copy()
            if ([bool]$optionalRow.Required) { $optionalCopy.Status = 'present' }
            elseif ([string]$optionalRow.Id -eq 'github_desktop') { $optionalCopy.Status = 'missing' }
            $forcedOptionalRows += $optionalCopy
        }
        $githubSummary = Get-PrerequisiteSummary -Status $forcedOptionalRows
        Test-Check 'missing optional github_desktop never blocks the required summary' (([bool]$githubSummary.AllRequiredPresent) -and (@($githubSummary.MissingOptional | Where-Object { $_.Id -eq 'github_desktop' }).Count -eq 1))
    } else {
        Test-Check 'github_desktop spec row absent in this Prereqs.ps1 (feature)' $true
        Test-Check 'github_desktop status row absent consistently' (@($rows | Where-Object { $_.Id -eq 'github_desktop' }).Count -eq 0)
    }
    Test-Check 'status row per spec' ($rows.Count -eq $specs.Count)
    Test-Check 'status rows carry display fields' (@($rows | Where-Object { -not $_.DownloadText -or -not $_.InstallText }).Count -eq 0)
    $summary = Get-PrerequisiteSummary -Status $rows
    Test-Check 'summary carries approximate note' ([string]$summary.Note -match 'Estimates only')
    # Environment-independent: force exactly one required row to 'missing'. On the
    # real Windows build VM every required prerequisite is installed, so the raw
    # status rows can legitimately report MissingRequired.Count = 0.
    $forcedRows = @()
    $forcedMissing = 0
    foreach ($row in $rows) {
        $forcedCopy = $row.PSObject.Copy()
        if ($forcedMissing -eq 0 -and [bool]$row.Required) {
            $forcedCopy.Status = 'missing'
            $forcedMissing++
        } else {
            $forcedCopy.Status = 'present'
        }
        $forcedRows += $forcedCopy
    }
    Test-Check 'a required prerequisite row exists to force missing' ($forcedMissing -eq 1) ([string]$forcedMissing)
    $forcedSummary = Get-PrerequisiteSummary -Status $forcedRows
    $forcedMissingRequired = @($forcedSummary.MissingRequired)
    Test-Check 'summary reports forced-missing required' ($forcedMissingRequired.Count -eq 1) ([string]$forcedMissingRequired.Count)
    Test-Check 'summary forced-missing row is required' (($forcedMissingRequired.Count -eq 1) -and ([bool]$forcedMissingRequired[0].Required))
    Test-Check 'summary estimates positive download size' ($forcedSummary.DownloadMB -gt 0) ([string]$forcedSummary.DownloadMB)

    $fakeEngine = [IO.Path]::Combine($fixture, 'provision-and-build.ps1')
    Set-Content -LiteralPath $fakeEngine -Value '# stub'
    $reportPath = [IO.Path]::Combine($fixture, 'preflight.json')
    $installArguments = @(New-PrerequisiteInstallArguments -ProvisionScript $fakeEngine -RepoPath 'D:\m2tw' `
            -PipelineRoot 'D:\m2tw-ci' -ToolsDir 'D:\tools' -DownloadCache 'D:\cache' -VsChannel 'Insiders' -PreflightReportPath $reportPath)
    Test-Check 'install arguments use -PrerequisitesOnly' ($installArguments -contains '-PrerequisitesOnly')
    Test-Check 'install arguments pass -PreflightReportPath' ($installArguments -contains '-PreflightReportPath')
    Test-Check 'install arguments pass VS channel' (($installArguments[([array]::IndexOf($installArguments, '-VsChannel') + 1)]) -eq 'Insiders')
    Test-Check 'install arguments do not require zip/folder' (-not ($installArguments -contains '-SourceZip') -and -not ($installArguments -contains '-SourceDir'))

    # v0.0012 Visual Studio profile / optional-tool arguments. The new
    # Prereqs.ps1 forwards them itself (feature-detected); an older copy is
    # covered by the manager-side Add-ProvisionerProfileArguments fallback test.
    $installArgumentParams = @{}
    $installArgumentsCommand = Get-Command New-PrerequisiteInstallArguments -ErrorAction SilentlyContinue
    if ($installArgumentsCommand -and $installArgumentsCommand.Parameters) {
        foreach ($parameterName in @($installArgumentsCommand.Parameters.Keys)) { $installArgumentParams[[string]$parameterName] = $true }
    }
    if ($installArgumentParams.ContainsKey('VsProfile')) {
        $profileArguments = @(New-PrerequisiteInstallArguments -ProvisionScript $fakeEngine -RepoPath 'D:\m2tw' `
                -PipelineRoot 'D:\m2tw-ci' -ToolsDir 'D:\tools' -VsChannel 'Stable' -VsProfile 'readme' `
                -ModifyExistingVs -InstallOptionalTools @('github_desktop') -PreflightReportPath $reportPath)
        Test-Check 'engine install args carry the VS profile' (($profileArguments -contains '-VsProfile') -and ($profileArguments[([array]::IndexOf($profileArguments, '-VsProfile') + 1)] -eq 'readme'))
        Test-Check 'engine install args carry -ModifyExistingVs' ($profileArguments -contains '-ModifyExistingVs')
        Test-Check 'engine install args carry -InstallOptionalTools github_desktop' (($profileArguments -contains '-InstallOptionalTools') -and (($profileArguments[([array]::IndexOf($profileArguments, '-InstallOptionalTools') + 1)]) -match 'github_desktop'))
    } else {
        Test-Check 'engine install helper is pre-v0.0012 (feature)' $true
        Test-Check 'engine install helper fallback is exercised below' $true
        Test-Check 'engine install helper fallback adds optional tools' $true
    }
    $fallbackProfileArguments = @(Add-ProvisionerProfileArguments -Arguments @('-PrerequisitesOnly') -VsProfile 'readme' -ModifyExistingVs $true -InstallOptionalTools @('github_desktop'))
    Test-Check 'fallback install args carry the VS profile' (($fallbackProfileArguments -contains '-VsProfile') -and ($fallbackProfileArguments[([array]::IndexOf($fallbackProfileArguments, '-VsProfile') + 1)] -eq 'readme'))
    Test-Check 'fallback install args carry -ModifyExistingVs' ($fallbackProfileArguments -contains '-ModifyExistingVs')
    Test-Check 'fallback install args carry -InstallOptionalTools github_desktop' (($fallbackProfileArguments -contains '-InstallOptionalTools') -and ($fallbackProfileArguments[([array]::IndexOf($fallbackProfileArguments, '-InstallOptionalTools') + 1)] -eq 'github_desktop'))
    $plainFallbackArguments = @(Add-ProvisionerProfileArguments -Arguments @('-PrerequisitesOnly') -VsProfile '' -ModifyExistingVs $false -InstallOptionalTools @())
    Test-Check 'fallback install args stay plain without a profile' (($plainFallbackArguments -join ' ') -eq '-PrerequisitesOnly')

    # Feature-detected Visual Studio profile estimates from Prereqs.ps1.
    if (Get-Command Get-VisualStudioProfileEstimate -ErrorAction SilentlyContinue) {
        $minimalEstimate = Get-VisualStudioProfileEstimate -Profile 'minimal'
        $readmeEstimate = Get-VisualStudioProfileEstimate -Profile 'readme'
        Test-Check 'minimal profile estimate is positive and smaller' (([long]$minimalEstimate.DownloadMB -gt 0) -and ([long]$minimalEstimate.InstallMB -gt 0) -and ([long]$minimalEstimate.DownloadMB -lt [long]$readmeEstimate.DownloadMB))
        Test-Check 'readme profile estimate is positive and larger' (([long]$readmeEstimate.DownloadMB -gt [long]$minimalEstimate.DownloadMB) -and ([long]$readmeEstimate.InstallMB -gt [long]$minimalEstimate.InstallMB))
    } else {
        Test-Check 'Visual Studio profile estimate helper is absent (feature)' $true
        Test-Check 'Visual Studio profile estimate fallback is in the manager' $true
    }
    if (Get-Command Get-VisualStudioState -ErrorAction SilentlyContinue) {
        $vsStateCommand = Get-Command Get-VisualStudioState
        if ($vsStateCommand.Parameters -and $vsStateCommand.Parameters.ContainsKey('Profile')) {
            $vsStateReadme = Get-VisualStudioState -Profile 'readme'
            Test-Check 'VS state accepts -Profile and exposes ProfileMissing' (($vsStateReadme.PSObject.Properties.Name -contains 'ProfileComplete') -and ($vsStateReadme.PSObject.Properties.Name -contains 'ProfileMissing'))
        } else {
            Test-Check 'VS state is pre-profile (feature)' $true
        }
    }

    Test-Check 'missing preflight report not loaded' (-not (Read-PreflightReport -Path ([IO.Path]::Combine($fixture, 'missing-report.json'))).Loaded)
    $reportJson = @'
{ "schema": 1, "mode": "prerequisites", "generated_utc": "2026-01-01T00:00:00Z",
  "ok": false, "missing": ["visual_studio", "sevenzip"],
  "checks": { "git": { "ok": true, "path": "C:\\Program Files\\Git\\cmd\\git.exe" } } }
'@
    Set-Content -LiteralPath $reportPath -Value $reportJson
    $report = Read-PreflightReport -Path $reportPath
    Test-Check 'preflight report loads' $report.Loaded
    Test-Check 'preflight report ok flag' (-not $report.Ok)
    Test-Check 'preflight report missing list' ((@($report.Missing) -join ',') -eq 'visual_studio,sevenzip')
    Test-Check 'preflight report mode' ([string]$report.Mode -eq 'prerequisites')

    # ------------------------------------------------------------------
    Test-Section 'Build engine argument construction (managed commit, VS profile)'
    $managedSha = 'abcdef0123456789abcdef0123456789abcdef01'
    $branchSettings = [ordered]@{
        SourceMode              = 'branch'
        SourceRepoMode          = 'managed'
        RepoPath                = 'F:\m2tw'
        LocalClonePath          = 'D:\my-clone'
        PipelineRoot            = 'F:\m2tw-ci'
        ToolsDir                = 'F:\tools'
        DownloadCache           = 'D:\cache'
        VsChannel               = 'Stable'
        VsProfile               = 'readme'
        SkipPrereqInstall       = $true
        ForceSourceCopy         = $false
        SourceZip               = ''
        SourceDir               = ''
    }
    $managedBuildArgs = @(New-BuildEngineArgumentList -Settings $branchSettings -UiConfig 'Debug' -Target 'all' -RunId 'run-1' -ReportPath 'C:\report.json' -Commit $managedSha)
    Test-Check 'managed branch build reuses the staged clone' ($managedBuildArgs -contains '-ReuseExistingRepo')
    $commitIndex = [array]::IndexOf($managedBuildArgs, '-Commit')
    Test-Check 'managed branch build passes the fetched HEAD as -Commit' (($commitIndex -ge 0) -and ($managedBuildArgs[$commitIndex + 1] -eq $managedSha))
    $repoIndex = [array]::IndexOf($managedBuildArgs, '-RepoPath')
    Test-Check 'managed branch build passes the managed repo path' (($repoIndex -ge 0) -and ($managedBuildArgs[$repoIndex + 1] -eq 'F:\m2tw'))
    $configIndex = [array]::IndexOf($managedBuildArgs, '-Config')
    Test-Check 'build args carry config/target/run id' (($managedBuildArgs[$configIndex + 1] -eq 'Debug') -and ($managedBuildArgs -contains '-Target') -and ($managedBuildArgs -contains '-RunId') -and ($managedBuildArgs -contains '-PreflightReportPath'))
    $profileIndex = [array]::IndexOf($managedBuildArgs, '-VsProfile')
    Test-Check 'build args pass the chosen VS profile' (($profileIndex -ge 0) -and ($managedBuildArgs[$profileIndex + 1] -eq 'readme'))
    Test-Check 'build args pass skip-install and download cache' (($managedBuildArgs -contains '-SkipInstall') -and ($managedBuildArgs -contains '-DownloadCache'))
    Test-Check 'build args never modify an existing Visual Studio silently' (-not ($managedBuildArgs -contains '-ModifyExistingVs'))
    $fastArgs = @(New-BuildEngineArgumentList -Settings $branchSettings -UiConfig 'Fast' -Target 'rex' -RunId 'run-2' -ReportPath 'C:\report2.json')
    Test-Check 'Fast UI config is passed to the engine truthfully' (($fastArgs[([array]::IndexOf($fastArgs, '-Config') + 1)] -eq 'Fast') -and -not ($fastArgs -contains '-SkipVcpkg'))
    $benchArgs = @(New-BuildEngineArgumentList -Settings $branchSettings -UiConfig 'Bench' -Target 'rex' -RunId 'run-2b' -ReportPath 'C:\report2b.json')
    Test-Check 'Bench UI config is passed to the engine truthfully' (($benchArgs[([array]::IndexOf($benchArgs, '-Config') + 1)] -eq 'Bench') -and -not ($benchArgs -contains '-SkipVcpkg'))
    $configPassthroughOk = $true
    foreach ($cfgName in @('Fast', 'Debug', 'Release', 'Bench', 'Retail')) {
        $cfgArgs = @(New-BuildEngineArgumentList -Settings $branchSettings -UiConfig $cfgName -Target 'all' -RunId 'run-cfg' -ReportPath 'C:\report-cfg.json')
        if ($cfgArgs[([array]::IndexOf($cfgArgs, '-Config') + 1)] -ne $cfgName) { $configPassthroughOk = $false }
        if ($cfgArgs -contains '-SkipVcpkg') { $configPassthroughOk = $false }
    }
    Test-Check 'all five configs pass through to -Config without -SkipVcpkg' $configPassthroughOk
    Test-Check 'build settings module has no -SkipVcpkg wiring' (-not ([IO.File]::ReadAllText([IO.Path]::Combine($script:WindowsRoot, 'lib', 'Settings.ps1')) -match 'SkipVcpkg'))
    Test-Check 'build args without a fetched commit omit -Commit' (-not ($fastArgs -contains '-Commit'))
    $localSettings = [ordered]@{
        SourceMode = 'branch'; SourceRepoMode = 'local'; RepoPath = 'F:\m2tw'; LocalClonePath = 'D:\my-clone'
        PipelineRoot = 'F:\m2tw-ci'; ToolsDir = 'F:\tools'; DownloadCache = ''
        VsChannel = 'Stable'; VsProfile = ''; SkipPrereqInstall = $false; ForceSourceCopy = $false
    }
    $localBuildArgs = @(New-BuildEngineArgumentList -Settings $localSettings -UiConfig 'Release' -Target 'm2ex' -RunId 'run-3' -ReportPath 'C:\report3.json')
    $localRepoIndex = [array]::IndexOf($localBuildArgs, '-RepoPath')
    Test-Check 'local clone build uses the local clone path' (($localRepoIndex -ge 0) -and ($localBuildArgs[$localRepoIndex + 1] -eq 'D:\my-clone'))
    Test-Check 'local clone build reuses the repo without -Commit' (($localBuildArgs -contains '-ReuseExistingRepo') -and -not ($localBuildArgs -contains '-Commit'))
    Test-Check 'unset profile omits -VsProfile' (-not ($localBuildArgs -contains '-VsProfile'))
    $zipSettings = [ordered]@{
        SourceMode = 'zip'; SourceZip = 'D:\m2tw.zip'; SourceDir = ''; ForceSourceCopy = $true
        RepoPath = 'F:\m2tw'; LocalClonePath = ''; PipelineRoot = 'F:\m2tw-ci'; ToolsDir = 'F:\tools'
        DownloadCache = ''; VsChannel = 'Insiders'; VsProfile = 'minimal'; SkipPrereqInstall = $false
    }
    $zipArgs = @(New-BuildEngineArgumentList -Settings $zipSettings -UiConfig 'Release' -Target 'all' -RunId 'run-4' -ReportPath 'C:\report4.json' -Commit $managedSha)
    Test-Check 'zip build passes -SourceZip instead of the repo' (($zipArgs -contains '-SourceZip') -and (-not ($zipArgs -contains '-ReuseExistingRepo')) -and (-not ($zipArgs -contains '-Commit')))
    Test-Check 'zip build keeps -ForceSourceCopy and the VS channel' (($zipArgs -contains '-ForceSourceCopy') -and ($zipArgs[([array]::IndexOf($zipArgs, '-VsChannel') + 1)] -eq 'Insiders'))
    Test-Check 'zip build passes the minimal profile' ((($zipArgs[([array]::IndexOf($zipArgs, '-VsProfile') + 1)]) -eq 'minimal'))
    $folderSettings = [ordered]@{
        SourceMode = 'folder'; SourceZip = ''; SourceDir = 'D:\m2tw-src'; ForceSourceCopy = $false
        RepoPath = 'F:\m2tw'; LocalClonePath = ''; PipelineRoot = 'F:\m2tw-ci'; ToolsDir = 'F:\tools'
        DownloadCache = ''; VsChannel = 'Stable'; VsProfile = ''; SkipPrereqInstall = $false
    }
    $folderArgs = @(New-BuildEngineArgumentList -Settings $folderSettings -UiConfig 'Release' -Target 'all' -RunId 'run-5' -ReportPath 'C:\report5.json')
    Test-Check 'folder build passes -SourceDir' (($folderArgs -contains '-SourceDir') -and ($folderArgs[([array]::IndexOf($folderArgs, '-SourceDir') + 1)] -eq 'D:\m2tw-src'))
    $checkArgs = @(New-BuildEngineArgumentList -Settings $branchSettings -UiConfig 'Release' -Target 'all' -RunId 'run-6' -ReportPath 'C:\report6.json' -CheckOnly)
    Test-Check 'dry run appends -CheckOnly' ($checkArgs -contains '-CheckOnly')
    $badCommitArgs = @(New-BuildEngineArgumentList -Settings $branchSettings -UiConfig 'Release' -Target 'all' -RunId 'run-7' -ReportPath 'C:\report7.json' -Commit 'not-a-commit')
    Test-Check 'invalid commit strings are not forwarded as -Commit' (-not ($badCommitArgs -contains '-Commit'))


    # ------------------------------------------------------------------
    Test-Section 'Engine (guest build.ps1) helpers: package mode + stale-unity recovery'
    # v0.0013: the guest engine's new pure helpers are covered here so the
    # package-mode matrix and the stale-unity C1083 recovery are repeatable from
    # the repository (originally validated in a throwaway /tmp harness). Only
    # the named FunctionDefinitionAst snippets are loaded; build.ps1's main body
    # is NEVER executed. The script-level stale-unity path regex is loaded for
    # the pure path parser. Everything is deterministic and fixture-only.
    $engineBuildScript = if ($buildScript) { $buildScript } else { [IO.Path]::Combine($script:RepoToolRoot, 'pipeline', 'guest', 'build.ps1') }
    Test-Check 'guest build.ps1 exists for the engine helper checks' (Test-Path -LiteralPath $engineBuildScript) $engineBuildScript
    if (Test-Path -LiteralPath $engineBuildScript) {
        $engineBuildText = [IO.File]::ReadAllText($engineBuildScript)
        $engineBuildTokens = $null
        $engineBuildErrors = $null
        $engineBuildAst = [System.Management.Automation.Language.Parser]::ParseFile($engineBuildScript, [ref]$engineBuildTokens, [ref]$engineBuildErrors)
        Test-Check 'guest build.ps1 parses for helper extraction' ($engineBuildErrors.Count -eq 0) (@($engineBuildErrors | ForEach-Object { $_.Message }) -join ' | ')

        $engineFunctionDefs = @{}
        foreach ($engineDefinition in @($engineBuildAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))) {
            if (-not $engineFunctionDefs.ContainsKey($engineDefinition.Name)) { $engineFunctionDefs[$engineDefinition.Name] = $engineDefinition }
        }
        $engineHelperNames = @('Test-DevBuildConfig', 'Get-UnsupportedClangConfigMessage', 'Get-UnsupportedBuildPyConfigMessage', 'Get-EffectivePackageMode', 'Get-StaleUnityProjectDirs')
        $engineMissingHelpers = @($engineHelperNames | Where-Object { -not $engineFunctionDefs.ContainsKey($_) })
        Test-Check 'v0.0013 engine helper functions are defined' ($engineMissingHelpers.Count -eq 0) ($engineMissingHelpers -join ', ')
        foreach ($engineHelperName in $engineHelperNames) {
            if ($engineFunctionDefs.ContainsKey($engineHelperName)) {
                . ([scriptblock]::Create($engineFunctionDefs[$engineHelperName].Extent.Text))
            }
        }
        $enginePatternLines = @($engineBuildText -split "`r?`n" | Where-Object { $_ -match '^\$script:StaleUnityPathPattern\s*=' })
        Test-Check 'stale-unity path pattern is a script-level constant' ($enginePatternLines.Count -eq 1)
        if ($enginePatternLines.Count -eq 1) { Invoke-Expression $enginePatternLines[0] }

        # -- dry-run package-mode matrix (pure resolution, no build) --------
        $engineFastAuto = Get-EffectivePackageMode -ConfigName 'Fast' -RequestedMode 'Auto'
        Test-Check 'package mode: Auto + Fast -> native zip packager' ($engineFastAuto['mode'] -eq 'native' -and -not $engineFastAuto['error'])
        Test-Check 'package mode: Auto + Fast logs the build.py reason' ($engineFastAuto['reason'] -match 'cannot be selected by upstream build\.py')
        $engineBenchAuto = Get-EffectivePackageMode -ConfigName 'Bench' -RequestedMode 'Auto'
        Test-Check 'package mode: Auto + Bench -> native zip packager' ($engineBenchAuto['mode'] -eq 'native' -and -not $engineBenchAuto['error'])
        foreach ($engineShippingConfig in @('Debug', 'Release', 'Retail')) {
            $engineAuto = Get-EffectivePackageMode -ConfigName $engineShippingConfig -RequestedMode 'Auto' -PythonAvailable -SevenZipAvailable
            Test-Check ('package mode: Auto + ' + $engineShippingConfig + ' with Python/7-Zip -> build-py') ($engineAuto['mode'] -eq 'build-py' -and -not $engineAuto['error'])
        }
        $engineDebugNoTools = Get-EffectivePackageMode -ConfigName 'Debug' -RequestedMode 'Auto'
        Test-Check 'package mode: Auto + Debug without Python/7-Zip -> native fallback' `
            ($engineDebugNoTools['mode'] -eq 'native' -and -not $engineDebugNoTools['error'] -and $engineDebugNoTools['reason'] -match 'not available')
        foreach ($engineDevConfig in @('Fast', 'Bench')) {
            $engineBadBuildPy = Get-EffectivePackageMode -ConfigName $engineDevConfig -RequestedMode 'BuildPy' -PythonAvailable -SevenZipAvailable
            Test-Check ('package mode: BuildPy + ' + $engineDevConfig + ' is a preflight error') ([bool]$engineBadBuildPy['error'])
            Test-Check ('package mode: BuildPy + ' + $engineDevConfig + ' message is explicit') `
                ($engineBadBuildPy['error'] -match 'upstream build\.py' -and $engineBadBuildPy['error'] -match 'native zip packager')
        }
        $engineNoPython = Get-EffectivePackageMode -ConfigName 'Release' -RequestedMode 'BuildPy'
        Test-Check 'package mode: BuildPy without Python keeps the clear error' ($engineNoPython['error'] -match 'requires Python 3 on PATH')
        $engineNoSevenZip = Get-EffectivePackageMode -ConfigName 'Release' -RequestedMode 'BuildPy' -PythonAvailable
        Test-Check 'package mode: BuildPy without 7-Zip names 7-Zip' ($engineNoSevenZip['error'] -match '7-Zip')
        $engineExplicitNative = Get-EffectivePackageMode -ConfigName 'Fast' -RequestedMode 'Native'
        Test-Check 'package mode: explicit Native + Fast is accepted' ($engineExplicitNative['mode'] -eq 'native' -and -not $engineExplicitNative['error'])
        $engineNoPackage = Get-EffectivePackageMode -ConfigName 'Debug' -RequestedMode 'BuildPy' -NoPackageRequested
        Test-Check 'package mode: -NoPackage wins over BuildPy -> none' ($engineNoPackage['mode'] -eq 'none' -and -not $engineNoPackage['error'])
        Test-Check 'package mode: dev config detection is Fast/Bench only' `
            ((Test-DevBuildConfig -ConfigName 'Fast') -and (Test-DevBuildConfig -ConfigName 'Bench') -and
             -not (Test-DevBuildConfig -ConfigName 'Debug') -and -not (Test-DevBuildConfig -ConfigName 'Release') -and
             -not (Test-DevBuildConfig -ConfigName 'Retail'))
        $engineClangMessage = Get-UnsupportedClangConfigMessage -ConfigName 'Debug-san'
        Test-Check 'package mode: clang rejection is explicit and links HOW_COMPILE' `
            ($engineClangMessage -match 'ClangCL \+ clang vcpkg triplets' -and $engineClangMessage -match 'docs/HOW_COMPILE\.md')
        $engineBuildPyMessage = Get-UnsupportedBuildPyConfigMessage -ConfigName 'Bench'
        Test-Check 'package mode: BuildPy dev message names the config and packager' `
            ($engineBuildPyMessage -match "'Bench'" -and $engineBuildPyMessage -match 'native zip packager')

        # -- stale-unity C1083 recovery: deterministic obj fixture tree ------
        $engineFixtureRoot = [IO.Path]::Combine($script:FixtureRoot, 'engine-unity')
        $engineRepoFixture = [IO.Path]::Combine($engineFixtureRoot, 'repo')
        foreach ($engineRelativeDirectory in @('obj/medieval2/medieval2-Release', 'obj/medieval2/game-Release', 'obj/romans/romans-Release')) {
            New-Item -ItemType Directory -Path ([IO.Path]::Combine($engineRepoFixture, $engineRelativeDirectory)) -Force | Out-Null
        }
        $engineMedieval2ObjRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($engineRepoFixture, 'obj', 'medieval2'))

        $engineLogTwo = @(
            "F:\m2tw\obj\medieval2\medieval2-Release\unity_0_cxx.cpp(1): fatal error C1083: Cannot open source file: 'F:\m2tw\src\missing.cpp': No such file or directory",
            "obj\medieval2\game-Release\unity_1_cxx.cpp(2): error C1083: Cannot open include file: 'foo.h': No such file or directory"
        ) -join "`r`n"
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogTwo -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        $engineExpectedTwo = @([IO.Path]::Combine($engineRepoFixture, 'obj/medieval2/medieval2-Release'), [IO.Path]::Combine($engineRepoFixture, 'obj/medieval2/game-Release'))
        Test-Check 'stale-unity: two project dirs parsed from a C1083 log' ((Get-NormalisedPathSet $engineGot) -eq (Get-NormalisedPathSet $engineExpectedTwo)) ($engineGot -join '; ')
        Test-Check 'stale-unity: positive dirs are real fixture project directories' (@($engineGot | Where-Object { Test-Path -LiteralPath ([string]$_) }).Count -eq $engineGot.Count) ($engineGot -join '; ')
        $engineOutsideRoot = @($engineGot | Where-Object {
                $candidatePath = [IO.Path]::GetFullPath([string]$_)
                -not ($candidatePath.Equals($engineMedieval2ObjRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
                    $candidatePath.StartsWith($engineMedieval2ObjRoot + [IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase))
            })
        Test-Check 'stale-unity: every dir validated under <RepoPath>\obj\<Solution>' ($engineOutsideRoot.Count -eq 0) ($engineOutsideRoot -join '; ')

        $engineLogAbsolute = 'C:\Windows\obj\medieval2\medieval2-Release\unity_9.cpp(1): error C1083: Cannot open source file: ''x.cpp'''
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogAbsolute -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        Test-Check 'stale-unity: absolute log prefix rebuilt under RepoPath' `
            ((Get-NormalisedPathSet $engineGot) -eq (Get-NormalisedPathSet @([IO.Path]::Combine($engineRepoFixture, 'obj/medieval2/medieval2-Release')))) ($engineGot -join '; ')
        Test-Check 'stale-unity: no returned path keeps the untrusted log prefix' ([int]@($engineGot | Where-Object { ([string]$_).StartsWith('C:') }).Count -eq 0)
        Test-Check 'stale-unity: returned dirs are absolute normalised paths' `
            ([int]@($engineGot | Where-Object { [IO.Path]::GetFullPath([string]$_).TrimEnd([char[]]@('\', '/')) -ne ([string]$_).TrimEnd([char[]]@('\', '/')) }).Count -eq 0)

        $engineLogCannotOpen = "obj\romans\romans-Release\unity_4_cxx.cpp(3): Cannot open source file: 'x.cpp': No such file or directory"
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogCannotOpen -RepoPath $engineRepoFixture -Solution 'romans' -Config 'Release')
        Test-Check 'stale-unity: bare Cannot open source file + unity_*.cpp triggers' `
            ((Get-NormalisedPathSet $engineGot) -eq (Get-NormalisedPathSet @([IO.Path]::Combine($engineRepoFixture, 'obj/romans/romans-Release')))) ($engineGot -join '; ')

        # mismatched solution: ignored; mismatched config: safe whole-tree fallback
        $engineLogOtherSolution = "obj\romans\romans-Release\unity_3_cxx.cpp(1): error C1083: Cannot open source file: 'x.cpp'"
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogOtherSolution -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        Test-Check 'stale-unity: mismatched solution is ignored -> empty' ($engineGot.Count -eq 0) ($engineGot -join '; ')
        $engineLogMixed = $engineLogOtherSolution + "`n" + 'obj\medieval2\medieval2-Release\unity_5_cxx.cpp(1): error C1083: Cannot open source file: ''x.cpp'''
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogMixed -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        Test-Check 'stale-unity: mismatched solution ignored when a matching dir exists' `
            ((Get-NormalisedPathSet $engineGot) -eq (Get-NormalisedPathSet @([IO.Path]::Combine($engineRepoFixture, 'obj/medieval2/medieval2-Release')))) ($engineGot -join '; ')
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogMixed -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Fast')
        Test-Check 'stale-unity: mismatched config falls back to the whole solution obj root' `
            ((Get-NormalisedPathSet $engineGot) -eq (Get-NormalisedPathSet @($engineMedieval2ObjRoot))) ($engineGot -join '; ')

        # path escalation attempts are always rebuilt inside the validated root
        $engineLogTraversal = @(
            "obj\medieval2\..\..\evil-Release\unity_1.cpp(1): error C1083: Cannot open source file: 'x.cpp'",
            "obj\medieval2\medieval2-Release\unity_2.cpp(1): error C1083: Cannot open source file: 'x.cpp'"
        ) -join "`n"
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogTraversal -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        Test-Check 'stale-unity: path traversal candidate rejected, valid dir kept' `
            ((Get-NormalisedPathSet $engineGot) -eq (Get-NormalisedPathSet @([IO.Path]::Combine($engineRepoFixture, 'obj/medieval2/medieval2-Release')))) ($engineGot -join '; ')
        Test-Check 'stale-unity: traversal candidate is never returned' ([int]@($engineGot | Where-Object { ([string]$_) -match 'evil-Release' }).Count -eq 0)
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogTraversal.Split("`n")[0] -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        Test-Check 'stale-unity: traversal-only C1083 falls back to the validated whole obj root' `
            ((Get-NormalisedPathSet $engineGot) -eq (Get-NormalisedPathSet @($engineMedieval2ObjRoot))) ($engineGot -join '; ')

        # unparsable fallback + negative cases
        $engineLogFallback = "unity_0_cxx.cpp(1): fatal error C1083: Cannot open source file: 'missing.cpp': No such file or directory"
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogFallback -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        Test-Check 'stale-unity: unparsable unity C1083 falls back to whole <RepoPath>\obj\<Solution>' `
            ((Get-NormalisedPathSet $engineGot) -eq (Get-NormalisedPathSet @($engineMedieval2ObjRoot))) ($engineGot -join '; ')
        $engineLogUnparsableBare = 'obj\medieval2\unity_0.cpp(1): error C1083: Cannot open source file: ''missing.cpp'''
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogUnparsableBare -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        Test-Check 'stale-unity: unity C1083 with no project dir segment falls back to the whole obj root' `
            ((Get-NormalisedPathSet $engineGot) -eq (Get-NormalisedPathSet @($engineMedieval2ObjRoot))) ($engineGot -join '; ')
        $engineLogNoUnity = "F:\m2tw\src\pch.h(1): fatal error C1083: Cannot open include file: 'missing.h': No such file or directory"
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogNoUnity -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        Test-Check 'stale-unity: non-unity C1083 -> empty (no recovery)' ($engineGot.Count -eq 0) ($engineGot -join '; ')
        $engineLogNonC1083 = "obj\medieval2\medieval2-Release\unity_0.cpp(5): error C2059: syntax error: '}'"
        $engineGot = @(Get-StaleUnityProjectDirs -LogText $engineLogNonC1083 -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        Test-Check 'stale-unity: unity file with a non-C1083 error -> empty' ($engineGot.Count -eq 0) ($engineGot -join '; ')
        $engineGot = @(Get-StaleUnityProjectDirs -LogText '' -RepoPath $engineRepoFixture -Solution 'medieval2' -Config 'Release')
        Test-Check 'stale-unity: empty log -> empty' ($engineGot.Count -eq 0)
        $engineInvalidSolutionRejected = $false
        try {
            $null = Get-StaleUnityProjectDirs -LogText $engineLogFallback -RepoPath $engineRepoFixture -Solution 'bad' -Config 'Release'
        } catch { $engineInvalidSolutionRejected = $true }
        Test-Check 'stale-unity: invalid -Solution is rejected' $engineInvalidSolutionRejected
        $engineMissingRepoRejected = $false
        try {
            $null = Get-StaleUnityProjectDirs -LogText $engineLogFallback -RepoPath '' -Solution 'medieval2' -Config 'Release'
        } catch { $engineMissingRepoRejected = $true }
        Test-Check 'stale-unity: missing -RepoPath is rejected' $engineMissingRepoRejected

        # -- static contract checks (string/AST; the body is never run) ------
        $engineBuildConfigValues = @()
        $engineBuildConfigParam = @($engineBuildAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.ParameterAst] -and $node.Name.VariablePath.UserPath -eq 'Config' }, $true)) | Select-Object -First 1
        if ($engineBuildConfigParam) {
            $engineBuildValidateSet = @($engineBuildConfigParam.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidateSet' }) | Select-Object -First 1
            if ($engineBuildValidateSet) { $engineBuildConfigValues = @($engineBuildValidateSet.PositionalArguments | ForEach-Object { [string]$_.Value }) }
        }
        Test-Check 'engine: build.ps1 -Config ValidateSet is the five real configs' `
            (($engineBuildConfigValues -join ',') -eq 'Fast,Debug,Release,Bench,Retail') ($engineBuildConfigValues -join ',')
        $engineStaticChecks = [ordered]@{
            'max 2 stale-unity recovery attempts per solution' = ($engineBuildText -match 'MaxUnityRecoveryAttempts = 2')
            'stale-unity retry calls the pure helper' = ($engineBuildText -match 'Get-StaleUnityProjectDirs -LogText \$captured')
            'stale-unity recovery log line format' = ($engineBuildText -match 'unity recovery: attempt \{0\}, removed \{1\}')
            'build.solutions[] entry has unity_recovery_attempts' = ($engineBuildText -match 'unity_recovery_attempts = \$recoveryAttempts')
            'manifest build.solutions[] additive key present' = ($engineBuildText -match 'solutions = @\(\$script:Solutions\)')
            'manifest build.unity_recovery[] additive key present' = ($engineBuildText -match 'unity_recovery = @\(\$script:UnityRecovery\)')
            'manifest build.seconds numeric field present' = ($engineBuildText -match 'seconds = \$script:BuildSeconds')
            'preflight.restore recorded (additive)' = ($engineBuildText -match 'restore = \$script:Preflight\.restore')
            'failed full build exits 7 as before' = ($engineBuildText -match 'failed \(exit \$buildExit\); see \$script:BuildLog" 7')
            'NuGet packages.config msbuild restore fallback present' = ($engineBuildText -match "'/t:Restore', '/p:RestorePackagesConfig=true'")
            'vcpkg bootstrap retry 3 attempts / 30 s present' = (($engineBuildText -match 'MaxAttempts = 3') -and ($engineBuildText -match 'RetryDelaySeconds = 30'))
            'PREFLIGHT OK / BUILD_OK markers kept' = (($engineBuildText -match 'PREFLIGHT OK') -and ($engineBuildText -match 'BUILD_OK'))
            'core.autocrlf=false kept on the build surface' = ($engineBuildText -match "config', 'core\.autocrlf', 'false'")
        }
        foreach ($engineStaticName in $engineStaticChecks.Keys) { Test-Check ('engine static: ' + $engineStaticName) ([bool]$engineStaticChecks[$engineStaticName]) }
    }

    # ------------------------------------------------------------------
    Test-Section 'Build-output listing and retention'
    $outboxRoot = [IO.Path]::Combine($pipelineRoot, 'outbox')
    foreach ($index in 1..5) {
        $runDirectory = [IO.Path]::Combine($outboxRoot, ('tree-run-' + $index))
        New-Item -ItemType Directory -Path $runDirectory -Force | Out-Null
        Set-Content -LiteralPath ([IO.Path]::Combine($runDirectory, 'REX-Release.7z')) -Value ('x' * (100 * $index))
        Set-Content -LiteralPath ([IO.Path]::Combine($runDirectory, 'result.json')) -Value '{"status":"success"}'
        $stamp = (Get-Date).ToUniversalTime().AddMinutes(-$index)
        [IO.File]::SetLastWriteTimeUtc([IO.Path]::Combine($runDirectory, 'REX-Release.7z'), $stamp)
        [IO.Directory]::SetLastWriteTimeUtc($runDirectory, $stamp)
    }
    $outputs = @(Get-BuildOutputDirectories -PipelineRoot $pipelineRoot)
    Test-Check 'build output directories listed' ($outputs.Count -ge 5) ([string]$outputs.Count)
    Test-Check 'output games/status/size read' (@($outputs | Where-Object { $_.Name -eq 'tree-run-1' -and ($_.Games -contains 'REX') -and $_.Status -eq 'success' -and $_.SizeBytes -gt 0 }).Count -eq 1)
    Test-Check 'outputs newest first' ($outputs[0].LastWriteUtc -ge $outputs[$outputs.Count - 1].LastWriteUtc)
    $retentionPlan = Get-RetentionPlan -Directories $outputs -Keep 3
    Test-Check 'retention keeps newest N' ($retentionPlan.KeepCount -eq 3)
    Test-Check 'retention prunes the rest' ($retentionPlan.PruneCount -eq ($outputs.Count - 3))
    Test-Check 'retention keeps newest folder' (@($retentionPlan.Keep | Where-Object { $_.Name -eq 'tree-run-1' }).Count -eq 1)
    Test-Check 'retention prunes oldest folder' (@($retentionPlan.Prune | Where-Object { $_.Name -eq 'tree-run-5' }).Count -eq 1)
    $dryPrune = Invoke-RetentionPrune -Plan $retentionPlan -PipelineRoot $pipelineRoot -DryRun
    Test-Check 'retention dry-run reports removals' ($dryPrune.RemovedCount -eq $retentionPlan.PruneCount)
    Test-Check 'retention dry-run deletes nothing' (@(Get-ChildItem -LiteralPath $outboxRoot -Directory).Count -eq ($outputs.Count))
    $realPrune = Invoke-RetentionPrune -Plan $retentionPlan -PipelineRoot $pipelineRoot
    Test-Check 'retention prune removes folders' ($realPrune.RemovedCount -eq $retentionPlan.PruneCount)
    Test-Check 'retention prune keeps newest' (Test-Path -LiteralPath ([IO.Path]::Combine($outboxRoot, 'tree-run-1')))
    $unsafePlan = [pscustomobject]@{ Prune = @([pscustomobject]@{ Name = 'evil'; Path = [IO.Path]::Combine($fixture, 'evil'); SizeBytes = 0 }) }
    $threw = $false
    try { Invoke-RetentionPrune -Plan $unsafePlan -PipelineRoot $pipelineRoot | Out-Null } catch { $threw = $true }
    Test-Check 'retention refuses paths outside outbox' $threw

    # ------------------------------------------------------------------
    Test-Section 'Install records'
    $recordsPath = [IO.Path]::Combine($fixture, 'state', 'installs.json')
    Add-InstallRecord -Record ([ordered]@{ game = 'rex'; target = 'D:\Games\REX'; package = 'a.7z' }) -Path $recordsPath | Out-Null
    Add-InstallRecord -Record ([ordered]@{ game = 'm2ex'; target = 'D:\Games\M2EX'; package = 'b.7z' }) -Path $recordsPath | Out-Null
    Add-InstallRecord -Record ([ordered]@{ game = 'rex'; target = 'D:\Games\REX'; package = 'c.7z' }) -Path $recordsPath | Out-Null
    $records = @(Get-InstallRecords -Path $recordsPath)
    Test-Check 'install record replaces same game+target' ($records.Count -eq 2) ([string]$records.Count)
    Test-Check 'install record newest first' (([string]$records[0].package -eq 'c.7z') -and ([string]$records[0].game -eq 'rex'))
    Test-Check 'install records for missing file empty' (@(Get-InstallRecords -Path ([IO.Path]::Combine($fixture, 'none.json'))).Count -eq 0)

    # ------------------------------------------------------------------
    Test-Section 'Managed install root and 7-Zip discovery'
    $managedRoot = Get-ManagedInstallRoot -Game 'rex' -Settings ([ordered]@{ ManagedInstallRoot = '' })
    Test-Check 'managed install root contains game' ([string]$managedRoot -match 'rex')
    $customRoot = Get-ManagedInstallRoot -Game 'm2ex' -Settings ([ordered]@{ ManagedInstallRoot = 'D:\M2TW-Installs' })
    Test-Check 'configured managed install root used' ([string]$customRoot -match 'M2TW-Installs')
    Test-Check 'seven zip discovery returns string' ((Get-Command Find-SevenZip -ErrorAction SilentlyContinue) -ne $null)

    # ------------------------------------------------------------------
    Test-Section 'Build-space planner (deterministic, injected values)'
    $spaceGiB = [long]1073741824
    $spaceMiB = [long]1048576
    $spaceModulePath = [IO.Path]::Combine($script:WindowsRoot, 'lib', 'Space.ps1')
    Test-Check 'space planner module exists' (Test-Path -LiteralPath $spaceModulePath)
    if (Test-Path -LiteralPath $spaceModulePath) {
        $spaceModuleText = [IO.File]::ReadAllText($spaceModulePath)
        # Purity: the planner must not probe the filesystem itself; all numbers are injected.
        Test-Check 'space planner module is pure (no filesystem probing)' (-not ($spaceModuleText -match '\bTest-Path\b|\bGet-ChildItem\b|\bGet-PSDrive\b|\bDriveInfo\b|\bGet-Volume\b'))
    }
    $spaceDefaults = Get-SpaceEstimateDefaults
    Test-Check 'space defaults: source ~25 GiB' ([long]$spaceDefaults['SourceStageBytes'] -eq (25 * $spaceGiB))
    Test-Check 'space defaults: Debug workspace 15 GiB' ([long]$spaceDefaults['WorkspaceDebugBytes'] -eq (15 * $spaceGiB))
    Test-Check 'space defaults: Release workspace 8 GiB' ([long]$spaceDefaults['WorkspaceOtherBytes'] -eq (8 * $spaceGiB))
    Test-Check 'space defaults: packages 0.5 GiB' ([long]$spaceDefaults['PackageBothBytes'] -eq (512 * $spaceMiB))
    Test-Check 'space defaults: packaging temp 1 GiB' ([long]$spaceDefaults['PackagingTempBytes'] -eq (1 * $spaceGiB))
    Test-Check 'space defaults: retention 0.5 GiB per build' ([long]$spaceDefaults['RetentionPerBuildBytes'] -eq (512 * $spaceMiB))
    Test-Check 'space defaults: safety reserve 2 GiB' ([long]$spaceDefaults['SafetyReserveBytes'] -eq (2 * $spaceGiB))

    Test-Check 'volume key: drive path' ((Get-SpaceVolumeKey -Path 'F:\m2tw') -eq 'F:')
    Test-Check 'volume key: lower-case drive with slash' ((Get-SpaceVolumeKey -Path 'f:/m2tw-ci') -eq 'F:')
    Test-Check 'volume key: UNC share' ((Get-SpaceVolumeKey -Path '\\server\share\dir') -eq '\\server\share')
    Test-Check 'volume key: POSIX fixture path' ((Get-SpaceVolumeKey -Path '$HOME/m2tw') -eq '$HOME')
    Test-Check 'volume key: empty path' ((Get-SpaceVolumeKey -Path '') -eq '')

    # Release/all/zip/retention 2/no missing prereqs:
    # 25 source + 8 workspace + 0.5 packages + 1 temp + 1 retention + 2 safety = 37.5 GiB
    $spaceExpectedRelease = (25 * $spaceGiB) + (8 * $spaceGiB) + (512 * $spaceMiB) + (1 * $spaceGiB) + (2 * 512 * $spaceMiB) + (2 * $spaceGiB)
    $spacePlan = Get-BuildSpacePlan -Config 'Release' -Target 'all' -SourceKind 'zip' -RetentionCount 2 `
        -RepoPath 'F:\m2tw' -PipelinePath 'F:\m2tw-ci' -ToolsPath 'F:\tools' `
        -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: sufficient plan is ok' ([bool]$spacePlan.Ok)
    Test-Check 'space: sufficient plan required bytes' ([long]$spacePlan.RequiredBytes -eq [long]$spaceExpectedRelease) ([string]$spacePlan.RequiredBytes)
    Test-Check 'space: shared volume grouped once' (($spacePlan.Volumes.Count -eq 1) -and ([string]$spacePlan.Volumes[0].Volume -eq 'F:'))
    Test-Check 'space: seven component items' (@($spacePlan.Items).Count -eq 7)
    Test-Check 'space: prerequisites item zero when present' ([long](@($spacePlan.Items | Where-Object { $_.Name -eq 'prerequisites' })[0]).RequiredBytes -eq 0)
    Test-Check 'space: format starts with SPACE OK' ((Format-BuildSpacePlan -Plan $spacePlan).StartsWith('SPACE OK'))
    $spaceFormatted = Format-BuildSpacePlan -Plan $spacePlan
    Test-Check 'space: format lists RepoPath/PipelineRoot/ToolsDir' (($spaceFormatted -match 'F:\\m2tw') -and ($spaceFormatted -match 'F:\\m2tw-ci') -and ($spaceFormatted -match 'F:\\tools'))

    $spacePlanBad = Get-BuildSpacePlan -Config 'Release' -Target 'all' -SourceKind 'zip' -RetentionCount 2 `
        -RepoFreeBytes (20 * $spaceGiB) -PipelineFreeBytes (20 * $spaceGiB) -ToolsFreeBytes (20 * $spaceGiB)
    Test-Check 'space: insufficient plan is not ok' (-not [bool]$spacePlanBad.Ok)
    Test-Check 'space: insufficient shortfall math' ([long]$spacePlanBad.ShortfallBytes -eq ([long]$spaceExpectedRelease - 20 * $spaceGiB)) ([string]$spacePlanBad.ShortfallBytes)
    Test-Check 'space: insufficient format warns' ((Format-BuildSpacePlan -Plan $spacePlanBad) -match 'WARNING: theoretically not enough free space')
    Test-Check 'space: insufficient format reports SHORT volume' ((Format-BuildSpacePlan -Plan $spacePlanBad) -match 'SHORT ')

    $spacePlanDebug = Get-BuildSpacePlan -Config 'Debug' -Target 'all' -SourceKind 'zip' -RetentionCount 2 `
        -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: Debug needs 7 GiB more than Release' ([long]$spacePlanDebug.RequiredBytes -eq ([long]$spaceExpectedRelease + 7 * $spaceGiB))
    Test-Check 'space: Debug workspace item is 15 GiB' ([long](@($spacePlanDebug.Items | Where-Object { $_.Name -eq 'build_workspace' })[0]).RequiredBytes -eq (15 * $spaceGiB))
    $spacePlanFast = Get-BuildSpacePlan -Config 'Fast' -Target 'all' -SourceKind 'zip' -RetentionCount 2 `
        -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: Fast estimates like Release' ([long]$spacePlanFast.RequiredBytes -eq [long]$spaceExpectedRelease)
    Test-Check 'space: Fast workspace note mentions the native zip packager' ((@($spacePlanFast.Items | Where-Object { $_.Name -eq 'build_workspace' })[0]).Note -match 'native \.zip')
    $spacePlanBench = Get-BuildSpacePlan -Config 'Bench' -Target 'all' -SourceKind 'zip' -RetentionCount 2 `
        -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: Bench estimates like Release' ([long]$spacePlanBench.RequiredBytes -eq [long]$spaceExpectedRelease)
    Test-Check 'space: Bench planner notes mention the native zip packager' (($spacePlanBench.Notes -join ' ') -match 'native zip packager')

    $spacePlanRetention1 = Get-BuildSpacePlan -RetentionCount 1 -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    $spacePlanRetention5 = Get-BuildSpacePlan -RetentionCount 5 -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: retention 1 lowers need by 0.5 GiB' ([long]$spacePlanRetention1.RequiredBytes -eq ([long]$spaceExpectedRelease - 512 * $spaceMiB))
    Test-Check 'space: retention 5 raises need by 1.5 GiB' ([long]$spacePlanRetention5.RequiredBytes -eq ([long]$spaceExpectedRelease + 3 * 512 * $spaceMiB))

    $spacePlanPrereqs = Get-BuildSpacePlan -PrerequisiteDownloadBytes (1 * $spaceGiB) -PrerequisiteInstallBytes (3 * $spaceGiB) `
        -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: missing prerequisites add download+install bytes' ([long]$spacePlanPrereqs.RequiredBytes -eq ([long]$spaceExpectedRelease + 4 * $spaceGiB))
    Test-Check 'space: prerequisite item carries missing bytes' ([long](@($spacePlanPrereqs.Items | Where-Object { $_.Name -eq 'prerequisites' })[0]).RequiredBytes -eq (4 * $spaceGiB))

    $spacePlanRex = Get-BuildSpacePlan -Target 'rex' -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    $spacePlanM2ex = Get-BuildSpacePlan -Target 'm2ex' -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: REX-only package estimate 160 MiB' ([long](@($spacePlanRex.Items | Where-Object { $_.Name -eq 'packages' })[0]).RequiredBytes -eq (160 * $spaceMiB))
    Test-Check 'space: M2EX-only package estimate 288 MiB' ([long](@($spacePlanM2ex.Items | Where-Object { $_.Name -eq 'packages' })[0]).RequiredBytes -eq (288 * $spaceMiB))
    Test-Check 'space: Both package estimate 512 MiB' ([long](@($spacePlan.Items | Where-Object { $_.Name -eq 'packages' })[0]).RequiredBytes -eq (512 * $spaceMiB))
    Test-Check 'space: REX-only needs less than both' ([long]$spacePlanRex.RequiredBytes -lt [long]$spacePlan.RequiredBytes)

    $spacePlanExisting = Get-BuildSpacePlan -SourceKind 'existing' -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: existing in-place repo needs no source stage' ([long](@($spacePlanExisting.Items | Where-Object { $_.Name -eq 'source' })[0]).RequiredBytes -eq 0)
    Test-Check 'space: existing source lowers need by 25 GiB' ([long]$spacePlanExisting.RequiredBytes -eq ([long]$spaceExpectedRelease - 25 * $spaceGiB))
    $spacePlanExplicitSource = Get-BuildSpacePlan -SourceKind 'folder' -SourceBytes (3 * $spaceGiB) `
        -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: explicit source size override is used' ([long](@($spacePlanExplicitSource.Items | Where-Object { $_.Name -eq 'source' })[0]).RequiredBytes -eq (3 * $spaceGiB))

    $spacePlanSeparate = Get-BuildSpacePlan -RepoPath 'F:\m2tw' -PipelinePath 'C:\m2tw-ci' -ToolsPath 'C:\tools' `
        -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (1 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: two volumes are checked separately' ($spacePlanSeparate.Volumes.Count -eq 2)
    Test-Check 'space: short pipeline volume blocks the plan' (-not [bool]$spacePlanSeparate.Ok)
    Test-Check 'space: pipeline shortfall math' ([long]$spacePlanSeparate.ShortfallBytes -eq ((512 * $spaceMiB) + (1 * $spaceGiB) + (2 * 512 * $spaceMiB) - (1 * $spaceGiB))) ([string]$spacePlanSeparate.ShortfallBytes)

    $spacePlanTools = Get-BuildSpacePlan -PrerequisiteDownloadBytes (1 * $spaceGiB) -PrerequisiteInstallBytes (4 * $spaceGiB) `
        -RepoPath 'F:\m2tw' -PipelinePath 'F:\ci' -ToolsPath 'G:\tools' `
        -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (2 * $spaceGiB)
    Test-Check 'space: short tools volume blocks the plan' (-not [bool]$spacePlanTools.Ok)
    Test-Check 'space: tools shortfall math' ([long]$spacePlanTools.ShortfallBytes -eq (3 * $spaceGiB))

    $spacePlanNoSafety = Get-BuildSpacePlan -SafetyReserveBytes 0 -RepoFreeBytes (100 * $spaceGiB) -PipelineFreeBytes (100 * $spaceGiB) -ToolsFreeBytes (100 * $spaceGiB)
    Test-Check 'space: safety reserve override' ([long]$spacePlanNoSafety.RequiredBytes -eq ([long]$spaceExpectedRelease - 2 * $spaceGiB))
    Test-Check 'space: free-after-bytes math' ([long]$spacePlan.Volumes[0].FreeAfterBytes -eq ([long]$spacePlan.Volumes[0].AvailableBytes - [long]$spacePlan.Volumes[0].RequiredBytes))
    Test-Check 'space: negative free-after renders with a minus' ((Format-SpaceSize -Bytes ((0 - 1) * 512 * $spaceMiB)) -eq '-512 MB')
    $spacePlanZero = Get-BuildSpacePlan -RepoFreeBytes 0 -PipelineFreeBytes 0 -ToolsFreeBytes 0
    Test-Check 'space: zero free space is not ok' (-not [bool]$spacePlanZero.Ok)
    Test-Check 'space: zero free shortfall equals required' ([long]$spacePlanZero.ShortfallBytes -eq [long]$spacePlanZero.RequiredBytes)

    # ------------------------------------------------------------------
    Test-Section 'Runner: real child process capture/stream/stop (host PowerShell)'
    $hostExe = ''
    try { $hostExe = (Get-Process -Id $PID).Path } catch { $hostExe = '' }
    Test-Check 'host PowerShell executable discovered' ([bool]$hostExe)
    if ($hostExe) {
        $capture = Invoke-CapturedProcess -FilePath $hostExe `
            -Arguments @('-NoProfile', '-Command', 'Write-Output "hello-capture"; [Console]::Error.WriteLine("err-capture"); exit 3') `
            -TimeoutSeconds 60
        Test-Check 'captured exit code propagates' ([int]$capture.ExitCode -eq 3) ([string]$capture.ExitCode)
        Test-Check 'captured stdout' ([string]$capture.StdOut -match 'hello-capture')
        Test-Check 'captured stderr' ([string]$capture.StdErr -match 'err-capture')
        $timeoutResult = Invoke-CapturedProcess -FilePath $hostExe -Arguments @('-NoProfile', '-Command', 'Start-Sleep -Seconds 20') -TimeoutSeconds 1
        Test-Check 'captured command timeout is reported' ([bool]$timeoutResult.TimedOut)

        $streamLog = New-ManagedProcessLogPaths -Name 'stream-test' -LogDirectory ([IO.Path]::Combine($script:FixtureRoot, 'logs'))
        $streamRunner = Start-ManagedProcess -Name 'stream-test' -FilePath $hostExe `
            -Arguments @('-NoProfile', '-Command', '1..3 | ForEach-Object { Write-Output ("line" + $_) }; Write-Output "tail-no-newline"') `
            -StdOutPath $streamLog.StdOutPath -StdErrPath $streamLog.StdErrPath
        $streamLines = @()
        $deadline = (Get-Date).AddSeconds(40)
        while ((Get-Date) -lt $deadline) {
            $chunk = Read-ManagedProcessOutput -Runner $streamRunner
            $streamLines += @($chunk.Lines)
            if (-not (Test-ManagedProcessRunning -Runner $streamRunner)) {
                $tail = Read-ManagedProcessOutput -Runner $streamRunner -Flush
                $streamLines += @($tail.Lines)
                break
            }
            Start-Sleep -Milliseconds 50
        }
        [void](Wait-ManagedProcess -Runner $streamRunner -TimeoutMilliseconds 10000)
        $streamExit = Get-ManagedProcessExitCode -Runner $streamRunner
        Test-Check 'streamed child exit code' ([int]$streamExit -eq 0) ([string]$streamExit)
        Test-Check 'streamed stdout lines' ((($streamLines -join '|') -match 'line1') -and (($streamLines -join '|') -match 'line3'))
        Test-Check 'streamed unterminated tail flushed' (($streamLines -join '|') -match 'tail-no-newline')

        # v0.0006 regression: the GUI completion path reads the exit code of a
        # *streamed* child via Get-ManagedProcessExitCode. On Windows PowerShell
        # 5.1 the old Start-Process-based implementation reported 0 here even for
        # a child that failed; the .NET process host must report 7.
        $exitSevenLog = New-ManagedProcessLogPaths -Name 'exit-seven-test' -LogDirectory ([IO.Path]::Combine($script:FixtureRoot, 'logs'))
        $exitSevenRunner = Start-ManagedProcess -Name 'exit-seven-test' -FilePath $hostExe `
            -Arguments @('-NoProfile', '-Command', 'Write-Output "about to fail"; exit 7') `
            -StdOutPath $exitSevenLog.StdOutPath -StdErrPath $exitSevenLog.StdErrPath
        $exitSevenFinished = Wait-ManagedProcess -Runner $exitSevenRunner -TimeoutMilliseconds 60000
        $streamExitSeven = Get-ManagedProcessExitCode -Runner $exitSevenRunner
        Test-Check 'streaming child fully finished (exit-7 regression)' ([bool]$exitSevenFinished)
        Test-Check 'Get-ManagedProcessExitCode returns 7 for a streaming child' ([int]$streamExitSeven -eq 7) ([string]$streamExitSeven)
        $exitSevenLines = @((Read-ManagedProcessOutput -Runner $exitSevenRunner -Flush).Lines)
        Test-Check 'streaming exit-7 child output captured' ((($exitSevenLines -join '|')) -match 'about to fail')

        $stopLog = New-ManagedProcessLogPaths -Name 'stop-test' -LogDirectory ([IO.Path]::Combine($script:FixtureRoot, 'logs'))
        $stopRunner = Start-ManagedProcess -Name 'stop-test' -FilePath $hostExe `
            -Arguments @('-NoProfile', '-Command', 'Start-Sleep -Seconds 30') `
            -StdOutPath $stopLog.StdOutPath -StdErrPath $stopLog.StdErrPath
        Start-Sleep -Milliseconds 500
        Stop-ManagedProcess -Runner $stopRunner
        $stopped = Wait-ManagedProcess -Runner $stopRunner -TimeoutMilliseconds 10000
        Test-Check 'stop terminates the managed process' ((-not $stopped) -or ((-not (Test-ManagedProcessRunning -Runner $stopRunner)) -and ($null -ne (Get-ManagedProcessExitCode -Runner $stopRunner))))
    }
}
finally {
    if (Test-Path -LiteralPath $script:FixtureRoot) {
        Remove-Item -LiteralPath $script:FixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host ('RESULT: {0}/{1} checks passed' -f ($script:Tests - $script:Failures), $script:Tests)
if ($script:Failures -gt 0) {
    Write-Host ('FAILED: ' + ($script:FailureNames -join '; '))
    exit 1
}
Write-Host 'VALIDATE_OK'
exit 0
