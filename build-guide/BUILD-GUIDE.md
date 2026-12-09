# Building REX & M2EX in a Windows VM (VirtualBox)

Target: compile the `m2tw` engine tree (REX = Rome: Total War, M2EX = Medieval II)
inside a Windows 11 guest. Derived from the tree's own `README.md` build section,
the upstream build guide
[`docs/HOW_COMPILE.md`](https://github.com/<owner>/<game-repo>/blob/2022/docs/HOW_COMPILE.md)
(branch `2022`, commit `52ef1850`; the repository is private, access required),
its CI workflow (`.github/workflows/build.yml`), and the project files.
The build flow, configuration matrix and build-time numbers below mirror HOW_COMPILE;
the VM-specific sections (sizing, source staging, Visual Studio profiles) are this
tool's additions.

## 0. TL;DR

1. Put the source at a short path in the guest, e.g. `C:\dev\m2tw` (not on a shared folder,
   and not on a `\\wsl$` path - HOW_COMPILE section 9).
2. Install **Visual Studio 2026** with the *Desktop development with C++* workload, including the
   **MSVC Build Tools (Latest + Preview)**, Windows 11 SDK, C++ MFC/ATL and C++ Build Insights
   (HOW_COMPILE section 1; the repository-README parity recipe of section 4.1). The Windows
   manager's recommended **minimal** profile skips the Preview components and builds with the
   stable toolset as fallback.
3. `git config --global core.autocrlf false` (before cloning), clone the private repo, branch `2022`.
4. Workloads -> `packages.config` restore
   (`msbuild <sln> /t:Restore /p:RestorePackagesConfig=true`, or `nuget restore`) ->
   `bootstrap_vcpkg.bat` -> `vcpkg install` -> build.
5. `build-rex-m2ex.cmd` (next to this file) runs steps 4-5 unattended and accepts the five
   configurations the auto builder supports: `Fast`, `Debug`, `Release`, `Bench`, `Retail`
   (see section 1.1 for the full upstream matrix and how the tool packages each one).

Artifacts: `bin\romans\<Config>\REX.exe` and `bin\medieval2\<Config>\M2EX.exe`.

## 0.1 Automated pipeline (Linux host, Stages 1-5 complete)

The Linux host has an automated, dual-game pipeline under `$HOME/m2tw-build-tool/`:

- `rex-import-source.sh` accepts a local clone, ZIP, or directory; validates both games
  (`romans.sln`/`medieval2.sln`, `data_rtw/`, `data_m2tw/`, `runtime/`); rejects
  Windows-incompatible paths; and produces seed / thin-delta git bundles.
- `rex-doctor.sh` / `rex-status.sh` provide read-only preflight and status.
- `rex-build.sh` handles VM start, seed/delta selection, apply, build, verification, atomic
  publish, newest-only retention, and VM stop.
- `rex-menu.sh`, `rex-cleanup.sh`, `pipeline/tests/linux-only.sh`, and `pipeline/RUNBOOK.md`
  provide the interactive/cleanup/test/runbook layer.
- `provision-and-build.ps1` handles a fresh Windows machine without the prebuilt VM.

See `$HOME/m2tw-build-tool/README.md`, `PLAN.md`, and `pipeline/RUNBOOK.md`. The manual
VM steps in this guide remain the reference/fallback path.

The pipeline exposes the same five configurations (`Fast`, `Debug`, `Release`, `Bench`,
`Retail`), packages `Fast`/`Bench` with its native zip packager (section 1.1), and when the
first build after an upstream reshuffle fails with the stale-unity
`error C1083 ... unity_*.cpp` state it cleans up and retries automatically (section 9).

## 1. What is being built

| Solution | Product | Output |
| --- | --- | --- |
| `romans.sln` | **REX** | `bin\romans\<Config>\REX.exe` |
| `medieval2.sln` | **M2EX** | `bin\medieval2\<Config>\M2EX.exe` |

- x64 **only** - Win32/x86 is no longer supported (`README.md`, "Build Configurations").
- Eight configurations (five MSVC builds plus three clang/san variants); the auto builder tool
  supports the five MSVC ones it can package. Section 1.1 has the full matrix, how to choose
  one, and how the tool packages each.
- Required toolchain, as pinned in the project files:
  - PlatformToolset **`v145`** (Visual Studio 2026 / MSVC 14.5x)
  - `WindowsTargetPlatformVersion` **`10.0.26100.0`** (Windows 11 SDK 24H2)
  - `Directory.Build.Props` resolves the **Preview** MSVC toolset dynamically by reading
    `<VS>\VC\Auxiliary\Build\Microsoft.VCToolsVersion.Preview.txt`. If that file is missing,
    MSBuild falls back to the stable toolset and warns:
    `m2tw: MSVC preview toolset could not be resolved from the VS install...`
- Not a CMake build: MSBuild `.sln`/`.vcxproj`. `build.py` + `scons` are only for packaging
  data packs / releases (see section 8).

### 1.1 Build configurations (upstream matrix)

This is the upstream matrix from `docs/HOW_COMPILE.md` section 3 and `README.md`
"Build Configurations", plus what the auto builder does with each one:

| Config | Optimised | Debug info | Warnings | Asserts | Use it for | Auto builder |
| --- | --- | --- | --- | --- | --- | --- |
| **Fast** | no (`/Od`) | none | off | dialog | the quickest compile check of an edit; no PDB | supported - native zip packager |
| **Debug** | no | `/Z7` | W4 + `/analyze` | dialog | stepping through code | supported - upstream `build.py` (`.7z`) |
| **Release** | `/O2` | `/Z7` | W4 + `/analyze` | dialog | testing an optimised build of your change, and seeing its warnings | supported - upstream `build.py` (`.7z`) |
| **Bench** | `/O2` | `/Z7` | off | dialog | profiling (no LTCG keeps stacks readable) | supported - native zip packager |
| **Retail** | `/O2` + LTCG (`/GL`) | `/Z7` | off | logged only (`FINAL_RELEASE`) | what players get: releases and nightlies | supported - upstream `build.py` (`.7z`) |
| **Debug-san**, **Bench-clang**, **Retail-clang** | ClangCL builds | n/a | n/a | n/a | sanitizers and clang comparisons | **not supported** (needs ClangCL + clang vcpkg triplets) |

`Retail` is the only configuration with `FINAL_RELEASE`: in every other one an `OZ_ASSERT`
opens a dialog instead of logging, and some dev-only code is compiled in. Iterate in
**`Fast`** (compile check) or **`Release`** (optimised test, shows warnings), not `Retail` -
section 6.4 has the measured times.

"Auto builder" is this tool's automated pipeline (host `rex-build.sh`, the Linux GUI and the
Windows manager). Its five configurations are `Fast`, `Debug`, `Release`, `Bench`, `Retail`
(in that order in the UI lists); `Retail` is the shipping configuration. The three
clang/san configurations are rejected with a clear message. Packaging per configuration:

| Config | Packaged by | Artifact in the run outbox |
| --- | --- | --- |
| `Debug`, `Release`, `Retail` | the tree's upstream `build.py` (unchanged flags/layout) | `<GAME>-<Config>.7z` (e.g. `REX-Release.7z`) |
| `Fast`, `Bench` | the tool's **native zip packager** (`build.py` cannot select these configs) | `<GAME>-<Config>.zip` (e.g. `M2EX-Fast.zip`) |

The native packager copies the built exe, `runtime\`, the modder `tools\`, `steam_appid.txt`
and the game data tree into a zip. `Fast`/`Bench` are dev configurations: use them for quick
iteration, not for distribution.

## 2. VM sizing

The build is a large C++ codebase (~18k tracked files in the `52ef1850` tree) plus a vcpkg
dependency tree.

| Resource | Minimum | Comfortable |
| --- | --- | --- |
| vCPU | 4 | 8 (must not exceed host logical cores minus a few) |
| RAM | 8-12 GB | 16-24 GB |
| Disk (free in guest) | ~35 GB | 60 GB+ |

- The default 80 GB VDI is enough if the guest starts with ~50 GB free; VM used space grows
  fast (vcpkg tree + `Debug` objects/PDBs can add 15-25 GB). To grow it, on the host with the
  VM shut down: `VBoxManage modifymedium disk "<vm>.vdi" --resize 153600` (MB), then extend
  the partition in the guest's Disk Management.
- No GPU, 3D acceleration or Guest Additions are needed to **compile**. Guest Additions are
  still worth installing for shared folders, clipboard and time sync.

## 3. Getting the source into the guest

The repo is private (`https://github.com/<owner>/<game-repo>`, invitation required). Two options:

**A - clone inside the guest (recommended; you get `.git` and can `git pull` later).**

```bat
git config --global core.autocrlf false
git config --global core.longpaths true
git clone https://github.com/<owner>/<game-repo>.git C:\dev\m2tw
cd /d C:\dev\m2tw && git checkout 2022
```

`core.autocrlf false` is required: the repo contains files sensitive to CRLF vs LF
(`README.md` step 1, `.gitattributes`).

If you prefer **GitHub Desktop** (what `GIT.md` in the repo recommends): it bundles its own Git
and honours the global git config, so run `git config --global core.autocrlf false` **before**
cloning there too - the line endings are decided at checkout time and cannot be fixed afterwards
without re-cloning.

**B - copy an existing checkout in.** Zip the tree on the host, drop it in the VirtualBox
shared folder, extract inside the guest to `C:\dev\m2tw`. Do **not** build directly off the
shared folder - it is exposed to the guest as a network share (VirtualBox manual, ch. 4),
which is slow and timestamp-prone for MSBuild/vcpkg/NuGet traffic.

Keep the path short (`C:\dev\m2tw`, not `C:\Users\<you>\Documents\...`); the deepest path in
the tree is ~152 characters, so a long parent directory can hit MAX_PATH.

## 4. Install the toolchain

### 4.1 Visual Studio 2026 (Latest + Preview toolset)

HOW_COMPILE section 1 asks for **Visual Studio 2026** with the *Desktop development with C++*
workload, including the **MSVC Build Tools (Latest + Preview)**, Windows 11 SDK, C++ MFC/ATL
and C++ Build Insights. The `v145` toolset itself ships in stable VS 2026, but the project
wants the **Preview** MSVC/ATL/MFC components too; the repository README gets them from the
**Community Edition *Insiders*** channel (Installer > More > Update Settings > channel =
*Insiders* > Update), and the tool's *readme* profile installs the same component set.

The automated Windows build tool (`pipeline\guest\provision-and-build.ps1 -VsProfile`) and the
**Windows-only build manager** define two profiles; the manager asks the user once at first use
and preselects the recommended default:

- **minimal** (recommended default, build-only; Stable channel by default): C++ desktop
  workload, MSVC `v145` x64/x86 toolset, Windows 11 SDK `10.0.26100.0`, C++ ATL/MFC. It does not
  install the Preview toolset; `Directory.Build.Props` then falls back to the stable toolset with
  a warning. This is the configuration the pipeline has been exercised with.
- **readme** ("Repository README parity"; Insiders channel): the full workload/component list
  below. It is an **attempt to mirror** the m2tw README step 3 - upstream can change it - and it
  is much bigger (roughly 9 GB download / 23 GB installed, estimates). Use it when you also work
  in the IDE and want the repository's own recipe.

The manual recipe in this section mirrors the **readme** profile (what the README asks for). The
components are installed with the official VS 2026 bootstrapper; an existing Visual Studio 2026
installation is only modified (channel switch + missing components) when that is explicitly
allowed (`-ModifyExistingVs`, or the manager's prompt).

**GitHub Desktop is optional**: it is a GUI git client (the repo's `GIT.md` recommends it), not
needed for a command-line build, and it does not provide credentials to the build engine's own
`git.exe`. The Windows manager/provisioner can install it on request
(`-InstallOptionalTools github_desktop`); it is never required and never auto-installed.

Workloads (`README.md` step 3):
- **.NET desktop development** (Development tools for .NET, .NET Framework 4.8 dev tools)
- **Desktop development with C++**: MSVC Build Tools x64/x86 (**Latest and Preview**),
  C++ Build Insights, C++ profiling tools, C++ CMake tools, Test Adapter for Boost.Test,
  **Windows 11 SDK**, **vcpkg package manager**, **C++ MFC for x64/x86 (Latest MSVC)**,
  MSVC AddressSanitizer
- **Game development with C++**: MSVC Build Tools x64/x86, Windows 11 SDK, vcpkg
- Individual components: **MSVC Build Tools for x64/x86 (Preview)**, **C++ ATL (MSVC Preview)**,
  **C++ MFC (MSVC Preview)**, .NET Compiler Platform SDK, Git for Windows

The Preview rows **do have published component IDs** (this guide previously claimed they did
not); VS 2026 uses them in its workload/component list:

| README item | Component ID |
| --- | --- |
| MSVC Build Tools x64/x86 (Latest) | `Microsoft.VisualStudio.Component.VC.Tools.x86.x64` |
| MSVC Build Tools x64/x86 (Preview) | `Microsoft.VisualStudio.Component.VC.Preview.Tools.x86.x64` |
| C++ ATL (Latest) | `Microsoft.VisualStudio.Component.VC.ATL` |
| C++ MFC (Latest) | `Microsoft.VisualStudio.Component.VC.ATLMFC` |
| C++ ATL (MSVC Preview) | `Microsoft.VisualStudio.Component.VC.Preview.ATL` |
| C++ MFC (MSVC Preview) | `Microsoft.VisualStudio.Component.VC.Preview.MFC` |
| .NET desktop development | `Microsoft.VisualStudio.Workload.ManagedDesktop` |
| Desktop development with C++ | `Microsoft.VisualStudio.Workload.NativeDesktop` |
| Game development with C++ | `Microsoft.VisualStudio.Workload.NativeGame` |
| C++ Build Insights | `Microsoft.VisualStudio.Component.CppBuildInsights` |
| C++ profiling tools | `Microsoft.VisualStudio.Component.VC.DiagnosticTools` |
| .NET profiling tools | `Microsoft.VisualStudio.Component.DiagnosticTools` |
| Just-In-Time debugger | `Microsoft.VisualStudio.Component.Debugger.JustInTime` |
| C++ CMake tools for Windows | `Microsoft.VisualStudio.Component.VC.CMake.Project` |
| Test Adapter for Boost.Test | `Microsoft.VisualStudio.Component.VC.TestAdapterForBoostTest` |
| MSVC AddressSanitizer | `Microsoft.VisualStudio.Component.VC.ASAN` |
| vcpkg package manager | `Microsoft.VisualStudio.Component.Vcpkg` |
| IntelliCode | `Microsoft.VisualStudio.Component.IntelliCode` |
| Development tools for .NET | `Microsoft.NetCore.Component.DevelopmentTools` |
| .NET Framework 4.8 dev tools | `Microsoft.Net.ComponentGroup.4.8.DeveloperTools` |
| .NET Compiler Platform SDK | `Microsoft.Component.CodeAnalysis.SDK` |
| Git for Windows | `Microsoft.VisualStudio.Component.Git` |
| Windows 11 SDK | `Microsoft.VisualStudio.Component.Windows11SDK.26100` |

Unattended variant (fresh Insiders install; this is the readme-profile argument set the
provisioner uses - the full list lives in `pipeline\guest\provision-and-build.ps1`):

```bat
vs_community.exe --quiet --wait --norestart --nocache --includeRecommended ^
  --add Microsoft.VisualStudio.Workload.ManagedDesktop ^
  --add Microsoft.VisualStudio.Workload.NativeDesktop ^
  --add Microsoft.VisualStudio.Workload.NativeGame ^
  --add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 ^
  --add Microsoft.VisualStudio.Component.VC.Preview.Tools.x86.x64 ^
  --add Microsoft.VisualStudio.Component.Windows11SDK.26100 ^
  --add Microsoft.VisualStudio.Component.VC.ATL ^
  --add Microsoft.VisualStudio.Component.VC.ATLMFC ^
  --add Microsoft.VisualStudio.Component.VC.Preview.ATL ^
  --add Microsoft.VisualStudio.Component.VC.Preview.MFC ^
  --add Microsoft.VisualStudio.Component.CppBuildInsights ^
  --add Microsoft.VisualStudio.Component.Debugger.JustInTime ^
  --add Microsoft.VisualStudio.Component.VC.DiagnosticTools ^
  --add Microsoft.VisualStudio.Component.VC.CMake.Project ^
  --add Microsoft.VisualStudio.Component.VC.TestAdapterForBoostTest ^
  --add Microsoft.VisualStudio.Component.VC.ASAN ^
  --add Microsoft.VisualStudio.Component.Vcpkg ^
  --add Microsoft.VisualStudio.Component.IntelliCode ^
  --add Microsoft.NetCore.Component.DevelopmentTools ^
  --add Microsoft.Net.ComponentGroup.4.8.DeveloperTools ^
  --add Microsoft.VisualStudio.Component.DiagnosticTools ^
  --add Microsoft.Component.CodeAnalysis.SDK ^
  --add Microsoft.VisualStudio.Component.Git
```

`winget install --id Microsoft.VisualStudio.Community.Insiders --exact --silent
--accept-package-agreements --accept-source-agreements` is an alternative way to get the
Insiders bootstrapper; `-VsProfile` uses the official `aka.ms/vs/insiders/vs_community.exe`
bootstrapper directly (its Authenticode signature is verified and its SHA-256 is recorded - the
rotating URL is not pinned by hash; the Stable bootstrapper still is).

Bandwidth-limited VM: build an offline layout on a networked machine with
`vs_Community.exe --layout C:\VS2026Layout --lang en-US --add ...` then install in the guest
with `--noweb`.

No sign-in/licence gate blocks a command-line build (Community is free for normal use; the
IDE may nag periodically).

### 4.2 Verify the two version pins before building

```bat
dir "C:\Program Files\Microsoft Visual Studio\18\*\VC\Auxiliary\Build\Microsoft.VCToolsVersion.Preview.txt"
dir "C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0"
```

Both must exist for the readme-parity recipe above. If the first is missing, the Preview MSVC
component/channel is missing: you get the toolset warning and possibly mismatched vcpkg binaries
(you can also pin a version explicitly with `-p:VCToolsVersion=<ver>`). If the second is missing,
select the Windows 11 SDK 26100 explicitly - `--includeRecommended` alone does not guarantee it.
With the **minimal** profile the Preview marker is expected to be absent: the build falls back to
the stable `v145` toolset with a warning (`-RequirePreviewToolset` turns a missing Preview marker
into a build failure).

### 4.3 Other tools

| Tool | Why | How |
| --- | --- | --- |
| Git for Windows | clone/pull | VS component, or `winget install Git.Git` |
| **nuget.exe** (or MSBuild `/t:Restore`) | restore `Microsoft.DXSDK.D3DX` from `packages.config` | <https://dist.nuget.org/win-x86-commandline/latest/nuget.exe> -> put on `PATH`; without it, use `msbuild <sln> /t:Restore /p:RestorePackagesConfig=true` |
| Python 3 | only for `build.py` release packaging | python.org |
| 7-Zip | only for release packaging (hard-coded `C:/Program Files/7-Zip/7z.exe`) | 7-zip.org |
| GitHub Desktop (**optional**) | GUI for cloning/browsing the private repo; not needed for a command-line build, and it does not give the build engine credentials | installer from desktop.github.com, or the Windows manager/provisioner's optional install (`-InstallOptionalTools github_desktop`) |

`nuget.exe`, not `dotnet restore`: the tree uses `packages.config` (the README's own
`Remove-Item -Recurse -Force packages/` proves the classic layout), which the dotnet CLI does
not support. If you do not have `nuget.exe`, restore through MSBuild instead - this is the
upstream HOW_COMPILE method: `msbuild romans.sln /t:Restore /p:RestorePackagesConfig=true`
(the same for `medieval2.sln`). The auto builder falls back to exactly that command when
`nuget.exe` is missing.

## 5. Restore dependencies

Run everything from the repo root.

```bat
cd /d C:\dev\m2tw

rem --- vcpkg: clones microsoft/vcpkg into .\vcpkg and bootstraps it
call bootstrap_vcpkg.bat
vcpkg\vcpkg.exe install --triplet x64-windows-static-md
vcpkg\vcpkg.exe integrate install

rem --- NuGet (D3DX9 headers/libs) -> creates packages\ at the repo root
rem     No nuget.exe? Restore through MSBuild instead (upstream HOW_COMPILE method):
rem     msbuild romans.sln /t:Restore /p:RestorePackagesConfig=true
rem     msbuild medieval2.sln /t:Restore /p:RestorePackagesConfig=true
nuget restore romans.sln
nuget restore medieval2.sln
```

- `bootstrap_vcpkg.bat` is idempotent and also runs from the build itself when needed; on a
  fresh, network-limited machine the auto builder retries a failed bootstrap up to 3 times,
  30 s apart, before it gives up.
- Triplet is `x64-windows-static-md` (static libs, dynamic CRT). It is also set in
  `Directory.Build.Props`, but you still need this install step to populate `vcpkg_installed\`.
- `vcpkg integrate install` matters for command-line MSBuild: Visual Studio injects vcpkg
  include/lib paths by itself, plain `msbuild.exe` does not, and you get
  "cannot open include file 'boost/...'" otherwise.
- `packages\` must end up **next to `romans.sln`** (repo root): the projects reference it as
  `..\..\..\packages\Microsoft.DXSDK.D3DX.9.29.952.8\...`, so a restore run from a
  subdirectory leaves `d3dx9.h` unfindable.
- `BaseClasses` (DirectShow) is not in the default build. If the link fails with
  `cannot open input file 'strmbasd.lib'`, build the `BaseClasses` project once
  (section 6.2); the helper script always does this for you.
- vcpkg needs VS installed with the **English** language pack to locate a complete toolset.

### The one dependency trap that actually bites command-line builds

An earlier revision of the tree shipped a root `build.log` from a real failed build (upstream
later untracked the 27 MB file). The reason was a vcpkg path bug, not a code bug:

```
exh\boost.h(18,1): fatal error C1083: Cannot open include file: 'boost/smart_ptr.hpp'
```

The install ran with `--x-install-root=...\vcpkg_installed\x64-windows-static-md\` *and*
`--triplet x64-windows-static-md`, so vcpkg appended the triplet a second time:
`vcpkg_installed\x64-windows-static-md\x64-windows-static-md\include` (831 occurrences in the
log; the correct single-triplet path: none). Fix - pass the **parent** directory:

```
/p:VcpkgManifestInstall=false /p:VcpkgInstalledDir="C:\dev\m2tw\vcpkg_installed"
```

`vcpkg.targets` appends `\$(VcpkgTriplet)` itself, so the parent directory is correct. If you
use Visual Studio's own build you can skip this; from a plain shell it is the difference between
`C1083: boost/smart_ptr.hpp` and a successful compile.

## 6. Build

### 6.1 Automated

```bat
build-rex-m2ex.cmd             :: Debug (default), both games
build-rex-m2ex.cmd Fast        :: Fast, both games
build-rex-m2ex.cmd Release     :: Release, both games
build-rex-m2ex.cmd Bench       :: Bench, both games
build-rex-m2ex.cmd Retail      :: Retail, both games
build-rex-m2ex.cmd Debug romans
```

It locates MSBuild with `vswhere`; bootstraps vcpkg if missing (up to 3 attempts, 30 s
apart); restores NuGet (`nuget restore`, or `msbuild <sln> /t:Restore
/p:RestorePackagesConfig=true` when `nuget.exe` is not on `PATH`); builds the build-order
prerequisites (`NvTriStrip`, then `BaseClasses`) and then the full solution with `/m`.
Configurations: `Fast|Debug|Release|Bench|Retail`; targets: `all|romans|medieval2`.
The helper only compiles - packaging is the auto builder's job (sections 1.1 and 8). The
automated pipeline builds the same sequence through its own engine
(`pipeline/guest/build.ps1`, which invokes MSBuild directly and adds the stale-unity
auto-recovery of section 9); this helper is the manual fallback.

### 6.2 By hand

This is the HOW_COMPILE section 2 command line: restore first (section 5), build the
`NvTriStrip` prerequisite once per configuration, then the full solution with `/m`.

```bat
rem MSBuild from the VS install (a Developer Command Prompt also works):
for /f "usebackq delims=" %i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -prerelease -requires Microsoft.Component.MSBuild -find MSBuild\**\Bin\amd64\MSBuild.exe`) do @set "MSBUILD=%i"

rem 0) packages.config restore, if not done yet (nuget restore also works)
"%MSBUILD%" romans.sln /t:Restore /p:RestorePackagesConfig=true /nologo /v:minimal
"%MSBUILD%" medieval2.sln /t:Restore /p:RestorePackagesConfig=true /nologo /v:minimal

rem 1) build-order prerequisites (see 6.3), once per configuration
"%MSBUILD%" romans.sln /t:NvTriStrip /p:Configuration=Debug /p:Platform=x64 /nologo /v:minimal
"%MSBUILD%" romans.sln /t:BaseClasses /p:Configuration=Debug /p:Platform=x64 /nologo /v:minimal

rem 2) the game(s): NvTriStrip first, then the full solution with /m
"%MSBUILD%" romans.sln /p:Configuration=Debug /p:Platform=x64 /m /nologo /v:minimal
"%MSBUILD%" medieval2.sln /p:Configuration=Debug /p:Platform=x64 /m /nologo /v:minimal
```

- `/m` is required for a reasonable build time.
- The `NvTriStrip` step builds the prerequisite into the output tree; upstream CI runs it
  once per configuration (HOW_COMPILE section 2). Use the same `/p:Configuration=<Config>`
  for the prerequisites and the full build.
- To build only one game, run just that solution's commands (`romans.sln` for REX,
  `medieval2.sln` for M2EX).

If the vcpkg headers are still not found from a plain shell, add what CI adds:

```
/p:VcpkgManifestInstall=false /p:VcpkgInstalledDir="C:\dev\m2tw\vcpkg_installed"
```

(`defaults.props` points `VcpkgInstalledDir` at `vcpkg_installed\$(VcpkgTriplet)\`, while
command-line `vcpkg.targets` appends the triplet itself - hence the parent directory.)

### 6.3 In Visual Studio

Open `romans.sln` / `medieval2.sln`, restore NuGet (Solution Explorer > right-click solution >
Restore NuGet Packages), then Build Solution.

- `cannot open input file 'strmbasd.lib'` -> build the **`BaseClasses`** project once
  (DirectShow; deliberately excluded from the standard build).
- Decide the config in the toolbar: `Fast` is the quickest compile check, `Debug` is for
  stepping through code, `Release` catches warnings, `Retail` is what ships (section 1.1).

A cold build is slow: dozens of vcpkg ports (boost-spirit/regex/fmt build from source),
~18k tracked files, 18 (romans) / 23 (medieval2) MSBuild projects in the solutions.
HOW_COMPILE measures a clean
`medieval2.sln` Release build at 990 s on a 12-thread PC; CI allows 40 minutes on a hosted
runner, and on a 4-vCPU VM expect longer. Subsequent builds are incremental (section 6.4).

Compile-only check (no packaging, no 7-Zip):

```bat
py util/check_build.py -c Debug -g all
```

### 6.4 Build times and the fast dev loop

Measured in HOW_COMPILE section 4 on a 12-thread PC (`medieval2.sln`); "one `.cpp`" is a
large gameplay file edited, "header" is `faction.h`, which 260 files include:

| Change | Fast | Release | Retail |
| --- | --- | --- | --- |
| nothing (no-change build) | 8 | 9 | 8 |
| one `.cpp` | **22** | **74** | 416 |
| widely included header | 58 | 312 | ~490 |
| clean build | 468 | 990 | 942 |

- **Iterate in `Fast` or `Release`, not `Retail`.** A Retail build re-runs link-time code
  generation for the whole program on every change: ~370 s of the 416 s one-file build is the
  link, while Release links the same change in ~25 s.
- A one-file edit recompiles that file's **unity bundle** (up to 94 files in the game
  projects), not just the file - ~36 s in Release, ~15 s in Fast.
- **Header edits are the expensive kind**: a widely included header recompiles most bundles.
  Forward-declare where you can, and keep heavy includes out of widely used headers.
- A no-change build is free, so rebuilding after a `git pull` only costs what actually changed.
- This is also why the auto builder defaults to `Release` and why `Retail` is for
  releases/nightlies: these numbers are relative, and a VM is slower than the 12-thread PC.

### 6.5 How the build is organised

Short version of HOW_COMPILE section 5 - useful when a build behaves oddly:

- **Unity builds.** MSBuild concatenates `.cpp` files into `unity_*.cpp` bundles
  (`EnableUnitySupport`). The bundle size is **fixed** in `defaults.props`: **94 files for the
  `medieval2`/`romans` game projects, 8 for libraries**. It used to follow the CPU thread
  count, so a group could collide on one machine but not another. Files that cannot share a
  translation unit set `IncludeInUnityFile=false`.
- **Header units instead of a PCH.** The `hdr`/`exh` projects build the shared headers
  (`header_units.h`, `pch.h`, `game_pch.h`, the STL, boost, fmt, DirectX and Windows headers)
  as C++ header units; every TU picks them up through `TranslateIncludes`
  (`/translateInclude`). The classic PCH is only used by the clang configurations.
- **MultiToolTask.** `defaults.props` sets both `UseMultiToolTask` **and** `MultiProcCL`
  (setting only the first was a silent no-op: `MultiProcCL` is what `cl` scheduling reads).
- **Shaders.** `Shaders.vcxproj` compiles 134 shaders as `FxCompile` items plus another 269
  `fxc` entry points through custom build steps. `MaxItemsInBatch=1` gives every item its own
  process; the three heaviest sources run their entry points in parallel through
  `fxc_parallel.ps1`.
- **Linking.** Release links in ~25 s. `/DEBUG:FASTLINK` no longer exists in MSVC 14.51
  (`LNK4315` falls back to FULL), and `/INCREMENTAL` is ignored under LTCG.

## 7. Run / deploy (optional)

Compiling needs no game install. Running the result does:

- Steam versions of Rome: Total War Gold (app id `4760`) or Medieval II (app id `4700`).
- The engine is now 64-bit: use the 64-bit Steam client / `steam_api64.dll`; keep
  `steam_appid.txt` next to the exe.
- Game data (`data_rtw\`, `data_m2tw\`) must be copied over the matching Steam install; the
  repo reads data from the Steam directory.
- **Running a command-line build needs manual DLL copying.** `runtime/` (steam_api64.dll,
  binkw64.dll, mss64.dll, granny2.dll, d3dx9_43.dll, the VC++ runtimes, ...) is copied next to
  the exe only when building **inside Visual Studio** (`Directory.Build.Props`, target
  `CopyRuntimeDLLs`, condition `'$(BuildingInsideVisualStudio)' == 'true'`). After a script/msbuild
  build, copy `runtime\*` into `bin\<solution>\<config>\` or deploy straight into the game folder.
- A `Debug` build of `M2EX` links `cine` against **dynamic MFC**; if it fails to start on a clean
  guest, install the Visual C++/MFC redistributable or build `Release`/`Retail`.
- Optional auto-deploy after each VS build: add `<EnableDeployToSteam>true</EnableDeployToSteam>`
  to `romans.vcxproj.user` / `medieval2.vcxproj.user` (or `"enableDeployToSteam": true` in
  `.vscode/settings.json`). Debug working directory/Steam paths live in `steam_paths.g.props`.

## 8. Packaging a release (optional)

Needs Python 3 on `PATH` and 7-Zip at `C:\Program Files\7-Zip\7z.exe`:

```bat
py build.py all --build                 :: Retail; produces REX.7z and M2EX.7z in the repo root
py build.py rtw --release --build --pack
py build.py m2  --debug   --build --pack
```

`build.py` only knows `Retail` (the default), `Release` (`-r`) and `Debug` (`-D`), plus
`Retail-clang` (`-c`); `Debug`/`Release` need `-p/--pack` to produce an archive, `Retail`
always packs. It cannot build or pack `Fast`/`Bench` - that is why the auto builder uses its
native zip packager for those two (section 1.1). The auto builder moves the produced
`REX.7z`/`M2EX.7z` to `<GAME>-<Config>.7z` in the run outbox.

`scons` targets (`buildcode.bat`, `MegaBuild.bat`) are the **data-pack** pipeline - irrelevant
to a code-only build.

## 9. Troubleshooting

| Symptom | Cause / fix |
| --- | --- |
| `MSB8020` / toolset `v145` not found | VS 2026 not installed, or only an older VS is present |
| `error C1083 ... unity_*.cpp` right after an upstream pull | stale generated unity files under `obj\<sln>\<project>-<Config>`. The auto builder now detects this and recovers automatically (deletes the validated `obj` directories and retries, max 2 attempts per solution). Manual fix: `rd /s /q obj\romans` and `rd /s /q obj\medieval2`, then rebuild. |
| Build tools fail on paths / behave oddly | run from a Windows path such as `C:\dev\m2tw`, not from a `\\wsl$` working directory (HOW_COMPILE section 9) |
| first build of a fresh clone stops early | the first build may bootstrap vcpkg and ask for a second build; re-run the build (HOW_COMPILE section 9) |
| Shaders `/t:Clean` broke the tree | cleaning the `Shaders` project deletes three tracked `.cso` files. Restore them with `git checkout -- src/core/graphics/shaders` and do not commit the deletion. |
| `C1083: cannot open include file 'lua.hpp'` | `VcpkgInstalledDir` was passed without a trailing backslash. The projects build the LuaJIT include path as `$(VcpkgInstalledDir)$(VcpkgTriplet)\include\luajit`, so the property must end in `\` (e.g. `/p:VcpkgInstalledDir=C:\dev\m2tw\vcpkg_installed\`). Unquoted, so keep the repo path space-free. |
| `C1083: cannot open include file 'boost/smart_ptr.hpp'`, `fmt/...` | vcpkg install dir doubling - pass `/p:VcpkgInstalledDir="<repo>\vcpkg_installed"` (section 5) |
| `error C2653: 'MENU_BASE' is not a class or namespace` / `'pref_army_max_size_get' not found` | you are building a stale snapshot; these are fixed in the current tree |
| Retail link fails around `makexdb.exe` / `.xdb` | Retail/Retail-clang post-build generates `*.xdb`; build `medieval2.sln` once (it produces `bin\tools\makexdb.exe`) or use `Debug` |
| Built fine but the exe won't start | `runtime\*` DLLs are copied only by the in-VS build - copy them next to the exe |
| `m2tw: MSVC preview toolset could not be resolved...` | Preview MSVC component missing, or VS on stable channel; install Preview / switch to Insiders |
| `cannot open include file 'boost/...'`, `fmt/...`, `zstd.h` | vcpkg not installed for the triplet, or `vcpkg integrate install` not run |
| `d3dx9.h` / `D3DX*.lib` not found | `nuget restore` not run, or `packages\` created outside the repo root |
| NuGet restore errors | delete `%APPDATA%\NuGet\NuGet.Config` (the README's `%appdata%\Roaming\...` path is a typo) |
| `cannot open input file 'strmbasd.lib'` | build `BaseClasses` project |
| `LNK1181 NvTriStrip64d.lib` | build `NvTriStrip` before the game project |
| CRLF/LF noise, patch-like diffs after clone | `git config --global core.autocrlf false`, re-clone |
| Path too long / `MSB3491` | short root (`C:\dev\m2tw`), enable `LongPathsEnabled` (DWORD 1 under `HKLM\SYSTEM\CurrentControlSet\Control\FileSystem`) + reboot |
| Build is very slow | Defender real-time exclusions for the repo, `vcpkg`, `packages`, `%TEMP%`; keep `/m`; more vCPUs; iterate in `Fast`/`Release` instead of `Retail` (section 6.4) |
| Out of disk during link | grow the VDI (section 2) |
| `win32`/`x86` platform requested | unsupported - x64 only |

Enable long paths (admin PowerShell):

```powershell
Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' LongPathsEnabled 1
Add-MpPreference -ExclusionPath 'C:\dev\m2tw','C:\dev\m2tw\vcpkg','C:\dev\m2tw\packages'
Add-MpPreference -ExclusionProcess 'MSBuild.exe','cl.exe','link.exe','vcpkg.exe'
```

## 10. Caveats

- The authoritative instructions are the tree's own `README.md` and
  [`docs/HOW_COMPILE.md`](https://github.com/<owner>/<game-repo>/blob/2022/docs/HOW_COMPILE.md)
  on branch `2022` (private repo, not public) - re-read them after `git pull`, they change.
- The build times in section 6.4 are HOW_COMPILE's measurements on a 12-thread PC
  (MSVC 14.51) and will differ on a VM; compare them relatively, not absolutely.
- Toolchain facts above were read from this `52ef1850` checkout: `PlatformToolset` `v145`,
  `WindowsTargetPlatformVersion` `10.0.26100.0`, vcpkg triplet `x64-windows-static-md`,
  `Microsoft.DXSDK.D3DX` `9.29.952.8`, outputs under `bin\<solution>\<config>\`.
- `Debug` builds are huge and slow to run; they are for debugging, not playing.
- The three clang/san configurations (`Debug-san`, `Bench-clang`, `Retail-clang`) need the
  ClangCL toolset and clang vcpkg triplets. The auto builder rejects them and this manual
  guide does not cover them.
