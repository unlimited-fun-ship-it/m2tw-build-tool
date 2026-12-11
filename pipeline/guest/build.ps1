<#
.SYNOPSIS
  Build REX and/or M2EX in the guest and package the requested artifacts.

.DESCRIPTION
  Assumes apply-bundle.ps1 has already seeded F:\m2tw to the requested commit.
  Preflight verifies the repo/commit/toolchain and then:
    * builds directly with MSBuild: the NvTriStrip and BaseClasses prerequisites
      first, then the full solution with /m (the manual
      build-guide/build-rex-m2ex.cmd helper is only the fallback for hand-run
      builds and is not used by this pipeline);
    * packages Debug/Release/Retail via the repo's build.py (REX.7z / M2EX.7z)
      when Python 3 + 7-Zip are available (native archive fallback otherwise),
      and always packages Fast/Bench with the native zip packager because
      upstream build.py cannot select those configurations;
    * verifies git_version.h, executables, packages, and writes
      manifest.json / SHA256SUMS / result.json into the outbox.

  Supported configurations (upstream docs/HOW_COMPILE.md matrix): Fast, Debug,
  Release, Bench and Retail. Fast/Bench are development configurations that
  upstream build.py cannot select, so Auto package mode resolves them to the
  tool's native zip packager (the host pipeline then forces --format zip).
  The clang configurations (Debug-san, Bench-clang, Retail-clang) are not
  supported and are rejected upstream of this script.

  Before building, missing dependencies are repaired: vcpkg is bootstrapped with
  up to 3 attempts (30 s apart) when its cache is incomplete, and packages.config
  NuGet packages are restored with nuget.exe or with
  msbuild /t:Restore /p:RestorePackagesConfig=true.

  A failed full-solution build is retried after deleting stale generated unity
  bundles (C1083 on unity_*.cpp), at most twice per solution.

  If the Preview MSVC toolset marker is absent the script records and uses the
  stable v145 toolset fallback (pass -RequirePreviewToolset to fail instead).

  Exit codes: 0 ok, 2 usage, 3 preflight, 7 build, 8 package.

.PARAMETER KitCmdSource
  Deprecated and unused: kept for command-line compatibility with older callers
  that passed the legacy manual build-guide/build-rex-m2ex.cmd path. The direct
  MSBuild flow does not read this value.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$RunId,
    [ValidateSet('Fast', 'Debug', 'Release', 'Bench', 'Retail')][string]$Config = 'Release',
    [ValidateSet('all', 'romans', 'medieval2', 'rex', 'm2ex', 'rtw', 'm2')][string]$Target = 'all',
    [Parameter(Mandatory = $true)][string]$Commit,
    [ValidateSet('Auto', 'BuildPy', 'Native')][string]$PackageMode = 'Auto',
    [switch]$PreflightOnly,
    [switch]$RequirePreviewToolset,
    [switch]$NoPackage,
    [switch]$IncludeSymbols,
    [string]$RepoPath = 'F:\m2tw',
    [string]$PipelineRoot = 'F:\m2tw-ci',
    [string]$ToolsDir = 'F:\tools',
    # Deprecated/unused: accepted for compatibility with older callers that pass
    # the legacy manual build-guide/build-rex-m2ex.cmd path; not read anywhere.
    [string]$KitCmdSource = 'E:\build-rex-m2ex.cmd'
)

$ErrorActionPreference = 'Stop'

$script:LogDir = Join-Path $PipelineRoot 'logs'
$script:StateDir = Join-Path $PipelineRoot 'state'
$script:OutboxRoot = Join-Path $PipelineRoot 'outbox'
$script:Outbox = Join-Path $script:OutboxRoot $RunId
$script:BuildLog = Join-Path $script:LogDir "$RunId-build.log"
$script:Git = 'C:\Program Files\Git\cmd\git.exe'
$script:SevenZip = 'C:\Program Files\7-Zip\7z.exe'
$script:Vswhere = 'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe'
$script:LockStream = $null
$script:FailCode = 1
$script:Preflight = [ordered]@{}
$script:Artifacts = @()
$script:Solutions = @()
$script:UnityRecovery = @()
$script:BuildSeconds = 0
$script:MaxUnityRecoveryAttempts = 2

# Matches obj\<solution>\...\unity_*.cpp path fragments inside a build log line.
# The log path prefix before "obj" is ignored on purpose: every returned
# directory is reconstructed under the validated <RepoPath>\obj\<Solution> root,
# so an absolute or relative log path can never make a cleanup escape the root.
$script:StaleUnityPathPattern = '(?i)(?:^|[\\/])obj[\\/]+(?<solution>[^\\/\s"''<>|]+)[\\/]+(?<tail>[^\s"''<>|]*?unity_[^\s"''<>|]*\.cpp)'

function Write-Log {
    param([string]$Message)
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $line = "[$stamp] $Message"
    Write-Host $line
    try {
        if (-not (Test-Path -LiteralPath $script:LogDir)) {
            New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
        }
        Add-Content -LiteralPath $script:BuildLog -Value $line -Encoding UTF8
    } catch { }
}

function Fail {
    param([string]$Message, [int]$Code = 7)
    Write-Log "ERROR: $Message"
    $script:FailCode = $Code
    throw [System.InvalidOperationException]::new($Message)
}

function Invoke-Git {
    param([string[]]$GitArgs, [switch]$AllowFailure)
    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $script:Git @GitArgs 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousEap
    }
    if ($code -ne 0 -and -not $AllowFailure) {
        throw "git $($GitArgs -join ' ') failed (exit $code): $((($output | Out-String).Trim()))"
    }
    return @{ ExitCode = $code; Output = $output }
}

function Get-ToolVersion {
    param([string]$Exe, [string[]]$Arguments = @('--version'))
    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $Exe @Arguments 2>&1
        return (($out | Out-String).Trim() -split "`n")[0]
    } catch { return '' } finally { $ErrorActionPreference = $previousEap }
}

function Resolve-BuildTarget {
    switch ($Target) {
        'all' { return 'all' }
        'romans' { return 'romans' }
        'rex' { return 'romans' }
        'rtw' { return 'romans' }
        'medieval2' { return 'medieval2' }
        'm2ex' { return 'medieval2' }
        'm2' { return 'medieval2' }
        default { throw "unsupported target: $Target" }
    }
}

function Resolve-PyTarget {
    switch ($Target) {
        'all' { return 'all' }
        'romans' { return 'rtw' }
        'rex' { return 'rtw' }
        'rtw' { return 'rtw' }
        'medieval2' { return 'm2' }
        'm2ex' { return 'm2' }
        'm2' { return 'm2' }
        default { throw "unsupported target: $Target" }
    }
}

function Get-ExpectedGames {
    $buildTarget = Resolve-BuildTarget
    if ($buildTarget -eq 'all') { return @('REX', 'M2EX') }
    if ($buildTarget -eq 'romans') { return @('REX') }
    return @('M2EX')
}

function Test-DevBuildConfig {
    param([string]$ConfigName)
    # Fast and Bench are development configurations: upstream build.py has no
    # switch that selects them, so only the native zip packager can package them.
    return ($ConfigName -eq 'Fast' -or $ConfigName -eq 'Bench')
}

function Get-UnsupportedClangConfigMessage {
    param([string]$ConfigName = 'Debug-san')
    return ("configuration '$ConfigName' is not supported: the clang configurations " +
        '(Debug-san, Bench-clang, Retail-clang) need ClangCL + clang vcpkg triplets; ' +
        'they are not supported by this tool; see upstream docs/HOW_COMPILE.md')
}

function Get-UnsupportedBuildPyConfigMessage {
    param([string]$ConfigName)
    return ("configuration '$ConfigName' cannot use -PackageMode BuildPy: upstream build.py cannot " +
        'select the Fast/Bench configurations; use -PackageMode Native or Auto so the tool''s ' +
        "native zip packager produces the $ConfigName package")
}

function Get-EffectivePackageMode {
    param(
        [string]$ConfigName,
        [string]$RequestedMode,
        [switch]$NoPackageRequested,
        [switch]$PythonAvailable,
        [switch]$SevenZipAvailable
    )
    # Pure package-mode resolution used by Test-Preflight (no side effects).
    # Returns @{ mode; reason; error }: mode is the effective package mode,
    # reason explains it (logged), error is non-empty when the request is
    # invalid (preflight fail).
    if ($NoPackageRequested) {
        return [ordered]@{ mode = 'none'; reason = 'explicit -NoPackage'; error = '' }
    }
    $isDevConfig = Test-DevBuildConfig -ConfigName $ConfigName
    if ($RequestedMode -eq 'Auto') {
        if ($isDevConfig) {
            return [ordered]@{
                mode = 'native'
                reason = "$ConfigName cannot be selected by upstream build.py; using the native zip packager"
                error = ''
            }
        }
        if ($PythonAvailable -and $SevenZipAvailable) {
            return [ordered]@{ mode = 'build-py'; reason = 'Python 3 and 7-Zip available'; error = '' }
        }
        return [ordered]@{
            mode = 'native'
            reason = 'Python 3/7-Zip packaging not available; using the native archive fallback'
            error = ''
        }
    }
    if ($RequestedMode -eq 'BuildPy') {
        if ($isDevConfig) {
            return [ordered]@{
                mode = ''
                reason = ''
                error = (Get-UnsupportedBuildPyConfigMessage -ConfigName $ConfigName)
            }
        }
        if (-not $PythonAvailable) {
            return [ordered]@{ mode = ''; reason = ''; error = 'PackageMode=BuildPy requires Python 3 on PATH' }
        }
        if (-not $SevenZipAvailable) {
            return [ordered]@{ mode = ''; reason = ''; error = 'PackageMode=BuildPy requires 7-Zip (7z.exe) on the guest' }
        }
        return [ordered]@{ mode = 'build-py'; reason = 'explicit -PackageMode BuildPy'; error = '' }
    }
    return [ordered]@{ mode = 'native'; reason = 'explicit -PackageMode Native'; error = '' }
}

function Get-StaleUnityProjectDirs {
    <#
    .SYNOPSIS
      Parse a full-solution build log for stale generated unity-bundle errors.

    .DESCRIPTION
      Pure helper used by the stale-unity auto-recovery in Invoke-Build. It
      returns the absolute obj project directories that can be deleted before a
      retry, or an empty array when the log has no unity C1083 error.

      A unity C1083 is a line carrying "error C1083:" or "Cannot open source
      file:" and mentioning a unity_*.cpp bundle. Project directories are taken
      from path fragments shaped like
      obj\<solution>\<project>-<Config>\unity_*.cpp. Only fragments for the
      requested solution and Config are kept.

      Every returned path is rebuilt under <RepoPath>\obj\<Solution>\ and
      normalised, so a log path prefix (or a traversal attempt in the log)
      can never escape the validated root. When a unity C1083 is matched but no
      project directory can be parsed for this solution/config, the whole
      <RepoPath>\obj\<Solution> directory is returned as the fallback.

      Pure: no filesystem access; the caller validates again before deleting.
    #>
    param(
        [string]$LogText = '',
        [string]$RepoPath = '',
        [string]$Solution = '',
        [string]$Config = ''
    )
    if ($Solution -ne 'romans' -and $Solution -ne 'medieval2') {
        throw "Solution must be 'romans' or 'medieval2' (got '$Solution')"
    }
    if (-not $RepoPath) { throw 'RepoPath is required' }
    if (-not $Config) { throw 'Config is required' }

    $root = [System.IO.Path]::GetFullPath((Join-Path (Join-Path $RepoPath 'obj') $Solution))
    $rootWithSeparator = $root.TrimEnd([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)) + [System.IO.Path]::DirectorySeparatorChar
    $separator = [string][System.IO.Path]::DirectorySeparatorChar
    $validated = @()
    $triggered = $false

    foreach ($line in ($LogText -split "`r?`n")) {
        $mentionsUnity = $line -match 'unity_[^\s"''<>|]*\.cpp'
        $isUnityC1083 = $line -match 'error\s+C1083:' -or $line -match 'Cannot\s+open\s+source\s+file:?'
        if (-not ($mentionsUnity -and $isUnityC1083)) { continue }

        $pathMatches = [regex]::Matches($line, $script:StaleUnityPathPattern)
        if ($pathMatches.Count -eq 0) {
            # Unity C1083 matched but no obj path was printed (only the unity file
            # name, e.g. a relative unity_*.cpp): fall back to the whole obj tree.
            $triggered = $true
            continue
        }
        $sawOwnSolution = $false
        foreach ($pathMatch in $pathMatches) {
            if ($pathMatch.Groups['solution'].Value -ine $Solution) { continue }
            $sawOwnSolution = $true
            $tail = $pathMatch.Groups['tail'].Value
            $relativeDir = $tail -replace '[\\/][^\\/]*$', ''
            if (-not $relativeDir) { continue }
            $relativePath = $relativeDir -replace '[\\/]', $separator
            if ($relativePath -match ':') { continue }
            $parts = @($relativePath -split [regex]::Escape($separator))
            if (@($parts | Where-Object { $_ -eq '' -or $_ -eq '.' -or $_ -eq '..' }).Count -gt 0) { continue }
            try {
                $candidate = [System.IO.Path]::GetFullPath((Join-Path $root $relativePath))
            } catch { continue }
            $leaf = Split-Path -Leaf $candidate
            if (-not $leaf.EndsWith('-' + $Config, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            $insideRoot = $candidate.Equals($root, [System.StringComparison]::OrdinalIgnoreCase) -or `
                $candidate.StartsWith($rootWithSeparator, [System.StringComparison]::OrdinalIgnoreCase)
            if (-not $insideRoot) { continue }
            if ($validated -notcontains $candidate) { $validated += $candidate }
        }
        if ($sawOwnSolution) { $triggered = $true }
    }

    if ($validated.Count -gt 0) { return @($validated) }
    if ($triggered) { return @($root) }
    return @()
}

function Acquire-Lock {
    $lockPath = Join-Path $script:StateDir 'build.lock'
    if (-not (Test-Path -LiteralPath $script:StateDir)) {
        New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null
    }
    try {
        $script:LockStream = [System.IO.File]::Open($lockPath, 'CreateNew', 'Write', 'None')
        $script:LockStream.SetLength(0)
        $writer = New-Object System.IO.StreamWriter($script:LockStream)
        $writer.WriteLine("run=$RunId pid=$PID started=$((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))")
        $writer.Flush()
    } catch {
        Fail "another build appears to be running (lock: $lockPath)" 7
    }
}

function Release-Lock {
    if ($script:LockStream) {
        try {
            $script:LockStream.Dispose()
        } catch { }
        $script:LockStream = $null
        $lockPath = Join-Path $script:StateDir 'build.lock'
        Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-NativeLogged {
    param(
        [string]$Exe,
        [string[]]$Arguments,
        [string]$Label,
        [int]$FailCode = 7,
        [switch]$AllowFailure,
        [switch]$PassThru
    )
    Write-Log "run: $Label"
    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $Exe @Arguments 2>&1 | Tee-Object -FilePath $script:BuildLog -Append
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousEap
    }
    if ($code -ne 0 -and -not $AllowFailure) { Fail "$Label failed (exit $code); see $script:BuildLog" $FailCode }
    if ($PassThru) { return $code }
}

function Invoke-NativeLoggedCapture {
    param(
        [string]$Exe,
        [string[]]$Arguments,
        [string]$Label
    )
    # Like Invoke-NativeLogged, but captures the output so a caller can scan it
    # (stale unity C1083 recovery) and returns the exit code instead of failing.
    # The output is still streamed to the console and appended to the build log.
    Write-Log "run: $Label"
    $lines = New-Object System.Collections.Generic.List[string]
    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $Exe @Arguments 2>&1 | ForEach-Object {
            $line = [string]$_
            [void]$lines.Add($line)
            Write-Host $line
        }
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousEap
    }
    if ($lines.Count -gt 0) {
        try { Add-Content -LiteralPath $script:BuildLog -Value ($lines.ToArray()) -Encoding UTF8 } catch { }
    }
    return [ordered]@{ exit_code = $code; log_text = ($lines -join "`n") }
}

function Initialize-Vcpkg {
    param(
        [string]$RepoRoot,
        [int]$MaxAttempts = 3,
        [int]$RetryDelaySeconds = 30
    )
    # Upstream CI bootstraps vcpkg with 3 tries, 30 s apart. Do the same when
    # vcpkg.exe is missing and the dependency cache needs installing.
    $vcpkgExe = Join-Path $RepoRoot 'vcpkg\vcpkg.exe'
    if (Test-Path -LiteralPath $vcpkgExe) { return $vcpkgExe }
    $bootstrap = Join-Path $RepoRoot 'bootstrap_vcpkg.bat'
    if (-not (Test-Path -LiteralPath $bootstrap)) {
        Fail 'vcpkg.exe is missing and bootstrap_vcpkg.bat was not found in the repo; cannot install the vcpkg dependencies' 7
    }
    $lastCode = -1
    Push-Location $RepoRoot
    try {
        for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
            Write-Log "vcpkg bootstrap: attempt $attempt of $MaxAttempts (vcpkg.exe is missing; needs network)"
            $lastCode = Invoke-NativeLogged -Exe 'cmd.exe' -Arguments @('/c', ('"' + $bootstrap + '"')) `
                -Label "vcpkg bootstrap (attempt $attempt of $MaxAttempts)" -FailCode 7 -AllowFailure -PassThru
            if (Test-Path -LiteralPath $vcpkgExe) {
                Write-Log "vcpkg bootstrap: vcpkg.exe available after attempt $attempt"
                return $vcpkgExe
            }
            if ($attempt -lt $MaxAttempts) {
                Write-Log "vcpkg bootstrap attempt $attempt failed (exit $lastCode); retrying in $($RetryDelaySeconds)s"
                Start-Sleep -Seconds $RetryDelaySeconds
            }
        }
    } finally {
        Pop-Location
    }
    Fail "vcpkg bootstrap failed after $MaxAttempts attempts (last exit $lastCode); install vcpkg manually or restore network access, then re-run" 7
}

function Restore-NuGetPackages {
    param(
        [string]$RepoRoot,
        [string[]]$Solutions,
        [string]$NuGetPath,
        [string]$MSBuildPath
    )
    # packages.config restore (upstream HOW_COMPILE method): nuget.exe restore
    # when available, else msbuild /t:Restore /p:RestorePackagesConfig=true.
    # Returns the restore method for manifest/result.json (nuget|msbuild|skipped).
    $packageDir = Join-Path $RepoRoot 'packages\Microsoft.DXSDK.D3DX.9.29.952.8'
    if (Test-Path -LiteralPath $packageDir) {
        Write-Log 'NuGet packages.config packages are present; restore skipped'
        return 'skipped'
    }
    $useNuGet = [bool]($NuGetPath -and (Test-Path -LiteralPath $NuGetPath))
    foreach ($solution in $Solutions) {
        $slnPath = Join-Path $RepoRoot ($solution + '.sln')
        if (-not (Test-Path -LiteralPath $slnPath)) { continue }
        if ($useNuGet) {
            Write-Log "NuGet restore: nuget.exe restore $slnPath"
            Invoke-NativeLogged -Exe $NuGetPath -Arguments @('restore', $slnPath) -Label "nuget restore $solution.sln" -FailCode 7
        } else {
            Write-Log "NuGet restore: msbuild $slnPath /t:Restore /p:RestorePackagesConfig=true (nuget.exe not available; upstream HOW_COMPILE method)"
            Invoke-NativeLogged -Exe $MSBuildPath -Arguments @($slnPath, '/t:Restore', '/p:RestorePackagesConfig=true', '/nologo', '/v:minimal') `
                -Label "msbuild restore $solution.sln" -FailCode 7
        }
    }
    if ($useNuGet) { return 'nuget' }
    return 'msbuild'
}


function Test-Preflight {
    Write-Log "preflight: run=$RunId config=$Config target=$Target commit=$Commit"

    # The supported matrix is Fast/Debug/Release/Bench/Retail (the -Config
    # ValidateSet enforces it). Keep an explicit defensive message for the
    # clang configurations in case a caller ever bypasses parameter binding.
    if (@('Debug-san', 'Bench-clang', 'Retail-clang') -contains $Config) {
        Fail (Get-UnsupportedClangConfigMessage -ConfigName $Config) 2
    }

    if (-not (Test-Path -LiteralPath $RepoPath)) { Fail "repo path not found: $RepoPath" 3 }
    if (-not (Test-Path -LiteralPath (Join-Path $RepoPath '.git'))) { Fail "repo is not seeded: $RepoPath" 3 }
    $script:Git = (Get-Command git.exe -ErrorAction SilentlyContinue).Source
    if (-not $script:Git) { $script:Git = 'C:\Program Files\Git\cmd\git.exe' }
    if (-not (Test-Path -LiteralPath $script:Git)) { Fail 'Git for Windows not found' 3 }

    $head = ((Invoke-Git -GitArgs @('-C', $RepoPath, 'rev-parse', 'HEAD')).Output | Out-String).Trim()
    if ($head -ne $Commit) { Fail "guest HEAD is $head, expected $Commit (run apply-bundle.ps1 first)" 3 }
    $status = ((Invoke-Git -GitArgs @('-C', $RepoPath, 'status', '--porcelain')).Output | Out-String).Trim()
    if ($status -ne '') { Fail "guest worktree is not clean before build:`n$status" 3 }
    $script:Preflight.head = $head
    $script:Preflight.status = 'clean'

    # The upstream repo mixes CRLF and LF on purpose and its build guide requires
    # core.autocrlf=false. apply-bundle.ps1 and the provisioner set it; preflight
    # only reads/reports it so -PreflightOnly stays read-only, and Invoke-Build
    # enforces it (idempotent) before the build steps.
    $autocrlf = ((Invoke-Git -GitArgs @('-C', $RepoPath, 'config', '--get', 'core.autocrlf') -AllowFailure).Output | Out-String).Trim()
    if ($autocrlf -ne 'false') {
        $reportedAutocrlf = if ($autocrlf) { "'$autocrlf'" } else { 'unset' }
        Write-Log "WARNING: core.autocrlf is $reportedAutocrlf for the guest repo (upstream requires false); the build sets it before compiling"
    }
    $script:Preflight.autocrlf = $autocrlf

    $drive = (Split-Path -Qualifier $RepoPath).TrimEnd(':')
    $free = (Get-PSDrive $drive).Free
    $required = 20GB
    if ($free -lt $required) { Fail ("guest ${drive}: has only {0:N1} GiB free (need 20 GiB)" -f ($free / 1GB)) 3 }
    $script:Preflight.free_gib = [math]::Round($free / 1GB, 1)

    $env:PATH = "C:\Program Files\Git\cmd;$ToolsDir;$env:PATH"

    # Visual Studio / MSBuild / toolset.
    if (-not (Test-Path -LiteralPath $script:Vswhere)) { Fail 'vswhere.exe not found; Visual Studio is missing' 3 }
    $msbuild = (& $script:Vswhere -latest -prerelease -products * -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\amd64\MSBuild.exe' | Out-String).Trim()
    if (-not $msbuild -or -not (Test-Path -LiteralPath $msbuild)) { Fail 'MSBuild not found via vswhere' 3 }
    $vs = (& $script:Vswhere -latest -prerelease -products * -property installationPath | Out-String).Trim()
    if (-not $vs) { Fail 'Visual Studio installation not found' 3 }
    $sdk = Test-Path -LiteralPath 'C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0'
    if (-not $sdk) { Fail 'Windows SDK 10.0.26100.0 not found' 3 }
    $toolsetMode = 'stable-fallback'
    $previewFile = Join-Path $vs 'VC\Auxiliary\Build\Microsoft.VCToolsVersion.Preview.txt'
    $defaultFile = Join-Path $vs 'VC\Auxiliary\Build\Microsoft.VCToolsVersion.v145.default.txt'
    if (-not (Test-Path -LiteralPath $defaultFile)) { $defaultFile = Join-Path $vs 'VC\Auxiliary\Build\Microsoft.VCToolsVersion.default.txt' }
    $toolsetVersion = if (Test-Path -LiteralPath $defaultFile) { (Get-Content -LiteralPath $defaultFile -Raw).Trim() } else { '' }
    if (Test-Path -LiteralPath $previewFile) {
        $toolsetMode = 'preview'
        $toolsetVersion = (Get-Content -LiteralPath $previewFile -Raw).Trim()
        Write-Log "Preview MSVC toolset: $toolsetVersion"
    } elseif ($RequirePreviewToolset) {
        Fail "Preview MSVC toolset marker missing and -RequirePreviewToolset was requested (stable toolset: $toolsetVersion)" 3
    } else {
        Write-Log "WARNING: Preview MSVC toolset marker missing; using the stable v145 toolset fallback ($toolsetVersion)"
    }
    $script:Preflight.msbuild = $msbuild
    $script:Preflight.visual_studio = $vs
    $script:Preflight.toolset_mode = $toolsetMode
    $script:Preflight.toolset_version = $toolsetVersion
    $script:Preflight.windows_sdk = '10.0.26100.0'

    # vcpkg / NuGet caches.
    $vcpkg = Join-Path $RepoPath 'vcpkg\vcpkg.exe'
    if (-not (Test-Path -LiteralPath $vcpkg)) {
        Write-Log 'WARNING: vcpkg.exe not found; build.ps1 will bootstrap it with up to 3 attempts (needs network)'
    }
    $nuget = Join-Path $ToolsDir 'nuget.exe'
    if (-not (Test-Path -LiteralPath $nuget)) {
        $nugetFromPath = Get-Command nuget.exe -ErrorAction SilentlyContinue
        if ($nugetFromPath) { $nuget = $nugetFromPath.Source } else { $nuget = '' }
    }
    if (-not $nuget) { Write-Log 'WARNING: nuget.exe not found; NuGet restore may fail if packages/ is incomplete' }
    $script:Preflight.vcpkg = if (Test-Path -LiteralPath $vcpkg) { $vcpkg } else { '' }
    $script:Preflight.nuget = $nuget
    $script:Preflight.packages = (Test-Path -LiteralPath (Join-Path $RepoPath 'packages'))
    $script:Preflight.vcpkg_installed = (Test-Path -LiteralPath (Join-Path $RepoPath 'vcpkg_installed'))

    # Python / 7-Zip for the upstream packager.
    $python = Get-Command py.exe -ErrorAction SilentlyContinue
    if (-not $python) { $python = Get-Command python.exe -ErrorAction SilentlyContinue }
    $pythonVersion = if ($python) { Get-ToolVersion -Exe $python.Source -Arguments @('--version') } else { '' }
    $sevenZip = Test-Path -LiteralPath $script:SevenZip

    # Resolve the effective package mode. Auto keeps build.py packaging for
    # Debug/Release/Retail; Fast/Bench cannot be selected by upstream build.py,
    # so they use the native zip packager. An explicit BuildPy request for a
    # Fast/Bench run fails preflight (exit 3) with the clear message.
    $resolution = Get-EffectivePackageMode -ConfigName $Config -RequestedMode $PackageMode `
        -NoPackageRequested:$NoPackage.IsPresent -PythonAvailable:([bool]$python) -SevenZipAvailable:$sevenZip
    if ($resolution['error']) { Fail $resolution['error'] 3 }
    $resolvedMode = $resolution['mode']
    if ($resolution['reason']) {
        if ($resolvedMode -eq 'native' -and $PackageMode -eq 'Auto' -and -not (Test-DevBuildConfig -ConfigName $Config)) {
            Write-Log ("WARNING: " + $resolution['reason'])
        } else {
            Write-Log ("package mode: {0} - {1}" -f $resolvedMode, $resolution['reason'])
        }
    }
    $script:Preflight.python = $pythonVersion
    $script:Preflight.python_exe = if ($python) { $python.Source } else { '' }
    $script:Preflight.sevenzip = $sevenZip
    $script:Preflight.package_mode = $resolvedMode
    $script:Preflight.git = Get-ToolVersion -Exe $script:Git
    $script:Preflight.hostname = $env:COMPUTERNAME
    $script:Preflight.user = $env:USERNAME

    Write-Log "preflight ok: MSBuild=$msbuild"
    Write-Log ("preflight tools: toolset={0} ({1}), python={2}, 7zip={3}, nuget={4}" -f $toolsetMode, $toolsetVersion, $pythonVersion, $sevenZip, $nuget)
    Write-Log ("preflight repo: HEAD={0} clean=true free={1} GiB" -f $head, $script:Preflight.free_gib)
    Write-Log ("preflight packaging mode: {0}" -f $resolvedMode)
}

function Invoke-Build {
    $buildTarget = Resolve-BuildTarget
    $buildUtcStart = (Get-Date).ToUniversalTime()
    $buildStart = $buildUtcStart.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $script:Preflight.build_started = $buildStart
    $script:Solutions = @()
    $script:UnityRecovery = @()
    $script:BuildSeconds = 0

    # Upstream requires core.autocrlf=false (the repo mixes CRLF/LF on purpose).
    # Preflight only reports it; enforce it here (idempotent) before any build
    # work so a direct invocation still builds the checkout correctly.
    $autocrlf = ((Invoke-Git -GitArgs @('-C', $RepoPath, 'config', '--get', 'core.autocrlf') -AllowFailure).Output | Out-String).Trim()
    if ($autocrlf -ne 'false') {
        Invoke-Git -GitArgs @('-C', $RepoPath, 'config', 'core.autocrlf', 'false') | Out-Null
        $script:Preflight.autocrlf = 'false'
        Write-Log 'set core.autocrlf=false for the guest repo (upstream requires it)'
    }

    $msbuildCommon = @(
        ('/p:Configuration=' + $Config),
        '/p:Platform=x64',
        '/p:VcpkgManifestInstall=false',
        ('/p:VcpkgInstalledDir=' + ($RepoPath + '\vcpkg_installed\')),
        '/nologo',
        '/v:minimal',
        '/clp:ForceNoAlign',
        '/nr:false'
    )

    # Pass the toolset that preflight resolved from the guest's VS install.
    # The repo documents this override (-p:VCToolsVersion=<ver>), and it also
    # rescues older snapshots that still pin a toolset patch the guest does not
    # ship: a hardcoded VCToolsVersion in Directory.Build.Props would otherwise
    # fail with MSB8070, and the vcpkg cache is built for this installed toolset.
    if ($script:Preflight.toolset_version) {
        $msbuildCommon += ('/p:VCToolsVersion=' + $script:Preflight.toolset_version)
    }

    # Dependency repair 1: vcpkg manifest cache. If the luajit header is missing
    # the cache is incomplete: make sure vcpkg.exe exists (bootstrap with up to
    # 3 attempts, 30 s apart, like upstream CI), then install/integrate once.
    $luajitHeader = Join-Path $RepoPath 'vcpkg_installed\x64-windows-static-md\include\luajit\lua.hpp'
    if (-not (Test-Path -LiteralPath $luajitHeader)) {
        $vcpkgExe = Join-Path $RepoPath 'vcpkg\vcpkg.exe'
        if (-not (Test-Path -LiteralPath $vcpkgExe)) {
            $vcpkgExe = Initialize-Vcpkg -RepoRoot $RepoPath
        }
        # Run from the repo root so vcpkg finds vcpkg.json/vcpkg_installed.
        Push-Location $RepoPath
        try {
            Invoke-NativeLogged -Exe $vcpkgExe -Arguments @('install', '--triplet', 'x64-windows-static-md') -Label 'vcpkg install'
            Invoke-NativeLogged -Exe $vcpkgExe -Arguments @('integrate', 'install') -Label 'vcpkg integrate install'
        } finally {
            Pop-Location
        }
    } else {
        Write-Log 'vcpkg dependency cache present (luajit header found)'
    }

    # TEMPORARY host-side diagnostic: force a full object rebuild for the
    # corrected destroy_unit + conditions build.
    foreach ($cleanName in @('romans','medieval2')) {
        $cleanObj = Join-Path $RepoPath (Join-Path 'obj' $cleanName)
        if (Test-Path -LiteralPath $cleanObj) {
            Remove-Item -LiteralPath $cleanObj -Recurse -Force
            Write-Log "forced clean: removed $cleanObj"
        }
    }

    # XDB/PDB cleanup: force symbol files to be regenerated for this exact build.
    foreach ($symGame in @(@('romans','REX'), @('medieval2','M2EX'))) {
        $symDir = Join-Path $RepoPath (Join-Path 'bin' (Join-Path $symGame[0] 'Retail'))
        foreach ($symFile in @($symGame[1] + '.exe', $symGame[1] + '.xdb', $symGame[1] + '.pdb')) {
            $symPath = Join-Path $symDir $symFile
            if (Test-Path -LiteralPath $symPath) { Remove-Item -LiteralPath $symPath -Force; Write-Log "removed stale symbol file: $symPath" }
        }
    }

    $solutions = @()
    if ($buildTarget -eq 'all') { $solutions = @('romans', 'medieval2') }
    elseif ($buildTarget -eq 'romans') { $solutions = @('romans') }
    else { $solutions = @('medieval2') }

    # Dependency repair 2: packages.config NuGet packages. The upstream guide's
    # command-line restore is msbuild /t:Restore /p:RestorePackagesConfig=true;
    # nuget.exe restore is used when it is available. Restore both solutions
    # before building, as the upstream guide does (packages are shared).
    $script:Preflight.restore = Restore-NuGetPackages -RepoRoot $RepoPath -Solutions @('romans', 'medieval2') `
        -NuGetPath $script:Preflight.nuget -MSBuildPath $script:Preflight.msbuild
    Write-Log "preflight restore: $($script:Preflight.restore)"

    foreach ($solution in $solutions) {
        $slnPath = Join-Path $RepoPath ($solution + '.sln')
        if (-not (Test-Path -LiteralPath $slnPath)) { Fail "solution not found: $slnPath" 7 }
        $solutionStartedUtc = (Get-Date).ToUniversalTime()
        $stepArgs = @($slnPath, '/t:NvTriStrip') + $msbuildCommon
        Invoke-NativeLogged -Exe $script:Preflight.msbuild -Arguments $stepArgs -Label "$solution.sln NvTriStrip"
        $stepArgs = @($slnPath, '/t:BaseClasses') + $msbuildCommon
        Invoke-NativeLogged -Exe $script:Preflight.msbuild -Arguments $stepArgs -Label "$solution.sln BaseClasses"

        # Full solution build with stale-unity C1083 auto-recovery: when the log
        # contains a unity C1083, delete the affected obj project dirs and retry,
        # at most $script:MaxUnityRecoveryAttempts times per solution.
        $objRoot = [System.IO.Path]::GetFullPath((Join-Path (Join-Path $RepoPath 'obj') $solution))
        $objRootPrefix = $objRoot.TrimEnd([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)) + [System.IO.Path]::DirectorySeparatorChar
        $recoveryAttempts = 0
        $buildExit = 0
        while ($true) {
            $fullArgs = @($slnPath, '/m') + $msbuildCommon
            $captured = Invoke-NativeLoggedCapture -Exe $script:Preflight.msbuild -Arguments $fullArgs -Label "$solution.sln full build ($Config|x64)"
            $buildExit = $captured['exit_code']
            if ($buildExit -eq 0) { break }
            if ($recoveryAttempts -ge $script:MaxUnityRecoveryAttempts) { break }
            $staleDirs = @(Get-StaleUnityProjectDirs -LogText $captured['log_text'] -RepoPath $RepoPath -Solution $solution -Config $Config)
            if ($staleDirs.Count -eq 0) { break }
            $recoveryAttempts++
            $removed = @()
            foreach ($staleDir in $staleDirs) {
                try {
                    $normalized = [System.IO.Path]::GetFullPath([string]$staleDir)
                    # Defense in depth: never delete outside <RepoPath>\obj\<solution>.
                    $insideRoot = $normalized.Equals($objRoot, [System.StringComparison]::OrdinalIgnoreCase) -or `
                        $normalized.StartsWith($objRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
                    if (-not $insideRoot) {
                        Write-Log "WARNING: refusing to remove stale unity path outside ${objRoot}: $normalized"
                        continue
                    }
                    if (-not (Test-Path -LiteralPath $normalized)) { continue }
                    Remove-Item -LiteralPath $normalized -Recurse -Force
                    $removed += $normalized
                } catch {
                    Write-Log "WARNING: could not remove stale unity directory '$staleDir': $($_.Exception.Message)"
                }
            }
            if ($removed.Count -eq 0) { break }
            Write-Log ("unity recovery: attempt {0}, removed {1}" -f $recoveryAttempts, ($removed -join '; '))
            $script:UnityRecovery += [ordered]@{
                attempt = $recoveryAttempts
                solution = $solution
                removed_dirs = @($removed)
            }
        }
        $solutionEndedUtc = (Get-Date).ToUniversalTime()
        if ($buildExit -ne 0) {
            Fail "$solution.sln full build ($Config|x64) failed (exit $buildExit); see $script:BuildLog" 7
        }
        $script:Solutions += [ordered]@{
            name = $solution
            config = $Config
            started_utc = $solutionStartedUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
            ended_utc = $solutionEndedUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
            seconds = [math]::Round(($solutionEndedUtc - $solutionStartedUtc).TotalSeconds, 1)
            unity_recovery_attempts = $recoveryAttempts
        }
    }

    $script:Preflight.build_ended = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $script:BuildSeconds = [math]::Round(((Get-Date).ToUniversalTime() - $buildUtcStart).TotalSeconds, 1)

    $gitVersionFile = Join-Path $RepoPath 'src\git_version.h'
    if (-not (Test-Path -LiteralPath $gitVersionFile)) { Fail 'src\git_version.h was not generated by the build' 7 }
    $gv = Get-Content -LiteralPath $gitVersionFile -Raw
    if ($gv -notmatch [regex]::Escape($Commit) -or $gv -match 'unknown') {
        Fail "src\git_version.h does not contain commit $Commit (content: $($gv.Trim()))" 7
    }
    Write-Log 'build stamp verified: src\git_version.h contains the imported commit'

    $expected = Get-ExpectedGames
    foreach ($game in $expected) {
        $exeName = if ($game -eq 'REX') { 'REX.exe' } else { 'M2EX.exe' }
        $sln = if ($game -eq 'REX') { 'romans' } else { 'medieval2' }
        $exePath = Join-Path $RepoPath "bin\$sln\$Config\$exeName"
        if (-not (Test-Path -LiteralPath $exePath)) { Fail "expected executable missing: $exePath" 7 }
        $size = (Get-Item -LiteralPath $exePath).Length
        if ($size -lt 10MB) { Fail "executable looks too small ($size bytes): $exePath" 7 }
        Write-Log "executable ok: $exePath ($([math]::Round($size / 1MB, 1)) MiB)"
    }
    $script:Preflight.build_exit = 0
}

function Invoke-Packaging {
    $expected = Get-ExpectedGames
    $mode = $script:Preflight.package_mode
    if ($mode -eq 'none') {
        Write-Log 'packaging skipped (NoPackage)'
        return
    }
    if (-not (Test-Path -LiteralPath $script:Outbox)) { New-Item -ItemType Directory -Path $script:Outbox -Force | Out-Null }

    if ($mode -eq 'build-py') {
        $pyTarget = Resolve-PyTarget
        # Retail is build.py's default and packages automatically.
        $pyArgs = @('build.py', $pyTarget)
        if ($Config -eq 'Release') { $pyArgs += @('--release', '--pack') }
        elseif ($Config -eq 'Debug') { $pyArgs += @('--debug', '--pack') }
        Write-Log "packaging via build.py: $($pyArgs -join ' ')"
        Push-Location $RepoPath
        $previousEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & $script:Preflight.python_exe @pyArgs 2>&1 | Tee-Object -FilePath $script:BuildLog -Append
            $code = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $previousEap
            Pop-Location
        }
        if ($code -ne 0) { Fail "build.py packaging failed (exit $code); see $script:BuildLog" 8 }

        $mapping = @{ 'REX' = 'REX.7z'; 'M2EX' = 'M2EX.7z' }
        foreach ($game in $expected) {
            $sourceArchive = Join-Path $RepoPath $mapping[$game]
            if (-not (Test-Path -LiteralPath $sourceArchive)) { Fail "packager did not produce $sourceArchive" 8 }
            $dest = Join-Path $script:Outbox ("$game-$Config.7z")
            if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force }
            Move-Item -LiteralPath $sourceArchive -Destination $dest
            $script:Artifacts += [ordered]@{
                name = Split-Path -Leaf $dest
                format = '7z'
                game = $game
                size = (Get-Item -LiteralPath $dest).Length
                sha256 = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLower()
            }
            Write-Log "artifact: $dest"
        }
    } else {
        if (Test-DevBuildConfig -ConfigName $Config) {
            Write-Log "packaging via the native zip packager ($Config is not selectable by upstream build.py)"
        } else {
            Write-Log 'packaging via native archive fallback (zip)'
        }
        foreach ($game in $expected) {
            $sln = if ($game -eq 'REX') { 'romans' } else { 'medieval2' }
            $exeName = if ($game -eq 'REX') { 'REX.exe' } else { 'M2EX.exe' }
            $dataDir = if ($game -eq 'REX') { 'data_rtw' } else { 'data_m2tw' }
            $appId = if ($game -eq 'REX') { '4760' } else { '4700' }
            $stage = Join-Path $script:Outbox "$game-$Config"
            if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
            New-Item -ItemType Directory -Path $stage -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $RepoPath "bin\$sln\$Config\$exeName") -Destination $stage -Force
            $xdb = Join-Path $RepoPath "bin\$sln\$Config\$($exeName -replace '\.exe$','').xdb"
            if ($Config -eq 'Retail' -and (Test-Path -LiteralPath $xdb)) { Copy-Item -LiteralPath $xdb -Destination $stage -Force }
            $runtime = Join-Path $RepoPath 'runtime'
            if (Test-Path -LiteralPath $runtime) { Copy-Item -Path (Join-Path $runtime '*') -Destination $stage -Recurse -Force }
            $tools = Join-Path $RepoPath "bin\medieval2\$Config\tools"
            if (Test-Path -LiteralPath $tools) { Copy-Item -Path (Join-Path $tools '*') -Destination (Join-Path $stage 'tools') -Recurse -Force -ErrorAction SilentlyContinue }
            $packTools = Join-Path $RepoPath "bin\medieval2\$Config"
            foreach ($tool in @('pack.exe', 'pack7z.dll')) {
                $candidate = Join-Path $packTools $tool
                if (Test-Path -LiteralPath $candidate) {
                    New-Item -ItemType Directory -Path (Join-Path $stage 'tools') -Force | Out-Null
                    Copy-Item -LiteralPath $candidate -Destination (Join-Path $stage 'tools') -Force
                }
            }
            Set-Content -LiteralPath (Join-Path $stage 'steam_appid.txt') -Value $appId -Encoding ASCII -NoNewline
            $dataPath = Join-Path $RepoPath $dataDir
            if (-not (Test-Path -LiteralPath $dataPath)) { Fail "game data directory missing: $dataPath" 8 }
            Get-ChildItem -LiteralPath $dataPath -Force | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination $stage -Recurse -Force
            }
            if ($IncludeSymbols) {
                $pdb = Join-Path $RepoPath "bin\$sln\$Config\$($exeName -replace '\.exe$','').pdb"
                if (Test-Path -LiteralPath $pdb) { Copy-Item -LiteralPath $pdb -Destination $stage -Force }
            }
            $zip = Join-Path $script:Outbox "$game-$Config.zip"
            if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
            Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -CompressionLevel Fastest -Force
            Remove-Item -LiteralPath $stage -Recurse -Force
            $script:Artifacts += [ordered]@{
                name = Split-Path -Leaf $zip
                format = 'zip'
                game = $game
                size = (Get-Item -LiteralPath $zip).Length
                sha256 = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLower()
            }
            Write-Log "artifact: $zip"
        }
    }
}

function Write-RunMetadata {
    $expected = Get-ExpectedGames
    $ended = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

    $manifest = [ordered]@{
        schema = 1
        run_id = $RunId
        created_utc = $ended
        source = [ordered]@{
            commit = $Commit
        }
        build = [ordered]@{
            config = $Config
            target = $(Resolve-BuildTarget)
            package_mode = $script:Preflight.package_mode
            build_started = $script:Preflight.build_started
            build_ended = $script:Preflight.build_ended
            seconds = $script:BuildSeconds
            solutions = @($script:Solutions)
            unity_recovery = @($script:UnityRecovery)
            msbuild = $script:Preflight.msbuild
            visual_studio = $script:Preflight.visual_studio
            toolset_mode = $script:Preflight.toolset_mode
            toolset_version = $script:Preflight.toolset_version
            windows_sdk = $script:Preflight.windows_sdk
            exit_code = 0
        }
        preflight = [ordered]@{
            restore = $script:Preflight.restore
        }
        artifacts = @($script:Artifacts)
        guest = [ordered]@{
            hostname = $script:Preflight.hostname
            user = $script:Preflight.user
            head = $script:Preflight.head
            status = $script:Preflight.status
            autocrlf = $script:Preflight.autocrlf
            free_gib = $script:Preflight.free_gib
        }
        toolchain = [ordered]@{
            git = $script:Preflight.git
            python = $script:Preflight.python
            sevenzip = $script:Preflight.sevenzip
            nuget = $script:Preflight.nuget
            vcpkg = $script:Preflight.vcpkg
        }
        status = 'success'
    }
    $manifestPath = Join-Path $script:Outbox 'manifest.json'
    ($manifest | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $manifestPath -Encoding UTF8

    $buildLogCopy = Join-Path $script:Outbox 'build.log'
    if (Test-Path -LiteralPath $script:BuildLog) { Copy-Item -LiteralPath $script:BuildLog -Destination $buildLogCopy -Force }

    $hashLines = @()
    foreach ($artifact in $script:Artifacts) {
        $hashLines += ("{0}  {1}" -f $artifact.sha256, $artifact.name)
    }
    foreach ($extra in @('manifest.json', 'build.log')) {
        $path = Join-Path $script:Outbox $extra
        if (Test-Path -LiteralPath $path) {
            $hashLines += ("{0}  {1}" -f (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower(), $extra)
        }
    }
    $hashLines | Set-Content -LiteralPath (Join-Path $script:Outbox 'SHA256SUMS') -Encoding ASCII

    $result = [ordered]@{
        schema = 1
        run_id = $RunId
        status = 'success'
        exit_code = 0
        config = $Config
        target = $(Resolve-BuildTarget)
        commit = $Commit
        artifacts = @($script:Artifacts)
        build = [ordered]@{
            seconds = $script:BuildSeconds
            solutions = @($script:Solutions)
            unity_recovery = @($script:UnityRecovery)
        }
        preflight = [ordered]@{
            restore = $script:Preflight.restore
        }
        guest = $manifest.guest
        toolchain = $manifest.toolchain
        ended_utc = $ended
        error = ''
    }
    ($result | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath (Join-Path $script:Outbox 'result.json') -Encoding UTF8
    Write-Log "outbox ready: $script:Outbox"
}

function Write-FailureResult {
    param([string]$Message)
    if (-not (Test-Path -LiteralPath $script:Outbox)) {
        try { New-Item -ItemType Directory -Path $script:Outbox -Force | Out-Null } catch { }
    }
    $result = [ordered]@{
        schema = 1
        run_id = $RunId
        status = 'failed'
        exit_code = 1
        config = $Config
        target = $Target
        commit = $Commit
        build = [ordered]@{
            started_utc = $script:Preflight.build_started
            ended_utc = $script:Preflight.build_ended
            seconds = $script:BuildSeconds
            solutions = @($script:Solutions)
            unity_recovery = @($script:UnityRecovery)
        }
        preflight = [ordered]@{
            restore = $script:Preflight.restore
        }
        error = $Message
        ended_utc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    try {
        ($result | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath (Join-Path $script:Outbox 'result.json') -Encoding UTF8
    } catch { }
}

try {
    if ($RunId -notmatch '^[A-Za-z0-9._-]{1,80}$') { Fail 'RunId must be 1-80 chars of letters, digits, dot, underscore or dash' 2 }
    if ($Commit -notmatch '^[0-9a-f]{40}$') { Fail 'Commit must be a 40-character lowercase hex SHA' 2 }
    if (-not (Test-Path -LiteralPath $script:LogDir)) { New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null }
    if (-not (Test-Path -LiteralPath $script:StateDir)) { New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null }

    Test-Preflight
    if ($PreflightOnly) {
        Write-Host ''
        Write-Host "PREFLIGHT OK run=$RunId config=$Config target=$(Resolve-BuildTarget) commit=$Commit"
        Write-Host "toolset=$($script:Preflight.toolset_mode) $($script:Preflight.toolset_version)"
        Write-Host "package_mode=$($script:Preflight.package_mode)"
        exit 0
    }

    Acquire-Lock
    $script:Preflight.build_started = ''
    $script:Preflight.build_ended = ''
    Invoke-Build
    Invoke-Packaging
    Write-RunMetadata
    Release-Lock
    Write-Host "BUILD_OK run=$RunId config=$Config target=$(Resolve-BuildTarget) commit=$Commit"
    exit 0
} catch {
    $message = $_.Exception.Message
    Write-Log "FAILED: $message"
    Write-FailureResult $message
    Release-Lock
    exit $script:FailCode
}
