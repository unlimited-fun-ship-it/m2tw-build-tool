# BranchOps.ps1 - command-line wrapper around Branches.ps1 (v0.0028; remote operations v0.0029).
#
# Used by the Windows Build Manager (Branches tab -> create / merge, streamed
# into the log) and usable directly from a terminal:
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File windows\lib\BranchOps.ps1 `
#       -Operation list -BranchRepoPath F:\m2tw-branches -RepoUrl https://github.com/<owner>/<game-repo>.git
#   powershell ... -File windows\lib\BranchOps.ps1 -Operation create `
#       -Name integration -Base 2022 -Merge origin/feature-a,origin/feature-b ...
#   powershell ... -File windows\lib\BranchOps.ps1 -Operation merge `
#       -Target integration -Merge origin/feature-c ...
#   powershell ... -File windows\lib\BranchOps.ps1 -Operation push -Name my-fix ...
#   powershell ... -File windows\lib\BranchOps.ps1 -Operation merge-remote `
#       -Target integration -Merge origin/feature-a,origin/feature-b ...
#   powershell ... -File windows\lib\BranchOps.ps1 -Operation create -Name integration `
#       -Base 2022 -Merge origin/feature-a -Push ...
#
# list/create/merge never push.  Remote writing operations (push, merge-remote,
# create -Push) are fast-forward only and never force-push: push creates a
# missing remote branch or fast-forwards an existing one (it refuses when the
# remote has commits the local branch does not); merge-remote merges remote
# branches into a remote target and pushes only that branch, restoring the
# local target and leaving the remote unchanged on any failure.
# Exit codes: 0 ok, 2 usage/validation, 4 fetch/merge/push, 75 another branch
# operation is running.

[CmdletBinding()]
param(
    # Deliberately not Mandatory/ValidateSet: an unknown/missing -Operation must
    # exit with the usage code 2 (handled below), not with a PowerShell
    # parameter-binding error (exit 1).
    [string]$Operation = '',
    [string]$GitExe = 'git',
    [string]$BranchRepoPath = '',
    [string]$RepoUrl = '',
    [string]$Name = '',
    [string]$Base = '2022',
    [string[]]$Merge = @(),
    [string]$Target = '',
    # create: also upload the new local branch (creates the remote branch).
    [switch]$Push,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Branches.ps1')

function Get-BranchOpsMergeList {
    param([string[]]$Values = @())
    $list = @()
    foreach ($item in @($Values)) {
        foreach ($part in @(([string]$item) -split ',')) {
            $trimmed = ([string]$part).Trim()
            if ($trimmed) { $list += $trimmed }
        }
    }
    return $list
}

function Write-BranchOpsLine {
    param([string]$Text = '')
    Write-Host $Text
}

function Write-BranchOpsHints {
    param($Exception)
    try {
        if ($Exception.Data -and $Exception.Data.Contains('Hints')) {
            foreach ($hint in @($Exception.Data['Hints'])) {
                if ($hint) { Write-BranchOpsLine ('  - ' + [string]$hint) }
            }
        }
    } catch { }
}

function Format-BranchOpsShort {
    param([string]$Hash)
    if (-not $Hash) { return 'unknown' }
    if ($Hash.Length -le 12) { return $Hash }
    return $Hash.Substring(0, 12)
}

function Write-BranchOpsCreateOutput {
    param($Result, [switch]$SkipLocalOnly)
    $baseShort = [string]$Result.BaseCommit
    if ($baseShort.Length -gt 8) { $baseShort = $baseShort.Substring(0, 8) }
    Write-BranchOpsLine ("created local branch '{0}' at {1} (base: {2} {3} @ {4})" -f $Result.Name, (Format-BranchOpsShort $Result.Tip), $Result.BaseKind, $Result.Base, $baseShort)
    foreach ($warning in @($Result.Warnings)) {
        if ($warning) { Write-BranchOpsLine ('warning: ' + [string]$warning) }
    }
    $merged = @($Result.Merged)
    $upToDate = @($Result.UpToDate)
    foreach ($source in $merged) { Write-BranchOpsLine ("source '{0}': merged" -f $source) }
    foreach ($source in $upToDate) { Write-BranchOpsLine ("source '{0}': already up to date" -f $source) }
    if (($merged.Count + $upToDate.Count) -gt 0) {
        Write-BranchOpsLine ("merged {0} source(s) into new branch '{1}' ({2} already up to date)" -f $merged.Count, $Result.Name, $upToDate.Count)
        if ($merged.Count -gt 0) { Write-BranchOpsLine ('  merged: ' + ($merged -join ' ')) }
        if ($upToDate.Count -gt 0) { Write-BranchOpsLine ('  already up to date: ' + ($upToDate -join ' ')) }
        $tipShort = Format-BranchOpsShort $Result.Tip
        if ($Result.OldTip -and $Result.OldTip -ne $Result.Tip) {
            Write-BranchOpsLine ("new tip: {0} (was {1})" -f $tipShort, (Format-BranchOpsShort $Result.OldTip))
        } else {
            Write-BranchOpsLine ("new tip: {0} (unchanged; sources were already merged)" -f $tipShort)
        }
    }
    if (-not $SkipLocalOnly) {
        Write-BranchOpsLine 'local only: nothing was pushed. Build it in the M2TW Build Manager (Build tab branch list) or with BranchOps.ps1.'
    }
}

function Write-BranchOpsMergeOutput {
    param($Result)
    $merged = @($Result.Merged)
    $upToDate = @($Result.UpToDate)
    foreach ($source in $merged) { Write-BranchOpsLine ("source '{0}': merged" -f $source) }
    foreach ($source in $upToDate) { Write-BranchOpsLine ("source '{0}': already up to date" -f $source) }
    Write-BranchOpsLine ("merged {0} source(s) into local branch '{1}' ({2} already up to date)" -f $merged.Count, $Result.Target, $upToDate.Count)
    if ($merged.Count -gt 0) { Write-BranchOpsLine ('  merged: ' + ($merged -join ' ')) }
    if ($upToDate.Count -gt 0) { Write-BranchOpsLine ('  already up to date: ' + ($upToDate -join ' ')) }
    Write-BranchOpsLine ("new tip: {0} (was {1})" -f (Format-BranchOpsShort $Result.NewTip), (Format-BranchOpsShort $Result.OldTip))
    Write-BranchOpsLine 'local only: nothing was pushed. Build it in the M2TW Build Manager (Build tab branch list) or with BranchOps.ps1.'
}

function Write-BranchOpsPushOutput {
    param($Result)
    if ([bool]$Result.Created) {
        Write-BranchOpsLine ("created remote branch '{0}' at {1} (pushed local branch '{2}')" -f $Result.RemoteName, (Format-BranchOpsShort $Result.NewTip), $Result.Name)
    } elseif ([bool]$Result.UpToDate) {
        Write-BranchOpsLine ("remote branch '{0}' is already up to date at {1}" -f $Result.RemoteName, (Format-BranchOpsShort $Result.NewTip))
    } else {
        Write-BranchOpsLine ("pushed local branch '{0}' to remote: {1} -> {2}" -f $Result.Name, (Format-BranchOpsShort $Result.OldRemoteTip), (Format-BranchOpsShort $Result.NewTip))
    }
}

function Write-BranchOpsRemoteMergeOutput {
    param($Result)
    $merged = @($Result.Merged)
    $upToDate = @($Result.UpToDate)
    foreach ($source in $merged) { Write-BranchOpsLine ("source '{0}': merged" -f $source) }
    foreach ($source in $upToDate) { Write-BranchOpsLine ("source '{0}': already up to date" -f $source) }
    Write-BranchOpsLine ("merged {0} source(s) into remote branch '{1}' ({2} already up to date)" -f $merged.Count, $Result.Target, $upToDate.Count)
    if ($merged.Count -gt 0) { Write-BranchOpsLine ('  merged: ' + ($merged -join ' ')) }
    if ($upToDate.Count -gt 0) { Write-BranchOpsLine ('  already up to date: ' + ($upToDate -join ' ')) }
    if ($Result.OldRemoteTip -ne $Result.NewRemoteTip) {
        Write-BranchOpsLine ("remote branch '{0}' updated: {1} -> {2}" -f $Result.Target, (Format-BranchOpsShort $Result.OldRemoteTip), (Format-BranchOpsShort $Result.NewRemoteTip))
    } else {
        Write-BranchOpsLine ("remote branch '{0}' is already up to date at {1}" -f $Result.Target, (Format-BranchOpsShort $Result.NewRemoteTip))
    }
    Write-BranchOpsLine ("local branch '{0}' now at {1}" -f $Result.LocalName, (Format-BranchOpsShort $Result.LocalTip))
    Write-BranchOpsLine ("only remote branch '{0}' was pushed (nothing else was changed)." -f $Result.Target)
}

try {
    if (@('list', 'create', 'merge', 'push', 'merge-remote') -notcontains $Operation) {
        throw (New-BranchException -Message ("unknown -Operation: '" + [string]$Operation + "'") -Code 2 -Hints @('Use -Operation list, create, merge, push or merge-remote.'))
    }
    if (-not $BranchRepoPath) {
        throw (New-BranchException -Message 'BranchRepoPath is empty' -Code 2 -Hints @('Pass -BranchRepoPath <path> (the tool-managed bare local branch repository).'))
    }
    $mergeList = @(Get-BranchOpsMergeList -Values $Merge)
    switch ($Operation) {
        'list' {
            $state = Get-BranchRepositoryState -GitExe $GitExe -BranchRepoPath $BranchRepoPath
            if ($state -eq 'unreadable') {
                throw (New-BranchException -Message ("the local branch repository is not readable: $BranchRepoPath (permission denied or access denied)") -Code 4 -Hints @('Fix the directory permissions/ACL or set BranchRepoPath to a readable path.'))
            }
            if ($state -eq 'invalid') {
                throw (New-BranchException -Message ("the local branch repository path exists but is not a bare git repository: $BranchRepoPath") -Code 4 -Hints @(
                        'It must be the tool-managed BARE repo (default: <drive>\m2tw-branches).',
                        'Move the existing path away or set BranchRepoPath to a new directory.'
                    ))
            }
            $inventory = Get-BranchInventory -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl
            $remoteError = [string]$inventory.RemoteError
            if ($Json) {
                $localItems = @()
                foreach ($entry in @($inventory.Local)) {
                    $localItems += [ordered]@{
                        name = [string]$entry.Name
                        commit = [string]$entry.Commit
                        short = [string]$entry.Short
                        subject = [string]$entry.Subject
                    }
                }
                $remoteItems = @()
                foreach ($entry in @($inventory.Remote)) {
                    $remoteItems += [ordered]@{
                        name = [string]$entry.Name
                        commit = [string]$entry.Commit
                        short = [string]$entry.Short
                    }
                }
                $payload = [ordered]@{
                    repo_url = $RepoUrl
                    branch_repo = $BranchRepoPath
                    branch_repo_exists = [bool]$inventory.BranchRepoExists
                    local = @($localItems)
                    remote = @($remoteItems)
                    remote_error = $remoteError
                }
                Write-Output ($payload | ConvertTo-Json -Depth 6)
            } else {
                Write-BranchOpsLine ('Local branches (local only; in {0}):' -f $BranchRepoPath)
                if (@($inventory.Local).Count -gt 0) {
                    foreach ($entry in @($inventory.Local)) {
                        Write-BranchOpsLine ("  {0,-28} {1}  {2}" -f [string]$entry.Name, [string]$entry.Short, [string]$entry.Subject)
                    }
                } else {
                    Write-BranchOpsLine '  (none)'
                }
                Write-BranchOpsLine ''
                Write-BranchOpsLine ('Remote branches ({0}):' -f $RepoUrl)
                if (@($inventory.Remote).Count -gt 0) {
                    foreach ($entry in @($inventory.Remote)) {
                        Write-BranchOpsLine ("  {0,-28} {1}" -f [string]$entry.Name, [string]$entry.Short)
                    }
                } elseif ($remoteError) {
                    Write-BranchOpsLine ('  (unavailable: ' + $remoteError + ')')
                } else {
                    Write-BranchOpsLine '  (none)'
                }
                if ($remoteError) {
                    Write-BranchOpsLine ''
                    Write-BranchOpsLine ('warning: could not list remote branches: ' + $remoteError)
                }
            }
            exit 0
        }
        'create' {
            if (-not $Name) {
                throw (New-BranchException -Message 'no new branch name was given' -Code 2 -Hints @('Pass -Name <new-branch>.'))
            }
            if (-not $Base) { $Base = '2022' }
            $result = New-LocalBranchWithMerge -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl -Name $Name -From $Base -Sources @($mergeList)
            if (-not $Push) {
                if ($Json) {
                    $payload = [ordered]@{
                        operation = 'create'
                        name = [string]$result.Name
                        base = [string]$result.Base
                        base_kind = [string]$result.BaseKind
                        base_commit = [string]$result.BaseCommit
                        old_tip = [string]$result.OldTip
                        tip = [string]$result.Tip
                        merged = @($result.Merged)
                        up_to_date = @($result.UpToDate)
                        warnings = @($result.Warnings)
                    }
                    Write-Output ($payload | ConvertTo-Json -Depth 6)
                } else {
                    Write-BranchOpsCreateOutput -Result $result
                }
                exit 0
            }
            # -Push: print the local create output first, then upload.  If the
            # upload fails the local branch is kept and the remote is unchanged.
            if (-not $Json) { Write-BranchOpsCreateOutput -Result $result -SkipLocalOnly }
            try {
                $pushResult = Push-LocalBranch -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl -Name $result.Name
            } catch {
                $exception = $_.Exception
                $code = 4
                try { if ($exception.Data -and $exception.Data.Contains('ExitCode')) { $code = [int]$exception.Data['ExitCode'] } } catch { $code = 4 }
                Write-Host ("ERROR: local branch '{0}' was created locally, but the push failed; the remote branch was not created/changed" -f $result.Name)
                Write-Host ('  - ' + [string]$exception.Message)
                Write-BranchOpsHints -Exception $exception
                exit $code
            }
            if ($Json) {
                $payload = [ordered]@{
                    operation = 'create'
                    name = [string]$result.Name
                    base = [string]$result.Base
                    base_kind = [string]$result.BaseKind
                    base_commit = [string]$result.BaseCommit
                    old_tip = [string]$result.OldTip
                    tip = [string]$result.Tip
                    merged = @($result.Merged)
                    up_to_date = @($result.UpToDate)
                    warnings = @($result.Warnings)
                    push = [ordered]@{
                        name = [string]$pushResult.Name
                        remote_name = [string]$pushResult.RemoteName
                        remote_url = [string]$pushResult.RemoteUrl
                        created = [bool]$pushResult.Created
                        up_to_date = [bool]$pushResult.UpToDate
                        old_remote_tip = [string]$pushResult.OldRemoteTip
                        new_tip = [string]$pushResult.NewTip
                    }
                }
                Write-Output ($payload | ConvertTo-Json -Depth 6)
            } else {
                Write-BranchOpsPushOutput -Result $pushResult
            }
            exit 0
        }
        'merge' {
            if (-not $Target) {
                throw (New-BranchException -Message 'no target local branch was given' -Code 2 -Hints @('Pass -Target <local-branch>.'))
            }
            if ($mergeList.Count -eq 0) {
                throw (New-BranchException -Message 'no source branch was given to merge' -Code 2 -Hints @('Pass -Merge <source>[,<source>...].'))
            }
            $result = Merge-BranchesIntoLocal -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl -Target $Target -Sources @($mergeList)
            if ($Json) {
                $payload = [ordered]@{
                    operation = 'merge'
                    target = [string]$result.Target
                    old_tip = [string]$result.OldTip
                    new_tip = [string]$result.NewTip
                    merged = @($result.Merged)
                    up_to_date = @($result.UpToDate)
                }
                Write-Output ($payload | ConvertTo-Json -Depth 6)
            } else {
                Write-BranchOpsMergeOutput -Result $result
            }
            exit 0
        }
        'push' {
            if (-not $Name) {
                throw (New-BranchException -Message 'no local branch was given to upload' -Code 2 -Hints @('Pass -Name <local-branch>.'))
            }
            $result = Push-LocalBranch -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl -Name $Name
            if ($Json) {
                $payload = [ordered]@{
                    operation = 'push'
                    name = [string]$result.Name
                    remote_name = [string]$result.RemoteName
                    remote_url = [string]$result.RemoteUrl
                    created = [bool]$result.Created
                    up_to_date = [bool]$result.UpToDate
                    old_remote_tip = [string]$result.OldRemoteTip
                    new_tip = [string]$result.NewTip
                }
                Write-Output ($payload | ConvertTo-Json -Depth 6)
            } else {
                Write-BranchOpsPushOutput -Result $result
            }
            exit 0
        }
        'merge-remote' {
            if (-not $Target) {
                throw (New-BranchException -Message 'no target remote branch was given' -Code 2 -Hints @('Pass -Target <remote-branch>.'))
            }
            if ($mergeList.Count -eq 0) {
                throw (New-BranchException -Message 'no source branch was given to merge' -Code 2 -Hints @('Pass -Merge <remote>[,<remote>...].'))
            }
            $result = Merge-RemoteBranches -GitExe $GitExe -BranchRepoPath $BranchRepoPath -RepoUrl $RepoUrl -Target $Target -Sources @($mergeList)
            if ($Json) {
                $payload = [ordered]@{
                    operation = 'merge_remote'
                    target = [string]$result.Target
                    remote_url = [string]$result.RemoteUrl
                    old_remote_tip = [string]$result.OldRemoteTip
                    new_remote_tip = [string]$result.NewRemoteTip
                    old_local_tip = [string]$result.OldLocalTip
                    local_tip = [string]$result.LocalTip
                    local_name = [string]$result.LocalName
                    created_local = [bool]$result.CreatedLocal
                    merged = @($result.Merged)
                    up_to_date = @($result.UpToDate)
                }
                Write-Output ($payload | ConvertTo-Json -Depth 6)
            } else {
                Write-BranchOpsRemoteMergeOutput -Result $result
            }
            exit 0
        }
    }
} catch {
    $exception = $_.Exception
    $code = 4
    try {
        if ($exception.Data -and $exception.Data.Contains('ExitCode')) { $code = [int]$exception.Data['ExitCode'] }
    } catch { $code = 4 }
    Write-Host ('ERROR: ' + [string]$exception.Message)
    Write-BranchOpsHints -Exception $exception
    exit $code
}
