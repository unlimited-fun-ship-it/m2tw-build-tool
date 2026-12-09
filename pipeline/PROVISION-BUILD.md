# Fresh-Windows provision & build

`pipeline/guest/provision-and-build.ps1` is the fresh-machine entry point for the
REX/M2EX build. It takes an `m2tw-2022.zip` file or an extracted folder, installs
the missing build prerequisites, prepares the source, and invokes
`build.ps1` to compile and package the requested games. The package shape
depends on the configuration: `Debug`/`Release`/`Retail` use the upstream
`build.py` packager (`REX-<Config>.7z` / `M2EX-<Config>.7z`), while the dev
configurations `Fast`/`Bench` use the tool's native zip packager
(`REX-<Config>.zip` / `M2EX-<Config>.zip`); see
[Build configurations](#build-configurations).

It is separate from the normal Stage 3 flow: the existing VM already has the
toolchain installed and is seeded with `apply-bundle.ps1`. This program is for a
new Windows machine or a rebuilt VM that has no Visual Studio/vcpkg caches yet.
The Windows-only build manager (`windows\M2TW-Build-Manager.ps1`) drives this
script with `-PrerequisitesOnly`, `-PreflightReportPath` and the profile/optional
tool switches documented below.

## Status

Implemented and exercised on the existing builder for:

- `-CheckOnly` prerequisite/source/build-script checks;
- `-SkipInstall -PreflightOnly` (builder preflight);
- source staging from both a **folder** and a **zip**, including creation of a
  deterministic synthetic git commit when the source has no `.git`;
- the Windows build manager integration switches `-PrerequisitesOnly` (install/verify
  only Git, Python 3, 7-Zip, NuGet and Visual Studio 2026 + Windows SDK, then exit 0;
  no source needed) and `-PreflightReportPath <json>` (machine-readable
  present/missing snapshot; works with `-CheckOnly`, `-PrerequisitesOnly` and the
  normal install/build flow);
- the Visual Studio 2026 profile switches `-VsProfile minimal|readme`,
  `-ModifyExistingVs` and the optional-tools switch `-InstallOptionalTools
  github_desktop` (all additive; without them the previous behaviour is kept) —
  see [Visual Studio 2026 profiles](#visual-studio-2026-profiles) and
  [Optional tools](#optional-tools-github-desktop).

The v0.0013 additions — the five-configuration matrix (`Fast`, `Debug`,
`Release`, `Bench`, `Retail`), the `Fast`/`Bench` native zip packaging path, the
stale-unity `C1083` auto-recovery and the vcpkg/NuGet dependency repair — are
implemented and checked by deterministic script-level tests; the release
validation build exercises the full Windows path for `Release`. See
[Build configurations](#build-configurations) and
[Dependency repair and stale-unity recovery](#dependency-repair-and-stale-unity-recovery).

The profile/optional-tool paths were added statically and parser-checked, but a
full readme-profile install (Insiders channel, ~23 components) has **not** been
run end-to-end in this session: the URLs, signatures, SHA-256 values and
component IDs are recorded in the script, the log and the result JSON so the next
fresh machine run can be verified. The `minimal` profile is the flow exercised so
far.

A full clean-Windows install (Visual Studio download/install, fresh vcpkg
bootstrap, first build) has **not** been run end-to-end in this session. The
installer URLs, hashes, and arguments are recorded in the script and in the
result log so that run can be verified on the next fresh machine.

## Build configurations

`-Config` accepts the five upstream configurations, in the order the UIs list
them; the default is `Release`.

| Config | Use it for | Packaging | Artifact |
|---|---|---|---|
| `Fast` | quickest compile check of an edit (`/Od`, no PDB) | tool's native zip packager | `REX-Fast.zip` / `M2EX-Fast.zip` |
| `Debug` | stepping through code (W4 + `/analyze`) | upstream `build.py` | `REX-Debug.7z` / `M2EX-Debug.7z` |
| `Release` | optimised build with warnings (default) | upstream `build.py` | `REX-Release.7z` / `M2EX-Release.7z` |
| `Bench` | profiling (optimised, no LTCG) | tool's native zip packager | `REX-Bench.zip` / `M2EX-Bench.zip` |
| `Retail` | shipping build (`FINAL_RELEASE`, LTCG) | upstream `build.py` | `REX-Retail.7z` / `M2EX-Retail.7z` |

- `Debug`/`Release`/`Retail` use the upstream `build.py` packager; with
  `-PackageMode Auto` (default) the preflight resolves `build-py` for them.
- `Fast`/`Bench` cannot be selected by upstream `build.py`, so `Auto` resolves
  to the tool's **native zip packager** and the log says why. An explicit
  `-PackageMode BuildPy` with `Fast`/`Bench` fails preflight with exit code 3
  and a clear message. The pipeline and the Windows manager never ask for that:
  the host `rex-build.sh` forces zip/native for these two configs.
- `Debug-san`, `Bench-clang` and `Retail-clang` are **not supported**: clang
  configurations need ClangCL plus clang vcpkg triplets, which this tool does
  not set up. See the upstream `docs/HOW_COMPILE.md` on the `2022` branch.
- Iterate in `Fast` or `Release`, not `Retail`: upstream measurements show a
  one-file edit at ~22 s (Fast), ~74 s (Release) and ~416 s (Retail), because a
  Retail link re-runs link-time code generation for the whole program.

## Quick start from the Linux host

If the Windows VM is already running and reachable through the Stage 2 pipeline
SSH identity, run from the host:

```bash
/path/to/m2tw/pipeline/rex-provision-build.sh /path/to/m2tw-2022.zip \
  --config Release --target all
```

It uploads the archive plus the two scripts, runs `provision-and-build.ps1` on
the guest, and fetches the provision result. Use `--reuse-existing` for a guest
that already has the source. For a **fresh** Windows machine that has no SSH
yet, copy the files to that machine and use the local instructions below.

## Quick start on Windows

Copy these files to a folder on the Windows machine:

- `provision-and-build.ps1`
- `build.ps1` (normally right next to it in `pipeline/guest/`)
- `INSTALL-AND-BUILD.cmd` (optional self-elevating launcher)

Then run from an **elevated** PowerShell or via the launcher:

```bat
INSTALL-AND-BUILD.cmd -SourceZip D:\m2tw-2022.zip -Config Release -Target all
```

or:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\provision-and-build.ps1 `
  -SourceZip D:\m2tw-2022.zip -Config Release -Target all
```

For an extracted source folder:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\provision-and-build.ps1 `
  -SourceDir D:\m2tw-2022 -Config Release -Target all
```

If the machine does not have an `F:` build volume, pass `-RepoPath C:\m2tw` and
`-PipelineRoot C:\m2tw-ci` (with enough free disk).

The Visual Studio 2026 profile is selected with `-VsProfile` (default `minimal`).
Add `-VsProfile readme` for the repository-README parity toolchain and
`-InstallOptionalTools github_desktop` for the optional GitHub Desktop GUI; if
Visual Studio 2026 is already installed and may be upgraded in place, add
`-ModifyExistingVs` (without it existing installations are never modified):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\provision-and-build.ps1 `
  -PrerequisitesOnly -VsProfile readme -ModifyExistingVs `
  -InstallOptionalTools github_desktop -PreflightReportPath C:\Temp\preflight.json
```

## What it installs

| Component | Default source | Notes |
|---|---|---|
| Git for Windows 2.55 | GitHub release asset | silent install, `C:\Program Files\Git\cmd` |
| Python 3.15 x64 | python.org installer | silent, `py.exe`/`python.exe` on PATH |
| 7-Zip 26.05 | 7-zip.org MSI | SHA-256 verified; needed by `build.py` |
| NuGet CLI | dist.nuget.org (latest) | copied to `F:\tools\nuget.exe` |
| Visual Studio 2026 Community | Microsoft CDN / `aka.ms/vs/insiders/vs_community.exe` | channel and components depend on `-VsProfile`; see below |
| vcpkg | source tree `bootstrap_vcpkg.bat` | bootstrap retried up to 3 times, 30 s apart by **both** the provisioner (`Invoke-VcpkgBootstrap`) and the build engine; then `vcpkg install --triplet x64-windows-static-md` / `integrate install` |
| NuGet packages | source: `nuget restore`, else `msbuild /t:Restore /p:RestorePackagesConfig=true` | restored when `packages\Microsoft.DXSDK.D3DX...` is absent |
| GitHub Desktop **optional** | winget, else central.github.com latest installer | only with `-InstallOptionalTools github_desktop`; never needed for a build |

The installer download cache defaults to `C:\ProgramData\m2tw-ci\cache` and is
reused on subsequent runs; the rotating Insiders bootstrapper and the GitHub
Desktop "latest" installer are re-downloaded each requested run and their
SHA-256 values are recorded in the log/result.

## Visual Studio 2026 profiles

`-VsProfile` selects what Visual Studio 2026 is installed (or checked for):

| Profile | Channel | Content | Approx. download / installed |
|---|---|---|---|
| `minimal` (default) | from `-VsChannel` (`Stable` by default) | build-only: C++ desktop workload (no .NET workloads), `VC.Tools.x86.x64`, Windows 11 SDK `10.0.26100.0`, ATL/MFC | 4,500 MB / 15,000 MB |
| `readme` | **Insiders** always | an attempt to mirror the workload/component list in the m2tw repository README step 3: .NET desktop development, desktop C++ + game development with C++, latest **and Preview** MSVC/ATL/MFC, C++ Build Insights, profiling tools, Just-In-Time debugger, CMake tools, Boost.Test adapter, AddressSanitizer, vcpkg, IntelliCode, .NET dev tools, .NET Framework 4.8 dev tools, .NET Compiler Platform SDK, Git for Windows | ~9,000 MB / ~23,000 MB |

- The upstream README can change: the `readme` profile is a **best-effort
  mirror**, not a guarantee. The component IDs are the documented VS 2026
  workload/component IDs (the Preview rows do have published IDs:
  `Microsoft.VisualStudio.Component.VC.Preview.Tools.x86.x64`,
  `...VC.Preview.ATL`, `...VC.Preview.MFC`, alongside the stable
  `...VC.Tools.x86.x64` / `...VC.ATL` / `...VC.ATLMFC`).
- Sources: the m2tw README step 3
  (<https://github.com/<owner>/<game-repo>/blob/2022/README.md>) and Microsoft Learn's
  VS 2026 workload/component ID list.
- `minimal` is the recommended default and the configuration the build has been
  validated with; the Windows manager asks at first use and preselects it.
- The sizes are **estimates only** (Microsoft feeds/caches/updates change them);
  `Get-VisualStudioProfileEstimate` in `windows\lib\Prereqs.ps1` exposes the same
  numbers to the manager.
- The project pins the Preview MSVC toolset, but the stable v145 toolset is a
  tested fallback for this source. `-RequirePreviewToolset` makes a missing
  Preview marker fail the build instead of falling back. The `minimal` profile
  does not install the Preview toolset; `readme` does.
- Stable installs keep the pinned bootstrapper URL + SHA-256. The Insiders
  bootstrapper is a rotating `aka.ms` redirect, so no hash is pinned: its
  Authenticode signature must be valid (`Status = Valid`) and the observed
  SHA-256 is recorded in the log and result. A local bootstrapper can still be
  passed with `-VsInstallerPath`.
- The Windows manager's "Apply profile to an existing Visual Studio…" action and
  the CLI both use the **same** detection (`vswhere -requires <component>` per
  component) and the same argument builders.

### Existing Visual Studio 2026 installations

Existing installations are **never modified** unless `-ModifyExistingVs` is
passed:

- Build requirements already met, but the selected profile is incomplete:
  the run logs a warning and continues (exit code unaffected).
- Build requirements missing (MSBuild/C++ workload or the pinned SDK): the run
  fails with a clear error telling the user to re-run with `-ModifyExistingVs`,
  install/repair manually, or pass `-VsInstallerPath`.

With `-ModifyExistingVs` the provisioner uses the Visual Studio Installer
(`setup.exe`) of the existing installation:

1. `readme` profile only: `setup.exe modifySettings --installPath "<path>"
   --newChannelUri https://aka.ms/vs/18/insiders/channel --quiet`, then
   `setup.exe update --installPath "<path>" --quiet --norestart`;
2. `setup.exe modify --installPath "<path>" --add <each missing component>
   --includeRecommended --quiet --norestart`;
3. re-detect and record what changed (`visual_studio_modify` in the result JSON).

Channel detection is a documented **heuristic**: the install path contains
`Insiders`, or the channel URI recorded by the Visual Studio Installer in
`%ProgramData%\Microsoft\Visual Studio\Packages\_Instances\<id>\state.json` is
Insiders (which catches an in-place channel switch). The requested
channel/profile is always recorded in the log and result.

## Optional tools (GitHub Desktop)

`-InstallOptionalTools github_desktop` installs **GitHub Desktop**, a GUI for
cloning/browsing the private repository. It is optional:

- detection is read-only (`%LOCALAPPDATA%\GitHubDesktop\GitHubDesktop.exe`,
  `%ProgramFiles%\GitHub Desktop\GitHubDesktop.exe` (and the x86 equivalent),
  plus the HKCU/HKLM/WOW6432Node uninstall registry keys);
- installation prefers `winget.exe`
  (`winget install --id GitHub.GitHubDesktop --exact --silent
  --accept-package-agreements --accept-source-agreements`), then falls back to
  the direct installer from
  `https://central.github.com/deployments/desktop/desktop/latest/win32`
  (Authenticode-verified, run with `--silent`, SHA-256 recorded);
- it is **never installed automatically**: only an explicit
  `-InstallOptionalTools github_desktop` installs it (the Windows manager uses
  the `-PrerequisitesOnly` flow for that), and a failed optional install never
  fails the run: the result records `github_desktop.ok = false` with the reason
  and the exit code stays 0 (required tools still govern the exit code);
- GitHub Desktop does **not** provide credentials to the build engine: the engine
  uses its own `git.exe` (and `GIT_TERMINAL_PROMPT=0`), so a private-repository
  clone by the engine still needs its own working git credentials.

The Windows manager shows it as an optional row and installs it only when the
user clicks that row's action; it is not part of the required prerequisite
summary.

## Source handling

- `-SourceZip` is expanded under `F:\m2tw-ci\src-staging`, the source root that
  contains `romans.sln` + `medieval2.sln` is found, and the tree is copied to
  `-RepoPath`.
- `-SourceDir` is copied the same way. If the source is already at `-RepoPath`,
  it is used in place.
- Read-only attributes are cleared before building.
- A source containing `.git` is reused only if its worktree is clean. A source
  without `.git` gets a deterministic synthetic import commit (fixed author and
  timestamp), so `src\git_version.h` and `build.ps1`'s commit check work.
- `core.autocrlf=false` is set (and persisted with `git config`) for an
  existing `.git` as well as for the synthetic repo, before any source
  preparation/build; the upstream guide requires autocrlf off because the repo
  mixes CRLF and LF on purpose.
- `-ForceSourceCopy` allows replacing a non-empty `-RepoPath`; without it the
  program refuses to overwrite an existing tree.

## Dependency repair and stale-unity recovery

`build.ps1` repairs missing dependencies before compiling and records what it
did (all additions are additive to the existing manifest/result JSON):

- **vcpkg:** when the luajit header is missing and `vcpkg.exe` is not
  bootstrapped, it runs `bootstrap_vcpkg.bat` with up to **3 attempts, 30 s
  apart** (upstream CI parity), then `vcpkg install --triplet
  x64-windows-static-md` and `vcpkg integrate install` as before. A clear error
  is raised if the bootstrap still fails after 3 attempts.
- **NuGet:** when `packages\Microsoft.DXSDK.D3DX.9.29.952.8` is missing, the
  solution(s) being built are restored before building (both for `-Target all`):
  `nuget.exe restore <sln>` when `nuget.exe` is available, otherwise
  `msbuild <sln> /t:Restore /p:RestorePackagesConfig=true` (the upstream
  `docs/HOW_COMPILE.md` method; `dotnet restore` does not restore
  `packages.config` C++ projects). The method is recorded as
  `preflight.restore` (`nuget`, `msbuild` or `skipped`).
- **Stale unity `C1083`:** on a failed full solution build the engine scans the
  build log for a unity `C1083` (`error C1083:` or `Cannot open source file:`
  mentioning `unity_*.cpp`), validates and deletes the affected
  `obj\<solution>\<project>-<Config>` directories (or the whole
  `obj\<solution>` directory if no project directory can be parsed), and
  retries the full build at most **2 times per solution**. Every cleanup is
  logged as `unity recovery: attempt N, removed <dirs>`; the manifest/result
  gain `build.solutions[]` (with `unity_recovery_attempts`),
  `build.unity_recovery[]` and the total `build.seconds`. If the retry still
  fails, the build fails with exit code 7 as before.
- On a truly fresh clone the first build may bootstrap vcpkg and need a second
  build (upstream gotcha); a no-change build is cheap.
- The build command line follows the upstream guide: the `NvTriStrip`
  prerequisite into the output tree first, then the full solution build with
  `/m`.

## Options

| Option | Meaning |
|---|---|
| `-SourceZip` / `-SourceDir` | source input (exactly one) |
| `-ReuseExistingRepo` | use `-RepoPath` in place; no staging |
| `-RepoPath` / `-PipelineRoot` / `-ToolsDir` | paths; defaults are the pipeline's `F:` paths |
| `-Config Fast\|Debug\|Release\|Bench\|Retail` | build config; default `Release`. `Fast`/`Bench` use the native zip packager |
| `-Target all\|romans\|medieval2\|rex\|m2ex\|rtw\|m2` | build target; default all |
| `-RunId` | log/outbox identifier; default timestamped |
| `-Commit` | optional expected source commit |
| `-PackageMode Auto\|BuildPy\|Native` | passed to build.ps1. `Auto` = `build-py` for Debug/Release/Retail and `native` for Fast/Bench; explicit `BuildPy` with Fast/Bench fails preflight (exit 3) |
| `-VsProfile minimal\|readme` | Visual Studio 2026 profile; default `minimal`. `readme` = Insiders + README-parity component list |
| `-VsChannel Stable\|Insiders` | Visual Studio channel for the `minimal` profile / fresh install; default Stable. The `readme` profile always uses Insiders |
| `-ModifyExistingVs` | allow switching the channel and adding missing components to an existing VS 2026 installation; without it existing installs are never modified |
| `-InstallOptionalTools github_desktop` | install the optional GitHub Desktop (winget first, then the direct installer). Default: no optional tools |
| `-VsInstallerPath` | local VS bootstrapper (overrides the channel/profile download; the profile components are still requested) |
| `-BuildScriptPath` | alternate build.ps1 |
| `-SkipInstall` | verify tools, do not install (never modifies Visual Studio) |
| `-SkipVcpkg` | skip vcpkg install/integrate (NuGet restore still runs) |
| `-SkipBuild` | stop after preparation |
| `-PreflightOnly` | only run build.ps1 preflight |
| `-CheckOnly` | no install/copy/build; report readiness |
| `-ForceSourceCopy` | replace a non-empty repo path |
| `-RequirePreviewToolset` | fail if the Preview MSVC marker is absent |

## Host runner options

`rex-provision-build.sh` accepts `--config`, `--target`, `--run-id`,
`--check-only`, `--preflight-only`, `--skip-install`, `--skip-vcpkg`,
`--skip-build`, `--force-source-copy`, `--reuse-existing`, `--keep-temp`, and
`--keep-remote-archive`. `--config` forwards any of the five supported configs
(`Fast`, `Debug`, `Release`, `Bench`, `Retail`) unchanged to
`provision-and-build.ps1`; `Fast`/`Bench` therefore produce `.zip` packages via
the native packager. On success it removes the uploaded source zip from the
guest unless `--keep-remote-archive` is given.

The host runner does **not** forward `-VsProfile`, `-ModifyExistingVs` or
`-InstallOptionalTools` (this file set changes only the Windows provisioner and
the Windows manager). For the `readme` profile or the optional GitHub Desktop,
invoke `provision-and-build.ps1` directly on the Windows machine (elevated), or
use the Windows manager, which passes those switches.

## Results

- Provision log: `F:\m2tw-ci\logs\provision-<run>.log`
- Provision result: `F:\m2tw-ci\state\provision-<run>.json`
- Build log/outbox: `F:\m2tw-ci\logs\<run>-build.log`,
  `F:\m2tw-ci\outbox\<run>\`
- The build `manifest.json` inside the outbox keeps its existing keys and adds
  the v0.0013 recovery/repair/timing keys described above
  (`build.solutions[]`, `build.unity_recovery[]`, `build.seconds`,
  `preflight.restore`).
- Exit codes: `0` success, `1` failure (stage-specific detail in log).
  `-PrerequisitesOnly` prints `PREREQUISITES_OK` and exits `0`; a failed optional
  tool (GitHub Desktop) is recorded but does **not** change the exit code.

### Preflight report (`-PreflightReportPath`)

Existing keys are unchanged (`schema`, `program`, `generated_utc`, `mode`,
`host`, `ok`, `missing`, `checks`). Additions:

- `checks.visual_studio` keeps `ok`, `msbuild`, `path`, `sdk_26100` and gains
  `channel` (`Stable` | `Insiders` | `''`), `profile` (`minimal` | `readme`),
  `profile_ok` (bool), `profile_missing` (component IDs still missing for the
  profile), `preview_toolset` (bool), `mfc` (bool) and `installer` (the
  `setup.exe` path, `''` when the Visual Studio Installer is absent);
- every check entry now also has `required` (`true` for the build prerequisites,
  `false` for optional tools); optional entries are never added to `missing` and
  never make `ok` false;
- `checks.github_desktop` = `{ ok, path, version, required=false, detail }` and a
  mirroring **top-level** `github_desktop` = `{ ok, path, version }`;
- `checks.vcpkg` is still included in the install/prerequisites modes and omitted
  in `-CheckOnly` (nothing is staged there).

### Provision result (`install` object)

Existing keys are kept (`git`, `python`, `sevenzip`, `nuget`,
`visual_studio` = install path, `msbuild`, `sdk_26100`, `channel`) and these are
added:

- `profile` — the `-VsProfile` used; `detected_channel` — the channel heuristic
  result for the detected installation (`Stable` | `Insiders` | `''`);
  `channel` — the effective install channel (Insiders for `readme`);
- `visual_studio_installer` — `{ profile, channel, source, path, sha256,
  signature }` for a fresh install (`source` is the URL or `VsInstallerPath`);
- `visual_studio_modify` — `{ applied, installer, channel_before, channel_after,
  channel_switch_requested, components_added }` when an existing installation
  was modified (`applied=false` when consent was not given and the profile was
  incomplete but the build requirements were met);
- `github_desktop` — `{ ok, path, version, requested, action, detail, installer,
  sha256, winget_exit }`; `action` is `not-requested` / `skipped` /
  `already-present` / `installed-winget` / `installed-download` / `failed`.

All reads are read-only except when installing/modifying, and every version,
path, URL and SHA-256 is recorded for review.

## Requirements / caveats

- Windows 10/11 x64, elevated PowerShell, internet access.
- Roughly 45–60 GiB free on the repo drive for VS + SDK + source + build
  outputs; the VS install also needs several GiB on `C:`. The `readme` profile is
  roughly twice the Visual Studio size of `minimal` (~9 GB download / ~23 GB
  installed, estimates only).
- Visual Studio installation is unattended but can take 30–60 minutes and may
  request a reboot (exit code 3010). Reboot and re-run if the first build cannot
  find MSBuild/SDK. A `-ModifyExistingVs` channel switch + update is also long
  and may need a reboot before the Preview components appear.
- If Microsoft changes a Visual Studio bootstrapper URL, pass a local
  `-VsInstallerPath` or update the script's VS URL/SHA constants. If Microsoft
  changes the Insiders `aka.ms` bootstrapper URL or its Authenticode chain, the
  signature check fails closed (the download is not executed).
- The `readme` profile is a best-effort mirror of the m2tw repository README
  step 3: upstream can change that list, so `profile_ok=false` / missing
  component IDs in the preflight report should be read as "upstream mapping may
  need updating", not as a broken build. The build still only requires MSBuild +
  the pinned Windows SDK.
- `-ModifyExistingVs` is the **only** way an existing Visual Studio 2026
  installation is touched (channel switch + component adds). Without it, the
  script warns when the profile is incomplete but the build requirements are met,
  and fails with an actionable error when they are not.
- GitHub Desktop is optional: it needs `winget.exe` or internet access to
  central.github.com, does not provide credentials to the build engine's `git.exe`
  and is never installed during a build. Its failures are recorded, not fatal.
- Channel detection is a heuristic (install path contains `Insiders`, plus the
  channel URI in the Visual Studio Installer instance state file); if neither is
  readable the requested profile/channel recorded in the result is authoritative,
  even though a channel switched in place may not be detectable from the path.
- This program covers a Windows machine that already has an OS and local
  access to the source. Creating the Windows VM, installing OpenSSH, and
  bootstrapping SSH remain the existing Stage 2 pipeline steps.
- Do not put sensitive or private data in the source archive. The program
  only downloads public tooling.

## Examples

```powershell
# Check readiness only (default minimal profile)
.\provision-and-build.ps1 -CheckOnly -ReuseExistingRepo -RepoPath F:\m2tw

# Already-provisioned machine, no install, preflight only
.\provision-and-build.ps1 -SkipInstall -PreflightOnly -SourceDir D:\m2tw-2022

# Prepare source and vcpkg/NuGet without compiling
.\provision-and-build.ps1 -SourceZip D:\m2tw-2022.zip -SkipBuild

# Build both games in Release
.\provision-and-build.ps1 -SourceZip D:\m2tw-2022.zip -Config Release -Target all

# Fast iteration build: native zip packager -> REX-Fast.zip / M2EX-Fast.zip
.\provision-and-build.ps1 -SourceZip D:\m2tw-2022.zip -Config Fast -Target all

# Retail shipping build (upstream build.py -> REX-Retail.7z / M2EX-Retail.7z)
.\provision-and-build.ps1 -SourceZip D:\m2tw-2022.zip -Config Retail -Target all

# Prerequisites only, repository-README parity profile; allow modifying an
# existing Visual Studio 2026 (Insiders channel + missing components) and install
# the optional GitHub Desktop
.\provision-and-build.ps1 -PrerequisitesOnly -VsProfile readme -ModifyExistingVs `
  -InstallOptionalTools github_desktop -PreflightReportPath C:\Temp\preflight.json

# Fresh minimal toolchain, then build (unchanged default behaviour)
.\provision-and-build.ps1 -SourceZip D:\m2tw-2022.zip -VsProfile minimal -Config Release -Target all
```
