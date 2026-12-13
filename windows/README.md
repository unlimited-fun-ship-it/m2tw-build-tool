# M2TW Build Manager — Windows-only, no VM

`windows/` is the Windows-side version of the REX/M2EX build tool. It runs on a
plain Windows 10/11 x64 machine with **no VirtualBox, no SSH and no VM**: the
GUI prepares the source, calls the existing Windows build engine
(`pipeline/guest/provision-and-build.ps1` → `build.ps1`), streams the log and
can install a finished package into a game folder as a managed copy.

The GUI (`M2TW-Build-Manager.ps1`) never builds anything itself. All build logic,
official installer URLs/SHA-256 values and packaging stay in the existing engine;
the manager only orchestrates it and shows what is happening.

As of **v0.0012** the default source is a **managed clone of the private
repository branch `2022`**, and every real **Build** first fetches the newest
`2022` commit (a dry run never fetches); users who manage their own clone can
switch to **Local clone** mode, which the tool never fetches, checks out, resets
or cleans. Visual Studio 2026 gets two profiles (**Minimal build-only**, the
recommended default, or **Repository README parity**, an attempt to mirror the
repository README) and **GitHub Desktop** is an optional, never-required helper.

As of **v0.0013** the Build tab offers the five real upstream build
configurations — `Fast`, `Debug`, `Release`, `Bench` and `Retail` — and passes
them to the engine truthfully. `Fast` and `Bench` are development
configurations: upstream `build.py` cannot select them, so the engine packages
them with the tool's **native zip packager** and publishes
`<GAME>-Fast.zip` / `<GAME>-Bench.zip`; `Debug`, `Release` and `Retail` keep the
upstream `build.py` packaging. The managed clone is created with
`core.autocrlf=false` and the setting is persisted in the clone
(`core.longpaths=true` is set as before).

## Files

Ship/keep this folder layout together — the manager finds the build engine
relative to itself:

```text
windows/
  M2TW-Build-Manager.ps1      WinForms GUI (entry point)
  M2TW-Build-Manager.cmd      self-elevating launcher (double-click this)
  README.md                   this file
  lib/
    Prereqs.ps1               prerequisite detection + size estimates + install args
    GameDirs.ps1              Steam/game detection, install-target safety, 7z install
    GameLoadTests.ps1         opt-in headless REX/M2EX game-load smoke-test runner
    Settings.ps1              settings.json, source/build-argument helpers, retention helpers
    Runner.ps1                child-process streaming/stopping/quoting
    Space.ps1                 pure predicted build-space planner (estimated need vs free space)
  tests/
    validate.ps1              cross-platform validation checks (optional)
    game-load-tests.ps1       cross-platform game-load test suite (fake fixtures, no game launch)
pipeline/guest/
  provision-and-build.ps1     Windows build engine (drives build.ps1)
  build.ps1                   MSBuild build + packaging engine
  INSTALL-AND-BUILD.cmd       classic command-line launcher (fallback / optional)
```

`windows/` must be next to `pipeline/` (as in the tool repository / share kit).
If you keep the files somewhere else, point the manager at the engine script in
**Settings / About → Build engine**.

## Requirements

- Windows 10/11 x64 (Windows PowerShell 5.1 — built in — or PowerShell 7).
- Administrator rights: the launcher asks for elevation because the build engine
  installs prerequisites and runs MSBuild.
- Internet access for the one-time prerequisite install (Git, Python 3, 7-Zip,
  NuGet, Visual Studio 2026 C++ toolchain + Windows SDK, vcpkg).
- Your own licensed source: by default the manager fetches the `2022` branch of
  the private `<owner>/<game-repo>` repository into a **managed clone**; you can also
  point it at **your own local clone** (never auto-updated), an
  `m2tw-*.zip`, or an extracted source folder.
- For the optional headless game-load tests: Steam running and signed in, plus
  an installed patched build in a game folder (`REX.exe` / `M2EX.exe`).
- Git plus read access to the private `<owner>/<game-repo>` repository for the default
  (managed clone / local clone) modes. Git credential prompts are disabled in
  the manager process; sign in once with Git Credential Manager or
  `gh auth login` if the fetch/clone fails. **GitHub Desktop is optional**: it
  can help with sign-in/cloning interactively but is never required and is never
  installed automatically during a build.
- Disk space (approximate):

| What | Download | Installed |
| --- | ---: | ---: |
| Git for Windows | ~65 MB | ~380 MB |
| Python 3 (x64) | ~28 MB | ~150 MB |
| 7-Zip | ~2 MB | ~5 MB |
| Visual Studio 2026, **Minimal build-only** profile (C++ desktop + Windows SDK) | ~4.5 GB | ~15 GB |
| Visual Studio 2026, **Repository README parity** profile (Insiders + full workload list) | ~9 GB | ~23 GB |
| NuGet CLI (auto) | ~8 MB | ~8 MB |
| vcpkg dependency cache (built from source on first build) | ~2.5 GB | ~6 GB |
| GitHub Desktop (**optional**, only if you install it) | ~270 MB | ~750 MB |
| Source tree + build outputs | — | ~25–45 GB (a full setup is happiest with 45–60 GB free) |

The Dependencies tab shows the estimate for exactly what is missing before it
installs anything. The estimates are approximate: Microsoft/tool feeds and caches
change the real numbers. The Visual Studio profile estimate is shown on the
Settings tab; the repository-README outcome can change upstream (it is an
attempt, not a guarantee).

## Source modes: managed clone (default) vs local clone

As of v0.0012 the Build tab defaults to **Git branch (managed clone)** on branch **2022**:

- **Repository URL:** the editable *Repository URL* field selects the game source
  repository for the managed-clone mode (stored as `SourceRepoUrl` in the
  manager settings, default `https://github.com/<owner>/<game-repo>.git`). It must
  contain the dual-game layout (`romans.sln` + `medieval2.sln`, `data_rtw` +
  `data_m2tw`, `runtime`) on the chosen branches. *Refresh list* and the next
  Build use the edited URL; zip/folder and local-clone modes do not.

- **Managed clone (default):** the manager owns the clone at **Repo path**
  (`F:\m2tw` by default). The clone is created with
  `git -c core.autocrlf=false clone ...` and then gets
  `core.autocrlf=false` + `core.longpaths=true` persisted, so git never
  rewrites the CRLF/LF mix the upstream `.gitattributes` pins. Every real
  **Build** first runs the source stage:
  `git fetch --force --no-tags --prune origin +refs/heads/2022:refs/remotes/origin/2022`,
  `git checkout -f -B 2022 origin/2022` and `git clean -fdq` (untracked files),
  prints the old/new HEAD (`source updated <old12> -> <new12>` or
  `source already at <sha>`) and then builds the fetched commit (the manager
  passes it as `-Commit <sha>`). This happens **even when the clone already
  exists**; untick *Update the managed clone to the latest 2022 commit before
  building* to build the existing clone as-is. The first clone downloads several
  GB; later builds only fetch changes.
- **Local clone:** tick *Use my own local clone* and choose the folder (Browse or
  the *Local clone...* button; the path is stored as `LocalClonePath`). The
  manager builds that clone **as-is** and **never fetches, checks out, resets,
  cleans or otherwise modifies it** — you manage git updates yourself. Use this
  when you have your own checkout/branch workflow.
- **Zip / folder:** unchanged; the engine imports the archive/folder as before.

A **dry run** (readiness check) never fetches anything: with no managed clone yet
it explains that a real Build clones the source first. Git credential prompts are
disabled in the manager process; on an authentication error sign in once with Git
Credential Manager or `gh auth login` (or use the zip/folder source or your own
local clone). The manager refreshes the branch list once at startup
(2022 preselected) and *Refresh list* is always available.

## Estimated space (predicted need vs free space)

Before a build starts the manager predicts how much disk space the run needs and
compares it with the free space on the volumes that host **RepoPath**,
**PipelineRoot** and **ToolsDir**. The Build tab shows an **Estimated space**
panel (updated when the configuration/target/source/retention changes, and via
**Refresh estimate**); the Dependencies tab shows the same prediction together
with the prerequisite install size.

The estimate is a pure function (`windows/lib/Space.ps1`,
`Get-BuildSpacePlan`); the numbers are deterministic and the defaults are:

| Component | Estimate | Budgeted against |
| --- | ---: | --- |
| Prerequisites, when missing | download + installed size from the Dependencies tab | ToolsDir volume |
| Source stage (zip/folder/**first** managed branch clone) | 25 GB | RepoPath volume |
| Existing in-place repository (managed clone already present, or your local clone) | 0 | RepoPath / LocalClonePath volume |
| Build workspace, Debug | 15 GB | RepoPath volume |
| Build workspace, Fast/Release/Bench/Retail | 8 GB | RepoPath volume |
| Packages, both targets | 0.5 GB (REX only ~0.16 GB, M2EX only ~0.28 GB) | PipelineRoot volume |
| Packaging/verification temp | 1 GB | PipelineRoot volume |
| Retention (keep the newest N output folders) | 0.5 GB × N | PipelineRoot volume |
| Safety reserve kept free afterwards | 2 GB | RepoPath volume |

Missing optional tools (including GitHub Desktop, NuGet and the vcpkg cache) are
included in the prerequisite total when absent, so the prediction is deliberately
conservative; none of them is required for a build.

With the defaults (Release, both targets, retention 2, prerequisites present) the
prediction is about **37.5 GB**; Debug adds 7 GB. `Fast`/`Bench` are estimated
like `Release` (same 8 GB build workspace) and are noted as development
configurations whose packages are produced by the native zip packager. When
paths share one drive
(the normal case: `F:\m2tw`, `F:\m2tw-ci`, `F:\tools`) their requirements are
combined for that drive; otherwise each volume is checked separately.

If the prediction says there is not enough space, pressing **Build** shows a
blocking confirmation dialog with the full breakdown. The default is
**Cancel (recommended)** (Enter/Esc cancels); continuing requires clicking
**Build anyway** explicitly. This is an estimate, not a guarantee — the build
engine still performs its own free-space checks and the real disk usage can
differ. The preview never blocks a build on its own and never writes anything.

## How to run

1. Copy the layout above to the Windows machine, e.g. `C:\m2tw-build-tool\`
   (keep the folders together).
2. Double-click `windows\M2TW-Build-Manager.cmd` and accept the UAC prompt.
   (From a prompt: `M2TW-Build-Manager.cmd`. The GUI can also be started with
   `powershell -STA -NoProfile -ExecutionPolicy Bypass -File .\M2TW-Build-Manager.ps1`
   from an elevated PowerShell.)
3. **Dependencies** tab → **Install / repair missing...** to install the
   prerequisites with the existing engine (`-PrerequisitesOnly`). On first use
   the manager asks which Visual Studio 2026 profile to install — **Minimal
   build-only** (recommended default) or **Repository README parity** — and
   remembers the answer. Visual Studio installation can take 30–60 minutes and
   may request a reboot; if Windows asks, reboot and press the button again.
4. **Build** tab → the default source is the **managed clone of branch `2022`**;
   each real Build fetches the newest 2022 commit first. Choose your own
   **Local clone** (never auto-updated), a zip or a folder if you prefer; pick
   the build configuration and the target → **Build**. The log streams live.
5. **Games** tab (optional) → **Detect game folders** → choose an install target
   → **Install latest now...**, or tick *Install the latest package into these
   targets after each successful build*.
6. Optional: `M2TW-Build-Manager.cmd -TestAll` runs the opt-in headless
   game-load smoke tests in the console and exits without opening the GUI (see
   [Headless game load tests](#headless-game-load-tests-opt-in) below).

A validation/self-check of the GUI itself:

```powershell
powershell -STA -NoProfile -ExecutionPolicy Bypass -File .\windows\M2TW-Build-Manager.ps1 -SelfTest
```

It builds the window without showing it and exits 0 (`SELFTEST_OK`). It needs
Windows and an STA PowerShell host, so it cannot run on Linux.

### Build tab

- **Source**: **Repository URL** selects the game repository for the managed
  clone (default `https://github.com/<owner>/<game-repo>.git`). **Git branch
  (managed clone)** (branch `2022` by default) is the default; the manager
  fetches the latest `2022` commit before every Build and then builds that
  commit (`-Commit <sha>`). The clone lives at the configured *Repo path*
  (`SourceRepoUrl` in the settings, default
  `https://github.com/<owner>/<game-repo>.git`). Tick *Use my own local clone* to
  build your own checkout instead — the tool never fetches/updates it. Zip and
  folder sources still work unchanged. Git credential prompts are disabled in
  this manager process; if the fetch/clone fails with an authentication error,
  sign in with Git Credential Manager / `gh auth login` in a normal terminal
  once, use your own local clone, or use the zip/folder source.
- **Update the managed clone to the latest 2022 commit before building**: shown
  in managed branch mode, ticked by default; untick it to build the existing
  managed clone as-is. It has no effect on a local clone (which is never
  updated).
- **Configuration**: `Fast`, `Debug`, `Release`, `Bench`, `Retail` (in that
  order). All five are passed to the engine as `-Config <name>` with no mapping;
  the engine resolves the package mode in its preflight. `Fast`/`Bench` are
  development configurations packaged by the tool's **native zip packager**
  (`<GAME>-Fast.zip` / `<GAME>-Bench.zip`); `Debug`/`Release`/`Retail` use the
  upstream `build.py` packaging (`<GAME>-<Config>.7z`).
- **Target**: REX only, M2EX only, or both.
- **VS channel**: used only by the **Minimal build-only** profile (Stable or
  Insiders); the Repository README parity profile installs the Insiders channel.
- **Force**: allow replacing/refreshing an existing source tree.
- **Skip prerequisite installation**: pass `-SkipInstall` to the engine (tools
  are assumed to be present).
- **Build** / **Dry run (readiness check)** / **Stop**: the dry run calls the
  engine with `-CheckOnly` — it reports what is missing without installing or
  building, and **never fetches the managed clone**. Stop terminates the child
  process tree (a killed build can leave a stale `build.lock`; the Settings tab
  can remove it).
- **Estimated space** panel: predicted need vs free space (see
  [Estimated space](#estimated-space-predicted-need-vs-free-space) above). If the
  prediction is insufficient, Build asks for confirmation and offers an explicit
  **Build anyway** override (default: cancel).

### Dependencies tab

Detects Git, Python 3, 7-Zip, Visual Studio 2026 (Build Tools/Community/Insiders)
with the C++ desktop workload and the pinned Windows SDK `10.0.26100.0`, plus the
NuGet CLI and vcpkg state. Missing entries show the approximate download and
installed sizes; **Install / repair missing...** runs the provisioner with
`-PrerequisitesOnly` (plus `-VsProfile <profile>`, and `-ModifyExistingVs` only
after consent) and writes a machine-readable report (`-PreflightReportPath`) that
the manager reads back, including the Visual Studio profile state (channel,
`profile_ok`, missing components, Preview toolset, ATL/MFC, installer) and the
optional GitHub Desktop state. Official installers only, same URLs/SHA-256 values
as the existing engine.

Above the table the tab also shows the prerequisite download/install size for
the missing tools together with the predicted build-space need and the free
space on the relevant volumes (same planner as the Build tab), the current
Visual Studio profile choice and whether the existing-install modification
prompt is enabled.

**GitHub Desktop (optional).** The Dependencies tab lists GitHub Desktop as an
**optional** component (with its approximate download/installed size) and offers
**Install GitHub Desktop (optional)...**, which runs the engine with
`-PrerequisitesOnly -InstallOptionalTools github_desktop`. It is a convenience
GUI for cloning/browsing the private repository; it provides no credentials to
the build engine (that uses its own `git.exe`), is **never required for a
build**, and is **never installed automatically during a build**. A failed
optional install does not change the build result.

### Visual Studio 2026 profiles

Visual Studio 2026 is installed through one of two profiles. The manager asks
**once**, before the first prerequisite install, and remembers the answer
(Settings tab; `VsProfile` in `settings.json`):

| Profile | What it installs | Notes |
| --- | --- | --- |
| **Minimal build-only** (recommended default) | C++ desktop workload, v145 x64 toolset, Windows SDK `10.0.26100.0`, ATL/MFC; Stable channel by default (`VsChannel`) | Smallest download/time. This is the profile the pipeline has been at least somewhat bug-checked with, so it is the default/recommended choice. |
| **Repository README parity** (opt-in) | An attempt to mirror the workload/component list requested by the m2tw repository README step 3 (`.NET`/C++/Game workloads, Preview MSVC/ATL/MFC, CMake, Boost adapter, ASAN, Build Insights, profiling, IntelliCode, JIT, .NET dev tools, 4.8 dev tools, .NET profiling, Roslyn SDK, Git, vcpkg, ATL+MFC, SDK `26100`); **Insiders channel** | Bigger download (~9 GB download / ~23 GB installed) and a longer install. This is **an attempt to match the repository README — the upstream README may change**, so it is not a guarantee. The Preview MSVC/ATL/MFC markers are installed as part of this profile; the build does not require them (the engine falls back to the stable v145 toolset unless `-RequirePreviewToolset` is used). |

The first-use dialog is Minimal-focused (`AcceptButton`), and **Cancel** uses
Minimal for that run without saving the choice. The README-parity profile gets
its link in the manager: **Open the repository README** opens
<https://github.com/<owner>/<game-repo>/blob/2022/README.md> (private repository, so
the browser may ask you to sign in).

**Existing Visual Studio installations** are only modified with consent. When an
existing installation is missing pieces of the selected profile — or, for the
minimal profile, components the build itself needs (C++ workload / MSVC / Windows
SDK / MFC) — the manager asks before starting the install, shows what is missing
and warns about the cost (multi-GB download, 30+ minutes, possible reboot; for
README parity also the switch/update to the Insiders channel), with a **Don't
ask me again** checkbox:

- **Yes** → run the prerequisite/modify install, then continue the pending
  action (the build chain, if the question came from a Build);
- **No** → continue without modifying the existing installation when the build can
  still work (an incomplete README-parity IDE profile), or stop with an
  explanation when the build requirements themselves are missing;
- **Cancel** → abort the pending action.

The question is asked **every time** before modifying an existing install (both
from the build/pre-build path and from the Dependencies install action). "Don't
ask me again" records `VsProfilePrompt=never`: automatic modification prompts stop
and the manager continues without modifying (when the build can continue) or
explains that the installation must be repaired manually; the explicit **Apply
profile to existing Visual Studio...** button on the Settings tab always remains
available (it warns first). Re-tick *Ask before modifying an existing Visual
Studio install* on the Settings tab to re-enable the automatic question.

The pre-build *missing prerequisites* gate only judges what the **build** needs
(the minimal build-only toolchain): an incomplete larger IDE profile never blocks
or nags every build — the README-parity question is asked separately just before a
real build starts.

### Storage tab

Lists the build output/run folders under `<PipelineRoot>\outbox` newest first
(size, which packages, result status). *Keep the newest N* folders; **Prune older
folders...** shows what would be deleted and only then removes the older run
folders. Safety: pruning only ever deletes folders directly inside the configured
`outbox` directory.

### Games tab

Detection is read-only and combines:

- the Steam install path from `HKCU`/`HKLM` `\Software\Valve\Steam`
  (`SteamPath`/`InstallPath`, including the WOW6432Node view);
- every Steam library from `<Steam>\steamapps\libraryfolders.vdf` (current
  `"path"` format and the older numeric format);
- `appmanifest_4700.acf` (Medieval II) / `appmanifest_4760.acf` (Rome) →
  `<library>\steamapps\common\<installdir>`;
- a shallow scan of Steam `common` folders and the extra roots configured in
  `settings.json` (`ExtraGameRoots`) for `medieval2.exe` / `RomeTW.exe`.

Candidates are classified **vanilla** (no REX.exe/M2EX.exe yet), **patched** (the
build executable is present) or **steam** (under a Steam library — always
read-only). Managed-copy install: optionally copy a vanilla/base game folder into
the target first (extra target files are kept; the source is only read), then
unpack the newest `REX-*.7z` / `M2EX-*.7z` with `7z.exe` into the target, verify
the executable and `steam_appid.txt`, and append a record to
`%APPDATA%\M2TW-Build-Manager\installs.json`.

**Steam libraries are blocked as install targets by default.** The advanced
opt-in checkbox on the Games tab is off by default and shows a warning when
enabled; managed copies into a normal folder (default:
`%LOCALAPPDATA%\M2TW-Build-Manager\installs\<game>`) are always available and
recommended. Reading a Steam folder as the base-copy source is fine and does not
write to it.

### Headless game load tests (opt-in)

Optional console smoke tests that launch an installed patched build
(`REX.exe` / `M2EX.exe`), wait for engine-log evidence that the requested screen
loaded, close the game automatically and report PASS/FAIL. **They are disabled by
default**: without a `-Test*` switch nothing changes and the GUI starts as usual.
They never run during a build, install or timer, and no GUI button is needed.

```bat
rem menu + campaign + battle, both engines (no GUI opens)
M2TW-Build-Manager.cmd -TestAll

rem one case, one engine, JSON report
M2TW-Build-Manager.cmd -TestCampaign -TestGame rex -TestJson
```

| Option | Meaning |
| --- | --- |
| `-TestMenu` / `-TestCampaign` / `-TestBattle` | Run that case (can be combined). |
| `-TestAll` | Run menu, campaign and battle in that order. |
| `-TestGame rex\|m2ex\|both` | Engines to test (default `both`; in both mode an unresolvable game is skipped with a warning). |
| `-TestRexDir DIR` / `-TestM2exDir DIR` | Game directories. Default order: Games-tab install target → managed install root → `installs.json` record → detected patched build. |
| `-TestMod PATH` | Optional mod for both engines (`-mod:<mod>` / `--features.mod=<mod>`). |
| `-TestCampaignName NAME` | Campaign name (default `imperial_campaign`). |
| `-TestBattleName NAME` | Battle override (REX default `custom/Battle_of_Asculum`, M2EX default `agincourt`). |
| `-TestTimeoutSec N` | Per-case timeout override (defaults: menu 90 s, campaign 150 s, battle 150 s). |
| `-TestOutDir DIR` | Run output directory (default `%LOCALAPPDATA%\M2TW-Build-Manager\game-tests\<UTC timestamp>\`). |
| `-TestJson` | Print one JSON report document on stdout; progress lines go to stderr. |

Requirements: **Steam must already be running and signed in**, and the game
folder must contain the installed patched build (`REX.exe` / `M2EX.exe`). Close
any running copy of the same game first. Run the tests from an **elevated
command prompt** when you need the console output / JSON / exit code: the
`.cmd` launcher always requests elevation, so from a non-elevated prompt it
opens an elevated window for the run instead of returning the exit code to the
caller. The tests open the game window briefly and close it themselves — no
input is sent; this is the Windows equivalent of a headless load check. Exit codes: **0** all requested cases passed (or were
skipped), **1** at least one FAIL, **2** setup error (no resolvable game dir,
Steam missing, game already running, bad arguments, unreadable output dir).

Per case the run output directory keeps `<game>-<case>-console.log` (captured
stdout/stderr), `<game>-<case>-system.log.txt` (the game log after the case) and
`<game>-before-system.log.txt` (the pre-launch log, per game), plus
`summary.json`. The original `<game dir>\system.log.txt` is copied before launch
and never moved or deleted; the game rewrites it on every launch. Only the
process tree this run started is closed (no global kill by image name), so other
games are left untouched.

Engine-log markers: menu = `phase ProcessInit -> DataBuild` + `FrameStats` + a
10 s alive settle; campaign = `phase DataBuild -> CampaignStart`; battle =
`Conflict Phase`. Benign `[core.assert] [error] DATA:` lines appear even on
success and are deliberately ignored. These are load/readiness smoke tests, not
a gameplay playtest.

Advanced/testing only: `M2TW_TEST_SKIP_STEAM=1` skips the Steam process check
(used by the automated cross-platform tests that never launch a real game).

### Settings / About

Paths (repo/build/tools/download cache/managed install root), engine override,
settings reload/reset, opening the settings/log folders, stale build-lock
cleanup, the **Visual Studio 2026 profile** selector (description, estimates,
**Open the repository README**, **Apply profile to existing Visual Studio...**
and the ask-before-modifying checkbox), and the validation-status note.
Settings live in:

```text
%APPDATA%\M2TW-Build-Manager\settings.json
```

The v0.0012 source/profile keys are `SourceMode` (default `branch`),
`SourceRepoMode` (`managed`|`local`), `SourceBranch` (`2022`),
`LocalClonePath`, `UpdateSourceBeforeBuild` (default on), `VsProfile`
(`''`=ask | `minimal` | `readme`) and `VsProfilePrompt` (`ask`|`never`);
`VsChannel` is used only by the minimal profile. `Config` accepts the five real
upstream configurations (`Fast`, `Debug`, `Release`, `Bench`, `Retail`); the two
development configurations produce native `.zip` packages through the tool's
native packager. Old `settings.json` files keep loading: missing keys fall back
to the defaults and invalid values are normalised.

Manager logs (redirected child output and a transcript copy) live in
`%APPDATA%\M2TW-Build-Manager\logs\`; engine logs/results stay under
`<PipelineRoot>\logs` and `<PipelineRoot>\state`, packages under
`<PipelineRoot>\outbox\<run-id>\`.

## Validation status

The Windows-only manager **has been executed on a real Windows 11 virtual machine**
(VirtualBox guest `WINDOWS-BUILDER`, Windows PowerShell 5.1.26100, x64, elevated) over
key-only SSH:

- every shipped `.ps1` file parses with 0 errors;
- `windows/tests/validate.ps1` -> **184/184 checks passed** on Windows PowerShell
  5.1 (and on PowerShell 7 on Linux), including real child-process
  capture/streaming/stop, the streaming-path exit-code regression (`exit 7` must be
  reported as 7), settings, Steam VDF/game detection, install-target safety, the
  space planner and prerequisite logic;
- `M2TW-Build-Manager.ps1 -SelfTest` -> **all 9 checks passed** (WinForms window
  constructs; the C# process helper compiles under Windows PowerShell 5.1);
- the live space planner accepted the VM's real `F:` free space and correctly
  reported a forced-insufficient case (48 GB shortfall);
- `provision-and-build.ps1 -PrerequisitesOnly -SkipInstall -PreflightReportPath`
  reported all six prerequisites present on the guest; game-directory detection and
  the unsafe-target refusals ran read-only.

What was **not** done in that session: a real end-to-end build/install run. No build
was started and `F:\m2tw` / `F:\m2tw-ci` were not modified; the first real build is
still the end-to-end validation run. The tool logs every step and stops with a clear
message on failure.

**v0.0012 status (2026-11-09):** there was **no new real-Windows execution** for
this change. The numbers above are the historical real-Windows run
(v0.0006–v0.0011) and still describe the 184-check suite and the 9-check
self-test as they were on that machine. In this authoring session the
cross-platform validation suite was **extended** (new deterministic checks for
the managed/local source plan, the generated stage script + old/new HEAD output,
the fetched-HEAD `-Commit` argument, Visual Studio profile labels/README link,
the GitHub Desktop optional row, the v0.0012 settings round-trip/normalisation,
the build-requirements-only pre-build gate with its separate profile prompt, and
consented repair of an incomplete existing Visual Studio)
and **run on Linux PowerShell 7** (`/tmp/pwsh/ps/pwsh -NoProfile -File
windows/tests/validate.ps1`): **298/298 checks passed**. The GUI, its new
WinForms prompt dialogs and the managed-clone auto-fetch path were validated
**statically** (parser + static review) only — a v0.0012 run on a real Windows
machine (including the Preview-toolset/profile install path and the existing-VS
consent flow) is still the end-to-end validation step.

**v0.0013 status (2026-11-12):** again **no new real-Windows execution** in this
authoring session (the manager still needs Windows/WinForms; the real Windows-VM
validation build runs separately through the Linux host pipeline). The
cross-platform suite was extended for this release (five real configurations in
the UI/settings/argument lists and the space planner, removal of the fake
`Fast -> Release` mapping and the `-SkipVcpkg` wiring, the autocrlf-safe managed
clone, the tracked guest-engine package-mode/stale-unity helper checks, and the
updated README/help text) and **run on Linux PowerShell 7**
(`/tmp/pwsh/pwsh -NoProfile -File windows/tests/validate.ps1`):
**376/376 checks passed**. The GUI self-test now defines 15 checks, including
the new configuration-matrix check, and was validated statically here. `Fast` and
`Bench` are real upstream MSBuild configurations; `Debug/Release/Retail` keep
the upstream `build.py` packaging, while Fast/Bench use the native zip packager
(`<GAME>-Fast.zip` / `<GAME>-Bench.zip`). A run of the WinForms manager on a real
Windows machine is still the end-to-end validation step for the GUI itself.

**v0.0021 status (2026-12-01):** the opt-in headless game-load tests
(`-TestMenu` / `-TestCampaign` / `-TestBattle` / `-TestAll`) were added without
changing the default GUI behaviour. There was **no real game launch** in this
authoring session (no Steam/game install on the authoring host): the new runner
is covered by the cross-platform suite
`windows/tests/game-load-tests.ps1` (fake game directories and engine logs under
temporary folders: launch-argument matrix per engine/case, marker/verdict
detection, timeout/early-exit paths, before/after log preservation, JSON schema,
exit-code mapping, game-dir resolution with fixture settings/install records,
option parsing and the Steam test hook), and `windows/tests/validate.ps1` stays
green. A real Windows run with Steam and an installed build is still the
end-to-end validation step for these tests.

## Known limitations

- The manager runs elevated, so the GUI and the child processes share the
  administrator context. Do not leave a build running while installing software
  that requests a reboot.
- The managed-copy install runs synchronously on the UI thread; a large base copy
  (a full game folder) can make the window look busy for several minutes. The log
  pane shows the result afterwards.
- `Fast` and `Bench` are real upstream MSBuild configurations, passed to the
  engine as `-Config Fast` / `-Config Bench` (the old fake `Fast -> Release` +
  `-SkipVcpkg` mapping is gone). Because upstream `build.py` cannot select them,
  their packages are produced by the tool's native zip packager
  (`.zip`) instead of the upstream `.7z` path.
- The default managed-clone build **always fetches before building** (when
  *Update the managed clone...* is ticked), so a build needs network access and
  working git credentials for the private repository; a dry run never fetches.
  Use the zip/folder source or a local clone when offline.
- A **local clone** is never fetched/updated by the manager: builds use whatever
  commit the clone is on, and keeping it current is the user's job.
- The **Repository README parity** Visual Studio profile is an **attempt** to
  mirror the workload list requested by the m2tw repository README step 3 (which
  may change upstream); the Preview MSVC/ATL/MFC markers it adds were not
  exercised end-to-end in any validation run yet, and the build does not require
  them (stable v145 toolset fallback applies unless `-RequirePreviewToolset`).
- The GitHub Desktop install path is optional and was not executed end-to-end
  here; a failed optional install never affects a build.
- The engine installs Visual Studio from Microsoft's public bootstrapper URLs
  recorded in `provision-and-build.ps1`; if Microsoft changes a URL, pass a local
  `-VsInstallerPath` (command line) or update the engine constants.
- Retention works on build output/run folders under the configured
  `PipelineRoot\outbox`; it does not touch the source tree, logs or published
  build repositories.
- The space prediction is an estimate: Visual Studio itself installs on the
  system drive (`C:`), which is not part of the three-path comparison, and the
  real download/installed sizes vary with Microsoft/tool feeds and caches. A
  predicted shortfall is a warning with an explicit override, not a hard block.
- The opt-in game-load smoke tests (`-Test*`) launch the real game: they need
  Steam running and an installed patched build, they show the game window for
  the duration of the case and they only prove that the requested screen loads
  (menu / campaign start / battle `Conflict Phase`), not that gameplay works.
  In this authoring environment (no Steam, no game install) they were validated
  with fake game dirs/logs and the pure-helper test suite only, so a run on a
  real Windows machine is still the end-to-end validation step.
- Steam app ids are `4700` (Medieval II) and `4760` (Rome); a non-Steam copy is
  detected only if it contains `medieval2.exe` / `RomeTW.exe` or is listed in
  `ExtraGameRoots`.

## Safety summary

- No VM/VirtualBox/SSH code in this folder.
- The managed clone is only fetched/checked out/cleaned in managed branch mode;
  a **local clone is never modified** by the manager.
- An existing Visual Studio installation is only modified with explicit consent
  (`-ModifyExistingVs`), for either profile; "Don't ask me again" suppresses the
  question (the build continues without modifying when it can, and otherwise
  explains that the installation must be repaired manually) but keeps the
  explicit Settings apply action available.
- GitHub Desktop is optional, never required for a build and never installed
  automatically during a build.
- Detection of Steam/game folders is read-only.
- Steam-library installs are refused unless the advanced opt-in is explicitly
  enabled on the Games tab (off by default, warned).
- Drive roots, the user-profile root, the Windows directory and UNC targets are
  refused as install targets.
- Pruning deletes only old folders directly under `<PipelineRoot>\outbox`.
- A build whose predicted space need exceeds the free space is refused by
  default: the confirmation dialog's default is **Cancel (recommended)** and
  only an explicit **Build anyway** click continues.
- Install records (`installs.json`) are written atomically.
- The optional game-load tests only close the process tree they started
  (`taskkill /PID <pid> /T /F`, then a `Stop-Process` fallback), never kill by
  image name, and copy the game log instead of moving or deleting it.

## License and distribution

This is free fan content for Rome: Total War / Medieval II: Total War modding,
licensed under the Creative Commons Attribution-NonCommercial-ShareAlike 4.0
International license (CC BY-NC-SA 4.0) plus a source-availability requirement:
anyone who uses the tool in their own work must keep the same license, software
that includes it must stay open source, and nobody may sell it or charge money
for it or for access to it. See `LICENSE.md` (in the package root) for the full
terms. It is unofficial and not affiliated with Creative Assembly/SEGA; no game
source, game data or game assets are included. The package contains no personal
data.

## Troubleshooting

| Symptom | What to do |
| --- | --- |
| "Build engine NOT FOUND" | Keep `windows/` next to `pipeline/`, or set the engine path in Settings / About. |
| Build fails with "another build appears to be running (lock …)" | A previous build was killed; use Settings / About → **Remove stale build lock...** after making sure no build is running elsewhere. |
| "Updating the managed source clone failed" / "git fetch failed" | Sign in for the private repo in a normal terminal (`gh auth login` or Git Credential Manager), then retry. Or tick *Use my own local clone* (never updated), or use the zip/folder source. |
| A build used an unexpected/old commit | The managed clone is fetched before every Build; check the log line `source updated <old> -> <new>` / `source already at <sha>`. In local-clone mode the manager never updates the clone — run `git pull` yourself. |
| Git clone/branch refresh fails | Sign in for the private repo in a normal terminal (`gh auth login` or Git Credential Manager), then retry; the zip/folder source always works without Git. |
| Visual Studio installer asks for a reboot (exit 3010 / 0) | Reboot, then **Install / repair missing...** again. |
| The manager keeps asking about modifying an existing Visual Studio install | Leave **Don't ask me again** ticked (records `VsProfilePrompt=never`) or untick *Ask before modifying...* on the Settings tab; the explicit **Apply profile to existing Visual Studio...** button always works. |
| Visual Studio README-parity install is not complete | It is an attempt to mirror the upstream README, which may change: use **Apply profile to existing Visual Studio...** on the Settings tab to add the missing components, or switch the profile to Minimal build-only. |
| GitHub Desktop install failed | It is optional and unrelated to builds: ignore it, retry from the Dependencies tab later, or install it yourself. |
| "7-Zip (7z.exe) is required" | Install the 7-Zip prerequisite (Dependencies tab) and retry the install/game step. |
