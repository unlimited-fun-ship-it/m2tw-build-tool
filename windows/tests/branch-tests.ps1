#Requires -Version 5.1
<#
.SYNOPSIS
  Offline tests for the Windows build manager's local-branch feature (v0.0028):
  windows/lib/Branches.ps1 and windows/lib/BranchOps.ps1.

.DESCRIPTION
  Self-contained, temporary-directory tests for the tool-managed bare branch
  repository, local branch creation with optional auto-merge, merging into an
  existing local branch, and the BranchOps.ps1 command-line wrapper.

  Coverage (SPEC.md section D):
    * pure helpers: branch-name validity (valid slash/dotted names, invalid
      -bad/.bad/bad//bad.lock/bad..x/HEAD/a b/empty/>100/non-charset, case),
      hierarchy conflicts (case-insensitive, exact-name is not a hierarchy
      conflict), ls-remote and for-each-ref parsers (sorting, Short = 8,
      ignored refs/malformed lines, CRLF), catalog union (local wins,
      case-insensitive dedupe, slash names);
    * repository state ('missing'/'empty'/'valid'/'invalid', file and
      non-bare paths), read-only inventory (missing/empty/invalid repo, remote
      failure into RemoteError, local list), remote listing (local bare
      remote, unreachable remote throws ExitCode 4), init (missing + empty
      in-place, bare, core.autocrlf=false, core.longpaths=true, origin
      add/update/idempotent, non-empty/non-bare/file refused with ExitCode 4);
    * create: remote base, local base, local-wins vs origin/ override, slash
      bases, tip, no upstream tracking, origin refs unchanged, duplicate local
      and remote names case-insensitively (remote BETA vs beta), hierarchy
      collisions, invalid names, invalid/missing base, empty RepoUrl, offline
      remote + local base warns and creates, slash names, lock busy (ExitCode
      75 in the library and via BranchOps);
    * create + merge one step: local + remote sources, content from all,
      merge commits, fast-forward first source, already-up-to-date source,
      origin/ forcing and local preference, local + origin/NAME of the same
      name, slash sources, atomic conflict (clean source before the conflict
      and first-source conflict; remote conflicting source) removing the new
      branch with refs/worktree/markers/origin untouched, missing source ->
      branch not created, plain self-source refused, origin/NAME as source;
      create without -Base defaults to 2022; -Merge comma and in-process array
      forms; create -Json; create ERROR/exit codes 2/4/75;
    * merge existing: clean multi-source merge commits, fast-forward,
      up-to-date, duplicate sources merged once, local + remote sources,
      origin/ override, origin/TARGET allowed, plain self refused
      (case-insensitive), 3-source conflict atomic rollback (tip, tree, clean
      and shared content, refs unchanged, still mergeable afterwards),
      single-source conflict, remote-source conflict, missing / remote-only
      target, no sources, missing source (including after a clean source),
      missing git identity (clear message, no changes), user-worktree guard
      (ExitCode 2, user worktree and target unchanged, merge works after
      removal), lock busy (ExitCode 75 library + BranchOps), no
      .m2tw-merge-* leftovers and worktree list only the bare repo after every
      success and failure, no conflict markers, origin refs unchanged;
    * BranchOps.ps1 list: text + -Json schema/types/order, missing/empty/
      invalid/non-bare branch repo, read-only (no repo/lock created, refs
      unchanged), remote failure tolerance in JSON and text (exit 0, warning,
      local branches kept), empty RepoUrl, missing -BranchRepoPath (exit 2);
      BranchOps.ps1 merge: text + -Json, comma and in-process array -Merge,
      up-to-date, remote source, self / missing target / remote-only target /
      no sources / missing -Target / missing source / conflict / missing
      identity / worktree guard / lock busy with exit codes 0/2/4/75 and
      ERROR + hint lines;
    * identity is tests@example.invalid (env GIT_AUTHOR_*/GIT_COMMITTER_*,
      empty global/system git config); no host paths or personal data.

  No network, no VM, no WinForms and no real build: every "remote" is a local
  bare git repository created under one temporary directory, which is deleted
  afterwards.  Git identities are tests@example.invalid.  Runs on PowerShell 7
  (Linux/macOS/Windows) and Windows PowerShell 5.1 using the git on PATH.

  Branches.ps1 is dot-sourced; BranchOps.ps1 is a CLI wrapper (mandatory
  -Operation parameter, exits at the end), so it is exercised only by spawning
  the same PowerShell host with -File, exactly like the manager does.  The
  -Merge CLI form is the comma string (a single argument); the in-process
  array form (-Merge @('a','b')) is covered through a tiny generated wrapper
  that calls BranchOps.ps1 with a real PowerShell array.

  An existing branch-repo directory that is unreadable because of filesystem
  permissions is covered on non-root Unix hosts (chmod 000): state
  'unreadable', list/create/merge ExitCode 4 with the "not readable" message,
  no branch created and the directory left intact.  Those checks are skipped
  when running as root or on Windows, where the permission setup is not
  portable; a file at the path and non-bare paths are covered everywhere.

.PARAMETER Root
  windows\ directory to test. Defaults to the parent of this tests\ folder.

.EXAMPLE
  pwsh -NoLogo -NoProfile -File windows/tests/branch-tests.ps1

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File windows\tests\branch-tests.ps1
#>
[CmdletBinding()]
param([string]$Root = '')

$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
$script:WindowsRoot = [IO.Path]::GetFullPath($Root)
$script:RepoToolRoot = Split-Path -Parent $script:WindowsRoot
$script:BranchesPath = [IO.Path]::Combine($script:WindowsRoot, 'lib', 'Branches.ps1')
$script:BranchOpsPath = [IO.Path]::Combine($script:WindowsRoot, 'lib', 'BranchOps.ps1')

$script:Tests = 0
$script:Failures = 0
$script:FailureNames = @()
$script:FailureDetails = @()
$script:CaseCounter = 0
$script:FatalError = $false
$script:FatalMessage = ''

# ---------------------------------------------------------------------------
# Prerequisites: git, PowerShell host executable, library files
# ---------------------------------------------------------------------------
$gitCommand = Get-Command git -ErrorAction SilentlyContinue
if ($null -eq $gitCommand -or -not $gitCommand.Source) {
    Write-Host 'FATAL: git was not found on PATH; these tests need git.'
    exit 3
}
$script:GitExe = [string]$gitCommand.Source

if (-not (Test-Path -LiteralPath $script:BranchesPath)) {
    Write-Host ('FATAL: missing module: ' + $script:BranchesPath)
    exit 3
}
if (-not (Test-Path -LiteralPath $script:BranchOpsPath)) {
    Write-Host ('FATAL: missing module: ' + $script:BranchOpsPath)
    exit 3
}

# The PowerShell executable to use for child CLI runs (same host as this test).
$script:PwshExe = ''
try {
    $selfPath = (Get-Process -Id $PID).Path
    if ($selfPath -and (Test-Path -LiteralPath $selfPath)) { $script:PwshExe = [string]$selfPath }
} catch { }
if (-not $script:PwshExe) {
    if ($PSVersionTable.PSEdition -eq 'Core') { $script:PwshExe = Join-Path $PSHOME 'pwsh' }
    else { $script:PwshExe = Join-Path $PSHOME 'powershell.exe' }
}
if (-not (Test-Path -LiteralPath $script:PwshExe)) { $script:PwshExe = 'pwsh' }

. $script:BranchesPath

# ---------------------------------------------------------------------------
# Test harness
# ---------------------------------------------------------------------------
function Test-Check {
    param([string]$Name, [bool]$Condition, [string]$Detail = '')
    $script:Tests++
    if ($Condition) {
        Write-Host ('  ok   ' + $Name)
    } else {
        $script:Failures++
        $script:FailureNames += $Name
        if ($Detail) { $script:FailureDetails += ($Name + ' :: ' + $Detail) }
        Write-Host ('  FAIL ' + $Name + $(if ($Detail) { '  [' + $Detail + ']' } else { '' }))
    }
}

function Test-Section {
    param([string]$Title)
    Write-Host ''
    Write-Host ('== ' + $Title)
}

function Get-ShortText {
    param([string]$Text = '', [int]$Max = 360)
    $value = ([string]$Text -replace "`r?`n", ' | ').Trim()
    if ($value.Length -gt $Max) { return ($value.Substring(0, $Max) + '...') }
    return $value
}

function Write-FailureDetails {
    if ($script:FailureDetails.Count -eq 0) { return }
    Write-Host ''
    Write-Host '== Failure details'
    foreach ($detail in $script:FailureDetails) {
        Write-Host ('  - ' + $detail)
    }
}

# ---------------------------------------------------------------------------
# Environment identity (tests@example.invalid), saved and restored
# ---------------------------------------------------------------------------
$script:SavedEnv = @{}
$script:EmptyGitConfig = ''

function Save-TestEnvironment {
    foreach ($name in @('GIT_AUTHOR_NAME', 'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL', 'GIT_CONFIG_NOSYSTEM', 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_SYSTEM', 'EMAIL', 'GIT_TERMINAL_PROMPT')) {
        $script:SavedEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
}

function Set-ProcessEnv {
    param([string]$Name, $Value)
    if ($null -eq $Value) {
        Remove-Item -Path ('Env:' + $Name) -ErrorAction SilentlyContinue
    } else {
        [Environment]::SetEnvironmentVariable($Name, [string]$Value, 'Process')
    }
}

function Restore-TestEnvironment {
    foreach ($name in @($script:SavedEnv.Keys)) {
        Set-ProcessEnv -Name ([string]$name) -Value $script:SavedEnv[$name]
    }
}

function Set-TestIdentity {
    $env:GIT_AUTHOR_NAME = 'tests'
    $env:GIT_AUTHOR_EMAIL = 'tests@example.invalid'
    $env:GIT_COMMITTER_NAME = 'tests'
    $env:GIT_COMMITTER_EMAIL = 'tests@example.invalid'
    $env:EMAIL = 'tests@example.invalid'
    [Environment]::SetEnvironmentVariable('GIT_CONFIG_GLOBAL', $script:EmptyGitConfig, 'Process')
    [Environment]::SetEnvironmentVariable('GIT_CONFIG_NOSYSTEM', '1', 'Process')
    Remove-Item -Path 'Env:GIT_CONFIG_SYSTEM' -ErrorAction SilentlyContinue
}

function Clear-TestIdentity {
    # Remove (do not set to empty) the identity variables: an empty
    # GIT_AUTHOR_NAME makes git report 'empty ident name' instead of the
    # normal missing-identity error, and children inherit the difference.
    foreach ($name in @('GIT_AUTHOR_NAME', 'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL', 'EMAIL')) {
        Remove-Item -Path ('Env:' + $name) -ErrorAction SilentlyContinue
    }
    [Environment]::SetEnvironmentVariable('GIT_CONFIG_GLOBAL', $script:EmptyGitConfig, 'Process')
    [Environment]::SetEnvironmentVariable('GIT_CONFIG_NOSYSTEM', '1', 'Process')
    Remove-Item -Path 'Env:GIT_CONFIG_SYSTEM' -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
# git helpers (fixture inspection only; the library runs git itself)
# ---------------------------------------------------------------------------
function Invoke-Git {
    param([string]$RepoPath = '', [string[]]$GitArgs = @())
    $all = @()
    if ($RepoPath) { $all += @('-C', $RepoPath) }
    $all += @($GitArgs)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(& $script:GitExe @all 2>&1 | ForEach-Object { [string]$_ })
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    return [pscustomobject]@{ ExitCode = [int]$code; Output = ($lines -join "`n") }
}

function Get-GitText {
    param([string]$RepoPath = '', [string[]]$GitArgs = @())
    $result = Invoke-Git -RepoPath $RepoPath -GitArgs $GitArgs
    return ([string]$result.Output).Trim()
}

function Get-RefCommit {
    param([string]$RepoPath, [string]$Ref)
    $result = Invoke-Git -RepoPath $RepoPath -GitArgs @('rev-parse', '--verify', '--quiet', ($Ref + '^{commit}'))
    if ($result.ExitCode -ne 0) { return '' }
    return ([string]$result.Output).Trim()
}

function Get-RefTree {
    param([string]$RepoPath, [string]$Ref)
    $result = Invoke-Git -RepoPath $RepoPath -GitArgs @('rev-parse', '--verify', '--quiet', ($Ref + '^{tree}'))
    if ($result.ExitCode -ne 0) { return '' }
    return ([string]$result.Output).Trim()
}

function Get-Refs {
    param([string]$RepoPath, [string]$Pattern = '')
    $gitArgs = @('for-each-ref', '--format=%(refname) %(objectname)')
    if ($Pattern) { $gitArgs += $Pattern }
    $result = Invoke-Git -RepoPath $RepoPath -GitArgs $gitArgs
    $lines = @()
    foreach ($line in @(([string]$result.Output) -split "`n")) {
        $trimmed = $line.Trim()
        if ($trimmed) { $lines += $trimmed }
    }
    return @($lines | Sort-Object)
}

function Get-RefsText {
    param([string]$RepoPath, [string]$Pattern = '')
    return ((Get-Refs -RepoPath $RepoPath -Pattern $Pattern) -join "`n")
}

function Get-LocalRefsText {
    param([string]$RepoPath)
    return (Get-RefsText -RepoPath $RepoPath -Pattern 'refs/heads')
}

function Get-LocalBranchNames {
    param([string]$RepoPath)
    $result = Invoke-Git -RepoPath $RepoPath -GitArgs @('for-each-ref', '--format=%(refname:short)', 'refs/heads')
    $names = @()
    foreach ($line in @(([string]$result.Output) -split "`n")) {
        if ($line.Trim()) { $names += $line.Trim() }
    }
    return @($names | Sort-Object)
}

function Get-BranchTip {
    param([string]$RepoPath, [string]$Branch)
    return (Get-RefCommit -RepoPath $RepoPath -Ref ('refs/heads/' + $Branch))
}

function Get-BranchTree {
    param([string]$RepoPath, [string]$Branch)
    return (Get-RefTree -RepoPath $RepoPath -Ref ('refs/heads/' + $Branch))
}

function Get-RefFile {
    param([string]$RepoPath, [string]$Ref, [string]$FilePath)
    $result = Invoke-Git -RepoPath $RepoPath -GitArgs @('show', ($Ref + ':' + $FilePath))
    if ($result.ExitCode -ne 0) { return '' }
    return ([string]$result.Output).Trim()
}

function Get-BranchFile {
    param([string]$RepoPath, [string]$Branch, [string]$FilePath)
    return (Get-RefFile -RepoPath $RepoPath -Ref ('refs/heads/' + $Branch) -FilePath $FilePath)
}

function Test-IsAncestor {
    param([string]$RepoPath, [string]$Ancestor, [string]$Descendant)
    if (-not $Ancestor -or -not $Descendant) { return $false }
    $result = Invoke-Git -RepoPath $RepoPath -GitArgs @('merge-base', '--is-ancestor', $Ancestor, $Descendant)
    return ($result.ExitCode -eq 0)
}

function Get-MergeCommitCount {
    param([string]$RepoPath, [string]$Ref)
    $text = Get-GitText -RepoPath $RepoPath -GitArgs @('rev-list', '--merges', '--count', $Ref)
    if (-not $text) { return 0 }
    return [int]$text
}

function Get-RefSubjects {
    param([string]$RepoPath, [string]$Ref)
    $result = Invoke-Git -RepoPath $RepoPath -GitArgs @('log', '--format=%s', $Ref)
    $subjects = @()
    foreach ($line in @(([string]$result.Output) -split "`n")) {
        if ($line.Trim()) { $subjects += $line.Trim() }
    }
    return @($subjects)
}

function Get-WorktreePaths {
    param([string]$RepoPath)
    $result = Invoke-Git -RepoPath $RepoPath -GitArgs @('worktree', 'list', '--porcelain')
    $paths = @()
    foreach ($line in @(([string]$result.Output) -split "`n")) {
        if ($line -match '^worktree\s+(.+)$') { $paths += $Matches[1].Trim() }
    }
    return @($paths)
}

function Get-ConflictMarkerRefs {
    param([string]$RepoPath)
    $found = @()
    foreach ($branch in @(Get-LocalBranchNames -RepoPath $RepoPath)) {
        $result = Invoke-Git -RepoPath $RepoPath -GitArgs @('grep', '-n', '-E', '^(<<<<<<<|=======$|>>>>>>>)', ('refs/heads/' + $branch))
        if ($result.ExitCode -eq 0) { $found += $branch }
    }
    return @($found)
}

function Get-TempMergeDirs {
    param([string]$BranchRepoPath)
    $parent = Split-Path -Parent $BranchRepoPath
    if (-not $parent -or -not (Test-Path -LiteralPath $parent)) { return @() }
    return @(Get-ChildItem -LiteralPath $parent -Filter '.m2tw-merge-*' -Force -Directory -ErrorAction SilentlyContinue)
}

function Get-LockPath {
    param([string]$BranchRepoPath)
    return ($BranchRepoPath + '.lock')
}

function Open-HeldLock {
    param([string]$BranchRepoPath)
    $lockPath = Get-LockPath -BranchRepoPath $BranchRepoPath
    $parent = Split-Path -Parent $lockPath
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { [void](New-Item -ItemType Directory -Path $parent -Force) }
    return [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
}

# ---------------------------------------------------------------------------
# Exception / library-call helpers
# ---------------------------------------------------------------------------
function Invoke-Catch {
    param([scriptblock]$Action)
    try {
        $result = & $Action
        return [pscustomobject]@{ Threw = $false; Result = $result; Exception = $null; Message = ''; ExitCode = $null; Hints = @() }
    } catch {
        $exception = $_.Exception
        $exitCode = $null
        $hints = @()
        try {
            if ($exception.Data -and $exception.Data.Contains('ExitCode')) { $exitCode = [int]$exception.Data['ExitCode'] }
        } catch { $exitCode = $null }
        try {
            if ($exception.Data -and $exception.Data.Contains('Hints')) { $hints = @($exception.Data['Hints']) }
        } catch { $hints = @() }
        return [pscustomobject]@{
            Threw = $true
            Result = $null
            Exception = $exception
            Message = [string]$exception.Message
            ExitCode = $exitCode
            Hints = $hints
        }
    }
}

function Get-ThrowDetail {
    param($Thrown)
    if ($null -eq $Thrown) { return 'no exception' }
    if (-not $Thrown.Threw) { return 'no exception thrown' }
    return ('exit=' + [string]$Thrown.ExitCode + ' message=' + (Get-ShortText $Thrown.Message))
}

function Get-ThrownHintText {
    param($Thrown)
    if ($null -eq $Thrown -or -not $Thrown.Threw) { return '' }
    return (@($Thrown.Hints) -join "`n")
}

function Invoke-LibCreate {
    param($Case, [string]$Name, [string]$From = '2022', [string[]]$Sources = @(), [string]$RepoUrl)
    if (-not $PSBoundParameters.ContainsKey('RepoUrl')) { $RepoUrl = $Case.RemoteUrl }
    $arguments = @{
        GitExe         = $script:GitExe
        BranchRepoPath = $Case.BranchRepo
        RepoUrl        = $RepoUrl
        Name           = $Name
        From           = $From
        Sources        = @($Sources)
    }
    return (New-LocalBranchWithMerge @arguments)
}

function Invoke-LibMerge {
    param($Case, [string]$Target, [string[]]$Sources = @(), [string]$RepoUrl)
    if (-not $PSBoundParameters.ContainsKey('RepoUrl')) { $RepoUrl = $Case.RemoteUrl }
    $arguments = @{
        GitExe         = $script:GitExe
        BranchRepoPath = $Case.BranchRepo
        RepoUrl        = $RepoUrl
        Target         = $Target
        Sources        = @($Sources)
    }
    return (Merge-BranchesIntoLocal @arguments)
}

# ---------------------------------------------------------------------------
# BranchOps.ps1 child-process helpers
# ---------------------------------------------------------------------------
function Invoke-PwshFile {
    param([string]$ScriptPath, [string[]]$Arguments = @())
    $log = Join-Path $script:FixtureRoot ('child-' + [guid]::NewGuid().ToString('N') + '.log')
    $all = @('-NoLogo', '-NoProfile', '-File', $ScriptPath) + @($Arguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $script:PwshExe @all *> $log
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    $text = ''
    if (Test-Path -LiteralPath $log) {
        $text = [IO.File]::ReadAllText($log)
        Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
    }
    return [pscustomobject]@{ ExitCode = [int]$code; Output = [string]$text }
}

function Invoke-Ops {
    param($Case, [string]$Operation, [string[]]$Extra = @(), [switch]$Json, [string]$RepoUrl)
    if (-not $PSBoundParameters.ContainsKey('RepoUrl')) { $RepoUrl = $Case.RemoteUrl }
    $arguments = @('-Operation', $Operation, '-GitExe', $script:GitExe, '-BranchRepoPath', $Case.BranchRepo, '-RepoUrl', $RepoUrl)
    if ($Json) { $arguments += '-Json' }
    $arguments += @($Extra)
    return (Invoke-PwshFile -ScriptPath $script:BranchOpsPath -Arguments $arguments)
}

function ConvertTo-PsLiteral {
    param([string]$Value)
    return ("'" + ([string]$Value -replace "'", "''") + "'")
}

# Runs BranchOps.ps1 in-process through a tiny wrapper so the -Merge value is a
# real PowerShell string array (the manager passes an array); the wrapper's
# exit code is BranchOps' exit code.
function Invoke-OpsArray {
    param($Case, [string]$Operation, [string[]]$Sources = @(), [string]$Name = '', [string]$Base = '', [string]$Target = '', [string]$RepoUrl)
    if (-not $PSBoundParameters.ContainsKey('RepoUrl')) { $RepoUrl = $Case.RemoteUrl }
    $sourceLiteral = '@(' + ((@($Sources) | ForEach-Object { ConvertTo-PsLiteral ([string]$_) }) -join ', ') + ')'
    $template = @'
[CmdletBinding()]
param([string]$OpsPath, [string]$GitExe, [string]$BranchRepoPath, [string]$RepoUrl, [string]$Operation, [string]$Name, [string]$Base, [string]$Target)
& $OpsPath -Operation $Operation -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl -Name $Name -Base $Base -Target $Target -Merge __SOURCES__
exit $LASTEXITCODE
'@
    $wrapper = Join-Path $script:FixtureRoot ('array-ops-' + [guid]::NewGuid().ToString('N') + '.ps1')
    $content = $template.Replace('__SOURCES__', $sourceLiteral)
    [IO.File]::WriteAllText($wrapper, ($content -replace "`r`n", "`n") + "`n")
    $arguments = @(
        '-OpsPath', $script:BranchOpsPath,
        '-GitExe', $script:GitExe,
        '-BranchRepoPath', $Case.BranchRepo,
        '-RepoUrl', $RepoUrl,
        '-Operation', $Operation,
        '-Name', $Name,
        '-Base', $Base,
        '-Target', $Target
    )
    try {
        return (Invoke-PwshFile -ScriptPath $wrapper -Arguments $arguments)
    } finally {
        Remove-Item -LiteralPath $wrapper -Force -ErrorAction SilentlyContinue
    }
}

function ConvertFrom-JsonText {
    param([string]$Text, [string]$Label = 'json')
    try {
        return [pscustomobject]@{ Ok = $true; Value = ($Text | ConvertFrom-Json); Error = '' }
    } catch {
        return [pscustomobject]@{ Ok = $false; Value = $null; Error = (Get-ShortText $_.Exception.Message) }
    }
}

# ---------------------------------------------------------------------------
# Fixture git helpers
# ---------------------------------------------------------------------------
function Set-FixtureFile {
    param([string]$Directory, [string]$RelativePath, [string]$Content)
    $target = Join-Path $Directory $RelativePath
    $parent = Split-Path -Parent $target
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { [void](New-Item -ItemType Directory -Path $parent -Force) }
    [IO.File]::WriteAllText($target, ($Content + "`n"))
}

function Invoke-FixtureGit {
    param([string]$RepoPath, [string[]]$GitArgs)
    $result = Invoke-Git -RepoPath $RepoPath -GitArgs $GitArgs
    if ($result.ExitCode -ne 0) {
        throw ('fixture: git ' + ($GitArgs -join ' ') + ' failed: ' + (Get-ShortText $result.Output))
    }
    return $result
}

function Initialize-MainRemote {
    $root = $script:FixtureRoot
    $remote = Join-Path $root 'upstream.git'
    $work = Join-Path $root 'upstream-work'
    [void](Invoke-FixtureGit -GitArgs @('init', '--bare', '--quiet', $remote))
    [void](Invoke-FixtureGit -GitArgs @('init', '--quiet', $work))
    [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('config', 'user.name', 'tests'))
    [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('config', 'user.email', 'tests@example.invalid'))
    [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('remote', 'add', 'origin', $remote))

    # 2022 is the base branch: base.txt + shared.txt ('base').
    [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('checkout', '-q', '-b', '2022'))
    Set-FixtureFile -Directory $work -RelativePath 'base.txt' -Content 'base content'
    Set-FixtureFile -Directory $work -RelativePath 'shared.txt' -Content 'base'
    [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('add', '-A'))
    [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('commit', '-q', '-m', 'base commit'))
    [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('push', '-q', 'origin', '2022'))

    $branches = @(
        @{ Name = 'beta'; File = 'beta.txt'; Content = 'beta content'; Message = 'beta commit' },
        @{ Name = 'gamma'; File = 'gamma.txt'; Content = 'gamma content'; Message = 'gamma commit' },
        @{ Name = 'delta'; File = 'delta.txt'; Content = 'delta content'; Message = 'delta commit' },
        @{ Name = 'feature/x'; File = 'feature-x.txt'; Content = 'feature x content'; Message = 'feature x commit' },
        @{ Name = 'foo'; File = 'remote-foo.txt'; Content = 'remote foo content'; Message = 'remote foo commit' },
        @{ Name = 'target'; File = 'remote-target.txt'; Content = 'remote target content'; Message = 'remote target commit' },
        @{ Name = 'rconflict'; File = 'shared.txt'; Content = 'remote conflict'; Message = 'remote conflict commit' }
    )
    foreach ($branch in $branches) {
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('checkout', '-q', '-b', $branch.Name, '2022'))
        Set-FixtureFile -Directory $work -RelativePath $branch.File -Content $branch.Content
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('add', '-A'))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('commit', '-q', '-m', $branch.Message))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('push', '-q', 'origin', $branch.Name))
    }
    [void](Invoke-FixtureGit -RepoPath $remote -GitArgs @('symbolic-ref', 'HEAD', 'refs/heads/2022'))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    $script:RemoteRepo = $remote
    $script:RemoteInitialRefs = (Get-RefsText -RepoPath $remote)
}

function New-BranchCase {
    param([string]$Name)
    $script:CaseCounter++
    $safe = [regex]::Replace($Name, '[^A-Za-z0-9._-]', '-')
    $dir = Join-Path $script:FixtureRoot ('case{0:d2}-{1}' -f $script:CaseCounter, $safe)
    [void](New-Item -ItemType Directory -Path $dir -Force)
    $branchRepo = Join-Path $dir 'branches'
    return [pscustomobject]@{
        Dir         = $dir
        BranchRepo  = $branchRepo
        RemoteUrl   = $script:RemoteRepo
        OfflineUrl  = (Join-Path $dir 'no-such-remote')
    }
}

function Add-LocalBranchAt {
    param([string]$BranchRepo, [string]$Branch, [string]$Ref)
    $result = Invoke-Git -RepoPath $BranchRepo -GitArgs @('branch', $Branch, $Ref)
    if ($result.ExitCode -ne 0) {
        throw ('fixture: cannot create local branch ' + $Branch + ': ' + (Get-ShortText $result.Output))
    }
}

function Add-LocalCommit {
    param([string]$BranchRepo, [string]$Branch, [string]$FilePath, [string]$Content, [string]$Message = '')
    if (-not $Message) { $Message = 'work on ' + $Branch }
    $work = Join-Path $script:FixtureRoot ('work-' + [guid]::NewGuid().ToString('N'))
    try {
        $clone = Invoke-Git -GitArgs @('clone', '-q', '-b', $Branch, $BranchRepo, $work)
        if ($clone.ExitCode -ne 0) { throw ('fixture: cannot clone the branch repo: ' + (Get-ShortText $clone.Output)) }
        Set-FixtureFile -Directory $work -RelativePath $FilePath -Content $Content
        $add = Invoke-Git -RepoPath $work -GitArgs @('add', '-A')
        if ($add.ExitCode -ne 0) { throw ('fixture: git add failed: ' + (Get-ShortText $add.Output)) }
        $commit = Invoke-Git -RepoPath $work -GitArgs @('commit', '-q', '-m', $Message)
        if ($commit.ExitCode -ne 0) { throw ('fixture: git commit failed: ' + (Get-ShortText $commit.Output)) }
        $push = Invoke-Git -RepoPath $work -GitArgs @('push', '-q', 'origin', $Branch)
        if ($push.ExitCode -ne 0) { throw ('fixture: git push to the branch repo failed: ' + (Get-ShortText $push.Output)) }
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function New-RemoteBranch {
    param([string]$Name, [string]$Base, [string]$FilePath, [string]$Content, [string]$Message = '')
    if (-not $Message) { $Message = 'remote work on ' + $Name }
    $work = Join-Path $script:FixtureRoot ('remote-work-' + [guid]::NewGuid().ToString('N'))
    try {
        $clone = Invoke-Git -GitArgs @('clone', '-q', $script:RemoteRepo, $work)
        if ($clone.ExitCode -ne 0) { throw ('fixture: cannot clone the remote: ' + (Get-ShortText $clone.Output)) }
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('config', 'user.name', 'tests'))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('config', 'user.email', 'tests@example.invalid'))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('checkout', '-q', '-b', $Name, ('origin/' + $Base)))
        Set-FixtureFile -Directory $work -RelativePath $FilePath -Content $Content
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('add', '-A'))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('commit', '-q', '-m', $Message))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('push', '-q', 'origin', $Name))
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Assert-MergeCleanup {
    param([string]$Label, $Case)
    $leftovers = @(Get-TempMergeDirs -BranchRepoPath $Case.BranchRepo)
    Test-Check ($Label + ': no .m2tw-merge-* temporary worktree leftovers') ($leftovers.Count -eq 0) (($leftovers | ForEach-Object { $_.Name }) -join ', ')
    $worktrees = @(Get-WorktreePaths -RepoPath $Case.BranchRepo)
    Test-Check ($Label + ': branch repo worktree list contains only the bare repo') ($worktrees.Count -eq 1) ('count=' + $worktrees.Count + ' ' + ($worktrees -join ', '))
    $worktreesDir = Join-Path $Case.BranchRepo 'worktrees'
    $worktreeEntries = @()
    if (Test-Path -LiteralPath $worktreesDir) { $worktreeEntries = @(Get-ChildItem -LiteralPath $worktreesDir -Force -ErrorAction SilentlyContinue) }
    Test-Check ($Label + ': no entries under <branch-repo>/worktrees') ($worktreeEntries.Count -eq 0) ('entries=' + $worktreeEntries.Count)
    $markerRefs = @(Get-ConflictMarkerRefs -RepoPath $Case.BranchRepo)
    Test-Check ($Label + ': no conflict markers in any local branch') ($markerRefs.Count -eq 0) (($markerRefs | Select-Object -First 5) -join ', ')
}

function Test-NoUpstream {
    param([string]$Label, [string]$RepoPath, [string]$Branch)
    $upstream = Get-GitText -RepoPath $RepoPath -GitArgs @('for-each-ref', '--format=%(upstream)', ('refs/heads/' + $Branch))
    Test-Check ($Label + ': no upstream tracking') ($upstream -eq '') ('upstream=' + $upstream)
}

function Test-OriginUnchanged {
    param([string]$Label)
    $now = (Get-RefsText -RepoPath $script:RemoteRepo)
    Test-Check ($Label + ': source/origin repository refs unchanged') ($now -eq $script:RemoteInitialRefs)
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
$script:FixtureRoot = [IO.Path]::Combine([IO.Path]::GetTempPath(), ('m2tw-branch-tests-' + [guid]::NewGuid().ToString('N')))
[void](New-Item -ItemType Directory -Path $script:FixtureRoot -Force)
Save-TestEnvironment
try {
    $script:EmptyGitConfig = Join-Path $script:FixtureRoot 'empty.gitconfig'
    [IO.File]::WriteAllText($script:EmptyGitConfig, '')
    Set-TestIdentity
    Initialize-MainRemote

    # =======================================================================
    Test-Section 'Pure helpers: branch-name validity'
    # =======================================================================
    $validNames = @('foo', '2022', 'feature/x', 'a/b/c', 'release-1.0', 'v1.2.3_rc1', 'A_Z.9', 'foo-bar/baz_qux', 'feature/2022-fix', 'UPPER/Case', 'foo.lock.bar', 'a.b/c.d-e_f')
    foreach ($name in $validNames) {
        Test-Check ("valid name '" + $name + "'") (Test-BranchNameValid -Name $name)
    }
    Test-Check 'valid name: exactly 100 characters' (Test-BranchNameValid -Name ('x' * 100))
    $invalidNames = @('-bad', '.bad', '/bad', 'bad/', 'bad.', 'bad..x', 'bad.lock', 'bad/foo.lock', 'bad.lock/x', 'HEAD', 'a b', ' ', '.', '..', 'bad//x', 'bad\x', 'bad~x', 'bad^x', 'bad:x', 'bad?x', 'bad*x', 'bad[x', 'bad@{x', 'bad@x', 'bad!x', 'bad/../x', 'foo/.hidden', 'foo/bar.')
    foreach ($name in $invalidNames) {
        Test-Check ("invalid name '" + $name + "'") (-not (Test-BranchNameValid -Name $name))
    }
    Test-Check 'invalid name: empty' (-not (Test-BranchNameValid -Name ''))
    Test-Check 'invalid name: 101 characters' (-not (Test-BranchNameValid -Name ('x' * 101)))
    Test-Check 'invalid name: HEAD is refused case-insensitively (head)' (-not (Test-BranchNameValid -Name 'head'))

    # =======================================================================
    Test-Section 'Pure helpers: hierarchy conflicts (case-insensitive)'
    # =======================================================================
    Test-Check 'exact same name is a duplicate, not a hierarchy conflict' ((Get-BranchHierarchyConflict -Name 'foo' -LocalNames @('foo')) -eq '')
    Test-Check "new 'foo/bar' conflicts with existing 'foo'" ((Get-BranchHierarchyConflict -Name 'foo/bar' -LocalNames @('foo')) -eq 'foo')
    Test-Check "new 'foo' conflicts with existing 'foo/bar'" ((Get-BranchHierarchyConflict -Name 'foo' -LocalNames @('foo/bar')) -eq 'foo/bar')
    Test-Check "new 'foo/bar' conflicts with existing 'FOO' (case-insensitive)" ((Get-BranchHierarchyConflict -Name 'foo/bar' -LocalNames @('FOO')) -eq 'FOO')
    Test-Check "new 'foo' conflicts with existing 'FOO/Bar' (case-insensitive)" ((Get-BranchHierarchyConflict -Name 'foo' -LocalNames @('FOO/Bar')) -eq 'FOO/Bar')
    Test-Check "new 'FOO/BAR' conflicts with existing 'foo'" ((Get-BranchHierarchyConflict -Name 'FOO/BAR' -LocalNames @('foo')) -eq 'foo')
    Test-Check "new 'foo' does not conflict with 'foo2'" ((Get-BranchHierarchyConflict -Name 'foo' -LocalNames @('foo2')) -eq '')
    Test-Check "new 'foo' does not conflict with 'foobar/x'" ((Get-BranchHierarchyConflict -Name 'foo' -LocalNames @('foobar/x')) -eq '')
    Test-Check "new 'foo/b' does not conflict with 'foo/bar'" ((Get-BranchHierarchyConflict -Name 'foo/b' -LocalNames @('foo/bar')) -eq '')
    Test-Check "new 'foo/bar' does not conflict with 'foo/barbaz'" ((Get-BranchHierarchyConflict -Name 'foo/bar' -LocalNames @('foo/barbaz')) -eq '')
    Test-Check "new 'foo' conflicts with 'foo/bar' among several locals" ((Get-BranchHierarchyConflict -Name 'foo' -LocalNames @('alpha', 'foo/bar', 'zeta')) -eq 'foo/bar')
    Test-Check "new 'team/feature/sub' conflicts with 'team/feature'" ((Get-BranchHierarchyConflict -Name 'team/feature/sub' -LocalNames @('team/feature')) -eq 'team/feature')
    Test-Check "new 'team/feature' conflicts with 'team/feature/sub'" ((Get-BranchHierarchyConflict -Name 'team/feature' -LocalNames @('team/feature/sub')) -eq 'team/feature/sub')
    Test-Check 'empty local list has no hierarchy conflict' ((Get-BranchHierarchyConflict -Name 'foo' -LocalNames @()) -eq '')

    # =======================================================================
    Test-Section 'Pure helpers: ls-remote parser'
    # =======================================================================
    $ha = ('a' * 40)
    $hb = ('b' * 40)
    $hc = ('c' * 40)
    $hd = ('d' * 40)
    $lsText = @(
        ($ha + "`trefs/heads/beta"),
        ($hb + "`trefs/heads/2022"),
        ($hc + "`trefs/heads/feature/x"),
        ($hd + "`trefs/tags/v1"),
        ($ha + "`trefs/remotes/origin/gamma"),
        ($hb + "`tHEAD")
    ) -join "`n"
    $lsItems = @(ConvertFrom-BranchLsRemoteText -Text $lsText)
    $lsNames = @($lsItems | ForEach-Object { [string]$_.Name })
    Test-Check 'ls-remote: only refs/heads entries are kept' ($lsItems.Count -eq 3) ('count=' + $lsItems.Count + ' names=' + ($lsNames -join ','))
    Test-Check 'ls-remote: names are sorted' (($lsNames -join '|') -eq '2022|beta|feature/x') (($lsNames -join '|'))
    $lsBeta = @($lsItems | Where-Object { $_.Name -eq 'beta' })
    Test-Check 'ls-remote: beta commit is the full sha' ($lsBeta.Count -eq 1 -and [string]$lsBeta[0].Commit -eq $ha) ('commit=' + $(if ($lsBeta.Count -eq 1) { [string]$lsBeta[0].Commit } else { 'missing' }))
    Test-Check 'ls-remote: beta short is the first 8 characters' ($lsBeta.Count -eq 1 -and [string]$lsBeta[0].Short -eq 'aaaaaaaa') ('short=' + $(if ($lsBeta.Count -eq 1) { [string]$lsBeta[0].Short } else { 'missing' }))
    $ls2022 = @($lsItems | Where-Object { $_.Name -eq '2022' })
    Test-Check 'ls-remote: 2022 commit/short parsed' ($ls2022.Count -eq 1 -and [string]$ls2022[0].Commit -eq $hb -and [string]$ls2022[0].Short -eq 'bbbbbbbb')
    $lsSlash = @($lsItems | Where-Object { $_.Name -eq 'feature/x' })
    Test-Check 'ls-remote: slash names are preserved' ($lsSlash.Count -eq 1 -and [string]$lsSlash[0].Commit -eq $hc)
    Test-Check 'ls-remote: tags, HEAD and remote refs are ignored' (-not ($lsNames -contains 'v1') -and -not ($lsNames -contains 'gamma'))
    $lsUpper = @(ConvertFrom-BranchLsRemoteText -Text (($hd.ToUpperInvariant()) + "`trefs/heads/upper"))
    Test-Check 'ls-remote: uppercase sha is normalised to lowercase' ($lsUpper.Count -eq 1 -and [string]$lsUpper[0].Commit -eq $hd -and [string]$lsUpper[0].Short -eq 'dddddddd') ('commit=' + $(if ($lsUpper.Count -eq 1) { [string]$lsUpper[0].Commit } else { 'missing' }))
    Test-Check 'ls-remote: empty text yields no entries' (@(ConvertFrom-BranchLsRemoteText -Text '').Count -eq 0)
    Test-Check 'ls-remote: whitespace-only text yields no entries' (@(ConvertFrom-BranchLsRemoteText -Text " `n`t`n ").Count -eq 0)
    $lsCrlf = @(ConvertFrom-BranchLsRemoteText -Text (($ha + "`trefs/heads/beta") + "`r`n" + ($hb + "`trefs/heads/2022") + "`r`n"))
    Test-Check 'ls-remote: CRLF line endings are handled' ($lsCrlf.Count -eq 2 -and (($lsCrlf | ForEach-Object { $_.Name }) -join '|') -eq '2022|beta')

    # =======================================================================
    Test-Section 'Pure helpers: for-each-ref parser'
    # =======================================================================
    $refText = @(
        ('beta' + "`t" + $ha + "`tbeta subject"),
        ('2022' + "`t" + $hb + "`tbase subject"),
        ('feature/x' + "`t" + $hc + "`tfeature subject")
    ) -join "`n"
    $refItems = @(ConvertFrom-BranchForEachRefText -Text $refText)
    $refNames = @($refItems | ForEach-Object { [string]$_.Name })
    Test-Check 'for-each-ref: three entries parsed' ($refItems.Count -eq 3) ('count=' + $refItems.Count)
    Test-Check 'for-each-ref: names are sorted' (($refNames -join '|') -eq '2022|beta|feature/x') (($refNames -join '|'))
    $refBeta = @($refItems | Where-Object { $_.Name -eq 'beta' })
    Test-Check 'for-each-ref: beta commit/short/subject parsed' ($refBeta.Count -eq 1 -and [string]$refBeta[0].Commit -eq $ha -and [string]$refBeta[0].Short -eq 'aaaaaaaa' -and [string]$refBeta[0].Subject -eq 'beta subject')
    $ref2022 = @($refItems | Where-Object { $_.Name -eq '2022' })
    Test-Check 'for-each-ref: 2022 subject parsed' ($ref2022.Count -eq 1 -and [string]$ref2022[0].Subject -eq 'base subject')
    $refSlash = @($refItems | Where-Object { $_.Name -eq 'feature/x' })
    Test-Check 'for-each-ref: slash name parsed' ($refSlash.Count -eq 1 -and [string]$refSlash[0].Commit -eq $hc -and [string]$refSlash[0].Short -eq 'cccccccc')
    $refGarbage = @(ConvertFrom-BranchForEachRefText -Text ($refText + "`ngarbage line`nbad`tnot-a-sha`tsubject`n"))
    Test-Check 'for-each-ref: malformed lines are ignored' ($refGarbage.Count -eq 3) ('count=' + $refGarbage.Count)
    $refShortSubject = @(ConvertFrom-BranchForEachRefText -Text ('only' + "`t" + $ha))
    Test-Check 'for-each-ref: a two-field line has an empty subject' ($refShortSubject.Count -eq 1 -and [string]$refShortSubject[0].Subject -eq '')
    Test-Check 'for-each-ref: empty text yields no entries' (@(ConvertFrom-BranchForEachRefText -Text '').Count -eq 0)
    $refCrlf = @(ConvertFrom-BranchForEachRefText -Text (('beta' + "`t" + $ha + "`tbeta subject") + "`r`n" + ('2022' + "`t" + $hb + "`tbase subject") + "`r`n"))
    Test-Check 'for-each-ref: CRLF line endings are handled' ($refCrlf.Count -eq 2 -and (($refCrlf | ForEach-Object { $_.Name }) -join '|') -eq '2022|beta')

    # =======================================================================
    Test-Section 'Pure helpers: catalog union'
    # =======================================================================
    $cat1 = @(Get-BranchCatalogNames -LocalNames @('2022', 'foo') -RemoteNames @('2022', 'bar'))
    Test-Check 'catalog: local and remote names are unioned and sorted' (($cat1 -join '|') -eq '2022|bar|foo') (($cat1 -join '|'))
    $cat2 = @(Get-BranchCatalogNames -LocalNames @('Foo') -RemoteNames @('foo'))
    Test-Check 'catalog: local spelling wins for a case-insensitive duplicate' ($cat2.Count -eq 1 -and [string]$cat2[0] -eq 'Foo') ('count=' + $cat2.Count + ' names=' + ($cat2 -join ','))
    $cat3 = @(Get-BranchCatalogNames -LocalNames @() -RemoteNames @('beta', 'beta'))
    Test-Check 'catalog: duplicate remote names are deduped' ($cat3.Count -eq 1 -and [string]$cat3[0] -eq 'beta') ('count=' + $cat3.Count + ' names=' + ($cat3 -join ','))
    $cat4 = @(Get-BranchCatalogNames -LocalNames @('a', 'a') -RemoteNames @())
    Test-Check 'catalog: duplicate local names are deduped' ($cat4.Count -eq 1 -and [string]$cat4[0] -eq 'a')
    Test-Check 'catalog: empty inputs yield no names' (@(Get-BranchCatalogNames -LocalNames @() -RemoteNames @()).Count -eq 0)
    $cat5 = @(Get-BranchCatalogNames -LocalNames @('zeta', 'Alpha') -RemoteNames @('beta'))
    Test-Check 'catalog: sorted case-insensitively' (($cat5 -join '|') -eq 'Alpha|beta|zeta') (($cat5 -join '|'))
    $cat6 = @(Get-BranchCatalogNames -LocalNames @('feature/x') -RemoteNames @('feature/x', 'feature/y'))
    Test-Check 'catalog: slash names are handled and deduped' (($cat6 -join '|') -eq 'feature/x|feature/y') (($cat6 -join '|'))

    # =======================================================================
    Test-Section 'Repository state detection'
    # =======================================================================
    $stateCase = New-BranchCase 'state'
    $missingRepo = Join-Path $stateCase.Dir 'missing-repo'
    Test-Check "state: missing path is 'missing'" ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $missingRepo) -eq 'missing')
    $emptyRepo = Join-Path $stateCase.Dir 'empty-repo'
    [void](New-Item -ItemType Directory -Path $emptyRepo -Force)
    Test-Check "state: existing empty directory is 'empty'" ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $emptyRepo) -eq 'empty')
    $validRepo = Join-Path $stateCase.Dir 'valid-bare'
    [void](Invoke-FixtureGit -GitArgs @('init', '--bare', '--quiet', $validRepo))
    Test-Check "state: bare repository is 'valid'" ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $validRepo) -eq 'valid')
    $invalidRepo = Join-Path $stateCase.Dir 'nonempty-plain'
    [void](New-Item -ItemType Directory -Path $invalidRepo -Force)
    Set-FixtureFile -Directory $invalidRepo -RelativePath 'keep.txt' -Content 'keep me'
    Test-Check "state: non-empty non-bare directory is 'invalid'" ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $invalidRepo) -eq 'invalid')
    $nonBareRepo = Join-Path $stateCase.Dir 'nonbare-git'
    [void](Invoke-FixtureGit -GitArgs @('init', '--quiet', $nonBareRepo))
    Set-FixtureFile -Directory $nonBareRepo -RelativePath 'keep.txt' -Content 'keep me'
    Test-Check "state: non-bare git working tree is 'invalid'" ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $nonBareRepo) -eq 'invalid')
    $fileRepo = Join-Path $stateCase.Dir 'repo-file'
    [IO.File]::WriteAllText($fileRepo, "not a directory`n")
    Test-Check "state: a file at the path is 'invalid'" ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $fileRepo) -eq 'invalid')

    Test-Check 'Get-LocalBranches: missing repo yields no branches' (@(Get-LocalBranches -GitExe $script:GitExe -BranchRepoPath $missingRepo).Count -eq 0)
    Test-Check 'Get-LocalBranches: empty dir yields no branches' (@(Get-LocalBranches -GitExe $script:GitExe -BranchRepoPath $emptyRepo).Count -eq 0)
    Test-Check 'Get-LocalBranches: non-bare dir yields no branches' (@(Get-LocalBranches -GitExe $script:GitExe -BranchRepoPath $invalidRepo).Count -eq 0)

    # =======================================================================
    Test-Section 'Remote listing and read-only inventory'
    # =======================================================================
    $remoteBranches = @(Get-RemoteBranches -GitExe $script:GitExe -RepoUrl $script:RemoteRepo)
    $remoteNames = @($remoteBranches | ForEach-Object { [string]$_.Name })
    Test-Check 'Get-RemoteBranches: lists all eight remote heads' ($remoteBranches.Count -eq 8) ('count=' + $remoteBranches.Count + ' names=' + ($remoteNames -join ','))
    Test-Check 'Get-RemoteBranches: names are sorted' (($remoteNames -join '|') -eq '2022|beta|delta|feature/x|foo|gamma|rconflict|target') (($remoteNames -join '|'))
    $remoteBeta = @($remoteBranches | Where-Object { $_.Name -eq 'beta' })
    $remoteBetaTip = Get-RefCommit -RepoPath $script:RemoteRepo -Ref 'refs/heads/beta'
    Test-Check 'Get-RemoteBranches: beta commit matches the remote tip' ($remoteBeta.Count -eq 1 -and [string]$remoteBeta[0].Commit -eq $remoteBetaTip)
    Test-Check 'Get-RemoteBranches: beta short is 8 characters of the commit' ($remoteBeta.Count -eq 1 -and [string]$remoteBeta[0].Short -eq $remoteBetaTip.Substring(0, 8))
    Test-Check 'Get-RemoteBranches: slash branch feature/x is listed' (@($remoteBranches | Where-Object { $_.Name -eq 'feature/x' }).Count -eq 1)

    $remoteFail = Invoke-Catch { Get-RemoteBranches -GitExe $script:GitExe -RepoUrl (Join-Path $stateCase.Dir 'no-such-remote') }
    Test-Check 'Get-RemoteBranches: unreachable remote throws' $remoteFail.Threw
    Test-Check 'Get-RemoteBranches: unreachable remote error has ExitCode 4' ($remoteFail.Threw -and $remoteFail.ExitCode -eq 4) (Get-ThrowDetail $remoteFail)
    Test-Check 'Get-RemoteBranches: unreachable remote error names the URL' ($remoteFail.Threw -and $remoteFail.Message -match 'cannot list remote branches') (Get-ShortText $remoteFail.Message)
    Test-Check 'Get-RemoteBranches: unreachable remote error has hints' (@($remoteFail.Hints).Count -ge 1)
    $invMissing = Get-BranchInventory -GitExe $script:GitExe -BranchRepoPath $missingRepo -RepoUrl $script:RemoteRepo
    Test-Check 'inventory: missing branch repo reports BranchRepoExists false' ($invMissing.BranchRepoExists -eq $false)
    Test-Check 'inventory: missing branch repo reports the path' ([string]$invMissing.BranchRepo -eq $missingRepo) ([string]$invMissing.BranchRepo)
    Test-Check 'inventory: missing branch repo has no local branches' (@($invMissing.Local).Count -eq 0)
    Test-Check 'inventory: missing branch repo still lists remote branches' (@($invMissing.Remote).Count -eq 8) ('count=' + @($invMissing.Remote).Count)
    Test-Check 'inventory: missing branch repo has no RemoteError' ([string]$invMissing.RemoteError -eq '')
    Test-Check 'inventory: listing does not create the branch repo' (-not (Test-Path -LiteralPath $missingRepo))

    $invEmpty = Get-BranchInventory -GitExe $script:GitExe -BranchRepoPath $emptyRepo -RepoUrl $script:RemoteRepo
    Test-Check 'inventory: empty branch repo dir reports BranchRepoExists false' ($invEmpty.BranchRepoExists -eq $false)
    Test-Check 'inventory: empty branch repo dir has no local branches' (@($invEmpty.Local).Count -eq 0)
    Test-Check 'inventory: empty branch repo dir is left untouched (still empty)' (@(Get-ChildItem -LiteralPath $emptyRepo -Force).Count -eq 0)
    Test-Check 'inventory: empty branch repo dir still lists remote branches' (@($invEmpty.Remote).Count -eq 8)

    $invCase = New-BranchCase 'inventory'
    $invCreate = Invoke-LibCreate -Case $invCase -Name 'inv-one' -From '2022'
    Add-LocalCommit -BranchRepo $invCase.BranchRepo -Branch 'inv-one' -FilePath 'inv-one.txt' -Content 'inventory local content' -Message 'inventory local subject'
    $inv = Get-BranchInventory -GitExe $script:GitExe -BranchRepoPath $invCase.BranchRepo -RepoUrl $invCase.RemoteUrl
    Test-Check 'inventory: valid branch repo reports BranchRepoExists true' ($inv.BranchRepoExists -eq $true)
    $invLocal = @($inv.Local)
    Test-Check 'inventory: local branch is listed with its subject' ($invLocal.Count -eq 1 -and [string]$invLocal[0].Name -eq 'inv-one' -and [string]$invLocal[0].Subject -eq 'inventory local subject') ('count=' + $invLocal.Count)
    Test-Check 'inventory: local short is 8 characters' ($invLocal.Count -eq 1 -and [string]$invLocal[0].Short -eq ([string]$invLocal[0].Commit).Substring(0, 8))
    Test-Check 'inventory: remote branches are still listed' (@($inv.Remote).Count -eq 8)
    Test-Check 'inventory: RemoteError is empty when the remote works' ([string]$inv.RemoteError -eq '')

    $invOffline = Get-BranchInventory -GitExe $script:GitExe -BranchRepoPath $invCase.BranchRepo -RepoUrl $invCase.OfflineUrl
    Test-Check 'inventory: remote failure is tolerated (no throw, RemoteError set)' ([string]$invOffline.RemoteError -ne '')
    Test-Check 'inventory: remote failure returns no remote branches' (@($invOffline.Remote).Count -eq 0)
    Test-Check 'inventory: remote failure still returns local branches' (@($invOffline.Local).Count -eq 1 -and [string]@($invOffline.Local)[0].Name -eq 'inv-one')
    Test-Check 'inventory: remote failure keeps BranchRepoExists true' ($invOffline.BranchRepoExists -eq $true)

    $invNoUrl = Get-BranchInventory -GitExe $script:GitExe -BranchRepoPath $invCase.BranchRepo -RepoUrl ''
    Test-Check 'inventory: empty RepoUrl is reported in RemoteError, not thrown' ([string]$invNoUrl.RemoteError -ne '' -and @($invNoUrl.Remote).Count -eq 0 -and @($invNoUrl.Local).Count -eq 1)

    $invInvalid = Get-BranchInventory -GitExe $script:GitExe -BranchRepoPath $invalidRepo -RepoUrl $script:RemoteRepo
    Test-Check 'inventory: non-bare path reports BranchRepoExists false and no locals' ($invInvalid.BranchRepoExists -eq $false -and @($invInvalid.Local).Count -eq 0)
    Test-Check 'inventory: non-bare path still lists remote branches' (@($invInvalid.Remote).Count -eq 8)

    # =======================================================================
    Test-Section 'Initialize-BranchRepository'
    # =======================================================================
    $initCase = New-BranchCase 'init'
    $initPath = $initCase.BranchRepo
    $initResult = Initialize-BranchRepository -GitExe $script:GitExe -BranchRepoPath $initPath -RepoUrl $initCase.RemoteUrl
    Test-Check 'init: returns the branch repo path' ([IO.Path]::GetFullPath([string]$initResult) -eq [IO.Path]::GetFullPath($initPath)) ([string]$initResult)
    Test-Check 'init: missing path becomes a valid branch repo' ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $initPath) -eq 'valid')
    Test-Check 'init: created repository is bare' ((Get-GitText -RepoPath $initPath -GitArgs @('rev-parse', '--is-bare-repository')) -eq 'true')
    Test-Check 'init: core.autocrlf is false' ((Get-GitText -RepoPath $initPath -GitArgs @('config', '--get', 'core.autocrlf')) -eq 'false')
    Test-Check 'init: core.longpaths is true' ((Get-GitText -RepoPath $initPath -GitArgs @('config', '--get', 'core.longpaths')) -eq 'true')
    Test-Check 'init: origin URL is the source repository URL' ((Get-GitText -RepoPath $initPath -GitArgs @('remote', 'get-url', 'origin')) -eq $initCase.RemoteUrl)
    Test-Check 'init: only the origin remote exists' ((Get-GitText -RepoPath $initPath -GitArgs @('remote')) -eq 'origin')

    $emptyInPlace = Join-Path $initCase.Dir 'empty-in-place'
    [void](New-Item -ItemType Directory -Path $emptyInPlace -Force)
    $emptyInitResult = Initialize-BranchRepository -GitExe $script:GitExe -BranchRepoPath $emptyInPlace -RepoUrl $initCase.RemoteUrl
    Test-Check 'init: existing empty directory is initialised in place' ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $emptyInPlace) -eq 'valid' -and (Test-Path -LiteralPath (Join-Path $emptyInPlace 'HEAD')) -and (Test-Path -LiteralPath (Join-Path $emptyInPlace 'config')) -and -not (Test-Path -LiteralPath (Join-Path $emptyInPlace 'empty-in-place'))) ([string]$emptyInitResult)
    Test-Check 'init: empty-dir repo is bare with the configured origin' ((Get-GitText -RepoPath $emptyInPlace -GitArgs @('rev-parse', '--is-bare-repository')) -eq 'true' -and (Get-GitText -RepoPath $emptyInPlace -GitArgs @('remote', 'get-url', 'origin')) -eq $initCase.RemoteUrl)

    $refuseDir = Join-Path $initCase.Dir 'nonempty-refuse'
    [void](New-Item -ItemType Directory -Path $refuseDir -Force)
    Set-FixtureFile -Directory $refuseDir -RelativePath 'keep.txt' -Content 'keep me'
    $refuseInit = Invoke-Catch { Initialize-BranchRepository -GitExe $script:GitExe -BranchRepoPath $refuseDir -RepoUrl $initCase.RemoteUrl }
    Test-Check 'init: non-empty non-bare directory is refused' $refuseInit.Threw
    Test-Check 'init: non-empty non-bare refusal has ExitCode 4' ($refuseInit.Threw -and $refuseInit.ExitCode -eq 4) (Get-ThrowDetail $refuseInit)
    Test-Check 'init: non-empty non-bare refusal says it is not a bare git repository' ($refuseInit.Threw -and $refuseInit.Message -match 'not a bare git repository') (Get-ShortText $refuseInit.Message)
    Test-Check 'init: non-empty non-bare refusal has hints' (@($refuseInit.Hints).Count -ge 1)
    Test-Check 'init: non-empty non-bare refusal leaves the existing file alone' ((Get-Content -LiteralPath (Join-Path $refuseDir 'keep.txt') -Raw).Trim() -eq 'keep me')

    $refuseGit = Join-Path $initCase.Dir 'nonbare-git-refuse'
    [void](Invoke-FixtureGit -GitArgs @('init', '--quiet', $refuseGit))
    Set-FixtureFile -Directory $refuseGit -RelativePath 'keep.txt' -Content 'keep me'
    $refuseGitInit = Invoke-Catch { Initialize-BranchRepository -GitExe $script:GitExe -BranchRepoPath $refuseGit -RepoUrl $initCase.RemoteUrl }
    Test-Check 'init: non-bare git working tree is refused with ExitCode 4' ($refuseGitInit.Threw -and $refuseGitInit.ExitCode -eq 4 -and $refuseGitInit.Message -match 'not a bare git repository') (Get-ThrowDetail $refuseGitInit)
    Test-Check 'init: refusing a non-bare tree leaves it a non-bare working tree' ((Get-GitText -RepoPath $refuseGit -GitArgs @('rev-parse', '--is-bare-repository')) -eq 'false' -and (Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $refuseGit) -eq 'invalid')

    $refuseFile = Join-Path $initCase.Dir 'file-refuse'
    [IO.File]::WriteAllText($refuseFile, "i am a file`n")
    $refuseFileInit = Invoke-Catch { Initialize-BranchRepository -GitExe $script:GitExe -BranchRepoPath $refuseFile -RepoUrl $initCase.RemoteUrl }
    Test-Check 'init: a file at the branch repo path is refused with ExitCode 4' ($refuseFileInit.Threw -and $refuseFileInit.ExitCode -eq 4 -and $refuseFileInit.Message -match 'not a bare git repository') (Get-ThrowDetail $refuseFileInit)
    Test-Check 'init: refusing a file leaves the file untouched' ((Get-Content -LiteralPath $refuseFile -Raw).Trim() -eq 'i am a file')

    # origin add/update on an existing repository
    $originCase = New-BranchCase 'origin'
    $originPath = $originCase.BranchRepo
    [void](Initialize-BranchRepository -GitExe $script:GitExe -BranchRepoPath $originPath -RepoUrl $originCase.RemoteUrl)
    Test-Check 'init origin: added when the repository is new' ((Get-GitText -RepoPath $originPath -GitArgs @('remote', 'get-url', 'origin')) -eq $originCase.RemoteUrl)
    [void](Initialize-BranchRepository -GitExe $script:GitExe -BranchRepoPath $originPath -RepoUrl $originCase.RemoteUrl)
    Test-Check 'init origin: re-initialising with the same URL is idempotent' ((Get-GitText -RepoPath $originPath -GitArgs @('remote', 'get-url', 'origin')) -eq $originCase.RemoteUrl -and (Get-GitText -RepoPath $originPath -GitArgs @('remote')) -eq 'origin')
    $otherUrl = Join-Path $originCase.Dir 'other-upstream.git'
    [void](Initialize-BranchRepository -GitExe $script:GitExe -BranchRepoPath $originPath -RepoUrl $otherUrl)
    Test-Check 'init origin: URL change updates origin' ((Get-GitText -RepoPath $originPath -GitArgs @('remote', 'get-url', 'origin')) -eq $otherUrl) (Get-GitText -RepoPath $originPath -GitArgs @('remote', 'get-url', 'origin'))
    Test-Check 'init origin: updating origin does not add a second remote' ((Get-GitText -RepoPath $originPath -GitArgs @('remote')) -eq 'origin')
    [void](Initialize-BranchRepository -GitExe $script:GitExe -BranchRepoPath $originPath -RepoUrl $originCase.RemoteUrl)
    Test-Check 'init origin: URL change back restores the original origin' ((Get-GitText -RepoPath $originPath -GitArgs @('remote', 'get-url', 'origin')) -eq $originCase.RemoteUrl)

    # =======================================================================
    Test-Section 'Create local branch: remote base, local base, origin/ base'
    # =======================================================================
    $remote2022Tip = Get-RefCommit -RepoPath $script:RemoteRepo -Ref 'refs/heads/2022'
    $remoteBetaTip = Get-RefCommit -RepoPath $script:RemoteRepo -Ref 'refs/heads/beta'
    $remoteFeatureXTip = Get-RefCommit -RepoPath $script:RemoteRepo -Ref 'refs/heads/feature/x'
    $createCase = New-BranchCase 'create-basic'

    $resRemote = Invoke-LibCreate -Case $createCase -Name 'from-remote' -From '2022'
    Test-Check 'create from remote base: name/base/base-kind/base-commit/tip returned' ([string]$resRemote.Name -eq 'from-remote' -and [string]$resRemote.Base -eq '2022' -and [string]$resRemote.BaseKind -eq 'remote' -and [string]$resRemote.BaseCommit -eq $remote2022Tip -and [string]$resRemote.Tip -eq $remote2022Tip) ('base=' + [string]$resRemote.Base + ' kind=' + [string]$resRemote.BaseKind + ' tip=' + [string]$resRemote.Tip)
    Test-Check 'create from remote base: branch tip equals remote 2022' ((Get-BranchTip -RepoPath $createCase.BranchRepo -Branch 'from-remote') -eq $remote2022Tip)
    Test-Check 'create from remote base: base content present' ((Get-BranchFile -RepoPath $createCase.BranchRepo -Branch 'from-remote' -FilePath 'base.txt') -eq 'base content' -and (Get-BranchFile -RepoPath $createCase.BranchRepo -Branch 'from-remote' -FilePath 'shared.txt') -eq 'base')
    Test-Check 'create from remote base: remote 2022 was fetched into refs/remotes/origin/2022' ((Get-RefCommit -RepoPath $createCase.BranchRepo -Ref 'refs/remotes/origin/2022') -eq $remote2022Tip)
    Test-Check 'create from remote base: no merge sources merged/up-to-date, no warnings' (@($resRemote.Merged).Count -eq 0 -and @($resRemote.UpToDate).Count -eq 0 -and @($resRemote.Warnings).Count -eq 0)
    Test-NoUpstream -Label 'create from remote base' -RepoPath $createCase.BranchRepo -Branch 'from-remote'
    Test-Check 'create from remote base: no branch.<name>.remote config' ((Get-GitText -RepoPath $createCase.BranchRepo -GitArgs @('config', '--get', 'branch.from-remote.remote')) -eq '')
    Test-Check 'create from remote base: no branch.<name>.merge config' ((Get-GitText -RepoPath $createCase.BranchRepo -GitArgs @('config', '--get', 'branch.from-remote.merge')) -eq '')
    Test-OriginUnchanged -Label 'create from remote base'
    Assert-MergeCleanup -Label 'create from remote base' -Case $createCase

    Add-LocalBranchAt -BranchRepo $createCase.BranchRepo -Branch 'base-local' -Ref 'refs/heads/from-remote'
    Add-LocalCommit -BranchRepo $createCase.BranchRepo -Branch 'base-local' -FilePath 'local-base.txt' -Content 'local base content' -Message 'local base commit'
    $baseLocalTip = Get-BranchTip -RepoPath $createCase.BranchRepo -Branch 'base-local'
    $resLocal = Invoke-LibCreate -Case $createCase -Name 'from-local' -From 'base-local'
    Test-Check 'create from local base: local base resolved' ([string]$resLocal.Base -eq 'base-local' -and [string]$resLocal.BaseKind -eq 'local' -and [string]$resLocal.BaseCommit -eq $baseLocalTip -and [string]$resLocal.Tip -eq $baseLocalTip) ('base=' + [string]$resLocal.Base + ' kind=' + [string]$resLocal.BaseKind + ' tip=' + [string]$resLocal.Tip)
    Test-Check 'create from local base: branch tip equals the local base tip' ((Get-BranchTip -RepoPath $createCase.BranchRepo -Branch 'from-local') -eq $baseLocalTip)
    Test-Check 'create from local base: local base content present' ((Get-BranchFile -RepoPath $createCase.BranchRepo -Branch 'from-local' -FilePath 'local-base.txt') -eq 'local base content' -and (Get-BranchFile -RepoPath $createCase.BranchRepo -Branch 'from-local' -FilePath 'base.txt') -eq 'base content')
    Test-NoUpstream -Label 'create from local base' -RepoPath $createCase.BranchRepo -Branch 'from-local'
    Test-OriginUnchanged -Label 'create from local base'

    # A local branch with the same name as a remote branch: plain NAME resolves
    # to the local branch, origin/NAME forces the remote one.
    Add-LocalBranchAt -BranchRepo $createCase.BranchRepo -Branch '2022' -Ref 'refs/heads/from-remote'
    Add-LocalCommit -BranchRepo $createCase.BranchRepo -Branch '2022' -FilePath 'local-2022.txt' -Content 'local 2022 content' -Message 'local 2022 commit'
    $local2022Tip = Get-BranchTip -RepoPath $createCase.BranchRepo -Branch '2022'
    Test-Check 'fixture: local 2022 and remote 2022 diverge' ($local2022Tip -ne $remote2022Tip)
    $resPlain = Invoke-LibCreate -Case $createCase -Name 'plain-base' -From '2022'
    Test-Check "create -Base 2022: local branch wins over remote 2022" ([string]$resPlain.BaseKind -eq 'local' -and [string]$resPlain.BaseCommit -eq $local2022Tip -and [string]$resPlain.Base -eq '2022') ('kind=' + [string]$resPlain.BaseKind + ' base=' + [string]$resPlain.Base + ' commit=' + [string]$resPlain.BaseCommit)
    Test-Check 'create -Base 2022 (local wins): local-only file present' ((Get-BranchFile -RepoPath $createCase.BranchRepo -Branch 'plain-base' -FilePath 'local-2022.txt') -eq 'local 2022 content')
    $resOrigin = Invoke-LibCreate -Case $createCase -Name 'origin-base' -From 'origin/2022'
    Test-Check 'create -Base origin/2022: forces the remote branch' ([string]$resOrigin.BaseKind -eq 'remote' -and [string]$resOrigin.BaseCommit -eq $remote2022Tip -and [string]$resOrigin.Base -eq '2022') ('kind=' + [string]$resOrigin.BaseKind + ' base=' + [string]$resOrigin.Base + ' commit=' + [string]$resOrigin.BaseCommit)
    Test-Check 'create -Base origin/2022: remote content only (no local-only file)' ((Get-BranchFile -RepoPath $createCase.BranchRepo -Branch 'origin-base' -FilePath 'base.txt') -eq 'base content' -and (Get-BranchFile -RepoPath $createCase.BranchRepo -Branch 'origin-base' -FilePath 'local-2022.txt') -eq '')
    Test-Check 'create -Base origin/2022: refs/remotes/origin/2022 is the remote tip' ((Get-RefCommit -RepoPath $createCase.BranchRepo -Ref 'refs/remotes/origin/2022') -eq $remote2022Tip)

    $resBetaBase = Invoke-LibCreate -Case $createCase -Name 'beta-base' -From 'origin/beta'
    Test-Check 'create -Base origin/beta: remote base resolved and fetched on demand' ([string]$resBetaBase.BaseKind -eq 'remote' -and [string]$resBetaBase.Base -eq 'beta' -and [string]$resBetaBase.BaseCommit -eq $remoteBetaTip -and (Get-RefCommit -RepoPath $createCase.BranchRepo -Ref 'refs/remotes/origin/beta') -eq $remoteBetaTip)
    Test-Check 'create -Base origin/beta: beta content present' ((Get-BranchFile -RepoPath $createCase.BranchRepo -Branch 'beta-base' -FilePath 'beta.txt') -eq 'beta content')

    $resSlashBase = Invoke-LibCreate -Case $createCase -Name 'from-feature-x' -From 'feature/x'
    Test-Check 'create from a remote slash base (feature/x)' ([string]$resSlashBase.BaseKind -eq 'remote' -and [string]$resSlashBase.Base -eq 'feature/x' -and [string]$resSlashBase.BaseCommit -eq $remoteFeatureXTip)
    Test-Check 'create from a remote slash base: feature x content present' ((Get-BranchFile -RepoPath $createCase.BranchRepo -Branch 'from-feature-x' -FilePath 'feature-x.txt') -eq 'feature x content')
    Test-OriginUnchanged -Label 'create base variants'
    Assert-MergeCleanup -Label 'create base variants' -Case $createCase

    # =======================================================================
    Test-Section 'Create refusals: duplicate names (case-insensitive), remote collisions'
    # =======================================================================
    $localRefsBefore = (Get-LocalRefsText -RepoPath $createCase.BranchRepo)
    $dupLocal = Invoke-Catch { Invoke-LibCreate -Case $createCase -Name 'from-remote' -From '2022' }
    Test-Check 'duplicate local name is refused with ExitCode 2' ($dupLocal.Threw -and $dupLocal.ExitCode -eq 2) (Get-ThrowDetail $dupLocal)
    Test-Check 'duplicate local name error says the local branch already exists' ($dupLocal.Threw -and $dupLocal.Message -match "local branch 'from-remote' already exists") (Get-ShortText $dupLocal.Message)
    Test-Check 'duplicate local name refusal has hints' (@($dupLocal.Hints).Count -ge 1)
    $dupLocalUpper = Invoke-Catch { Invoke-LibCreate -Case $createCase -Name 'FROM-REMOTE' -From '2022' }
    Test-Check 'duplicate local name is refused case-insensitively (FROM-REMOTE)' ($dupLocalUpper.Threw -and $dupLocalUpper.ExitCode -eq 2 -and $dupLocalUpper.Message -match "local branch 'FROM-REMOTE' already exists") (Get-ThrowDetail $dupLocalUpper)
    Test-Check 'case-variant duplicate creates no new ref' ((Get-RefCommit -RepoPath $createCase.BranchRepo -Ref 'refs/heads/FROM-REMOTE') -eq '')
    Test-Check 'duplicate local refusals leave local refs unchanged' ((Get-LocalRefsText -RepoPath $createCase.BranchRepo) -eq $localRefsBefore)

    $dupRemote = Invoke-Catch { Invoke-LibCreate -Case $createCase -Name 'beta' -From '2022' }
    Test-Check 'duplicate remote name is refused with ExitCode 2' ($dupRemote.Threw -and $dupRemote.ExitCode -eq 2) (Get-ThrowDetail $dupRemote)
    Test-Check 'duplicate remote name error says the remote branch already exists' ($dupRemote.Threw -and $dupRemote.Message -match "a remote branch named 'beta' already exists") (Get-ShortText $dupRemote.Message)
    Test-Check 'duplicate remote name refusal has hints' (@($dupRemote.Hints).Count -ge 1)
    Test-Check 'duplicate remote name creates no local branch' ((Get-RefCommit -RepoPath $createCase.BranchRepo -Ref 'refs/heads/beta') -eq '')
    $dupRemoteUpper = Invoke-Catch { Invoke-LibCreate -Case $createCase -Name 'BETA' -From '2022' }
    Test-Check 'duplicate remote name is refused case-insensitively (BETA shadows remote beta)' ($dupRemoteUpper.Threw -and $dupRemoteUpper.ExitCode -eq 2) (Get-ThrowDetail $dupRemoteUpper)
    Test-Check 'duplicate remote name (case variant) error names BETA' ($dupRemoteUpper.Threw -and $dupRemoteUpper.Message -match "a remote branch named 'BETA' already exists") (Get-ShortText $dupRemoteUpper.Message)
    Test-Check 'case-variant remote duplicate creates no local BETA ref' ((Get-RefCommit -RepoPath $createCase.BranchRepo -Ref 'refs/heads/BETA') -eq '')
    Test-Check 'duplicate remote refusals leave local refs unchanged' ((Get-LocalRefsText -RepoPath $createCase.BranchRepo) -eq $localRefsBefore)
    Test-OriginUnchanged -Label 'duplicate-name refusals'

    # =======================================================================
    Test-Section 'Create refusals: hierarchy collisions'
    # =======================================================================
    $hierCase = New-BranchCase 'create-hierarchy'
    [void](Invoke-LibCreate -Case $hierCase -Name 'hier' -From '2022')
    [void](Invoke-LibCreate -Case $hierCase -Name 'sibling/a' -From '2022')
    [void](Invoke-LibCreate -Case $hierCase -Name 'sibling/b' -From '2022')
    [void](Invoke-LibCreate -Case $hierCase -Name 'Mixed' -From '2022')
    Test-Check 'fixture: sibling branches under sibling/ can coexist' ((Get-RefCommit -RepoPath $hierCase.BranchRepo -Ref 'refs/heads/sibling/a') -ne '' -and (Get-RefCommit -RepoPath $hierCase.BranchRepo -Ref 'refs/heads/sibling/b') -ne '')
    $hierRefsBefore = (Get-LocalRefsText -RepoPath $hierCase.BranchRepo)
    $hierChild = Invoke-Catch { Invoke-LibCreate -Case $hierCase -Name 'hier/child' -From '2022' }
    Test-Check "hierarchy: 'hier/child' under existing 'hier' is refused ExitCode 2" ($hierChild.Threw -and $hierChild.ExitCode -eq 2) (Get-ThrowDetail $hierChild)
    Test-Check 'hierarchy: child refusal explains the hierarchy and names the existing branch' ($hierChild.Threw -and $hierChild.Message -match 'branch names form a hierarchy' -and $hierChild.Message -match "existing local branch 'hier'") (Get-ShortText $hierChild.Message)
    $hierCaseVariant = Invoke-Catch { Invoke-LibCreate -Case $hierCase -Name 'HIER/child2' -From '2022' }
    Test-Check "hierarchy: 'HIER/child2' is refused case-insensitively" ($hierCaseVariant.Threw -and $hierCaseVariant.ExitCode -eq 2 -and $hierCaseVariant.Message -match 'branch names form a hierarchy') (Get-ThrowDetail $hierCaseVariant)
    $hierParent = Invoke-Catch { Invoke-LibCreate -Case $hierCase -Name 'sibling' -From '2022' }
    Test-Check "hierarchy: 'sibling' above existing 'sibling/a' is refused ExitCode 2" ($hierParent.Threw -and $hierParent.ExitCode -eq 2) (Get-ThrowDetail $hierParent)
    Test-Check 'hierarchy: parent refusal explains the hierarchy and names the existing child' ($hierParent.Threw -and $hierParent.Message -match 'branch names form a hierarchy' -and $hierParent.Message -match "existing local branch 'sibling/a'") (Get-ShortText $hierParent.Message)
    Test-Check 'hierarchy refusal has hints' (@($hierParent.Hints).Count -ge 1)
    $hierMixed = Invoke-Catch { Invoke-LibCreate -Case $hierCase -Name 'mixed/sub' -From '2022' }
    Test-Check "hierarchy: 'mixed/sub' conflicts with existing 'Mixed' case-insensitively" ($hierMixed.Threw -and $hierMixed.ExitCode -eq 2 -and $hierMixed.Message -match "existing local branch 'Mixed'") (Get-ThrowDetail $hierMixed)
    $hierDup = Invoke-Catch { Invoke-LibCreate -Case $hierCase -Name 'MIXED' -From '2022' }
    Test-Check "hierarchy case: 'MIXED' is a duplicate of 'Mixed' (ExitCode 2)" ($hierDup.Threw -and $hierDup.ExitCode -eq 2 -and $hierDup.Message -match 'already exists') (Get-ThrowDetail $hierDup)
    $hierNames = @(Get-LocalBranchNames -RepoPath $hierCase.BranchRepo)
    Test-Check 'hierarchy refusals create none of the refused branches' ((Get-RefCommit -RepoPath $hierCase.BranchRepo -Ref 'refs/heads/hier/child') -eq '' -and (Get-RefCommit -RepoPath $hierCase.BranchRepo -Ref 'refs/heads/HIER/child2') -eq '' -and (Get-RefCommit -RepoPath $hierCase.BranchRepo -Ref 'refs/heads/sibling') -eq '' -and (Get-RefCommit -RepoPath $hierCase.BranchRepo -Ref 'refs/heads/mixed/sub') -eq '' -and (Get-RefCommit -RepoPath $hierCase.BranchRepo -Ref 'refs/heads/MIXED') -eq '') (($hierNames -join ','))
    Test-Check 'hierarchy refusals leave local refs unchanged' ((Get-LocalRefsText -RepoPath $hierCase.BranchRepo) -eq $hierRefsBefore)
    Test-OriginUnchanged -Label 'hierarchy refusals'
    Assert-MergeCleanup -Label 'hierarchy refusals' -Case $hierCase

    # =======================================================================
    Test-Section 'Create refusals: invalid names and missing/invalid base'
    # =======================================================================
    $invalidCase = New-BranchCase 'create-invalid'
    $badCreateNames = @('-bad', '.bad', '/bad', 'bad/', 'bad.', 'bad..x', 'bad.lock', 'bad/foo.lock', 'HEAD', 'a b', 'bad@{x', 'bad~x', 'bad:x', 'bad//x')
    $invalidNamesOk = $true
    $invalidNameDetail = @()
    foreach ($badName in $badCreateNames) {
        $attempt = Invoke-Catch { Invoke-LibCreate -Case $invalidCase -Name $badName -From '2022' }
        if (-not ($attempt.Threw -and $attempt.ExitCode -eq 2 -and $attempt.Message -match 'invalid branch name')) {
            $invalidNamesOk = $false
            $invalidNameDetail += ($badName + ' => ' + (Get-ThrowDetail $attempt))
        }
    }
    Test-Check 'invalid branch names are all refused with ExitCode 2' $invalidNamesOk (($invalidNameDetail | Select-Object -First 3) -join ' ; ')
    Test-Check 'invalid names do not create the branch repository' (-not (Test-Path -LiteralPath $invalidCase.BranchRepo))
    $longAttempt = Invoke-Catch { Invoke-LibCreate -Case $invalidCase -Name ('x' * 101) -From '2022' }
    Test-Check 'a 101-character name is refused with ExitCode 2' ($longAttempt.Threw -and $longAttempt.ExitCode -eq 2 -and $longAttempt.Message -match 'invalid branch name') (Get-ThrowDetail $longAttempt)
    Test-Check 'invalid-name refusal carries hints' (@($longAttempt.Hints).Count -ge 1)

    $badBaseCase = New-BranchCase 'create-badbase'
    $badBase = Invoke-Catch { Invoke-LibCreate -Case $badBaseCase -Name 'base-refused' -From '-bad' }
    Test-Check 'an invalid base name is refused with ExitCode 2' ($badBase.Threw -and $badBase.ExitCode -eq 2 -and $badBase.Message -match 'invalid branch name') (Get-ThrowDetail $badBase)
    Test-Check 'an invalid base creates no branch' ((Get-RefCommit -RepoPath $badBaseCase.BranchRepo -Ref 'refs/heads/base-refused') -eq '')
    Test-OriginUnchanged -Label 'invalid base'

    $missingBaseCase = New-BranchCase 'create-missing-base'
    $missingBase = Invoke-Catch { Invoke-LibCreate -Case $missingBaseCase -Name 'nobase' -From 'no-such-base' }
    Test-Check 'a missing base is refused with ExitCode 4' ($missingBase.Threw -and $missingBase.ExitCode -eq 4) (Get-ThrowDetail $missingBase)
    Test-Check 'missing base error says the branch was not found' ($missingBase.Threw -and $missingBase.Message -match "branch 'no-such-base' was not found" -and $missingBase.Message -match 'could not be fetched') (Get-ShortText $missingBase.Message)
    Test-Check 'missing base error has hints including git output' (@($missingBase.Hints).Count -ge 1 -and (Get-ThrownHintText $missingBase) -match 'git said:')
    Test-Check 'a missing base creates no new branch' ((Get-RefCommit -RepoPath $missingBaseCase.BranchRepo -Ref 'refs/heads/nobase') -eq '')
    Test-OriginUnchanged -Label 'missing base'
    $missingOriginBase = Invoke-Catch { Invoke-LibCreate -Case $missingBaseCase -Name 'nobase2' -From 'origin/no-such-remote' }
    Test-Check 'a missing origin/ base is refused with ExitCode 4' ($missingOriginBase.Threw -and $missingOriginBase.ExitCode -eq 4 -and $missingOriginBase.Message -match "branch 'no-such-remote' was not found") (Get-ThrowDetail $missingOriginBase)
    Test-Check 'a missing origin/ base creates no new branch' ((Get-RefCommit -RepoPath $missingBaseCase.BranchRepo -Ref 'refs/heads/nobase2') -eq '')
    $noUrlCreate = Invoke-Catch { Invoke-LibCreate -Case $missingBaseCase -Name 'nourl' -From '2022' -RepoUrl '' }
    Test-Check 'a remote base with an empty RepoUrl fails clearly (ExitCode 4)' ($noUrlCreate.Threw -and $noUrlCreate.ExitCode -eq 4 -and $noUrlCreate.Message -match "no source repository URL is configured for remote branch '2022'") (Get-ThrowDetail $noUrlCreate)
    Test-Check 'an empty-RepoUrl create creates no new branch' ((Get-RefCommit -RepoPath $missingBaseCase.BranchRepo -Ref 'refs/heads/nourl') -eq '')
    Test-OriginUnchanged -Label 'missing base variants'
    Assert-MergeCleanup -Label 'missing base refusals' -Case $missingBaseCase

    # =======================================================================
    Test-Section 'Create: offline remote + local base, local base only, slash names, lock'
    # =======================================================================
    $offlineCase = New-BranchCase 'create-offline'
    [void](Invoke-LibCreate -Case $offlineCase -Name 'offline-base' -From '2022')
    Add-LocalCommit -BranchRepo $offlineCase.BranchRepo -Branch 'offline-base' -FilePath 'offline-base.txt' -Content 'offline base content' -Message 'offline base commit'
    $offlineBaseTip = Get-BranchTip -RepoPath $offlineCase.BranchRepo -Branch 'offline-base'
    $offlineRes = Invoke-LibCreate -Case $offlineCase -Name 'offline-child' -From 'offline-base' -RepoUrl $offlineCase.OfflineUrl
    Test-Check 'offline remote + local base: branch is created' ([string]$offlineRes.Name -eq 'offline-child' -and (Get-BranchTip -RepoPath $offlineCase.BranchRepo -Branch 'offline-child') -eq $offlineBaseTip) ('tip=' + [string]$offlineRes.Tip + ' base=' + [string]$offlineRes.BaseCommit + ' expected=' + $offlineBaseTip)
    Test-Check 'offline remote + local base: base kind is local' ([string]$offlineRes.BaseKind -eq 'local' -and [string]$offlineRes.Base -eq 'offline-base')
    Test-Check 'offline remote + local base: warns that the remote name collision check could not run' (@($offlineRes.Warnings).Count -ge 1 -and ((@($offlineRes.Warnings) -join ' ') -match "could not check whether a remote branch named 'offline-child' exists")) ('warnings=' + (@($offlineRes.Warnings) -join ' | '))
    Test-Check 'offline remote + local base: local base content present' ((Get-BranchFile -RepoPath $offlineCase.BranchRepo -Branch 'offline-child' -FilePath 'offline-base.txt') -eq 'offline base content')
    $emptyUrlRes = Invoke-LibCreate -Case $offlineCase -Name 'empty-url-child' -From 'offline-base' -RepoUrl ''
    Test-Check 'empty RepoUrl + local base: branch is created with a warning' ([string]$emptyUrlRes.Name -eq 'empty-url-child' -and @($emptyUrlRes.Warnings).Count -ge 1 -and ((@($emptyUrlRes.Warnings) -join ' ') -match 'source repository URL is empty')) ('warnings=' + (@($emptyUrlRes.Warnings) -join ' | '))
    Test-Check 'empty RepoUrl + local base: base is resolved locally' ([string]$emptyUrlRes.BaseKind -eq 'local' -and [string]$emptyUrlRes.BaseCommit -eq $offlineBaseTip)
    Test-OriginUnchanged -Label 'offline create'
    Assert-MergeCleanup -Label 'offline create' -Case $offlineCase

    $slashCase = New-BranchCase 'create-slash'
    $slashRes = Invoke-LibCreate -Case $slashCase -Name 'feature/win-test' -From 'feature/x'
    Test-Check 'slash names: creating feature/win-test from remote feature/x works' ([string]$slashRes.Name -eq 'feature/win-test' -and [string]$slashRes.BaseKind -eq 'remote' -and [string]$slashRes.Base -eq 'feature/x' -and (Get-BranchTip -RepoPath $slashCase.BranchRepo -Branch 'feature/win-test') -eq $remoteFeatureXTip)
    Test-Check 'slash names: refs/heads/feature/win-test exists' ((Get-RefCommit -RepoPath $slashCase.BranchRepo -Ref 'refs/heads/feature/win-test') -eq $remoteFeatureXTip)
    Test-Check 'slash names: content from the slash base present' ((Get-BranchFile -RepoPath $slashCase.BranchRepo -Branch 'feature/win-test' -FilePath 'feature-x.txt') -eq 'feature x content')
    Add-LocalCommit -BranchRepo $slashCase.BranchRepo -Branch 'feature/win-test' -FilePath 'feature-win.txt' -Content 'feature win content' -Message 'feature win commit'
    $slashTip = Get-BranchTip -RepoPath $slashCase.BranchRepo -Branch 'feature/win-test'
    $nestedRes = Invoke-LibCreate -Case $slashCase -Name 'team/feature/one' -From '2022'
    $siblingRes = Invoke-LibCreate -Case $slashCase -Name 'team/feature/two' -From '2022'
    Test-Check 'slash names: nested sibling branches can both be created' ([string]$nestedRes.Name -eq 'team/feature/one' -and [string]$siblingRes.Name -eq 'team/feature/two' -and (Get-BranchTip -RepoPath $slashCase.BranchRepo -Branch 'team/feature/one') -eq $remote2022Tip)
    $parentRefused = Invoke-Catch { Invoke-LibCreate -Case $slashCase -Name 'team/feature' -From '2022' }
    Test-Check "slash names: 'team/feature' above existing children is a hierarchy refusal" ($parentRefused.Threw -and $parentRefused.ExitCode -eq 2 -and $parentRefused.Message -match 'branch names form a hierarchy') (Get-ThrowDetail $parentRefused)
    Test-Check 'slash names: refused parent creates no branch' ((Get-RefCommit -RepoPath $slashCase.BranchRepo -Ref 'refs/heads/team/feature') -eq '')
    Test-Check 'slash names: created slash branches keep their content' ((Get-BranchFile -RepoPath $slashCase.BranchRepo -Branch 'feature/win-test' -FilePath 'feature-win.txt') -eq 'feature win content' -and (Get-BranchTip -RepoPath $slashCase.BranchRepo -Branch 'feature/win-test') -eq $slashTip)
    Test-NoUpstream -Label 'slash branch feature/win-test' -RepoPath $slashCase.BranchRepo -Branch 'feature/win-test'
    Test-OriginUnchanged -Label 'slash names'
    Assert-MergeCleanup -Label 'slash names' -Case $slashCase

    $lockCase = New-BranchCase 'create-lock'
    $heldLock = Open-HeldLock -BranchRepoPath $lockCase.BranchRepo
    try {
        $libLocked = Invoke-Catch { Invoke-LibCreate -Case $lockCase -Name 'locked' -From '2022' }
        Test-Check 'lock busy: create throws with ExitCode 75' ($libLocked.Threw -and $libLocked.ExitCode -eq 75) (Get-ThrowDetail $libLocked)
        Test-Check 'lock busy: error says another local branch operation is running and names the lock' ($libLocked.Threw -and $libLocked.Message -match 'another local branch operation is running' -and $libLocked.Message -match 'lock') (Get-ShortText $libLocked.Message)
        Test-Check 'lock busy: error has the wait-and-retry hint' ($libLocked.Threw -and (Get-ThrownHintText $libLocked) -match 'Wait for it to finish') (Get-ThrownHintText $libLocked)
        Test-Check 'lock busy: no branch is created and the branch repo is not initialised' (-not (Test-Path -LiteralPath $lockCase.BranchRepo))
        $opsLocked = Invoke-Ops -Case $lockCase -Operation 'create' -Extra @('-Name', 'locked-ops', '-Base', '2022')
        Test-Check 'lock busy: BranchOps create exits 75' ($opsLocked.ExitCode -eq 75) ('exit=' + $opsLocked.ExitCode + ' output=' + (Get-ShortText $opsLocked.Output))
        Test-Check 'lock busy: BranchOps prints ERROR and the lock message' ($opsLocked.Output -match '(?m)^ERROR: ' -and $opsLocked.Output -match 'another local branch operation is running')
        Test-Check 'lock busy: BranchOps prints the wait hint' ($opsLocked.Output -match '  - Wait for it to finish')
        Test-Check 'lock busy: BranchOps create leaves no branch behind' (-not (Test-Path -LiteralPath $lockCase.BranchRepo))
    } finally {
        $heldLock.Dispose()
    }
    $afterLock = Invoke-Catch { Invoke-LibCreate -Case $lockCase -Name 'after-lock' -From '2022' }
    Test-Check 'lock released: create succeeds after the lock is released' (-not $afterLock.Threw -and [string]$afterLock.Result.Name -eq 'after-lock' -and (Get-BranchTip -RepoPath $lockCase.BranchRepo -Branch 'after-lock') -eq $remote2022Tip) (Get-ThrowDetail $afterLock)
    $afterLockOps = Invoke-Ops -Case $lockCase -Operation 'create' -Extra @('-Name', 'after-lock-ops', '-Base', '2022')
    Test-Check 'lock released: BranchOps create exits 0 after the lock is released' ($afterLockOps.ExitCode -eq 0 -and (Get-BranchTip -RepoPath $lockCase.BranchRepo -Branch 'after-lock-ops') -eq $remote2022Tip) ('exit=' + $afterLockOps.ExitCode + ' output=' + (Get-ShortText $afterLockOps.Output))
    Test-OriginUnchanged -Label 'create lock'
    Assert-MergeCleanup -Label 'create lock' -Case $lockCase

    # =======================================================================
    Test-Section 'Create + merge one step: clean merges, content from all sources'
    # =======================================================================
    $cmCase = New-BranchCase 'create-merge'
    [void](Invoke-LibCreate -Case $cmCase -Name 's1' -From '2022')
    Add-LocalCommit -BranchRepo $cmCase.BranchRepo -Branch 's1' -FilePath 's1.txt' -Content 'from s1' -Message 's1 commit'
    [void](Invoke-LibCreate -Case $cmCase -Name 's2' -From '2022')
    Add-LocalCommit -BranchRepo $cmCase.BranchRepo -Branch 's2' -FilePath 's2.txt' -Content 'from s2' -Message 's2 commit'
    [void](Invoke-LibCreate -Case $cmCase -Name 'c_clean' -From '2022')
    Add-LocalCommit -BranchRepo $cmCase.BranchRepo -Branch 'c_clean' -FilePath 'clean.txt' -Content 'clean content' -Message 'clean commit'
    [void](Invoke-LibCreate -Case $cmCase -Name 'c_a' -From '2022')
    Add-LocalCommit -BranchRepo $cmCase.BranchRepo -Branch 'c_a' -FilePath 'shared.txt' -Content 'A' -Message 'A commit'
    [void](Invoke-LibCreate -Case $cmCase -Name 'c_b' -From '2022')
    Add-LocalCommit -BranchRepo $cmCase.BranchRepo -Branch 'c_b' -FilePath 'shared.txt' -Content 'B' -Message 'B commit'
    [void](Invoke-LibCreate -Case $cmCase -Name 'feature/local' -From '2022')
    Add-LocalCommit -BranchRepo $cmCase.BranchRepo -Branch 'feature/local' -FilePath 'feature-local.txt' -Content 'feature local content' -Message 'feature local commit'
    Add-LocalBranchAt -BranchRepo $cmCase.BranchRepo -Branch 'foo' -Ref $remote2022Tip
    Add-LocalCommit -BranchRepo $cmCase.BranchRepo -Branch 'foo' -FilePath 'local-foo.txt' -Content 'local foo content' -Message 'local foo commit'
    $s1Tip = Get-BranchTip -RepoPath $cmCase.BranchRepo -Branch 's1'
    $cCleanTip = Get-BranchTip -RepoPath $cmCase.BranchRepo -Branch 'c_clean'
    $localFooTip = Get-BranchTip -RepoPath $cmCase.BranchRepo -Branch 'foo'
    $remoteFooTip = Get-RefCommit -RepoPath $script:RemoteRepo -Ref 'refs/heads/foo'
    Test-Check 'fixture: local foo and remote foo diverge' ($localFooTip -ne $remoteFooTip -and $localFooTip -ne '' -and $remoteFooTip -ne '')

    $combined = Invoke-LibCreate -Case $cmCase -Name 'combined' -From '2022' -Sources @('s1', 'beta')
    Test-Check 'create+merge: result fields (name/base/base-kind/old-tip/tip)' ([string]$combined.Name -eq 'combined' -and [string]$combined.Base -eq '2022' -and [string]$combined.BaseKind -eq 'remote' -and [string]$combined.BaseCommit -eq $remote2022Tip -and [string]$combined.OldTip -eq $remote2022Tip -and [string]$combined.Tip -ne $remote2022Tip) ('tip=' + [string]$combined.Tip + ' old=' + [string]$combined.OldTip)
    Test-Check 'create+merge: Merged lists both sources in order' ((@($combined.Merged) -join '|') -eq 's1|beta') ((@($combined.Merged) -join '|'))
    Test-Check 'create+merge: UpToDate is empty and no warnings' (@($combined.UpToDate).Count -eq 0 -and @($combined.Warnings).Count -eq 0)
    Test-Check 'create+merge: branch tip equals the returned tip' ((Get-BranchTip -RepoPath $cmCase.BranchRepo -Branch 'combined') -eq [string]$combined.Tip)
    Test-Check 'create+merge: base content present' ((Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'combined' -FilePath 'base.txt') -eq 'base content' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'combined' -FilePath 'shared.txt') -eq 'base')
    Test-Check 'create+merge: content from the local source present' ((Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'combined' -FilePath 's1.txt') -eq 'from s1')
    Test-Check 'create+merge: content from the remote source present' ((Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'combined' -FilePath 'beta.txt') -eq 'beta content')
    Test-Check 'create+merge: local source tip is an ancestor of the new branch' (Test-IsAncestor -RepoPath $cmCase.BranchRepo -Ancestor $s1Tip -Descendant ([string]$combined.Tip))
    Test-Check 'create+merge: remote source tip is an ancestor of the new branch' (Test-IsAncestor -RepoPath $cmCase.BranchRepo -Ancestor $remoteBetaTip -Descendant ([string]$combined.Tip))
    $combinedSubjects = @(Get-RefSubjects -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/combined')
    Test-Check "create+merge: merge commit message names beta and the new branch" (@($combinedSubjects | Where-Object { $_ -eq "Merge branch 'beta' into combined" }).Count -eq 1) (($combinedSubjects | Select-Object -First 4) -join ' | ')
    Test-Check 'create+merge: first source fast-forwarded, only one merge commit was created' ((Get-MergeCommitCount -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/combined') -eq 1) ('merges=' + (Get-MergeCommitCount -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/combined'))
    Test-NoUpstream -Label 'create+merge combined' -RepoPath $cmCase.BranchRepo -Branch 'combined'
    Test-Check 'create+merge: remote source was fetched into refs/remotes/origin/beta' ((Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/remotes/origin/beta') -eq $remoteBetaTip)
    Test-OriginUnchanged -Label 'create+merge combined'
    Assert-MergeCleanup -Label 'create+merge combined' -Case $cmCase

    $upToDate = Invoke-LibCreate -Case $cmCase -Name 'combined-uptodate' -From 's1' -Sources @('s1')
    Test-Check 'create+merge: base can be a local branch and an already-merged source is up to date' ([string]$upToDate.BaseKind -eq 'local' -and [string]$upToDate.Base -eq 's1' -and [string]$upToDate.BaseCommit -eq $s1Tip -and [string]$upToDate.Tip -eq $s1Tip) ('base=' + [string]$upToDate.Base + ' kind=' + [string]$upToDate.BaseKind + ' tip=' + [string]$upToDate.Tip)
    Test-Check 'create+merge: up-to-date source is reported in UpToDate, not Merged' (@($upToDate.Merged).Count -eq 0 -and (@($upToDate.UpToDate) -join '|') -eq 's1') ('merged=' + (@($upToDate.Merged) -join ',') + ' uptodate=' + (@($upToDate.UpToDate) -join ','))
    Test-Check 'create+merge: up-to-date source creates no merge commit' ((Get-MergeCommitCount -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/combined-uptodate') -eq 0)
    Test-Check 'create+merge: up-to-date branch keeps the base content' ((Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'combined-uptodate' -FilePath 's1.txt') -eq 'from s1')
    Assert-MergeCleanup -Label 'create+merge up-to-date' -Case $cmCase

    $withLocalFoo = Invoke-LibCreate -Case $cmCase -Name 'with-local-foo' -From '2022' -Sources @('foo')
    Test-Check 'create+merge: plain source prefers the local branch over the same-named remote' ((@($withLocalFoo.Merged) -join '|') -eq 'foo' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'with-local-foo' -FilePath 'local-foo.txt') -eq 'local foo content' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'with-local-foo' -FilePath 'remote-foo.txt') -eq '')
    Test-Check 'create+merge: plain source merged the local foo tip' (Test-IsAncestor -RepoPath $cmCase.BranchRepo -Ancestor $localFooTip -Descendant ([string]$withLocalFoo.Tip))
    $withOriginFoo = Invoke-LibCreate -Case $cmCase -Name 'with-origin-foo' -From '2022' -Sources @('origin/foo')
    Test-Check 'create+merge: origin/NAME source forces the remote branch' ((@($withOriginFoo.Merged) -join '|') -eq 'foo' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'with-origin-foo' -FilePath 'remote-foo.txt') -eq 'remote foo content' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'with-origin-foo' -FilePath 'local-foo.txt') -eq '')
    Test-Check 'create+merge: origin/foo merged the remote foo tip (fetched)' ((Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/remotes/origin/foo') -eq $remoteFooTip -and (Test-IsAncestor -RepoPath $cmCase.BranchRepo -Ancestor $remoteFooTip -Descendant ([string]$withOriginFoo.Tip)))
    $withBothFoo = Invoke-LibCreate -Case $cmCase -Name 'with-both-foo' -From '2022' -Sources @('foo', 'origin/foo')
    Test-Check 'create+merge: local foo and origin/foo are both merged in one step' (@($withBothFoo.Merged).Count -eq 2 -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'with-both-foo' -FilePath 'local-foo.txt') -eq 'local foo content' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'with-both-foo' -FilePath 'remote-foo.txt') -eq 'remote foo content')
    $withBothSubjects = @(Get-RefSubjects -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/with-both-foo')
    Test-Check "create+merge: merging origin/foo creates the merge commit 'Merge branch ''foo'' into with-both-foo'" (@($withBothSubjects | Where-Object { $_ -eq "Merge branch 'foo' into with-both-foo" }).Count -eq 1) (($withBothSubjects | Select-Object -First 4) -join ' | ')
    $withSlashLocal = Invoke-LibCreate -Case $cmCase -Name 'with-slash-sources' -From '2022' -Sources @('feature/local', 'gamma')
    Test-Check 'create+merge: local slash source and remote source merge together' ((@($withSlashLocal.Merged) -join '|') -eq 'feature/local|gamma' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'with-slash-sources' -FilePath 'feature-local.txt') -eq 'feature local content' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'with-slash-sources' -FilePath 'gamma.txt') -eq 'gamma content')
    Test-OriginUnchanged -Label 'create+merge source variants'
    Assert-MergeCleanup -Label 'create+merge source variants' -Case $cmCase

    # =======================================================================
    Test-Section 'Create + merge one step: atomic failures, missing source, self source'
    # =======================================================================
    $cmRefsBefore = Get-LocalRefsText -RepoPath $cmCase.BranchRepo
    $conflict = Invoke-Catch { Invoke-LibCreate -Case $cmCase -Name 'conflicted' -From '2022' -Sources @('c_clean', 'c_a', 'c_b') }
    Test-Check 'create+merge conflict: throws with ExitCode 4' ($conflict.Threw -and $conflict.ExitCode -eq 4) (Get-ThrowDetail $conflict)
    Test-Check 'create+merge conflict: error names the failing source and the new branch, says NOTHING was changed' ($conflict.Threw -and $conflict.Message -match "auto-merge failed for source 'c_b' into new branch 'conflicted'" -and $conflict.Message -match 'NOTHING was changed') (Get-ShortText $conflict.Message)
    Test-Check 'create+merge conflict: hint says the new branch was removed and nothing was changed' ($conflict.Threw -and (Get-ThrownHintText $conflict) -match "The new branch 'conflicted' was removed; NOTHING was changed\.") (Get-ThrownHintText $conflict)
    Test-Check 'create+merge conflict: hint includes git output' ($conflict.Threw -and (Get-ThrownHintText $conflict) -match 'git said:')
    Test-Check 'create+merge conflict: the new branch was removed' ((Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/conflicted') -eq '')
    Test-Check 'create+merge conflict: local refs unchanged' ((Get-LocalRefsText -RepoPath $cmCase.BranchRepo) -eq $cmRefsBefore)
    Test-OriginUnchanged -Label 'create+merge conflict'
    Assert-MergeCleanup -Label 'create+merge conflict' -Case $cmCase

    $afterConflict = Invoke-Catch { Invoke-LibCreate -Case $cmCase -Name 'after-conflict' -From 'c_clean' }
    Test-Check 'create+merge conflict: the branch repository is still usable afterwards' (-not $afterConflict.Threw -and [string]$afterConflict.Result.Name -eq 'after-conflict' -and (Get-BranchTip -RepoPath $cmCase.BranchRepo -Branch 'after-conflict') -eq $cCleanTip -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'after-conflict' -FilePath 'clean.txt') -eq 'clean content') ((Get-ThrowDetail $afterConflict) + ' name=' + [string]$afterConflict.Result.Name + ' tip=' + (Get-BranchTip -RepoPath $cmCase.BranchRepo -Branch 'after-conflict') + ' expected=' + $cCleanTip + ' file=' + (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'after-conflict' -FilePath 'clean.txt'))
    $afterConflictMerge = Invoke-Catch { Invoke-LibCreate -Case $cmCase -Name 'after-conflict-merge' -From '2022' -Sources @('s1', 'c_clean') }
    Test-Check 'create+merge conflict: a later clean create+merge works and contains both sources' (-not $afterConflictMerge.Threw -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'after-conflict-merge' -FilePath 's1.txt') -eq 'from s1' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'after-conflict-merge' -FilePath 'clean.txt') -eq 'clean content') (Get-ThrowDetail $afterConflictMerge)
    Assert-MergeCleanup -Label 'create+merge after conflict' -Case $cmCase

    $cmRefsBefore = Get-LocalRefsText -RepoPath $cmCase.BranchRepo
    $remoteConflict = Invoke-Catch { Invoke-LibCreate -Case $cmCase -Name 'conflict-remote' -From '2022' -Sources @('c_a', 'rconflict') }
    Test-Check 'create+merge conflict with a remote source: ExitCode 4, names rconflict and the new branch' ($remoteConflict.Threw -and $remoteConflict.ExitCode -eq 4 -and $remoteConflict.Message -match "auto-merge failed for source 'rconflict' into new branch 'conflict-remote'" -and $remoteConflict.Message -match 'NOTHING was changed') (Get-ThrowDetail $remoteConflict)
    Test-Check 'create+merge conflict with a remote source: the new branch was removed' ((Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/conflict-remote') -eq '')
    Test-Check 'create+merge conflict with a remote source: local refs unchanged' ((Get-LocalRefsText -RepoPath $cmCase.BranchRepo) -eq $cmRefsBefore)
    Test-OriginUnchanged -Label 'create+merge remote source conflict'
    Assert-MergeCleanup -Label 'create+merge remote source conflict' -Case $cmCase

    $firstConflict = Invoke-Catch { Invoke-LibCreate -Case $cmCase -Name 'conflict-first' -From '2022' -Sources @('rconflict', 'c_a') }
    Test-Check 'create+merge conflict on the second source (remote merged first): ExitCode 4, new branch removed' ($firstConflict.Threw -and $firstConflict.ExitCode -eq 4 -and (Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/conflict-first') -eq '' -and (Get-LocalRefsText -RepoPath $cmCase.BranchRepo) -eq $cmRefsBefore) (Get-ThrowDetail $firstConflict)
    Test-OriginUnchanged -Label 'create+merge conflict-first'
    Assert-MergeCleanup -Label 'create+merge conflict-first' -Case $cmCase

    $missingSource = Invoke-Catch { Invoke-LibCreate -Case $cmCase -Name 'missing-src' -From '2022' -Sources @('c_clean', 'no-such-source') }
    Test-Check 'create+merge missing source: ExitCode 4 and the branch was not created' ($missingSource.Threw -and $missingSource.ExitCode -eq 4 -and (Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/missing-src') -eq '') (Get-ThrowDetail $missingSource)
    Test-Check 'create+merge missing source: error says the branch was not found and names the source' ($missingSource.Threw -and $missingSource.Message -match "branch 'no-such-source' was not found") (Get-ShortText $missingSource.Message)
    Test-Check 'create+merge missing source: local refs unchanged' ((Get-LocalRefsText -RepoPath $cmCase.BranchRepo) -eq $cmRefsBefore)
    $missingOriginSource = Invoke-Catch { Invoke-LibCreate -Case $cmCase -Name 'missing-src2' -From '2022' -Sources @('origin/no-such-source') }
    Test-Check 'create+merge missing origin/ source: ExitCode 4 and the branch was not created' ($missingOriginSource.Threw -and $missingOriginSource.ExitCode -eq 4 -and (Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/missing-src2') -eq '' -and $missingOriginSource.Message -match "branch 'no-such-source' was not found") (Get-ThrowDetail $missingOriginSource)
    Test-OriginUnchanged -Label 'create+merge missing source'
    Assert-MergeCleanup -Label 'create+merge missing source' -Case $cmCase

    $selfSource = Invoke-Catch { Invoke-LibCreate -Case $cmCase -Name 'selfy' -From '2022' -Sources @('selfy') }
    Test-Check 'create+merge plain self-source is refused with ExitCode 2' ($selfSource.Threw -and $selfSource.ExitCode -eq 2 -and $selfSource.Message -match "cannot merge branch 'selfy' into itself") (Get-ThrowDetail $selfSource)
    Test-Check 'create+merge self-source creates no branch' ((Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/selfy') -eq '')
    $selfSourceCase = Invoke-Catch { Invoke-LibCreate -Case $cmCase -Name 'Selfy2' -From '2022' -Sources @('SELFY2') }
    Test-Check 'create+merge self-source refusal is case-insensitive' ($selfSourceCase.Threw -and $selfSourceCase.ExitCode -eq 2 -and $selfSourceCase.Message -match "cannot merge branch 'Selfy2' into itself") (Get-ThrowDetail $selfSourceCase)
    Test-Check 'create+merge case-variant self-source creates no branch' ((Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/Selfy2') -eq '')
    Test-Check 'create+merge self-source refusals leave local refs unchanged' ((Get-LocalRefsText -RepoPath $cmCase.BranchRepo) -eq $cmRefsBefore)
    Test-OriginUnchanged -Label 'create+merge self source'
    Assert-MergeCleanup -Label 'create+merge self source' -Case $cmCase

    # =======================================================================
    Test-Section 'BranchOps.ps1 create: human output, JSON, default base, exit codes'
    # =======================================================================
    $opsCreated = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'via-ops', '-Base', '2022', '-Merge', 's1,beta')
    $viaOpsTip = Get-BranchTip -RepoPath $cmCase.BranchRepo -Branch 'via-ops'
    Test-Check 'ops create: comma -Merge form exits 0 and creates the branch' ($opsCreated.ExitCode -eq 0 -and $viaOpsTip -ne '') ('exit=' + $opsCreated.ExitCode + ' output=' + (Get-ShortText $opsCreated.Output))
    Test-Check "ops create: prints 'created local branch ... (base: remote 2022 @ <8>)'" ($opsCreated.Output -match "created local branch 'via-ops' at [0-9a-f]{12} \(base: remote 2022 @ [0-9a-f]{8}\)") (Get-ShortText $opsCreated.Output)
    Test-Check "ops create: prints per-source merged lines" ($opsCreated.Output -match "source 's1': merged" -and $opsCreated.Output -match "source 'beta': merged")
    Test-Check 'ops create: prints the merged summary and source list' ($opsCreated.Output -match "merged 2 source\(s\) into new branch 'via-ops' \(0 already up to date\)" -and $opsCreated.Output -match '  merged: s1 beta')
    Test-Check 'ops create: prints the new tip (12 chars) and old tip' ($opsCreated.Output -match ('new tip: ' + $viaOpsTip.Substring(0, 12) + ' \(was [0-9a-f]{12}\)')) (Get-ShortText $opsCreated.Output)
    Test-Check 'ops create: prints the local-only note' ($opsCreated.Output -match 'local only: nothing was pushed\.')
    Test-Check 'ops create: no warning lines when the remote is reachable' (-not ($opsCreated.Output -match 'warning:'))
    Test-Check 'ops create: content from both sources present' ((Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'via-ops' -FilePath 's1.txt') -eq 'from s1' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'via-ops' -FilePath 'beta.txt') -eq 'beta content')
    Test-NoUpstream -Label 'ops create via-ops' -RepoPath $cmCase.BranchRepo -Branch 'via-ops'
    Test-OriginUnchanged -Label 'ops create'
    Assert-MergeCleanup -Label 'ops create' -Case $cmCase

    $opsDefaultBase = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'ops-default-base')
    Test-Check 'ops create: -Base omitted defaults to 2022' ($opsDefaultBase.ExitCode -eq 0 -and (Get-BranchTip -RepoPath $cmCase.BranchRepo -Branch 'ops-default-base') -eq $remote2022Tip) ('exit=' + $opsDefaultBase.ExitCode + ' output=' + (Get-ShortText $opsDefaultBase.Output))
    Test-Check 'ops create: default base output names remote 2022 and has no merge lines' ($opsDefaultBase.Output -match "created local branch 'ops-default-base' at [0-9a-f]{12} \(base: remote 2022 @ [0-9a-f]{8}\)" -and -not ($opsDefaultBase.Output -match "source '") -and -not ($opsDefaultBase.Output -match 'merged [0-9]+ source')) (Get-ShortText $opsDefaultBase.Output)
    Test-Check 'ops create: default-base output still has the local-only note' ($opsDefaultBase.Output -match 'local only: nothing was pushed\.')
    $opsEmptyBase = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'ops-empty-base', '-Base', '')
    Test-Check 'ops create: empty -Base also defaults to 2022' ($opsEmptyBase.ExitCode -eq 0 -and (Get-BranchTip -RepoPath $cmCase.BranchRepo -Branch 'ops-empty-base') -eq $remote2022Tip -and $opsEmptyBase.Output -match '\(base: remote 2022 @ [0-9a-f]{8}\)') ('exit=' + $opsEmptyBase.ExitCode + ' output=' + (Get-ShortText $opsEmptyBase.Output))

    $opsSingle = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'ops-single', '-Base', '2022', '-Merge', 's1')
    Test-Check 'ops create: a single -Merge source works' ($opsSingle.ExitCode -eq 0 -and $opsSingle.Output -match "source 's1': merged" -and $opsSingle.Output -match "merged 1 source\(s\) into new branch 'ops-single' \(0 already up to date\)" -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'ops-single' -FilePath 's1.txt') -eq 'from s1') ('exit=' + $opsSingle.ExitCode + ' output=' + (Get-ShortText $opsSingle.Output))

    $opsArray = Invoke-OpsArray -Case $cmCase -Operation 'create' -Name 'ops-array' -Base '2022' -Sources @('s1', 'beta')
    Test-Check 'ops create: in-process array -Merge @(a,b) works' ($opsArray.ExitCode -eq 0 -and $opsArray.Output -match "merged 2 source\(s\) into new branch 'ops-array' \(0 already up to date\)" -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'ops-array' -FilePath 's1.txt') -eq 'from s1' -and (Get-BranchFile -RepoPath $cmCase.BranchRepo -Branch 'ops-array' -FilePath 'beta.txt') -eq 'beta content') ('exit=' + $opsArray.ExitCode + ' output=' + (Get-ShortText $opsArray.Output))

    $opsJson = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'ops-json', '-Base', '2022', '-Merge', 's1,beta') -Json
    $opsJsonParsed = ConvertFrom-JsonText -Text $opsJson.Output
    $opsJsonTip = Get-BranchTip -RepoPath $cmCase.BranchRepo -Branch 'ops-json'
    Test-Check 'ops create -Json: exits 0 and prints only parseable JSON' ($opsJson.ExitCode -eq 0 -and $opsJsonParsed.Ok -and -not ($opsJson.Output -match 'created local branch')) ('exit=' + $opsJson.ExitCode + ' error=' + $opsJsonParsed.Error + ' output=' + (Get-ShortText $opsJson.Output))
    if ($opsJsonParsed.Ok) {
        $json = $opsJsonParsed.Value
        Test-Check 'ops create -Json: operation/name/base/base_kind fields' ([string]$json.operation -eq 'create' -and [string]$json.name -eq 'ops-json' -and [string]$json.base -eq '2022' -and [string]$json.base_kind -eq 'remote')
        Test-Check 'ops create -Json: base_commit is remote 2022 and old_tip is the created base' ([string]$json.base_commit -eq $remote2022Tip -and [string]$json.old_tip -eq $remote2022Tip)
        Test-Check 'ops create -Json: tip equals the branch tip and differs from the base' ([string]$json.tip -eq $opsJsonTip -and [string]$json.tip -ne [string]$json.base_commit)
        Test-Check 'ops create -Json: merged/up_to_date/warnings arrays' (((@($json.merged) -join '|') -eq 's1|beta') -and @($json.up_to_date).Count -eq 0 -and @($json.warnings).Count -eq 0) ('merged=' + (@($json.merged) -join ',') + ' uptodate=' + (@($json.up_to_date) -join ','))
    } else {
        Test-Check 'ops create -Json: operation/name/base/base_kind fields' $false $opsJsonParsed.Error
        Test-Check 'ops create -Json: base_commit is remote 2022 and old_tip is the created base' $false $opsJsonParsed.Error
        Test-Check 'ops create -Json: tip equals the branch tip and differs from the base' $false $opsJsonParsed.Error
        Test-Check 'ops create -Json: merged/up_to_date/warnings arrays' $false $opsJsonParsed.Error
    }
    Test-OriginUnchanged -Label 'ops create json'
    Assert-MergeCleanup -Label 'ops create json' -Case $cmCase

    $opsRefsBefore = Get-LocalRefsText -RepoPath $cmCase.BranchRepo
    $opsConflict = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'ops-conflict', '-Base', '2022', '-Merge', 'c_clean,c_a,c_b')
    Test-Check 'ops create conflict: exits 4' ($opsConflict.ExitCode -eq 4) ('exit=' + $opsConflict.ExitCode + ' output=' + (Get-ShortText $opsConflict.Output))
    Test-Check 'ops create conflict: prints ERROR and the auto-merge failure message' ($opsConflict.Output -match '(?m)^ERROR: ' -and $opsConflict.Output -match "auto-merge failed for source 'c_b' into new branch 'ops-conflict'" -and $opsConflict.Output -match 'NOTHING was changed')
    Test-Check 'ops create conflict: prints the removed-branch hint and git output hints' ($opsConflict.Output -match "  - The new branch 'ops-conflict' was removed; NOTHING was changed\." -and $opsConflict.Output -match '  - git said:')
    Test-Check 'ops create conflict: the new branch is absent and local refs are unchanged' ((Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/ops-conflict') -eq '' -and (Get-LocalRefsText -RepoPath $cmCase.BranchRepo) -eq $opsRefsBefore)
    Test-Check 'ops create conflict: no success lines are printed' (-not ($opsConflict.Output -match 'created local branch') -and -not ($opsConflict.Output -match 'local only:'))
    Assert-MergeCleanup -Label 'ops create conflict' -Case $cmCase

    $opsMissing = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'ops-missing', '-Base', '2022', '-Merge', 's1,no-such-source')
    Test-Check 'ops create missing source: exits 4 with ERROR and the not-found message' ($opsMissing.ExitCode -eq 4 -and $opsMissing.Output -match '(?m)^ERROR: ' -and $opsMissing.Output -match "branch 'no-such-source' was not found") ('exit=' + $opsMissing.ExitCode + ' output=' + (Get-ShortText $opsMissing.Output))
    Test-Check 'ops create missing source: prints a git-said hint and creates no branch' ($opsMissing.Output -match '  - git said:' -and (Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/ops-missing') -eq '')
    Test-Check 'ops create missing source: local refs unchanged' ((Get-LocalRefsText -RepoPath $cmCase.BranchRepo) -eq $opsRefsBefore)

    $opsSelf = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'ops-self', '-Base', '2022', '-Merge', 'ops-self')
    Test-Check 'ops create self-source: exits 2 with ERROR and the into-itself message' ($opsSelf.ExitCode -eq 2 -and $opsSelf.Output -match '(?m)^ERROR: ' -and $opsSelf.Output -match "cannot merge branch 'ops-self' into itself") ('exit=' + $opsSelf.ExitCode + ' output=' + (Get-ShortText $opsSelf.Output))
    Test-Check 'ops create self-source: creates no branch' ((Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/ops-self') -eq '')

    $opsRemoteDup = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'beta', '-Base', '2022')
    Test-Check 'ops create remote duplicate: exits 2 with ERROR and a hint' ($opsRemoteDup.ExitCode -eq 2 -and $opsRemoteDup.Output -match '(?m)^ERROR: ' -and $opsRemoteDup.Output -match "a remote branch named 'beta' already exists" -and $opsRemoteDup.Output -match '  - Choose another local name') ('exit=' + $opsRemoteDup.ExitCode + ' output=' + (Get-ShortText $opsRemoteDup.Output))
    Test-Check 'ops create remote duplicate: no local beta branch is created' ((Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/beta') -eq '')

    $opsBadName = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', '-bad', '-Base', '2022')
    Test-Check 'ops create invalid name: exits 2 with ERROR and the invalid-name message' ($opsBadName.ExitCode -eq 2 -and $opsBadName.Output -match '(?m)^ERROR: ' -and $opsBadName.Output -match 'invalid branch name: -bad') ('exit=' + $opsBadName.ExitCode + ' output=' + (Get-ShortText $opsBadName.Output))
    Test-Check 'ops create invalid name: prints the name-rule hint' ($opsBadName.Output -match '  - Use \[A-Za-z0-9\._/-\]')

    $opsNoName = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Base', '2022')
    Test-Check 'ops create without -Name: exits 2 with ERROR and the Pass -Name hint' ($opsNoName.ExitCode -eq 2 -and $opsNoName.Output -match '(?m)^ERROR: ' -and $opsNoName.Output -match 'no new branch name was given' -and $opsNoName.Output -match '  - Pass -Name') ('exit=' + $opsNoName.ExitCode + ' output=' + (Get-ShortText $opsNoName.Output))

    $opsNoBase = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'ops-nobase', '-Base', 'no-such-base')
    Test-Check 'ops create missing base: exits 4 with ERROR and creates no branch' ($opsNoBase.ExitCode -eq 4 -and $opsNoBase.Output -match '(?m)^ERROR: ' -and $opsNoBase.Output -match "branch 'no-such-base' was not found" -and (Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/ops-nobase') -eq '') ('exit=' + $opsNoBase.ExitCode + ' output=' + (Get-ShortText $opsNoBase.Output))

    Clear-TestIdentity
    try {
        $opsNoIdent = Invoke-Ops -Case $cmCase -Operation 'create' -Extra @('-Name', 'ops-noid', '-Base', '2022', '-Merge', 's1,c_a')
    } finally {
        Set-TestIdentity
    }
    Test-Check 'ops create+merge without a git identity: exits 4 with ERROR and removes the new branch' ($opsNoIdent.ExitCode -eq 4 -and $opsNoIdent.Output -match '(?m)^ERROR: ' -and (Get-RefCommit -RepoPath $cmCase.BranchRepo -Ref 'refs/heads/ops-noid') -eq '') ('exit=' + $opsNoIdent.ExitCode + ' output=' + (Get-ShortText $opsNoIdent.Output))
    Test-Check 'ops create+merge without a git identity: error mentions the missing identity' ($opsNoIdent.Output -match '(?i)identity unknown|empty ident|user\.name|user\.email') (Get-ShortText $opsNoIdent.Output)
    Test-Check 'ops create+merge without a git identity: local refs unchanged' ((Get-LocalRefsText -RepoPath $cmCase.BranchRepo) -eq $opsRefsBefore)
    Test-OriginUnchanged -Label 'ops create refusals'
    Assert-MergeCleanup -Label 'ops create refusals' -Case $cmCase

    # =======================================================================
    Test-Section 'Merge into existing local branch: clean multi-source, ff, up-to-date, duplicates'
    # =======================================================================
    $mCase = New-BranchCase 'merge-basic'
    [void](Invoke-LibCreate -Case $mCase -Name 's1' -From '2022')
    # 'target' also exists as a remote branch, so create the local one directly
    # (the library refuses a local branch whose name shadows a remote branch).
    Add-LocalBranchAt -BranchRepo $mCase.BranchRepo -Branch 'target' -Ref $remote2022Tip
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'target' -FilePath 'target.txt' -Content 'target content' -Message 'target commit'
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 's1' -FilePath 's1.txt' -Content 'from s1' -Message 's1 commit'
    [void](Invoke-LibCreate -Case $mCase -Name 's2' -From '2022')
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 's2' -FilePath 's2.txt' -Content 'from s2' -Message 's2 commit'
    [void](Invoke-LibCreate -Case $mCase -Name 'other' -From '2022')
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'other' -FilePath 'other.txt' -Content 'from other' -Message 'other commit'
    [void](Invoke-LibCreate -Case $mCase -Name 'feature/local-src' -From '2022')
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'feature/local-src' -FilePath 'feature-local-src.txt' -Content 'feature local source' -Message 'feature local source commit'
    Add-LocalBranchAt -BranchRepo $mCase.BranchRepo -Branch 'foo' -Ref $remote2022Tip
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'foo' -FilePath 'local-foo.txt' -Content 'local foo content' -Message 'local foo commit'
    $mTargetTip = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target'
    $mS1Tip = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 's1'
    $mS2Tip = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 's2'
    $mOtherTip = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'other'
    $mLocalFooTip = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'foo'
    $mRemoteFooTip = Get-RefCommit -RepoPath $script:RemoteRepo -Ref 'refs/heads/foo'
    $mRemoteTargetTip = Get-RefCommit -RepoPath $script:RemoteRepo -Ref 'refs/heads/target'

    $mergeMulti = Invoke-LibMerge -Case $mCase -Target 'target' -Sources @('s1', 's2')
    Test-Check 'merge multi-source: result target/old-tip/new-tip/merged/up-to-date' ([string]$mergeMulti.Target -eq 'target' -and [string]$mergeMulti.OldTip -eq $mTargetTip -and [string]$mergeMulti.NewTip -ne $mTargetTip -and (@($mergeMulti.Merged) -join '|') -eq 's1|s2' -and @($mergeMulti.UpToDate).Count -eq 0) ('old=' + [string]$mergeMulti.OldTip + ' new=' + [string]$mergeMulti.NewTip + ' merged=' + (@($mergeMulti.Merged) -join ','))
    Test-Check 'merge multi-source: target tip equals the returned new tip' ((Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target') -eq [string]$mergeMulti.NewTip)
    Test-Check 'merge multi-source: content from both sources, target and base present' ((Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'target' -FilePath 's1.txt') -eq 'from s1' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'target' -FilePath 's2.txt') -eq 'from s2' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'target' -FilePath 'target.txt') -eq 'target content' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'target' -FilePath 'base.txt') -eq 'base content')
    Test-Check 'merge multi-source: source tips are ancestors of the target' ((Test-IsAncestor -RepoPath $mCase.BranchRepo -Ancestor $mS1Tip -Descendant ([string]$mergeMulti.NewTip)) -and (Test-IsAncestor -RepoPath $mCase.BranchRepo -Ancestor $mS2Tip -Descendant ([string]$mergeMulti.NewTip)))
    $targetSubjects = @(Get-RefSubjects -RepoPath $mCase.BranchRepo -Ref 'refs/heads/target')
    Test-Check "merge multi-source: merge commits name s1 and s2" (@($targetSubjects | Where-Object { $_ -eq "Merge branch 's1' into target" }).Count -eq 1 -and @($targetSubjects | Where-Object { $_ -eq "Merge branch 's2' into target" }).Count -eq 1) (($targetSubjects | Select-Object -First 5) -join ' | ')
    Test-Check 'merge multi-source: two merge commits were created' ((Get-MergeCommitCount -RepoPath $mCase.BranchRepo -Ref 'refs/heads/target') -eq 2) ('merges=' + (Get-MergeCommitCount -RepoPath $mCase.BranchRepo -Ref 'refs/heads/target'))
    Test-Check 'merge multi-source: source branches are unchanged' ((Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 's1') -eq $mS1Tip -and (Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 's2') -eq $mS2Tip -and (Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'other') -eq $mOtherTip)
    Test-NoUpstream -Label 'merge multi-source target' -RepoPath $mCase.BranchRepo -Branch 'target'
    Test-OriginUnchanged -Label 'merge multi-source'
    Assert-MergeCleanup -Label 'merge multi-source' -Case $mCase

    $targetTipAfterMerge = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target'
    $mergeUpToDate = Invoke-LibMerge -Case $mCase -Target 'target' -Sources @('s1')
    Test-Check 'merge already up to date: exits ok, OldTip == NewTip == target tip' ([string]$mergeUpToDate.OldTip -eq $targetTipAfterMerge -and [string]$mergeUpToDate.NewTip -eq $targetTipAfterMerge) ('old=' + [string]$mergeUpToDate.OldTip + ' new=' + [string]$mergeUpToDate.NewTip)
    Test-Check 'merge already up to date: source is in UpToDate, not Merged' (@($mergeUpToDate.Merged).Count -eq 0 -and (@($mergeUpToDate.UpToDate) -join '|') -eq 's1') ('merged=' + (@($mergeUpToDate.Merged) -join ',') + ' uptodate=' + (@($mergeUpToDate.UpToDate) -join ','))
    Test-Check 'merge already up to date: target tip unchanged and no new merge commit' ((Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target') -eq $targetTipAfterMerge -and (Get-MergeCommitCount -RepoPath $mCase.BranchRepo -Ref 'refs/heads/target') -eq 2)
    Test-OriginUnchanged -Label 'merge up-to-date'
    Assert-MergeCleanup -Label 'merge up-to-date' -Case $mCase

    [void](Invoke-LibCreate -Case $mCase -Name 'dup-target' -From '2022')
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'dup-target' -FilePath 'dup-target.txt' -Content 'dup target content' -Message 'dup target commit'
    [void](Invoke-LibCreate -Case $mCase -Name 'dup-source' -From '2022')
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'dup-source' -FilePath 'dup-source.txt' -Content 'dup source content' -Message 'dup source commit'
    $dupTargetBefore = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'dup-target'
    $dupSourceTip = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'dup-source'
    $mergeDup = Invoke-LibMerge -Case $mCase -Target 'dup-target' -Sources @('dup-source', 'dup-source')
    Test-Check 'merge duplicate source: merged once' ((@($mergeDup.Merged) -join '|') -eq 'dup-source' -and @($mergeDup.UpToDate).Count -eq 0) ('merged=' + (@($mergeDup.Merged) -join ','))
    Test-Check 'merge duplicate source: target advances once and contains the source content' ((Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'dup-target') -ne $dupTargetBefore -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'dup-target' -FilePath 'dup-source.txt') -eq 'dup source content' -and (Test-IsAncestor -RepoPath $mCase.BranchRepo -Ancestor $dupSourceTip -Descendant ([string]$mergeDup.NewTip)))
    Test-Check 'merge duplicate source: only one merge commit' ((Get-MergeCommitCount -RepoPath $mCase.BranchRepo -Ref 'refs/heads/dup-target') -eq 1)
    Test-OriginUnchanged -Label 'merge duplicate source'
    Assert-MergeCleanup -Label 'merge duplicate source' -Case $mCase

    [void](Invoke-LibCreate -Case $mCase -Name 'ff-target' -From '2022')
    [void](Invoke-LibCreate -Case $mCase -Name 'ff-source' -From '2022')
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'ff-source' -FilePath 'ff-source.txt' -Content 'ff source content' -Message 'ff source commit'
    $ffSourceTip = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'ff-source'
    $mergeFf = Invoke-LibMerge -Case $mCase -Target 'ff-target' -Sources @('ff-source')
    Test-Check 'merge fast-forward: target moves to the source tip and OldTip was the base' ([string]$mergeFf.OldTip -eq $remote2022Tip -and [string]$mergeFf.NewTip -eq $ffSourceTip -and (Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'ff-target') -eq $ffSourceTip) ('old=' + [string]$mergeFf.OldTip + ' new=' + [string]$mergeFf.NewTip + ' source=' + $ffSourceTip)
    Test-Check 'merge fast-forward: recorded in Merged and no merge commit is created' ((@($mergeFf.Merged) -join '|') -eq 'ff-source' -and (Get-MergeCommitCount -RepoPath $mCase.BranchRepo -Ref 'refs/heads/ff-target') -eq 0)
    Test-Check 'merge fast-forward: source and base content present' ((Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'ff-target' -FilePath 'ff-source.txt') -eq 'ff source content' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'ff-target' -FilePath 'base.txt') -eq 'base content')
    Test-OriginUnchanged -Label 'merge fast-forward'
    Assert-MergeCleanup -Label 'merge fast-forward' -Case $mCase

    [void](Invoke-LibCreate -Case $mCase -Name 'mix-target' -From '2022')
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'mix-target' -FilePath 'mix-target.txt' -Content 'mix target content' -Message 'mix target commit'
    $mergeMix = Invoke-LibMerge -Case $mCase -Target 'mix-target' -Sources @('feature/local-src', 'beta', 'feature/x')
    Test-Check 'merge local + remote sources: all three merged' ((@($mergeMix.Merged) -join '|') -eq 'feature/local-src|beta|feature/x' -and @($mergeMix.UpToDate).Count -eq 0) ('merged=' + (@($mergeMix.Merged) -join ','))
    Test-Check 'merge local + remote sources: content from all sources and target present' ((Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'mix-target' -FilePath 'feature-local-src.txt') -eq 'feature local source' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'mix-target' -FilePath 'beta.txt') -eq 'beta content' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'mix-target' -FilePath 'feature-x.txt') -eq 'feature x content' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'mix-target' -FilePath 'mix-target.txt') -eq 'mix target content')
    Test-Check 'merge local + remote sources: remote source tips are ancestors' ((Test-IsAncestor -RepoPath $mCase.BranchRepo -Ancestor $remoteBetaTip -Descendant ([string]$mergeMix.NewTip)) -and (Test-IsAncestor -RepoPath $mCase.BranchRepo -Ancestor $remoteFeatureXTip -Descendant ([string]$mergeMix.NewTip)))
    $mixSubjects = @(Get-RefSubjects -RepoPath $mCase.BranchRepo -Ref 'refs/heads/mix-target')
    Test-Check "merge local + remote sources: merge commits name feature/local-src, beta and feature/x" (@($mixSubjects | Where-Object { $_ -eq "Merge branch 'feature/local-src' into mix-target" }).Count -eq 1 -and @($mixSubjects | Where-Object { $_ -eq "Merge branch 'beta' into mix-target" }).Count -eq 1 -and @($mixSubjects | Where-Object { $_ -eq "Merge branch 'feature/x' into mix-target" }).Count -eq 1) (($mixSubjects | Select-Object -First 6) -join ' | ')
    Test-Check 'merge local + remote sources: remote branches fetched into refs/remotes' ((Get-RefCommit -RepoPath $mCase.BranchRepo -Ref 'refs/remotes/origin/beta') -eq $remoteBetaTip -and (Get-RefCommit -RepoPath $mCase.BranchRepo -Ref 'refs/remotes/origin/feature/x') -eq $remoteFeatureXTip)
    Test-OriginUnchanged -Label 'merge local + remote sources'
    Assert-MergeCleanup -Label 'merge local + remote sources' -Case $mCase

    # =======================================================================
    Test-Section 'Merge: origin/ override, local wins, origin/TARGET, plain self refused'
    # =======================================================================
    [void](Invoke-LibCreate -Case $mCase -Name 'foo-target' -From '2022')
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'foo-target' -FilePath 'foo-target.txt' -Content 'foo target content' -Message 'foo target commit'
    $mergeLocalFoo = Invoke-LibMerge -Case $mCase -Target 'foo-target' -Sources @('foo')
    Test-Check 'merge plain source prefers the local branch over the same-named remote' ((@($mergeLocalFoo.Merged) -join '|') -eq 'foo' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'foo-target' -FilePath 'local-foo.txt') -eq 'local foo content' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'foo-target' -FilePath 'remote-foo.txt') -eq '')
    Test-Check 'merge plain source merged the local foo tip' (Test-IsAncestor -RepoPath $mCase.BranchRepo -Ancestor $mLocalFooTip -Descendant ([string]$mergeLocalFoo.NewTip))

    [void](Invoke-LibCreate -Case $mCase -Name 'foo-origin-target' -From '2022')
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'foo-origin-target' -FilePath 'foo-origin-target.txt' -Content 'foo origin target content' -Message 'foo origin target commit'
    $mergeOriginFoo = Invoke-LibMerge -Case $mCase -Target 'foo-origin-target' -Sources @('origin/foo')
    Test-Check 'merge origin/foo forces the remote branch' ((@($mergeOriginFoo.Merged) -join '|') -eq 'foo' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'foo-origin-target' -FilePath 'remote-foo.txt') -eq 'remote foo content' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'foo-origin-target' -FilePath 'local-foo.txt') -eq '')
    Test-Check 'merge origin/foo fetched refs/remotes/origin/foo and merged the remote tip' ((Get-RefCommit -RepoPath $mCase.BranchRepo -Ref 'refs/remotes/origin/foo') -eq $mRemoteFooTip -and (Test-IsAncestor -RepoPath $mCase.BranchRepo -Ancestor $mRemoteFooTip -Descendant ([string]$mergeOriginFoo.NewTip)))
    $originFooSubjects = @(Get-RefSubjects -RepoPath $mCase.BranchRepo -Ref 'refs/heads/foo-origin-target')
    Test-Check "merge origin/foo creates 'Merge branch ''foo'' into foo-origin-target'" (@($originFooSubjects | Where-Object { $_ -eq "Merge branch 'foo' into foo-origin-target" }).Count -eq 1) (($originFooSubjects | Select-Object -First 4) -join ' | ')

    [void](Invoke-LibCreate -Case $mCase -Name 'foo-both-target' -From '2022')
    Add-LocalCommit -BranchRepo $mCase.BranchRepo -Branch 'foo-both-target' -FilePath 'foo-both-target.txt' -Content 'foo both target content' -Message 'foo both target commit'
    $mergeBothFoo = Invoke-LibMerge -Case $mCase -Target 'foo-both-target' -Sources @('foo', 'origin/foo')
    Test-Check 'merge local foo + origin/foo in one operation' (@($mergeBothFoo.Merged).Count -eq 2 -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'foo-both-target' -FilePath 'local-foo.txt') -eq 'local foo content' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'foo-both-target' -FilePath 'remote-foo.txt') -eq 'remote foo content')

    # origin/TARGET is a valid source: update local TARGET from its remote counterpart.
    $targetTipBeforeOriginTarget = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target'
    $targetTreeBeforeOriginTarget = Get-BranchTree -RepoPath $mCase.BranchRepo -Branch 'target'
    $mergeOriginTarget = Invoke-LibMerge -Case $mCase -Target 'target' -Sources @('origin/target')
    Test-Check 'merge origin/TARGET into local TARGET is allowed' ((@($mergeOriginTarget.Merged) -join '|') -eq 'target' -and [string]$mergeOriginTarget.OldTip -eq $targetTipBeforeOriginTarget -and [string]$mergeOriginTarget.NewTip -ne $targetTipBeforeOriginTarget) ('merged=' + (@($mergeOriginTarget.Merged) -join ','))
    Test-Check 'merge origin/TARGET: remote target content is merged into the local target' ((Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'target' -FilePath 'remote-target.txt') -eq 'remote target content' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'target' -FilePath 'target.txt') -eq 'target content' -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'target' -FilePath 's1.txt') -eq 'from s1')
    Test-Check 'merge origin/TARGET: fetched refs/remotes/origin/target and merged the remote tip' ((Get-RefCommit -RepoPath $mCase.BranchRepo -Ref 'refs/remotes/origin/target') -eq $mRemoteTargetTip -and (Test-IsAncestor -RepoPath $mCase.BranchRepo -Ancestor $mRemoteTargetTip -Descendant ([string]$mergeOriginTarget.NewTip)))
    $originTargetSubjects = @(Get-RefSubjects -RepoPath $mCase.BranchRepo -Ref 'refs/heads/target')
    Test-Check "merge origin/TARGET creates 'Merge branch ''target'' into target'" (@($originTargetSubjects | Where-Object { $_ -eq "Merge branch 'target' into target" }).Count -eq 1) (($originTargetSubjects | Select-Object -First 6) -join ' | ')
    Test-Check 'merge origin/TARGET: local TARGET tree is not the old tree (a real merge happened)' ((Get-BranchTree -RepoPath $mCase.BranchRepo -Branch 'target') -ne $targetTreeBeforeOriginTarget)
    Test-OriginUnchanged -Label 'merge origin/ variants'
    Assert-MergeCleanup -Label 'merge origin/ variants' -Case $mCase

    $selfRefsBefore = Get-LocalRefsText -RepoPath $mCase.BranchRepo
    $targetTipBeforeSelf = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target'
    $plainSelf = Invoke-Catch { Invoke-LibMerge -Case $mCase -Target 'target' -Sources @('target') }
    Test-Check 'merge plain self-source is refused with ExitCode 2' ($plainSelf.Threw -and $plainSelf.ExitCode -eq 2 -and $plainSelf.Message -match "cannot merge branch 'target' into itself") (Get-ThrowDetail $plainSelf)
    Test-Check 'merge plain self-source leaves the target tip unchanged' ((Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target') -eq $targetTipBeforeSelf)
    $caseSelf = Invoke-Catch { Invoke-LibMerge -Case $mCase -Target 'target' -Sources @('TARGET') }
    Test-Check 'merge self-source refusal is case-insensitive (TARGET)' ($caseSelf.Threw -and $caseSelf.ExitCode -eq 2 -and $caseSelf.Message -match "cannot merge branch 'target' into itself") (Get-ThrowDetail $caseSelf)
    $mixedSelf = Invoke-Catch { Invoke-LibMerge -Case $mCase -Target 'target' -Sources @('s1', 'target') }
    Test-Check 'merge self-source among other sources is refused with ExitCode 2' ($mixedSelf.Threw -and $mixedSelf.ExitCode -eq 2 -and $mixedSelf.Message -match "cannot merge branch 'target' into itself") (Get-ThrowDetail $mixedSelf)
    Test-Check 'merge self-source refusals leave local refs and target tip unchanged' ((Get-LocalRefsText -RepoPath $mCase.BranchRepo) -eq $selfRefsBefore -and (Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target') -eq $targetTipBeforeSelf)
    Test-OriginUnchanged -Label 'merge self-source refusals'
    Assert-MergeCleanup -Label 'merge self-source refusals' -Case $mCase

    # =======================================================================
    Test-Section 'Merge refusals: missing/remote-only target, no sources, missing sources'
    # =======================================================================
    $missingTargetCase = New-BranchCase 'merge-missing-target'
    $missingTarget = Invoke-Catch { Invoke-LibMerge -Case $missingTargetCase -Target 'nope' -Sources @('2022') }
    Test-Check 'merge into a missing local target: ExitCode 2' ($missingTarget.Threw -and $missingTarget.ExitCode -eq 2) (Get-ThrowDetail $missingTarget)
    Test-Check "merge into a missing target: error says 'nope' is not a local branch" ($missingTarget.Threw -and $missingTarget.Message -match "'nope' is not a local branch") (Get-ShortText $missingTarget.Message)
    Test-Check 'merge into a missing target: hints say to create it first / only local branches' ($missingTarget.Threw -and (Get-ThrownHintText $missingTarget) -match 'Create it first' -and (Get-ThrownHintText $missingTarget) -match 'Only local branches can be merged into') (Get-ThrownHintText $missingTarget)
    Test-Check 'merge into a missing target creates no target branch' ((Get-RefCommit -RepoPath $missingTargetCase.BranchRepo -Ref 'refs/heads/nope') -eq '')
    $remoteOnlyTarget = Invoke-Catch { Invoke-LibMerge -Case $missingTargetCase -Target 'beta' -Sources @('2022') }
    Test-Check 'merge into a remote-only target: ExitCode 2 and no local beta is created' ($remoteOnlyTarget.Threw -and $remoteOnlyTarget.ExitCode -eq 2 -and $remoteOnlyTarget.Message -match "'beta' is not a local branch" -and (Get-RefCommit -RepoPath $missingTargetCase.BranchRepo -Ref 'refs/heads/beta') -eq '') (Get-ThrowDetail $remoteOnlyTarget)
    Test-OriginUnchanged -Label 'merge missing target'
    Assert-MergeCleanup -Label 'merge missing target' -Case $missingTargetCase

    $noSourceRefsBefore = Get-LocalRefsText -RepoPath $mCase.BranchRepo
    $targetTipBeforeNoSource = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target'
    $noSources = Invoke-Catch { Invoke-LibMerge -Case $mCase -Target 'target' -Sources @() }
    Test-Check 'merge with no sources: ExitCode 2 and a clear message' ($noSources.Threw -and $noSources.ExitCode -eq 2 -and $noSources.Message -match 'no source branch was given to merge') (Get-ThrowDetail $noSources)
    Test-Check 'merge with no sources: hints say to select at least one branch' ($noSources.Threw -and (Get-ThrownHintText $noSources) -match 'Select at least one branch')
    Test-Check 'merge with no sources: target tip and refs unchanged' ((Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target') -eq $targetTipBeforeNoSource -and (Get-LocalRefsText -RepoPath $mCase.BranchRepo) -eq $noSourceRefsBefore)
    Test-OriginUnchanged -Label 'merge no sources'
    Assert-MergeCleanup -Label 'merge no sources' -Case $mCase

    $missingSourceRefsBefore = Get-LocalRefsText -RepoPath $mCase.BranchRepo
    $targetTipBeforeMissing = Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target'
    $targetTreeBeforeMissing = Get-BranchTree -RepoPath $mCase.BranchRepo -Branch 'target'
    $missingMergeSource = Invoke-Catch { Invoke-LibMerge -Case $mCase -Target 'target' -Sources @('no-such-source') }
    Test-Check 'merge from a missing source: ExitCode 4 and the not-found message' ($missingMergeSource.Threw -and $missingMergeSource.ExitCode -eq 4 -and $missingMergeSource.Message -match "branch 'no-such-source' was not found") (Get-ThrowDetail $missingMergeSource)
    Test-Check 'merge from a missing source: target tip/tree unchanged' ((Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target') -eq $targetTipBeforeMissing -and (Get-BranchTree -RepoPath $mCase.BranchRepo -Branch 'target') -eq $targetTreeBeforeMissing)
    Test-Check 'merge from a missing source: local refs unchanged' ((Get-LocalRefsText -RepoPath $mCase.BranchRepo) -eq $missingSourceRefsBefore)
    $missingOriginSource = Invoke-Catch { Invoke-LibMerge -Case $mCase -Target 'target' -Sources @('origin/no-such-remote') }
    Test-Check 'merge from a missing origin/ source: ExitCode 4, target unchanged' ($missingOriginSource.Threw -and $missingOriginSource.ExitCode -eq 4 -and $missingOriginSource.Message -match "branch 'no-such-remote' was not found" -and (Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target') -eq $targetTipBeforeMissing) (Get-ThrowDetail $missingOriginSource)
    $cleanThenMissing = Invoke-Catch { Invoke-LibMerge -Case $mCase -Target 'target' -Sources @('other', 'no-such-source') }
    Test-Check 'merge with a clean source followed by a missing source: ExitCode 4 and nothing merged' ($cleanThenMissing.Threw -and $cleanThenMissing.ExitCode -eq 4 -and (Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'target') -eq $targetTipBeforeMissing -and (Get-BranchFile -RepoPath $mCase.BranchRepo -Branch 'target' -FilePath 'other.txt') -eq '') (Get-ThrowDetail $cleanThenMissing)
    Test-Check 'merge missing-source refusals do not change the other branches' ((Get-BranchTip -RepoPath $mCase.BranchRepo -Branch 'other') -eq $mOtherTip)
    Test-OriginUnchanged -Label 'merge missing sources'
    Assert-MergeCleanup -Label 'merge missing sources' -Case $mCase

    # =======================================================================
    Test-Section 'Merge: 3-source conflict atomic rollback (tip + tree unchanged)'
    # =======================================================================
    $conflictCase = New-BranchCase 'merge-conflict'
    [void](Invoke-LibCreate -Case $conflictCase -Name 'conflict-target' -From '2022')
    Add-LocalCommit -BranchRepo $conflictCase.BranchRepo -Branch 'conflict-target' -FilePath 'target.txt' -Content 'target content' -Message 'target commit'
    [void](Invoke-LibCreate -Case $conflictCase -Name 'c_clean' -From '2022')
    Add-LocalCommit -BranchRepo $conflictCase.BranchRepo -Branch 'c_clean' -FilePath 'clean.txt' -Content 'clean content' -Message 'clean commit'
    [void](Invoke-LibCreate -Case $conflictCase -Name 'c_a' -From '2022')
    Add-LocalCommit -BranchRepo $conflictCase.BranchRepo -Branch 'c_a' -FilePath 'shared.txt' -Content 'A' -Message 'A commit'
    [void](Invoke-LibCreate -Case $conflictCase -Name 'c_b' -From '2022')
    Add-LocalCommit -BranchRepo $conflictCase.BranchRepo -Branch 'c_b' -FilePath 'shared.txt' -Content 'B' -Message 'B commit'
    [void](Invoke-LibCreate -Case $conflictCase -Name 'remote-conflict-target' -From '2022')
    Add-LocalCommit -BranchRepo $conflictCase.BranchRepo -Branch 'remote-conflict-target' -FilePath 'remote-conflict-target.txt' -Content 'remote conflict target content' -Message 'remote conflict target commit'
    $ctOrigTip = Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'conflict-target'
    $ctOrigTree = Get-BranchTree -RepoPath $conflictCase.BranchRepo -Branch 'conflict-target'
    $ctCleanTip = Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'c_clean'
    $ctATip = Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'c_a'
    $ctBTip = Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'c_b'
    $ctRefsBefore = Get-LocalRefsText -RepoPath $conflictCase.BranchRepo
    $ctMerge = Invoke-Catch { Invoke-LibMerge -Case $conflictCase -Target 'conflict-target' -Sources @('c_clean', 'c_a', 'c_b') }
    Test-Check 'merge 3-source conflict: throws with ExitCode 4' ($ctMerge.Threw -and $ctMerge.ExitCode -eq 4) (Get-ThrowDetail $ctMerge)
    Test-Check 'merge 3-source conflict: error names the failed source and target and says NOTHING was changed' ($ctMerge.Threw -and $ctMerge.Message -match "auto-merge failed for source 'c_b' into branch 'conflict-target'" -and $ctMerge.Message -match 'NOTHING was changed') (Get-ShortText $ctMerge.Message)
    Test-Check "merge 3-source conflict: hint says the target was restored to the original tip" ($ctMerge.Threw -and (Get-ThrownHintText $ctMerge) -match ("Target 'conflict-target' was restored to " + $ctOrigTip.Substring(0, 12) + '\.')) (Get-ThrownHintText $ctMerge)
    Test-Check 'merge 3-source conflict: hint includes git output' ($ctMerge.Threw -and (Get-ThrownHintText $ctMerge) -match 'git said:')
    Test-Check 'merge 3-source conflict: target tip is unchanged' ((Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'conflict-target') -eq $ctOrigTip) ('tip=' + (Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'conflict-target') + ' expected=' + $ctOrigTip)
    Test-Check 'merge 3-source conflict: target tree is unchanged' ((Get-BranchTree -RepoPath $conflictCase.BranchRepo -Branch 'conflict-target') -eq $ctOrigTree)
    Test-Check 'merge 3-source conflict: earlier clean source rolled back (clean.txt not in target)' ((Get-BranchFile -RepoPath $conflictCase.BranchRepo -Branch 'conflict-target' -FilePath 'clean.txt') -eq '')
    Test-Check 'merge 3-source conflict: earlier shared.txt change rolled back (shared.txt is base)' ((Get-BranchFile -RepoPath $conflictCase.BranchRepo -Branch 'conflict-target' -FilePath 'shared.txt') -eq 'base')
    Test-Check 'merge 3-source conflict: target keeps its own content' ((Get-BranchFile -RepoPath $conflictCase.BranchRepo -Branch 'conflict-target' -FilePath 'target.txt') -eq 'target content')
    Test-Check 'merge 3-source conflict: source branches are unchanged' ((Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'c_clean') -eq $ctCleanTip -and (Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'c_a') -eq $ctATip -and (Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'c_b') -eq $ctBTip)
    Test-Check 'merge 3-source conflict: local refs unchanged' ((Get-LocalRefsText -RepoPath $conflictCase.BranchRepo) -eq $ctRefsBefore)
    Test-OriginUnchanged -Label 'merge 3-source conflict'
    Assert-MergeCleanup -Label 'merge 3-source conflict' -Case $conflictCase

    $ctAfter = Invoke-Catch { Invoke-LibMerge -Case $conflictCase -Target 'conflict-target' -Sources @('c_clean') }
    Test-Check 'merge after rollback: target is still mergeable' (-not $ctAfter.Threw -and (Get-BranchFile -RepoPath $conflictCase.BranchRepo -Branch 'conflict-target' -FilePath 'clean.txt') -eq 'clean content' -and (Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'conflict-target') -ne $ctOrigTip) (Get-ThrowDetail $ctAfter)
    Assert-MergeCleanup -Label 'merge after rollback' -Case $conflictCase

    # conflict on the first (and only) source is atomic too
    [void](Invoke-LibCreate -Case $conflictCase -Name 'single-conflict' -From '2022')
    Add-LocalCommit -BranchRepo $conflictCase.BranchRepo -Branch 'single-conflict' -FilePath 'shared.txt' -Content 'target shared' -Message 'single conflict target commit'
    $scOrigTip = Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'single-conflict'
    $scOrigTree = Get-BranchTree -RepoPath $conflictCase.BranchRepo -Branch 'single-conflict'
    $scMerge = Invoke-Catch { Invoke-LibMerge -Case $conflictCase -Target 'single-conflict' -Sources @('c_a') }
    Test-Check 'merge single-source conflict: ExitCode 4 and target tip/tree unchanged' ($scMerge.Threw -and $scMerge.ExitCode -eq 4 -and (Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'single-conflict') -eq $scOrigTip -and (Get-BranchTree -RepoPath $conflictCase.BranchRepo -Branch 'single-conflict') -eq $scOrigTree) (Get-ThrowDetail $scMerge)
    Test-Check 'merge single-source conflict: error names c_a and the target' ($scMerge.Threw -and $scMerge.Message -match "auto-merge failed for source 'c_a' into branch 'single-conflict'") (Get-ShortText $scMerge.Message)
    Test-OriginUnchanged -Label 'merge single-source conflict'
    Assert-MergeCleanup -Label 'merge single-source conflict' -Case $conflictCase

    # conflict with a remote source after a clean local source
    $rctOrigTip = Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'remote-conflict-target'
    $rctOrigTree = Get-BranchTree -RepoPath $conflictCase.BranchRepo -Branch 'remote-conflict-target'
    $rctRefsBefore = Get-LocalRefsText -RepoPath $conflictCase.BranchRepo
    $rctMerge = Invoke-Catch { Invoke-LibMerge -Case $conflictCase -Target 'remote-conflict-target' -Sources @('c_a', 'rconflict') }
    Test-Check 'merge conflict with a remote source: ExitCode 4, names rconflict, target tip/tree unchanged' ($rctMerge.Threw -and $rctMerge.ExitCode -eq 4 -and $rctMerge.Message -match "auto-merge failed for source 'rconflict' into branch 'remote-conflict-target'" -and (Get-BranchTip -RepoPath $conflictCase.BranchRepo -Branch 'remote-conflict-target') -eq $rctOrigTip -and (Get-BranchTree -RepoPath $conflictCase.BranchRepo -Branch 'remote-conflict-target') -eq $rctOrigTree) (Get-ThrowDetail $rctMerge)
    Test-Check 'merge conflict with a remote source: local refs unchanged and shared.txt still base' ((Get-LocalRefsText -RepoPath $conflictCase.BranchRepo) -eq $rctRefsBefore -and (Get-BranchFile -RepoPath $conflictCase.BranchRepo -Branch 'remote-conflict-target' -FilePath 'shared.txt') -eq 'base')
    Test-OriginUnchanged -Label 'merge remote source conflict'
    Assert-MergeCleanup -Label 'merge remote source conflict' -Case $conflictCase

    # =======================================================================
    Test-Section 'Merge: missing git identity'
    # =======================================================================
    $identCase = New-BranchCase 'merge-identity'
    [void](Invoke-LibCreate -Case $identCase -Name 'ident-target' -From '2022')
    Add-LocalCommit -BranchRepo $identCase.BranchRepo -Branch 'ident-target' -FilePath 'ident-target.txt' -Content 'ident target content' -Message 'ident target commit'
    [void](Invoke-LibCreate -Case $identCase -Name 'ident-source' -From '2022')
    Add-LocalCommit -BranchRepo $identCase.BranchRepo -Branch 'ident-source' -FilePath 'ident-source.txt' -Content 'ident source content' -Message 'ident source commit'
    $identTargetTip = Get-BranchTip -RepoPath $identCase.BranchRepo -Branch 'ident-target'
    $identTargetTree = Get-BranchTree -RepoPath $identCase.BranchRepo -Branch 'ident-target'
    $identRefsBefore = Get-LocalRefsText -RepoPath $identCase.BranchRepo
    Clear-TestIdentity
    try {
        $identMerge = Invoke-Catch { Invoke-LibMerge -Case $identCase -Target 'ident-target' -Sources @('ident-source') }
    } finally {
        Set-TestIdentity
    }
    Test-Check 'merge without a git identity: ExitCode 4' ($identMerge.Threw -and $identMerge.ExitCode -eq 4) (Get-ThrowDetail $identMerge)
    Test-Check 'merge without a git identity: clear message names identity and user.name' ($identMerge.Threw -and $identMerge.Message -match 'git author identity is not configured' -and $identMerge.Message -match 'user\.name') (Get-ShortText $identMerge.Message)
    Test-Check 'merge without a git identity: hint shows how to configure user.name/email' ($identMerge.Threw -and (Get-ThrownHintText $identMerge) -match 'git config --global user\.name' -and (Get-ThrownHintText $identMerge) -match 'user\.email') (Get-ThrownHintText $identMerge)
    Test-Check 'merge without a git identity: target tip/tree and local refs unchanged' ((Get-BranchTip -RepoPath $identCase.BranchRepo -Branch 'ident-target') -eq $identTargetTip -and (Get-BranchTree -RepoPath $identCase.BranchRepo -Branch 'ident-target') -eq $identTargetTree -and (Get-LocalRefsText -RepoPath $identCase.BranchRepo) -eq $identRefsBefore)
    Test-OriginUnchanged -Label 'merge missing identity'
    Assert-MergeCleanup -Label 'merge missing identity' -Case $identCase

    # =======================================================================
    Test-Section 'Merge: user worktree guard (exit 2), then merge after removal'
    # =======================================================================
    $wtCase = New-BranchCase 'merge-worktree'
    [void](Invoke-LibCreate -Case $wtCase -Name 'wt-target' -From '2022')
    Add-LocalCommit -BranchRepo $wtCase.BranchRepo -Branch 'wt-target' -FilePath 'wt-target.txt' -Content 'wt target content' -Message 'wt target commit'
    [void](Invoke-LibCreate -Case $wtCase -Name 'wt-source' -From '2022')
    Add-LocalCommit -BranchRepo $wtCase.BranchRepo -Branch 'wt-source' -FilePath 'wt-source.txt' -Content 'wt source content' -Message 'wt source commit'
    $wtUserPath = Join-Path $wtCase.Dir 'user-worktree'
    [void](Invoke-FixtureGit -RepoPath $wtCase.BranchRepo -GitArgs @('worktree', 'add', '--quiet', $wtUserPath, 'wt-target'))
    $wtTargetTip = Get-BranchTip -RepoPath $wtCase.BranchRepo -Branch 'wt-target'
    $wtTargetTree = Get-BranchTree -RepoPath $wtCase.BranchRepo -Branch 'wt-target'
    $wtSourceTip = Get-BranchTip -RepoPath $wtCase.BranchRepo -Branch 'wt-source'
    $wtRefsBefore = Get-LocalRefsText -RepoPath $wtCase.BranchRepo
    Test-Check 'fixture: user worktree has wt-target checked out' ((Test-Path -LiteralPath (Join-Path $wtUserPath 'wt-target.txt')) -and (Get-GitText -RepoPath $wtUserPath -GitArgs @('symbolic-ref', '--short', 'HEAD')) -eq 'wt-target' -and @(Get-WorktreePaths -RepoPath $wtCase.BranchRepo).Count -eq 2)
    $wtGuard = Invoke-Catch { Invoke-LibMerge -Case $wtCase -Target 'wt-target' -Sources @('wt-source') }
    Test-Check 'user worktree guard: ExitCode 2' ($wtGuard.Threw -and $wtGuard.ExitCode -eq 2) (Get-ThrowDetail $wtGuard)
    Test-Check 'user worktree guard: error names the branch and the user worktree path' ($wtGuard.Threw -and $wtGuard.Message -match "local branch 'wt-target' is checked out in another worktree" -and $wtGuard.Message -match [regex]::Escape($wtUserPath)) (Get-ShortText $wtGuard.Message)
    Test-Check 'user worktree guard: hints include TARGET was not changed and how to proceed' ($wtGuard.Threw -and (Get-ThrownHintText $wtGuard) -match 'TARGET was not changed\.' -and (Get-ThrownHintText $wtGuard) -match 'Switch that worktree away') (Get-ThrownHintText $wtGuard)
    Test-Check 'user worktree guard: target tip/tree and local refs unchanged' ((Get-BranchTip -RepoPath $wtCase.BranchRepo -Branch 'wt-target') -eq $wtTargetTip -and (Get-BranchTree -RepoPath $wtCase.BranchRepo -Branch 'wt-target') -eq $wtTargetTree -and (Get-LocalRefsText -RepoPath $wtCase.BranchRepo) -eq $wtRefsBefore)
    Test-Check 'user worktree guard: the user worktree still has wt-target checked out unchanged' ((Get-GitText -RepoPath $wtUserPath -GitArgs @('symbolic-ref', '--short', 'HEAD')) -eq 'wt-target' -and (Get-GitText -RepoPath $wtUserPath -GitArgs @('rev-parse', 'HEAD')) -eq $wtTargetTip -and (Get-Content -LiteralPath (Join-Path $wtUserPath 'wt-target.txt') -Raw).Trim() -eq 'wt target content' -and -not (Test-Path -LiteralPath (Join-Path $wtUserPath 'wt-source.txt')))
    Test-Check 'user worktree guard: worktree list still shows the user worktree and no temp worktree' (@(Get-WorktreePaths -RepoPath $wtCase.BranchRepo).Count -eq 2 -and @(Get-TempMergeDirs -BranchRepoPath $wtCase.BranchRepo).Count -eq 0 -and (@(Get-WorktreePaths -RepoPath $wtCase.BranchRepo) -contains $wtUserPath))
    $wtCaseGuard = Invoke-Catch { Invoke-LibMerge -Case $wtCase -Target 'WT-TARGET' -Sources @('wt-source') }
    Test-Check 'user worktree guard: target name is matched case-insensitively' ($wtCaseGuard.Threw -and $wtCaseGuard.ExitCode -eq 2 -and $wtCaseGuard.Message -match "local branch 'wt-target' is checked out in another worktree") (Get-ThrowDetail $wtCaseGuard)
    $opsGuard = Invoke-Ops -Case $wtCase -Operation 'merge' -Extra @('-Target', 'wt-target', '-Merge', 'wt-source')
    Test-Check 'user worktree guard via BranchOps: exits 2 with ERROR, the worktree path and TARGET hint' ($opsGuard.ExitCode -eq 2 -and $opsGuard.Output -match '(?m)^ERROR: ' -and $opsGuard.Output -match "local branch 'wt-target' is checked out in another worktree" -and $opsGuard.Output -match [regex]::Escape($wtUserPath) -and $opsGuard.Output -match '  - TARGET was not changed\.') ('exit=' + $opsGuard.ExitCode + ' output=' + (Get-ShortText $opsGuard.Output))
    Test-Check 'user worktree guard: target tip unchanged after the BranchOps attempt' ((Get-BranchTip -RepoPath $wtCase.BranchRepo -Branch 'wt-target') -eq $wtTargetTip -and (Get-RefCommit -RepoPath $wtCase.BranchRepo -Ref 'refs/heads/wt-target') -eq $wtTargetTip)
    Test-OriginUnchanged -Label 'user worktree guard'
    [void](Invoke-FixtureGit -RepoPath $wtCase.BranchRepo -GitArgs @('worktree', 'remove', '--force', $wtUserPath))
    Test-Check 'fixture: user worktree removed' (-not (Test-Path -LiteralPath $wtUserPath) -and @(Get-WorktreePaths -RepoPath $wtCase.BranchRepo).Count -eq 1)
    $wtAfter = Invoke-Catch { Invoke-LibMerge -Case $wtCase -Target 'wt-target' -Sources @('wt-source') }
    Test-Check 'user worktree guard: merge succeeds after the user worktree is removed' (-not $wtAfter.Threw -and (Get-BranchTip -RepoPath $wtCase.BranchRepo -Branch 'wt-target') -ne $wtTargetTip -and (Get-BranchFile -RepoPath $wtCase.BranchRepo -Branch 'wt-target' -FilePath 'wt-source.txt') -eq 'wt source content' -and (Get-BranchFile -RepoPath $wtCase.BranchRepo -Branch 'wt-target' -FilePath 'wt-target.txt') -eq 'wt target content') (Get-ThrowDetail $wtAfter)
    Test-Check 'user worktree guard: merge after removal includes the source tip' (Test-IsAncestor -RepoPath $wtCase.BranchRepo -Ancestor $wtSourceTip -Descendant ([string]$wtAfter.Result.NewTip))
    Test-Check 'user worktree guard: merge after removal creates a merge commit' ((Get-MergeCommitCount -RepoPath $wtCase.BranchRepo -Ref 'refs/heads/wt-target') -eq 1)
    Test-OriginUnchanged -Label 'merge after worktree removal'
    Assert-MergeCleanup -Label 'merge after worktree removal' -Case $wtCase

    # =======================================================================
    Test-Section 'Merge: lock busy (exit 75 via library and BranchOps)'
    # =======================================================================
    $mergeLockCase = New-BranchCase 'merge-lock'
    [void](Invoke-LibCreate -Case $mergeLockCase -Name 'lock-target' -From '2022')
    Add-LocalCommit -BranchRepo $mergeLockCase.BranchRepo -Branch 'lock-target' -FilePath 'lock-target.txt' -Content 'lock target content' -Message 'lock target commit'
    [void](Invoke-LibCreate -Case $mergeLockCase -Name 'lock-source' -From '2022')
    Add-LocalCommit -BranchRepo $mergeLockCase.BranchRepo -Branch 'lock-source' -FilePath 'lock-source.txt' -Content 'lock source content' -Message 'lock source commit'
    $mlTargetTip = Get-BranchTip -RepoPath $mergeLockCase.BranchRepo -Branch 'lock-target'
    $mlRefsBefore = Get-LocalRefsText -RepoPath $mergeLockCase.BranchRepo
    $heldMergeLock = Open-HeldLock -BranchRepoPath $mergeLockCase.BranchRepo
    try {
        $libMergeLocked = Invoke-Catch { Invoke-LibMerge -Case $mergeLockCase -Target 'lock-target' -Sources @('lock-source') }
        Test-Check 'lock busy: merge throws with ExitCode 75' ($libMergeLocked.Threw -and $libMergeLocked.ExitCode -eq 75) (Get-ThrowDetail $libMergeLocked)
        Test-Check 'lock busy: merge error says another local branch operation is running and carries the wait hint' ($libMergeLocked.Threw -and $libMergeLocked.Message -match 'another local branch operation is running' -and (Get-ThrownHintText $libMergeLocked) -match 'Wait for it to finish') (Get-ShortText $libMergeLocked.Message)
        Test-Check 'lock busy: merge leaves the target tip and refs unchanged' ((Get-BranchTip -RepoPath $mergeLockCase.BranchRepo -Branch 'lock-target') -eq $mlTargetTip -and (Get-LocalRefsText -RepoPath $mergeLockCase.BranchRepo) -eq $mlRefsBefore)
        $opsMergeLocked = Invoke-Ops -Case $mergeLockCase -Operation 'merge' -Extra @('-Target', 'lock-target', '-Merge', 'lock-source')
        Test-Check 'lock busy: BranchOps merge exits 75 with ERROR and the wait hint' ($opsMergeLocked.ExitCode -eq 75 -and $opsMergeLocked.Output -match '(?m)^ERROR: ' -and $opsMergeLocked.Output -match 'another local branch operation is running' -and $opsMergeLocked.Output -match '  - Wait for it to finish') ('exit=' + $opsMergeLocked.ExitCode + ' output=' + (Get-ShortText $opsMergeLocked.Output))
        Test-Check 'lock busy: BranchOps merge leaves the target tip unchanged' ((Get-BranchTip -RepoPath $mergeLockCase.BranchRepo -Branch 'lock-target') -eq $mlTargetTip)
    } finally {
        $heldMergeLock.Dispose()
    }
    $mlAfter = Invoke-Catch { Invoke-LibMerge -Case $mergeLockCase -Target 'lock-target' -Sources @('lock-source') }
    Test-Check 'lock released: merge succeeds after the lock is released' (-not $mlAfter.Threw -and (Get-BranchTip -RepoPath $mergeLockCase.BranchRepo -Branch 'lock-target') -ne $mlTargetTip -and (Get-BranchFile -RepoPath $mergeLockCase.BranchRepo -Branch 'lock-target' -FilePath 'lock-source.txt') -eq 'lock source content') (Get-ThrowDetail $mlAfter)
    Test-OriginUnchanged -Label 'merge lock'
    Assert-MergeCleanup -Label 'merge lock' -Case $mergeLockCase

    # =======================================================================
    Test-Section 'BranchOps.ps1 list: text/JSON, empty + local state, remote-failure tolerance'
    # =======================================================================
    $listCase = New-BranchCase 'ops-list'
    $listMissingJsonRun = Invoke-Ops -Case $listCase -Operation 'list' -Json
    $listMissingJsonParsed = ConvertFrom-JsonText -Text $listMissingJsonRun.Output
    Test-Check 'ops list -Json (missing branch repo): exits 0 with parseable JSON' ($listMissingJsonRun.ExitCode -eq 0 -and $listMissingJsonParsed.Ok) ('exit=' + $listMissingJsonRun.ExitCode + ' error=' + $listMissingJsonParsed.Error + ' output=' + (Get-ShortText $listMissingJsonRun.Output))
    if ($listMissingJsonParsed.Ok) {
        $lj = $listMissingJsonParsed.Value
        $ljKeys = @($lj.PSObject.Properties.Name)
        Test-Check 'ops list -Json: schema keys repo_url/branch_repo/branch_repo_exists/local/remote/remote_error' (($ljKeys -contains 'repo_url') -and ($ljKeys -contains 'branch_repo') -and ($ljKeys -contains 'branch_repo_exists') -and ($ljKeys -contains 'local') -and ($ljKeys -contains 'remote') -and ($ljKeys -contains 'remote_error')) (($ljKeys -join ','))
        Test-Check 'ops list -Json: repo_url and branch_repo echo the arguments' ([string]$lj.repo_url -eq $listCase.RemoteUrl -and [string]$lj.branch_repo -eq $listCase.BranchRepo) ('repo_url=' + [string]$lj.repo_url + ' branch_repo=' + [string]$lj.branch_repo)
        Test-Check 'ops list -Json: missing branch repo reports branch_repo_exists false, no locals, 8 remotes, no remote_error' ([bool]$lj.branch_repo_exists -eq $false -and @($lj.local).Count -eq 0 -and @($lj.remote).Count -eq 8 -and [string]$lj.remote_error -eq '') ('exists=' + [string]$lj.branch_repo_exists + ' local=' + @($lj.local).Count + ' remote=' + @($lj.remote).Count)
        $ljRemoteNames = @($lj.remote | ForEach-Object { [string]$_.name })
        Test-Check 'ops list -Json: remote names are sorted' (($ljRemoteNames -join '|') -eq '2022|beta|delta|feature/x|foo|gamma|rconflict|target') (($ljRemoteNames -join '|'))
    } else {
        Test-Check 'ops list -Json: schema keys repo_url/branch_repo/branch_repo_exists/local/remote/remote_error' $false $listMissingJsonParsed.Error
        Test-Check 'ops list -Json: repo_url and branch_repo echo the arguments' $false $listMissingJsonParsed.Error
        Test-Check 'ops list -Json: missing branch repo reports branch_repo_exists false, no locals, 8 remotes, no remote_error' $false $listMissingJsonParsed.Error
        Test-Check 'ops list -Json: remote names are sorted' $false $listMissingJsonParsed.Error
    }
    Test-Check 'ops list: read-only, missing branch repo is not created' (-not (Test-Path -LiteralPath $listCase.BranchRepo))
    Test-Check 'ops list: read-only, no lock file is created' (-not (Test-Path -LiteralPath (Get-LockPath -BranchRepoPath $listCase.BranchRepo)))

    $listMissingTextRun = Invoke-Ops -Case $listCase -Operation 'list'
    Test-Check 'ops list (text, missing branch repo): exits 0' ($listMissingTextRun.ExitCode -eq 0) ('exit=' + $listMissingTextRun.ExitCode + ' output=' + (Get-ShortText $listMissingTextRun.Output))
    Test-Check 'ops list (text): prints local header, (none) and remote header' ($listMissingTextRun.Output -match [regex]::Escape('Local branches (local only; in ' + $listCase.BranchRepo + '):') -and $listMissingTextRun.Output -match '  \(none\)' -and $listMissingTextRun.Output -match [regex]::Escape('Remote branches (' + $listCase.RemoteUrl + '):')) (Get-ShortText $listMissingTextRun.Output)
    Test-Check 'ops list (text): lists remote names with short hashes' ($listMissingTextRun.Output -match '2022\s+[0-9a-f]{8}' -and $listMissingTextRun.Output -match 'beta\s+[0-9a-f]{8}' -and $listMissingTextRun.Output -match 'feature/x\s+[0-9a-f]{8}')
    Test-Check 'ops list (text): no warning or ERROR when the remote works' (-not ($listMissingTextRun.Output -match 'warning:') -and -not ($listMissingTextRun.Output -match 'ERROR:'))
    Test-Check 'ops list: still read-only after the text listing' (-not (Test-Path -LiteralPath $listCase.BranchRepo) -and -not (Test-Path -LiteralPath (Get-LockPath -BranchRepoPath $listCase.BranchRepo)))

    [void](Invoke-LibCreate -Case $listCase -Name 'list-local-one' -From '2022')
    Add-LocalCommit -BranchRepo $listCase.BranchRepo -Branch 'list-local-one' -FilePath 'list-one.txt' -Content 'list one content' -Message 'list local one subject'
    [void](Invoke-LibCreate -Case $listCase -Name 'list-local-two' -From 'beta')
    Add-LocalCommit -BranchRepo $listCase.BranchRepo -Branch 'list-local-two' -FilePath 'list-two.txt' -Content 'list two content' -Message 'list local two subject'
    $listRefsBefore = Get-LocalRefsText -RepoPath $listCase.BranchRepo
    # The lock file is left on disk (not held) after create; remove it so the
    # next check proves that a read-only list does not create one.
    Remove-Item -LiteralPath (Get-LockPath -BranchRepoPath $listCase.BranchRepo) -Force -ErrorAction SilentlyContinue
    Test-Check 'fixture: no lock file before the read-only list' (-not (Test-Path -LiteralPath (Get-LockPath -BranchRepoPath $listCase.BranchRepo)))

    $listTextRun = Invoke-Ops -Case $listCase -Operation 'list'
    Test-Check 'ops list (text, with locals): exits 0' ($listTextRun.ExitCode -eq 0) ('exit=' + $listTextRun.ExitCode + ' output=' + (Get-ShortText $listTextRun.Output))
    Test-Check 'ops list (text): local section lists both local branches' ($listTextRun.Output -match [regex]::Escape('Local branches (local only; in ' + $listCase.BranchRepo + '):') -and $listTextRun.Output -match 'list-local-one' -and $listTextRun.Output -match 'list-local-two')
    Test-Check 'ops list (text): local branches show 8-char short hashes and subjects' ($listTextRun.Output -match 'list-local-one\s+[0-9a-f]{8}\s+list local one subject' -and $listTextRun.Output -match 'list-local-two\s+[0-9a-f]{8}\s+list local two subject') (Get-ShortText $listTextRun.Output)
    Test-Check 'ops list (text): remote section still lists remote branches' ($listTextRun.Output -match 'Remote branches' -and $listTextRun.Output -match '2022\s+[0-9a-f]{8}' -and $listTextRun.Output -match 'beta\s+[0-9a-f]{8}')
    Test-Check 'ops list (text): no (none) placeholder and no warning with locals + reachable remote' (-not ($listTextRun.Output -match '\(none\)') -and -not ($listTextRun.Output -match 'warning:'))
    Test-Check 'ops list: local refs are unchanged by listing' ((Get-LocalRefsText -RepoPath $listCase.BranchRepo) -eq $listRefsBefore)

    $listJsonRun = Invoke-Ops -Case $listCase -Operation 'list' -Json
    $listJsonParsed = ConvertFrom-JsonText -Text $listJsonRun.Output
    Test-Check 'ops list -Json (with locals): exits 0 with parseable JSON' ($listJsonRun.ExitCode -eq 0 -and $listJsonParsed.Ok) ('exit=' + $listJsonRun.ExitCode + ' error=' + $listJsonParsed.Error + ' output=' + (Get-ShortText $listJsonRun.Output))
    if ($listJsonParsed.Ok) {
        $lj = $listJsonParsed.Value
        Test-Check 'ops list -Json: branch_repo_exists true' ([bool]$lj.branch_repo_exists -eq $true)
        $ljLocal = @($lj.local)
        Test-Check 'ops list -Json: two local branches, sorted by name' ($ljLocal.Count -eq 2 -and (($ljLocal | ForEach-Object { [string]$_.name }) -join '|') -eq 'list-local-one|list-local-two') ('count=' + $ljLocal.Count + ' names=' + (($ljLocal | ForEach-Object { [string]$_.name }) -join ','))
        $localShapesOk = $true
        $localShapeDetail = @()
        foreach ($entry in $ljLocal) {
            $entryNames = @($entry.PSObject.Properties.Name)
            $commit = [string]$entry.commit
            $short = [string]$entry.short
            $subject = [string]$entry.subject
            if (-not (($entryNames -contains 'name') -and ($entryNames -contains 'commit') -and ($entryNames -contains 'short') -and ($entryNames -contains 'subject'))) { $localShapesOk = $false; $localShapeDetail += ([string]$entry.name + ': keys=' + ($entryNames -join ',')) }
            if ($commit -notmatch '^[0-9a-f]{40}$') { $localShapesOk = $false; $localShapeDetail += ([string]$entry.name + ': commit=' + $commit) }
            if ($short -ne $commit.Substring(0, [Math]::Min(8, $commit.Length))) { $localShapesOk = $false; $localShapeDetail += ([string]$entry.name + ': short=' + $short) }
            if (-not $subject) { $localShapesOk = $false; $localShapeDetail += ([string]$entry.name + ': empty subject') }
        }
        Test-Check 'ops list -Json: local entries have name/commit(40 hex)/short(8)/subject' $localShapesOk (($localShapeDetail | Select-Object -First 3) -join ' ; ')
        $oneEntry = @($ljLocal | Where-Object { [string]$_.name -eq 'list-local-one' })
        Test-Check 'ops list -Json: local subject matches the commit subject' ($oneEntry.Count -eq 1 -and [string]$oneEntry[0].subject -eq 'list local one subject')
        Test-Check 'ops list -Json: local commit/short match the branch tip' ($oneEntry.Count -eq 1 -and [string]$oneEntry[0].commit -eq (Get-BranchTip -RepoPath $listCase.BranchRepo -Branch 'list-local-one') -and [string]$oneEntry[0].short -eq (Get-BranchTip -RepoPath $listCase.BranchRepo -Branch 'list-local-one').Substring(0, 8))
        $ljRemote = @($lj.remote)
        $remoteShapesOk = $true
        $remoteShapeDetail = @()
        foreach ($entry in $ljRemote) {
            $entryCommit = [string]$entry.commit
            $entryShort = [string]$entry.short
            $entryName = [string]$entry.name
            if ($entryCommit -notmatch '^[0-9a-f]{40}$') { $remoteShapesOk = $false; $remoteShapeDetail += ($entryName + ': commit=' + $entryCommit) }
            elseif ($entryShort -ne $entryCommit.Substring(0, 8)) { $remoteShapesOk = $false; $remoteShapeDetail += ($entryName + ': short=' + $entryShort) }
            elseif (-not $entryName) { $remoteShapesOk = $false; $remoteShapeDetail += 'empty name' }
        }
        Test-Check 'ops list -Json: eight remote entries with commit/short/name' ($ljRemote.Count -eq 8 -and $remoteShapesOk) (('count=' + $ljRemote.Count + ' ') + (($remoteShapeDetail | Select-Object -First 3) -join ' ; '))
        Test-Check 'ops list -Json: remote_error is empty when the remote works' ([string]$lj.remote_error -eq '')
    } else {
        Test-Check 'ops list -Json: branch_repo_exists true' $false $listJsonParsed.Error
        Test-Check 'ops list -Json: two local branches, sorted by name' $false $listJsonParsed.Error
        Test-Check 'ops list -Json: local entries have name/commit(40 hex)/short(8)/subject' $false $listJsonParsed.Error
        Test-Check 'ops list -Json: local subject matches the commit subject' $false $listJsonParsed.Error
        Test-Check 'ops list -Json: local commit/short match the branch tip' $false $listJsonParsed.Error
        Test-Check 'ops list -Json: eight remote entries with commit/short/name' $false $listJsonParsed.Error
        Test-Check 'ops list -Json: remote_error is empty when the remote works' $false $listJsonParsed.Error
    }
    Test-Check 'ops list: no lock file after listing' (-not (Test-Path -LiteralPath (Get-LockPath -BranchRepoPath $listCase.BranchRepo)))

    # remote failure is tolerated: exit 0, local branches still listed, warning/remote_error set
    $listOfflineJsonRun = Invoke-Ops -Case $listCase -Operation 'list' -Json -RepoUrl $listCase.OfflineUrl
    $listOfflineJsonParsed = ConvertFrom-JsonText -Text $listOfflineJsonRun.Output
    Test-Check 'ops list -Json (unreachable remote): exits 0 with parseable JSON only' ($listOfflineJsonRun.ExitCode -eq 0 -and $listOfflineJsonParsed.Ok -and -not ($listOfflineJsonRun.Output -match 'warning:')) ('exit=' + $listOfflineJsonRun.ExitCode + ' error=' + $listOfflineJsonParsed.Error + ' output=' + (Get-ShortText $listOfflineJsonRun.Output))
    if ($listOfflineJsonParsed.Ok) {
        $lj = $listOfflineJsonParsed.Value
        Test-Check 'ops list -Json (unreachable remote): local branches still returned' (@($lj.local).Count -eq 2 -and (($lj.local | ForEach-Object { [string]$_.name }) -join '|') -eq 'list-local-one|list-local-two')
        Test-Check 'ops list -Json (unreachable remote): remote is empty and remote_error is set' (@($lj.remote).Count -eq 0 -and [string]$lj.remote_error -ne '') ('remote=' + @($lj.remote).Count + ' remote_error=' + (Get-ShortText ([string]$lj.remote_error)))
        Test-Check 'ops list -Json (unreachable remote): branch_repo_exists stays true' ([bool]$lj.branch_repo_exists -eq $true)
    } else {
        Test-Check 'ops list -Json (unreachable remote): local branches still returned' $false $listOfflineJsonParsed.Error
        Test-Check 'ops list -Json (unreachable remote): remote is empty and remote_error is set' $false $listOfflineJsonParsed.Error
        Test-Check 'ops list -Json (unreachable remote): branch_repo_exists stays true' $false $listOfflineJsonParsed.Error
    }
    $listOfflineTextRun = Invoke-Ops -Case $listCase -Operation 'list' -RepoUrl $listCase.OfflineUrl
    Test-Check 'ops list (text, unreachable remote): exits 0 and warns' ($listOfflineTextRun.ExitCode -eq 0 -and $listOfflineTextRun.Output -match 'warning: could not list remote branches:' -and $listOfflineTextRun.Output -match '\(unavailable:') ('exit=' + $listOfflineTextRun.ExitCode + ' output=' + (Get-ShortText $listOfflineTextRun.Output))
    Test-Check 'ops list (text, unreachable remote): local branches are still listed' ($listOfflineTextRun.Output -match 'list-local-one\s+[0-9a-f]{8}\s+list local one subject' -and $listOfflineTextRun.Output -match 'list-local-two\s+[0-9a-f]{8}\s+list local two subject')
    Test-Check 'ops list (text, unreachable remote): no ERROR line' (-not ($listOfflineTextRun.Output -match '(?m)^ERROR: '))

    $listEmptyUrlRun = Invoke-Ops -Case $listCase -Operation 'list' -Json -RepoUrl ''
    $listEmptyUrlParsed = ConvertFrom-JsonText -Text $listEmptyUrlRun.Output
    Test-Check 'ops list -Json (empty RepoUrl): exits 0, parseable, local branches + remote_error' ($listEmptyUrlRun.ExitCode -eq 0 -and $listEmptyUrlParsed.Ok -and @($listEmptyUrlParsed.Value.local).Count -eq 2 -and @($listEmptyUrlParsed.Value.remote).Count -eq 0 -and [string]$listEmptyUrlParsed.Value.remote_error -ne '') ('exit=' + $listEmptyUrlRun.ExitCode + ' error=' + $listEmptyUrlParsed.Error + ' output=' + (Get-ShortText $listEmptyUrlRun.Output))

    $emptyListCase = New-BranchCase 'ops-list-empty'
    [void](New-Item -ItemType Directory -Path $emptyListCase.BranchRepo -Force)
    $emptyListRun = Invoke-Ops -Case $emptyListCase -Operation 'list' -Json
    $emptyListParsed = ConvertFrom-JsonText -Text $emptyListRun.Output
    Test-Check 'ops list -Json (existing empty dir): exits 0, branch_repo_exists false, no locals, 8 remotes' ($emptyListRun.ExitCode -eq 0 -and $emptyListParsed.Ok -and [bool]$emptyListParsed.Value.branch_repo_exists -eq $false -and @($emptyListParsed.Value.local).Count -eq 0 -and @($emptyListParsed.Value.remote).Count -eq 8) ('exit=' + $emptyListRun.ExitCode + ' error=' + $emptyListParsed.Error)
    Test-Check 'ops list: existing empty dir is left untouched (still empty, read-only)' (@(Get-ChildItem -LiteralPath $emptyListCase.BranchRepo -Force).Count -eq 0)

    $badListCase = New-BranchCase 'ops-list-bad'
    [void](New-Item -ItemType Directory -Path $badListCase.BranchRepo -Force)
    Set-FixtureFile -Directory $badListCase.BranchRepo -RelativePath 'keep.txt' -Content 'keep me'
    $badListRun = Invoke-Ops -Case $badListCase -Operation 'list' -Json
    Test-Check 'ops list (non-bare path): exits 4' ($badListRun.ExitCode -eq 4) ('exit=' + $badListRun.ExitCode + ' output=' + (Get-ShortText $badListRun.Output))
    Test-Check 'ops list (non-bare path): prints ERROR, says not a bare git repository, and hints at the tool-managed repo' ($badListRun.Output -match '(?m)^ERROR: ' -and $badListRun.Output -match 'not a bare git repository' -and $badListRun.Output -match '  - It must be the tool-managed BARE repo' -and $badListRun.Output -match '  - Move the existing path away')
    Test-Check 'ops list (non-bare path): does not print JSON' (-not ($badListRun.Output -match '(?m)^\{'))
    $badListText = Invoke-Ops -Case $badListCase -Operation 'list'
    Test-Check 'ops list (text, non-bare path): exits 4 with ERROR and leaves the directory alone' ($badListText.ExitCode -eq 4 -and $badListText.Output -match '(?m)^ERROR: ' -and (Get-Content -LiteralPath (Join-Path $badListCase.BranchRepo 'keep.txt') -Raw).Trim() -eq 'keep me')

    $noPathRun = Invoke-PwshFile -ScriptPath $script:BranchOpsPath -Arguments @('-Operation', 'list', '-GitExe', $script:GitExe, '-BranchRepoPath', '', '-RepoUrl', $script:RemoteRepo)
    Test-Check 'ops list without -BranchRepoPath: exits 2 with ERROR and the Pass -BranchRepoPath hint' ($noPathRun.ExitCode -eq 2 -and $noPathRun.Output -match '(?m)^ERROR: ' -and $noPathRun.Output -match 'BranchRepoPath is empty' -and $noPathRun.Output -match '  - Pass -BranchRepoPath') ('exit=' + $noPathRun.ExitCode + ' output=' + (Get-ShortText $noPathRun.Output))
    Test-OriginUnchanged -Label 'ops list'
    Assert-MergeCleanup -Label 'ops list' -Case $listCase

    # =======================================================================
    Test-Section 'BranchOps.ps1 merge: human/JSON output and exit codes 0/2/4/75'
    # =======================================================================
    $omCase = New-BranchCase 'ops-merge'
    [void](Invoke-LibCreate -Case $omCase -Name 'ops-target' -From '2022')
    Add-LocalCommit -BranchRepo $omCase.BranchRepo -Branch 'ops-target' -FilePath 'ops-target.txt' -Content 'ops target content' -Message 'ops target commit'
    [void](Invoke-LibCreate -Case $omCase -Name 'ops-s1' -From '2022')
    Add-LocalCommit -BranchRepo $omCase.BranchRepo -Branch 'ops-s1' -FilePath 'ops-s1.txt' -Content 'ops s1 content' -Message 'ops s1 commit'
    [void](Invoke-LibCreate -Case $omCase -Name 'ops-s2' -From '2022')
    Add-LocalCommit -BranchRepo $omCase.BranchRepo -Branch 'ops-s2' -FilePath 'ops-s2.txt' -Content 'ops s2 content' -Message 'ops s2 commit'
    [void](Invoke-LibCreate -Case $omCase -Name 'c_clean' -From '2022')
    Add-LocalCommit -BranchRepo $omCase.BranchRepo -Branch 'c_clean' -FilePath 'clean.txt' -Content 'clean content' -Message 'clean commit'
    [void](Invoke-LibCreate -Case $omCase -Name 'c_a' -From '2022')
    Add-LocalCommit -BranchRepo $omCase.BranchRepo -Branch 'c_a' -FilePath 'shared.txt' -Content 'A' -Message 'A commit'
    [void](Invoke-LibCreate -Case $omCase -Name 'c_b' -From '2022')
    Add-LocalCommit -BranchRepo $omCase.BranchRepo -Branch 'c_b' -FilePath 'shared.txt' -Content 'B' -Message 'B commit'
    [void](Invoke-LibCreate -Case $omCase -Name 'ops-conflict-target' -From '2022')
    Add-LocalCommit -BranchRepo $omCase.BranchRepo -Branch 'ops-conflict-target' -FilePath 'ops-conflict-target.txt' -Content 'ops conflict target content' -Message 'ops conflict target commit'
    [void](Invoke-LibCreate -Case $omCase -Name 'ops-json-target' -From '2022')
    Add-LocalCommit -BranchRepo $omCase.BranchRepo -Branch 'ops-json-target' -FilePath 'ops-json-target.txt' -Content 'ops json target content' -Message 'ops json target commit'
    [void](Invoke-LibCreate -Case $omCase -Name 'ops-array-target' -From '2022')
    Add-LocalCommit -BranchRepo $omCase.BranchRepo -Branch 'ops-array-target' -FilePath 'ops-array-target.txt' -Content 'ops array target content' -Message 'ops array target commit'

    $omTargetBefore = Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-target'
    $omMergeRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'ops-target', '-Merge', 'ops-s1,ops-s2')
    $omTargetAfter = Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-target'
    Test-Check 'ops merge (comma form): exits 0 and advances the target' ($omMergeRun.ExitCode -eq 0 -and $omTargetAfter -ne $omTargetBefore -and $omTargetAfter -ne '') ('exit=' + $omMergeRun.ExitCode + ' output=' + (Get-ShortText $omMergeRun.Output))
    Test-Check "ops merge: prints per-source merged lines" ($omMergeRun.Output -match "source 'ops-s1': merged" -and $omMergeRun.Output -match "source 'ops-s2': merged")
    Test-Check "ops merge: prints 'merged N source(s) into local branch ...' and the merged list" ($omMergeRun.Output -match "merged 2 source\(s\) into local branch 'ops-target' \(0 already up to date\)" -and $omMergeRun.Output -match '  merged: ops-s1 ops-s2') (Get-ShortText $omMergeRun.Output)
    Test-Check 'ops merge: prints new tip with old tip (both 12 chars)' ($omMergeRun.Output -match ('new tip: ' + $omTargetAfter.Substring(0, 12) + ' \(was ' + $omTargetBefore.Substring(0, 12) + '\)')) (Get-ShortText $omMergeRun.Output)
    Test-Check 'ops merge: prints the local-only note' ($omMergeRun.Output -match 'local only: nothing was pushed\.')
    Test-Check 'ops merge: content from both sources and the target present' ((Get-BranchFile -RepoPath $omCase.BranchRepo -Branch 'ops-target' -FilePath 'ops-s1.txt') -eq 'ops s1 content' -and (Get-BranchFile -RepoPath $omCase.BranchRepo -Branch 'ops-target' -FilePath 'ops-s2.txt') -eq 'ops s2 content' -and (Get-BranchFile -RepoPath $omCase.BranchRepo -Branch 'ops-target' -FilePath 'ops-target.txt') -eq 'ops target content')
    Test-Check 'ops merge: two merge commits with the expected messages' ((Get-MergeCommitCount -RepoPath $omCase.BranchRepo -Ref 'refs/heads/ops-target') -eq 2 -and (@(Get-RefSubjects -RepoPath $omCase.BranchRepo -Ref 'refs/heads/ops-target') | Where-Object { $_ -eq "Merge branch 'ops-s1' into ops-target" }).Count -eq 1 -and (@(Get-RefSubjects -RepoPath $omCase.BranchRepo -Ref 'refs/heads/ops-target') | Where-Object { $_ -eq "Merge branch 'ops-s2' into ops-target" }).Count -eq 1)
    Test-OriginUnchanged -Label 'ops merge clean'
    Assert-MergeCleanup -Label 'ops merge clean' -Case $omCase

    $omUpRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'ops-target', '-Merge', 'ops-s1,ops-s2')
    Test-Check 'ops merge (already up to date): exits 0 and target tip unchanged' ($omUpRun.ExitCode -eq 0 -and (Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-target') -eq $omTargetAfter) ('exit=' + $omUpRun.ExitCode + ' output=' + (Get-ShortText $omUpRun.Output))
    Test-Check "ops merge (already up to date): per-source up-to-date lines" ($omUpRun.Output -match "source 'ops-s1': already up to date" -and $omUpRun.Output -match "source 'ops-s2': already up to date")
    Test-Check "ops merge (already up to date): summary says 0 merged, 2 up to date, lists them" ($omUpRun.Output -match "merged 0 source\(s\) into local branch 'ops-target' \(2 already up to date\)" -and $omUpRun.Output -match '  already up to date: ops-s1 ops-s2') (Get-ShortText $omUpRun.Output)
    Test-Check 'ops merge (already up to date): new tip equals old tip' ($omUpRun.Output -match ('new tip: ' + $omTargetAfter.Substring(0, 12) + ' \(was ' + $omTargetAfter.Substring(0, 12) + '\)')) (Get-ShortText $omUpRun.Output)
    Test-Check 'ops merge (already up to date): no new merge commits' ((Get-MergeCommitCount -RepoPath $omCase.BranchRepo -Ref 'refs/heads/ops-target') -eq 2)
    Assert-MergeCleanup -Label 'ops merge up-to-date' -Case $omCase

    $omRemoteRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'ops-target', '-Merge', 'beta')
    Test-Check 'ops merge of a remote source: exits 0, merges beta and fetches it' ($omRemoteRun.ExitCode -eq 0 -and $omRemoteRun.Output -match "source 'beta': merged" -and $omRemoteRun.Output -match "merged 1 source\(s\) into local branch 'ops-target' \(0 already up to date\)" -and (Get-BranchFile -RepoPath $omCase.BranchRepo -Branch 'ops-target' -FilePath 'beta.txt') -eq 'beta content' -and (Get-RefCommit -RepoPath $omCase.BranchRepo -Ref 'refs/remotes/origin/beta') -eq $remoteBetaTip) ('exit=' + $omRemoteRun.ExitCode + ' output=' + (Get-ShortText $omRemoteRun.Output))
    Test-OriginUnchanged -Label 'ops merge remote source'
    Assert-MergeCleanup -Label 'ops merge remote source' -Case $omCase

    $omArrayRun = Invoke-OpsArray -Case $omCase -Operation 'merge' -Target 'ops-array-target' -Sources @('ops-s1', 'ops-s2')
    Test-Check 'ops merge: in-process array -Merge @(a,b) works' ($omArrayRun.ExitCode -eq 0 -and $omArrayRun.Output -match "merged 2 source\(s\) into local branch 'ops-array-target' \(0 already up to date\)" -and (Get-BranchFile -RepoPath $omCase.BranchRepo -Branch 'ops-array-target' -FilePath 'ops-s1.txt') -eq 'ops s1 content' -and (Get-BranchFile -RepoPath $omCase.BranchRepo -Branch 'ops-array-target' -FilePath 'ops-s2.txt') -eq 'ops s2 content') ('exit=' + $omArrayRun.ExitCode + ' output=' + (Get-ShortText $omArrayRun.Output))
    Assert-MergeCleanup -Label 'ops merge array' -Case $omCase

    $omJsonBefore = Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-json-target'
    $omJsonRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'ops-json-target', '-Merge', 'ops-s1,beta') -Json
    $omJsonParsed = ConvertFrom-JsonText -Text $omJsonRun.Output
    $omJsonAfter = Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-json-target'
    Test-Check 'ops merge -Json: exits 0 with parseable JSON only' ($omJsonRun.ExitCode -eq 0 -and $omJsonParsed.Ok -and -not ($omJsonRun.Output -match 'local only:')) ('exit=' + $omJsonRun.ExitCode + ' error=' + $omJsonParsed.Error + ' output=' + (Get-ShortText $omJsonRun.Output))
    if ($omJsonParsed.Ok) {
        $mj = $omJsonParsed.Value
        Test-Check 'ops merge -Json: operation/target fields' ([string]$mj.operation -eq 'merge' -and [string]$mj.target -eq 'ops-json-target')
        Test-Check 'ops merge -Json: old_tip/new_tip match the target before/after' ([string]$mj.old_tip -eq $omJsonBefore -and [string]$mj.new_tip -eq $omJsonAfter -and [string]$mj.new_tip -ne [string]$mj.old_tip)
        Test-Check 'ops merge -Json: merged/up_to_date arrays' (((@($mj.merged) -join '|') -eq 'ops-s1|beta') -and @($mj.up_to_date).Count -eq 0) ('merged=' + (@($mj.merged) -join ',') + ' uptodate=' + (@($mj.up_to_date) -join ','))
    } else {
        Test-Check 'ops merge -Json: operation/target fields' $false $omJsonParsed.Error
        Test-Check 'ops merge -Json: old_tip/new_tip match the target before/after' $false $omJsonParsed.Error
        Test-Check 'ops merge -Json: merged/up_to_date arrays' $false $omJsonParsed.Error
    }
    Test-Check 'ops merge -Json: content from both sources present' ((Get-BranchFile -RepoPath $omCase.BranchRepo -Branch 'ops-json-target' -FilePath 'ops-s1.txt') -eq 'ops s1 content' -and (Get-BranchFile -RepoPath $omCase.BranchRepo -Branch 'ops-json-target' -FilePath 'beta.txt') -eq 'beta content')
    Test-OriginUnchanged -Label 'ops merge json'
    Assert-MergeCleanup -Label 'ops merge json' -Case $omCase

    $omTargetNow = Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-target'
    $omRefsBefore = Get-LocalRefsText -RepoPath $omCase.BranchRepo
    $omSelfRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'ops-target', '-Merge', 'ops-target')
    Test-Check 'ops merge self-source: exits 2 with ERROR and the into-itself message' ($omSelfRun.ExitCode -eq 2 -and $omSelfRun.Output -match '(?m)^ERROR: ' -and $omSelfRun.Output -match "cannot merge branch 'ops-target' into itself") ('exit=' + $omSelfRun.ExitCode + ' output=' + (Get-ShortText $omSelfRun.Output))
    Test-Check 'ops merge self-source: target tip unchanged' ((Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-target') -eq $omTargetNow)

    $omMissingTargetRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'no-such-target', '-Merge', 'ops-s1')
    Test-Check "ops merge missing target: exits 2 with ERROR, 'is not a local branch' and create-first hints" ($omMissingTargetRun.ExitCode -eq 2 -and $omMissingTargetRun.Output -match '(?m)^ERROR: ' -and $omMissingTargetRun.Output -match "'no-such-target' is not a local branch" -and $omMissingTargetRun.Output -match '  - Create it first' -and $omMissingTargetRun.Output -match 'Only local branches can be merged into') ('exit=' + $omMissingTargetRun.ExitCode + ' output=' + (Get-ShortText $omMissingTargetRun.Output))
    Test-Check 'ops merge missing target: creates no local branch' ((Get-RefCommit -RepoPath $omCase.BranchRepo -Ref 'refs/heads/no-such-target') -eq '')
    $omRemoteTargetRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'beta', '-Merge', 'ops-s1')
    Test-Check "ops merge remote-only target: exits 2 with ERROR and creates no local beta" ($omRemoteTargetRun.ExitCode -eq 2 -and $omRemoteTargetRun.Output -match "'beta' is not a local branch" -and (Get-RefCommit -RepoPath $omCase.BranchRepo -Ref 'refs/heads/beta') -eq '') ('exit=' + $omRemoteTargetRun.ExitCode + ' output=' + (Get-ShortText $omRemoteTargetRun.Output))

    $omNoSourcesRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'ops-target')
    Test-Check 'ops merge without -Merge: exits 2 with ERROR, the no-source message and Pass -Merge hint' ($omNoSourcesRun.ExitCode -eq 2 -and $omNoSourcesRun.Output -match '(?m)^ERROR: ' -and $omNoSourcesRun.Output -match 'no source branch was given to merge' -and $omNoSourcesRun.Output -match '  - Pass -Merge') ('exit=' + $omNoSourcesRun.ExitCode + ' output=' + (Get-ShortText $omNoSourcesRun.Output))
    $omNoTargetRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Merge', 'ops-s1')
    Test-Check 'ops merge without -Target: exits 2 with ERROR, the no-target message and Pass -Target hint' ($omNoTargetRun.ExitCode -eq 2 -and $omNoTargetRun.Output -match '(?m)^ERROR: ' -and $omNoTargetRun.Output -match 'no target local branch was given' -and $omNoTargetRun.Output -match '  - Pass -Target') ('exit=' + $omNoTargetRun.ExitCode + ' output=' + (Get-ShortText $omNoTargetRun.Output))
    Test-Check 'ops merge no-source/no-target refusals leave the target and refs unchanged' ((Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-target') -eq $omTargetNow -and (Get-LocalRefsText -RepoPath $omCase.BranchRepo) -eq $omRefsBefore)

    $omMissingSourceRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'ops-target', '-Merge', 'no-such-source')
    Test-Check 'ops merge missing source: exits 4 with ERROR, the not-found message and a git-said hint' ($omMissingSourceRun.ExitCode -eq 4 -and $omMissingSourceRun.Output -match '(?m)^ERROR: ' -and $omMissingSourceRun.Output -match "branch 'no-such-source' was not found" -and $omMissingSourceRun.Output -match '  - git said:') ('exit=' + $omMissingSourceRun.ExitCode + ' output=' + (Get-ShortText $omMissingSourceRun.Output))
    Test-Check 'ops merge missing source: target tip unchanged' ((Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-target') -eq $omTargetNow)
    Test-OriginUnchanged -Label 'ops merge refusals'
    Assert-MergeCleanup -Label 'ops merge refusals' -Case $omCase

    $omConflictTip = Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-conflict-target'
    $omConflictTree = Get-BranchTree -RepoPath $omCase.BranchRepo -Branch 'ops-conflict-target'
    $omConflictRefsBefore = Get-LocalRefsText -RepoPath $omCase.BranchRepo
    $omConflictRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'ops-conflict-target', '-Merge', 'c_clean,c_a,c_b')
    Test-Check 'ops merge conflict: exits 4 with ERROR naming c_b and the target, NOTHING was changed' ($omConflictRun.ExitCode -eq 4 -and $omConflictRun.Output -match '(?m)^ERROR: ' -and $omConflictRun.Output -match "auto-merge failed for source 'c_b' into branch 'ops-conflict-target' \(conflict or merge error\); NOTHING was changed") ('exit=' + $omConflictRun.ExitCode + ' output=' + (Get-ShortText $omConflictRun.Output))
    Test-Check "ops merge conflict: prints 'Target ... was restored to <12>' and git-said hints" ($omConflictRun.Output -match ("  - Target 'ops-conflict-target' was restored to " + $omConflictTip.Substring(0, 12) + '\.') -and $omConflictRun.Output -match '  - git said:') (Get-ShortText $omConflictRun.Output)
    Test-Check 'ops merge conflict: no success lines' (-not ($omConflictRun.Output -match 'local only:') -and -not ($omConflictRun.Output -match "source '.*': merged"))
    Test-Check 'ops merge conflict: target tip/tree unchanged, clean.txt rolled back, refs unchanged' ((Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-conflict-target') -eq $omConflictTip -and (Get-BranchTree -RepoPath $omCase.BranchRepo -Branch 'ops-conflict-target') -eq $omConflictTree -and (Get-BranchFile -RepoPath $omCase.BranchRepo -Branch 'ops-conflict-target' -FilePath 'clean.txt') -eq '' -and (Get-LocalRefsText -RepoPath $omCase.BranchRepo) -eq $omConflictRefsBefore)
    Test-OriginUnchanged -Label 'ops merge conflict'
    Assert-MergeCleanup -Label 'ops merge conflict' -Case $omCase

    $omIdentTip = Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-target'
    Clear-TestIdentity
    try {
        $omIdentRun = Invoke-Ops -Case $omCase -Operation 'merge' -Extra @('-Target', 'ops-target', '-Merge', 'beta')
    } finally {
        Set-TestIdentity
    }
    Test-Check 'ops merge without a git identity: exits 4 with ERROR and the clear identity message' ($omIdentRun.ExitCode -eq 4 -and $omIdentRun.Output -match '(?m)^ERROR: ' -and $omIdentRun.Output -match 'git author identity is not configured') ('exit=' + $omIdentRun.ExitCode + ' output=' + (Get-ShortText $omIdentRun.Output))
    Test-Check 'ops merge without a git identity: prints the configure-user.name hint' ($omIdentRun.Output -match '  - Set them once with: git config --global user\.name')
    Test-Check 'ops merge without a git identity: target tip unchanged' ((Get-BranchTip -RepoPath $omCase.BranchRepo -Branch 'ops-target') -eq $omIdentTip)
    Test-OriginUnchanged -Label 'ops merge identity'
    Assert-MergeCleanup -Label 'ops merge identity' -Case $omCase

    # =======================================================================
    Test-Section 'Unreadable branch repository (non-root Unix only)'
    # =======================================================================
    $unreadableSupported = $false
    if ([IO.Path]::DirectorySeparatorChar -eq '/') {
        try {
            $idCommand = Get-Command id -ErrorAction SilentlyContinue
            if ($null -ne $idCommand -and $idCommand.Source) {
                $uidText = ((& $idCommand.Source -u 2>$null) | Out-String).Trim()
                if ($uidText -and $uidText -ne '0') { $unreadableSupported = $true }
            }
        } catch { $unreadableSupported = $false }
    }
    if (-not $unreadableSupported) {
        Write-Host '  skipped: unreadable-directory checks need a non-root Unix host (chmod 000).'
    } else {
        $unreadableRoot = Join-Path $script:FixtureRoot 'unreadable-case'
        [void](New-Item -ItemType Directory -Path $unreadableRoot -Force)
        $unreadableRepo = Join-Path $unreadableRoot 'branches'
        [void](New-Item -ItemType Directory -Path $unreadableRepo -Force)
        Set-FixtureFile -Directory $unreadableRepo -RelativePath 'keep.txt' -Content 'keep me'
        $unreadableEmptyRepo = Join-Path $unreadableRoot 'branches-empty'
        [void](New-Item -ItemType Directory -Path $unreadableEmptyRepo -Force)
        $unreadableCase = [pscustomobject]@{
            Dir        = $unreadableRoot
            BranchRepo = $unreadableRepo
            RemoteUrl  = $script:RemoteRepo
            OfflineUrl = (Join-Path $unreadableRoot 'no-such-remote')
        }
        $unreadableChmodError = ''
        try {
            & chmod 000 $unreadableRepo 2>$null
            & chmod 000 $unreadableEmptyRepo 2>$null
            if ($LASTEXITCODE -ne 0) { $unreadableChmodError = 'chmod 000 failed' }
        } catch { $unreadableChmodError = [string]$_.Exception.Message }
        try {
            Test-Check 'fixture: unreadable directories prepared with chmod 000' ($unreadableChmodError -eq '') $unreadableChmodError
            if ($unreadableChmodError -eq '') {
                Test-Check "state: unreadable non-empty directory is 'unreadable', not 'empty'" ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $unreadableRepo) -eq 'unreadable') ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $unreadableRepo))
                Test-Check "state: unreadable empty directory is 'unreadable', not 'empty'" ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $unreadableEmptyRepo) -eq 'unreadable') ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $unreadableEmptyRepo))
                Test-Check 'Get-LocalBranches: unreadable repo yields no branches' (@(Get-LocalBranches -GitExe $script:GitExe -BranchRepoPath $unreadableRepo).Count -eq 0)

                $invUnread = Get-BranchInventory -GitExe $script:GitExe -BranchRepoPath $unreadableRepo -RepoUrl $script:RemoteRepo
                Test-Check 'inventory: unreadable repo reports BranchRepoExists false and state unreadable' ($invUnread.BranchRepoExists -eq $false -and [string]$invUnread.BranchRepoState -eq 'unreadable') ('exists=' + [string]$invUnread.BranchRepoExists + ' state=' + [string]$invUnread.BranchRepoState)
                Test-Check 'inventory: unreadable repo still lists remote branches and has no RemoteError' (@($invUnread.Remote).Count -eq 8 -and [string]$invUnread.RemoteError -eq '')

                $libCreateUnread = Invoke-Catch { Invoke-LibCreate -Case $unreadableCase -Name 'unreadable-new' -From '2022' }
                Test-Check 'unreadable repo: library create throws ExitCode 4 with the not-readable message' ($libCreateUnread.Threw -and $libCreateUnread.ExitCode -eq 4 -and $libCreateUnread.Message -match 'the local branch repository is not readable' -and $libCreateUnread.Message -match [regex]::Escape($unreadableRepo)) (Get-ThrowDetail $libCreateUnread)
                Test-Check 'unreadable repo: library create error has a permissions hint' ($libCreateUnread.Threw -and (Get-ThrownHintText $libCreateUnread) -match 'Fix the directory permissions/ACL')

                $libMergeUnread = Invoke-Catch { Invoke-LibMerge -Case $unreadableCase -Target 'some-target' -Sources @('2022') }
                Test-Check 'unreadable repo: library merge throws ExitCode 4 with the not-readable message' ($libMergeUnread.Threw -and $libMergeUnread.ExitCode -eq 4 -and $libMergeUnread.Message -match 'the local branch repository is not readable') (Get-ThrowDetail $libMergeUnread)

                $listUnreadJson = Invoke-Ops -Case $unreadableCase -Operation 'list' -Json
                Test-Check 'unreadable repo: BranchOps list -Json exits 4 with ERROR and the not-readable message' ($listUnreadJson.ExitCode -eq 4 -and $listUnreadJson.Output -match '(?m)^ERROR: ' -and $listUnreadJson.Output -match 'the local branch repository is not readable' -and $listUnreadJson.Output -match [regex]::Escape($unreadableRepo)) ('exit=' + $listUnreadJson.ExitCode + ' output=' + (Get-ShortText $listUnreadJson.Output))
                Test-Check 'unreadable repo: BranchOps list prints the permissions hint and no JSON' ($listUnreadJson.Output -match '  - Fix the directory permissions/ACL' -and -not ($listUnreadJson.Output -match '(?m)^\{'))
                $listUnreadText = Invoke-Ops -Case $unreadableCase -Operation 'list'
                Test-Check 'unreadable repo: BranchOps list (text) exits 4 with the not-readable message' ($listUnreadText.ExitCode -eq 4 -and $listUnreadText.Output -match '(?m)^ERROR: ' -and $listUnreadText.Output -match 'the local branch repository is not readable') ('exit=' + $listUnreadText.ExitCode + ' output=' + (Get-ShortText $listUnreadText.Output))

                $opsCreateUnread = Invoke-Ops -Case $unreadableCase -Operation 'create' -Extra @('-Name', 'unreadable-ops', '-Base', '2022')
                Test-Check 'unreadable repo: BranchOps create exits 4 with ERROR and the not-readable message' ($opsCreateUnread.ExitCode -eq 4 -and $opsCreateUnread.Output -match '(?m)^ERROR: ' -and $opsCreateUnread.Output -match 'the local branch repository is not readable') ('exit=' + $opsCreateUnread.ExitCode + ' output=' + (Get-ShortText $opsCreateUnread.Output))
                $opsMergeUnread = Invoke-Ops -Case $unreadableCase -Operation 'merge' -Extra @('-Target', 'some-target', '-Merge', '2022')
                Test-Check 'unreadable repo: BranchOps merge exits 4 with ERROR and the not-readable message' ($opsMergeUnread.ExitCode -eq 4 -and $opsMergeUnread.Output -match '(?m)^ERROR: ' -and $opsMergeUnread.Output -match 'the local branch repository is not readable') ('exit=' + $opsMergeUnread.ExitCode + ' output=' + (Get-ShortText $opsMergeUnread.Output))
            }
        } finally {
            try { & chmod -R u+rwx $unreadableRepo 2>$null } catch { }
            try { & chmod -R u+rwx $unreadableEmptyRepo 2>$null } catch { }
        }
        $unreadableKeep = ''
        if (Test-Path -LiteralPath (Join-Path $unreadableRepo 'keep.txt')) { $unreadableKeep = (Get-Content -LiteralPath (Join-Path $unreadableRepo 'keep.txt') -Raw).Trim() }
        $unreadableHeadExists = Test-Path -LiteralPath (Join-Path $unreadableRepo 'HEAD')
        $unreadableFiles = (@(Get-ChildItem -LiteralPath $unreadableRepo -Force | ForEach-Object { $_.Name }) -join ',')
        Test-Check 'unreadable repo: original contents are intact after the refusals (no repo files added)' ($unreadableKeep -eq 'keep me' -and -not $unreadableHeadExists -and $unreadableFiles -eq 'keep.txt') ('keep=[' + $unreadableKeep + '] head=' + $unreadableHeadExists + ' files=' + $unreadableFiles)
        Test-Check 'unreadable repo: readable again, the same directory is a non-bare invalid repo (no init happened)' ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $unreadableRepo) -eq 'invalid')
        Test-Check 'unreadable repo: readable again, the empty directory is still empty (no init happened)' ((Get-BranchRepositoryState -GitExe $script:GitExe -BranchRepoPath $unreadableEmptyRepo) -eq 'empty' -and @(Get-ChildItem -LiteralPath $unreadableEmptyRepo -Force).Count -eq 0)
        Test-OriginUnchanged -Label 'unreadable repo'
    }

    # === SECTIONS-MARKER ===

} catch {
    $script:FatalError = $true
    $script:FatalMessage = [string]$_.Exception.Message
    Write-Host ''
    Write-Host ('FATAL: ' + $script:FatalMessage)
    try { Write-Host ('  at ' + $_.InvocationInfo.PositionMessage) } catch { }
} finally {
    Restore-TestEnvironment
    try {
        if ($script:FixtureRoot -and (Test-Path -LiteralPath $script:FixtureRoot)) {
            Remove-Item -LiteralPath $script:FixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    } catch { }
    if ($script:FixtureRoot -and (Test-Path -LiteralPath $script:FixtureRoot)) {
        Write-Host ('WARNING: could not fully remove the temporary directory: ' + $script:FixtureRoot)
    }
}

Write-FailureDetails
Write-Host ''
Write-Host '== Summary'
$passed = $script:Tests - $script:Failures
Write-Host ('  branch-tests: passed ' + $passed + ', failed ' + $script:Failures + ' of ' + $script:Tests + ' checks')
if ($script:FatalError) {
    Write-Host ('  FATAL: ' + $script:FatalMessage)
    exit 3
}
if ($script:Failures -gt 0) {
    Write-Host '  FAILED checks:'
    foreach ($name in $script:FailureNames) { Write-Host ('    - ' + $name) }
    exit 1
}
Write-Host '  all branch checks passed'
exit 0
