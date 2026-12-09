<#
.SYNOPSIS
  Seed or update the guest build repository from a git bundle produced by
  rex-import-source.sh on the Linux host.

.DESCRIPTION
  - verifies the bundle SHA-256 and git integrity;
  - initialises F:\m2tw as a repo if it has no .git;
  - removes remotes and credential helpers;
  - fetches the bundle's ref (-Ref, default 2022), resets the worktree, and cleans untracked
    (non-ignored) files while preserving build caches;
  - verifies the checked-out commit and that the worktree is clean;
  - writes F:\m2tw-ci\state\guest-head.json.

  Exit codes: 0 ok, 2 usage, 3 preflight, 6 bundle/apply failure.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$BundlePath,
    [Parameter(Mandatory = $true)][string]$ExpectedSha256,
    [Parameter(Mandatory = $true)][string]$Commit,
    [string]$RepoPath = 'F:\m2tw',
    [string]$PipelineRoot = 'F:\m2tw-ci',
    [string]$Ref = '2022'
)

$ErrorActionPreference = 'Stop'
$script:LogDir = Join-Path $PipelineRoot 'logs'
$script:StateDir = Join-Path $PipelineRoot 'state'
$script:Git = 'C:\Program Files\Git\cmd\git.exe'

function Write-Step {
    param([string]$Message)
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    Write-Host "[$stamp] $Message"
}

function Fail {
    param([string]$Message, [int]$Code = 6)
    Write-Host "ERROR: $Message"
    exit $Code
}

function Invoke-Git {
    param([string[]]$GitArgs, [switch]$AllowFailure)
    # Native stderr must not become a terminating error under EAP=Stop.
    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $script:Git @GitArgs 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousEap
    }
    if ($code -ne 0 -and -not $AllowFailure) {
        $text = ($output | Out-String).Trim()
        throw "git $($GitArgs -join ' ') failed (exit $code): $text"
    }
    return @{ ExitCode = $code; Output = $output }
}

# ---------------------------------------------------------------------------
# validate inputs and environment
# ---------------------------------------------------------------------------
try {
    if (-not (Test-Path -LiteralPath $BundlePath)) { Fail "bundle not found: $BundlePath" 3 }
    if ($Commit -notmatch '^[0-9a-f]{40}$') { Fail "commit must be a 40-character lowercase hex SHA" 2 }
    if (-not (Test-Path -LiteralPath $script:Git)) {
        $fromPath = Get-Command git.exe -ErrorAction SilentlyContinue
        if ($fromPath) { $script:Git = $fromPath.Source } else { Fail 'Git for Windows not found' 3 }
    }
    if (-not (Test-Path -LiteralPath $script:LogDir)) { New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null }
    if (-not (Test-Path -LiteralPath $script:StateDir)) { New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null }

    Write-Step "validating bundle: $BundlePath"
    $actualSha = (Get-FileHash -LiteralPath $BundlePath -Algorithm SHA256).Hash.ToLower()
    if ($actualSha -ne $ExpectedSha256.ToLower()) {
        Fail "bundle SHA-256 mismatch: expected $ExpectedSha256, got $actualSha" 6
    }
    Write-Step "bundle SHA-256 ok: $actualSha"

} catch {
    Fail $_.Exception.Message 6
}

# ---------------------------------------------------------------------------
# prepare repository
# ---------------------------------------------------------------------------
try {
    if (-not (Test-Path -LiteralPath $RepoPath)) {
        New-Item -ItemType Directory -Path $RepoPath -Force | Out-Null
        Write-Step "created repo directory: $RepoPath"
    }

    $inside = Invoke-Git -GitArgs @('-C', $RepoPath, 'rev-parse', '--is-inside-work-tree') -AllowFailure
    if ($inside.ExitCode -ne 0) {
        Write-Step 'initialising git repository in the existing tree'
        $previousEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $init = & $script:Git init -b $Ref $RepoPath 2>&1
            $initCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $previousEap
        }
        if ($initCode -ne 0) { Fail ("git init failed: " + (($init | Out-String).Trim())) 6 }
    } else {
        Write-Step 'existing git repository detected'
    }

    Invoke-Git -GitArgs @('-C', $RepoPath, 'config', 'core.autocrlf', 'false') | Out-Null
    Invoke-Git -GitArgs @('-C', $RepoPath, 'config', 'core.longpaths', 'true') | Out-Null
    Invoke-Git -GitArgs @('-C', $RepoPath, 'config', 'user.name', 'REX Pipeline') | Out-Null
    Invoke-Git -GitArgs @('-C', $RepoPath, 'config', 'user.email', 'pipeline@localhost') | Out-Null
    Invoke-Git -GitArgs @('-C', $RepoPath, 'config', 'credential.helper', '') | Out-Null

    # No remotes: the guest never contacts GitHub.
    $remotes = (Invoke-Git -GitArgs @('-C', $RepoPath, 'remote')).Output
    foreach ($remote in @($remotes)) {
        if ($remote -and $remote.Trim()) {
            Invoke-Git -GitArgs @('-C', $RepoPath, 'remote', 'remove', $remote.Trim()) | Out-Null
            Write-Step "removed remote: $($remote.Trim())"
        }
    }

    # Keep the local build wrapper out of status/clean.
    $excludeDir = Join-Path $RepoPath '.git\info'
    if (-not (Test-Path -LiteralPath $excludeDir)) { New-Item -ItemType Directory -Path $excludeDir -Force | Out-Null }
    $excludeFile = Join-Path $excludeDir 'exclude'
    $excluded = @()
    if (Test-Path -LiteralPath $excludeFile) { $excluded = @(Get-Content -LiteralPath $excludeFile) }
    foreach ($name in @('build-rex-m2ex.cmd')) {
        if ($excluded -notcontains $name) {
            Add-Content -LiteralPath $excludeFile -Value $name -Encoding ASCII
        }
    }

    # git bundle verify needs repository context (and, for a delta, the base commits).
    Write-Step 'verifying bundle integrity against the local repository'
    $verify = Invoke-Git -GitArgs @('-C', $RepoPath, 'bundle', 'verify', $BundlePath) -AllowFailure
    if ($verify.ExitCode -ne 0) {
        Fail ("git bundle verify failed: " + (($verify.Output | Out-String).Trim())) 6
    }
    $heads = (Invoke-Git -GitArgs @('-C', $RepoPath, 'bundle', 'list-heads', $BundlePath)).Output
    $headText = ($heads | Out-String).Trim()
    if ($headText -notmatch [regex]::Escape($Commit)) {
        Fail "bundle does not advertise commit $Commit. Heads: $headText" 6
    }
    Write-Step 'bundle integrity and head ok'

    Write-Step "fetching $Ref from bundle"
    Invoke-Git -GitArgs @('-C', $RepoPath, 'fetch', '--no-tags', $BundlePath, "refs/heads/$Ref") | Out-Null
    $fetched = (Invoke-Git -GitArgs @('-C', $RepoPath, 'rev-parse', 'FETCH_HEAD')).Output | Out-String
    $fetched = $fetched.Trim()
    if ($fetched -ne $Commit) {
        Fail "bundle fetched commit $fetched, expected $Commit" 6
    }

    Write-Step 'resetting worktree to the fetched commit'
    Invoke-Git -GitArgs @('-C', $RepoPath, 'update-ref', "refs/heads/$Ref", $Commit) | Out-Null
    Invoke-Git -GitArgs @('-C', $RepoPath, 'symbolic-ref', 'HEAD', "refs/heads/$Ref") | Out-Null
    Invoke-Git -GitArgs @('-C', $RepoPath, 'reset', '--hard', 'HEAD') | Out-Null
    Invoke-Git -GitArgs @('-C', $RepoPath, 'clean', '-fd') | Out-Null

    $head = (Invoke-Git -GitArgs @('-C', $RepoPath, 'rev-parse', 'HEAD')).Output | Out-String
    $head = $head.Trim()
    if ($head -ne $Commit) { Fail "HEAD is $head, expected $Commit" 6 }

    $status = (Invoke-Git -GitArgs @('-C', $RepoPath, 'status', '--porcelain')).Output | Out-String
    if ($status.Trim() -ne '') {
        Fail ("worktree is not clean after apply:`n" + $status.Trim()) 6
    }
    $remotesAfter = (Invoke-Git -GitArgs @('-C', $RepoPath, 'remote')).Output | Out-String
    if ($remotesAfter.Trim() -ne '') {
        Fail ("remotes remain after apply: " + $remotesAfter.Trim()) 6
    }

    $caches = [ordered]@{
        bin             = (Test-Path -LiteralPath (Join-Path $RepoPath 'bin'))
        obj             = (Test-Path -LiteralPath (Join-Path $RepoPath 'obj'))
        packages        = (Test-Path -LiteralPath (Join-Path $RepoPath 'packages'))
        vcpkg_installed = (Test-Path -LiteralPath (Join-Path $RepoPath 'vcpkg_installed'))
    }

    $state = [ordered]@{
        schema = 1
        updated_utc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        repo_path = $RepoPath
        ref = $Ref
        head = $Commit
        bundle_path = $BundlePath
        bundle_sha256 = $actualSha
        status = 'clean'
        remotes = @()
        caches_preserved = $caches
        git_version = ((& $script:Git --version) | Out-String).Trim()
    }
    $statePath = Join-Path $script:StateDir 'guest-head.json'
    ($state | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $statePath -Encoding UTF8

    Write-Step "apply complete: HEAD=$Commit clean=true"
    Write-Host "GUEST_HEAD=$Commit"
    Write-Host "GUEST_STATE=$statePath"
    exit 0
} catch {
    Fail $_.Exception.Message 6
}
