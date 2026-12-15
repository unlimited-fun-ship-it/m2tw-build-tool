# Branches.ps1 - local branch repository helpers for the Windows build manager (v0.0028).
#
# Model (same as the Linux launcher's v0.0027 local branches):
#   * a tool-managed BARE git repository at BranchRepoPath holds LOCAL branches
#     under refs/heads/<name>;
#   * remote branches are fetched on demand into refs/remotes/origin/<name>;
#   * nothing here ever pushes to a remote;
#   * --create / merge are local-only; auto-merge only, atomic: a conflict or
#     any other failure leaves the target unchanged (or removes a newly
#     created branch), never a partial merge;
#   * a target that is checked out in another worktree is refused (the tool
#     never moves a branch out from under a user's worktree).
#
# This module has no WinForms dependency and works on Windows PowerShell 5.1
# and PowerShell 7 (it is also exercised on Linux PowerShell 7 by
# windows/tests/branch-tests.ps1).  Errors are thrown as System.Exception with
# Data['ExitCode'] (2 usage/validation, 4 fetch/merge, 75 busy) and optional
# Data['Hints'] (string[]) so BranchOps.ps1 / the manager can report them.

# v0.0030: optional per-branch description file, read from the branch tip.
$script:BranchDescriptionFilePath = '.github/branch-description.md'

function New-BranchException {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [int]$Code = 4,
        [string[]]$Hints = @()
    )
    $exception = New-Object System.Exception($Message)
    $exception.Data['ExitCode'] = [int]$Code
    $exception.Data['Hints'] = @($Hints)
    return $exception
}

function Test-BranchNameValid {
    <#
    .SYNOPSIS
      Branch-name rule used for local branch creation/merging: the same rule as
      the Linux launcher (git check-ref-format --branch semantics): non-empty,
      at most 100 characters, [A-Za-z0-9._/-], no '..', no '@{', no '//', no
      component starting with '.', ending with '.' or '.lock', no leading '-'
      and not HEAD.
    #>
    param([string]$Name)
    if ($null -eq $Name) { return $false }
    $name = [string]$Name
    if ($name.Length -lt 1 -or $name.Length -gt 100) { return $false }
    if ($name -notmatch '^[A-Za-z0-9._/-]+$') { return $false }
    if ($name.Contains('..') -or $name.Contains('@{') -or $name.Contains('//')) { return $false }
    if ($name.StartsWith('/') -or $name.StartsWith('.') -or $name.StartsWith('-')) { return $false }
    if ($name.EndsWith('/') -or $name.EndsWith('.')) { return $false }
    if ([string]::Equals($name, 'HEAD', [StringComparison]::OrdinalIgnoreCase)) { return $false }
    foreach ($part in $name.Split('/')) {
        if (-not $part) { return $false }
        if ($part.StartsWith('.')) { return $false }
        if ($part.EndsWith('.')) { return $false }
        if ($part.EndsWith('.lock', [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    return $true
}

function Get-BranchHierarchyConflict {
    <#
    .SYNOPSIS
      Returns the existing local branch that conflicts with Name because branch
      refs form a hierarchy ('foo' and 'foo/bar' cannot both exist), or '' when
      there is no conflict.  Comparisons are case-insensitive (Windows refs).
    #>
    param([string]$Name, [string[]]$LocalNames = @())
    if (-not $Name) { return '' }
    foreach ($existing in @($LocalNames)) {
        if (-not $existing) { continue }
        $other = [string]$existing
        if ([string]::Equals($other, $Name, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($other.StartsWith($Name + '/', [StringComparison]::OrdinalIgnoreCase)) { return $other }
        if ($Name.StartsWith($other + '/', [StringComparison]::OrdinalIgnoreCase)) { return $other }
    }
    return ''
}

function ConvertFrom-BranchLsRemoteText {
    <#
    .SYNOPSIS
      Parses 'git ls-remote --heads' output into {Name, Commit, Short} objects
      sorted by name.
    #>
    param([string]$Text = '')
    $items = @()
    foreach ($line in @(([string]$Text) -split "`r?`n")) {
        if (-not $line) { continue }
        $match = [regex]::Match($line, '^([0-9a-fA-F]{40})\s+refs/heads/(.+)$')
        if (-not $match.Success) { continue }
        $name = $match.Groups[2].Value.Trim()
        if (-not $name) { continue }
        $commit = $match.Groups[1].Value.ToLowerInvariant()
        $items += [pscustomobject]@{ Name = $name; Commit = $commit; Short = $commit.Substring(0, 8) }
    }
    return @($items | Sort-Object -Property @{ Expression = { $_.Name.ToLowerInvariant() } }, @{ Expression = { $_.Name } })
}

function ConvertFrom-BranchForEachRefText {
    <#
    .SYNOPSIS
      Parses the 'name<TAB>sha<TAB>subject' (v0.0028) or
      'name<TAB>sha<TAB>subject<TAB>author<TAB>date' (v0.0030) lines produced by
      'git for-each-ref --format=%(refname:short)%09%(objectname)%09%(subject)...'
      into {Name, Commit, Short, Subject, Author, Date} objects sorted by name.
    #>
    param([string]$Text = '')
    $items = @()
    foreach ($line in @(([string]$Text) -split "`r?`n")) {
        if (-not $line) { continue }
        $parts = $line.Split("`t")
        if ($parts.Count -lt 2) { continue }
        $name = $parts[0].Trim()
        $commit = $parts[1].Trim()
        if (-not $name -or $commit -notmatch '^[0-9a-fA-F]{7,40}$') { continue }
        $commit = $commit.ToLowerInvariant()
        $subject = ''
        $author = ''
        $date = ''
        if ($parts.Count -ge 5) {
            # Enriched format: name, sha, subject, author, committer date.
            $subject = ([string]$parts[2]).Trim()
            $author = ([string]$parts[3]).Trim()
            $date = ([string]$parts[4]).Trim()
        } elseif ($parts.Count -ge 3) {
            $subject = ($parts[2..($parts.Count - 1)] -join "`t").Trim()
        }
        $items += [pscustomobject]@{
            Name = $name
            Commit = $commit
            Short = $commit.Substring(0, [Math]::Min(8, $commit.Length))
            Subject = $subject
            Author = $author
            Date = $date
        }
    }
    return @($items | Sort-Object -Property @{ Expression = { $_.Name.ToLowerInvariant() } }, @{ Expression = { $_.Name } })
}

function Get-BranchCatalogNames {
    <#
    .SYNOPSIS
      Sorted unique plain branch names from local and remote lists (local wins
      for display; comparisons are case-insensitive).
    #>
    param([string[]]$LocalNames = @(), [string[]]$RemoteNames = @())
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $names = New-Object 'System.Collections.Generic.List[string]'
    foreach ($name in @($LocalNames)) {
        if ($name -and $seen.Add([string]$name)) { [void]$names.Add([string]$name) }
    }
    foreach ($name in @($RemoteNames)) {
        if ($name -and $seen.Add([string]$name)) { [void]$names.Add([string]$name) }
    }
    $result = @($names | Sort-Object -Property @{ Expression = { $_.ToLowerInvariant() } }, @{ Expression = { $_ } })
    return $result
}

function Invoke-BranchGit {
    <#
    .SYNOPSIS
      Runs git and captures exit code + combined output lines (stdout+stderr
      in order).  Never prompts: GIT_TERMINAL_PROMPT=0 unless overridden.
      Internal helper; returns {ExitCode, Lines, Text}.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = '',
        [hashtable]$Environment = @{}
    )
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $effective = @{}
    foreach ($key in @($Environment.Keys)) { $effective[[string]$key] = [string]$Environment[$key] }
    if (-not $effective.ContainsKey('GIT_TERMINAL_PROMPT')) { $effective['GIT_TERMINAL_PROMPT'] = '0' }
    $saved = @{}
    $original = @{}
    foreach ($key in @($effective.Keys)) {
        $original[$key] = [Environment]::GetEnvironmentVariable([string]$key)
        $saved[$key] = $original[$key]
        [Environment]::SetEnvironmentVariable([string]$key, [string]$effective[$key])
    }
    try {
        $raw = @()
        if ($WorkingDirectory) { $raw = @(& $GitExe -C $WorkingDirectory @Arguments 2>&1) }
        else { $raw = @(& $GitExe @Arguments 2>&1) }
        $code = $LASTEXITCODE
        $lines = @()
        foreach ($item in $raw) {
            if ($null -eq $item) { continue }
            $lines += [string]$item
        }
        return [pscustomobject]@{ ExitCode = [int]$code; Lines = $lines; Text = ($lines -join "`n") }
    } catch {
        $message = [string]$_.Exception.Message
        return [pscustomobject]@{ ExitCode = 127; Lines = @($message); Text = $message }
    } finally {
        foreach ($key in @($saved.Keys)) { [Environment]::SetEnvironmentVariable([string]$key, $saved[$key]) }
        $ErrorActionPreference = $previous
    }
}

function Get-BranchRepositoryState {
    <#
    .SYNOPSIS
      'missing' | 'empty' | 'valid' (bare git repository) | 'invalid' (exists
      but is not a bare repository) | 'unreadable' (access denied).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath
    )
    if (-not $BranchRepoPath) { return 'missing' }
    if (-not (Test-Path -LiteralPath $BranchRepoPath)) { return 'missing' }
    if (-not (Test-Path -LiteralPath $BranchRepoPath -PathType Container)) { return 'invalid' }
    $entries = @()
    try {
        $entries = @(Get-ChildItem -LiteralPath $BranchRepoPath -Force -ErrorAction Stop)
    } catch {
        # Access denied / ACL: do not misreport an unreadable repo as empty.
        return 'unreadable'
    }
    if ($entries.Count -eq 0) { return 'empty' }
    $probe = Invoke-BranchGit -GitExe $GitExe -Arguments @('rev-parse', '--is-bare-repository') -WorkingDirectory $BranchRepoPath
    if ($probe.ExitCode -eq 0 -and $probe.Text.Trim() -eq 'true') { return 'valid' }
    return 'invalid'
}

function Get-LocalBranches {
    <#
    .SYNOPSIS
      Local branches in the tool-managed bare branch repository, enriched with
      the latest commit summary (Subject, Author, Date) and descriptions (v0.0030):
      Note (git config branch.<name>.description), the optional
      .github/branch-description.md at the branch tip, and the resolved
      Description/DescriptionSource/DescriptionFile.  Returns @() when the
      repository does not exist / is not a valid bare repo / cannot be read.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath
    )
    if ((Get-BranchRepositoryState -GitExe $GitExe -BranchRepoPath $BranchRepoPath) -ne 'valid') { return @() }
    $result = Invoke-BranchGit -GitExe $GitExe -Arguments @(
        'for-each-ref', '--format=%(refname:short)%09%(objectname)%09%(subject)%09%(authorname)%09%(committerdate:iso8601)', 'refs/heads'
    ) -WorkingDirectory $BranchRepoPath
    if ($result.ExitCode -ne 0) { return @() }
    $branches = @(ConvertFrom-BranchForEachRefText -Text $result.Text)
    # v0.0030: description notes (git-native branch.<name>.description) + the
    # optional .github/branch-description.md file at each local branch tip.
    $notes = Get-BranchConfigValueMap -GitExe $GitExe -WorkingDirectory $BranchRepoPath -Pattern '^branch\..*\.description$' -KeyPrefix 'branch.' -KeySuffix '.description'
    $enriched = @()
    foreach ($branch in $branches) {
        $note = Get-BranchMapValue -Map $notes -Name ([string]$branch.Name)
        $fileText = Get-BranchDescriptionFileAtRef -GitExe $GitExe -RepoPath $BranchRepoPath -Ref ('refs/heads/' + [string]$branch.Name)
        $choice = Select-BranchDescription -Note $note -File $fileText -Subject ([string]$branch.Subject) -Local
        $enriched += [pscustomobject]@{
            Name = [string]$branch.Name
            Commit = [string]$branch.Commit
            Short = [string]$branch.Short
            Subject = [string]$branch.Subject
            Author = [string]$branch.Author
            Date = [string]$branch.Date
            Note = [string]$note
            Description = [string]$choice.Description
            DescriptionSource = [string]$choice.Source
            DescriptionFile = $(if ($fileText) { $script:BranchDescriptionFilePath } else { '' })
        }
    }
    return @($enriched)
}

function Get-RemoteBranches {
    <#
    .SYNOPSIS
      Remote branches from 'git ls-remote --heads <RepoUrl>', as
      {Name, Commit, Short} objects.  Throws a branch exception (exit 4) when
      the remote cannot be read.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$RepoUrl
    )
    if (-not $RepoUrl) {
        throw (New-BranchException -Message 'the source repository URL is empty' -Code 4 -Hints @('Set the Repository URL on the Build tab (or SourceRepoUrl in settings.json).'))
    }
    $result = Invoke-BranchGit -GitExe $GitExe -Arguments @('ls-remote', '--heads', $RepoUrl)
    if ($result.ExitCode -ne 0) {
        $detail = ($result.Text.Trim() -replace "`r?`n", ' ')
        if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) }
        throw (New-BranchException -Message ("cannot list remote branches from $RepoUrl") -Code 4 -Hints @(
                "git said: $detail",
                'Check the network connection and the GitHub login (Git Credential Manager or gh auth login).'
            ))
    }
    return @(ConvertFrom-BranchLsRemoteText -Text $result.Text)
}

function Get-BranchInventory {
    <#
    .SYNOPSIS
      Local branches plus the remote branch list; a remote failure is reported
      in RemoteError instead of throwing (the local list is still returned).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [string]$RepoUrl = ''
    )
    $state = Get-BranchRepositoryState -GitExe $GitExe -BranchRepoPath $BranchRepoPath
    $local = @()
    if ($state -eq 'valid') { $local = @(Get-LocalBranches -GitExe $GitExe -BranchRepoPath $BranchRepoPath) }
    $remote = @()
    $remoteError = ''
    if ($RepoUrl) {
        try { $remote = @(Get-RemoteBranches -GitExe $GitExe -RepoUrl $RepoUrl) }
        catch { $remoteError = [string]$_.Exception.Message; $remote = @() }
    } else {
        $remoteError = 'the source repository URL is empty'
    }
    return [pscustomobject]@{
        BranchRepo = $BranchRepoPath
        BranchRepoState = $state
        BranchRepoExists = ($state -eq 'valid')
        Local = @($local)
        Remote = @($remote)
        RemoteError = $remoteError
    }
}

function Initialize-BranchRepository {
    <#
    .SYNOPSIS
      Creates/validates the tool-managed BARE branch repository and points its
      'origin' remote at RepoUrl.  An existing EMPTY directory is initialised in
      place; a non-empty non-bare path is refused; the repo gets
      core.autocrlf=false and core.longpaths=true (the game source mixes
      CRLF/LF and has long paths).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [string]$RepoUrl = ''
    )
    if (-not $BranchRepoPath) {
        throw (New-BranchException -Message 'the local branch repository path is empty' -Code 2 -Hints @('Set BranchRepoPath (Branches tab / settings.json).'))
    }
    $state = Get-BranchRepositoryState -GitExe $GitExe -BranchRepoPath $BranchRepoPath
    if ($state -eq 'unreadable') {
        throw (New-BranchException -Message ("the local branch repository is not readable: $BranchRepoPath (permission denied or access denied)") -Code 4 -Hints @(
                'Fix the directory permissions/ACL or set BranchRepoPath to a readable path.'
            ))
    }
    if ($state -eq 'invalid') {
        throw (New-BranchException -Message ("the local branch repository path exists but is not a bare git repository: $BranchRepoPath") -Code 4 -Hints @(
                'It must be the tool-managed BARE repo (default: <drive>\m2tw-branches).',
                'Move the existing path away or set BranchRepoPath to a new directory.'
            ))
    }
    if ($state -eq 'missing' -or $state -eq 'empty') {
        $parent = Split-Path -Parent $BranchRepoPath
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            try { [void](New-Item -ItemType Directory -Path $parent -Force) }
            catch { throw (New-BranchException -Message ("cannot create the parent directory of BranchRepoPath: $parent") -Code 4 -Hints @($_.Exception.Message)) }
        }
        $init = Invoke-BranchGit -GitExe $GitExe -Arguments @('init', '--bare', '--quiet', $BranchRepoPath)
        if ($init.ExitCode -ne 0) {
            throw (New-BranchException -Message ("cannot create the local branch repository: $BranchRepoPath") -Code 4 -Hints @(('git said: ' + $init.Text.Trim())))
        }
    }
    foreach ($configItem in @(@('core.autocrlf', 'false'), @('core.longpaths', 'true'))) {
        $config = Invoke-BranchGit -GitExe $GitExe -Arguments @('config', $configItem[0], $configItem[1]) -WorkingDirectory $BranchRepoPath
        if ($config.ExitCode -ne 0) {
            throw (New-BranchException -Message ("cannot configure the local branch repository ($($configItem[0])): $BranchRepoPath") -Code 4 -Hints @(('git said: ' + $config.Text.Trim())))
        }
    }
    if ($RepoUrl) {
        $current = Invoke-BranchGit -GitExe $GitExe -Arguments @('remote', 'get-url', 'origin') -WorkingDirectory $BranchRepoPath
        if ($current.ExitCode -ne 0 -or -not $current.Text.Trim()) {
            $add = Invoke-BranchGit -GitExe $GitExe -Arguments @('remote', 'add', 'origin', $RepoUrl) -WorkingDirectory $BranchRepoPath
            if ($add.ExitCode -ne 0) {
                throw (New-BranchException -Message ("cannot add the origin remote to the local branch repository: $BranchRepoPath") -Code 4 -Hints @(('git said: ' + $add.Text.Trim())))
            }
        } elseif ($current.Text.Trim() -ne $RepoUrl) {
            $set = Invoke-BranchGit -GitExe $GitExe -Arguments @('remote', 'set-url', 'origin', $RepoUrl) -WorkingDirectory $BranchRepoPath
            if ($set.ExitCode -ne 0) {
                throw (New-BranchException -Message ("cannot update the origin remote of the local branch repository: $BranchRepoPath") -Code 4 -Hints @(('git said: ' + $set.Text.Trim())))
            }
        }
    }
    return $BranchRepoPath
}

function Resolve-BranchSource {
    <#
    .SYNOPSIS
      Resolves a base/source spec for create/merge.  'origin/NAME' forces the
      remote branch NAME; otherwise a local branch (case-insensitive) wins over
      a remote branch of the same name.  Remote branches are fetched into
      refs/remotes/origin/NAME.  Returns {Name, Kind, Ref, Commit}.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [string]$RepoUrl = '',
        [Parameter(Mandatory = $true)][string]$Spec
    )
    $spec = [string]$Spec
    if ($spec) { $spec = $spec.Trim() }
    if (-not $spec) {
        throw (New-BranchException -Message 'a branch name is empty' -Code 2 -Hints @('Use a local branch name, or origin/NAME for a remote branch.'))
    }
    $forceRemote = $false
    $name = $spec
    if ($spec.StartsWith('origin/')) {
        $forceRemote = $true
        $name = $spec.Substring(7)
    }
    if (-not (Test-BranchNameValid -Name $name)) {
        throw (New-BranchException -Message ("invalid branch name: $name") -Code 2)
    }
    if (-not $forceRemote) {
        $local = @(Get-LocalBranches -GitExe $GitExe -BranchRepoPath $BranchRepoPath)
        $match = @($local | Where-Object { [string]::Equals([string]$_.Name, $name, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
        if ($match.Count -gt 0) {
            return [pscustomobject]@{
                Name = [string]$match[0].Name
                Kind = 'local'
                Ref = ('refs/heads/' + [string]$match[0].Name)
                Commit = [string]$match[0].Commit
            }
        }
    }
    if (-not $RepoUrl) {
        throw (New-BranchException -Message ("no source repository URL is configured for remote branch '$name'") -Code 4 -Hints @('Set the Repository URL on the Build tab (SourceRepoUrl).'))
    }
    $fetch = Invoke-BranchGit -GitExe $GitExe -Arguments @(
        'fetch', '--force', '--no-tags', '--quiet', 'origin', ('+refs/heads/{0}:refs/remotes/origin/{0}' -f $name)
    ) -WorkingDirectory $BranchRepoPath
    if ($fetch.ExitCode -ne 0) {
        $detail = ($fetch.Text.Trim() -replace "`r?`n", ' ')
        if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) }
        throw (New-BranchException -Message ("branch '$name' was not found in $RepoUrl or could not be fetched") -Code 4 -Hints @(
                "git said: $detail",
                'Check the name (Refresh branches), the network and the GitHub login; local branches in the local branch repository keep working.'
            ))
    }
    $rev = Invoke-BranchGit -GitExe $GitExe -Arguments @('rev-parse', '--verify', '--quiet', ("refs/remotes/origin/{0}^{{commit}}" -f $name)) -WorkingDirectory $BranchRepoPath
    if ($rev.ExitCode -ne 0 -or -not $rev.Text.Trim()) {
        throw (New-BranchException -Message ("cannot resolve the fetched remote branch '$name'") -Code 4)
    }
    return [pscustomobject]@{
        Name = $name
        Kind = 'remote'
        Ref = ('refs/remotes/origin/' + $name)
        Commit = $rev.Text.Trim()
    }
}

function Test-RemoteBranchExists {
    <#
    .SYNOPSIS
      Best-effort remote branch-name collision probe.  Returns
      {Status = 'exists'|'missing'|'error'; Error = ''}.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [string]$RepoUrl = '',
        [Parameter(Mandatory = $true)][string]$Name
    )
    if (-not $RepoUrl) { return [pscustomobject]@{ Status = 'error'; Error = 'the source repository URL is empty' } }
    # List all heads and compare case-insensitively: a plain ls-remote with
    # 'refs/heads/BETA' would miss a remote 'beta', but on Windows the local
    # ref and the catalog are case-insensitive, so 'BETA' would shadow 'beta'.
    $probe = Invoke-BranchGit -GitExe $GitExe -Arguments @('ls-remote', '--heads', $RepoUrl)
    if ($probe.ExitCode -ne 0) {
        $detail = ($probe.Text.Trim() -replace "`r?`n", ' ')
        if ($detail.Length -gt 200) { $detail = $detail.Substring(0, 200) }
        return [pscustomobject]@{ Status = 'error'; Error = $detail }
    }
    foreach ($entry in @(ConvertFrom-BranchLsRemoteText -Text $probe.Text)) {
        if ([string]::Equals([string]$entry.Name, $Name, [StringComparison]::OrdinalIgnoreCase)) {
            return [pscustomobject]@{ Status = 'exists'; Error = '' }
        }
    }
    return [pscustomobject]@{ Status = 'missing'; Error = '' }
}

function Invoke-WithBranchLock {
    <#
    .SYNOPSIS
      Serialises create/merge with an exclusive lock file next to the branch
      repository (${BranchRepoPath}.lock).  A second concurrent operation
      throws an exception with ExitCode 75.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock
    )
    $parent = Split-Path -Parent $BranchRepoPath
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        try { [void](New-Item -ItemType Directory -Path $parent -Force) }
        catch { throw (New-BranchException -Message ("cannot create the parent directory of BranchRepoPath: $parent") -Code 4 -Hints @($_.Exception.Message)) }
    }
    $lockPath = $BranchRepoPath + '.lock'
    $stream = $null
    try {
        try {
            $stream = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        } catch {
            # Distinguish "another operation holds the lock" (sharing violation,
            # exit 75) from a permission/path problem opening the lock file
            # (exit 4): PowerShell wraps the real exception in an inner one.
            $inner = $_.Exception
            if ($inner.InnerException) { $inner = $inner.InnerException }
            $isBusy = $false
            if (-not ($inner -is [System.UnauthorizedAccessException])) {
                $detail = [string]$inner.Message
                if (($detail -match 'being used by another process|used by another process|sharing violation|resource busy|Resource temporarily unavailable') -or ([int]$inner.HResult -eq -2147024864)) {
                    $isBusy = $true
                }
            }
            if ($isBusy) {
                throw (New-BranchException -Message ("another local branch operation is running (lock: $lockPath)") -Code 75 -Hints @('Wait for it to finish and try again.'))
            }
            throw (New-BranchException -Message ("cannot open the local branch repository lock: $lockPath") -Code 4 -Hints @(
                    [string]$inner.Message,
                    'Check the permissions of the branch repository folder and its .lock file.'
                ))
        }
        return (& $ScriptBlock)
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function Get-BranchWorktreeEntry {
    <#
    .SYNOPSIS
      Returns the worktree path that currently has $BranchRef checked out, or ''
      when none does.  Reads 'git worktree list --porcelain'.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [Parameter(Mandatory = $true)][string]$BranchRef
    )
    $result = Invoke-BranchGit -GitExe $GitExe -Arguments @('worktree', 'list', '--porcelain') -WorkingDirectory $BranchRepoPath
    if ($result.ExitCode -ne 0) { return '' }
    $path = ''
    foreach ($line in @($result.Lines)) {
        $text = [string]$line
        if ($text -match '^worktree\s+(.+)$') { $path = $Matches[1]; continue }
        if ($text -match '^branch\s+(.+)$') {
            if ([string]::Equals($Matches[1].Trim(), $BranchRef, [StringComparison]::Ordinal)) { return $path }
        }
        if (-not $text.Trim()) { $path = '' }
    }
    return ''
}

function Invoke-BranchMergeLoop {
    <#
    .SYNOPSIS
      Internal: merges already-resolved sources into Target using a unique
      temporary worktree next to the branch repository.  On any failure the
      worktree is removed, Target is restored to OrigTip (or deleted when
      DeleteOnFailure is set) and a branch exception is thrown.  On success
      returns {Target, OldTip, NewTip, Merged, UpToDate}.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [Parameter(Mandatory = $true)][string]$Target,
        [object[]]$ResolvedSources = @(),
        [Parameter(Mandatory = $true)][string]$OrigTip,
        [switch]$DeleteOnFailure
    )
    $parent = Split-Path -Parent $BranchRepoPath
    if (-not $parent) { $parent = (Get-Location).Path }
    $worktree = [IO.Path]::Combine($parent, ('.m2tw-merge-' + [guid]::NewGuid().ToString('N')))
    $worktreeAdded = $false
    $merged = @()
    $upToDate = @()
    $failedSource = ''
    $failureText = ''
    $failureStage = ''
    $newTip = ''
    try {
        $add = Invoke-BranchGit -GitExe $GitExe -Arguments @('worktree', 'add', '--quiet', $worktree, $Target) -WorkingDirectory $BranchRepoPath
        if ($add.ExitCode -ne 0) {
            $failureStage = 'worktree'
            $failureText = $add.Text.Trim()
        } else {
            $worktreeAdded = $true
            foreach ($source in @($ResolvedSources)) {
                $merge = Invoke-BranchGit -GitExe $GitExe -Environment @{ GIT_MERGE_AUTOEDIT = 'no' } -Arguments @(
                    'merge', '--no-edit', '-m', ("Merge branch '{0}' into {1}" -f [string]$source.Name, $Target), [string]$source.Ref
                ) -WorkingDirectory $worktree
                if ($merge.ExitCode -ne 0) {
                    $failedSource = [string]$source.Name
                    $failureText = $merge.Text.Trim()
                    [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('merge', '--abort') -WorkingDirectory $worktree)
                    break
                }
                if ($merge.Text -match 'Already up[- ]to[- ]date') { $upToDate += [string]$source.Name }
                else { $merged += [string]$source.Name }
            }
            if (-not $failedSource) {
                $rev = Invoke-BranchGit -GitExe $GitExe -Arguments @('rev-parse', 'HEAD') -WorkingDirectory $worktree
                if ($rev.ExitCode -ne 0) {
                    $failureStage = 'head'
                    $failureText = $rev.Text.Trim()
                } else {
                    $newTip = $rev.Text.Trim()
                }
                $status = Invoke-BranchGit -GitExe $GitExe -Arguments @('status', '--porcelain') -WorkingDirectory $worktree
                if ($status.ExitCode -eq 0 -and $status.Text.Trim()) {
                    $failureStage = 'dirty'
                    $failureText = $status.Text.Trim()
                }
            }
        }
    } catch {
        if (-not $failureStage) { $failureStage = 'unexpected' }
        if (-not $failureText) { $failureText = [string]$_.Exception.Message }
    } finally {
        if ($worktreeAdded -or (Test-Path -LiteralPath $worktree)) {
            if (Test-Path -LiteralPath $worktree) {
                [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('merge', '--abort') -WorkingDirectory $worktree)
            }
            [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('worktree', 'remove', '--force', $worktree) -WorkingDirectory $BranchRepoPath)
            if (Test-Path -LiteralPath $worktree) {
                try { Remove-Item -LiteralPath $worktree -Recurse -Force -ErrorAction SilentlyContinue } catch { }
            }
            [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('worktree', 'prune') -WorkingDirectory $BranchRepoPath)
        }
        $failed = (($failureStage -ne '') -or ($failedSource -ne ''))
        if ($failed) {
            if ($DeleteOnFailure) {
                [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('branch', '-D', $Target) -WorkingDirectory $BranchRepoPath)
            } elseif ($OrigTip) {
                [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('branch', '-f', $Target, $OrigTip) -WorkingDirectory $BranchRepoPath)
            }
        }
    }
    if ($failureStage -eq 'worktree') {
        $worktreeHint = 'The target branch was not changed.'
        if ($DeleteOnFailure) { $worktreeHint = "The new branch '$Target' was not kept; NOTHING was changed." }
        throw (New-BranchException -Message ("cannot check out local branch '$Target' in a temporary worktree") -Code 4 -Hints @(
                ('' + $failureText),
                ("Inspect: git -C `"$BranchRepoPath`" worktree list"),
                $worktreeHint
            ))
    }
    if ($failedSource) {
        $hints = @()
        if ($failureText) {
            $hintLines = @($failureText -split "`r?`n" | Select-Object -First 8)
            foreach ($line in $hintLines) { $hints += ('git said: ' + [string]$line) }
        }
        if ($DeleteOnFailure) {
            $hints += ("The new branch '$Target' was removed; NOTHING was changed.")
        } else {
            $hints += ("Target '$Target' was restored to " + $OrigTip.Substring(0, [Math]::Min(12, $OrigTip.Length)) + '.')
        }
        $hints += 'Only clean/auto-merge-able merges are performed; resolve conflicts manually and try again.'
        $kindText = 'new branch'
        if (-not $DeleteOnFailure) { $kindText = 'branch' }
        throw (New-BranchException -Message ("auto-merge failed for source '$failedSource' into $kindText '$Target' (conflict or merge error); NOTHING was changed") -Code 4 -Hints $hints)
    }
    if ($failureStage) {
        $hints = @()
        if ($failureText) {
            $hintLines = @($failureText -split "`r?`n" | Select-Object -First 8)
            foreach ($line in $hintLines) { $hints += ('git said: ' + [string]$line) }
        }
        throw (New-BranchException -Message ("merge into '$Target' failed; NOTHING was changed") -Code 4 -Hints $hints)
    }
    $oldShort = $OrigTip
    if ($oldShort.Length -gt 12) { $oldShort = $oldShort.Substring(0, 12) }
    return [pscustomobject]@{
        Target = $Target
        OldTip = $OrigTip
        NewTip = $newTip
        Merged = @($merged)
        UpToDate = @($upToDate)
    }
}

function New-LocalBranchWithMerge {
    <#
    .SYNOPSIS
      Creates the local branch Name at From and (optionally) auto-merges
      Sources into it.  Atomic: if any merge fails the new branch is deleted;
      if a base/source cannot be resolved the branch is not created at all.
      Returns {Name, Base, BaseKind, BaseCommit, Tip, Merged, UpToDate,
      Warnings, OldTip}.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [string]$RepoUrl = '',
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$From,
        [string[]]$Sources = @()
    )
    $branchName = ([string]$Name).Trim()
    if (-not (Test-BranchNameValid -Name $branchName)) {
        throw (New-BranchException -Message ("invalid branch name: $branchName") -Code 2 -Hints @('Use [A-Za-z0-9._/-], no "..", no leading "-"/"."/"/", no trailing "/", not HEAD.'))
    }
    $baseSpec = ([string]$From).Trim()
    if (-not $baseSpec) {
        throw (New-BranchException -Message 'no base branch was given for the new branch' -Code 2 -Hints @('Pass -Base / --from BASE (for example 2022 or origin/2022).'))
    }
    $sourceList = @()
    foreach ($item in @($Sources)) {
        foreach ($part in @(([string]$item) -split ',')) {
            $trimmed = ([string]$part).Trim()
            if ($trimmed) { $sourceList += $trimmed }
        }
    }
    $script:NewBranchResult = $null
    $result = Invoke-WithBranchLock -BranchRepoPath $BranchRepoPath -ScriptBlock {
        [void](Initialize-BranchRepository -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl)
        $warnings = @()
        $local = @(Get-LocalBranches -GitExe $GitExe -BranchRepoPath $BranchRepoPath)
        $localNames = @($local | ForEach-Object { [string]$_.Name })
        foreach ($existing in $localNames) {
            if ([string]::Equals($existing, $branchName, [StringComparison]::OrdinalIgnoreCase)) {
                throw (New-BranchException -Message ("local branch '$branchName' already exists in $BranchRepoPath") -Code 2 -Hints @('Choose another name, or build it with --branch/''Source branch''. '))
            }
        }
        $conflict = Get-BranchHierarchyConflict -Name $branchName -LocalNames $localNames
        if ($conflict) {
            throw (New-BranchException -Message ("cannot create local branch '$branchName': it conflicts with existing local branch '$conflict' (branch names form a hierarchy)") -Code 2 -Hints @("Choose a name that is not a parent/child of an existing local branch, for example '${branchName}-new'."))
        }
        $remoteProbe = Test-RemoteBranchExists -GitExe $GitExe -RepoUrl $RepoUrl -Name $branchName
        if ($remoteProbe.Status -eq 'exists') {
            throw (New-BranchException -Message ("a remote branch named '$branchName' already exists in $RepoUrl") -Code 2 -Hints @("Choose another local name (for example '${branchName}-local'): a local branch with the same name would shadow the remote branch when building."))
        }
        if ($remoteProbe.Status -eq 'error') {
            $warnings += ("could not check whether a remote branch named '$branchName' exists ($($remoteProbe.Error)); creating the local branch anyway")
        }
        # Resolve the base and ALL sources BEFORE creating anything: a missing
        # source must leave no new branch behind.
        $base = Resolve-BranchSource -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl -Spec $baseSpec
        $resolvedSources = @()
        foreach ($source in $sourceList) {
            if ([string]::Equals($source, $branchName, [StringComparison]::OrdinalIgnoreCase)) {
                throw (New-BranchException -Message ("cannot merge branch '$branchName' into itself") -Code 2)
            }
            $resolvedSources += (Resolve-BranchSource -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl -Spec $source)
        }
        # Merge commits need a git identity; report it BEFORE creating the
        # branch so the clear error leaves no new branch behind.
        if (@($resolvedSources).Count -gt 0) {
            $ident = Invoke-BranchGit -GitExe $GitExe -Arguments @('var', 'GIT_COMMITTER_IDENT') -WorkingDirectory $BranchRepoPath
            if ($ident.ExitCode -ne 0) {
                throw (New-BranchException -Message 'git author identity is not configured; a merge that creates a commit needs user.name and user.email' -Code 4 -Hints @("Set them once with: git config --global user.name `"...`" ; git config --global user.email `"...`""))
            }
        }
        $create = Invoke-BranchGit -GitExe $GitExe -Arguments @('branch', '--no-track', $branchName, $base.Ref) -WorkingDirectory $BranchRepoPath
        if ($create.ExitCode -ne 0) {
            throw (New-BranchException -Message ("cannot create local branch '$branchName' in $BranchRepoPath") -Code 4 -Hints @(('git said: ' + $create.Text.Trim()), ("Inspect the branch repository: git -C `"$BranchRepoPath`" branch -a")))
        }
        $tipResult = Invoke-BranchGit -GitExe $GitExe -Arguments @('rev-parse', '--verify', ("refs/heads/{0}^{{commit}}" -f $branchName)) -WorkingDirectory $BranchRepoPath
        if ($tipResult.ExitCode -ne 0 -or -not $tipResult.Text.Trim()) {
            throw (New-BranchException -Message ("local branch '$branchName' was created but cannot be read back from $BranchRepoPath") -Code 4)
        }
        $createdTip = $tipResult.Text.Trim()
        $merged = @()
        $upToDate = @()
        $finalTip = $createdTip
        if (@($resolvedSources).Count -gt 0) {
            $mergeResult = Invoke-BranchMergeLoop -GitExe $GitExe -BranchRepoPath $BranchRepoPath -Target $branchName -ResolvedSources @($resolvedSources) -OrigTip $createdTip -DeleteOnFailure
            $merged = @($mergeResult.Merged)
            $upToDate = @($mergeResult.UpToDate)
            $finalTip = [string]$mergeResult.NewTip
        }
        [pscustomobject]@{
            Name = $branchName
            Base = [string]$base.Name
            BaseKind = [string]$base.Kind
            BaseCommit = [string]$base.Commit
            OldTip = $createdTip
            Tip = $finalTip
            Merged = @($merged)
            UpToDate = @($upToDate)
            Warnings = @($warnings)
        }
    }
    return $result
}

function New-LocalBranch {
    <#
    .SYNOPSIS
      Creates a local branch without merging (convenience wrapper around
      New-LocalBranchWithMerge).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [string]$RepoUrl = '',
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$From
    )
    return (New-LocalBranchWithMerge -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl -Name $Name -From $From -Sources @())
}

function Merge-BranchesIntoLocal {
    <#
    .SYNOPSIS
      Auto-merges Sources (local and/or remote; 'origin/NAME' forces remote)
      into the existing local branch Target.  Atomic: on a conflict or any
      other failure Target is restored to its previous tip and no worktree /
      partial merge is left behind.  Returns {Target, OldTip, NewTip, Merged,
      UpToDate}.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [string]$RepoUrl = '',
        [Parameter(Mandatory = $true)][string]$Target,
        [string[]]$Sources = @()
    )
    $targetSpec = ([string]$Target).Trim()
    if (-not $targetSpec) {
        throw (New-BranchException -Message 'no target local branch was given' -Code 2 -Hints @('Create a local branch first.'))
    }
    if (-not (Test-BranchNameValid -Name $targetSpec)) {
        throw (New-BranchException -Message ("invalid target branch name: $targetSpec") -Code 2)
    }
    $sourceList = @()
    foreach ($item in @($Sources)) {
        foreach ($part in @(([string]$item) -split ',')) {
            $trimmed = ([string]$part).Trim()
            if ($trimmed) { $sourceList += $trimmed }
        }
    }
    if ($sourceList.Count -eq 0) {
        throw (New-BranchException -Message 'no source branch was given to merge' -Code 2 -Hints @('Select at least one branch to merge.'))
    }
    $result = Invoke-WithBranchLock -BranchRepoPath $BranchRepoPath -ScriptBlock {
        [void](Initialize-BranchRepository -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl)
        $local = @(Get-LocalBranches -GitExe $GitExe -BranchRepoPath $BranchRepoPath)
        $match = @($local | Where-Object { [string]::Equals([string]$_.Name, $targetSpec, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
        if ($match.Count -eq 0) {
            throw (New-BranchException -Message ("'$targetSpec' is not a local branch in $BranchRepoPath") -Code 2 -Hints @(
                    "Create it first (new branch from a base), or merge into a different local target.",
                    'Only local branches can be merged into; remote branches are never modified.'
                ))
        }
        $targetName = [string]$match[0].Name
        $targetRef = 'refs/heads/' + $targetName
        # Dedupe sources and refuse a plain self-merge (origin/TARGET is a
        # different ref and is allowed: it updates the local branch from its
        # remote counterpart).
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        $unique = @()
        foreach ($source in $sourceList) {
            if ([string]::Equals($source, $targetName, [StringComparison]::OrdinalIgnoreCase)) {
                throw (New-BranchException -Message ("cannot merge branch '$targetName' into itself") -Code 2)
            }
            if ($seen.Add($source)) { $unique += $source }
        }
        # Merge commits need a git identity; report it before touching TARGET.
        $ident = Invoke-BranchGit -GitExe $GitExe -Arguments @('var', 'GIT_COMMITTER_IDENT') -WorkingDirectory $BranchRepoPath
        if ($ident.ExitCode -ne 0) {
            throw (New-BranchException -Message 'git author identity is not configured; a merge that creates a commit needs user.name and user.email' -Code 4 -Hints @("Set them once with: git config --global user.name `"...`" ; git config --global user.email `"...`""))
        }
        # Never move a branch out from under a worktree the user is working in.
        [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('worktree', 'prune') -WorkingDirectory $BranchRepoPath)
        $checkedOutAt = Get-BranchWorktreeEntry -GitExe $GitExe -BranchRepoPath $BranchRepoPath -BranchRef $targetRef
        if ($checkedOutAt) {
            throw (New-BranchException -Message ("local branch '$targetName' is checked out in another worktree: $checkedOutAt") -Code 2 -Hints @(
                    "Switch that worktree away from '$targetName' or remove it first, then merge again.",
                    ("Inspect: git -C `"$BranchRepoPath`" worktree list"),
                    'TARGET was not changed.'
                ))
        }
        # Resolve/fetch every source BEFORE mutating TARGET.
        $resolvedSources = @()
        foreach ($source in $unique) {
            $resolvedSources += (Resolve-BranchSource -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl -Spec $source)
        }
        $origResult = Invoke-BranchGit -GitExe $GitExe -Arguments @('rev-parse', '--verify', ("refs/heads/{0}^{{commit}}" -f $targetName)) -WorkingDirectory $BranchRepoPath
        if ($origResult.ExitCode -ne 0 -or -not $origResult.Text.Trim()) {
            throw (New-BranchException -Message ("cannot read the current tip of local branch '$targetName'") -Code 4)
        }
        $origTip = $origResult.Text.Trim()
        $mergeResult = Invoke-BranchMergeLoop -GitExe $GitExe -BranchRepoPath $BranchRepoPath -Target $targetName -ResolvedSources @($resolvedSources) -OrigTip $origTip
        $final = Invoke-BranchGit -GitExe $GitExe -Arguments @('rev-parse', '--verify', ("refs/heads/{0}^{{commit}}" -f $targetName)) -WorkingDirectory $BranchRepoPath
        if ($final.ExitCode -ne 0 -or $final.Text.Trim() -ne [string]$mergeResult.NewTip) {
            throw (New-BranchException -Message ("local branch '$targetName' does not point at the merged commit after cleanup") -Code 4 -Hints @(
                    ("expected " + ([string]$mergeResult.NewTip)), ("found " + $final.Text.Trim())
                ))
        }
        [pscustomobject]@{
            Target = $targetName
            OldTip = $origTip
            NewTip = [string]$mergeResult.NewTip
            Merged = @($mergeResult.Merged)
            UpToDate = @($mergeResult.UpToDate)
        }
    }
    return $result
}

function Get-BranchGitHintLines {
    <#
    .SYNOPSIS
      First few non-empty lines of git output as 'git said: ...' hint strings.
    #>
    param([string]$Text = '', [int]$MaxLines = 8)
    $hints = @()
    foreach ($line in @(([string]$Text) -split "`r?`n" | Select-Object -First $MaxLines)) {
        if ([string]$line -and ([string]$line).Trim()) { $hints += ('git said: ' + ([string]$line).Trim()) }
    }
    return @($hints)
}

function Push-LocalBranch {
    <#
    .SYNOPSIS
      Uploads the local branch Name to the remote branch of the same name on
      RepoUrl.  Fast-forward only, never force-push:
        * remote branch missing -> created (this is how a remote branch is made);
        * remote == local -> up to date (no push needed);
        * remote tip is an ancestor of local -> fast-forward push;
        * remote has commits not in local / diverged -> refused (exit 4) and
          nothing is pushed.
      Returns {Name, RemoteName, RemoteUrl, Created, UpToDate, OldRemoteTip,
      NewTip}.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [string]$RepoUrl = '',
        [Parameter(Mandatory = $true)][string]$Name
    )
    $localSpec = ([string]$Name).Trim()
    if (-not $localSpec) {
        throw (New-BranchException -Message 'no local branch was given to upload' -Code 2 -Hints @('Pass -Name <local-branch>.'))
    }
    if (-not (Test-BranchNameValid -Name $localSpec)) {
        throw (New-BranchException -Message ("invalid branch name: $localSpec") -Code 2)
    }
    if (-not $RepoUrl) {
        throw (New-BranchException -Message 'the remote repository URL is empty, so nothing can be uploaded' -Code 4 -Hints @('Set the source repository URL on the Build tab (SourceRepoUrl) first.'))
    }
    return (Invoke-WithBranchLock -BranchRepoPath $BranchRepoPath -ScriptBlock {
            [void](Initialize-BranchRepository -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl)
            $local = @(Get-LocalBranches -GitExe $GitExe -BranchRepoPath $BranchRepoPath)
            $match = @($local | Where-Object { [string]::Equals([string]$_.Name, $localSpec, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
            if ($match.Count -eq 0) {
                throw (New-BranchException -Message ("local branch '$localSpec' does not exist in $BranchRepoPath") -Code 2 -Hints @('Create it first (Branches tab / --create-branch), then upload it.'))
            }
            $localName = [string]$match[0].Name
            $localTip = [string]$match[0].Commit
            $remote = @(Get-RemoteBranches -GitExe $GitExe -RepoUrl $RepoUrl)
            $remoteMatch = @($remote | Where-Object { [string]::Equals([string]$_.Name, $localName, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
            $remoteName = $localName
            $oldRemoteTip = ''
            $remoteExists = ($remoteMatch.Count -gt 0)
            if ($remoteExists) {
                $remoteName = [string]$remoteMatch[0].Name
                $oldRemoteTip = [string]$remoteMatch[0].Commit
                if ($oldRemoteTip -eq $localTip) {
                    return [pscustomobject]@{
                        Name = $localName; RemoteName = $remoteName; RemoteUrl = $RepoUrl
                        Created = $false; UpToDate = $true; OldRemoteTip = $oldRemoteTip; NewTip = $localTip
                    }
                }
                $ancestor = Invoke-BranchGit -GitExe $GitExe -Arguments @('merge-base', '--is-ancestor', $oldRemoteTip, $localTip) -WorkingDirectory $BranchRepoPath
                if ($ancestor.ExitCode -ne 0) {
                    throw (New-BranchException -Message ("cannot push local branch '$localName': remote branch '$remoteName' has commits that are not in the local branch (or has diverged); nothing was pushed") -Code 4 -Hints @(
                            "Merge the remote branch into the local branch first (for example merge origin/$remoteName into $localName and upload again).",
                            'No force-push is ever performed.'
                        ))
                }
            }
            $push = Invoke-BranchGit -GitExe $GitExe -Arguments @('push', $RepoUrl, ('refs/heads/{0}:refs/heads/{1}' -f $localName, $remoteName)) -WorkingDirectory $BranchRepoPath
            if ($push.ExitCode -ne 0) {
                $hints = @(Get-BranchGitHintLines -Text $push.Text)
                $hints += 'Check write access/credentials (Git Credential Manager or gh auth login) and the network connection.'
                throw (New-BranchException -Message ("pushing local branch '$localName' failed; the remote branch was not changed") -Code 4 -Hints $hints)
            }
            return [pscustomobject]@{
                Name = $localName; RemoteName = $remoteName; RemoteUrl = $RepoUrl
                Created = (-not $remoteExists); UpToDate = $false; OldRemoteTip = $oldRemoteTip; NewTip = $localTip
            }
        })
}

function Merge-RemoteBranches {
    <#
    .SYNOPSIS
      Merges remote branch(es) into another REMOTE branch on RepoUrl (auto-merge
      only, fast-forward allowed, never force-push).  Target and sources are
      remote branch names (an optional 'origin/' prefix is stripped; a plain
      name means the remote branch even when a local branch of that name
      exists).

      A local branch with the target name is kept consistent: absent -> created
      at the remote tip and kept after success; behind the remote -> fast-
      forwarded to the remote tip first; ahead/diverged -> refused (exit 2)
      without touching anything; checked out in a worktree -> refused (exit 2).
      On a merge conflict or push failure the local target is restored (deleted
      if it was created) and the remote branch is unchanged.

      Returns {Target, RemoteUrl, OldRemoteTip, NewRemoteTip, OldLocalTip,
      LocalTip, CreatedLocal, Merged, UpToDate}.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [string]$RepoUrl = '',
        [Parameter(Mandatory = $true)][string]$Target,
        [string[]]$Sources = @()
    )
    $targetName = ([string]$Target).Trim()
    if ($targetName.StartsWith('origin/')) { $targetName = $targetName.Substring(7) }
    if (-not (Test-BranchNameValid -Name $targetName)) {
        throw (New-BranchException -Message ("invalid target remote branch name: $targetName") -Code 2)
    }
    $sourceList = @()
    foreach ($item in @($Sources)) {
        foreach ($part in @(([string]$item) -split ',')) {
            $trimmed = ([string]$part).Trim()
            if (-not $trimmed) { continue }
            if ($trimmed.StartsWith('origin/')) { $trimmed = $trimmed.Substring(7) }
            if (-not (Test-BranchNameValid -Name $trimmed)) {
                throw (New-BranchException -Message ("invalid source remote branch name: $trimmed") -Code 2)
            }
            $sourceList += $trimmed
        }
    }
    if ($sourceList.Count -eq 0) {
        throw (New-BranchException -Message 'no source branch was given to merge' -Code 2 -Hints @('Select at least one remote branch to merge.'))
    }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $unique = @()
    foreach ($source in $sourceList) {
        if ([string]::Equals($source, $targetName, [StringComparison]::OrdinalIgnoreCase)) {
            throw (New-BranchException -Message ("cannot merge remote branch '$targetName' into itself") -Code 2)
        }
        if ($seen.Add($source)) { $unique += $source }
    }
    if (-not $RepoUrl) {
        throw (New-BranchException -Message 'the remote repository URL is empty' -Code 4 -Hints @('Set the source repository URL on the Build tab (SourceRepoUrl) first.'))
    }
    return (Invoke-WithBranchLock -BranchRepoPath $BranchRepoPath -ScriptBlock {
            [void](Initialize-BranchRepository -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl)
            # Resolve the target and every source against the remote's actual
            # branch names first (case-insensitive; the canonical names are used
            # for fetching, pushing and messages).  A missing branch fails
            # before any local branch is touched.
            $remoteEntries = @(Get-RemoteBranches -GitExe $GitExe -RepoUrl $RepoUrl)
            $targetEntry = @($remoteEntries | Where-Object { [string]::Equals([string]$_.Name, $targetName, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
            if ($targetEntry.Count -eq 0) {
                $hints = @('Check the branch name (Refresh branches), the network and the GitHub login.')
                throw (New-BranchException -Message ("remote branch '$targetName' was not found in $RepoUrl or could not be fetched") -Code 4 -Hints $hints)
            }
            $canonicalTarget = [string]$targetEntry[0].Name
            $resolved = @()
            $canonicalSources = @()
            foreach ($source in $unique) {
                $sourceEntry = @($remoteEntries | Where-Object { [string]::Equals([string]$_.Name, $source, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
                if ($sourceEntry.Count -eq 0) {
                    $hints = @('Check the branch name (Refresh branches), the network and the GitHub login.')
                    throw (New-BranchException -Message ("remote branch '$source' was not found in $RepoUrl or could not be fetched") -Code 4 -Hints $hints)
                }
                $canonicalSource = [string]$sourceEntry[0].Name
                if ([string]::Equals($canonicalSource, $canonicalTarget, [StringComparison]::OrdinalIgnoreCase)) {
                    throw (New-BranchException -Message ("cannot merge remote branch '$canonicalTarget' into itself") -Code 2)
                }
                $already = $false
                foreach ($existingSource in $canonicalSources) {
                    if ([string]::Equals([string]$existingSource, $canonicalSource, [StringComparison]::OrdinalIgnoreCase)) { $already = $true; break }
                }
                if ($already) { continue }
                $canonicalSources += $canonicalSource
                $resolved += [pscustomobject]@{ Name = $canonicalSource; Ref = ('refs/remotes/origin/' + $canonicalSource); Commit = [string]$sourceEntry[0].Commit }
            }
            # Everything below uses the canonical remote target name.
            $targetName = $canonicalTarget
            $fetchTarget = Invoke-BranchGit -GitExe $GitExe -Arguments @('fetch', '--force', '--no-tags', '--quiet', 'origin', ('+refs/heads/{0}:refs/remotes/origin/{0}' -f $targetName)) -WorkingDirectory $BranchRepoPath
            if ($fetchTarget.ExitCode -ne 0) {
                $hints = @(Get-BranchGitHintLines -Text $fetchTarget.Text)
                $hints += 'Check the branch name (Refresh branches), the network and the GitHub login.'
                throw (New-BranchException -Message ("remote branch '$targetName' was not found in $RepoUrl or could not be fetched") -Code 4 -Hints $hints)
            }
            $remoteRev = Invoke-BranchGit -GitExe $GitExe -Arguments @('rev-parse', '--verify', '--quiet', ("refs/remotes/origin/{0}^{{commit}}" -f $targetName)) -WorkingDirectory $BranchRepoPath
            if ($remoteRev.ExitCode -ne 0 -or -not $remoteRev.Text.Trim()) {
                throw (New-BranchException -Message ("cannot resolve remote branch '$targetName'") -Code 4)
            }
            $remoteTip = $remoteRev.Text.Trim()
            foreach ($resolvedSource in $resolved) {
                $sourceName = [string]$resolvedSource.Name
                $fetch = Invoke-BranchGit -GitExe $GitExe -Arguments @('fetch', '--force', '--no-tags', '--quiet', 'origin', ('+refs/heads/{0}:refs/remotes/origin/{0}' -f $sourceName)) -WorkingDirectory $BranchRepoPath
                if ($fetch.ExitCode -ne 0) {
                    $hints = @(Get-BranchGitHintLines -Text $fetch.Text)
                    $hints += 'Check the branch name (Refresh branches), the network and the GitHub login.'
                    throw (New-BranchException -Message ("remote branch '$sourceName' was not found in $RepoUrl or could not be fetched") -Code 4 -Hints $hints)
                }
                $rev = Invoke-BranchGit -GitExe $GitExe -Arguments @('rev-parse', '--verify', '--quiet', ("refs/remotes/origin/{0}^{{commit}}" -f $sourceName)) -WorkingDirectory $BranchRepoPath
                if ($rev.ExitCode -ne 0 -or -not $rev.Text.Trim()) {
                    throw (New-BranchException -Message ("cannot resolve remote branch '$sourceName'") -Code 4)
                }
                $resolvedSource.Commit = $rev.Text.Trim()
            }
            # Match the local target branch (case-insensitive, like the rest of
            # the Windows library).
            $local = @(Get-LocalBranches -GitExe $GitExe -BranchRepoPath $BranchRepoPath)
            $localMatch = @($local | Where-Object { [string]::Equals([string]$_.Name, $targetName, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
            $targetLocalName = $targetName
            $createdLocal = $false
            $oldLocalTip = ''
            $ffedLocal = $false
            if ($localMatch.Count -gt 0) {
                $targetLocalName = [string]$localMatch[0].Name
                $oldLocalTip = [string]$localMatch[0].Commit
                $checkedOutAt = Get-BranchWorktreeEntry -GitExe $GitExe -BranchRepoPath $BranchRepoPath -BranchRef ('refs/heads/' + $targetLocalName)
                if ($checkedOutAt) {
                    throw (New-BranchException -Message ("local branch '$targetLocalName' is checked out in another worktree: $checkedOutAt") -Code 2 -Hints @(
                            "Switch that worktree away from '$targetLocalName' or remove it first, then merge again.",
                            ("Inspect: git -C `"$BranchRepoPath`" worktree list"),
                            'Nothing was changed.'
                        ))
                }
                if ($oldLocalTip -ne $remoteTip) {
                    $ancestor = Invoke-BranchGit -GitExe $GitExe -Arguments @('merge-base', '--is-ancestor', $oldLocalTip, $remoteTip) -WorkingDirectory $BranchRepoPath
                    if ($ancestor.ExitCode -ne 0) {
                        throw (New-BranchException -Message ("local branch '$targetLocalName' has commits that are not on the remote branch '$targetName' (or has diverged); nothing was changed") -Code 2 -Hints @(
                                "Upload it first (BranchOps.ps1 -Operation push -Name '$targetLocalName'), or move/delete the local branch.",
                                'The remote merge uses the remote branch as its base; it never force-pushes.'
                            ))
                    }
                    $ff = Invoke-BranchGit -GitExe $GitExe -Arguments @('branch', '-f', $targetLocalName, $remoteTip) -WorkingDirectory $BranchRepoPath
                    if ($ff.ExitCode -ne 0) {
                        throw (New-BranchException -Message ("cannot fast-forward local branch '$targetLocalName' to the remote tip") -Code 4 -Hints @(Get-BranchGitHintLines -Text $ff.Text))
                    }
                    $ffedLocal = $true
                }
            } else {
                $create = Invoke-BranchGit -GitExe $GitExe -Arguments @('branch', '--no-track', $targetLocalName, ('refs/remotes/origin/' + $targetName)) -WorkingDirectory $BranchRepoPath
                if ($create.ExitCode -ne 0) {
                    throw (New-BranchException -Message ("cannot create local branch '$targetLocalName' for the remote merge") -Code 4 -Hints @(Get-BranchGitHintLines -Text $create.Text))
                }
                $createdLocal = $true
            }
            # Rollback for a failed merge/push: remove a just-created local
            # branch, otherwise restore it to its pre-operation tip (also when
            # it was only moved by the merge itself, not by the ff above).
            $restoreLocal = {
                if ($createdLocal) {
                    [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('branch', '-D', $targetLocalName) -WorkingDirectory $BranchRepoPath)
                } elseif ($oldLocalTip) {
                    [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('branch', '-f', $targetLocalName, $oldLocalTip) -WorkingDirectory $BranchRepoPath)
                }
            }
            $ident = Invoke-BranchGit -GitExe $GitExe -Arguments @('var', 'GIT_COMMITTER_IDENT') -WorkingDirectory $BranchRepoPath
            if ($ident.ExitCode -ne 0) {
                & $restoreLocal
                throw (New-BranchException -Message 'git author identity is not configured; a merge that creates a commit needs user.name and user.email' -Code 4 -Hints @("Set them once with: git config --global user.name `"...`" ; git config --global user.email `"...`""))
            }
            $origTip = $oldLocalTip
            if ($createdLocal) { $origTip = $remoteTip }
            try {
                $mergeResult = Invoke-BranchMergeLoop -GitExe $GitExe -BranchRepoPath $BranchRepoPath -Target $targetLocalName -ResolvedSources @($resolved) -OrigTip $origTip -DeleteOnFailure:$createdLocal
            } catch {
                # Re-word the local merge failure for a remote merge: the
                # remote branch was never touched.  MergeLoop already removed
                # the worktree and restored/removed the local target.
                $mergeException = $_.Exception
                $mergeHints = @()
                try {
                    if ($mergeException.Data -and $mergeException.Data.Contains('Hints')) {
                        foreach ($hint in @($mergeException.Data['Hints'])) {
                            if ([string]$hint -match '^git said:') { $mergeHints += [string]$hint }
                        }
                    }
                } catch { }
                $failedSource = ''
                $sourceMatch = [regex]::Match([string]$mergeException.Message, "auto-merge failed for source '([^']+)'")
                if ($sourceMatch.Success) { $failedSource = $sourceMatch.Groups[1].Value }
                if ($createdLocal) {
                    $mergeHints += ("The remote branch '$targetName' was NOT changed (nothing was pushed); the new local branch '$targetLocalName' was removed again.")
                } else {
                    $localShort = $oldLocalTip
                    if ($localShort.Length -gt 12) { $localShort = $localShort.Substring(0, 12) }
                    $mergeHints += ("The remote branch '$targetName' was NOT changed (nothing was pushed); local branch '$targetLocalName' was restored to $localShort.")
                }
                if ($failedSource) {
                    $mergeHints += 'Only clean/auto-merge-able merges are performed; resolve conflicts manually and try again.'
                    throw (New-BranchException -Message ("auto-merge failed for source '$failedSource' into remote branch '$targetName' (conflict or merge error); NOTHING was pushed") -Code 4 -Hints $mergeHints)
                }
                $mergeHints += ('local merge error: ' + [string]$mergeException.Message)
                throw (New-BranchException -Message ("merging remote branches into remote branch '$targetName' failed; NOTHING was pushed") -Code 4 -Hints $mergeHints)
            }
            $newTip = [string]$mergeResult.NewTip
            $push = Invoke-BranchGit -GitExe $GitExe -Arguments @('push', $RepoUrl, ('refs/heads/{0}:refs/heads/{1}' -f $targetLocalName, $targetName)) -WorkingDirectory $BranchRepoPath
            if ($push.ExitCode -ne 0) {
                & $restoreLocal
                $hints = @(Get-BranchGitHintLines -Text $push.Text)
                if ($createdLocal) {
                    $hints += 'The remote branch was not changed (another commit may have landed, or the login/network failed); the new local branch was removed again.'
                } else {
                    $hints += 'The remote branch was not changed (another commit may have landed, or the login/network failed); the local branch was restored.'
                }
                $hints += 'Run the merge again after checking the remote branch.'
                throw (New-BranchException -Message ("pushing remote branch '$targetName' failed; the remote branch was not changed") -Code 4 -Hints $hints)
            }
            $final = Invoke-BranchGit -GitExe $GitExe -Arguments @('rev-parse', '--verify', ('refs/heads/{0}^{{commit}}' -f $targetLocalName)) -WorkingDirectory $BranchRepoPath
            if ($final.ExitCode -ne 0 -or $final.Text.Trim() -ne $newTip) {
                throw (New-BranchException -Message ("local branch '$targetLocalName' does not point at the merged commit after cleanup") -Code 4 -Hints @(
                        ('expected ' + $newTip), ('found ' + $final.Text.Trim())
                    ))
            }
            return [pscustomobject]@{
                Target = $targetName
                RemoteUrl = $RepoUrl
                OldRemoteTip = $remoteTip
                NewRemoteTip = $newTip
                OldLocalTip = $oldLocalTip
                LocalTip = $newTip
                LocalName = $targetLocalName
                CreatedLocal = $createdLocal
                Merged = @($mergeResult.Merged)
                UpToDate = @($mergeResult.UpToDate)
            }
        })
}

# ---------------------------------------------------------------------------
# Branch descriptions (v0.0030): automatic summaries, notes, description file,
# GitHub PR info.  Everything here is optional/best-effort: a missing note,
# file, metadata fetch or PR lookup never blocks branch operations.
# ---------------------------------------------------------------------------

function Limit-BranchDescriptionText {
    param([string]$Text = '', [int]$MaxLength = 4000)
    $value = ([string]$Text).Trim()
    if ($value.Length -gt $MaxLength) { $value = $value.Substring(0, $MaxLength) }
    return $value
}

function Get-BranchConfigValueMap {
    <#
    .SYNOPSIS
      Reads git-config keys matching Pattern into a name -> value hashtable
      (KeyPrefix/KeySuffix are stripped from the key).  Returns @{} on failure.
    #>
    param([string]$GitExe, [string]$WorkingDirectory, [string]$Pattern, [string]$KeyPrefix = '', [string]$KeySuffix = '')
    $map = @{}
    if (-not $WorkingDirectory) { return $map }
    $result = Invoke-BranchGit -GitExe $GitExe -Arguments @('config', '--get-regexp', $Pattern) -WorkingDirectory $WorkingDirectory
    if ($result.ExitCode -ne 0) { return $map }
    foreach ($line in @($result.Lines)) {
        $text = [string]$line
        if (-not $text) { continue }
        $space = $text.IndexOf(' ')
        if ($space -lt 1) { continue }
        $key = $text.Substring(0, $space)
        $value = $text.Substring($space + 1).Trim()
        if ($KeyPrefix -and $key.StartsWith($KeyPrefix, [StringComparison]::OrdinalIgnoreCase)) { $key = $key.Substring($KeyPrefix.Length) }
        if ($KeySuffix -and $key.EndsWith($KeySuffix, [StringComparison]::OrdinalIgnoreCase)) { $key = $key.Substring(0, $key.Length - $KeySuffix.Length) }
        if ($key) { $map[$key] = $value }
    }
    return $map
}

function Get-BranchMapValue {
    param($Map, [string]$Name)
    if (-not $Map -or -not $Name) { return '' }
    try {
        if ($Map.ContainsKey($Name)) { return [string]$Map[$Name] }
    } catch { }
    return ''
}

function Get-BranchDescriptionFileAtRef {
    <#
    .SYNOPSIS
      Content (trimmed, capped) of the optional .github/branch-description.md at
      Ref, or '' when absent/unreadable.
    #>
    param([string]$GitExe, [string]$RepoPath, [string]$Ref)
    if (-not $RepoPath -or -not $Ref) { return '' }
    try {
        $result = Invoke-BranchGit -GitExe $GitExe -Arguments @('show', ($Ref + ':' + $script:BranchDescriptionFilePath)) -WorkingDirectory $RepoPath
        if ($result.ExitCode -ne 0) { return '' }
        return (Limit-BranchDescriptionText -Text $result.Text)
    } catch { return '' }
}

function Select-BranchDescription {
    <#
    .SYNOPSIS
      Pure precedence rule (v0.0030):
        local branch : note -> description file -> commit subject
        remote branch: note -> PR-body marker -> description file -> PR title -> commit subject
      Returns {Description, Source}; Source is one of note, pr-marker, file, pr-title,
      commit or ''.
    #>
    param([string]$Note = '', [string]$PrMarker = '', [string]$File = '', [string]$PrTitle = '', [string]$Subject = '', [switch]$Local)
    $note = ([string]$Note).Trim()
    $marker = ([string]$PrMarker).Trim()
    $file = ([string]$File).Trim()
    $title = ([string]$PrTitle).Trim()
    $subject = ([string]$Subject).Trim()
    if ($note) { return [pscustomobject]@{ Description = $note; Source = 'note' } }
    if (-not $Local) {
        if ($marker) { return [pscustomobject]@{ Description = $marker; Source = 'pr-marker' } }
        if ($file) { return [pscustomobject]@{ Description = $file; Source = 'file' } }
        if ($title) { return [pscustomobject]@{ Description = $title; Source = 'pr-title' } }
    } else {
        if ($file) { return [pscustomobject]@{ Description = $file; Source = 'file' } }
    }
    if ($subject) { return [pscustomobject]@{ Description = $subject; Source = 'commit' } }
    return [pscustomobject]@{ Description = ''; Source = '' }
}

function Get-GitHubRepoSlug {
    <#
    .SYNOPSIS
      owner/repo for a GitHub repository URL, or '' for anything else.
    #>
    param([string]$RepoUrl = '')
    $url = ([string]$RepoUrl).Trim()
    $slug = ''
    if ($url -match '^https?://github\.com/(.+)$') { $slug = $Matches[1] }
    elseif ($url -match '^git@github\.com:(.+)$') { $slug = $Matches[1] }
    elseif ($url -match '^ssh://git@github\.com/(.+)$') { $slug = $Matches[1] }
    $slug = $slug.TrimEnd('/')
    if ($slug.EndsWith('.git', [StringComparison]::OrdinalIgnoreCase)) { $slug = $slug.Substring(0, $slug.Length - 4) }
    if ($slug -match '^[^/]+/[^/]+$') { return $slug }
    return ''
}

function Get-BranchPullRequestBodyMarker {
    <#
    .SYNOPSIS
      First non-empty 'Branch-Description: <text>' line in a PR body (also
      accepts the HTML-comment form '<!-- Branch-Description: <text> -->').
    #>
    param([string]$Body = '')
    # Same rule as the Linux launcher: per line, an HTML-comment marker may
    # appear anywhere in the line (inline comments included); an own-line
    # plain marker is accepted too; finally the comment form may span lines.
    $bodyText = [string]$Body
    foreach ($line in @($bodyText -split "`r?`n")) {
        $text = [string]$line
        if ($text -match '(?i)<!--\s*Branch-Description:\s*(.*?)\s*-->') {
            $value = ([string]$Matches[1]).Trim()
            if ($value) { return $value }
        }
        $trimmed = $text.Trim()
        if ($trimmed -match '(?i)^Branch-Description:\s*(.*?)\s*$') {
            $value = ([string]$Matches[1]).Trim()
            if ($value) { return $value }
        }
    }
    if ($bodyText -match '(?is)<!--\s*Branch-Description:\s*(.*?)\s*-->') {
        $value = ([string]$Matches[1]).Trim()
        if ($value) { return $value }
    }
    return ''
}

function Get-GitHubPullRequestMap {
    <#
    .SYNOPSIS
      Pull-request info per head branch via `gh pr list` (GitHub only).
      Returns {Map (headRefName -> {number,title,state,is_draft,url,
      branch_description,updated_at}), Error}.  One PR per branch: an OPEN PR
      wins, otherwise the most recently updated.  Never throws; failures are in
      Error (Map empty).
    #>
    param([string]$GhExe = 'gh', [string]$Slug = '')
    $map = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    if (-not $Slug) { return [pscustomobject]@{ Map = $map; Error = '' } }
    if (-not $GhExe) { return [pscustomobject]@{ Map = $map; Error = 'gh is not available for pull-request descriptions' } }
    try {
        $result = Invoke-BranchGit -GitExe $GhExe -Environment @{ GH_PROMPT_DISABLED = '1' } -Arguments @(
            'pr', 'list', '--repo', $Slug, '--state', 'all', '--limit', '1000', '--json',
            'number,title,body,headRefName,state,isDraft,url,updatedAt'
        )
    } catch { return [pscustomobject]@{ Map = $map; Error = ('gh could not be run: ' + [string]$_.Exception.Message) } }
    if ($result.ExitCode -eq 127) {
        return [pscustomobject]@{ Map = $map; Error = 'gh is not available for pull-request descriptions (install the GitHub CLI: gh)' }
    }
    if ($result.ExitCode -ne 0) {
        $detail = ($result.Text.Trim() -replace "`r?`n", ' ')
        if ($detail.Length -gt 200) { $detail = $detail.Substring(0, 200) }
        return [pscustomobject]@{ Map = $map; Error = ('gh pr list failed: ' + $detail) }
    }
    $text = [string]$result.Text
    $start = $text.IndexOf('[')
    $end = $text.LastIndexOf(']')
    if ($start -lt 0 -or $end -lt $start) { return [pscustomobject]@{ Map = $map; Error = 'gh returned no pull-request JSON' } }
    try {
        $items = @(($text.Substring($start, $end - $start + 1)) | ConvertFrom-Json)
    } catch { return [pscustomobject]@{ Map = $map; Error = 'could not parse the gh pull-request JSON' } }
    foreach ($item in $items) {
        $head = [string]$item.headRefName
        if (-not $head) { continue }
        # ConvertFrom-Json turns ISO timestamps into DateTime on PowerShell 7, so
        # normalize to a sortable UTC ISO string (a culture-formatted string
        # comparison would pick the wrong "newest" PR).
        $updated = $item.updatedAt
        if ($updated -is [datetime]) { $updated = ([datetime]$updated).ToUniversalTime().ToString('o') }
        else { $updated = [string]$updated }
        $candidate = [pscustomobject]@{
            number = [int]$item.number
            title = [string]$item.title
            state = [string]$item.state
            is_draft = [bool]$item.isDraft
            url = [string]$item.url
            branch_description = (Get-BranchPullRequestBodyMarker -Body ([string]$item.body))
            updated_at = [string]$updated
        }
        if ($map.ContainsKey($head)) {
            $existing = $map[$head]
            $replace = $false
            if (([string]$existing.state -ne 'OPEN') -and ([string]$candidate.state -eq 'OPEN')) { $replace = $true }
            elseif (([string]$existing.state -eq 'OPEN') -and ([string]$candidate.state -ne 'OPEN')) { $replace = $false }
            elseif ([string]$candidate.updated_at -gt [string]$existing.updated_at) { $replace = $true }
            if ($replace) { $map[$head] = $candidate }
        } else {
            $map[$head] = $candidate
        }
    }
    return [pscustomobject]@{ Map = $map; Error = '' }
}

function Get-RemoteBranchMetadata {
    <#
    .SYNOPSIS
      Tip-commit metadata (Subject, Author, Date) and the optional
      .github/branch-description.md for every remote branch.  A local-path
      RepoUrl is read directly (no fetch); a network RepoUrl uses a temporary
      bare repo (shallow + blobless fetch, removed afterwards).  Returns
      {Map (name -> {Subject,Author,Date,FileDescription}), Error}; failures
      are reported in Error and never throw.
    #>
    param([string]$GitExe, [string]$RepoUrl = '')
    $map = @{}
    if (-not $RepoUrl) { return [pscustomobject]@{ Map = $map; Error = 'the source repository URL is empty' } }
    $isLocal = $false
    try { $isLocal = Test-Path -LiteralPath $RepoUrl } catch { $isLocal = $false }
    if ($isLocal) {
        $result = Invoke-BranchGit -GitExe $GitExe -Arguments @(
            'for-each-ref', '--format=%(refname:short)%09%(objectname)%09%(subject)%09%(authorname)%09%(committerdate:iso8601)', 'refs/heads'
        ) -WorkingDirectory $RepoUrl
        if ($result.ExitCode -ne 0) { return [pscustomobject]@{ Map = $map; Error = ('cannot read the local repository ' + $RepoUrl) } }
        foreach ($entry in @(ConvertFrom-BranchForEachRefText -Text $result.Text)) {
            $name = [string]$entry.Name
            $fileText = Get-BranchDescriptionFileAtRef -GitExe $GitExe -RepoPath $RepoUrl -Ref ('refs/heads/' + $name)
            $map[$name] = [pscustomobject]@{ Subject = [string]$entry.Subject; Author = [string]$entry.Author; Date = [string]$entry.Date; FileDescription = [string]$fileText }
        }
        return [pscustomobject]@{ Map = $map; Error = '' }
    }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('m2tw-remote-meta-' + [guid]::NewGuid().ToString('N'))
    try {
        $init = Invoke-BranchGit -GitExe $GitExe -Arguments @('init', '--bare', '--quiet', $tmp)
        if ($init.ExitCode -ne 0) { return [pscustomobject]@{ Map = $map; Error = 'cannot create the temporary metadata repository' } }
        [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('remote', 'add', 'origin', $RepoUrl) -WorkingDirectory $tmp)
        $fetch = Invoke-BranchGit -GitExe $GitExe -Arguments @(
            'fetch', '--force', '--no-tags', '--prune', '--depth=1', '--filter=blob:none', 'origin', '+refs/heads/*:refs/remotes/origin/*'
        ) -WorkingDirectory $tmp
        if ($fetch.ExitCode -ne 0) {
            $detail = ($fetch.Text.Trim() -replace "`r?`n", ' ')
            if ($detail.Length -gt 200) { $detail = $detail.Substring(0, 200) }
            return [pscustomobject]@{ Map = $map; Error = ('remote metadata fetch failed: ' + $detail) }
        }
        $result = Invoke-BranchGit -GitExe $GitExe -Arguments @(
            'for-each-ref', '--format=%(refname:lstrip=3)%09%(objectname)%09%(subject)%09%(authorname)%09%(committerdate:iso8601)', 'refs/remotes/origin'
        ) -WorkingDirectory $tmp
        if ($result.ExitCode -ne 0) { return [pscustomobject]@{ Map = $map; Error = 'cannot read the remote metadata' } }
        foreach ($entry in @(ConvertFrom-BranchForEachRefText -Text $result.Text)) {
            $name = [string]$entry.Name
            $fileText = Get-BranchDescriptionFileAtRef -GitExe $GitExe -RepoPath $tmp -Ref ('refs/remotes/origin/' + $name)
            $map[$name] = [pscustomobject]@{ Subject = [string]$entry.Subject; Author = [string]$entry.Author; Date = [string]$entry.Date; FileDescription = [string]$fileText }
        }
        return [pscustomobject]@{ Map = $map; Error = '' }
    } catch {
        return [pscustomobject]@{ Map = $map; Error = [string]$_.Exception.Message }
    } finally {
        if (Test-Path -LiteralPath $tmp) { try { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue } catch { } }
    }
}

function Get-BranchListing {
    <#
    .SYNOPSIS
      Complete listing for the GUIs/terminal (v0.0030): local branches and
      remote branches enriched with automatic commit summaries, descriptions
      (note > PR marker > file > PR title > commit subject), and GitHub PR info
      when available.  Local branches and notes always work; remote metadata /
      PR failures are reported in RemoteError / PrError and never throw.
      Returns {RepoUrl, BranchRepo, BranchRepoExists, Local, Remote, RemoteError,
      PrError}.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [string]$RepoUrl = '',
        [string]$GhExe = 'gh',
        [string]$PrRepoSlug = ''
    )
    $state = Get-BranchRepositoryState -GitExe $GitExe -BranchRepoPath $BranchRepoPath
    $local = @()
    $branchRepoExists = ($state -eq 'valid')
    if ($branchRepoExists) { $local = @(Get-LocalBranches -GitExe $GitExe -BranchRepoPath $BranchRepoPath) }
    $remote = @()
    $remoteError = ''
    if ($RepoUrl) {
        try { $remote = @(Get-RemoteBranches -GitExe $GitExe -RepoUrl $RepoUrl) }
        catch { $remoteError = [string]$_.Exception.Message; $remote = @() }
    } else {
        $remoteError = 'the source repository URL is empty'
    }
    # GitHub PR info (optional; never fatal).
    $slug = ''
    if ($PrRepoSlug) { $slug = ([string]$PrRepoSlug).Trim() }
    elseif ($RepoUrl) { $slug = Get-GitHubRepoSlug -RepoUrl $RepoUrl }
    $prError = ''
    $prMap = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    if ($slug) {
        try {
            $prResult = Get-GitHubPullRequestMap -GhExe $GhExe -Slug $slug
            $prMap = $prResult.Map
            $prError = [string]$prResult.Error
        } catch { $prError = [string]$_.Exception.Message }
    }
    # Remote metadata + optional description files.
    $metaMap = @{}
    if (@($remote).Count -gt 0) {
        try {
            $metaResult = Get-RemoteBranchMetadata -GitExe $GitExe -RepoUrl $RepoUrl
            $metaMap = $metaResult.Map
            if ([string]$metaResult.Error) {
                if ($remoteError) { $remoteError = $remoteError + '; ' + [string]$metaResult.Error } else { $remoteError = [string]$metaResult.Error }
            }
        } catch {
            if ($remoteError) { $remoteError = $remoteError + '; ' + [string]$_.Exception.Message } else { $remoteError = [string]$_.Exception.Message }
        }
    }
    $remoteNotes = @{}
    if ($branchRepoExists) {
        $remoteNotes = Get-BranchConfigValueMap -GitExe $GitExe -WorkingDirectory $BranchRepoPath -Pattern '^m2tw-remote\..*\.description$' -KeyPrefix 'm2tw-remote.' -KeySuffix '.description'
    }
    $remoteEnriched = @()
    foreach ($entry in @($remote)) {
        $name = [string]$entry.Name
        $subject = ''
        $author = ''
        $date = ''
        $fileText = ''
        if ($metaMap.ContainsKey($name)) {
            $meta = $metaMap[$name]
            $subject = [string]$meta.Subject
            $author = [string]$meta.Author
            $date = [string]$meta.Date
            $fileText = [string]$meta.FileDescription
        }
        $note = Get-BranchMapValue -Map $remoteNotes -Name $name
        $pr = $null
        if ($prMap.ContainsKey($name)) { $pr = $prMap[$name] }
        $marker = ''
        $prTitle = ''
        if ($pr) { $marker = [string]$pr.branch_description; $prTitle = [string]$pr.title }
        $choice = Select-BranchDescription -Note $note -PrMarker $marker -File $fileText -PrTitle $prTitle -Subject $subject
        $prOut = $null
        if ($pr) {
            $prOut = [pscustomobject]@{
                number = [int]$pr.number
                title = [string]$pr.title
                state = [string]$pr.state
                is_draft = [bool]$pr.is_draft
                url = [string]$pr.url
                branch_description = [string]$pr.branch_description
            }
        }
        $remoteEnriched += [pscustomobject]@{
            Name = $name
            Commit = [string]$entry.Commit
            Short = [string]$entry.Short
            Subject = $subject
            Author = $author
            Date = $date
            Note = [string]$note
            Description = [string]$choice.Description
            DescriptionSource = [string]$choice.Source
            DescriptionFile = $(if ($fileText) { $script:BranchDescriptionFilePath } else { '' })
            Pr = $prOut
        }
    }
    return [pscustomobject]@{
        RepoUrl = $RepoUrl
        BranchRepo = $BranchRepoPath
        BranchRepoExists = $branchRepoExists
        Local = @($local)
        Remote = @($remoteEnriched)
        RemoteError = $remoteError
        PrError = $prError
    }
}

function Set-BranchDescriptionNote {
    <#
    .SYNOPSIS
      Sets or clears the local description note for a branch (empty Description
      clears it): local branch -> git config branch.<name>.description; remote
      branch -> git config m2tw-remote.<name>.description (a local-only note,
      nothing is pushed).  Returns {Name, Remote, Description, Cleared}.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$GitExe,
        [Parameter(Mandatory = $true)][string]$BranchRepoPath,
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$Description = '',
        [switch]$Remote
    )
    $branchName = ([string]$Name).Trim()
    if (-not (Test-BranchNameValid -Name $branchName)) {
        throw (New-BranchException -Message ("invalid branch name: $branchName") -Code 2)
    }
    $note = ([string]$Description).Trim()
    $note = ($note -replace "`r?`n", ' ').Trim()
    if ($note.Length -gt 4000) { $note = $note.Substring(0, 4000) }
    return (Invoke-WithBranchLock -BranchRepoPath $BranchRepoPath -ScriptBlock {
            if (-not $Remote) {
                if ((Get-BranchRepositoryState -GitExe $GitExe -BranchRepoPath $BranchRepoPath) -ne 'valid') {
                    throw (New-BranchException -Message ("local branch '$branchName' does not exist (no local branch repository at $BranchRepoPath)") -Code 2 -Hints @('Create the branch first, or check BranchRepoPath (Branches tab).'))
                }
                $local = @(Get-LocalBranches -GitExe $GitExe -BranchRepoPath $BranchRepoPath)
                $match = @($local | Where-Object { [string]::Equals([string]$_.Name, $branchName, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1)
                if ($match.Count -eq 0) {
                    throw (New-BranchException -Message ("local branch '$branchName' does not exist in $BranchRepoPath") -Code 2 -Hints @('Create the branch first, then set its description.'))
                }
                $branchName = [string]$match[0].Name
                $key = ('branch.{0}.description' -f $branchName)
            } else {
                [void](Initialize-BranchRepository -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl '')
                $key = ('m2tw-remote.{0}.description' -f $branchName)
            }
            if ($note) {
                $set = Invoke-BranchGit -GitExe $GitExe -Arguments @('config', '--replace-all', $key, $note) -WorkingDirectory $BranchRepoPath
                if ($set.ExitCode -ne 0) {
                    throw (New-BranchException -Message ("cannot save the description for branch '$branchName'") -Code 4 -Hints @(Get-BranchGitHintLines -Text $set.Text))
                }
            } else {
                [void](Invoke-BranchGit -GitExe $GitExe -Arguments @('config', '--unset-all', $key) -WorkingDirectory $BranchRepoPath)
            }
            return [pscustomobject]@{ Name = $branchName; Remote = [bool]$Remote; Description = $note; Cleared = (-not [bool]$note) }
        })
}
