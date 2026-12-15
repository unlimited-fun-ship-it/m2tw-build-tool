#Requires -Version 5.1
<#
.SYNOPSIS
  Offline tests for the Windows build manager's branch features: local branch
  create/merge (v0.0028) and remote writes - push/upload, merge remote into
  remote, create+push (v0.0029).  Covers windows/lib/Branches.ps1 and
  windows/lib/BranchOps.ps1.

.DESCRIPTION
  Self-contained, temporary-directory tests for the tool-managed bare branch
  repository, local branch creation with optional auto-merge, merging into an
  existing local branch, the BranchOps.ps1 command-line wrapper, and the
  v0.0029 remote writes (Push-LocalBranch, Merge-RemoteBranches, BranchOps
  push / merge-remote / create -Push).

  Coverage (SPEC.md sections D and E):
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

  v0.0029 remote-write coverage (SPEC.md sections B/E; every remote-write
  case gets its OWN local bare remote, so the shared read-only fixture remote
  and the 736 v0.0028 checks above are untouched):
    * Push-LocalBranch: missing remote branch -> created (fast-forward, no
      force), fast-forward update (old remote tip is an ancestor), already
      up-to-date, local behind / diverged -> ExitCode 4 with the
      "remote branch has commits that are not in the local branch" message,
      "nothing was pushed" and merge-first/no-force hints (remote refs
      unchanged), missing local -> 2, invalid name -> 2, empty RepoUrl -> 4,
      case-insensitive local/remote names (local SIMPLE -> remote simple, ff
      then up-to-date, no extra ref), push rejected by the remote
      (receive.maxInputSize=1) -> 4 with git-said hints, remote unchanged,
      local kept, then succeeds once accepted, no remote-tracking refs
      created, no upstream tracking, only the target remote ref changes;
    * Merge-RemoteBranches: clean multi-source (merge commits, content from
      target/base/sources, remote target moved, local target created, only
      that remote ref changed, sources fetched, no leftovers), up-to-date,
      fast-forward (no merge commit), origin/ prefixes stripped on target and
      sources, case-insensitive remote target/source names resolved to
      canonical names (result/messages/refspec), duplicate/case-variant
      sources deduped, local target absent -> created / behind -> ff first /
      ahead and diverged -> ExitCode 2 "nothing was changed" with upload-first
      + never-force-push hints, local target with different case kept,
      worktree guard -> ExitCode 2 with user worktree/remote unchanged and
      merge after removal, missing target (incl. target only local) / missing
      source / wrong-case no-match -> ExitCode 4 not-found, unreachable remote
      -> cannot-list, empty RepoUrl -> 4, invalid target/source -> 2, self
      source (plain, origin/, case) -> ExitCode 2, no sources -> 2, missing
      git identity -> 4 with local target removed again and remote unchanged;
      conflict (local created / existing / behind) -> ExitCode 4
      "auto-merge failed for source '<s>' into remote branch '<T> ...;
      NOTHING was pushed", hints say the remote was NOT changed and the local
      branch was removed again / restored to the old tip, remote refs
      unchanged, target usable after; push rejection
      (receive.maxInputSize=1) with local created / behind / equal ->
      ExitCode 4 "pushing remote branch '<T>' failed; the remote branch was
      not changed", local removed/restored, remote unchanged, then works
      again; no .m2tw-merge-* leftovers, worktree list only bare, no conflict
      markers, non-target remote refs checked after every case;
    * BranchOps.ps1 push: single-line human output for created / updated
      (old12 -> new12) / already up to date, -Json (operation 'push', name,
      remote_name, remote_url, created, up_to_date, old_remote_tip, new_tip),
      exit codes 0/2/4 (missing local, missing -Name, divergent, rejected),
      unknown and missing -Operation -> exit 2 with ERROR + hint;
    * BranchOps.ps1 merge-remote: per-source lines, summary, merged /
      already-up-to-date lists, "remote branch '<T>' updated: old -> new" or
      already-up-to-date line, "local branch '<L>' now at <12>", only-pushed
      line; -Json (operation 'merge_remote', target, remote_url,
      old_remote_tip, new_remote_tip, old_local_tip, local_tip, local_name,
      created_local, merged, up_to_date); origin/ prefixes; self / missing
      target / missing source / no sources / missing -Target / local ahead /
      conflict / missing identity / worktree guard / push rejection with exit
      codes 0/2/4 and ERROR + hint lines;
    * BranchOps.ps1 create -Push: create output then push output (the
      v0.0028 "local only: nothing was pushed." line is SUPPRESSED for -Push,
      and still printed by create without -Push); remote
      branch created at the local tip with merged content; -Push without
      merges; -Json create payload + combined push object; remote-name
      collision still ExitCode 2 before any local/remote change; push failure
      -> create output printed, then
      "ERROR: local branch '<n>' was created locally, but the push failed;
      the remote branch was not created/changed" + push-failed hint + git
      hints, ExitCode 4, local branch KEPT with its merges, remote refs
      unchanged (also with -Json: ERROR, no JSON); create without -Push stays
      local-only and writes nothing to the remote;
    * lock busy: Push-LocalBranch, Merge-RemoteBranches, BranchOps push,
      merge-remote and create -Push all throw/exit 75 with the lock message +
      wait hint and change nothing; after release the operations succeed;
    * remote-write fixtures: each write case builds its own local bare remote
      (2022 + beta/gamma/delta/feature/x/simple/ctarget/mtarget/jtarget/
      itarget/atarget/dtarget/wt-rm-target/rc_a/rc_b/ffs/fft) and never writes
      to the shared fixture remote; push rejection is simulated portably with
      the remote's `receive.maxInputSize=1` config (no hooks, no network).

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

function Add-LocalBranchFromRemote {
    param([string]$BranchRepo, [string]$Branch, [string]$RemoteBranch = '')
    if (-not $RemoteBranch) { $RemoteBranch = $Branch }
    $fetch = Invoke-Git -RepoPath $BranchRepo -GitArgs @('fetch', '-q', 'origin', ('refs/heads/' + $RemoteBranch))
    if ($fetch.ExitCode -ne 0) { throw ('fixture: cannot fetch remote branch ' + $RemoteBranch + ': ' + (Get-ShortText $fetch.Output)) }
    Add-LocalBranchAt -BranchRepo $BranchRepo -Branch $Branch -Ref 'FETCH_HEAD'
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

# --- v0.0029 remote-write fixtures -----------------------------------------
# Every remote-write case gets its OWN local bare remote so pushes never touch
# the shared read-only fixture remote used by the local-only checks above.
function Add-RemoteCommit {
    param([string]$RemotePath, [string]$Branch, [string]$Base = '', [string]$FilePath = '', [string]$Content = '', [string]$Message = '')
    $work = Join-Path $script:FixtureRoot ('rwork-' + [guid]::NewGuid().ToString('N'))
    try {
        $clone = Invoke-Git -GitArgs @('clone', '-q', $RemotePath, $work)
        if ($clone.ExitCode -ne 0) { throw ('fixture: cannot clone the remote: ' + (Get-ShortText $clone.Output)) }
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('config', 'user.name', 'tests'))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('config', 'user.email', 'tests@example.invalid'))
        if ($Base) { [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('checkout', '-q', '-b', $Branch, ('origin/' + $Base))) }
        else { [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('checkout', '-q', '-b', $Branch, ('origin/' + $Branch))) }
        if ($FilePath) {
            Set-FixtureFile -Directory $work -RelativePath $FilePath -Content $Content
            [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('add', '-A'))
            [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('commit', '-q', '-m', $Message))
        }
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('push', '-q', 'origin', $Branch))
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Initialize-WriteRemote {
    param([string]$RemotePath)
    $root = $script:FixtureRoot
    [void](Invoke-FixtureGit -GitArgs @('init', '--bare', '--quiet', $RemotePath))
    $work = Join-Path $root ('wremote-work-' + [guid]::NewGuid().ToString('N'))
    try {
        [void](Invoke-FixtureGit -GitArgs @('init', '--quiet', $work))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('config', 'user.name', 'tests'))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('config', 'user.email', 'tests@example.invalid'))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('remote', 'add', 'origin', $RemotePath))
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
            @{ Name = 'simple'; File = 'simple.txt'; Content = 'simple content'; Message = 'simple commit' },
            @{ Name = 'ctarget'; File = 'ctarget.txt'; Content = 'ctarget content'; Message = 'ctarget commit' },
            @{ Name = 'mtarget'; File = 'mtarget.txt'; Content = 'mtarget content'; Message = 'mtarget commit' },
            @{ Name = 'jtarget'; File = 'jtarget.txt'; Content = 'jtarget content'; Message = 'jtarget commit' },
            @{ Name = 'itarget'; File = 'itarget.txt'; Content = 'itarget content'; Message = 'itarget commit' },
            @{ Name = 'atarget'; File = 'atarget-remote.txt'; Content = 'atarget remote content'; Message = 'atarget remote commit' },
            @{ Name = 'dtarget'; File = 'dtarget-remote.txt'; Content = 'dtarget remote content'; Message = 'dtarget remote commit' },
            @{ Name = 'wt-rm-target'; File = 'wt-rm-target.txt'; Content = 'wt remote target content'; Message = 'wt remote target commit' },
            @{ Name = 'rc_a'; File = 'shared.txt'; Content = 'A'; Message = 'remote A commit' },
            @{ Name = 'rc_b'; File = 'shared.txt'; Content = 'B'; Message = 'remote B commit' },
            @{ Name = 'ffs'; File = 'ffs.txt'; Content = 'ffs content'; Message = 'ffs commit' }
        )
        foreach ($branch in $branches) {
            [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('checkout', '-q', '-b', $branch.Name, '2022'))
            Set-FixtureFile -Directory $work -RelativePath $branch.File -Content $branch.Content
            [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('add', '-A'))
            [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('commit', '-q', '-m', $branch.Message))
            [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('push', '-q', 'origin', $branch.Name))
        }
        # 'fft' is a remote target with no commit of its own (fast-forward test).
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('branch', 'fft', '2022'))
        [void](Invoke-FixtureGit -RepoPath $work -GitArgs @('push', '-q', 'origin', 'fft'))
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
    [void](Invoke-FixtureGit -RepoPath $RemotePath -GitArgs @('symbolic-ref', 'HEAD', 'refs/heads/2022'))
}

function New-WriteCase {
    param([string]$Name)
    $script:CaseCounter++
    $safe = [regex]::Replace($Name, '[^A-Za-z0-9._-]', '-')
    $dir = Join-Path $script:FixtureRoot ('write{0:d2}-{1}' -f $script:CaseCounter, $safe)
    [void](New-Item -ItemType Directory -Path $dir -Force)
    $remote = Join-Path $dir 'remote.git'
    Initialize-WriteRemote -RemotePath $remote
    $branchRepo = Join-Path $dir 'branches'
    return [pscustomobject]@{
        Dir        = $dir
        Remote     = $remote
        RemoteUrl  = $remote
        BranchRepo = $branchRepo
        OfflineUrl = (Join-Path $dir 'no-such-remote')
    }
}

function Get-RefsTextExcept {
    param([string]$RepoPath, [string]$Pattern = 'refs/heads', [string[]]$Exclude = @())
    $kept = @()
    foreach ($line in @(Get-Refs -RepoPath $RepoPath -Pattern $Pattern)) {
        $refName = (($line -split ' ')[0]) -replace '^refs/heads/', ''
        $skip = $false
        foreach ($excluded in @($Exclude)) { if ($refName -ieq $excluded) { $skip = $true } }
        if (-not $skip) { $kept += $line }
    }
    return ($kept -join "`n")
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

    # =======================================================================
    Test-Section 'v0.0029 Push-LocalBranch: create remote branch, fast-forward, up-to-date'
    # =======================================================================
    $pushCase = New-WriteCase 'push'
    $pushBaseTip = Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/2022'
    [void](Invoke-LibCreate -Case $pushCase -Name 'seed' -From '2022')
    Add-LocalBranchAt -BranchRepo $pushCase.BranchRepo -Branch 'push-me' -Ref $pushBaseTip
    Add-LocalCommit -BranchRepo $pushCase.BranchRepo -Branch 'push-me' -FilePath 'push-me.txt' -Content 'push me content' -Message 'push me commit'
    $pushMeTip = Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'push-me'
    $pushRefsBefore = Get-RefsText -RepoPath $pushCase.Remote
    $pushRefCountBefore = @(Get-Refs -RepoPath $pushCase.Remote).Count

    $pushCreate = Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'push-me'
    Test-Check 'push create: result fields (name/remote-name/url/created/up-to-date/old/new tip)' ([string]$pushCreate.Name -eq 'push-me' -and [string]$pushCreate.RemoteName -eq 'push-me' -and [string]$pushCreate.RemoteUrl -eq $pushCase.RemoteUrl -and [bool]$pushCreate.Created -eq $true -and [bool]$pushCreate.UpToDate -eq $false -and [string]$pushCreate.OldRemoteTip -eq '' -and [string]$pushCreate.NewTip -eq $pushMeTip) ('created=' + [string]$pushCreate.Created + ' uptodate=' + [string]$pushCreate.UpToDate + ' old=' + [string]$pushCreate.OldRemoteTip + ' new=' + [string]$pushCreate.NewTip + ' local=' + $pushMeTip)
    Test-Check 'push create: the remote branch now points at the local tip' ((Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/push-me') -eq $pushMeTip)
    Test-Check 'push create: remote content matches the local branch' ((Get-RefFile -RepoPath $pushCase.Remote -Ref 'refs/heads/push-me' -FilePath 'push-me.txt') -eq 'push me content' -and (Get-RefFile -RepoPath $pushCase.Remote -Ref 'refs/heads/push-me' -FilePath 'base.txt') -eq 'base content')
    Test-Check 'push create: only the target remote ref was added' ((Get-RefsTextExcept -RepoPath $pushCase.Remote -Exclude @('push-me')) -eq $pushRefsBefore -and @(Get-Refs -RepoPath $pushCase.Remote).Count -eq ($pushRefCountBefore + 1))
    $pushRefsAfterCreate = Get-RefsText -RepoPath $pushCase.Remote
    $expectedPushRefs = @((@($pushRefsBefore -split "`n")) + @("refs/heads/push-me $pushMeTip") | Sort-Object) -join "`n"
    Test-Check 'push create: all other remote refs are unchanged (before + one new ref)' ($pushRefsAfterCreate -eq $expectedPushRefs) (Get-ShortText $pushRefsAfterCreate)
    Test-Check 'push create: local branch tip unchanged' ((Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'push-me') -eq $pushMeTip)
    Test-NoUpstream -Label 'push create push-me' -RepoPath $pushCase.BranchRepo -Branch 'push-me'
    Test-Check 'push create: no remote-tracking ref or fetch is created locally' ((Get-RefCommit -RepoPath $pushCase.BranchRepo -Ref 'refs/remotes/origin/push-me') -eq '')
    Assert-MergeCleanup -Label 'push create' -Case $pushCase

    $pushUpToDate = Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'push-me'
    Test-Check 'push up-to-date: Created false, UpToDate true, old == new == local tip' ([bool]$pushUpToDate.Created -eq $false -and [bool]$pushUpToDate.UpToDate -eq $true -and [string]$pushUpToDate.OldRemoteTip -eq $pushMeTip -and [string]$pushUpToDate.NewTip -eq $pushMeTip -and [string]$pushUpToDate.RemoteName -eq 'push-me') ('created=' + [string]$pushUpToDate.Created + ' uptodate=' + [string]$pushUpToDate.UpToDate + ' old=' + [string]$pushUpToDate.OldRemoteTip + ' new=' + [string]$pushUpToDate.NewTip)
    Test-Check 'push up-to-date: remote and local refs are unchanged' ((Get-RefsText -RepoPath $pushCase.Remote) -eq $pushRefsAfterCreate -and (Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'push-me') -eq $pushMeTip)
    Assert-MergeCleanup -Label 'push up-to-date' -Case $pushCase

    # fast-forward: remote exists at an ancestor of the local tip -> no force, plain ff push
    Add-LocalBranchAt -BranchRepo $pushCase.BranchRepo -Branch 'ff-branch' -Ref $pushBaseTip
    Add-LocalCommit -BranchRepo $pushCase.BranchRepo -Branch 'ff-branch' -FilePath 'ff-one.txt' -Content 'ff one content' -Message 'ff one commit'
    $ffFirstTip = Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'ff-branch'
    $ffOtherBefore = Get-RefsTextExcept -RepoPath $pushCase.Remote -Exclude @('ff-branch')
    $ffCreate = Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'ff-branch'
    Test-Check 'push ff setup: first upload creates ff-branch on the remote' ([bool]$ffCreate.Created -eq $true -and [string]$ffCreate.OldRemoteTip -eq '' -and [string]$ffCreate.NewTip -eq $ffFirstTip -and (Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/ff-branch') -eq $ffFirstTip) ('created=' + [string]$ffCreate.Created + ' tip=' + [string]$ffCreate.NewTip)
    Add-LocalCommit -BranchRepo $pushCase.BranchRepo -Branch 'ff-branch' -FilePath 'ff-two.txt' -Content 'ff two content' -Message 'ff two commit'
    $ffSecondTip = Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'ff-branch'
    $ffRemoteBefore = Get-RefsText -RepoPath $pushCase.Remote
    $ffPush = Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'ff-branch'
    Test-Check 'push fast-forward: Created false, UpToDate false, old tip = previous remote tip, new tip = local tip' ([bool]$ffPush.Created -eq $false -and [bool]$ffPush.UpToDate -eq $false -and [string]$ffPush.OldRemoteTip -eq $ffFirstTip -and [string]$ffPush.NewTip -eq $ffSecondTip) ('created=' + [string]$ffPush.Created + ' old=' + [string]$ffPush.OldRemoteTip + ' new=' + [string]$ffPush.NewTip + ' first=' + $ffFirstTip + ' second=' + $ffSecondTip)
    Test-Check 'push fast-forward: remote branch moved to the local tip' ((Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/ff-branch') -eq $ffSecondTip)
    Test-Check 'push fast-forward: both old and new remote content is present' ((Get-RefFile -RepoPath $pushCase.Remote -Ref 'refs/heads/ff-branch' -FilePath 'ff-one.txt') -eq 'ff one content' -and (Get-RefFile -RepoPath $pushCase.Remote -Ref 'refs/heads/ff-branch' -FilePath 'ff-two.txt') -eq 'ff two content')
    Test-Check 'push fast-forward: other remote refs are unchanged' ((Get-RefsTextExcept -RepoPath $pushCase.Remote -Exclude @('ff-branch')) -eq $ffOtherBefore)
    Test-Check 'push fast-forward: local branch tip and tracking config unchanged' ((Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'ff-branch') -eq $ffSecondTip -and (Get-GitText -RepoPath $pushCase.BranchRepo -GitArgs @('config', '--get', 'branch.ff-branch.remote')) -eq '')
    Assert-MergeCleanup -Label 'push fast-forward' -Case $pushCase

    # =======================================================================
    Test-Section 'v0.0029 Push-LocalBranch: non-ff refusals, missing local, case-insensitive, push failure'
    # =======================================================================
    # Local behind the remote: remote has commits the local branch does not.
    Add-LocalBranchAt -BranchRepo $pushCase.BranchRepo -Branch 'beta' -Ref $pushBaseTip
    $betaRemoteTip = Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/beta'
    $pushRefsBeforeRefusal = Get-RefsText -RepoPath $pushCase.Remote
    $betaLocalTip = Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'beta'
    $pushBehind = Invoke-Catch { Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'beta' }
    Test-Check 'push behind: refused with ExitCode 4' ($pushBehind.Threw -and $pushBehind.ExitCode -eq 4) (Get-ThrowDetail $pushBehind)
    Test-Check 'push behind: error says the remote has commits not in the local branch and nothing was pushed' ($pushBehind.Threw -and $pushBehind.Message -match "cannot push local branch 'beta': remote branch 'beta' has commits that are not in the local branch \(or has diverged\); nothing was pushed") (Get-ShortText $pushBehind.Message)
    Test-Check 'push behind: hints say to merge the remote branch first and that no force-push is performed' ($pushBehind.Threw -and (Get-ThrownHintText $pushBehind) -match 'Merge the remote branch into the local branch first' -and (Get-ThrownHintText $pushBehind) -match 'No force-push is ever performed')
    Test-Check 'push behind: remote branch is unchanged (nothing was pushed)' ((Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/beta') -eq $betaRemoteTip -and (Get-RefsText -RepoPath $pushCase.Remote) -eq $pushRefsBeforeRefusal)
    Test-Check 'push behind: local branch is unchanged' ((Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'beta') -eq $betaLocalTip)

    # Local diverged from the remote.
    Add-LocalBranchAt -BranchRepo $pushCase.BranchRepo -Branch 'gamma' -Ref $pushBaseTip
    Add-LocalCommit -BranchRepo $pushCase.BranchRepo -Branch 'gamma' -FilePath 'local-gamma.txt' -Content 'local gamma content' -Message 'local gamma commit'
    $gammaLocalTip = Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'gamma'
    $gammaRemoteTip = Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/gamma'
    $pushDiverged = Invoke-Catch { Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'gamma' }
    Test-Check 'push diverged: refused with ExitCode 4 and nothing pushed' ($pushDiverged.Threw -and $pushDiverged.ExitCode -eq 4 -and $pushDiverged.Message -match "cannot push local branch 'gamma': remote branch 'gamma' has commits that are not in the local branch \(or has diverged\); nothing was pushed") (Get-ThrowDetail $pushDiverged)
    Test-Check 'push diverged: remote branch and refs are unchanged' ((Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/gamma') -eq $gammaRemoteTip -and (Get-RefsText -RepoPath $pushCase.Remote) -eq $pushRefsBeforeRefusal)
    Test-Check 'push diverged: local branch is unchanged' ((Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'gamma') -eq $gammaLocalTip)
    Test-OriginUnchanged -Label 'push refusals on the shared fixture remote'

    $pushMissing = Invoke-Catch { Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'no-such-local' }
    Test-Check 'push missing local: ExitCode 2 with a clear message and hint' ($pushMissing.Threw -and $pushMissing.ExitCode -eq 2 -and $pushMissing.Message -match "local branch 'no-such-local' does not exist" -and (Get-ThrownHintText $pushMissing) -match 'Create it first') (Get-ThrowDetail $pushMissing)
    Test-Check 'push missing local: no remote branch is created and refs are unchanged' ((Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/no-such-local') -eq '' -and (Get-RefsText -RepoPath $pushCase.Remote) -eq $pushRefsBeforeRefusal)
    $pushInvalid = Invoke-Catch { Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name '-bad' }
    Test-Check 'push invalid name: ExitCode 2 with the invalid-name message' ($pushInvalid.Threw -and $pushInvalid.ExitCode -eq 2 -and $pushInvalid.Message -match 'invalid branch name: -bad') (Get-ThrowDetail $pushInvalid)
    $pushEmptyUrl = Invoke-Catch { Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl '' -Name 'push-me' }
    Test-Check 'push with empty RepoUrl: ExitCode 4 with a clear message, nothing changed' ($pushEmptyUrl.Threw -and $pushEmptyUrl.ExitCode -eq 4 -and $pushEmptyUrl.Message -match 'the remote repository URL is empty, so nothing can be uploaded' -and (Get-RefsText -RepoPath $pushCase.Remote) -eq $pushRefsBeforeRefusal) (Get-ThrowDetail $pushEmptyUrl)

    # Case-insensitive local and remote names: local SIMPLE is uploaded to remote simple.
    $remoteSimpleTip = Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/simple'
    Add-LocalBranchFromRemote -BranchRepo $pushCase.BranchRepo -Branch 'SIMPLE' -RemoteBranch 'simple'
    Add-LocalCommit -BranchRepo $pushCase.BranchRepo -Branch 'SIMPLE' -FilePath 'simple-local.txt' -Content 'simple local content' -Message 'SIMPLE local commit'
    $simpleLocalTip = Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'SIMPLE'
    $simpleOtherBefore = Get-RefsTextExcept -RepoPath $pushCase.Remote -Exclude @('simple')
    $pushCaseName = Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'simple'
    Test-Check 'push case-insensitive: local SIMPLE is matched by -Name simple and pushed to remote simple' ([string]$pushCaseName.Name -eq 'SIMPLE' -and [string]$pushCaseName.RemoteName -eq 'simple' -and [bool]$pushCaseName.Created -eq $false -and [bool]$pushCaseName.UpToDate -eq $false -and [string]$pushCaseName.OldRemoteTip -eq $remoteSimpleTip -and [string]$pushCaseName.NewTip -eq $simpleLocalTip) ('name=' + [string]$pushCaseName.Name + ' remoteName=' + [string]$pushCaseName.RemoteName + ' old=' + [string]$pushCaseName.OldRemoteTip + ' new=' + [string]$pushCaseName.NewTip)
    Test-Check 'push case-insensitive: remote simple is fast-forwarded to the local SIMPLE tip' ((Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/simple') -eq $simpleLocalTip -and (Get-RefFile -RepoPath $pushCase.Remote -Ref 'refs/heads/simple' -FilePath 'simple-local.txt') -eq 'simple local content')
    Test-Check 'push case-insensitive: no new remote ref is created and other refs are unchanged' ((Get-RefsTextExcept -RepoPath $pushCase.Remote -Exclude @('simple')) -eq $simpleOtherBefore -and (Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/SIMPLE') -eq '')
    $pushCaseUpToDate = Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'SIMPLE'
    Test-Check 'push case-insensitive up-to-date: remote simple vs local SIMPLE at the same tip' ([bool]$pushCaseUpToDate.UpToDate -eq $true -and [bool]$pushCaseUpToDate.Created -eq $false -and [string]$pushCaseUpToDate.RemoteName -eq 'simple' -and [string]$pushCaseUpToDate.OldRemoteTip -eq $simpleLocalTip -and [string]$pushCaseUpToDate.NewTip -eq $simpleLocalTip) ('upToDate=' + [string]$pushCaseUpToDate.UpToDate + ' remoteName=' + [string]$pushCaseUpToDate.RemoteName)
    Test-OriginUnchanged -Label 'push case-insensitive'

    # Push rejection (portable simulation: remote refuses packs via receive.maxInputSize=1).
    Add-LocalBranchAt -BranchRepo $pushCase.BranchRepo -Branch 'push-fail' -Ref $pushBaseTip
    Add-LocalCommit -BranchRepo $pushCase.BranchRepo -Branch 'push-fail' -FilePath 'push-fail.txt' -Content 'push fail content' -Message 'push fail commit'
    $pushFailTip = Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'push-fail'
    $pushFailRefsBefore = Get-RefsText -RepoPath $pushCase.Remote
    [void](Invoke-FixtureGit -RepoPath $pushCase.Remote -GitArgs @('config', 'receive.maxInputSize', '1'))
    $pushFail = Invoke-Catch { Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'push-fail' }
    Test-Check 'push rejected by the remote: ExitCode 4 and the not-changed message' ($pushFail.Threw -and $pushFail.ExitCode -eq 4 -and $pushFail.Message -match "pushing local branch 'push-fail' failed; the remote branch was not changed") (Get-ThrowDetail $pushFail)
    Test-Check 'push rejected: hints include git output and a credentials/network hint' ($pushFail.Threw -and (Get-ThrownHintText $pushFail) -match 'git said:' -and (Get-ThrownHintText $pushFail) -match 'Check write access/credentials')
    Test-Check 'push rejected: remote refs are unchanged (no remote branch was created)' ((Get-RefsText -RepoPath $pushCase.Remote) -eq $pushFailRefsBefore -and (Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/push-fail') -eq '')
    Test-Check 'push rejected: local branch is unchanged' ((Get-BranchTip -RepoPath $pushCase.BranchRepo -Branch 'push-fail') -eq $pushFailTip)
    [void](Invoke-FixtureGit -RepoPath $pushCase.Remote -GitArgs @('config', '--unset', 'receive.maxInputSize'))
    $pushAfterReject = Invoke-Catch { Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $pushCase.BranchRepo -RepoUrl $pushCase.RemoteUrl -Name 'push-fail' }
    Test-Check 'push after a rejected push: succeeds once the remote accepts pushes' (-not $pushAfterReject.Threw -and [bool]$pushAfterReject.Result.Created -eq $true -and [string]$pushAfterReject.Result.NewTip -eq $pushFailTip -and (Get-RefCommit -RepoPath $pushCase.Remote -Ref 'refs/heads/push-fail') -eq $pushFailTip) (Get-ThrowDetail $pushAfterReject)
    Assert-MergeCleanup -Label 'push rejections' -Case $pushCase

    # =======================================================================
    Test-Section 'v0.0029 Merge-RemoteBranches: clean multi-source, up-to-date, fast-forward, origin/, case-insensitive'
    # =======================================================================
    $mrCase = New-WriteCase 'merge-remote-clean'
    $mrBaseTip = Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/2022'
    $ctargetRemoteTip = Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/ctarget'
    $betaRemoteTip = Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/beta'
    $gammaRemoteTip = Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/gamma'
    $deltaRemoteTip = Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/delta'
    $mtargetRemoteTip = Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/mtarget'
    $fftRemoteTip = Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/fft'
    $ffsRemoteTip = Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/ffs'
    $mrOtherBefore = Get-RefsTextExcept -RepoPath $mrCase.Remote -Exclude @('ctarget')

    $mrClean = Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'ctarget' -Sources @('beta', 'gamma')
    Test-Check 'merge-remote clean: result fields (target/url/old remote/new remote/old local/local tip/created local)' ([string]$mrClean.Target -eq 'ctarget' -and [string]$mrClean.RemoteUrl -eq $mrCase.RemoteUrl -and [string]$mrClean.OldRemoteTip -eq $ctargetRemoteTip -and [string]$mrClean.NewRemoteTip -ne $ctargetRemoteTip -and [string]$mrClean.OldLocalTip -eq '' -and [string]$mrClean.LocalTip -eq [string]$mrClean.NewRemoteTip -and [bool]$mrClean.CreatedLocal -eq $true) ('target=' + [string]$mrClean.Target + ' oldRemote=' + [string]$mrClean.OldRemoteTip + ' newRemote=' + [string]$mrClean.NewRemoteTip + ' oldLocal=' + [string]$mrClean.OldLocalTip + ' created=' + [string]$mrClean.CreatedLocal)
    Test-Check 'merge-remote clean: Merged lists both sources in order, UpToDate empty, LocalName is the target' ((@($mrClean.Merged) -join '|') -eq 'beta|gamma' -and @($mrClean.UpToDate).Count -eq 0 -and [string]$mrClean.LocalName -eq 'ctarget') ((@($mrClean.Merged) -join ','))
    Test-Check 'merge-remote clean: remote target moved to the merged tip' ((Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/ctarget') -eq [string]$mrClean.NewRemoteTip)
    Test-Check 'merge-remote clean: local target created at the merged tip' ((Get-BranchTip -RepoPath $mrCase.BranchRepo -Branch 'ctarget') -eq [string]$mrClean.NewRemoteTip)
    Test-Check 'merge-remote clean: local target content from target, base and both sources' ((Get-BranchFile -RepoPath $mrCase.BranchRepo -Branch 'ctarget' -FilePath 'ctarget.txt') -eq 'ctarget content' -and (Get-BranchFile -RepoPath $mrCase.BranchRepo -Branch 'ctarget' -FilePath 'base.txt') -eq 'base content' -and (Get-BranchFile -RepoPath $mrCase.BranchRepo -Branch 'ctarget' -FilePath 'beta.txt') -eq 'beta content' -and (Get-BranchFile -RepoPath $mrCase.BranchRepo -Branch 'ctarget' -FilePath 'gamma.txt') -eq 'gamma content')
    Test-Check 'merge-remote clean: remote target content matches the local merged content' ((Get-RefFile -RepoPath $mrCase.Remote -Ref 'refs/heads/ctarget' -FilePath 'beta.txt') -eq 'beta content' -and (Get-RefFile -RepoPath $mrCase.Remote -Ref 'refs/heads/ctarget' -FilePath 'gamma.txt') -eq 'gamma content')
    Test-Check 'merge-remote clean: only the target remote ref changed (other remote branches unchanged)' ((Get-RefsTextExcept -RepoPath $mrCase.Remote -Exclude @('ctarget')) -eq $mrOtherBefore)
    Test-Check 'merge-remote clean: source remote tips are ancestors of the merged tip' ((Test-IsAncestor -RepoPath $mrCase.Remote -Ancestor $betaRemoteTip -Descendant ([string]$mrClean.NewRemoteTip)) -and (Test-IsAncestor -RepoPath $mrCase.Remote -Ancestor $gammaRemoteTip -Descendant ([string]$mrClean.NewRemoteTip)))
    $mrSubjects = @(Get-RefSubjects -RepoPath $mrCase.BranchRepo -Ref 'refs/heads/ctarget')
    Test-Check 'merge-remote clean: merge commits name beta and gamma and the target' (@($mrSubjects | Where-Object { $_ -eq "Merge branch 'beta' into ctarget" }).Count -eq 1 -and @($mrSubjects | Where-Object { $_ -eq "Merge branch 'gamma' into ctarget" }).Count -eq 1) (($mrSubjects | Select-Object -First 5) -join ' | ')
    Test-Check 'merge-remote clean: two merge commits were created' ((Get-MergeCommitCount -RepoPath $mrCase.BranchRepo -Ref 'refs/heads/ctarget') -eq 2) ('merges=' + (Get-MergeCommitCount -RepoPath $mrCase.BranchRepo -Ref 'refs/heads/ctarget'))
    Test-Check 'merge-remote clean: target and sources fetched into refs/remotes/origin' ((Get-RefCommit -RepoPath $mrCase.BranchRepo -Ref 'refs/remotes/origin/ctarget') -eq $ctargetRemoteTip -and (Get-RefCommit -RepoPath $mrCase.BranchRepo -Ref 'refs/remotes/origin/beta') -eq $betaRemoteTip -and (Get-RefCommit -RepoPath $mrCase.BranchRepo -Ref 'refs/remotes/origin/gamma') -eq $gammaRemoteTip)
    Test-NoUpstream -Label 'merge-remote clean target' -RepoPath $mrCase.BranchRepo -Branch 'ctarget'
    Assert-MergeCleanup -Label 'merge-remote clean' -Case $mrCase

    $mrCleanTip = [string]$mrClean.NewRemoteTip
    $mrUpToDate = Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'ctarget' -Sources @('beta', 'gamma')
    Test-Check 'merge-remote up-to-date: old/new remote tip and old/local tip unchanged' ([string]$mrUpToDate.OldRemoteTip -eq $mrCleanTip -and [string]$mrUpToDate.NewRemoteTip -eq $mrCleanTip -and [string]$mrUpToDate.OldLocalTip -eq $mrCleanTip -and [string]$mrUpToDate.LocalTip -eq $mrCleanTip) ('oldRemote=' + [string]$mrUpToDate.OldRemoteTip + ' newRemote=' + [string]$mrUpToDate.NewRemoteTip + ' oldLocal=' + [string]$mrUpToDate.OldLocalTip)
    Test-Check 'merge-remote up-to-date: CreatedLocal false, Merged empty, UpToDate lists both sources' ([bool]$mrUpToDate.CreatedLocal -eq $false -and @($mrUpToDate.Merged).Count -eq 0 -and (@($mrUpToDate.UpToDate) -join '|') -eq 'beta|gamma') ('merged=' + (@($mrUpToDate.Merged) -join ',') + ' uptodate=' + (@($mrUpToDate.UpToDate) -join ','))
    Test-Check 'merge-remote up-to-date: remote and local unchanged, no new merge commit' ((Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/ctarget') -eq $mrCleanTip -and (Get-BranchTip -RepoPath $mrCase.BranchRepo -Branch 'ctarget') -eq $mrCleanTip -and (Get-MergeCommitCount -RepoPath $mrCase.BranchRepo -Ref 'refs/heads/ctarget') -eq 2)
    Test-Check 'merge-remote up-to-date: other remote refs unchanged' ((Get-RefsTextExcept -RepoPath $mrCase.Remote -Exclude @('ctarget')) -eq $mrOtherBefore)
    Assert-MergeCleanup -Label 'merge-remote up-to-date' -Case $mrCase

    # duplicate/case-variant/prefix-variant sources are deduped case-insensitively.
    $mrDupUp = Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'ctarget' -Sources @('beta', 'BETA', 'origin/beta')
    Test-Check 'merge-remote duplicate/case-variant sources: deduped to one up-to-date entry, nothing changed' (@($mrDupUp.Merged).Count -eq 0 -and (@($mrDupUp.UpToDate) -join '|') -eq 'beta' -and [string]$mrDupUp.NewRemoteTip -eq $mrCleanTip -and [string]$mrDupUp.OldRemoteTip -eq $mrCleanTip) ('merged=' + (@($mrDupUp.Merged) -join ',') + ' uptodate=' + (@($mrDupUp.UpToDate) -join ','))
    Test-Check 'merge-remote duplicate sources: remote and local unchanged' ((Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/ctarget') -eq $mrCleanTip -and (Get-BranchTip -RepoPath $mrCase.BranchRepo -Branch 'ctarget') -eq $mrCleanTip)

    # fast-forward: target has no commit of its own; the source tip becomes the target tip.
    $fftOtherBefore = Get-RefsTextExcept -RepoPath $mrCase.Remote -Exclude @('fft')
    $mrFf = Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'fft' -Sources @('ffs')
    Test-Check 'merge-remote fast-forward: result old remote = base, new remote = source tip, CreatedLocal true, Merged ffs' ([string]$mrFf.OldRemoteTip -eq $fftRemoteTip -and [string]$mrFf.NewRemoteTip -eq $ffsRemoteTip -and [bool]$mrFf.CreatedLocal -eq $true -and (@($mrFf.Merged) -join '|') -eq 'ffs' -and [string]$mrFf.OldLocalTip -eq '' -and [string]$mrFf.LocalTip -eq $ffsRemoteTip) ('oldRemote=' + [string]$mrFf.OldRemoteTip + ' newRemote=' + [string]$mrFf.NewRemoteTip + ' merged=' + (@($mrFf.Merged) -join ','))
    Test-Check 'merge-remote fast-forward: remote target and local target both at the source tip' ((Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/fft') -eq $ffsRemoteTip -and (Get-BranchTip -RepoPath $mrCase.BranchRepo -Branch 'fft') -eq $ffsRemoteTip)
    Test-Check 'merge-remote fast-forward: no merge commit is created' ((Get-MergeCommitCount -RepoPath $mrCase.BranchRepo -Ref 'refs/heads/fft') -eq 0)
    Test-Check 'merge-remote fast-forward: source content present and other remote refs unchanged' ((Get-BranchFile -RepoPath $mrCase.BranchRepo -Branch 'fft' -FilePath 'ffs.txt') -eq 'ffs content' -and (Get-RefsTextExcept -RepoPath $mrCase.Remote -Exclude @('fft')) -eq $fftOtherBefore)
    Assert-MergeCleanup -Label 'merge-remote fast-forward' -Case $mrCase

    # origin/ prefixes on target and sources are stripped.
    $mtargetOtherBefore = Get-RefsTextExcept -RepoPath $mrCase.Remote -Exclude @('mtarget')
    $mrOrigin = Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'origin/mtarget' -Sources @('origin/delta', 'beta')
    Test-Check 'merge-remote origin/: target and sources are stripped and merged' ([string]$mrOrigin.Target -eq 'mtarget' -and (@($mrOrigin.Merged) -join '|') -eq 'delta|beta' -and [string]$mrOrigin.OldRemoteTip -eq $mtargetRemoteTip -and [string]$mrOrigin.NewRemoteTip -ne $mtargetRemoteTip -and [string]$mrOrigin.OldLocalTip -eq '' -and [bool]$mrOrigin.CreatedLocal -eq $true) ('target=' + [string]$mrOrigin.Target + ' merged=' + (@($mrOrigin.Merged) -join ','))
    Test-Check 'merge-remote origin/: remote and local mtarget are at the merged tip with all content' ((Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/mtarget') -eq [string]$mrOrigin.NewRemoteTip -and (Get-BranchTip -RepoPath $mrCase.BranchRepo -Branch 'mtarget') -eq [string]$mrOrigin.NewRemoteTip -and (Get-RefFile -RepoPath $mrCase.Remote -Ref 'refs/heads/mtarget' -FilePath 'delta.txt') -eq 'delta content' -and (Get-RefFile -RepoPath $mrCase.Remote -Ref 'refs/heads/mtarget' -FilePath 'beta.txt') -eq 'beta content' -and (Get-RefFile -RepoPath $mrCase.Remote -Ref 'refs/heads/mtarget' -FilePath 'mtarget.txt') -eq 'mtarget content')
    $mtargetSubjects = @(Get-RefSubjects -RepoPath $mrCase.BranchRepo -Ref 'refs/heads/mtarget')
    Test-Check 'merge-remote origin/: merge commits use the stripped source names' (@($mtargetSubjects | Where-Object { $_ -eq "Merge branch 'delta' into mtarget" }).Count -eq 1 -and @($mtargetSubjects | Where-Object { $_ -eq "Merge branch 'beta' into mtarget" }).Count -eq 1) (($mtargetSubjects | Select-Object -First 5) -join ' | ')
    Test-Check 'merge-remote origin/: other remote refs unchanged' ((Get-RefsTextExcept -RepoPath $mrCase.Remote -Exclude @('mtarget')) -eq $mtargetOtherBefore)
    Assert-MergeCleanup -Label 'merge-remote origin/ prefixes' -Case $mrCase

    # Case-insensitive remote names: target MTARGET/source GAMMA resolve to
    # canonical mtarget/gamma; the existing local mtarget is matched too.
    $mtargetTipAfterOrigin = Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/mtarget'
    $mtargetOtherAfterOrigin = Get-RefsTextExcept -RepoPath $mrCase.Remote -Exclude @('mtarget')
    $mrCaseInsensitive = Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'MTARGET' -Sources @('GAMMA')
    Test-Check 'merge-remote case-insensitive: Target is canonical mtarget and Merged is canonical gamma' ([string]$mrCaseInsensitive.Target -eq 'mtarget' -and (@($mrCaseInsensitive.Merged) -join '|') -eq 'gamma' -and [string]$mrCaseInsensitive.OldRemoteTip -eq $mtargetTipAfterOrigin -and [string]$mrCaseInsensitive.NewRemoteTip -ne $mtargetTipAfterOrigin -and [bool]$mrCaseInsensitive.CreatedLocal -eq $false -and [string]$mrCaseInsensitive.OldLocalTip -eq $mtargetTipAfterOrigin) ('target=' + [string]$mrCaseInsensitive.Target + ' merged=' + (@($mrCaseInsensitive.Merged) -join ',') + ' local=' + [string]$mrCaseInsensitive.LocalName)
    Test-Check 'merge-remote case-insensitive: existing local mtarget is fast-forwarded to the merged tip and content merged' ((Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/mtarget') -eq [string]$mrCaseInsensitive.NewRemoteTip -and (Get-BranchTip -RepoPath $mrCase.BranchRepo -Branch 'mtarget') -eq [string]$mrCaseInsensitive.NewRemoteTip -and (Get-BranchFile -RepoPath $mrCase.BranchRepo -Branch 'mtarget' -FilePath 'gamma.txt') -eq 'gamma content')
    $mtargetSubjectsAfter = @(Get-RefSubjects -RepoPath $mrCase.BranchRepo -Ref 'refs/heads/mtarget')
    Test-Check 'merge-remote case-insensitive: merge commit uses canonical names (gamma into mtarget)' (@($mtargetSubjectsAfter | Where-Object { $_ -eq "Merge branch 'gamma' into mtarget" }).Count -eq 1) (($mtargetSubjectsAfter | Select-Object -First 6) -join ' | ')
    Test-Check 'merge-remote case-insensitive: other remote refs and source branches unchanged' ((Get-RefsTextExcept -RepoPath $mrCase.Remote -Exclude @('mtarget')) -eq $mtargetOtherAfterOrigin -and (Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/gamma') -eq $gammaRemoteTip)
    Assert-MergeCleanup -Label 'merge-remote case-insensitive' -Case $mrCase

    # =======================================================================
    Test-Section 'v0.0029 Merge-RemoteBranches refusals: self, no sources, missing target/source, unreachable, invalid names'
    # =======================================================================
    # a local branch whose name matches the target does not make a missing remote target valid
    Add-LocalBranchAt -BranchRepo $mrCase.BranchRepo -Branch 'local-only-target' -Ref $mrBaseTip
    $mrRefsBefore = Get-RefsText -RepoPath $mrCase.Remote
    $mrLocalsBefore = Get-LocalRefsText -RepoPath $mrCase.BranchRepo
    $mrCleanTipAfter = Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/ctarget'
    $mrSelf = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'ctarget' -Sources @('ctarget') }
    Test-Check 'merge-remote self-source: ExitCode 2 with into-itself message' ($mrSelf.Threw -and $mrSelf.ExitCode -eq 2 -and $mrSelf.Message -match "cannot merge remote branch 'ctarget' into itself") (Get-ThrowDetail $mrSelf)
    $mrSelfOrigin = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'origin/ctarget' -Sources @('CTARGET') }
    Test-Check 'merge-remote self-source with origin/ and case difference: refused ExitCode 2' ($mrSelfOrigin.Threw -and $mrSelfOrigin.ExitCode -eq 2 -and $mrSelfOrigin.Message -match 'cannot merge remote branch' -and $mrSelfOrigin.Message -match 'into itself') (Get-ThrowDetail $mrSelfOrigin)
    $mrSelfSourceOrigin = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'ctarget' -Sources @('origin/ctarget') }
    Test-Check 'merge-remote self-source via origin/SOURCE is refused ExitCode 2' ($mrSelfSourceOrigin.Threw -and $mrSelfSourceOrigin.ExitCode -eq 2 -and $mrSelfSourceOrigin.Message -match "cannot merge remote branch 'ctarget' into itself") (Get-ThrowDetail $mrSelfSourceOrigin)
    $mrNoSources = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'ctarget' -Sources @() }
    Test-Check 'merge-remote without sources: ExitCode 2 with the no-source message and hint' ($mrNoSources.Threw -and $mrNoSources.ExitCode -eq 2 -and $mrNoSources.Message -match 'no source branch was given to merge' -and (Get-ThrownHintText $mrNoSources) -match 'Select at least one remote branch to merge') (Get-ThrowDetail $mrNoSources)
    $mrMissingTarget = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'no-such-remote' -Sources @('beta') }
    Test-Check 'merge-remote missing target: ExitCode 4 and the not-found message' ($mrMissingTarget.Threw -and $mrMissingTarget.ExitCode -eq 4 -and $mrMissingTarget.Message -match "remote branch 'no-such-remote' was not found in") (Get-ThrowDetail $mrMissingTarget)
    Test-Check 'merge-remote missing target: hints mention checking the branch name/network and no local branch is created' ($mrMissingTarget.Threw -and (Get-ThrownHintText $mrMissingTarget) -match 'Check the branch name' -and (Get-RefCommit -RepoPath $mrCase.BranchRepo -Ref 'refs/heads/no-such-remote') -eq '')
    $mrLocalOnlyTarget = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'local-only-target' -Sources @('beta') }
    Test-Check 'merge-remote target that exists only locally: ExitCode 4 not-found; local target untouched and remote unchanged' ($mrLocalOnlyTarget.Threw -and $mrLocalOnlyTarget.ExitCode -eq 4 -and $mrLocalOnlyTarget.Message -match "remote branch 'local-only-target' was not found in" -and (Get-RefCommit -RepoPath $mrCase.BranchRepo -Ref 'refs/heads/local-only-target') -eq $mrBaseTip -and (Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/local-only-target') -eq '' -and (Get-RefsText -RepoPath $mrCase.Remote) -eq $mrRefsBefore) (Get-ThrowDetail $mrLocalOnlyTarget)
    $mrMissingSource = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'ctarget' -Sources @('beta', 'no-such-source') }
    Test-Check 'merge-remote missing source: ExitCode 4 and the not-found message' ($mrMissingSource.Threw -and $mrMissingSource.ExitCode -eq 4 -and $mrMissingSource.Message -match "remote branch 'no-such-source' was not found in") (Get-ThrowDetail $mrMissingSource)
    $mrWrongCaseMissing = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'ctarget' -Sources @('NO-SUCH-SOURCE') }
    Test-Check 'merge-remote source with no case-insensitive match: ExitCode 4 not-found naming the typed source' ($mrWrongCaseMissing.Threw -and $mrWrongCaseMissing.ExitCode -eq 4 -and $mrWrongCaseMissing.Message -match "remote branch 'NO-SUCH-SOURCE' was not found") (Get-ThrowDetail $mrWrongCaseMissing)
    $mrUnreachable = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.OfflineUrl -Target 'ctarget' -Sources @('beta') }
    Test-Check 'merge-remote unreachable remote: ExitCode 4 cannot-list message with git hints' ($mrUnreachable.Threw -and $mrUnreachable.ExitCode -eq 4 -and $mrUnreachable.Message -match 'cannot list remote branches from' -and (Get-ThrownHintText $mrUnreachable) -match 'git said:') (Get-ThrowDetail $mrUnreachable)
    $mrInvalidTarget = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target '-bad' -Sources @('beta') }
    Test-Check 'merge-remote invalid target name: ExitCode 2' ($mrInvalidTarget.Threw -and $mrInvalidTarget.ExitCode -eq 2 -and $mrInvalidTarget.Message -match 'invalid target remote branch name: -bad') (Get-ThrowDetail $mrInvalidTarget)
    $mrInvalidSource = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl $mrCase.RemoteUrl -Target 'ctarget' -Sources @('beta', '-bad') }
    Test-Check 'merge-remote invalid source name: ExitCode 2' ($mrInvalidSource.Threw -and $mrInvalidSource.ExitCode -eq 2 -and $mrInvalidSource.Message -match 'invalid source remote branch name: -bad') (Get-ThrowDetail $mrInvalidSource)
    $mrEmptyUrl = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrCase.BranchRepo -RepoUrl '' -Target 'ctarget' -Sources @('beta') }
    Test-Check 'merge-remote with empty RepoUrl: ExitCode 4 and a clear message' ($mrEmptyUrl.Threw -and $mrEmptyUrl.ExitCode -eq 4 -and $mrEmptyUrl.Message -match 'the remote repository URL is empty') (Get-ThrowDetail $mrEmptyUrl)
    Test-Check 'merge-remote refusals: remote ctarget and all remote refs unchanged' ((Get-RefCommit -RepoPath $mrCase.Remote -Ref 'refs/heads/ctarget') -eq $mrCleanTipAfter -and (Get-RefsText -RepoPath $mrCase.Remote) -eq $mrRefsBefore)
    Test-Check 'merge-remote refusals: local refs unchanged' ((Get-LocalRefsText -RepoPath $mrCase.BranchRepo) -eq $mrLocalsBefore)
    Assert-MergeCleanup -Label 'merge-remote refusals' -Case $mrCase

    # =======================================================================
    Test-Section 'v0.0029 Merge-RemoteBranches: local target absent/behind/ahead/diverged, worktree guard, mixed-case local name, missing identity'
    # =======================================================================
    $mlCase = New-WriteCase 'merge-remote-local'
    $mlBaseTip = Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/2022'
    $mlCtargetRemoteTip = Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/ctarget'
    $mlAtargetRemoteTip = Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/atarget'
    $mlDtargetRemoteTip = Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/dtarget'
    $mlWtRemoteTip = Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/wt-rm-target'
    $mlMtargetRemoteTip = Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/mtarget'
    $mlItargetRemoteTip = Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/itarget'
    [void](Invoke-LibCreate -Case $mlCase -Name 'seed' -From '2022')

    # local target absent -> created (covered above); local target behind remote -> ff local first.
    Add-LocalBranchAt -BranchRepo $mlCase.BranchRepo -Branch 'ctarget' -Ref $mlBaseTip
    $mlOtherBefore = Get-RefsTextExcept -RepoPath $mlCase.Remote -Exclude @('ctarget')
    $mlBehind = Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mlCase.BranchRepo -RepoUrl $mlCase.RemoteUrl -Target 'ctarget' -Sources @('beta')
    Test-Check 'merge-remote local behind: result old local tip = pre-op local tip, CreatedLocal false, old remote = remote tip' ([string]$mlBehind.Target -eq 'ctarget' -and [string]$mlBehind.OldLocalTip -eq $mlBaseTip -and [bool]$mlBehind.CreatedLocal -eq $false -and [string]$mlBehind.OldRemoteTip -eq $mlCtargetRemoteTip -and [string]$mlBehind.NewRemoteTip -ne $mlCtargetRemoteTip -and [string]$mlBehind.LocalTip -eq [string]$mlBehind.NewRemoteTip -and (@($mlBehind.Merged) -join '|') -eq 'beta') ('oldLocal=' + [string]$mlBehind.OldLocalTip + ' oldRemote=' + [string]$mlBehind.OldRemoteTip + ' newRemote=' + [string]$mlBehind.NewRemoteTip)
    Test-Check 'merge-remote local behind: remote and local target both at the merged tip' ((Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/ctarget') -eq [string]$mlBehind.NewRemoteTip -and (Get-BranchTip -RepoPath $mlCase.BranchRepo -Branch 'ctarget') -eq [string]$mlBehind.NewRemoteTip)
    Test-Check 'merge-remote local behind: remote target content (ctarget.txt) is included after the local ff' ((Get-BranchFile -RepoPath $mlCase.BranchRepo -Branch 'ctarget' -FilePath 'ctarget.txt') -eq 'ctarget content' -and (Get-BranchFile -RepoPath $mlCase.BranchRepo -Branch 'ctarget' -FilePath 'beta.txt') -eq 'beta content' -and (Get-BranchFile -RepoPath $mlCase.BranchRepo -Branch 'ctarget' -FilePath 'base.txt') -eq 'base content')
    $mlBehindSubjects = @(Get-RefSubjects -RepoPath $mlCase.BranchRepo -Ref 'refs/heads/ctarget')
    Test-Check 'merge-remote local behind: merge commit is named beta into ctarget and other remote refs are unchanged' ((@($mlBehindSubjects | Where-Object { $_ -eq "Merge branch 'beta' into ctarget" }).Count -eq 1) -and ((Get-RefsTextExcept -RepoPath $mlCase.Remote -Exclude @('ctarget')) -eq $mlOtherBefore)) (($mlBehindSubjects | Select-Object -First 4) -join ' | ')
    Assert-MergeCleanup -Label 'merge-remote local behind' -Case $mlCase

    # local target ahead of the remote -> refused exit 2, nothing changed.
    Add-LocalBranchFromRemote -BranchRepo $mlCase.BranchRepo -Branch 'atarget' -RemoteBranch 'atarget'
    Add-LocalCommit -BranchRepo $mlCase.BranchRepo -Branch 'atarget' -FilePath 'local-ahead.txt' -Content 'local ahead content' -Message 'atarget local ahead commit'
    $mlAtargetLocalTip = Get-BranchTip -RepoPath $mlCase.BranchRepo -Branch 'atarget'
    $mlRefsBeforeAhead = Get-RefsText -RepoPath $mlCase.Remote
    $mlLocalsBeforeAhead = Get-LocalRefsText -RepoPath $mlCase.BranchRepo
    $mlAhead = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mlCase.BranchRepo -RepoUrl $mlCase.RemoteUrl -Target 'atarget' -Sources @('beta') }
    Test-Check 'merge-remote local ahead: refused with ExitCode 2 and the ahead/diverged message' ($mlAhead.Threw -and $mlAhead.ExitCode -eq 2 -and $mlAhead.Message -match "local branch 'atarget' has commits that are not on the remote branch 'atarget' \(or has diverged\); nothing was changed") (Get-ThrowDetail $mlAhead)
    Test-Check 'merge-remote local ahead: hints say to push it first and that it never force-pushes' ($mlAhead.Threw -and (Get-ThrownHintText $mlAhead) -match "Upload it first \(BranchOps\.ps1 -Operation push -Name 'atarget'\)" -and (Get-ThrownHintText $mlAhead) -match 'never force-pushes') (Get-ThrownHintText $mlAhead)
    Test-Check 'merge-remote local ahead: local tip, remote tip and all refs are unchanged' ((Get-BranchTip -RepoPath $mlCase.BranchRepo -Branch 'atarget') -eq $mlAtargetLocalTip -and (Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/atarget') -eq $mlAtargetRemoteTip -and (Get-RefsText -RepoPath $mlCase.Remote) -eq $mlRefsBeforeAhead -and (Get-LocalRefsText -RepoPath $mlCase.BranchRepo) -eq $mlLocalsBeforeAhead)
    Assert-MergeCleanup -Label 'merge-remote local ahead' -Case $mlCase

    # local target diverged from the remote -> refused exit 2, nothing changed.
    Add-LocalBranchAt -BranchRepo $mlCase.BranchRepo -Branch 'dtarget' -Ref $mlBaseTip
    Add-LocalCommit -BranchRepo $mlCase.BranchRepo -Branch 'dtarget' -FilePath 'local-dtarget.txt' -Content 'local dtarget content' -Message 'dtarget local commit'
    $mlDtargetLocalTip = Get-BranchTip -RepoPath $mlCase.BranchRepo -Branch 'dtarget'
    $mlRefsBeforeDiverged = Get-RefsText -RepoPath $mlCase.Remote
    $mlLocalsBeforeDiverged = Get-LocalRefsText -RepoPath $mlCase.BranchRepo
    $mlDiverged = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mlCase.BranchRepo -RepoUrl $mlCase.RemoteUrl -Target 'dtarget' -Sources @('beta') }
    Test-Check 'merge-remote local diverged: refused with ExitCode 2 and the ahead/diverged message' ($mlDiverged.Threw -and $mlDiverged.ExitCode -eq 2 -and $mlDiverged.Message -match "local branch 'dtarget' has commits that are not on the remote branch 'dtarget' \(or has diverged\); nothing was changed") (Get-ThrowDetail $mlDiverged)
    Test-Check 'merge-remote local diverged: local tip, remote tip and all refs are unchanged' ((Get-BranchTip -RepoPath $mlCase.BranchRepo -Branch 'dtarget') -eq $mlDtargetLocalTip -and (Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/dtarget') -eq $mlDtargetRemoteTip -and (Get-RefsText -RepoPath $mlCase.Remote) -eq $mlRefsBeforeDiverged -and (Get-LocalRefsText -RepoPath $mlCase.BranchRepo) -eq $mlLocalsBeforeDiverged)
    Assert-MergeCleanup -Label 'merge-remote local diverged' -Case $mlCase

    # local target checked out in a user worktree -> refused exit 2; works after removal.
    Add-LocalBranchFromRemote -BranchRepo $mlCase.BranchRepo -Branch 'wt-rm-target' -RemoteBranch 'wt-rm-target'
    $mlWtUserPath = Join-Path $mlCase.Dir 'user-worktree'
    [void](Invoke-FixtureGit -RepoPath $mlCase.BranchRepo -GitArgs @('worktree', 'add', '--quiet', $mlWtUserPath, 'wt-rm-target'))
    $mlWtLocalTip = Get-BranchTip -RepoPath $mlCase.BranchRepo -Branch 'wt-rm-target'
    $mlWtRefsBefore = Get-RefsText -RepoPath $mlCase.Remote
    $mlWtLocalsBefore = Get-LocalRefsText -RepoPath $mlCase.BranchRepo
    Test-Check 'fixture: user worktree has wt-rm-target checked out' ((Test-Path -LiteralPath (Join-Path $mlWtUserPath 'wt-rm-target.txt')) -and (Get-GitText -RepoPath $mlWtUserPath -GitArgs @('symbolic-ref', '--short', 'HEAD')) -eq 'wt-rm-target' -and @(Get-WorktreePaths -RepoPath $mlCase.BranchRepo).Count -eq 2)
    $mlWorktreeGuard = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mlCase.BranchRepo -RepoUrl $mlCase.RemoteUrl -Target 'wt-rm-target' -Sources @('beta') }
    Test-Check 'merge-remote worktree guard: ExitCode 2 and the checked-out message with the user worktree path' ($mlWorktreeGuard.Threw -and $mlWorktreeGuard.ExitCode -eq 2 -and $mlWorktreeGuard.Message -match "local branch 'wt-rm-target' is checked out in another worktree" -and $mlWorktreeGuard.Message -match [regex]::Escape($mlWtUserPath)) (Get-ShortText $mlWorktreeGuard.Message)
    Test-Check 'merge-remote worktree guard: hints say switch/remove the worktree and Nothing was changed' ($mlWorktreeGuard.Threw -and (Get-ThrownHintText $mlWorktreeGuard) -match 'Switch that worktree away' -and (Get-ThrownHintText $mlWorktreeGuard) -match 'Nothing was changed\.')
    Test-Check 'merge-remote worktree guard: remote, target tip, refs and the user worktree are unchanged' ((Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/wt-rm-target') -eq $mlWtRemoteTip -and (Get-BranchTip -RepoPath $mlCase.BranchRepo -Branch 'wt-rm-target') -eq $mlWtLocalTip -and (Get-RefsText -RepoPath $mlCase.Remote) -eq $mlWtRefsBefore -and (Get-LocalRefsText -RepoPath $mlCase.BranchRepo) -eq $mlWtLocalsBefore -and (Get-GitText -RepoPath $mlWtUserPath -GitArgs @('symbolic-ref', '--short', 'HEAD')) -eq 'wt-rm-target' -and (Get-GitText -RepoPath $mlWtUserPath -GitArgs @('rev-parse', 'HEAD')) -eq $mlWtLocalTip -and @(Get-WorktreePaths -RepoPath $mlCase.BranchRepo).Count -eq 2 -and @(Get-TempMergeDirs -BranchRepoPath $mlCase.BranchRepo).Count -eq 0)
    [void](Invoke-FixtureGit -RepoPath $mlCase.BranchRepo -GitArgs @('worktree', 'remove', '--force', $mlWtUserPath))
    $mlWtOtherBefore = Get-RefsTextExcept -RepoPath $mlCase.Remote -Exclude @('wt-rm-target')
    $mlAfterWorktree = Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mlCase.BranchRepo -RepoUrl $mlCase.RemoteUrl -Target 'wt-rm-target' -Sources @('beta')
    Test-Check 'merge-remote worktree guard: merge succeeds after the user worktree is removed' (-not $mlAfterWorktree.Threw -and [string]$mlAfterWorktree.Target -eq 'wt-rm-target' -and [bool]$mlAfterWorktree.CreatedLocal -eq $false -and [string]$mlAfterWorktree.OldLocalTip -eq $mlWtLocalTip -and [string]$mlAfterWorktree.NewRemoteTip -ne $mlWtLocalTip -and (Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/wt-rm-target') -eq [string]$mlAfterWorktree.NewRemoteTip -and (Get-BranchTip -RepoPath $mlCase.BranchRepo -Branch 'wt-rm-target') -eq [string]$mlAfterWorktree.NewRemoteTip) (Get-ThrowDetail $mlAfterWorktree)
    Test-Check 'merge-remote worktree guard: merged content includes wt-rm-target.txt and beta.txt; other remote refs unchanged' ((Get-BranchFile -RepoPath $mlCase.BranchRepo -Branch 'wt-rm-target' -FilePath 'wt-rm-target.txt') -eq 'wt remote target content' -and (Get-BranchFile -RepoPath $mlCase.BranchRepo -Branch 'wt-rm-target' -FilePath 'beta.txt') -eq 'beta content' -and (Get-RefsTextExcept -RepoPath $mlCase.Remote -Exclude @('wt-rm-target')) -eq $mlWtOtherBefore)
    Assert-MergeCleanup -Label 'merge-remote after worktree removal' -Case $mlCase

    # local branch with the target name but a different case is matched and kept.
    Add-LocalBranchFromRemote -BranchRepo $mlCase.BranchRepo -Branch 'MTARGET' -RemoteBranch 'mtarget'
    $mlMtargetOtherBefore = Get-RefsTextExcept -RepoPath $mlCase.Remote -Exclude @('mtarget')
    $mlMixedCase = Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mlCase.BranchRepo -RepoUrl $mlCase.RemoteUrl -Target 'mtarget' -Sources @('beta')
    Test-Check 'merge-remote mixed-case local target: LocalName is the actual local branch (MTARGET), CreatedLocal false, old remote/local tips correct' ([string]$mlMixedCase.Target -eq 'mtarget' -and [string]$mlMixedCase.LocalName -eq 'MTARGET' -and [bool]$mlMixedCase.CreatedLocal -eq $false -and [string]$mlMixedCase.OldRemoteTip -eq $mlMtargetRemoteTip -and [string]$mlMixedCase.OldLocalTip -eq $mlMtargetRemoteTip -and [string]$mlMixedCase.LocalTip -eq [string]$mlMixedCase.NewRemoteTip) ('target=' + [string]$mlMixedCase.Target + ' localName=' + [string]$mlMixedCase.LocalName + ' oldRemote=' + [string]$mlMixedCase.OldRemoteTip + ' oldLocal=' + [string]$mlMixedCase.OldLocalTip)
    Test-Check 'merge-remote mixed-case local target: remote mtarget and local MTARGET are at the merged tip; no lower-case local mtarget is created' ((Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/mtarget') -eq [string]$mlMixedCase.NewRemoteTip -and (Get-BranchTip -RepoPath $mlCase.BranchRepo -Branch 'MTARGET') -eq [string]$mlMixedCase.NewRemoteTip -and (Get-RefCommit -RepoPath $mlCase.BranchRepo -Ref 'refs/heads/mtarget') -eq '' -and (Get-BranchFile -RepoPath $mlCase.BranchRepo -Branch 'MTARGET' -FilePath 'beta.txt') -eq 'beta content')
    Test-Check 'merge-remote mixed-case local target: other remote refs unchanged' ((Get-RefsTextExcept -RepoPath $mlCase.Remote -Exclude @('mtarget')) -eq $mlMtargetOtherBefore)
    Assert-MergeCleanup -Label 'merge-remote mixed-case local target' -Case $mlCase

    # missing git identity: local target created then removed again; remote unchanged.
    $mlItargetOtherBefore = Get-RefsTextExcept -RepoPath $mlCase.Remote -Exclude @('itarget')
    $mlLocalsBeforeIdentity = Get-LocalRefsText -RepoPath $mlCase.BranchRepo
    Clear-TestIdentity
    try {
        $mlNoIdentity = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mlCase.BranchRepo -RepoUrl $mlCase.RemoteUrl -Target 'itarget' -Sources @('beta') }
    } finally {
        Set-TestIdentity
    }
    Test-Check 'merge-remote without git identity: ExitCode 4 and the clear identity message' ($mlNoIdentity.Threw -and $mlNoIdentity.ExitCode -eq 4 -and $mlNoIdentity.Message -match 'git author identity is not configured' -and $mlNoIdentity.Message -match 'user\.name') (Get-ThrowDetail $mlNoIdentity)
    Test-Check 'merge-remote without git identity: the newly created local target is removed again and local refs are unchanged' ((Get-RefCommit -RepoPath $mlCase.BranchRepo -Ref 'refs/heads/itarget') -eq '' -and (Get-LocalRefsText -RepoPath $mlCase.BranchRepo) -eq $mlLocalsBeforeIdentity)
    Test-Check 'merge-remote without git identity: remote target and other remote refs unchanged' ((Get-RefCommit -RepoPath $mlCase.Remote -Ref 'refs/heads/itarget') -eq $mlItargetRemoteTip -and (Get-RefsTextExcept -RepoPath $mlCase.Remote -Exclude @('itarget')) -eq $mlItargetOtherBefore)
    Assert-MergeCleanup -Label 'merge-remote missing identity' -Case $mlCase

    # =======================================================================
    Test-Section 'v0.0029 Merge-RemoteBranches: conflict atomic (local created / existing / behind) and push rejection rollback'
    # =======================================================================
    $mrcCase = New-WriteCase 'merge-remote-conflict'
    $mrcBaseTip = Get-RefCommit -RepoPath $mrcCase.Remote -Ref 'refs/heads/2022'
    $mrcCtargetTip = Get-RefCommit -RepoPath $mrcCase.Remote -Ref 'refs/heads/ctarget'
    [void](Invoke-LibCreate -Case $mrcCase -Name 'seed' -From '2022')
    $mrcOtherBefore = Get-RefsTextExcept -RepoPath $mrcCase.Remote -Exclude @('ctarget')

    # local target absent -> created, merge conflicts, local removed again, remote unchanged.
    $mrcRefsBefore = Get-RefsText -RepoPath $mrcCase.Remote
    $mrcLocalsBefore = Get-LocalRefsText -RepoPath $mrcCase.BranchRepo
    $mrcConflictCreated = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrcCase.BranchRepo -RepoUrl $mrcCase.RemoteUrl -Target 'ctarget' -Sources @('rc_a', 'rc_b') }
    Test-Check 'merge-remote conflict (local created): ExitCode 4 and the remote-branch message with NOTHING was pushed' ($mrcConflictCreated.Threw -and $mrcConflictCreated.ExitCode -eq 4 -and $mrcConflictCreated.Message -match "auto-merge failed for source 'rc_b' into remote branch 'ctarget' \(conflict or merge error\); NOTHING was pushed") (Get-ThrowDetail $mrcConflictCreated)
    Test-Check 'merge-remote conflict (local created): hints say remote NOT changed, new local branch removed again, and include git output' ($mrcConflictCreated.Threw -and (Get-ThrownHintText $mrcConflictCreated) -match "The remote branch 'ctarget' was NOT changed \(nothing was pushed\); the new local branch 'ctarget' was removed again\." -and (Get-ThrownHintText $mrcConflictCreated) -match 'git said:' -and (Get-ThrownHintText $mrcConflictCreated) -match 'Only clean/auto-merge-able merges are performed') (Get-ThrownHintText $mrcConflictCreated)
    Test-Check 'merge-remote conflict (local created): hints do not use the local-merge wording (NONE of the old hints)' ((Get-ThrownHintText $mrcConflictCreated) -notmatch 'NOTHING was changed' -and (Get-ThrownHintText $mrcConflictCreated) -notmatch 'was restored to')
    Test-Check 'merge-remote conflict (local created): the new local target was removed again' ((Get-RefCommit -RepoPath $mrcCase.BranchRepo -Ref 'refs/heads/ctarget') -eq '' -and (Get-LocalRefsText -RepoPath $mrcCase.BranchRepo) -eq $mrcLocalsBefore)
    Test-Check 'merge-remote conflict (local created): remote target and all remote refs are unchanged' ((Get-RefCommit -RepoPath $mrcCase.Remote -Ref 'refs/heads/ctarget') -eq $mrcCtargetTip -and (Get-RefsText -RepoPath $mrcCase.Remote) -eq $mrcRefsBefore)
    Assert-MergeCleanup -Label 'merge-remote conflict (local created)' -Case $mrcCase

    $mrcAfterConflict = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrcCase.BranchRepo -RepoUrl $mrcCase.RemoteUrl -Target 'ctarget' -Sources @('beta') }
    Test-Check 'merge-remote conflict: a later clean merge of the remote target works' (-not $mrcAfterConflict.Threw -and [string]$mrcAfterConflict.Result.NewRemoteTip -ne $mrcCtargetTip -and (Get-BranchFile -RepoPath $mrcCase.BranchRepo -Branch 'ctarget' -FilePath 'beta.txt') -eq 'beta content' -and (Get-RefCommit -RepoPath $mrcCase.Remote -Ref 'refs/heads/ctarget') -eq [string]$mrcAfterConflict.Result.NewRemoteTip) (Get-ThrowDetail $mrcAfterConflict)
    $mrcCleanTip = [string]$mrcAfterConflict.Result.NewRemoteTip
    Assert-MergeCleanup -Label 'merge-remote after conflict (clean merge)' -Case $mrcCase

    # local target exists and equals the remote tip -> merge conflicts, local restored to its pre-op tip.
    $mrcRefsBeforeExisting = Get-RefsText -RepoPath $mrcCase.Remote
    $mrcConflictExisting = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrcCase.BranchRepo -RepoUrl $mrcCase.RemoteUrl -Target 'ctarget' -Sources @('rc_a', 'rc_b') }
    Test-Check 'merge-remote conflict (existing local): ExitCode 4 and the remote-branch message' ($mrcConflictExisting.Threw -and $mrcConflictExisting.ExitCode -eq 4 -and $mrcConflictExisting.Message -match "auto-merge failed for source 'rc_b' into remote branch 'ctarget' \(conflict or merge error\); NOTHING was pushed") (Get-ThrowDetail $mrcConflictExisting)
    Test-Check "merge-remote conflict (existing local): hint says remote NOT changed and local restored to the pre-op tip" ($mrcConflictExisting.Threw -and (Get-ThrownHintText $mrcConflictExisting) -match ("The remote branch 'ctarget' was NOT changed \(nothing was pushed\); local branch 'ctarget' was restored to " + $mrcCleanTip.Substring(0, 12) + '\.')) (Get-ThrownHintText $mrcConflictExisting)
    Test-Check 'merge-remote conflict (existing local): local target tip/tree unchanged, no clean.txt, remote refs unchanged' ((Get-BranchTip -RepoPath $mrcCase.BranchRepo -Branch 'ctarget') -eq $mrcCleanTip -and (Get-BranchTree -RepoPath $mrcCase.BranchRepo -Branch 'ctarget') -eq (Get-RefTree -RepoPath $mrcCase.Remote -Ref 'refs/heads/ctarget') -and (Get-BranchFile -RepoPath $mrcCase.BranchRepo -Branch 'ctarget' -FilePath 'clean.txt') -eq '' -and (Get-RefsText -RepoPath $mrcCase.Remote) -eq $mrcRefsBeforeExisting)
    Assert-MergeCleanup -Label 'merge-remote conflict (existing local)' -Case $mrcCase

    # local target behind the remote -> ff first, then conflict -> restored to the OLD local tip (not the remote tip).
    [void](Invoke-FixtureGit -RepoPath $mrcCase.BranchRepo -GitArgs @('branch', '-f', 'ctarget', $mrcBaseTip))
    $mrcRefsBeforeBehind = Get-RefsText -RepoPath $mrcCase.Remote
    $mrcConflictBehind = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrcCase.BranchRepo -RepoUrl $mrcCase.RemoteUrl -Target 'ctarget' -Sources @('rc_a', 'rc_b') }
    Test-Check 'merge-remote conflict (local behind): ExitCode 4 and the remote-branch message' ($mrcConflictBehind.Threw -and $mrcConflictBehind.ExitCode -eq 4 -and $mrcConflictBehind.Message -match "auto-merge failed for source 'rc_b' into remote branch 'ctarget' \(conflict or merge error\); NOTHING was pushed") (Get-ThrowDetail $mrcConflictBehind)
    Test-Check 'merge-remote conflict (local behind): local target restored to its pre-operation tip (behind the remote), not to the remote tip' ((Get-BranchTip -RepoPath $mrcCase.BranchRepo -Branch 'ctarget') -eq $mrcBaseTip -and $mrcBaseTip -ne $mrcCleanTip) ('local=' + (Get-BranchTip -RepoPath $mrcCase.BranchRepo -Branch 'ctarget') + ' expected=' + $mrcBaseTip)
    Test-Check "merge-remote conflict (local behind): hint says restored to the old local tip" ($mrcConflictBehind.Threw -and (Get-ThrownHintText $mrcConflictBehind) -match ("local branch 'ctarget' was restored to " + $mrcBaseTip.Substring(0, 12) + '\.')) (Get-ThrownHintText $mrcConflictBehind)
    Test-Check 'merge-remote conflict (local behind): remote target and all remote refs unchanged' ((Get-RefCommit -RepoPath $mrcCase.Remote -Ref 'refs/heads/ctarget') -eq $mrcCleanTip -and (Get-RefsText -RepoPath $mrcCase.Remote) -eq $mrcRefsBeforeBehind)
    Assert-MergeCleanup -Label 'merge-remote conflict (local behind)' -Case $mrcCase
    Test-Check 'merge-remote conflict: non-target remote refs are unchanged throughout' ((Get-RefsTextExcept -RepoPath $mrcCase.Remote -Exclude @('ctarget')) -eq $mrcOtherBefore)

    # Push rejected by the remote (portable receive.maxInputSize=1): local restored/deleted, remote unchanged.
    $mrrCase = New-WriteCase 'merge-remote-reject'
    $mrrBaseTip = Get-RefCommit -RepoPath $mrrCase.Remote -Ref 'refs/heads/2022'
    $mrrCtargetTip = Get-RefCommit -RepoPath $mrrCase.Remote -Ref 'refs/heads/ctarget'
    [void](Invoke-LibCreate -Case $mrrCase -Name 'seed' -From '2022')
    $mrrOtherBefore = Get-RefsTextExcept -RepoPath $mrrCase.Remote -Exclude @('ctarget')
    [void](Invoke-FixtureGit -RepoPath $mrrCase.Remote -GitArgs @('config', 'receive.maxInputSize', '1'))
    $mrrRefsBefore = Get-RefsText -RepoPath $mrrCase.Remote
    $mrrLocalsBefore = Get-LocalRefsText -RepoPath $mrrCase.BranchRepo
    $mrrRejectCreated = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrrCase.BranchRepo -RepoUrl $mrrCase.RemoteUrl -Target 'ctarget' -Sources @('beta') }
    Test-Check 'merge-remote push rejected (local created): ExitCode 4 and the push-failed message' ($mrrRejectCreated.Threw -and $mrrRejectCreated.ExitCode -eq 4 -and $mrrRejectCreated.Message -match "pushing remote branch 'ctarget' failed; the remote branch was not changed") (Get-ThrowDetail $mrrRejectCreated)
    Test-Check 'merge-remote push rejected (local created): hints include git output, remote not changed / new local branch removed again, and retry' ($mrrRejectCreated.Threw -and (Get-ThrownHintText $mrrRejectCreated) -match 'git said:' -and (Get-ThrownHintText $mrrRejectCreated) -match 'The remote branch was not changed \(another commit may have landed, or the login/network failed\); the new local branch was removed again\.' -and (Get-ThrownHintText $mrrRejectCreated) -match 'Run the merge again after checking the remote branch') (Get-ThrownHintText $mrrRejectCreated)
    Test-Check 'merge-remote push rejected (local created): local target removed again, local refs unchanged' ((Get-RefCommit -RepoPath $mrrCase.BranchRepo -Ref 'refs/heads/ctarget') -eq '' -and (Get-LocalRefsText -RepoPath $mrrCase.BranchRepo) -eq $mrrLocalsBefore)
    Test-Check 'merge-remote push rejected (local created): remote target and all remote refs unchanged' ((Get-RefCommit -RepoPath $mrrCase.Remote -Ref 'refs/heads/ctarget') -eq $mrrCtargetTip -and (Get-RefsText -RepoPath $mrrCase.Remote) -eq $mrrRefsBefore)
    Assert-MergeCleanup -Label 'merge-remote push rejected (local created)' -Case $mrrCase

    # local target behind -> ff first -> push rejected -> restored to the OLD local tip.
    Add-LocalBranchAt -BranchRepo $mrrCase.BranchRepo -Branch 'ctarget' -Ref $mrrBaseTip
    $mrrRejectBehind = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrrCase.BranchRepo -RepoUrl $mrrCase.RemoteUrl -Target 'ctarget' -Sources @('beta') }
    Test-Check 'merge-remote push rejected (local behind): ExitCode 4 with the push-failed message and restored-to hint' ($mrrRejectBehind.Threw -and $mrrRejectBehind.ExitCode -eq 4 -and $mrrRejectBehind.Message -match "pushing remote branch 'ctarget' failed; the remote branch was not changed" -and (Get-ThrownHintText $mrrRejectBehind) -match 'The remote branch was not changed \(another commit may have landed, or the login/network failed\); the local branch was restored\.') (Get-ThrowDetail $mrrRejectBehind)
    Test-Check 'merge-remote push rejected (local behind): local target restored to its pre-op tip; remote unchanged' ((Get-BranchTip -RepoPath $mrrCase.BranchRepo -Branch 'ctarget') -eq $mrrBaseTip -and (Get-RefCommit -RepoPath $mrrCase.Remote -Ref 'refs/heads/ctarget') -eq $mrrCtargetTip -and (Get-RefsText -RepoPath $mrrCase.Remote) -eq $mrrRefsBefore)
    Assert-MergeCleanup -Label 'merge-remote push rejected (local behind)' -Case $mrrCase

    # local target equal to the remote tip -> merge commit, push rejected -> restored to the old (== remote) tip.
    # (the previous test restored the local target to the old base tip; move it up to the remote tip)
    [void](Invoke-FixtureGit -RepoPath $mrrCase.BranchRepo -GitArgs @('branch', '-f', 'ctarget', $mrrCtargetTip))
    $mrrRejectEqual = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrrCase.BranchRepo -RepoUrl $mrrCase.RemoteUrl -Target 'ctarget' -Sources @('beta') }
    Test-Check 'merge-remote push rejected (local equal): ExitCode 4 with the push-failed message and restored hint' ($mrrRejectEqual.Threw -and $mrrRejectEqual.ExitCode -eq 4 -and $mrrRejectEqual.Message -match "pushing remote branch 'ctarget' failed; the remote branch was not changed" -and (Get-ThrownHintText $mrrRejectEqual) -match 'the local branch was restored\.') (Get-ThrowDetail $mrrRejectEqual)
    Test-Check 'merge-remote push rejected (local equal): local target restored to the old (remote) tip, no beta.txt; remote unchanged' ((Get-BranchTip -RepoPath $mrrCase.BranchRepo -Branch 'ctarget') -eq $mrrCtargetTip -and (Get-BranchFile -RepoPath $mrrCase.BranchRepo -Branch 'ctarget' -FilePath 'beta.txt') -eq '' -and (Get-RefCommit -RepoPath $mrrCase.Remote -Ref 'refs/heads/ctarget') -eq $mrrCtargetTip -and (Get-RefsText -RepoPath $mrrCase.Remote) -eq $mrrRefsBefore)
    Assert-MergeCleanup -Label 'merge-remote push rejected (local equal)' -Case $mrrCase
    Test-Check 'merge-remote push rejected: non-target remote refs unchanged' ((Get-RefsTextExcept -RepoPath $mrrCase.Remote -Exclude @('ctarget')) -eq $mrrOtherBefore)

    # BranchOps merge-remote push rejection: exit 4, ERROR + hints, local restored, remote unchanged.
    $mrrOpsRun = Invoke-Ops -Case $mrrCase -Operation 'merge-remote' -Extra @('-Target', 'ctarget', '-Merge', 'beta')
    Test-Check 'ops merge-remote push rejected: exits 4 with ERROR and the push-failed message' ($mrrOpsRun.ExitCode -eq 4 -and $mrrOpsRun.Output -match '(?m)^ERROR: ' -and $mrrOpsRun.Output -match "pushing remote branch 'ctarget' failed; the remote branch was not changed") ('exit=' + $mrrOpsRun.ExitCode + ' output=' + (Get-ShortText $mrrOpsRun.Output))
    Test-Check 'ops merge-remote push rejected: prints git-said and remote-not-changed hints' ($mrrOpsRun.Output -match '  - git said:' -and $mrrOpsRun.Output -match 'The remote branch was not changed \(another commit may have landed, or the login/network failed\); the local branch was restored\.' -and $mrrOpsRun.Output -match '  - Run the merge again after checking the remote branch')
    Test-Check 'ops merge-remote push rejected: local target restored and remote unchanged' ((Get-BranchTip -RepoPath $mrrCase.BranchRepo -Branch 'ctarget') -eq $mrrCtargetTip -and (Get-RefCommit -RepoPath $mrrCase.Remote -Ref 'refs/heads/ctarget') -eq $mrrCtargetTip -and (Get-RefsText -RepoPath $mrrCase.Remote) -eq $mrrRefsBefore)
    Test-Check 'ops merge-remote push rejected: no success lines are printed' (-not ($mrrOpsRun.Output -match 'remote branch .* updated:') -and -not ($mrrOpsRun.Output -match 'only remote branch'))
    [void](Invoke-FixtureGit -RepoPath $mrrCase.Remote -GitArgs @('config', '--unset', 'receive.maxInputSize'))
    $mrrAfterUnset = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $mrrCase.BranchRepo -RepoUrl $mrrCase.RemoteUrl -Target 'ctarget' -Sources @('beta') }
    Test-Check 'merge-remote after the remote accepts pushes again: succeeds and updates remote + local' (-not $mrrAfterUnset.Threw -and [string]$mrrAfterUnset.Result.OldRemoteTip -eq $mrrCtargetTip -and [string]$mrrAfterUnset.Result.NewRemoteTip -ne $mrrCtargetTip -and (Get-RefCommit -RepoPath $mrrCase.Remote -Ref 'refs/heads/ctarget') -eq [string]$mrrAfterUnset.Result.NewRemoteTip -and (Get-BranchTip -RepoPath $mrrCase.BranchRepo -Branch 'ctarget') -eq [string]$mrrAfterUnset.Result.NewRemoteTip -and (Get-BranchFile -RepoPath $mrrCase.BranchRepo -Branch 'ctarget' -FilePath 'beta.txt') -eq 'beta content') (Get-ThrowDetail $mrrAfterUnset)
    Assert-MergeCleanup -Label 'merge-remote after push rejection' -Case $mrrCase

    # =======================================================================
    Test-Section 'v0.0029 BranchOps push: human output, JSON, exit codes 0/2/4'
    # =======================================================================
    $opbCase = New-WriteCase 'ops-push'
    $opbBaseTip = Get-RefCommit -RepoPath $opbCase.Remote -Ref 'refs/heads/2022'
    [void](Invoke-LibCreate -Case $opbCase -Name 'seed' -From '2022')
    Add-LocalBranchAt -BranchRepo $opbCase.BranchRepo -Branch 'ops-create' -Ref $opbBaseTip
    Add-LocalCommit -BranchRepo $opbCase.BranchRepo -Branch 'ops-create' -FilePath 'ops-create.txt' -Content 'ops create content' -Message 'ops create commit'
    $opbCreateTip = Get-BranchTip -RepoPath $opbCase.BranchRepo -Branch 'ops-create'

    $opbCreateRun = Invoke-Ops -Case $opbCase -Operation 'push' -Extra @('-Name', 'ops-create')
    Test-Check 'ops push create: exits 0 and creates the remote branch' ($opbCreateRun.ExitCode -eq 0 -and (Get-RefCommit -RepoPath $opbCase.Remote -Ref 'refs/heads/ops-create') -eq $opbCreateTip) ('exit=' + $opbCreateRun.ExitCode + ' output=' + (Get-ShortText $opbCreateRun.Output))
    Test-Check "ops push create: single line 'created remote branch ... at <12> (pushed local branch ...)'" ($opbCreateRun.Output -match "(?m)^created remote branch 'ops-create' at [0-9a-f]{12} \(pushed local branch 'ops-create'\)") (Get-ShortText $opbCreateRun.Output)
    Test-Check 'ops push create: no local-only note and no create/merge lines' (-not ($opbCreateRun.Output -match 'local only:') -and -not ($opbCreateRun.Output -match 'created local branch') -and -not ($opbCreateRun.Output -match 'source ')) (Get-ShortText $opbCreateRun.Output)
    Test-Check 'ops push create: remote content matches the local branch' ((Get-RefFile -RepoPath $opbCase.Remote -Ref 'refs/heads/ops-create' -FilePath 'ops-create.txt') -eq 'ops create content')

    # fast-forward update
    Add-LocalBranchAt -BranchRepo $opbCase.BranchRepo -Branch 'ops-ff' -Ref $opbBaseTip
    Add-LocalCommit -BranchRepo $opbCase.BranchRepo -Branch 'ops-ff' -FilePath 'ops-ff-one.txt' -Content 'ops ff one' -Message 'ops ff one'
    $opbFfFirstTip = Get-BranchTip -RepoPath $opbCase.BranchRepo -Branch 'ops-ff'
    $opbFfFirstRun = Invoke-Ops -Case $opbCase -Operation 'push' -Extra @('-Name', 'ops-ff')
    Test-Check 'ops push ff fixture: first upload creates the remote branch' ($opbFfFirstRun.ExitCode -eq 0 -and (Get-RefCommit -RepoPath $opbCase.Remote -Ref 'refs/heads/ops-ff') -eq $opbFfFirstTip) ('exit=' + $opbFfFirstRun.ExitCode + ' output=' + (Get-ShortText $opbFfFirstRun.Output))
    Add-LocalCommit -BranchRepo $opbCase.BranchRepo -Branch 'ops-ff' -FilePath 'ops-ff-two.txt' -Content 'ops ff two' -Message 'ops ff two'
    $opbFfSecondTip = Get-BranchTip -RepoPath $opbCase.BranchRepo -Branch 'ops-ff'
    $opbFfRun = Invoke-Ops -Case $opbCase -Operation 'push' -Extra @('-Name', 'ops-ff')
    Test-Check 'ops push fast-forward: exits 0 and prints old -> new (12 chars each)' ($opbFfRun.ExitCode -eq 0 -and $opbFfRun.Output -match ("(?m)^pushed local branch 'ops-ff' to remote: " + $opbFfFirstTip.Substring(0, 12) + ' -> ' + $opbFfSecondTip.Substring(0, 12))) ('exit=' + $opbFfRun.ExitCode + ' output=' + (Get-ShortText $opbFfRun.Output))
    Test-Check 'ops push fast-forward: remote moved to the local tip with both files' ((Get-RefCommit -RepoPath $opbCase.Remote -Ref 'refs/heads/ops-ff') -eq $opbFfSecondTip -and (Get-RefFile -RepoPath $opbCase.Remote -Ref 'refs/heads/ops-ff' -FilePath 'ops-ff-two.txt') -eq 'ops ff two')
    $opbUpRun = Invoke-Ops -Case $opbCase -Operation 'push' -Extra @('-Name', 'ops-ff')
    Test-Check "ops push up-to-date: exits 0 and prints 'remote branch ... is already up to date at <12>'" ($opbUpRun.ExitCode -eq 0 -and $opbUpRun.Output -match ("(?m)^remote branch 'ops-ff' is already up to date at " + $opbFfSecondTip.Substring(0, 12))) ('exit=' + $opbUpRun.ExitCode + ' output=' + (Get-ShortText $opbUpRun.Output))
    Test-Check 'ops push up-to-date: remote unchanged' ((Get-RefCommit -RepoPath $opbCase.Remote -Ref 'refs/heads/ops-ff') -eq $opbFfSecondTip)

    # push -Json (created then up-to-date)
    Add-LocalBranchAt -BranchRepo $opbCase.BranchRepo -Branch 'ops-json' -Ref $opbBaseTip
    Add-LocalCommit -BranchRepo $opbCase.BranchRepo -Branch 'ops-json' -FilePath 'ops-json.txt' -Content 'ops json content' -Message 'ops json commit'
    $opbJsonTip = Get-BranchTip -RepoPath $opbCase.BranchRepo -Branch 'ops-json'
    $opbJsonRun = Invoke-Ops -Case $opbCase -Operation 'push' -Extra @('-Name', 'ops-json') -Json
    $opbJsonParsed = ConvertFrom-JsonText -Text $opbJsonRun.Output
    Test-Check 'ops push -Json: exits 0 with parseable JSON only' ($opbJsonRun.ExitCode -eq 0 -and $opbJsonParsed.Ok -and -not ($opbJsonRun.Output -match 'created remote branch')) ('exit=' + $opbJsonRun.ExitCode + ' error=' + $opbJsonParsed.Error + ' output=' + (Get-ShortText $opbJsonRun.Output))
    if ($opbJsonParsed.Ok) {
        $pj = $opbJsonParsed.Value
        Test-Check 'ops push -Json: operation/name/remote_name/remote_url fields' ([string]$pj.operation -eq 'push' -and [string]$pj.name -eq 'ops-json' -and [string]$pj.remote_name -eq 'ops-json' -and [string]$pj.remote_url -eq $opbCase.RemoteUrl) ('operation=' + [string]$pj.operation + ' name=' + [string]$pj.name + ' remote=' + [string]$pj.remote_name)
        Test-Check 'ops push -Json (created): created true, up_to_date false, empty old tip, new tip = local tip' ([bool]$pj.created -eq $true -and [bool]$pj.up_to_date -eq $false -and [string]$pj.old_remote_tip -eq '' -and [string]$pj.new_tip -eq $opbJsonTip) ('created=' + [string]$pj.created + ' old=' + [string]$pj.old_remote_tip + ' new=' + [string]$pj.new_tip + ' expected=' + $opbJsonTip)
    } else {
        Test-Check 'ops push -Json: operation/name/remote_name/remote_url fields' $false $opbJsonParsed.Error
        Test-Check 'ops push -Json (created): created true, up_to_date false, empty old tip, new tip = local tip' $false $opbJsonParsed.Error
    }
    $opbJsonUpRun = Invoke-Ops -Case $opbCase -Operation 'push' -Extra @('-Name', 'ops-json') -Json
    $opbJsonUpParsed = ConvertFrom-JsonText -Text $opbJsonUpRun.Output
    Test-Check 'ops push -Json (up-to-date): parseable, created false, up_to_date true, old == new == tip' ($opbJsonUpRun.ExitCode -eq 0 -and $opbJsonUpParsed.Ok -and [bool]$opbJsonUpParsed.Value.created -eq $false -and [bool]$opbJsonUpParsed.Value.up_to_date -eq $true -and [string]$opbJsonUpParsed.Value.old_remote_tip -eq $opbJsonTip -and [string]$opbJsonUpParsed.Value.new_tip -eq $opbJsonTip) ('exit=' + $opbJsonUpRun.ExitCode + ' error=' + $opbJsonUpParsed.Error + ' output=' + (Get-ShortText $opbJsonUpRun.Output))

    # refusals / errors through the CLI
    $opbRefsBefore = Get-RefsText -RepoPath $opbCase.Remote
    $opbMissingLocal = Invoke-Ops -Case $opbCase -Operation 'push' -Extra @('-Name', 'no-such-local')
    Test-Check 'ops push missing local: exits 2 with ERROR, the not-exist message and the Create-it-first hint' ($opbMissingLocal.ExitCode -eq 2 -and $opbMissingLocal.Output -match '(?m)^ERROR: ' -and $opbMissingLocal.Output -match "local branch 'no-such-local' does not exist" -and $opbMissingLocal.Output -match '  - Create it first') ('exit=' + $opbMissingLocal.ExitCode + ' output=' + (Get-ShortText $opbMissingLocal.Output))
    $opbNoName = Invoke-Ops -Case $opbCase -Operation 'push'
    Test-Check 'ops push without -Name: exits 2 with ERROR and the Pass -Name hint' ($opbNoName.ExitCode -eq 2 -and $opbNoName.Output -match '(?m)^ERROR: ' -and $opbNoName.Output -match 'no local branch was given to upload' -and $opbNoName.Output -match '  - Pass -Name') ('exit=' + $opbNoName.ExitCode + ' output=' + (Get-ShortText $opbNoName.Output))

    Add-LocalBranchAt -BranchRepo $opbCase.BranchRepo -Branch 'beta' -Ref $opbBaseTip
    $opbBetaRemoteTip = Get-RefCommit -RepoPath $opbCase.Remote -Ref 'refs/heads/beta'
    $opbDiverged = Invoke-Ops -Case $opbCase -Operation 'push' -Extra @('-Name', 'beta')
    Test-Check 'ops push divergent local: exits 4 with ERROR and the nothing-was-pushed message' ($opbDiverged.ExitCode -eq 4 -and $opbDiverged.Output -match '(?m)^ERROR: ' -and $opbDiverged.Output -match "cannot push local branch 'beta': remote branch 'beta' has commits that are not in the local branch \(or has diverged\); nothing was pushed") ('exit=' + $opbDiverged.ExitCode + ' output=' + (Get-ShortText $opbDiverged.Output))
    Test-Check 'ops push divergent local: prints the merge-first and no-force-push hints' ($opbDiverged.Output -match '  - Merge the remote branch into the local branch first' -and $opbDiverged.Output -match '  - No force-push is ever performed')
    Test-Check 'ops push divergent local: remote branch and all remote refs unchanged' ((Get-RefCommit -RepoPath $opbCase.Remote -Ref 'refs/heads/beta') -eq $opbBetaRemoteTip -and (Get-RefsText -RepoPath $opbCase.Remote) -eq $opbRefsBefore)

    Add-LocalBranchAt -BranchRepo $opbCase.BranchRepo -Branch 'ops-fail' -Ref $opbBaseTip
    Add-LocalCommit -BranchRepo $opbCase.BranchRepo -Branch 'ops-fail' -FilePath 'ops-fail.txt' -Content 'ops fail content' -Message 'ops fail commit'
    $opbFailTip = Get-BranchTip -RepoPath $opbCase.BranchRepo -Branch 'ops-fail'
    [void](Invoke-FixtureGit -RepoPath $opbCase.Remote -GitArgs @('config', 'receive.maxInputSize', '1'))
    $opbFailRun = Invoke-Ops -Case $opbCase -Operation 'push' -Extra @('-Name', 'ops-fail')
    Test-Check 'ops push rejected: exits 4 with ERROR and the push-failed/not-changed message' ($opbFailRun.ExitCode -eq 4 -and $opbFailRun.Output -match '(?m)^ERROR: ' -and $opbFailRun.Output -match "pushing local branch 'ops-fail' failed; the remote branch was not changed") ('exit=' + $opbFailRun.ExitCode + ' output=' + (Get-ShortText $opbFailRun.Output))
    Test-Check 'ops push rejected: prints git-said and write-access/credentials hints' ($opbFailRun.Output -match '  - git said:' -and $opbFailRun.Output -match '  - Check write access/credentials')
    Test-Check 'ops push rejected: remote refs unchanged and local branch kept' ((Get-RefsText -RepoPath $opbCase.Remote) -eq $opbRefsBefore -and (Get-BranchTip -RepoPath $opbCase.BranchRepo -Branch 'ops-fail') -eq $opbFailTip)
    [void](Invoke-FixtureGit -RepoPath $opbCase.Remote -GitArgs @('config', '--unset', 'receive.maxInputSize'))

    # unknown/missing -Operation still exit 2 (not a PowerShell binding error)
    $opbUnknown = Invoke-Ops -Case $opbCase -Operation 'bogus'
    Test-Check 'ops unknown -Operation: exits 2 with ERROR and the operation-list hint' ($opbUnknown.ExitCode -eq 2 -and $opbUnknown.Output -match '(?m)^ERROR: ' -and $opbUnknown.Output -match "unknown -Operation: 'bogus'" -and $opbUnknown.Output -match '  - Use -Operation list, create, merge, push or merge-remote') ('exit=' + $opbUnknown.ExitCode + ' output=' + (Get-ShortText $opbUnknown.Output))
    $opbMissingOp = Invoke-PwshFile -ScriptPath $script:BranchOpsPath -Arguments @('-BranchRepoPath', $opbCase.BranchRepo, '-RepoUrl', $opbCase.RemoteUrl)
    Test-Check "ops missing -Operation: exits 2 with ERROR unknown -Operation: ''" ($opbMissingOp.ExitCode -eq 2 -and $opbMissingOp.Output -match '(?m)^ERROR: ' -and $opbMissingOp.Output -match "unknown -Operation: ''") ('exit=' + $opbMissingOp.ExitCode + ' output=' + (Get-ShortText $opbMissingOp.Output))
    Test-OriginUnchanged -Label 'ops push on the shared fixture remote'
    Assert-MergeCleanup -Label 'ops push' -Case $opbCase

    # =======================================================================
    Test-Section 'v0.0029 BranchOps merge-remote: human output, JSON, exit codes 0/2/4'
    # =======================================================================
    $omrCase = New-WriteCase 'ops-merge-remote'
    $omrBaseTip = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/2022'
    $omrCtargetTip = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/ctarget'
    $omrFftTip = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/fft'
    $omrFfsTip = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/ffs'
    $omrMtargetTip = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/mtarget'
    $omrJtargetTip = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/jtarget'
    $omrItargetTip = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/itarget'
    $omrAtargetTip = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/atarget'
    $omrDeltaTip = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/delta'
    $omrOtherBefore = Get-RefsTextExcept -RepoPath $omrCase.Remote -Exclude @('ctarget')

    $omrRun = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'ctarget', '-Merge', 'beta,gamma')
    $omrNewTip = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/ctarget'
    Test-Check 'ops merge-remote clean: exits 0 and updates the remote target' ($omrRun.ExitCode -eq 0 -and $omrNewTip -ne $omrCtargetTip -and $omrNewTip -ne '') ('exit=' + $omrRun.ExitCode + ' output=' + (Get-ShortText $omrRun.Output))
    Test-Check "ops merge-remote clean: per-source merged lines" ($omrRun.Output -match "source 'beta': merged" -and $omrRun.Output -match "source 'gamma': merged")
    Test-Check "ops merge-remote clean: summary and merged list" ($omrRun.Output -match "merged 2 source\(s\) into remote branch 'ctarget' \(0 already up to date\)" -and $omrRun.Output -match '  merged: beta gamma') (Get-ShortText $omrRun.Output)
    Test-Check "ops merge-remote clean: prints 'remote branch ... updated: old -> new' (12 chars)" ($omrRun.Output -match ("remote branch 'ctarget' updated: " + $omrCtargetTip.Substring(0, 12) + ' -> ' + $omrNewTip.Substring(0, 12))) (Get-ShortText $omrRun.Output)
    Test-Check "ops merge-remote clean: prints 'local branch 'ctarget' now at <12>' and the only-pushed line" ($omrRun.Output -match ("local branch 'ctarget' now at " + $omrNewTip.Substring(0, 12)) -and $omrRun.Output -match "only remote branch 'ctarget' was pushed \(nothing else was changed\)\.") (Get-ShortText $omrRun.Output)
    Test-Check 'ops merge-remote clean: no local-only note, no ERROR, no per-source already-up-to-date lines' (-not ($omrRun.Output -match 'local only:') -and -not ($omrRun.Output -match '(?m)^ERROR: ') -and -not ($omrRun.Output -match "source '.*': already up to date"))
    Test-Check 'ops merge-remote clean: local target created at the new remote tip with content from all sources' ((Get-BranchTip -RepoPath $omrCase.BranchRepo -Branch 'ctarget') -eq $omrNewTip -and (Get-BranchFile -RepoPath $omrCase.BranchRepo -Branch 'ctarget' -FilePath 'beta.txt') -eq 'beta content' -and (Get-BranchFile -RepoPath $omrCase.BranchRepo -Branch 'ctarget' -FilePath 'gamma.txt') -eq 'gamma content' -and (Get-BranchFile -RepoPath $omrCase.BranchRepo -Branch 'ctarget' -FilePath 'ctarget.txt') -eq 'ctarget content')
    Test-Check 'ops merge-remote clean: two merge commits; other remote refs unchanged' ((Get-MergeCommitCount -RepoPath $omrCase.BranchRepo -Ref 'refs/heads/ctarget') -eq 2 -and (Get-RefsTextExcept -RepoPath $omrCase.Remote -Exclude @('ctarget')) -eq $omrOtherBefore)
    Assert-MergeCleanup -Label 'ops merge-remote clean' -Case $omrCase

    $omrUp = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'ctarget', '-Merge', 'beta,gamma')
    Test-Check "ops merge-remote up-to-date: exits 0 with per-source 'already up to date' lines" ($omrUp.ExitCode -eq 0 -and $omrUp.Output -match "source 'beta': already up to date" -and $omrUp.Output -match "source 'gamma': already up to date") ('exit=' + $omrUp.ExitCode + ' output=' + (Get-ShortText $omrUp.Output))
    Test-Check "ops merge-remote up-to-date: summary '0 merged / 2 up to date' and list" ($omrUp.Output -match "merged 0 source\(s\) into remote branch 'ctarget' \(2 already up to date\)" -and $omrUp.Output -match '  already up to date: beta gamma') (Get-ShortText $omrUp.Output)
    Test-Check 'ops merge-remote up-to-date: prints already-up-to-date line, local line and only-pushed line' ($omrUp.Output -match ("remote branch 'ctarget' is already up to date at " + $omrNewTip.Substring(0, 12)) -and $omrUp.Output -match ("local branch 'ctarget' now at " + $omrNewTip.Substring(0, 12)) -and $omrUp.Output -match "only remote branch 'ctarget' was pushed") (Get-ShortText $omrUp.Output)
    Test-Check 'ops merge-remote up-to-date: remote and local unchanged, no new merge commit; other remote refs unchanged' ((Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/ctarget') -eq $omrNewTip -and (Get-BranchTip -RepoPath $omrCase.BranchRepo -Branch 'ctarget') -eq $omrNewTip -and (Get-MergeCommitCount -RepoPath $omrCase.BranchRepo -Ref 'refs/heads/ctarget') -eq 2 -and (Get-RefsTextExcept -RepoPath $omrCase.Remote -Exclude @('ctarget')) -eq $omrOtherBefore)
    Assert-MergeCleanup -Label 'ops merge-remote up-to-date' -Case $omrCase

    $omrFfRun = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'fft', '-Merge', 'ffs')
    Test-Check 'ops merge-remote fast-forward: exits 0; source merged; remote updated old base -> source tip; local now at source tip' ($omrFfRun.ExitCode -eq 0 -and $omrFfRun.Output -match "source 'ffs': merged" -and $omrFfRun.Output -match "merged 1 source\(s\) into remote branch 'fft' \(0 already up to date\)" -and $omrFfRun.Output -match ("remote branch 'fft' updated: " + $omrFftTip.Substring(0, 12) + ' -> ' + $omrFfsTip.Substring(0, 12)) -and $omrFfRun.Output -match ("local branch 'fft' now at " + $omrFfsTip.Substring(0, 12))) ('exit=' + $omrFfRun.ExitCode + ' output=' + (Get-ShortText $omrFfRun.Output))
    Test-Check 'ops merge-remote fast-forward: remote and local fft at the ffs tip, no merge commit' ((Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/fft') -eq $omrFfsTip -and (Get-BranchTip -RepoPath $omrCase.BranchRepo -Branch 'fft') -eq $omrFfsTip -and (Get-MergeCommitCount -RepoPath $omrCase.BranchRepo -Ref 'refs/heads/fft') -eq 0)
    Assert-MergeCleanup -Label 'ops merge-remote fast-forward' -Case $omrCase

    $omrOriginRun = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'origin/mtarget', '-Merge', 'origin/delta,beta')
    $omrMtargetNew = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/mtarget'
    Test-Check 'ops merge-remote origin/ prefixes: exits 0, strips target and sources, updates mtarget' ($omrOriginRun.ExitCode -eq 0 -and $omrOriginRun.Output -match "source 'delta': merged" -and $omrOriginRun.Output -match "source 'beta': merged" -and $omrOriginRun.Output -match "merged 2 source\(s\) into remote branch 'mtarget' \(0 already up to date\)" -and $omrOriginRun.Output -match ("remote branch 'mtarget' updated: " + $omrMtargetTip.Substring(0, 12) + ' -> ' + $omrMtargetNew.Substring(0, 12)) -and $omrOriginRun.Output -match "only remote branch 'mtarget' was pushed") ('exit=' + $omrOriginRun.ExitCode + ' output=' + (Get-ShortText $omrOriginRun.Output))
    Test-Check 'ops merge-remote origin/ prefixes: local mtarget at new tip with delta+beta content' ($omrMtargetNew -ne $omrMtargetTip -and (Get-BranchTip -RepoPath $omrCase.BranchRepo -Branch 'mtarget') -eq $omrMtargetNew -and (Get-BranchFile -RepoPath $omrCase.BranchRepo -Branch 'mtarget' -FilePath 'delta.txt') -eq 'delta content' -and (Get-BranchFile -RepoPath $omrCase.BranchRepo -Branch 'mtarget' -FilePath 'beta.txt') -eq 'beta content')
    Assert-MergeCleanup -Label 'ops merge-remote origin/' -Case $omrCase

    # refusals through the CLI
    $omrRefsBefore = Get-RefsText -RepoPath $omrCase.Remote
    $omrLocalsBefore = Get-LocalRefsText -RepoPath $omrCase.BranchRepo
    $omrSelf = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'ctarget', '-Merge', 'ctarget')
    Test-Check 'ops merge-remote self-source: exits 2 with ERROR and the into-itself message' ($omrSelf.ExitCode -eq 2 -and $omrSelf.Output -match '(?m)^ERROR: ' -and $omrSelf.Output -match "cannot merge remote branch 'ctarget' into itself") ('exit=' + $omrSelf.ExitCode + ' output=' + (Get-ShortText $omrSelf.Output))
    $omrMissingTarget = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'no-such-remote', '-Merge', 'beta')
    Test-Check 'ops merge-remote missing target: exits 4 with ERROR, the not-found message and the check-name hint' ($omrMissingTarget.ExitCode -eq 4 -and $omrMissingTarget.Output -match '(?m)^ERROR: ' -and $omrMissingTarget.Output -match "remote branch 'no-such-remote' was not found in" -and $omrMissingTarget.Output -match '  - Check the branch name') ('exit=' + $omrMissingTarget.ExitCode + ' output=' + (Get-ShortText $omrMissingTarget.Output))
    $omrMissingSource = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'ctarget', '-Merge', 'beta,no-such-source')
    Test-Check 'ops merge-remote missing source: exits 4 with ERROR and the not-found message' ($omrMissingSource.ExitCode -eq 4 -and $omrMissingSource.Output -match '(?m)^ERROR: ' -and $omrMissingSource.Output -match "remote branch 'no-such-source' was not found in") ('exit=' + $omrMissingSource.ExitCode + ' output=' + (Get-ShortText $omrMissingSource.Output))
    $omrNoSources = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'ctarget')
    Test-Check 'ops merge-remote without -Merge: exits 2 with ERROR and the Pass -Merge hint' ($omrNoSources.ExitCode -eq 2 -and $omrNoSources.Output -match '(?m)^ERROR: ' -and $omrNoSources.Output -match 'no source branch was given to merge' -and $omrNoSources.Output -match '  - Pass -Merge') ('exit=' + $omrNoSources.ExitCode + ' output=' + (Get-ShortText $omrNoSources.Output))
    $omrNoTarget = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Merge', 'beta')
    Test-Check 'ops merge-remote without -Target: exits 2 with ERROR and the Pass -Target hint' ($omrNoTarget.ExitCode -eq 2 -and $omrNoTarget.Output -match '(?m)^ERROR: ' -and $omrNoTarget.Output -match 'no target remote branch was given' -and $omrNoTarget.Output -match '  - Pass -Target') ('exit=' + $omrNoTarget.ExitCode + ' output=' + (Get-ShortText $omrNoTarget.Output))
    Test-Check 'ops merge-remote refusals: remote and local refs unchanged' ((Get-RefsText -RepoPath $omrCase.Remote) -eq $omrRefsBefore -and (Get-LocalRefsText -RepoPath $omrCase.BranchRepo) -eq $omrLocalsBefore)

    # conflict through the CLI: local target exists (equals remote tip) -> restored, remote unchanged.
    $omrConflict = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'ctarget', '-Merge', 'rc_a,rc_b')
    Test-Check 'ops merge-remote conflict: exits 4 with ERROR and the remote-branch/NOTHING-was-pushed message' ($omrConflict.ExitCode -eq 4 -and $omrConflict.Output -match '(?m)^ERROR: ' -and $omrConflict.Output -match "auto-merge failed for source 'rc_b' into remote branch 'ctarget' \(conflict or merge error\); NOTHING was pushed") ('exit=' + $omrConflict.ExitCode + ' output=' + (Get-ShortText $omrConflict.Output))
    Test-Check "ops merge-remote conflict: prints git-said and 'remote branch ... NOT changed ... local branch restored to <12>' hints" ($omrConflict.Output -match '  - git said:' -and $omrConflict.Output -match ("The remote branch 'ctarget' was NOT changed \(nothing was pushed\); local branch 'ctarget' was restored to " + $omrNewTip.Substring(0, 12) + '\.')) (Get-ShortText $omrConflict.Output)
    Test-Check 'ops merge-remote conflict: no success lines and remote/local target unchanged' (-not ($omrConflict.Output -match 'remote branch .* updated:') -and -not ($omrConflict.Output -match 'only remote branch') -and (Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/ctarget') -eq $omrNewTip -and (Get-BranchTip -RepoPath $omrCase.BranchRepo -Branch 'ctarget') -eq $omrNewTip -and (Get-RefsText -RepoPath $omrCase.Remote) -eq $omrRefsBefore -and (Get-LocalRefsText -RepoPath $omrCase.BranchRepo) -eq $omrLocalsBefore)
    Assert-MergeCleanup -Label 'ops merge-remote conflict' -Case $omrCase

    # local target ahead of the remote -> exit 2 refusal with push-first hints.
    Add-LocalBranchFromRemote -BranchRepo $omrCase.BranchRepo -Branch 'atarget' -RemoteBranch 'atarget'
    Add-LocalCommit -BranchRepo $omrCase.BranchRepo -Branch 'atarget' -FilePath 'local-atarget.txt' -Content 'local atarget content' -Message 'atarget local commit'
    $omrAtargetLocalTip = Get-BranchTip -RepoPath $omrCase.BranchRepo -Branch 'atarget'
    $omrAheadRun = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'atarget', '-Merge', 'beta')
    Test-Check 'ops merge-remote local ahead: exits 2 with ERROR and the ahead/diverged message' ($omrAheadRun.ExitCode -eq 2 -and $omrAheadRun.Output -match '(?m)^ERROR: ' -and $omrAheadRun.Output -match "local branch 'atarget' has commits that are not on the remote branch 'atarget' \(or has diverged\); nothing was changed") ('exit=' + $omrAheadRun.ExitCode + ' output=' + (Get-ShortText $omrAheadRun.Output))
    Test-Check 'ops merge-remote local ahead: prints the upload-first and never-force-push hints; local/remote unchanged' ($omrAheadRun.Output -match "  - Upload it first \(BranchOps\.ps1 -Operation push -Name 'atarget'\), or move/delete the local branch\." -and $omrAheadRun.Output -match '  - The remote merge uses the remote branch as its base; it never force-pushes\.' -and (Get-BranchTip -RepoPath $omrCase.BranchRepo -Branch 'atarget') -eq $omrAtargetLocalTip -and (Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/atarget') -eq $omrAtargetTip)
    Assert-MergeCleanup -Label 'ops merge-remote local ahead' -Case $omrCase

    # merge-remote -Json
    $omrOtherBeforeJson = Get-RefsTextExcept -RepoPath $omrCase.Remote -Exclude @('jtarget')
    $omrJsonRun = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'jtarget', '-Merge', 'beta,gamma') -Json
    $omrJsonParsed = ConvertFrom-JsonText -Text $omrJsonRun.Output
    $omrJtargetNew = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/jtarget'
    Test-Check 'ops merge-remote -Json: exits 0 with parseable JSON only' ($omrJsonRun.ExitCode -eq 0 -and $omrJsonParsed.Ok -and -not ($omrJsonRun.Output -match 'merged 2 source') -and -not ($omrJsonRun.Output -match 'only remote branch')) ('exit=' + $omrJsonRun.ExitCode + ' error=' + $omrJsonParsed.Error + ' output=' + (Get-ShortText $omrJsonRun.Output))
    if ($omrJsonParsed.Ok) {
        $mj = $omrJsonParsed.Value
        Test-Check 'ops merge-remote -Json: operation merge_remote, target and remote_url fields' ([string]$mj.operation -eq 'merge_remote' -and [string]$mj.target -eq 'jtarget' -and [string]$mj.remote_url -eq $omrCase.RemoteUrl) ('operation=' + [string]$mj.operation + ' target=' + [string]$mj.target)
        Test-Check 'ops merge-remote -Json: old/new remote tips, old local empty, local tip and local_name' ([string]$mj.old_remote_tip -eq $omrJtargetTip -and [string]$mj.new_remote_tip -eq $omrJtargetNew -and [string]$mj.new_remote_tip -ne [string]$mj.old_remote_tip -and [string]$mj.old_local_tip -eq '' -and [string]$mj.local_tip -eq $omrJtargetNew -and [string]$mj.local_name -eq 'jtarget' -and [bool]$mj.created_local -eq $true) ('oldRemote=' + [string]$mj.old_remote_tip + ' newRemote=' + [string]$mj.new_remote_tip + ' oldLocal=' + [string]$mj.old_local_tip + ' created=' + [string]$mj.created_local)
        Test-Check 'ops merge-remote -Json: merged/up_to_date arrays' (((@($mj.merged) -join '|') -eq 'beta|gamma') -and @($mj.up_to_date).Count -eq 0) ('merged=' + (@($mj.merged) -join ',') + ' uptodate=' + (@($mj.up_to_date) -join ','))
    } else {
        Test-Check 'ops merge-remote -Json: operation merge_remote, target and remote_url fields' $false $omrJsonParsed.Error
        Test-Check 'ops merge-remote -Json: old/new remote tips, old local empty, local tip and local_name' $false $omrJsonParsed.Error
        Test-Check 'ops merge-remote -Json: merged/up_to_date arrays' $false $omrJsonParsed.Error
    }
    Test-Check 'ops merge-remote -Json: remote and local jtarget at the new tip; other remote refs unchanged' ($omrJtargetNew -ne $omrJtargetTip -and (Get-BranchTip -RepoPath $omrCase.BranchRepo -Branch 'jtarget') -eq $omrJtargetNew -and (Get-RefsTextExcept -RepoPath $omrCase.Remote -Exclude @('jtarget')) -eq $omrOtherBeforeJson)
    Assert-MergeCleanup -Label 'ops merge-remote JSON' -Case $omrCase

    # missing identity through the CLI: local target created then removed, remote unchanged.
    $omrLocalsBeforeIdent = Get-LocalRefsText -RepoPath $omrCase.BranchRepo
    Clear-TestIdentity
    try {
        $omrIdentRun = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'itarget', '-Merge', 'beta')
    } finally {
        Set-TestIdentity
    }
    Test-Check 'ops merge-remote without git identity: exits 4 with ERROR and the clear identity message' ($omrIdentRun.ExitCode -eq 4 -and $omrIdentRun.Output -match '(?m)^ERROR: ' -and $omrIdentRun.Output -match 'git author identity is not configured') ('exit=' + $omrIdentRun.ExitCode + ' output=' + (Get-ShortText $omrIdentRun.Output))
    Test-Check 'ops merge-remote without git identity: prints the configure-user.name hint' ($omrIdentRun.Output -match '  - Set them once with: git config --global user\.name')
    Test-Check 'ops merge-remote without git identity: local itarget removed, remote itarget and local refs unchanged' ((Get-RefCommit -RepoPath $omrCase.BranchRepo -Ref 'refs/heads/itarget') -eq '' -and (Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/itarget') -eq $omrItargetTip -and (Get-LocalRefsText -RepoPath $omrCase.BranchRepo) -eq $omrLocalsBeforeIdent)
    Assert-MergeCleanup -Label 'ops merge-remote identity' -Case $omrCase

    # worktree guard through the CLI; works after removal.
    Add-LocalBranchFromRemote -BranchRepo $omrCase.BranchRepo -Branch 'delta' -RemoteBranch 'delta'
    $omrWtUserPath = Join-Path $omrCase.Dir 'user-worktree'
    [void](Invoke-FixtureGit -RepoPath $omrCase.BranchRepo -GitArgs @('worktree', 'add', '--quiet', $omrWtUserPath, 'delta'))
    $omrWtGuard = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'delta', '-Merge', 'gamma')
    Test-Check 'ops merge-remote worktree guard: exits 2 with ERROR, the checked-out message and worktree path' ($omrWtGuard.ExitCode -eq 2 -and $omrWtGuard.Output -match '(?m)^ERROR: ' -and $omrWtGuard.Output -match "local branch 'delta' is checked out in another worktree" -and $omrWtGuard.Output -match [regex]::Escape($omrWtUserPath)) ('exit=' + $omrWtGuard.ExitCode + ' output=' + (Get-ShortText $omrWtGuard.Output))
    Test-Check 'ops merge-remote worktree guard: prints the Nothing-was-changed hint; remote delta and worktree unchanged' ($omrWtGuard.Output -match '  - Nothing was changed\.' -and (Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/delta') -eq $omrDeltaTip -and (Get-GitText -RepoPath $omrWtUserPath -GitArgs @('symbolic-ref', '--short', 'HEAD')) -eq 'delta' -and @(Get-WorktreePaths -RepoPath $omrCase.BranchRepo).Count -eq 2)
    [void](Invoke-FixtureGit -RepoPath $omrCase.BranchRepo -GitArgs @('worktree', 'remove', '--force', $omrWtUserPath))
    $omrDeltaOtherBefore = Get-RefsTextExcept -RepoPath $omrCase.Remote -Exclude @('delta')
    $omrWtAfter = Invoke-Ops -Case $omrCase -Operation 'merge-remote' -Extra @('-Target', 'delta', '-Merge', 'gamma')
    $omrDeltaNew = Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/delta'
    Test-Check 'ops merge-remote worktree guard: merge succeeds after removal; remote and local delta updated' ($omrWtAfter.ExitCode -eq 0 -and $omrDeltaNew -ne $omrDeltaTip -and (Get-RefCommit -RepoPath $omrCase.Remote -Ref 'refs/heads/delta') -eq $omrDeltaNew -and (Get-BranchTip -RepoPath $omrCase.BranchRepo -Branch 'delta') -eq $omrDeltaNew -and (Get-BranchFile -RepoPath $omrCase.BranchRepo -Branch 'delta' -FilePath 'gamma.txt') -eq 'gamma content' -and (Get-BranchFile -RepoPath $omrCase.BranchRepo -Branch 'delta' -FilePath 'delta.txt') -eq 'delta content') ('exit=' + $omrWtAfter.ExitCode + ' output=' + (Get-ShortText $omrWtAfter.Output))
    Test-Check 'ops merge-remote worktree guard: other remote refs unchanged' ((Get-RefsTextExcept -RepoPath $omrCase.Remote -Exclude @('delta')) -eq $omrDeltaOtherBefore)
    Assert-MergeCleanup -Label 'ops merge-remote worktree guard' -Case $omrCase
    Test-OriginUnchanged -Label 'ops merge-remote on the shared fixture remote'

    # =======================================================================
    Test-Section 'v0.0029 BranchOps create -Push: create + upload, JSON, local kept on push failure, remote collision'
    # =======================================================================
    $ocpCase = New-WriteCase 'ops-create-push'
    $ocpBaseTip = Get-RefCommit -RepoPath $ocpCase.Remote -Ref 'refs/heads/2022'
    $ocpOtherBefore = Get-RefsTextExcept -RepoPath $ocpCase.Remote -Exclude @('new-remote')
    $ocpRun = Invoke-Ops -Case $ocpCase -Operation 'create' -Extra @('-Name', 'new-remote', '-Base', '2022', '-Merge', 'beta', '-Push')
    $ocpLocalTip = Get-BranchTip -RepoPath $ocpCase.BranchRepo -Branch 'new-remote'
    $ocpRemoteTip = Get-RefCommit -RepoPath $ocpCase.Remote -Ref 'refs/heads/new-remote'
    Test-Check 'ops create -Push: exits 0, creates the local branch and the remote branch at the same tip' ($ocpRun.ExitCode -eq 0 -and $ocpLocalTip -ne '' -and $ocpRemoteTip -eq $ocpLocalTip -and $ocpLocalTip -ne $ocpBaseTip) ('exit=' + $ocpRun.ExitCode + ' local=' + $ocpLocalTip + ' remote=' + $ocpRemoteTip + ' output=' + (Get-ShortText $ocpRun.Output))
    Test-Check "ops create -Push: prints the create lines (created local branch, source merged, summary) and suppresses the local-only line" ($ocpRun.Output -match "created local branch 'new-remote' at [0-9a-f]{12} \(base: remote 2022 @ [0-9a-f]{8}\)" -and $ocpRun.Output -match "source 'beta': merged" -and $ocpRun.Output -match "merged 1 source\(s\) into new branch 'new-remote' \(0 already up to date\)" -and -not ($ocpRun.Output -match 'local only:')) (Get-ShortText $ocpRun.Output)
    Test-Check "ops create -Push: prints 'created remote branch new-remote at <12> (pushed local branch new-remote)'" ($ocpRun.Output -match ("created remote branch 'new-remote' at " + $ocpLocalTip.Substring(0, 12) + " \(pushed local branch 'new-remote'\)")) (Get-ShortText $ocpRun.Output)
    Test-Check 'ops create -Push: create output is printed before the push output' ($ocpRun.Output.IndexOf("created local branch 'new-remote'") -ge 0 -and $ocpRun.Output.IndexOf("created remote branch 'new-remote'") -gt $ocpRun.Output.IndexOf("created local branch 'new-remote'"))
    Test-Check 'ops create -Push: remote content includes the merged source and base' ((Get-RefFile -RepoPath $ocpCase.Remote -Ref 'refs/heads/new-remote' -FilePath 'beta.txt') -eq 'beta content' -and (Get-RefFile -RepoPath $ocpCase.Remote -Ref 'refs/heads/new-remote' -FilePath 'base.txt') -eq 'base content')
    Test-Check 'ops create -Push: only the new remote branch was added; other remote refs unchanged' ((Get-RefsTextExcept -RepoPath $ocpCase.Remote -Exclude @('new-remote')) -eq $ocpOtherBefore)
    Test-NoUpstream -Label 'ops create -Push new-remote' -RepoPath $ocpCase.BranchRepo -Branch 'new-remote'
    Assert-MergeCleanup -Label 'ops create -Push' -Case $ocpCase

    # create -Push without merges: local branch at the base tip, remote created at the same tip.
    $ocpOtherBefore2 = Get-RefsTextExcept -RepoPath $ocpCase.Remote -Exclude @('new-remote', 'push-only')
    $ocpPushOnlyRun = Invoke-Ops -Case $ocpCase -Operation 'create' -Extra @('-Name', 'push-only', '-Base', '2022', '-Push')
    Test-Check 'ops create -Push without merges: exits 0; local and remote at the base tip' ($ocpPushOnlyRun.ExitCode -eq 0 -and (Get-BranchTip -RepoPath $ocpCase.BranchRepo -Branch 'push-only') -eq $ocpBaseTip -and (Get-RefCommit -RepoPath $ocpCase.Remote -Ref 'refs/heads/push-only') -eq $ocpBaseTip) ('exit=' + $ocpPushOnlyRun.ExitCode + ' output=' + (Get-ShortText $ocpPushOnlyRun.Output))
    Test-Check 'ops create -Push without merges: prints the create line then the created-remote line, with no local-only line' ($ocpPushOnlyRun.Output -match "created local branch 'push-only' at " -and -not ($ocpPushOnlyRun.Output -match 'local only:') -and $ocpPushOnlyRun.Output -match "created remote branch 'push-only' at " -and $ocpPushOnlyRun.Output.IndexOf("created remote branch 'push-only'") -gt $ocpPushOnlyRun.Output.IndexOf("created local branch 'push-only'"))
    Test-Check 'ops create -Push without merges: remote content is the base; other refs unchanged' ((Get-RefFile -RepoPath $ocpCase.Remote -Ref 'refs/heads/push-only' -FilePath 'base.txt') -eq 'base content' -and (Get-RefsTextExcept -RepoPath $ocpCase.Remote -Exclude @('new-remote', 'push-only')) -eq $ocpOtherBefore2)
    Assert-MergeCleanup -Label 'ops create -Push without merges' -Case $ocpCase

    # create -Push -Json: create payload plus a combined push object.
    $ocpOtherBeforeJson = Get-RefsTextExcept -RepoPath $ocpCase.Remote -Exclude @('new-remote', 'push-only', 'json-remote')
    $ocpJsonRun = Invoke-Ops -Case $ocpCase -Operation 'create' -Extra @('-Name', 'json-remote', '-Base', '2022', '-Merge', 'beta', '-Push') -Json
    $ocpJsonParsed = ConvertFrom-JsonText -Text $ocpJsonRun.Output
    $ocpJsonLocalTip = Get-BranchTip -RepoPath $ocpCase.BranchRepo -Branch 'json-remote'
    $ocpJsonRemoteTip = Get-RefCommit -RepoPath $ocpCase.Remote -Ref 'refs/heads/json-remote'
    Test-Check 'ops create -Push -Json: exits 0 with parseable JSON only' ($ocpJsonRun.ExitCode -eq 0 -and $ocpJsonParsed.Ok -and -not ($ocpJsonRun.Output -match 'created local branch') -and -not ($ocpJsonRun.Output -match 'created remote branch')) ('exit=' + $ocpJsonRun.ExitCode + ' error=' + $ocpJsonParsed.Error + ' output=' + (Get-ShortText $ocpJsonRun.Output))
    if ($ocpJsonParsed.Ok) {
        $cj = $ocpJsonParsed.Value
        Test-Check 'ops create -Push -Json: create fields still present (operation/name/base/base_kind/tip/merged)' ([string]$cj.operation -eq 'create' -and [string]$cj.name -eq 'json-remote' -and [string]$cj.base -eq '2022' -and [string]$cj.base_kind -eq 'remote' -and [string]$cj.base_commit -eq $ocpBaseTip -and [string]$cj.tip -eq $ocpJsonLocalTip -and (@($cj.merged) -join '|') -eq 'beta') ('operation=' + [string]$cj.operation + ' tip=' + [string]$cj.tip + ' merged=' + (@($cj.merged) -join ','))
        Test-Check 'ops create -Push -Json: combined push object (name/remote_name/remote_url/created/up_to_date/old/new)' ([string]$cj.push.name -eq 'json-remote' -and [string]$cj.push.remote_name -eq 'json-remote' -and [string]$cj.push.remote_url -eq $ocpCase.RemoteUrl -and [bool]$cj.push.created -eq $true -and [bool]$cj.push.up_to_date -eq $false -and [string]$cj.push.old_remote_tip -eq '' -and [string]$cj.push.new_tip -eq $ocpJsonLocalTip) ('push.name=' + [string]$cj.push.name + ' created=' + [string]$cj.push.created + ' new=' + [string]$cj.push.new_tip)
    } else {
        Test-Check 'ops create -Push -Json: create fields still present (operation/name/base/base_kind/tip/merged)' $false $ocpJsonParsed.Error
        Test-Check 'ops create -Push -Json: combined push object (name/remote_name/remote_url/created/up_to_date/old/new)' $false $ocpJsonParsed.Error
    }
    Test-Check 'ops create -Push -Json: remote branch exists at the local tip; other remote refs unchanged' ($ocpJsonRemoteTip -eq $ocpJsonLocalTip -and $ocpJsonLocalTip -ne '' -and (Get-RefsTextExcept -RepoPath $ocpCase.Remote -Exclude @('new-remote', 'push-only', 'json-remote')) -eq $ocpOtherBeforeJson)
    Assert-MergeCleanup -Label 'ops create -Push JSON' -Case $ocpCase

    # remote-name collision still refuses before anything is created or pushed.
    $ocpRefsBeforeCollision = Get-RefsText -RepoPath $ocpCase.Remote
    $ocpCollision = Invoke-Ops -Case $ocpCase -Operation 'create' -Extra @('-Name', 'beta', '-Base', '2022', '-Push')
    Test-Check 'ops create -Push remote collision: exits 2 with ERROR and the remote-already-exists message' ($ocpCollision.ExitCode -eq 2 -and $ocpCollision.Output -match '(?m)^ERROR: ' -and $ocpCollision.Output -match "a remote branch named 'beta' already exists") ('exit=' + $ocpCollision.ExitCode + ' output=' + (Get-ShortText $ocpCollision.Output))
    Test-Check 'ops create -Push remote collision: hint suggests another name; no local beta; remote refs unchanged' ($ocpCollision.Output -match '  - Choose another local name' -and (Get-RefCommit -RepoPath $ocpCase.BranchRepo -Ref 'refs/heads/beta') -eq '' -and (Get-RefsText -RepoPath $ocpCase.Remote) -eq $ocpRefsBeforeCollision)

    # push failure: local branch is kept, remote branch is not created, exit 4 with the created-locally message.
    [void](Invoke-FixtureGit -RepoPath $ocpCase.Remote -GitArgs @('config', 'receive.maxInputSize', '1'))
    $ocpRefsBeforeFail = Get-RefsText -RepoPath $ocpCase.Remote
    $ocpFailRun = Invoke-Ops -Case $ocpCase -Operation 'create' -Extra @('-Name', 'push-fail-local', '-Base', '2022', '-Merge', 'beta', '-Push')
    $ocpFailLocalTip = Get-BranchTip -RepoPath $ocpCase.BranchRepo -Branch 'push-fail-local'
    Test-Check 'ops create -Push push failure: exits 4 and prints the created-locally ERROR line' ($ocpFailRun.ExitCode -eq 4 -and $ocpFailRun.Output -match "(?m)^ERROR: local branch 'push-fail-local' was created locally, but the push failed; the remote branch was not created/changed") ('exit=' + $ocpFailRun.ExitCode + ' output=' + (Get-ShortText $ocpFailRun.Output))
    Test-Check 'ops create -Push push failure: the local create output was printed first (created local branch, source merged, no local-only line)' ($ocpFailRun.Output -match "created local branch 'push-fail-local' at [0-9a-f]{12} \(base: remote 2022 @ [0-9a-f]{8}\)" -and $ocpFailRun.Output -match "source 'beta': merged" -and -not ($ocpFailRun.Output -match 'local only:') -and $ocpFailRun.Output.IndexOf("created local branch 'push-fail-local'") -lt $ocpFailRun.Output.IndexOf('ERROR: local branch'))
    Test-Check 'ops create -Push push failure: prints the push-failed hint, git-said output and credentials hint' ($ocpFailRun.Output -match "  - pushing local branch 'push-fail-local' failed; the remote branch was not changed" -and $ocpFailRun.Output -match '  - git said:' -and $ocpFailRun.Output -match 'Check write access/credentials')
    Test-Check 'ops create -Push push failure: local branch is kept with its merged content' ($ocpFailLocalTip -ne '' -and $ocpFailLocalTip -ne $ocpBaseTip -and (Get-BranchFile -RepoPath $ocpCase.BranchRepo -Branch 'push-fail-local' -FilePath 'beta.txt') -eq 'beta content' -and (Get-BranchFile -RepoPath $ocpCase.BranchRepo -Branch 'push-fail-local' -FilePath 'base.txt') -eq 'base content')
    Test-Check 'ops create -Push push failure: remote branch not created, all remote refs unchanged, no created-remote line' ((Get-RefCommit -RepoPath $ocpCase.Remote -Ref 'refs/heads/push-fail-local') -eq '' -and (Get-RefsText -RepoPath $ocpCase.Remote) -eq $ocpRefsBeforeFail -and -not ($ocpFailRun.Output -match 'created remote branch'))
    Assert-MergeCleanup -Label 'ops create -Push push failure' -Case $ocpCase

    # create -Push -Json on push failure: ERROR (no JSON), local kept, remote unchanged.
    $ocpFailJsonRun = Invoke-Ops -Case $ocpCase -Operation 'create' -Extra @('-Name', 'json-push-fail', '-Base', '2022', '-Push') -Json
    Test-Check 'ops create -Push -Json push failure: exits 4 with ERROR, no JSON, local kept, remote unchanged' ($ocpFailJsonRun.ExitCode -eq 4 -and $ocpFailJsonRun.Output -match "(?m)^ERROR: local branch 'json-push-fail' was created locally, but the push failed; the remote branch was not created/changed" -and -not ($ocpFailJsonRun.Output -match '(?m)^\{') -and (Get-BranchTip -RepoPath $ocpCase.BranchRepo -Branch 'json-push-fail') -ne '' -and (Get-RefCommit -RepoPath $ocpCase.Remote -Ref 'refs/heads/json-push-fail') -eq '' -and (Get-RefsText -RepoPath $ocpCase.Remote) -eq $ocpRefsBeforeFail) ('exit=' + $ocpFailJsonRun.ExitCode + ' output=' + (Get-ShortText $ocpFailJsonRun.Output))
    [void](Invoke-FixtureGit -RepoPath $ocpCase.Remote -GitArgs @('config', '--unset', 'receive.maxInputSize'))

    # without -Push the create is local-only and never writes to the remote (unchanged v0.0028 behaviour).
    $ocpRefsBeforeNoPush = Get-RefsText -RepoPath $ocpCase.Remote
    $ocpNoPushRun = Invoke-Ops -Case $ocpCase -Operation 'create' -Extra @('-Name', 'no-push', '-Base', '2022')
    Test-Check 'ops create without -Push: exits 0, local-only output, no remote branch and no remote writes' ($ocpNoPushRun.ExitCode -eq 0 -and $ocpNoPushRun.Output -match "created local branch 'no-push' at " -and $ocpNoPushRun.Output -match 'local only: nothing was pushed\.' -and -not ($ocpNoPushRun.Output -match 'created remote branch') -and -not ($ocpNoPushRun.Output -match 'pushed local branch') -and (Get-RefCommit -RepoPath $ocpCase.Remote -Ref 'refs/heads/no-push') -eq '' -and (Get-RefsText -RepoPath $ocpCase.Remote) -eq $ocpRefsBeforeNoPush -and (Get-BranchTip -RepoPath $ocpCase.BranchRepo -Branch 'no-push') -eq $ocpBaseTip) ('exit=' + $ocpNoPushRun.ExitCode + ' output=' + (Get-ShortText $ocpNoPushRun.Output))
    Test-OriginUnchanged -Label 'ops create -Push on the shared fixture remote'

    # =======================================================================
    Test-Section 'v0.0029 Remote writes: lock busy -> exit 75 (library + BranchOps), then works after release'
    # =======================================================================
    $rlCase = New-WriteCase 'remote-lock'
    $rlBaseTip = Get-RefCommit -RepoPath $rlCase.Remote -Ref 'refs/heads/2022'
    $rlCtargetTip = Get-RefCommit -RepoPath $rlCase.Remote -Ref 'refs/heads/ctarget'
    [void](Invoke-LibCreate -Case $rlCase -Name 'seed' -From '2022')
    Add-LocalBranchAt -BranchRepo $rlCase.BranchRepo -Branch 'lock-push' -Ref $rlBaseTip
    Add-LocalCommit -BranchRepo $rlCase.BranchRepo -Branch 'lock-push' -FilePath 'lock-push.txt' -Content 'lock push content' -Message 'lock push commit'
    $rlPushTip = Get-BranchTip -RepoPath $rlCase.BranchRepo -Branch 'lock-push'
    $rlRefsBefore = Get-RefsText -RepoPath $rlCase.Remote
    $rlLocalsBefore = Get-LocalRefsText -RepoPath $rlCase.BranchRepo
    $rlHeld = Open-HeldLock -BranchRepoPath $rlCase.BranchRepo
    try {
        $rlPushLocked = Invoke-Catch { Push-LocalBranch -GitExe $script:GitExe -BranchRepoPath $rlCase.BranchRepo -RepoUrl $rlCase.RemoteUrl -Name 'lock-push' }
        Test-Check 'lock busy: Push-LocalBranch throws ExitCode 75 with the lock message/hint' ($rlPushLocked.Threw -and $rlPushLocked.ExitCode -eq 75 -and $rlPushLocked.Message -match 'another local branch operation is running' -and (Get-ThrownHintText $rlPushLocked) -match 'Wait for it to finish') (Get-ThrowDetail $rlPushLocked)
        Test-Check 'lock busy: Push-LocalBranch leaves remote and local refs unchanged' ((Get-RefsText -RepoPath $rlCase.Remote) -eq $rlRefsBefore -and (Get-LocalRefsText -RepoPath $rlCase.BranchRepo) -eq $rlLocalsBefore)
        $rlMergeLocked = Invoke-Catch { Merge-RemoteBranches -GitExe $script:GitExe -BranchRepoPath $rlCase.BranchRepo -RepoUrl $rlCase.RemoteUrl -Target 'ctarget' -Sources @('beta') }
        Test-Check 'lock busy: Merge-RemoteBranches throws ExitCode 75 with the lock message/hint' ($rlMergeLocked.Threw -and $rlMergeLocked.ExitCode -eq 75 -and $rlMergeLocked.Message -match 'another local branch operation is running' -and (Get-ThrownHintText $rlMergeLocked) -match 'Wait for it to finish') (Get-ThrowDetail $rlMergeLocked)
        Test-Check 'lock busy: Merge-RemoteBranches leaves remote/local refs and target unchanged' ((Get-RefsText -RepoPath $rlCase.Remote) -eq $rlRefsBefore -and (Get-LocalRefsText -RepoPath $rlCase.BranchRepo) -eq $rlLocalsBefore -and (Get-RefCommit -RepoPath $rlCase.Remote -Ref 'refs/heads/ctarget') -eq $rlCtargetTip)
        $rlOpsPushLocked = Invoke-Ops -Case $rlCase -Operation 'push' -Extra @('-Name', 'lock-push')
        Test-Check 'lock busy: BranchOps push exits 75 with ERROR and the wait hint' ($rlOpsPushLocked.ExitCode -eq 75 -and $rlOpsPushLocked.Output -match '(?m)^ERROR: ' -and $rlOpsPushLocked.Output -match 'another local branch operation is running' -and $rlOpsPushLocked.Output -match '  - Wait for it to finish') ('exit=' + $rlOpsPushLocked.ExitCode + ' output=' + (Get-ShortText $rlOpsPushLocked.Output))
        $rlOpsMergeLocked = Invoke-Ops -Case $rlCase -Operation 'merge-remote' -Extra @('-Target', 'ctarget', '-Merge', 'beta')
        Test-Check 'lock busy: BranchOps merge-remote exits 75 with ERROR and the wait hint' ($rlOpsMergeLocked.ExitCode -eq 75 -and $rlOpsMergeLocked.Output -match '(?m)^ERROR: ' -and $rlOpsMergeLocked.Output -match 'another local branch operation is running' -and $rlOpsMergeLocked.Output -match '  - Wait for it to finish') ('exit=' + $rlOpsMergeLocked.ExitCode + ' output=' + (Get-ShortText $rlOpsMergeLocked.Output))
        $rlOpsCreateLocked = Invoke-Ops -Case $rlCase -Operation 'create' -Extra @('-Name', 'lock-create', '-Base', '2022', '-Push')
        Test-Check 'lock busy: BranchOps create -Push exits 75 with ERROR and creates nothing locally or remotely' ($rlOpsCreateLocked.ExitCode -eq 75 -and $rlOpsCreateLocked.Output -match '(?m)^ERROR: ' -and $rlOpsCreateLocked.Output -match 'another local branch operation is running' -and (Get-RefCommit -RepoPath $rlCase.BranchRepo -Ref 'refs/heads/lock-create') -eq '' -and (Get-RefCommit -RepoPath $rlCase.Remote -Ref 'refs/heads/lock-create') -eq '' -and (Get-RefsText -RepoPath $rlCase.Remote) -eq $rlRefsBefore -and (Get-LocalRefsText -RepoPath $rlCase.BranchRepo) -eq $rlLocalsBefore) ('exit=' + $rlOpsCreateLocked.ExitCode + ' output=' + (Get-ShortText $rlOpsCreateLocked.Output))
    } finally {
        $rlHeld.Dispose()
    }
    $rlAfterPush = Invoke-Ops -Case $rlCase -Operation 'push' -Extra @('-Name', 'lock-push')
    Test-Check 'lock released: BranchOps push succeeds and creates the remote branch at the local tip' ($rlAfterPush.ExitCode -eq 0 -and (Get-RefCommit -RepoPath $rlCase.Remote -Ref 'refs/heads/lock-push') -eq $rlPushTip) ('exit=' + $rlAfterPush.ExitCode + ' output=' + (Get-ShortText $rlAfterPush.Output))
    $rlAfterMerge = Invoke-Ops -Case $rlCase -Operation 'merge-remote' -Extra @('-Target', 'ctarget', '-Merge', 'beta')
    $rlCtargetNew = Get-RefCommit -RepoPath $rlCase.Remote -Ref 'refs/heads/ctarget'
    Test-Check 'lock released: BranchOps merge-remote succeeds and updates remote + local ctarget' ($rlAfterMerge.ExitCode -eq 0 -and $rlCtargetNew -ne $rlCtargetTip -and (Get-BranchTip -RepoPath $rlCase.BranchRepo -Branch 'ctarget') -eq $rlCtargetNew) ('exit=' + $rlAfterMerge.ExitCode + ' output=' + (Get-ShortText $rlAfterMerge.Output))
    Assert-MergeCleanup -Label 'remote lock' -Case $rlCase
    Test-OriginUnchanged -Label 'remote lock on the shared fixture remote'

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
