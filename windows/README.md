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

As of **v0.0028** the manager (version **1.1.0**) can create and merge **local
branches** and build them: a new **Branches** tab manages a tool-managed **bare**
branch repository at **BranchRepoPath** (default `F:\m2tw-branches`; v0.0028 was local
only — nothing was pushed, remote writes arrive in v0.0029 below), creates a local branch
from a local or remote base with optional
auto-merge sources in one step, and auto-merges local/remote branches into an existing
local branch (auto-merge only, atomic; a conflict leaves the target unchanged or
removes a newly created branch). Local branches are listed on the Build tab and built
from the branch repository; remote branches remain the default source. See
[Branches tab (local create + auto-merge)](#branches-tab-local-create--auto-merge).

As of **v0.0029** the manager (version **1.2.0**) can also perform **explicit remote
writes** on the configured remote repository: create a **remote branch** (create + push),
upload a **local branch** with *Push selected local branch to remote*, and **merge remote
branches into a remote branch**. Every remote write is confirmed first, is **fast-forward
only** and **never force-pushes**; a conflict or push failure leaves the remote branch
unchanged and restores/removes the local branch. Only the named branch is pushed; no tags,
releases or PRs are created. See
[Remote branch operations](#remote-branch-operations-push-create-remote-merge-remote).

As of **v0.0030** the manager (version **1.3.0**) shows a **description** for every local
and remote branch: an automatic commit summary, optional editable local notes, an optional
`.github/branch-description.md` file in the branch, and GitHub PR info / a PR-body
`Branch-Description:` marker when `gh` is available. Descriptions are **optional** and
never block branch actions; notes are local-only writes (nothing is pushed). See
[Branch descriptions](#branch-descriptions-v0030).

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
    Branches.ps1              local branch repository helpers (v0.0028: create, merge, list, lock)
    BranchOps.ps1             terminal command-line wrapper for Branches.ps1 (list/create/merge)
    Settings.ps1              settings.json, source/build-argument helpers, retention helpers
    Runner.ps1                child-process streaming/stopping/quoting
    Space.ps1                 pure predicted build-space planner (estimated need vs free space)
  tests/
    validate.ps1              cross-platform validation checks (optional)
    branch-tests.ps1          cross-platform local-branch test suite (offline, temp git repos)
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
- For the optional **local branches** workflow (v0.0028): Git and a path for the
  tool-managed bare branch repository (`BranchRepoPath`, default `F:\m2tw-branches`).
  The manager initialises it on first use (an existing empty folder is fine); it needs
  only a little disk space. Local create/merge never push; remote branches remain the
  default build source.
- For the optional **remote branch operations** (v0.0029): Git with **write access** to
  the configured remote repository (`SourceRepoUrl`) — pushing creates/updates a remote
  branch, so a read-only account can list/fetch but the push is refused by the remote.
  Sign in through git's credential helper / Git Credential Manager / `gh auth login`; the
  manager sets `GIT_TERMINAL_PROMPT=0` so a credential failure is reported instead of
  hanging. To upload to a different repository (for example a fork), change the Build
  tab's **Repository URL** first.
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
- **Local branches (v0.0028):** the Build tab's branch list also includes local
  branches from the tool-managed branch repository (`BranchRepoPath`, default
  `F:\m2tw-branches`). When the selected branch exists there, the managed clone is
  staged from the branch repository instead of `SourceRepoUrl`: its `origin` is pointed
  at the branch repository (or updated when you switch back), the branch is
  fetched/checked out/cleaned and the **committed** local tip is built. Remote branches
  still come from `SourceRepoUrl` and remain the default. Creating/merging local
  branches is described under [Branches tab](#branches-tab-local-create--auto-merge).
- **Remote writes (v0.0029):** the Branches tab can push a local branch to the remote,
  create a remote branch (create + push), and merge remote branches into a remote branch.
  The remote is always the configured `SourceRepoUrl` — change the Build tab's
  *Repository URL* to push somewhere else (e.g. a fork). See
  [Remote branch operations](#remote-branch-operations-push-create-remote-merge-remote).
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
5. **Branches** tab (optional, v0.0028) → create a local branch from a local or remote
   base (optionally auto-merging local/remote branches into it in one step) or merge
   branches into an existing local branch; see
   [Branches tab](#branches-tab-local-create--auto-merge). Local branches then appear in
   the Build tab's branch list and can be built normally.
6. **Games** tab (optional) → **Detect game folders** → choose an install target
   → **Install latest now...**, or tick *Install the latest package into these
   targets after each successful build*.
7. Optional: `M2TW-Build-Manager.cmd -TestAll` runs the opt-in headless
   game-load smoke tests in the console and exits without opening the GUI (see
   [Headless game load tests](#headless-game-load-tests-opt-in) below).

A validation/self-check of the GUI itself:

```powershell
powershell -STA -NoProfile -ExecutionPolicy Bypass -File .\windows\M2TW-Build-Manager.ps1 -SelfTest
```

It builds the window without showing it and exits 0 (`SELFTEST_OK`); it currently
defines **17 checks** (including the 6-tab layout and the branch helpers). It needs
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
  once, use your own local clone, or use the zip/folder source. The branch combo
  includes **local branches** from the branch repository (v0.0028); selecting one stages
  the managed clone from the branch repository instead of *Repository URL*.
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

### Branches tab (local create + auto-merge)

**As of v0.0028** the manager can create and merge **local** branches and build them;
**v0.0029** adds explicit, confirmed remote writes (push a local branch, create a remote
branch, merge remote branches into a remote branch — see
[Remote branch operations](#remote-branch-operations-push-create-remote-merge-remote)).
Local branches live in a tool-managed **bare** git repository at **Branch repo path**
(`BranchRepoPath` in settings, default `F:\m2tw-branches`); remote branches are fetched
into it on demand. Local create/merge never push, open a PR or release, or write to the
remote; only the explicit, confirmed remote actions push, and they never force-push.

Tab order is now **Build, Branches, Dependencies, Storage, Games, Settings / About**
(6 tabs; Branches right after Build). The tab contains:

- **Branch repository (bare)** — editable path, **Browse...** and **Refresh branches**,
  a catalog/status line, and the note that local create/merge stay local while remote
  writes are explicit, fast-forward-only and confirmed (no force-push);
- **Local branches (local only)** — name, short commit hash and description
  (`name  short  description`); select one and press **Push selected local branch to
  remote...** to upload it or **Edit local description...** to edit its local note.
  **Remote branches (source repository)** — name, short hash and description; they are
  used as bases/sources and are written only by the confirmed push / remote-merge
  actions; select one and press **Edit remote description...** to edit its local note.
  A **details label** below the lists shows the selected branch's full description and
  source, the automatic commit summary and GitHub PR info; see
  [Branch descriptions](#branch-descriptions-v0030);
- **Create local branch** — new branch name, base combo (local names and
  `origin/NAME` remote entries; default `2022` when present, otherwise the selected
  `SourceBranch`), an optional **merge-sources** checklist (local names and
  `origin/NAME` remote entries), **Create local branch**, and the checkbox **"Also create
  the remote branch (push the new branch to the remote)"** (default off);
- **Merge into existing local branch** — target combo (local branches only), source
  checklist (local + remote; any entry whose plain name equals the target is hidden,
  case-insensitively, so both the local target and `origin/TARGET` are excluded) and
  **Merge into target**;
- **Merge remote branches into a remote branch (push; confirmed, fast-forward only)** —
  remote target combo, remote source checklist (remote names; the target is excluded)
  and **Merge remote branches...**; see
  [Remote branch operations](#remote-branch-operations-push-create-remote-merge-remote).

**Branch repository.** The repository is bare, so local branches are
`refs/heads/<name>` and there is no working tree. A missing path or an existing **empty**
directory is initialised as the bare repository on first create/merge (with
`core.autocrlf=false` and `core.longpaths=true`), and its `origin` remote is added or
updated to the Build tab's **Repository URL** (`SourceRepoUrl`). A non-empty path that
is not a bare repository is refused with a clear message; an unreadable path (permissions
/ ACL) is reported as `the local branch repository is not readable: <path> (permission
denied or access denied)` with exit code 4, and a missing path is simply initialised on
first use. The same errors are reported by `BranchOps.ps1`. The `BranchRepoPath` field is
saved to `settings.json` when edited and used by the next refresh/create/merge. The Linux
`M2TW_BRANCH_REPO`
(`$M2TW_CLONES_DIR/branch-repo`) and the Windows `BranchRepoPath` are separate
repositories, each local to its machine.

**Refresh.** *Refresh branches* on this tab and *Refresh list* on the Build tab run the
same refresh: `git ls-remote --heads <SourceRepoUrl>` for the remote list plus the local
branches from the branch repository. The Build tab's branch combo lists the union (local
wins over a same-named remote branch; plain branch names). If the remote cannot be read
but local branches exist, the refresh still succeeds: local branches are listed and a
remote-unavailable warning is shown. The startup auto-refresh also includes local
branches.

**Create local branch (one step).** The manager runs
`windows/lib/BranchOps.ps1 -Operation create` in a child PowerShell; its output streams
into the log and the branch buttons are disabled while the operation runs.

- The name follows the same rules as the Linux launcher (`git check-ref-format --branch`
  semantics: `[A-Za-z0-9._/-]`, max 100, no `..`, no leading `-`/`.`/`/`, no trailing
  `/`/`.`, no `.lock` component, not `HEAD`). Duplicate and hierarchy checks are
  **case-insensitive** on Windows: with local `foo/bar`, creating `foo` or `foo/bar/baz`
  is refused ("branch names form a hierarchy"). A name that already exists locally or on
  the remote is refused (exit 2; a failed remote probe only warns).
- The base resolves like a merge source: `origin/NAME` forces the remote branch;
  otherwise a local branch if it exists, else the remote branch (fetched on demand). The
  new branch is created with `git branch --no-track` (**no upstream tracking**).
- Any ticked sources are auto-merged into the new branch in the same operation, using
  the same auto-merge rules as *Merge into target*. Sources are local names or
  `origin/NAME`; a plain source equal to the new branch name is refused.
- **Atomic:** every base and source is resolved before the branch is created, so a
  missing/unresolvable source leaves **no** new branch; if any merge fails the new
  branch is deleted again (exit 4). Nothing is left half-merged: no conflict markers and
  no temporary worktree remain. On success the log shows the create/merge output, the
  lists refresh and the new branch is selected in the Build tab so it can be built
  immediately. On failure the dialog/status say **no local branch was created**.

**Merge into existing local branch.** The target must be a local branch (create one
first). Sources are local names or `origin/NAME`; a plain source equal to the target is
refused (self-merge), while `origin/TARGET` is a different ref and is allowed by
`BranchOps.ps1` (the tab's checklist hides it; use `BranchOps.ps1` for that merge).
Fast-forward merges are allowed and "already up to date" counts as success. **Auto-merge
only:** the merge runs in a temporary worktree next to the branch repository
(`.m2tw-merge-<guid>`), removed on exit. On any failure (conflict, missing git identity,
…) the in-progress merge is aborted, the target is restored to its previous tip, and the
command exits 4 — the tab reports that the target is unchanged. A target that is checked
out in another worktree is refused before anything is fetched or changed (exit 2), so
the tool never moves a branch out from under your worktree. Create/merge operations are
serialised by an exclusive lock file `${BranchRepoPath}.lock`; a busy lock (another
branch operation holds it) exits **75** and the tab reports that another branch operation
is running. A permission/path problem opening or creating the lock file exits **4** with
`cannot open the local branch repository lock: <path>` — it is not misreported as busy.

**Building a local branch.** Local branches appear in the Build tab's branch list. When
the selected branch exists in the branch repository, the managed-clone stage runs with
the branch repository as the source: the clone's `origin` is pointed at it (or updated
when switching), then the branch is fetched/checked out/cleaned and built from its
**committed** tip. Selecting a remote branch points `origin` back at `SourceRepoUrl`, so
remote branches remain the default source. The rest of the source/build flow is
unchanged. Commit your changes in a worktree before building; uncommitted edits are not
part of the branch tip.

**Terminal: `windows/lib/BranchOps.ps1`.** The same helpers are available without the
GUI (`Branches.ps1` holds the logic; `BranchOps.ps1` is the command-line wrapper):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File windows\lib\BranchOps.ps1 `
    -Operation list -BranchRepoPath F:\m2tw-branches `
    -RepoUrl https://github.com/<owner>/<game-repo>.git
powershell -NoProfile -ExecutionPolicy Bypass -File windows\lib\BranchOps.ps1 `
    -Operation create -Name integration -Base 2022 -Merge origin/feature-a,origin/feature-b `
    -BranchRepoPath F:\m2tw-branches -RepoUrl https://github.com/<owner>/<game-repo>.git
powershell -NoProfile -ExecutionPolicy Bypass -File windows\lib\BranchOps.ps1 `
    -Operation merge -Target integration -Merge origin/feature-c `
    -BranchRepoPath F:\m2tw-branches -RepoUrl https://github.com/<owner>/<game-repo>.git
```

`-Operation list|create|merge|push|merge-remote|set-description`, `-GitExe`,
`-BranchRepoPath`, `-RepoUrl`, `-Name`, `-Base` (default `2022`), `-Merge` (one
comma-separated value, e.g. `-Merge origin/a,origin/b`; **do not repeat `-Merge`** —
PowerShell's parameter binder rejects a repeated `-Merge a -Merge b` with a binding
error; the manager passes one comma-joined value), `-Target`, `-Push` (only with
`-Operation create`), `-Description`/`-Remote` (for `set-description`), `-GhExe`
(default `gh`, for PR info), `-PrRepoSlug` (override the GitHub slug) and `-Json`.
`list` prints local branches (name, short hash, description) and remote branches (name,
short hash, description); a failed remote query prints a warning and still exits 0.
`-Json` for `list` returns `repo_url`, `branch_repo`, `branch_repo_exists`, `local`
(objects with `name`, `commit`, `short`, `subject`, `author`, `date`, `note`,
`description`, `description_source`, `description_file`), `remote` (the same plus `pr`),
`remote_error` and `pr_error` (see
[Branch descriptions](#branch-descriptions-v0030)); `create`, `merge`, `push`,
`merge-remote` and `set-description` also support `-Json` (a successful `create -Push`
adds a `push` object; see
[Remote branch operations](#remote-branch-operations-push-create-remote-merge-remote)).
Exit codes: **0** ok, **2** usage/validation, **4** fetch/merge, **75** another branch
operation is running. A missing or unknown `-Operation` is a usage error (exit 2,
`unknown -Operation: '<value>'`). Output uses the same wording the log shows: `created local
branch '<name>' at <12> (base: <local|remote> <base> @ <8>)`; `source '<s>': merged` /
`already up to date`; `merged N source(s) into new branch '<name>'` or `into local
branch '<target>'`; `new tip: <12> (was <12>)` (a create whose sources were already
merged says `(unchanged; sources were already merged)`, and a create without merge
sources prints just the created and local-only lines — except `create -Push`, which omits
the `local only` line and prints the push line after the create lines); `local only:
nothing was pushed...`; and `ERROR: ...` plus hints on failure.

**Safety.** Local create/merge never push: nothing is written to the remote, and no pull
request or release is created. Remote writes happen only through the explicit, confirmed
actions in [Remote branch operations](#remote-branch-operations-push-create-remote-merge-remote)
and never force-push. Merge conflicts never leave conflict markers or a partial merge:
the target is restored (or the new branch removed), and the temporary
`.m2tw-merge-<guid>` worktree is removed on exit. A user worktree with the target
checked out is never modified (the merge is refused). Windows branch names are
case-insensitive (NTFS refs), so `Foo` and `foo` are the same branch.

### Remote branch operations (push, create remote, merge remote)

**As of v0.0029** the manager can write to the **configured remote repository** — the
Build tab's **Repository URL** (`SourceRepoUrl`) — in three explicit, confirmed ways.
The configured remote is the only remote the tool knows: to upload to a different
repository (for example a fork), change the repository URL first. Writes go through
`windows/lib/BranchOps.ps1` (`-Operation push`, `-Operation merge-remote`,
`-Operation create -Push`) and `windows/lib/Branches.ps1` (`Push-LocalBranch`,
`Merge-RemoteBranches`), which the manager runs as a child process and logs.

**Safety rules (all remote writes):**

- **Fast-forward only, never force.** Pushes use
  `git push <url> refs/heads/<local>:refs/heads/<remote>` with `GIT_TERMINAL_PROMPT=0`;
  no `--force` / `--force-with-lease` is ever used. If the remote has commits the local
  branch does not, the upload is **refused** and nothing is pushed.
- **Confirmation first.** Every remote write starts only after a confirmation dialog
  showing the remote URL and the branch(es) involved (no CLI flag, no checkbox is a
  shortcut around it). In the terminal you invoke `BranchOps.ps1` explicitly.
- **Only the named branch.** No tags, releases or PRs are created; no other remote ref
  is pushed. Credentials come from git's credential helper / Git Credential Manager /
  `gh`; a credential or network failure is reported (never hangs) and the remote branch
  is unchanged.
- **Atomic on failure.** For a remote merge, a conflict, any merge failure, a rejected push
  (e.g. the remote moved) or a fetch error leaves the **remote branch unchanged** and
  restores the local target branch (or removes it if the operation had just created it). A
  failed **create + push** keeps the local branch and leaves the remote branch
  uncreated/unchanged; a failed **push** changes neither the remote nor the local branch.
  Remote writes take the same branch-repository lock; a busy lock exits **75**; a
  permission/path problem opening the lock exits **4**.

**Create a remote branch (create + push).** In the Create group tick **"Also create the
remote branch (push the new branch to the remote)"**, then **Create local branch**:
after the confirmation dialog the manager runs BranchOps `create` with `-Push`. The local
create/optional-merge happens first, then the new local branch is pushed to create the
remote branch of the same name. If the push fails, the **local branch is kept** and the
remote branch is not created/changed (exit 4, message
`local branch '<name>' was created locally, but the push failed; the remote branch was
not created/changed`); the log shows whether the local create succeeded. On success the
log prints the create output (without its `local only: nothing was pushed.` line) followed
by the push line, the status says the local and remote branch were created and the branch
lists refresh.

**Upload a local branch (push).** Select the branch in the **Local branches** list and
press **Push selected local branch to remote...**; confirm, then BranchOps runs
`-Operation push -Name <local>`. The remote branch has the same name:

- remote branch missing → the remote branch is **created**;
- remote branch exists and the local branch is ahead (remote tip is an ancestor) →
  fast-forward push;
- remote == local → success, already up to date;
- remote has commits not in the local branch (diverged or local behind) → **refused**
  (exit 4) with the "remote branch has commits that are not in the local branch /
  diverged; merge or pull first; nothing was pushed" message;
- push rejected/network/auth failure → exit 4, remote unchanged, git output in the log.

Success prints `created remote branch '<name>' at <12> (pushed local branch '<name>')`,
`pushed local branch '<name>' to remote: <old12> -> <new12>`, or `remote branch '<name>'
is already up to date at <12>`.

**Merge remote branches into a remote branch ("Merge remote branches").** The group
*Merge remote branches into a remote branch* takes a **remote target** and one or more
**remote sources** (plain remote branch names; an `origin/` prefix is accepted and
stripped; the target is excluded from the source checklist, and a source equal to the
target is refused). The target must already exist on the remote. After confirmation,
BranchOps `merge-remote`:

- fetches the target and all sources first and validates everything before changing
  anything;
- merges in the existing unique temporary worktree next to the branch repository
  (auto-merge only; fast-forward allowed; "already up to date" is success; merge message
  `Merge branch '<source>' into <TARGET>`);
- handles the local branch named like the target safely: **absent** → created at the
  remote tip and kept afterwards; **behind** the remote → fast-forwarded to the remote
  tip first; **ahead or diverged** → refused (exit 2: the local branch has commits not on
  the remote; push it first with *Push selected local branch to remote* / `-Operation
  push`, or move/delete it; nothing changed). A local target checked out in another
  worktree is refused too (exit 2).
- if any merge fails (conflict etc.) the remote branch is **unchanged**, the local target
  is restored to its pre-operation tip (or deleted if it was just created), and the
  command exits 4 (`auto-merge failed for source '<s>' into remote branch '<T>' (conflict
  or merge error); NOTHING was pushed`);
- pushes **only** the target branch. A rejected push (remote moved, auth/network) exits 4
  with the local target restored/deleted and the remote unchanged (`pushing remote branch
  '<T>' failed; the remote branch was not changed`);
- on success the local target, the merged tip and the remote target all match; the log
  prints the per-source `source '<s>': merged` / `already up to date` lines, `merged N
  source(s) into remote branch '<T>' (M already up to date)`, `remote branch '<T>'
  updated: <old12> -> <new12>` (or `remote branch '<T>' is already up to date at <12>`),
  `local branch '<T>' now at <12>`, and `only remote branch '<T>' was pushed (nothing
  else was changed).` The lists refresh afterwards.

**Terminal usage.** The same operations are available without the GUI:

```powershell
# push a local branch to the remote (same name; creates it if missing, fast-forward only)
powershell -NoProfile -ExecutionPolicy Bypass -File windows\lib\BranchOps.ps1 `
    -Operation push -Name integration -BranchRepoPath F:\m2tw-branches `
    -RepoUrl https://github.com/<owner>/<game-repo>.git

# create a local branch (+ optional merges) and push it as a new remote branch
powershell -NoProfile -ExecutionPolicy Bypass -File windows\lib\BranchOps.ps1 `
    -Operation create -Name integration -Base 2022 -Push -BranchRepoPath F:\m2tw-branches `
    -RepoUrl https://github.com/<owner>/<game-repo>.git

# merge remote branches into a remote target (pushes only the target)
powershell -NoProfile -ExecutionPolicy Bypass -File windows\lib\BranchOps.ps1 `
    -Operation merge-remote -Target integration -Merge origin/feature-a,origin/feature-b `
    -BranchRepoPath F:\m2tw-branches -RepoUrl https://github.com/<owner>/<game-repo>.git
```

`-Operation` is now `list|create|merge|push|merge-remote`; `-Push` is valid only with
`-Operation create`; the remote target/source names for `merge-remote` are remote branch
names (`origin/` accepted). `-Json` adds the push result (`operation: 'push'`, `name`,
`remote_name`, `remote_url`, `created`, `up_to_date`, `old_remote_tip`, `new_tip`), the
remote-merge result (`operation: 'merge_remote'`, `target`, `remote_url`,
`old_remote_tip`, `new_remote_tip`, `old_local_tip`, `local_tip`, `local_name`,
`created_local`, `merged`, `up_to_date`), and a `push` field on a successful
`create -Push`. Exit codes stay **0** ok, **2** usage/validation (including a local
target ahead of the remote), **4** fetch/merge/push refusal or failure, **75** another
branch operation is running. The output wording matches the log and the Linux launcher.

### Branch descriptions (v0.0030)

Every local and remote branch has an **optional description**. Descriptions are
informational only — they never block create/merge/push/build, and nothing fails when
they are missing. The manager computes, best-effort:

- an automatic **commit summary** from the branch tip: latest commit subject, author and
  date (ISO 8601) — always shown separately, never hidden by a description;
- an editable **local note** (below);
- an optional **description file** `.github/branch-description.md` at the branch tip;
- **GitHub PR info** for remote branches when the repository is GitHub and `gh` is
  installed/authenticated (skipped gracefully otherwise).

**Precedence.** The primary description and its source (`description_source`):

| Branch | Order (first non-empty wins) | `description_source` values |
| --- | --- | --- |
| local | local note → `.github/branch-description.md` → latest commit subject | `note`, `file`, `commit` |
| remote | local note → PR-body `Branch-Description:` marker → `.github/branch-description.md` → PR title → latest commit subject | `note`, `pr-marker`, `file`, `pr-title`, `commit` (`''` when none) |

`description_file` is `.github/branch-description.md` when that description file was found
on the branch (even if a higher-precedence note wins), else empty. On a remote branch with
no note and no metadata/PR info, the description is empty (`''`); the name and commit still
list. The automatic commit summary is always available separately.

**Editable local notes (local-only; nothing is pushed).** Notes live in the branch
repository's git config — never committed, never pushed, no remote write and no remote
confirmation needed:

- local branch: `branch.<name>.description` (git-native; compatible with
  `git branch --edit-description`, e.g. `git config branch.<name>.description "<text>"`);
- remote branch: `m2tw-remote.<name>.description` (a local note *about* the remote branch).

An empty note clears it. In the manager, select a branch and press **Edit local
description...** or **Edit remote description...**: a small prompt prefilled with the
current note (leave empty and press OK to clear; Cancel changes nothing) saves through
`BranchOps.ps1 -Operation set-description`; the lists and details refresh afterwards. From a
terminal:

```powershell
# local note for local branch integration
powershell -NoProfile -ExecutionPolicy Bypass -File windows\lib\BranchOps.ps1 `
    -Operation set-description -Name integration -Description "what this branch is for" `
    -BranchRepoPath F:\m2tw-branches -RepoUrl https://github.com/<owner>/<game-repo>.git
# clear it
powershell -NoProfile -ExecutionPolicy Bypass -File windows\lib\BranchOps.ps1 `
    -Operation set-description -Name integration -Description "" `
    -BranchRepoPath F:\m2tw-branches -RepoUrl https://github.com/<owner>/<game-repo>.git
# local note ABOUT a remote branch (still local only)
powershell -NoProfile -ExecutionPolicy Bypass -File windows\lib\BranchOps.ps1 `
    -Operation set-description -Name feature-a -Description "remote branch note" -Remote `
    -BranchRepoPath F:\m2tw-branches -RepoUrl https://github.com/<owner>/<game-repo>.git
```

`-Description` is one argument (`""` clears); `-Remote` targets the remote-branch note.
`-Json` returns `{operation:'set_description', name, remote, description, cleared}`;
human output is `description set for local branch '<name>'` / `description cleared for
remote branch '<name>'` (etc.). Exit codes: 0 ok, 2 usage/validation (missing/invalid
branch name or missing `-Description`), 75 another branch operation holds the lock.
`Set-BranchDescriptionNote` is the library helper behind it.

**Optional description file `.github/branch-description.md`.** A plain-text/Markdown
file committed at the branch tip. It is **optional** — never required; branches without
it fall back to the note/PR/commit subject. The tool only **reads** it; users (or an AI)
commit it on the branch with normal git. The text is trimmed and capped at 4000
characters. It is read from the local branch tip (`git show
refs/heads/<name>:.github/branch-description.md`) or from the remote tip, and works with
any remote (not just GitHub).

**GitHub PR info and the PR-body marker.** For remote branches only, when the source
repository is a GitHub repository and `gh` is installed and authenticated, the manager
lists the repository's pull requests (`gh pr list`, read-only and optional; skipped
gracefully when gh/GitHub is unavailable). Per remote branch it exposes the PR number,
title, state (`OPEN`/`CLOSED`/`MERGED`), draft flag and URL; when several PRs share a head
branch an **OPEN** one wins, otherwise the most recently updated is used. No PR lookup is
done for local branches.

A PR can carry a shared description through a line in its body (edited on GitHub, not by
the tool):

```
Branch-Description: short text for this branch
```

The key is case-insensitive and the HTML-comment form
`<!-- Branch-Description: short text -->` is accepted too; the first non-empty match is
used, trimmed. That marker overrides the branch description file and the PR title; the
**PR title** is used as the description when there is no marker and no higher-precedence
source. The tool never edits PRs.

**Reading descriptions and metadata.** *Refresh branches* (and the Build tab's *Refresh
list*) runs `windows/lib/BranchOps.ps1 -Operation list -Json`, which returns the existing
keys plus, for each local branch: `name`, `commit`, `short`, `subject`, `author`, `date`,
`note`, `description`, `description_source`, `description_file`; for each remote branch
the same fields plus `pr` (`{number, title, state, is_draft, url, branch_description}` or
`null`); and top-level `pr_error` (string; `''` when no PR lookup was attempted or it
succeeded). `remote_error` reports remote reachability/metadata problems and `pr_error`
reports PR-lookup problems; both are warnings — local branches still list and notes still
work. Plain `-Operation list` text shows `name  short  description` for local and remote
branches (falling back to `(no description)` when empty).

How remote metadata is read (best-effort; may take several seconds on a big repository):

- a **local-path** source repository is read directly (`git -C <path> for-each-ref ...`,
  the description file via `git show`), without fetching;
- a **network** repository uses a temporary bare cache repo in a temp folder: a shallow,
  blobless fetch of all branches (`git fetch --force --no-tags --prune --depth=1
  --filter=blob:none origin '+refs/heads/*:refs/remotes/origin/*'`), then metadata from
  `for-each-ref` and the description file lazily via `git show`; the temp cache is
  **removed afterwards**;
- if the metadata fetch fails, remote entries keep name + commit and the warning
  (`remote_error`) explains; notes and PR info still work where available.

Refresh is asynchronous in the manager (the window stays responsive). On a large
repository (a few hundred branches) a refresh took roughly **17 s** in the Windows
manager — the temporary metadata fetch, the PR list and the per-branch description-file
check — so expect a few seconds on big repositories. Nothing is written to the branch
repository or the remote by a refresh (the temp cache is removed).

**GitHub CLI and repository slug.** PR lookup needs `gh` (signed in as elsewhere) and a
GitHub source URL. `-GhExe` overrides the gh executable and `-PrRepoSlug <owner/repo>`
overrides the repository slug (useful for local-path remotes or tests); the default slug
comes from `SourceRepoUrl`. If gh is missing, not signed in or returns an error,
`pr_error` says so and descriptions fall back to note/file/PR title/commit subject —
nothing fails.

**Manager UI.** The local and remote branch lists show descriptions; selecting a branch
fills the **details label** with the full description and its source, the automatic
commit summary (author, date, subject), the local note, the description file when present,
and GitHub PR info (`GitHub PR #n (STATE[, draft]): title` + URL) for remote branches.
The self-test now defines **18 checks** (including the description precedence).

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

Paths (repo/build/tools/download cache/managed install root; the branch repository path
lives on the Branches tab), engine override, settings reload/reset, opening the
settings/log folders, stale build-lock cleanup, the **Visual Studio 2026 profile**
selector (description, estimates,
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
native packager. The v0.0028 local-branch key is `BranchRepoPath` (default
`F:\m2tw-branches`, editable on the Branches tab; the tool-managed bare branch
repository, initialised on first use). Old `settings.json` files keep loading: missing
keys fall back to the defaults and invalid values are normalised.

The manager version is **1.1.0** (shown in the window title and the About text; the tool
version comes from the package's `VERSION` file).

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

**v0.0028 status (2026-12-15):** again **no new real-Windows execution** in this
authoring session (the WinForms window still needs Windows). The new local-branch
library (`windows/lib/Branches.ps1`) and terminal wrapper (`windows/lib/BranchOps.ps1`)
are covered by the new offline cross-platform suite `windows/tests/branch-tests.ps1`
(temp dirs and local git repos only, no network, no WinForms; run with
`pwsh -NoProfile -File windows/tests/branch-tests.ps1`): **736 pass** (0 fail) on
PowerShell 7 on Linux. The extended `windows/tests/validate.ps1` passes
**398** checks (including static checks for the Branches tab, the
`BranchRepoPath` setting, the branch API and the 6-tab layout, plus the baseline
checks). The self-test now defines **17 checks** (including the 6-tab layout and the
branch helpers) and needs a real Windows/STA host. A run of the v0.0028 manager
(Branches tab and building a local branch on a real Windows machine) remains the
end-to-end validation step.

**v0.0029 status (2026-12-15):** again **no new real-Windows execution** in this authoring
session. The remote operations (`Push-LocalBranch`, `Merge-RemoteBranches`, BranchOps
`push` / `merge-remote` / `create -Push`, no-force/fast-forward-only refusals, atomic
rollback and confirmations) are covered by the offline cross-platform suite
`windows/tests/branch-tests.ps1` (local bare git repos stand in for the remote; no
network): **1123 pass** (0 fail) on PowerShell 7 on Linux. `windows/tests/validate.ps1`
is extended for the new operations, controls, confirmations and README checks:
**404/404 checks**. The manager version is **1.2.0**; the self-test still defines
**17 checks**. A run of the v0.0029 manager (remote operations on a real Windows machine)
remains the end-to-end validation step.

**v0.0030 status (2026-12-15):** again **no new real-Windows execution** in this authoring
session. Branch descriptions (automatic commit summary, local notes, optional
`.github/branch-description.md`, GitHub PR info + `Branch-Description:` marker,
precedence, `Set-BranchDescriptionNote`, `Get-RemoteBranchMetadata`, `Get-BranchListing`,
BranchOps `list -Json` / `set-description`, metadata/PR failure tolerance) are covered by
the offline cross-platform suite `windows/tests/branch-tests.ps1` (local bare git repos
and a fake `gh`; no network): **1279 pass** (0 fail) on PowerShell 7 on Linux.
`windows/tests/validate.ps1` is extended for the new controls, BranchOps options, list
JSON and README checks: **410/410 checks**. The manager version is **1.3.0** and the
self-test now defines **18 checks** (including description precedence). A real-repository
check (a large GitHub repository with 209 remote branches, 130 of them with PR info)
resolved descriptions as designed (PR title fallback, commit subject when there is no
PR); a refresh took about **17 s** there (temporary blobless metadata fetch + PR list +
per-branch description-file check). A run of the v0.0030 manager on a real Windows
machine remains the end-to-end validation step.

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
- **Branch descriptions** (v0.0030) are informational and best-effort, never required:
  the tool does **not** write or publish descriptions to the remote — notes are local git
  config only (never committed/pushed), and `.github/branch-description.md` / the PR-body
  `Branch-Description:` marker must be committed or edited by a person (or an AI) with
  normal git/GitHub. PR info needs GitHub + `gh`; otherwise `pr_error` and the fallbacks
  apply. A network remote's metadata is read through a temporary shallow fetch, so
  *Refresh branches* can take several seconds on a large repository (about 17 s in a
  209-branch GitHub repository); a local-path remote is read directly. Metadata/PR
  failures only warn — a description may be empty and fall back to the commit subject;
  they never block branch actions.
- **Local branches** (v0.0028) exist only in the tool-managed branch repository on
  this machine; local create/merge never push. Since v0.0029 the **explicit, confirmed
  remote actions** (push a local branch, create a remote branch, merge remote branches
  into a remote branch) are the only remote writes: fast-forward only, never force, only
  the named branch, and only to the configured `SourceRepoUrl`. Sharing a branch beyond
  that repository, or pushing a non-fast-forward update, still needs normal git. A local
  branch build uses the branch's **committed** tip (uncommitted edits in a worktree are
  not built), and a merge target that is checked out in another worktree is refused
  rather than moved. The branch helpers/BranchOps wrapper are covered by the offline
  branch-test suite on PowerShell 7; the WinForms Branches tab itself is validated
  statically/self-test and a real-Windows GUI run is still the end-to-end check.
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
- Local branches (v0.0028) live in the branch repository at `BranchRepoPath`, a bare git
  repo on this machine; local create/merge never write to the remote. Remote writes
  (v0.0029) are explicit and confirmed, fast-forward only and never force-push, push only
  the named branch (no tags, releases or PRs), and target only the configured
  `SourceRepoUrl`. A failed remote merge/push leaves the remote unchanged and restores the
  local target (or removes it if it had just been created). A local merge conflict
  restores the target to its previous tip, leaves no conflict markers and no temporary
  `.m2tw-merge-<guid>` worktree, and a target checked out in another worktree is refused
  rather than moved. Branch operations are serialised by `${BranchRepoPath}.lock`.
- Branch descriptions (v0.0030) are informational: notes are written only to the branch
  repository's local git config (`branch.<name>.description` / `m2tw-remote.<name>.description`;
  never pushed, no remote confirmation needed); `.github/branch-description.md` and the
  PR-body marker are read-only for the tool (users/AI commit/edit them); PR lookup is a
  read-only `gh pr list` (optional, GitHub only); remote metadata uses a temporary shallow
  cache in a temp folder that is removed afterwards. Failures only warn
  (`remote_error`/`pr_error`) and never change branches or block actions.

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
| Git clone/branch refresh fails | Sign in for the private repo in a normal terminal (`gh auth login` or Git Credential Manager), then retry; the zip/folder source always works without Git. If only the remote list fails, local branches in the branch repository still list and build. |
| Branch create fails with "already exists" / "branch names form a hierarchy" | Pick a different branch name: local and remote names are compared case-insensitively, and `foo` / `foo/bar` cannot both exist. The Branches tab shows the current local and remote names. |
| Branch operation fails with exit 75 / "another local branch operation is running" | Another create/merge holds the branch-repository lock (`.lock` next to the branch repo); wait for it to finish and retry. |
| "the local branch repository path exists but is not a bare git repository" | Move the existing folder away or set **Branch repository** on the Branches tab to a new/empty path; the manager initialises an empty folder as the bare repo on first use. |
| "the local branch repository is not readable ... (permission denied or access denied)" | Fix the folder's permissions/ACL for the user running the manager, or set **Branch repository** on the Branches tab to a readable/new path (exit 4). |
| "cannot open the local branch repository lock" | A permission/path problem opening `${BranchRepoPath}.lock` (exit 4 — this is not the busy case); fix the folder permissions or point the branch repository at a writable path. The busy case is exit 75 and names another running branch operation. |
| Merge refused: "local branch 'X' is checked out in another worktree" | A worktree (or your own checkout) has the target branch checked out; switch that worktree away or remove it (`git -C "<BranchRepoPath>" worktree remove <path>`), then merge again. |
| Merge fails: "git author identity is not configured" | Merges that create a commit need a git identity: `git config --global user.name "..."` and `git config --global user.email "..."` once, then retry. |
| Push refused: "cannot push local branch 'X': remote branch 'R' has commits that are not in the local branch (or has diverged); nothing was pushed" | The remote has work your local branch lacks. Merge/pull it into the local branch (or integrate first), then push again. No force-push is ever used. |
| "auto-merge failed for source ... into remote branch ... NOTHING was pushed" / "pushing remote branch ... failed; the remote branch was not changed" | The remote target is unchanged and the local target was restored (or removed if it had just been created). Resolve the conflict in the local branch / worktree, or fix the credentials/network, then retry. |
| Remote merge refused because the local branch named like the target is ahead/diverged | Push that local branch first with **Push selected local branch to remote...** (or move/delete it), then merge remote branches again; nothing on the remote was changed. |
| "local branch 'X' was created locally, but the push failed; the remote branch was not created/changed" | The local branch is kept; the remote branch was not created. Fix the credential/remote problem, then select the local branch and press **Push selected local branch to remote...**. |
| After a failed create+push, the new local branch is not yet shown in the Branches/Build lists | The local branch may have been created and kept while the push failed; press **Refresh branches** on the Branches tab to see it (the remote branch was not created). The Linux GUI refreshes automatically in this case. |
| Push/remote merge fails with authentication or network errors | Sign in for the remote repository with Git Credential Manager or `gh auth login` in a normal terminal; check that the Build tab **Repository URL** is a repository you can write to. The manager sets `GIT_TERMINAL_PROMPT=0`, so credential failures are reported instead of hanging. |
| Building a local branch uses the wrong commit | Local branches are built from their **committed** tip; commit edits in your worktree first. The log shows the source stage fetching the local branch from the branch repository. |
| Branch descriptions are empty or show only the commit subject | No note/file/PR was found. Set a local note with **Edit local description...** / **Edit remote description...**, or commit `.github/branch-description.md` on the branch; on a remote, add a `Branch-Description:` line to the PR body (or rely on the PR title). Descriptions are optional and never block anything. |
| "pull-request descriptions are unavailable" / `pr_error` is set | `gh` is missing, not signed in, or the repository is not GitHub / the slug is wrong. Sign in (`gh auth login`) or check the Build tab Repository URL; descriptions fall back to note/file/PR title/commit subject. Use `-PrRepoSlug` for a local-path remote. |
| *Refresh branches* is slow | On a network remote it does a temporary shallow/blobless fetch of all branches plus the PR list and per-branch description-file check (about 17 s for ~209 branches). The refresh is asynchronous — wait for it, or point `SourceRepoUrl` at a local-path repository (read directly). |
| A saved description note does not appear | Press **Refresh branches**; the note is local git config in the branch repository (`git -C "<BranchRepoPath>" config --get branch.<name>.description` or `m2tw-remote.<name>.description`) and is never pushed. Notes are local-only; the description file/PR marker is what other people can see. |
| GitHub PR info picks an unexpected PR | When several PRs share a head branch an OPEN one wins, otherwise the most recently updated. No PR lookup is done for local branches, and PR info is skipped gracefully without `gh`/GitHub. |
| Visual Studio installer asks for a reboot (exit 3010 / 0) | Reboot, then **Install / repair missing...** again. |
| The manager keeps asking about modifying an existing Visual Studio install | Leave **Don't ask me again** ticked (records `VsProfilePrompt=never`) or untick *Ask before modifying...* on the Settings tab; the explicit **Apply profile to existing Visual Studio...** button always works. |
| Visual Studio README-parity install is not complete | It is an attempt to mirror the upstream README, which may change: use **Apply profile to existing Visual Studio...** on the Settings tab to add the missing components, or switch the profile to Minimal build-only. |
| GitHub Desktop install failed | It is optional and unrelated to builds: ignore it, retry from the Dependencies tab later, or install it yourself. |
| "7-Zip (7z.exe) is required" | Install the 7-Zip prerequisite (Dependencies tab) and retry the install/game step. |
