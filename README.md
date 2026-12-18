# REX/M2EX build pipeline

Local-source pipeline for building **both** games from the unified `m2tw` repository:

| Target | Game | Solution | Binary | Data tree | Package | App id |
|---|---|---|---|---|---|---|
| **REX** | Rome: Total War (RTW) | `romans.sln` | `REX.exe` | `data_rtw/` | `REX.7z` | 4760 |
| **M2EX** | Medieval II: Total War (M2TW) | `medieval2.sln` | `M2EX.exe` | `data_m2tw/` | `M2EX.7z` | 4700 |

Shared: `runtime/` (49 files) plus the modder `tools/` that `medieval2.sln` produces.

**Status:** Stages 1-5 are **complete and tested**. Stage 4's live runs build, verify and publish
both games; the current latest is a verified **Release** build of upstream `2022` commit
`52ef1850` (run `20261111T234813Z-245544`, both packages verified; Retail is also supported and
was verified on earlier commits). Stage 5 adds the interactive menu, cleanup command, a
**114-test Linux-only regression suite**, runbook, and desktop launcher. A clean-Windows
provisioning run remains a separate optional check.
Tool versions: **v0.0001 -> v0.0017** (2026-11-18; version numbers are 1/10000 steps, so the
former v5 is now v0.0005). v0.0002 made the desktop shortcuts portable, added the Linux
dependency manager and multi-branch builds; v0.0003 added per-branch retention, safe build
installation into game copies and the **M2TW Build Manager** GUI ([gui/README.md](gui/README.md));
v0.0004 added the **Windows-only, no-VM build manager** ([windows/README.md](windows/README.md));
v0.0005 fixed the installed-shortcut launcher (symlinked paths) and added **disk-space
budgeting** with early refusal/warnings for downloads + builds; v0.0006 fixed Windows
child-process exit-code reporting and validated the Windows-only tool on a real Windows 11 VM
(self-test 9/9, 184-check suite); v0.0007 added the newcomer guides TLDR.md and START-HERE.md; v0.0008 added
`SETUP-AND-START.sh`, a one double-click Linux setup (shortcuts, dependency
check/install with sizes, then the Build Manager); v0.0009 makes SETUP-AND-START.sh create a
double-clickable `M2TW Auto Builder Setup and Start - Shortcut.desktop` in the package folder
(per-file trusted-launcher flag; no file-manager settings are changed); v0.0010 ships that
shortcut in the package itself as a **portable launcher** (it resolves its own folder when
launched, so it works wherever the package is unpacked and keeps working if moved); v0.0011
fixed the one-click setup closing its terminal before the Build Manager window had finished
starting (it now detaches properly, waits for the GUI, and reports any launch error); v0.0012
makes the **Windows-only manager fetch the newest `2022` branch commit before every build by
default** (managed clone; a local clone chosen by the user is never updated), adds the optional
Visual Studio 2026 profiles (the first-use question defaults to **minimal build-only**; the
**repository-README parity** profile installs the Insiders channel plus the full workload list
asked for by the m2tw README, and an existing install is only modified with consent) and
optional **GitHub Desktop** detection/install; v0.0013 aligns the tool with the upstream
`docs/HOW_COMPILE.md` build guide: the five upstream MSVC configurations (`Fast`, `Debug`,
`Release`, `Bench`, `Retail`) are selectable end to end (the clang variants are rejected with a
clear message), `Fast`/`Bench` are packaged by the tool's native zip packager because upstream
`build.py` cannot select them while `Debug`/`Release`/`Retail` keep the upstream `.7z` packager,
the guest build engine auto-recovers the stale-unity `error C1083 … unity_*.cpp` state after an
upstream unity reshuffle, dependency repair was hardened (vcpkg bootstrap retried 3×/30 s in
both provisioner and build engine; `packages.config` restore falls back to
`msbuild /t:Restore /p:RestorePackagesConfig=true`), managed Windows clones are created with
`core.autocrlf=false`, per-solution build timings are recorded, and the build
guides/READMEs/Windows kit document the new matrix. Verified by
`pipeline/tests/linux-only.sh` (114 pass), launcher tests (135), Windows validation (376),
GUI smoke (16) and a real Windows-VM **Release/all** build of `52ef1850` (packages
`REX-Release.7z` 157,605,902 B and `M2EX-Release.7z` 279,869,306 B; SHA-256, 7z integrity,
source-data membership and commit stamp all verified). **v0.0014** adds the free
non-commercial distribution terms ([LICENSE.md](LICENSE.md)), makes the Linux share kit
portable (the launcher resolves the pipeline and source mirrors from its own folder, and kit
staging rewrites the original machine's defaults), and adds the optional prompt before a
finished build is installed into the configured game folders (`M2TW_INSTALL_PROMPT`).
**v0.0015** makes the tool version explicit: the new root [VERSION](VERSION) file names the
current version, and it is shown by the launcher startup banner and
`m2tw-latest-build --version`, in the M2TW Build Manager window title, About tab and new
**GitHub** tab, and by the kit's `VERSION` file. It also makes the one-time GitHub sign-in
for the private repository an explicit prerequisite (GitHub CLI signed in with read access,
a read-only `m2tw-latest-build --check-github` diagnosis, or the SSH URL alternative), has
the dependency manager check `gh` and install it with apt or pacman (Arch/CachyOS package
`github-cli`), and makes the launcher fail fast with a writable-path message naming
`M2TW_CLONES_DIR`/`M2TW_ARTIFACTS_ROOT` when those directories are not writable.
**v0.0016** moves GitHub sign-in into the **M2TW Build Manager** window so recipients need no
terminal: the **GitHub** tab's **"Sign in to GitHub…"** dialog accepts a personal access token
with `repo` scope (the dialog opens the token-creation page, validates the account and
repository access, then hands the credential to the GitHub CLI credential store
`gh auth login --with-token`; the tool never stores or logs the token), and — when the tool
is packaged with a public OAuth client id in `M2TW_GITHUB_CLIENT_ID` — offers a one-click
browser device-code sign-in instead. `m2tw-build-manager --github-signin` opens that dialog
directly, and the launcher is GUI-first for authentication too (`M2TW_GH_LOGIN=gui`, or
`prompt` on a graphical session opens the GUI sign-in and waits up to
`M2TW_GH_GUI_TIMEOUT`, default 300 s); the terminal `gh auth login` remains a headless/CLI
fallback. See [VERSIONING.md](VERSIONING.md).
**v0.0017** adds the two onboarding features requested after v0.0016: (1) the Linux auto-build
tool now asks permission before checking the Windows build VM and offers the setup - it detects
the installed VM managers (VirtualBox, VMware, KVM/QEMU-libvirt, GNOME Boxes), offers the
recommended VirtualBox install, and offers to create or guide a Windows 11 VM (with all the
requirements, including roughly 80-100 GiB free disk, RAM/vCPU and guest-toolchain sizes; the
tool never downloads Windows and never starts a VM for setup). New
`launcher/m2tw-vm-setup.sh` with `check|plan|guide|install-manager|create-vm|setup` commands,
`m2tw-latest-build --vm-check` / `--vm-setup` modes and a consent-based `M2TW_VM_SETUP=auto|1|0`
build preflight, a `SETUP-AND-START.sh` VM step, and the user guide
[launcher/VM-SETUP.md](launcher/VM-SETUP.md). (2) the **M2TW Build Manager** Games tab has a
**"Per-branch install folders (auto-install)"** table mapping `M2TW_BRANCH_REX_DIRS` /
`M2TW_BRANCH_M2EX_DIRS`, so each branch can be auto-installed into its own REX/M2EX game folder
after every successful build of that branch (even with the global auto-install toggle off);
the launcher implements the same precedence and reports the resolved targets in `--dry-run`.
See [VERSIONING.md](VERSIONING.md) for the v0.0017 release record.
**v0.0021** adds **opt-in, disabled-by-default headless game-load smoke tests** for both
tools: they launch an installed REX/M2EX build, wait for the engine's own log to show the
requested screen loaded, close the game and print PASS/FAIL (see
[Headless game-load tests](#headless-game-load-tests-v00022--opt-in-disabled-by-default) below).
**v0.0022** adds the **Headless Tests** tab to the Linux M2TW Build Manager and lets the Auto
Builder run those tests automatically after a successful build that installed the build into a
game folder (still off by default; a failing test only warns).
Both the original and spare VMs are **powered off**; start the original with
`pipeline/rex-vm.sh start headless`.
**v0.0027** adds **local branch create + auto-merge** to the Linux tool. Branch creation
and merging were **not** in the tool before: it could only build branches that already
existed on the source repository (`--branch`/`--branches`), keep one published build per
branch, install per branch and select the source repository (`--repo-url` /
`M2TW_REPO_URL`). v0.0027 adds a tool-managed local branch repository
(`M2TW_BRANCH_REPO`), `--branch-list`, `--create-branch`, `--merge-into ... --merge ...`
(auto-merge only, atomic on conflict, nothing pushed), an 8th **Branches** tab in the
Linux M2TW Build Manager, and local branches are buildable with `--branch`/`--branches`
(they also appear in the Build tab). See
[Local branches: create and auto-merge](#local-branches-create-and-auto-merge-v0027).
**v0.0028** answers the follow-up request: (1) **merge remote branches into a new
branch in one step** — `--create-branch NAME [--from BASE] [--merge SOURCE ...]`
creates a local branch and auto-merges local/remote sources into it atomically (a
missing source leaves no branch behind; a failed merge removes the new branch), and
the Linux Build Manager's **Create local branch** form takes an optional merge-source
checklist (GUI 1.5); (2) the **Windows Build Manager** (version 1.1.0) now has the
same local-branch model in a new **Branches** tab — a tool-managed bare branch
repository (`BranchRepoPath`, default `F:\m2tw-branches`), local branches usable as
bases/sources, one-step create + optional merges, merge into an existing local
branch, and local branches buildable from the Build tab (remote branches remain the
default source). At v0.0028 everything stayed local: nothing was pushed (v0.0029 adds
explicit, confirmed remote writes, below). See
[Local branches: create and auto-merge](#local-branches-create-and-auto-merge-v0027)
and [windows/README.md](windows/README.md#branches-tab-local-create--auto-merge).
**v0.0029** answers "can people create remote branches, merge remote branches into other
remote branches, and upload local branches to a repo?": yes — the tool gains **explicit,
confirmed, fast-forward-only remote writes** on the configured remote repository
(`M2TW_REPO_URL` / Windows `SourceRepoUrl`; change it on the Build tab or with
`--repo-url` to push elsewhere). The Linux launcher/GUI (1.6) and the Windows manager
(1.2.0) gain `--push-branch NAME` (upload a local branch; creates the remote branch if
missing), `--merge-remote TARGET --merge SOURCE ...` (merge remote branches into a remote
target and push only that branch), and `--create-branch ... --push` (create the remote
branch); the Windows manager's Branches tab and `BranchOps.ps1` have the same operations.
Nothing is force-pushed, no tags/releases/PRs are created, and a conflict or failed push
leaves the remote unchanged and restores/removes the local target. See
[Remote branch operations (v0.0029)](#remote-branch-operations-v0029) and
[windows/README.md](windows/README.md#remote-branch-operations-push-create-remote-merge-remote).
**v0.0030** adds optional **branch descriptions**: an automatic commit summary for every
branch, editable local notes (`branch.<name>.description` / `m2tw-remote.<name>.description`),
an optional `.github/branch-description.md` file in the branch, and GitHub PR info plus a
PR-body `Branch-Description:` marker when `gh` is available. Descriptions are best-effort
and never block branch actions; notes are local-only writes (the tool never publishes
descriptions to the remote). Linux GUI 1.7 and Windows manager 1.3.0 show descriptions in
the branch lists with a details panel and edit-note buttons; Linux adds
`--set-branch-description` / `--set-remote-branch-description`, Windows adds BranchOps
`-Operation set-description`. See
[Branch descriptions (v0.0030)](#branch-descriptions-v0030) and
[windows/README.md](windows/README.md#branch-descriptions-v0030).
See [PLAN.md](PLAN.md) for the full plan, [state/stage4.json](state/stage4.json),
[state/stage5.json](state/stage5.json), and [state/vm-backups.json](state/vm-backups.json).

| Stage | State |
|---|---|
| 1 - local source import, validation, seed/delta bundles, doctor | complete |
| 2 - one-time OpenSSH bootstrap, key-only SSH, cold-start check | complete |
| 3 - guest apply, dual-game build/package | complete (v0.0013: five-config matrix; Fast/Bench native zip packaging) |
| 4 - host orchestration/publishing | complete (latest: verified Release/all of upstream 52ef1850) |
| 5 - convenience, automated tests, docs sync | complete (114-test Linux-only suite) |

---

## Guest state (Stages 2-4 complete)

Records: [state/stage2.json](state/stage2.json), [state/stage3.json](state/stage3.json),
[state/vm-backups.json](state/vm-backups.json)

- Host name `WINDOWS-BUILDER`; account `BUILDER\builder` (administrator).
- SSH: `OpenSSH_for_Windows_9.5p2`, service Automatic/Running, **key-only** access via the
  `rex-vm` alias (`127.0.0.1:2222`); interactive authentication disabled; allowed user
  `builder`; host-key pin matches the guest report.
- Build volume **`F:`** (`M2TW_BUILD`, 120 GiB, ~90 GiB free); pipeline root `F:\m2tw-ci`.
- Repo `F:\m2tw` is now **seeded in place** by `apply-bundle.ps1`: `.git` on branch `2022`,
  HEAD `7375dfe6d77bd5bcf0e3b63e5011fa5477dee6e3`, worktree clean, 17,771 tracked files, no
  remotes. Caches preserved: `bin/`, `obj/`, `packages/`, `vcpkg_installed/`, `vcpkg/`.
- Toolchain: Git 2.55, Python 3.15, vswhere + Windows SDK 10.0.26100.0, vcpkg + caches,
  NuGet at `F:\tools\nuget.exe`, **7-Zip 26.05 installed**.
- Toolset: Preview MSVC marker is absent, so the **stable v145 toolset 14.52.37025 fallback** is
  explicitly selected and recorded by `build.ps1` (`-RequirePreviewToolset` is available to fail
  preflight instead).
- Builds completed with the stable toolset fallback; `build.ps1` now invokes MSBuild directly
  (`/nr:false`) after the kit-wrapper invocation proved flaky on the luajit include path.
  Debug REX and Release both-games packages were produced, host-verified, and stored under
  `$HOME/.local/share/m2tw-builds/runs/`.
- VM safety: live pre/post snapshots remain on the **original**. The spare
  `windows11-clean-builder-20261029` is a **clean builder clone** (~67 GiB total, powered off):
  it keeps the source repo, vcpkg/NuGet caches, scripts and full VS/SDK toolchain, but no
  REX/M2EX build outputs or packages, no `m2tw-2022.zip`/`m2tw-2022`, and no source zip. The
  build disk is a fresh right-sized 40 GiB VDI; its build preflight passes. It has one clean
  snapshot `clean-builder-base-20261029`. Clone SSH is 2224; the original runs on 2222.
- Cold-start acceptance (Stage 2): ACPI shutdown, media detached, headless boot -> key-only SSH
  ready in ~11 s at the lock screen.
- Evidence: [bootstrap/guest-reports/](bootstrap/guest-reports/), `logs/stage2-*.png`,
  `logs/stage3-*.log`, `logs/stage3-guest-inventory.json`;
  [bootstrap/OpenSSH-Win64.provenance.txt](bootstrap/OpenSSH-Win64.provenance.txt),
  [bootstrap/7-Zip.provenance.txt](bootstrap/7-Zip.provenance.txt).

---

## Builds and artifacts

| Run | Config / target | Packages | Size | SHA-256 |
|---|---|---|---|---|
| `20261029T105117Z-13cef6` | Retail / both | `REX-Retail.7z` | 129,630,973 B | `227f43a4…1987787` |
| `20261029T105117Z-13cef6` | Retail / both | `M2EX-Retail.7z` | 281,590,472 B | `98d18aa7…32213ed1` |

- Host files: `$HOME/.local/share/m2tw-builds/runs/<run-id>/`
  (`manifest.json`, `result.json`, `SHA256SUMS`, `SHA256SUMS.host`, `build.log`, packages).
- Convenience pointer: `$HOME/.local/share/m2tw-builds/latest` -> the Retail run.
- Executables carry the imported commit: stamps show `7375dfe6`; `src/git_version.h` contains the
  full commit.
- Retail packages include `REX.xdb` / `M2EX.xdb`, runtime DLLs, matching game data,
  `steam_appid.txt` (4760/4700), and modder `tools/`. They are unsigned; the build log reports the
  absent signing certificate.
- Earlier Debug/Release runs were removed by the newest-only retention policy after Retail was
  published. Their manifests remain in `PLAN.md`/Stage 3 records only.
- Verification performed: SHA-256, `7z` integrity, commit stamp, app-id, exact source-data
  membership, and `.xdb` presence.

---

## Stage 4 orchestration

`pipeline/rex-build.sh` is the host-side orchestrator. It performs source
import/reuse, VM/SSH readiness, seed/delta selection, bundle transfer, guest
apply, build, artifact verification, and atomic publishing to
`runs/<run_id>/` with `latest`, `state.json`, `index.tsv`, and a retention policy
of **the newest run overall plus the newest run of every branch** (`keep.txt`
can pin extra runs); old guest outboxes are pruned too. Each branch's saved
build is exposed as `branches/<branch> -> ../runs/<run-id>`.

```bash
P=$HOME/m2tw-build-tool/pipeline

# Plan the operation without starting the VM or writing artifacts
"$P/rex-build.sh" --dry-run --reuse-source --config Release --target all

# Full run (validated; starts the VM and builds)
"$P/rex-build.sh" --source /path/to/m2tw-2022.zip --config Release --target all

# Build a non-2022 git branch from a clone: the ref is what the guest builds,
# the branch label is only the retention/saved-build key.
"$P/rex-build.sh" --source /path/to/game-source \
  --ref 2026-engine-parity/0 --branch engine-parity-0 \
  --config Release --target all

# Read-only status (text or JSON)
"$P/rex-status.sh"
"$P/rex-status.sh" --json
```

The latest Stage 4 live runs published verified builds to
`runs/<run-id>/`, updated `latest`/`state.json`/`index.tsv`, and refreshed the
`branches/` view. The verifier checks the 8-character commit stamp, exact
source-data membership, and Retail `.xdb` presence. Source-data membership uses
the retained import tree when available, otherwise the exact file list from the
import repo commit, so it still works after the original source folder or ZIP is
deleted.

### Changing the game source repository

The game engine source is not hardwired to one repository. It can be any
repository whose branch has the dual-game layout the pipeline requires
(`romans.sln` + `medieval2.sln`, `data_rtw` + `data_m2tw`, `runtime`).

- **Linux Build Manager:** Build tab -> **Source repository**. The field is
  saved as `M2TW_REPO_URL` in `~/.config/m2tw-latest-build.env`; changing it
  and pressing **Refresh from remote** lists that repository's branches.
- **Command line:** `launcher/m2tw-latest-build --repo-url URL`, or set
  `M2TW_REPO_URL` in the settings file/environment.
- **Windows Build Manager:** Build tab -> **Repository URL** (source mode
  *Git branch (managed clone)*). The value is stored as `SourceRepoUrl` in the
  manager settings; *Refresh list* and the next Build use it.
- **Local branches (v0.0028):** the Windows manager's Build-tab branch list also
  includes local branches from its branch repository (`BranchRepoPath`, default
  `F:\m2tw-branches`). Selecting a local branch stages the managed clone from the
  branch repository; remote branches still come from `SourceRepoUrl`. See
  [windows/README.md](windows/README.md#branches-tab-local-create--auto-merge).
- Zip/folder and local-clone source modes bypass the repository URL; pick one of
  those when the source lives locally instead of on a Git remote.

### Saved build per branch

The pipeline keeps **one published build per branch** on the Linux host:

- `--branch <name>` labels a build (`rex-import-source.sh` records it in the
  source state; `rex-build.sh` accepts it as an override).
- `--ref <name>` selects the git ref to import from a clone source (default:
  `SOURCE_REF` / `2022`). `--branch` remains a label; `--ref` is what the guest
  actually checks out and builds. ZIP/directory sources are synthetic refs and
  only use `--branch`.
- Without `--branch` the label is derived from the source/import name:
  `m2tw-2022.zip` -> `2022`, `import-family-tree-kin-marriage` ->
  `family-tree-kin-marriage`.
- `runs/<run-id>/manifest.json` records the branch under `source.branch`.
- `branches/<branch>` is a symlink to that branch's newest kept run, and
  `branches/index.tsv` lists every saved branch (`/` in a branch name becomes
  `_` in the link name, e.g. `feature/x` -> `feature_x`).
- Local branches created or merged with `--create-branch` / `--merge-into`
  (v0.0027; one-step create+merge in v0.0028) are built the same way; see
  [Local branches: create and auto-merge](#local-branches-create-and-auto-merge-v0027).

Building a different branch no longer deletes the previous branch's build.
Rebuilding the same branch replaces its saved build. Retention runs
automatically after every publish and can be re-run manually (see Stage 5).

**Windows guest outboxes** are pruned separately: by default the guest keeps
only the newest build outbox of the **main `2022` branch**, and removes the
outboxes of other branches once the host has published them (their Linux copy
stays). To let the guest hold multiple branches as well, set
`GUEST_RETENTION_BRANCHES` in `pipeline/config.env` (or pass
`--guest-branches` to `rex-build.sh`): `'*'` keeps one outbox per branch, a
comma-separated list keeps the chosen branches, and an empty value keeps none.

```bash
# Let the Windows guest also keep the family-tree branch's outbox:
"$P/rex-build.sh" --reuse-source --branch family-tree-kin-marriage \
  --guest-branches '2022,family-tree-kin-marriage' --config Release --target all --stop
```

```bash
P=$HOME/m2tw-build-tool/pipeline

# Label a branch when importing its checkout ...
"$P/rex-import-source.sh" --branch family-tree-kin-marriage \
  $HOME/m2tw-branches/import-family-tree-kin-marriage

# ... or when building (also works with --reuse-source).
"$P/rex-build.sh" --reuse-source --branch family-tree-kin-marriage \
  --config Release --target all --stop

# Where is the saved build of each branch?
ls -l $HOME/.local/share/m2tw-builds/branches/
cat $HOME/.local/share/m2tw-builds/branches/index.tsv
```

---

## Stage 5 operations

- Interactive menu:
  ```bash
  ./pipeline/rex-menu.sh
  ```
- Retention/cleanup:
  ```bash
  ./pipeline/rex-cleanup.sh --dry-run
  ./pipeline/rex-cleanup.sh --all    # host + guest (VM must be running)
  ```
  The policy is **newest build overall + newest N builds per branch**
  (`RETENTION_PER_BRANCH`, default 1), plus any run ids listed in `keep.txt`;
  the `branches/<branch>` links are refreshed.
  Guest outboxes follow `GUEST_RETENTION_BRANCHES` (default: only the `2022`
  branch; `*` = one outbox per branch).
- Regression tests:
  ```bash
  ./pipeline/tests/linux-only.sh
  ```
- Runbook/troubleshooting: [pipeline/RUNBOOK.md](pipeline/RUNBOOK.md)
- Share kit builder: `pipeline/make-share-kit.sh --flavor linux|windows|all` (Linux tool kit
  and Windows-only kit; never includes source, builds, VM images or keys; ships `LICENSE.md`
  and portable defaults so the kit runs from wherever it is unpacked)
- Optional terminal menu: `./pipeline/rex-menu.sh`

---

## Current source state

Latest source record: [state/source-latest.json](state/source-latest.json)

| | Legacy snapshot | Current source |
|---|---|---|
| Input | `$HOME/.local/share/m2tw-builds/vm-disks/m2tw-src.zip` | [incoming/m2tw-2022.zip](incoming/m2tw-2022.zip) |
| Files / bytes | 17,365 / 2,373,862,871 | 17,771 / 2,561,736,399 |
| Fingerprint | `121f12a4…7eeba14` | `5253feed…644fef7` |
| Synthetic commit | `16df04b49366` (import/1) | `7375dfe6d77b` (import/2) |
| Data (REX / M2EX) | 610 / 1,805 files | 992 / 1,808 files |
| Data bytes (REX / M2EX) | 129,707,647 / 554,018,316 | 317,307,217 / 553,451,176 |

Bundles in [bundles/](bundles/) (each with a `.sha256` sidecar):

- `m2tw-16df04b49366-seed.bundle` - 836,962,618 B (legacy full seed)
- `m2tw-7375dfe6d77b-seed.bundle` - 927,610,067 B (current full seed)
- `m2tw-7375dfe6d77b-delta-from-16df04b49366.bundle` - 91,007,428 B (thin delta, 9.8% of seed)

The two synthetic commits are the only history (identical re-imports reuse them). A real clone
would preserve the upstream commit instead; ZIP/dir sources necessarily get synthetic commits
(recorded with archive SHA-256 + fingerprint).

---

## Layout

```
$HOME/m2tw-build-tool/
  PLAN.md                     updated implementation plan
  README.md                   this runbook
  VERSION                     current tool version shown by the launcher, GUI and kits
  pipeline/
    config.env                portable VM/SSH/guest defaults + target mapping + limits
    config.local.env          machine-specific overrides (untracked; optional)
    rex-import-source.sh      import + validate + bundle
    rex-doctor.sh             read-only preflight (host + optional live guest)
    rex-vm.sh                 VM start/stop/status/SSH/NAT/ISO helper
    make-bootstrap-iso.sh     Stage 2 bootstrap ISO builder
    guest/                    bootstrap/harden PS1, apply-bundle.ps1, build.ps1,
                              check-syntax.ps1
    lib/common.sh             shared helpers
    lib/runs.py               branch labels + per-branch retention/branch views
    lib/winpath_guard.py      Windows checkout path validation
  incoming/                   local source archives (user-supplied)
  src/                        import repository + retained imported trees
  bundles/                    seed/delta git bundles
  logs/                       local import/doctor/diagnostic logs and screenshots
  bootstrap/                  OpenSSH/7-Zip fallbacks, guest reports, ISO inputs
  state/                      source records, latest copy, stage2 completion record
```

Guest layout after Stage 2:

```
F:\m2tw\        existing build tree (caches: bin/, obj/, vcpkg_installed/, packages/)
F:\m2tw-ci\     future pipeline bin/inbox/outbox/logs/state
C:\ProgramData\m2tw-ci\bin\   bootstrap/harden scripts copied by the ISO
```

Artifacts from future builds will publish under `$HOME/.local/share/m2tw-builds/runs/<run_id>/`
with a `latest` symlink, and one saved build per branch under
`$HOME/.local/share/m2tw-builds/branches/`; the old flat artifacts stay untouched.

---

## Quick start

```bash
P=$HOME/m2tw-build-tool/pipeline

# Read-only health check (never starts the VM)
"$P/rex-doctor.sh"

# VM convenience
"$P/rex-vm.sh" status
"$P/rex-vm.sh" start headless      # adds the runtime SSH forward
"$P/rex-vm.sh" ssh -- "cmd /c echo hello"
"$P/rex-vm.sh" stop

# Live host + guest check (VM running, key-only SSH already bootstrapped)
"$P/rex-doctor.sh" --vm

# Guest scripts (run over the rex-vm SSH identity after the host has transferred a bundle)
"$P/rex-vm.sh" ssh -- 'powershell -NoProfile -ExecutionPolicy Bypass -File F:/m2tw-ci/bin/apply-bundle.ps1 -BundlePath F:\m2tw-ci\inbox\<run>\source.bundle -ExpectedSha256 <sha> -Commit <commit>'
"$P/rex-vm.sh" ssh -- 'powershell -NoProfile -ExecutionPolicy Bypass -File F:/m2tw-ci/bin/build.ps1 -RunId <run> -Config Debug -Target rex -Commit <commit> -PreflightOnly'
"$P/rex-vm.sh" ssh -- 'powershell -NoProfile -ExecutionPolicy Bypass -File F:/m2tw-ci/bin/build.ps1 -RunId <run> -Config Debug -Target rex -Commit <commit>'

# Validate a source without importing it
"$P/rex-import-source.sh" --check-only $HOME/m2tw-build-tool/incoming/m2tw-2022.zip

# Import (writes bundles + state). A successful ZIP import renames the staged
# archive to incoming/m2tw-2022-<commit12>.zip so commits cannot overwrite
# each other. ZIPs supplied from outside incoming/ are left untouched.
"$P/rex-import-source.sh" $HOME/m2tw-build-tool/incoming/m2tw-2022.zip
"$P/rex-import-source.sh" $HOME/.local/share/m2tw-builds/vm-disks/m2tw-src.zip

# Import a new source with a thin delta from the previous import commit
"$P/rex-import-source.sh" /path/to/new-source.zip --base <previous-commit>

# Import from a real clone (preserves the upstream commit)
"$P/rex-import-source.sh" /path/to/m2tw-clone

# Import from an unpacked directory
"$P/rex-import-source.sh" "/path/to/unpacked/m2tw-2022"
```

## Fresh-Windows provision and build

A fresh Windows machine can install its own toolchain and build from a source
zip/folder with:

```powershell
# elevated PowerShell; provision-and-build.ps1 + build.ps1 in the same folder
powershell -NoProfile -ExecutionPolicy Bypass -File .\provision-and-build.ps1 `
  -SourceZip D:\m2tw-2022.zip -Config Release -Target all
```

or double-click `INSTALL-AND-BUILD.cmd` with the same arguments. The program
installs Git, Python, 7-Zip, NuGet, Visual Studio 2026 C++/SDK, bootstraps
vcpkg/NuGet, stages the source (creating a deterministic synthetic commit when
there is no `.git`), and then runs `build.ps1`.

On the Linux host, `pipeline/rex-provision-build.sh <zip-or-dir>` uploads the
source to an already-bootstrapped VM and runs the same provisioner over SSH.
See [pipeline/PROVISION-BUILD.md](pipeline/PROVISION-BUILD.md) for options,
installer sources, and caveats. The check/preflight/source-staging and
host-runner paths were tested on the existing guest; a full clean-Windows
install remains to be run.

Source requirements (configurable in `pipeline/config.env`):
`romans.sln medieval2.sln romans.vcxproj medieval2.vcxproj .gitattributes`
plus non-empty `data_rtw/`, `data_m2tw/`, `runtime/`. Missing either game half fails with exit 4.
The guard rejects Windows-incompatible paths (case collisions, reserved names, invalid chars,
trailing dots/spaces, component >255, path >240, symlinks).

Exit codes: `0` ok, `2` usage, `3` environment, `4` source import/validation, `6` bundle
creation, `75` import lock busy.

---

## Doctor

`rex-doctor.sh` checks the host, the VM's configuration (read-only), the imported source state,
and both game targets. It never starts or reconfigures the VM. `--vm` adds live guest checks over
the key-only SSH identity; these are reported as `SKIP` if the VM is not running.

On the current guest: **30 pass, 1 warning, 0 failures**. The expected warning is the missing
Preview MSVC toolset marker, for which the stable v145 fallback has been explicitly selected.
7-Zip is installed. While the VM is running, the host port and NAT-forward checks recognise the
pipeline's runtime `rex-ssh` rule as healthy.

---

## Space budget (downloads + build)

The tool estimates the space needed for an operation **before** it starts and refuses (or warns,
in the GUI) when there is theoretically not enough free space.

```bash
./launcher/m2tw-latest-build --space-plan          # human table, ends SPACE OK / WARNING
./launcher/m2tw-latest-build --space-plan --json   # machine-readable plan
```

The plan covers: missing-dependency download + install (via `launcher/m2tw-deps.sh plan`),
source mirrors per branch (`du` + headroom, or `M2TW_EST_SOURCE_GB`), artifacts for the requested
config/target (previous matching run sizes x `M2TW_EST_PACKAGE_MULTIPLIER` + `M2TW_EST_TEMP_GB`),
and a guest-build estimate (`M2TW_EST_GUEST_GB`, 20 GiB) with the note that the pipeline enforces
20 GiB free on `F:` at VM start (set `M2TW_GUEST_FREE_GB` to compare now). The build preflight
fails with exit 3 and a shortfall report; `M2TW_SPACE_CHECK=0` bypasses the check (not
recommended). The GUI Build tab shows the same plan live and asks for confirmation on a failed
plan; the Games tab checks the install target's free space; the Windows manager has an
equivalent predicted-space planner. The installer
([pipeline/rex-install-build.sh](pipeline/rex-install-build.sh)) also refuses a target with
insufficient free space unless `M2TW_INSTALL_ALLOW_LOW_SPACE=1`.

---

## Virtual machine setup and onboarding (v0.0017)

The Linux tool needs a **Windows 11 VirtualBox VM** for the MSVC build. v0.0017 makes that
requirement part of onboarding instead of a manual prerequisite:

```bash
bash launcher/m2tw-vm-setup.sh check    # read-only: VM managers + build VM found?
bash launcher/m2tw-vm-setup.sh plan     # requirements + free-space estimate
bash launcher/m2tw-vm-setup.sh setup    # consent wizard (VirtualBox + Windows VM)
bash launcher/m2tw-vm-setup.sh guide    # requirements + both setup paths
```

- With the user's permission the launcher checks the Windows build VM before a build/dry run
  (`M2TW_VM_SETUP=auto|1|0`; `m2tw-latest-build --vm-check` is the read-only report,
  `--vm-setup` the wizard). A missing VM is a warning, never a silent hard failure in the
  preflight: the pipeline still reports the real VM/SSH error.
- If no manager is installed the wizard offers **VirtualBox** (recommended) through the existing
  dependency manager (`launcher/m2tw-deps.sh install --only virtualbox`), after asking and
  showing the download/installed size.
- It then offers to create the VM **shell** (VM + sparse 80 GiB disk + SATA controller + Windows
  11 ISO attachment + SSH NAT forward) or to guide the manual route, and always prints the
  requirements: Windows 11 x64 ISO ~6.5 GiB (user-supplied), ~80-100 GiB free host disk, 8-12 GiB
  VM RAM (16+ GiB host recommended), 4-8 vCPU, 20 GiB guest free minimum, ~9 GiB download /
  ~23 GiB installed for the VS 2026 Build Tools + Windows 11 SDK + vcpkg inside the guest.
- The tool **never downloads Windows, never installs Windows and never starts the VM**; after the
  manual Windows install, the guide covers the SSH key (`~/.ssh/m2tw_vm`), the NAT port-forward
  (127.0.0.1:2222) and the provisioning step
  ([pipeline/PROVISION-BUILD.md](pipeline/PROVISION-BUILD.md)). Verify with
  `pipeline/rex-vm.sh status` or `m2tw-latest-build --vm-check`.
- `SETUP-AND-START.sh` runs the same consent wizard as its VM step (`--no-vm` /
  `M2TW_SETUP_NO_VM=1` to skip it). Full guide: [launcher/VM-SETUP.md](launcher/VM-SETUP.md).

## Per-branch build installation (v0.0017)

`M2TW_INSTALL_AFTER_BUILD=1` installs every finished build into the configured global game
folders. For multi-branch work, v0.0017 adds per-branch targets:

```
M2TW_BRANCH_REX_DIRS="2022=$HOME/Games/Rome Total War Gold;feature-x=$HOME/Games/REX-feature-x"
M2TW_BRANCH_M2EX_DIRS="2022=$HOME/Games/Medieval II Total War;feature-x=$HOME/Games/M2EX-feature-x"
```

- entries are `branch=/absolute/game/folder`, separated by `;`, split on the first `=`; a branch
  with a target is installed after **every successful build of that branch**, even when
  `M2TW_INSTALL_AFTER_BUILD=0`, and its target wins over the global `M2TW_*_GAME_DIR`;
- a branch that sets only one of the two keys installs only that game (the other follows the
  global settings when auto-install is on);
- malformed/relative entries are ignored with a warning (never fatal); Steam libraries are
  always refused; `M2TW_INSTALL_PROMPT=1` still asks first and shows the branch-resolved paths;
- the safer GUI editor is the **M2TW Build Manager -> Games** tab
  ("Per-branch install folders (auto-install)", see [gui/README.md](gui/README.md));
  `m2tw-latest-build --dry-run` prints the resolved targets for each branch.

## Local branches: create and auto-merge (v0.0027)

**Was branch creation or merging already in the tool?** No. Before v0.0027 the Linux
tool could build branches that already existed on the source repository
(`--branch`/`--branches`, including non-`2022` remote branches), keep one published
build per branch, install builds per branch and select the source repository
(`--repo-url` / `M2TW_REPO_URL`). It could not create a branch or merge branches.
v0.0027 adds both, **local only**. At that release only the Linux tool had them; v0.0028
adds **one-step create + merge** (`--create-branch NAME [--from BASE] [--merge SOURCE ...]`)
and the same local-branch model to the **Windows Build Manager** (version 1.1.0, **Branches**
tab — see [windows/README.md](windows/README.md#branches-tab-local-create--auto-merge)).
Merging remote branches into a **new** branch is now one step; before v0.0028 you had to
create the branch first and then merge into it. v0.0029 adds **remote writes** — upload a
local branch, create a remote branch, and merge remote branches into a remote branch —
explicitly and only after confirmation (see [Remote branch operations (v0.0029)](#remote-branch-operations-v0029)).

### Local branch repository

- Local branches live in a tool-managed **bare** git repository at `M2TW_BRANCH_REPO`
  (default `$M2TW_CLONES_DIR/branch-repo`; `M2TW_CLONES_DIR` defaults to
  `<tool folder>/clones`, so normally `<tool folder>/clones/branch-repo`). Local
  branches are `refs/heads/<name>` there. (The Windows manager has its own branch
  repository at `BranchRepoPath`, default `F:\m2tw-branches`; the same model applies.)
- Remote branches are fetched on demand into `refs/remotes/origin/<name>` from
  `M2TW_REPO_URL`. Local create/merge are local only: **nothing is pushed**, no pull
  request or release is created, and they never write to `origin`. v0.0029 adds explicit,
  confirmed, fast-forward-only remote writes — see
  [Remote branch operations (v0.0029)](#remote-branch-operations-v0029).
- A local branch **wins** over a same-named remote branch when building: `--branch
  NAME` builds the local tip.
- Like the other launcher settings, `M2TW_BRANCH_REPO` is read from
  `~/.config/m2tw-latest-build.env`, and a value in that settings file overrides the
  same exported environment variable. The GUI saves its settings file before it runs a
  branch command.
- An existing **empty** directory at `M2TW_BRANCH_REPO` is initialised as the bare
  repository by the first `--create-branch` or `--merge-into`; `--branch-list` treats
  it as absent (`branch_repo_exists: false`, `local: []`). A non-empty path that is not
  a bare repository is refused with a hint to move it away or choose a new path, and an
  unreadable path reports permission denied (exit `4`). During a build or `--status`
  run, a non-bare or unreadable `M2TW_BRANCH_REPO` is ignored with a warning and local
  branches are not used in that run.
- Local branch names form a **hierarchy** (like git refs): `--create-branch` refuses
  (exit `2`) names that collide with an existing local branch — for example, with local
  `foo/bar`, creating `foo` or `foo/bar/baz` is refused ("branch names form a
  hierarchy").
- Creating or merging does not start a build and needs no Windows VM.

### CLI

```bash
L=launcher/m2tw-latest-build

# List local branches (branch repo) and remote branches (read-only)
$L --branch-list
$L --branch-list --json          # machine-readable, used by the GUI

# Create a LOCAL branch from M2TW_BRANCH (normally 2022) or an explicit base
$L --create-branch my-fix
$L --create-branch my-fix --from 2022
$L --create-branch my-fix --from origin/2022   # force the remote base

# Create a NEW branch AND auto-merge local/remote sources into it in one step
$L --create-branch integration --from 2022 --merge feature-a --merge origin/feature-b

# Auto-merge one or more branches into an existing local branch
$L --merge-into my-fix --merge 2022
$L --merge-into my-fix --merge feature-a --merge feature-b

# Build the local branch like any other branch (and dry-run it first)
$L --branch my-fix --dry-run
$L --branch my-fix --config Release --target all

# v0.0029 remote writes (explicit; fast-forward only; never force)
$L --push-branch my-fix                         # upload local my-fix -> remote my-fix
$L --create-branch integration --from 2022 --merge feature-a --push  # create local + remote
$L --merge-remote integration --merge feature-a --merge origin/feature-b  # merge on the remote
```

- `--branch-list [--json]` is read-only and takes no lock. It lists local branches
  (name, commit, subject) and remote branches (name, commit), sorted by name. With
  `--json` the fields are `repo_url`, `branch_repo`, `branch_repo_exists`, `local`
  (objects with `name`, `commit`, `short`, `subject`), `remote` (objects with `name`,
  `commit`) and `remote_error`; `local` is `[]` when the branch repository does not
  exist yet. If the remote cannot be read, a plain warning is printed, the remote list
  is empty and the exit code is still `0`. On Linux both the plain and the `--json`
  listing are rendered with python3 (v0.0030 descriptions/PR info are assembled there).
- `--create-branch NAME [--from BASE] [--merge SOURCE ...] [--push]` creates a local branch.
  `BASE` defaults to `M2TW_BRANCH` (normally `2022`). Base resolution: `origin/<name>`
  forces the remote branch `<name>`; otherwise the local branch is used if it exists,
  else the remote branch (fetched on demand from `M2TW_REPO_URL`). The branch is created
  with `git branch --no-track`, so it has **no upstream tracking** and a later `git push`
  cannot target a remote branch by accident. The name is refused (exit `2`) if it is
  invalid or already exists locally or on the remote (a failed remote lookup only
  warns and continues); an invalid base name exits `2` and a base that cannot be found
  exits `4`.
  Each repeatable `--merge SOURCE` (local, or `origin/NAME` for the remote branch,
  fetched on demand) is then auto-merged into the **new** branch in the same command,
  using the same rules as `--merge-into` (fast-forward allowed; "Already up to date" is
  success). This one-step create is **atomic**: every base and source is resolved before
  the branch is created, so a missing/unresolvable source leaves **no** new branch
  (exit `4`); if any merge fails the new branch is **deleted again** (exit `4`, "the new
  branch was removed and NOTHING was changed"), with no conflict markers or leftover
  worktree. A plain `--merge NAME` where `NAME` is the new branch itself is refused
  (exit `2`); `origin/NAME` is the remote ref and is not a self-merge. Note that a new
  branch name matching an existing remote branch is still refused (the v0.0027
  remote-name collision rule), even when `origin/NAME` is a merge source — so
  `--create-branch foo --merge origin/foo` is refused while remote `foo` exists; use a
  different new name (`--create-branch integration --merge origin/foo`). Without
  `--merge`, create behaves exactly as before. Success prints the
  `created local branch …` line, a `source '…': merged` / `already up to date` line per
  source, `merged N source(s) into new branch '<name>'`, the `new tip:` and
  `local only: nothing was pushed` (that last line is omitted when `--push` is given).
  `--push` (only valid with `--create-branch`) then uploads the new local branch to
  create the remote branch of the same name: the local create(+merge) happens first, and
  if the push fails the **local branch is kept** while the remote branch is not
  created/changed (exit `4`); on success the create output is followed by the push lines.
  Without `--push`, create never writes to the remote.
- `--merge-into TARGET --merge SOURCE [--merge SOURCE ...]` merges one or more
  branches into the existing **local** branch `TARGET` (create it first with
  `--create-branch`; a missing or remote-only target exits `2` with that hint). Each
  `SOURCE` resolves like `BASE` (`origin/<name>` forces the remote; local first, else
  remote, fetched on demand). At least one `--merge` is required (exit `2`);
  duplicates are merged once; a source equal to the target (**plain** name) is refused
  (exit `2`), while `origin/TARGET` is a different ref and is allowed — it merges the
  remote branch of that name into the local `TARGET` (the GUI hides both `TARGET` and
  `origin/TARGET` from the source list, so use the terminal for that merge). A
  `TARGET` that is currently checked out in another worktree is also refused (exit
  `2`, `TARGET` unchanged) — switch that worktree away or remove it first; the tool
  never moves a checked-out branch. Fast-forward merges are allowed, and "Already up to
  date" counts as success. `--merge` is also valid with `--create-branch` and
  `--merge-remote`; with none of those modes it is a usage error.
- **Auto-merge only, atomic on conflict.** The merge runs in a temporary worktree next
  to the branch repository (a uniquely named `.m2tw-merge.*` directory) with
  `git merge --no-edit`. If **any** merge fails (a conflict, missing git identity, …),
  the in-progress merge is aborted,
  `TARGET` is restored to its original tip, the worktree is removed, and the command
  reports which source failed and that the target is unchanged. It exits `4`. You
  never resolve conflicts through the tool: no conflict markers are left in the
  branch repository or worktree, and no partial merge is kept. On success the
  worktree is removed and the new `TARGET` tip is printed.
- A mutation lock (`flock` on `${M2TW_BRANCH_REPO}.lock`) serialises create/merge;
  when it is busy the command exits `75`. Bad usage exits `2`; a missing base or a
  failed merge exits `4`.
- A created or merged branch is local only: you can **build** it, but nothing is pushed
  until you explicitly ask — `--push-branch`, `--create-branch ... --push` or
  `--merge-remote` (see [Remote branch operations (v0.0029)](#remote-branch-operations-v0029)).

### Building a local branch

`--branch NAME` / `--branches` accept local branch names, and the M2TW Build
Manager's **Build** tab lists them (a local branch wins over a same-named remote
branch). For a local branch the per-branch mirror (`clones/m2tw-<slug>`) is
fetched/cloned from the local branch repository instead of the remote, and the build
uses the local tip. The GitHub branch probe is skipped for local branches, so the
branch itself needs no remote fetch. `--status` reports `status for local branch …`
with no GitHub wording, `--dry-run` works, `--check-github` reports the branch as
local and checks that the remote repository is reachable, and normal builds and
per-branch installs work.

The launcher now passes `--ref <branch>` to `pipeline/rex-build.sh` for **every**
branch. That is required for local branches, and it also fixes non-`2022` remote
branch builds: the mirror is checked out on the branch, so the guest must import that
ref instead of always importing `2022`. `--dry-run` prints the same command including
`--ref <branch>`.

### Working on a local branch

The branch repository is **bare**, so there is no working tree to edit. Check the
branch out in a separate worktree (or clone the branch repository), edit/commit there,
then build the branch by name — the launcher builds the local tip. Builds use the
branch's **committed** tip: commit your changes in the worktree before running
`--branch NAME`; uncommitted worktree edits are not built (the mirror is
cloned/fetched from the branch repository):

```bash
# add a worktree next to the branch repo (or: git clone "$M2TW_BRANCH_REPO" ../m2tw-work)
git -C "$M2TW_BRANCH_REPO" worktree add ../m2tw-work my-fix
# ... edit and commit in ../m2tw-work ...

# build the local branch by name (dry-run first if you like)
m2tw-latest-build --branch my-fix --dry-run
m2tw-latest-build --branch my-fix

# remove the worktree when you are done
git -C "$M2TW_BRANCH_REPO" worktree remove ../m2tw-work
```

You can work on a local branch in a worktree, but **switch that worktree away or remove
it before merging into that branch**: `--merge-into` checks out `TARGET` in its own
temporary worktree and refuses with a clear error (exit `2`, `TARGET` unchanged) when
`TARGET` is already checked out in another worktree. It never moves a checked-out
branch. Remove the worktree first (`git -C "$M2TW_BRANCH_REPO" worktree remove <path>`),
switch it to another branch, or merge into a different local branch.

### GUI: Branches tab

The Linux M2TW Build Manager (GUI 1.7 in v0.0030) has **9 tabs**: Build, **Branches**,
Storage, Games, Headless Tests, Dependencies, About, GitHub, **Modding (beta)**. The **Branches** tab sits
right after Build and is a thin front-end over the launcher:

- It shows the source repository URL, the local branch repository path
  (`M2TW_BRANCH_REPO`, editable; empty means the launcher default, saved in the
  managed settings block and passed to child launchers) and the note **"Local only —
  nothing is pushed by local create/merge; remote writes are separate, explicit and
  confirmed."**
- **Refresh branches** runs `--branch-list --json` and lists local branches
  (Name | Commit | Subject) and remote branches.
- **Create local branch** takes a name, a base (chosen from local + remote branches;
  default `2022` when present, otherwise the checked Build-tab branch, then the first
  available branch) and an **optional merge-source checklist** (local + remote
  branches), and runs `--create-branch NAME --from BASE --merge SRC ...` in one step
  (v0.0028). On success the new branch is added (checked) to the Build tab so it can be
  built immediately; on failure the log/status report that no local branch was created
  (a conflict cancels the whole create+merge operation, so the new branch is removed).
  The checkbox **Also push the new branch to the remote (create remote branch)**
  (v0.0029) additionally runs `--push` after confirmation, creating the remote branch;
  if the push fails the local branch is kept and the status says the remote branch was not
  created.
- **Push selected local branch to remote** (v0.0029) uploads the selected local branch
  with `--push-branch NAME` after a confirmation dialog showing the remote URL and the
  branch; it is fast-forward only, never force-pushes, creates the remote branch if
  missing and refuses when the remote has commits the local branch lacks.
- **Merge remote branches into a remote branch** (v0.0029) picks a remote target and
  remote sources (target excluded) and runs `--merge-remote TARGET --merge SRC ...` after
  confirmation; only the target is pushed, a conflict or failed push leaves the remote
  unchanged and restores/removes the local target, and a local target ahead of/diverged
  from the remote is refused (exit `2`). See
  [Remote branch operations (v0.0029)](#remote-branch-operations-v0029).
- **Merge into target** picks a target (local branches only) and one or more sources
  (local + remote; the target and its `origin/TARGET` counterpart are hidden from the
  list — the launcher still allows `origin/TARGET` from the terminal) and runs
  `--merge-into TARGET --merge SRC ...`. The tab explains that this is auto-merge only
  and that a conflict cancels the whole merge and leaves the target unchanged; success
  refreshes the lists, and a failure shows the log/status and that the target is
  unchanged.
- The Build tab's **Refresh from remote** also discovers local branches through
  `--branch-list --json` (falling back to `git ls-remote --heads`), keeping exact
  branch names and marking the local ones.
- Branch operations are performed by the launcher only; the GUI runs no git commands
  for them. See [gui/README.md](gui/README.md).

### Windows Build Manager: Branches tab (v0.0028)

The Windows-only manager (version 1.3.0) has the same local-branch model in a new
**Branches** tab. Its tabs are now **Build, Branches, Dependencies, Storage, Games,
Settings / About** (six tabs, Branches after Build). It manages a tool-managed bare
branch repository at `BranchRepoPath` (default `F:\m2tw-branches`), creates local
branches from local names or `origin/NAME` remote bases with an optional auto-merge
source checklist, merges local/remote sources into an existing local branch (auto-merge
only, atomic, target unchanged on conflict; a conflict while creating removes the new
branch), and lists local branches in the Build tab (a local branch wins over a
same-named remote branch). Building a local branch stages the managed clone from the
branch repository and points the clone's `origin` at it; remote branches remain the
default source from `SourceRepoUrl`. Local create/merge never push; v0.0029 adds the
same explicit, confirmed, fast-forward-only remote writes as Linux (create a remote
branch, push a selected local branch, merge remote branches into a remote branch — see
[Remote branch operations (v0.0029)](#remote-branch-operations-v0029)). The helpers are
also usable from a terminal: `windows/lib/BranchOps.ps1`
(`list`/`create`/`merge`/`push`/`merge-remote`, `-Json`). Details:
[windows/README.md](windows/README.md#branches-tab-local-create--auto-merge) and
[windows/README.md](windows/README.md#remote-branch-operations-push-create-remote-merge-remote).

`M2TW_BRANCH_REPO` is documented in [launcher/m2tw-latest-build.env](launcher/m2tw-latest-build.env)
and the launcher help header.

## Remote branch operations (v0.0029)

**Was uploading or remote merging in the tool before?** No. Until v0.0029 the tool never
pushed; it only fetched and built. v0.0029 adds three **explicit, confirmed,
fast-forward-only remote writes** on both platforms: upload a local branch, create a
remote branch (create + push), and merge remote branches into a remote branch.

### Safety rules (both platforms)

- **The remote is the configured source repository only**: `M2TW_REPO_URL` on Linux /
  `SourceRepoUrl` on Windows. There is no separate push URL; to upload somewhere else
  (for example a fork), change the repository URL first (Linux Build tab / `--repo-url`;
  Windows Build tab *Repository URL* / `BranchOps.ps1 -RepoUrl`).
- **Fast-forward only; never force.** Pushes use
  `git push <url> refs/heads/<local>:refs/heads/<remote>` with `GIT_TERMINAL_PROMPT=0`;
  no `--force` and no `--force-with-lease` is ever used. If the remote has commits the
  local branch does not, the push is refused and nothing is pushed.
- **Confirmed before every remote write** in both GUIs: the dialog shows the remote URL
  and the branch(es) involved. On the CLI the flags are explicit; nothing pushes
  implicitly.
- **Only the named branch** is pushed. No tags, releases or PRs are created.
- **Atomic failure:** for a remote merge, a conflict, merge failure, rejected push or
  fetch error leaves the remote branch unchanged and restores the local target (or removes
  it if the operation had just created it). A failed create+push keeps the local branch and
  leaves the remote branch uncreated/unchanged; a failed push-branch changes neither side.
  Remote writes use the same branch-repository lock; a busy lock exits `75`. A
  permission/path problem opening the lock exits `4`.
- Credentials come from the configured git credential helper / Git Credential Manager /
  `gh`; `GIT_TERMINAL_PROMPT=0` means a missing login fails with a message instead of
  prompting or hanging.

### Linux CLI

```bash
L=launcher/m2tw-latest-build

# Upload local branch NAME to remote branch NAME (same name); remote missing -> created
$L --push-branch my-fix

# Create the local branch (+ optional merges) and create the matching remote branch
$L --create-branch integration --from 2022 --merge feature-a --push

# Merge remote branches into remote branch TARGET; pushes only TARGET
$L --merge-remote integration --merge feature-a --merge origin/feature-b
```

- **`--push-branch NAME`** uploads the local branch `NAME` to the same-named branch on
  `M2TW_REPO_URL`. It is a standalone mode (no build, no VM). Remote branch missing →
  **created**: `[m2tw] created remote branch '<name>' at <12> (pushed local branch
  '<name>')`; fast-forward → `[m2tw] pushed local branch '<name>' to remote: <old12> ->
  <new12>`; equal → `[m2tw] remote branch '<name>' is already up to date at <12>`. A
  missing local branch exits `2`; a remote branch with commits not in the local branch
  (diverged or local behind) is **refused** (exit `4`) with the "remote branch has
  commits that are not in the local branch ... nothing was pushed" message; a
  rejected/network/auth push exits `4` (`pushing local branch '<name>' failed; the remote
  branch was not changed`); a busy lock exits `75`.
- **`--merge-remote TARGET --merge SOURCE [--merge SOURCE ...]`** merges **remote**
  `SOURCE` branches into the **remote** `TARGET`. Plain names mean remote branches (even
  if a local branch has that name); an `origin/` prefix is accepted and stripped. The
  target must exist on the remote (missing target exits `4`), at least one source is
  required (exit `2`), and a source equal to the target is refused (exit `2`). The target
  and all sources are fetched and validated before anything is changed; the merge runs in
  the existing unique temporary worktree (auto-merge only, fast-forward allowed, "already
  up to date" is success, merge message `Merge branch '<source>' into <TARGET>`).
  The local branch named like the target is handled safely:
  - **absent** → created at the remote tip and kept after success;
  - **behind** the remote → fast-forwarded to the remote tip first;
  - **ahead or diverged** → refused (exit `2`): the local branch has commits not on the
    remote — push it first with `--push-branch TARGET` or move/delete it; nothing changed;
  - **checked out in a worktree** → refused (exit `2`) like the existing worktree guard.

  If any merge fails (conflict etc.) the remote is unchanged, the local target is
  restored (or deleted if just created) and the command exits `4`:
  `auto-merge failed for source '<s>' into remote branch '<T>' (conflict or merge
  error); NOTHING was pushed`. A rejected push (remote moved, auth/network) exits `4`
  with `pushing remote branch '<T>' failed; the remote branch was not changed`, again
  restoring/deleting the local target. On success the local target, the merged tip and
  the remote target all match; **only** remote branch `TARGET` is pushed. Output includes
  per-source `source '<s>': merged` / `already up to date`, `merged N source(s) into
  remote branch '<T>' (M already up to date)`, `remote branch '<T>' updated: <old12> ->
  <new12>` (or `remote branch '<T>' is already up to date at <12>`), `local branch '<T>'
  now at <12>`, and `only remote branch '<T>' was pushed (nothing else was changed).`
- **`--create-branch NAME [--from BASE] [--merge SOURCE ...] --push`**: `--push` is only
  valid with `--create-branch` (not with `--merge-into`; a bare `--push` is a usage error,
  exit `2`). After the local create(+merge) succeeds, the new local branch is pushed to
  create the remote branch `NAME`; the remote `NAME` cannot already exist (the v0.0027
  remote-name collision rule still applies). If the push fails, the **local branch is
  kept** and the remote branch is not created (exit `4`: `local branch '<name>'
  was created locally, but the push failed; the remote branch was not changed`);
  on success the create output (without its `local only: nothing was pushed.` line when
  `--push` is given) is followed by the push lines. Without `--push`, create never writes
  to the remote.
- `--merge` remains valid with `--create-branch`, `--merge-into` and `--merge-remote`;
  with none of them it is a usage error. `--branch-list` and the build modes are
  unchanged. Exit codes: `0` ok, `2` usage/validation (including a local remote-merge
  target that is ahead of the remote), `4` fetch/merge/push refusal or failure, `75`
  another branch operation is running.

### Linux GUI 1.6

- The **Create local branch** form has the checkbox **Also push the new branch to the
  remote (create remote branch)**; when ticked, after confirmation it runs
  `--create-branch NAME --from BASE [--merge SRC ...] --push`. A failed push keeps the
  local branch; the status/log say the local branch exists and the remote branch was not
  created.
- Select a row in the **Local branches** table and press **Push selected local branch to
  remote**; after a confirmation dialog (remote URL + branch, fast-forward only, no
  force) the GUI runs `--push-branch NAME`, logs the result and refreshes on success.
- The new **Merge remote branches into a remote branch** group has a remote target combo,
  a remote source checklist (target excluded) and **Merge remote branches**; after
  confirmation it runs `--merge-remote TARGET --merge SRC ...`, logs the result and
  refreshes. On failure the status says the remote branch is unchanged.
- Every remote write is confirmed first; the GUI still runs no git commands — it only
  calls the launcher. See [gui/README.md](gui/README.md).
- Since v0.0030 (GUI 1.7) the local table (`Name | Commit | Description`), the remote list
  and a details panel show branch descriptions, commit summaries and GitHub PR info;
  **Edit local description...** / **Edit remote description...** save a local note (empty
  clears; local-only, nothing pushed). See
  [Branch descriptions (v0.0030)](#branch-descriptions-v0030).

### Windows Build Manager 1.3.0

The Branches tab has the same three remote actions, all confirmed, fast-forward only and
never force-pushing: the **Also create the remote branch (push the new branch to the
remote)** checkbox in the Create group, **Push selected local branch to remote...** for a
selected local branch, and the **Merge remote branches into a remote branch (push;
confirmed, fast-forward only)** group with a remote target, remote sources (target
excluded) and **Merge remote branches...**. BranchOps runs them as
`-Operation push`, `-Operation merge-remote` and `-Operation create -Push`; the branch
catalogue refresh, completion messages and busy-button handling follow the local
operations. Since v0.0030 (manager 1.3.0) the lists show branch descriptions with a
details panel and **Edit local description...** / **Edit remote description...** buttons;
the refresh runs BranchOps `list -Json` and includes the metadata and PR info (async, can
take a few seconds on a big repository). Details (including the `BranchOps.ps1` terminal
form and `-Json` fields) are in
[windows/README.md](windows/README.md#remote-branch-operations-push-create-remote-merge-remote)
and [windows/README.md](windows/README.md#branch-descriptions-v0030).

## Branch descriptions (v0.0030)

**Were branch descriptions in the tool before?** No. v0.0030 adds an **optional**
description for every local and remote branch, combining an automatic commit summary with
editable local notes, an optional `.github/branch-description.md` file in the branch and
GitHub PR info when available. Descriptions are informational only: they are best-effort,
never required, never block create/merge/push/build, and a metadata/PR failure only
produces a warning.

### What a description is made of

| Source | What it is |
| --- | --- |
| Commit summary | automatic: latest commit subject, author and date (ISO 8601) — always shown separately; a description never hides it |
| Local note | editable, **local-only**: `branch.<name>.description` (git-native; `git branch --edit-description` compatible) for a local branch, `m2tw-remote.<name>.description` for a remote branch; stored in the branch repository's git config; never committed or pushed; an empty note clears it |
| Description file | optional `.github/branch-description.md` committed at the branch tip (plain text/Markdown, trimmed, max 4000 characters); the tool only **reads** it; works with any remote |
| GitHub PR | for remote branches on a GitHub repository when `gh` is installed/authenticated: PR number, title, state (`OPEN`/`CLOSED`/`MERGED`), draft flag and URL. If several PRs share a head branch an **OPEN** one wins, otherwise the most recently updated; no PR lookup for local branches |
| PR-body marker | `Branch-Description: <text>` line in the PR body (or `<!-- Branch-Description: <text> -->`); case-insensitive key, first non-empty match; edited on GitHub, not by the tool |

**Precedence** (first non-empty wins; `description_source`):

- **local branch:** local note (`note`) → description file (`file`) → latest commit
  subject (`commit`);
- **remote branch:** local note (`note`) → PR-body `Branch-Description:` marker
  (`pr-marker`) → description file (`file`) → PR title (`pr-title`) → latest commit
  subject (`commit`); `''` when none exist (e.g. metadata unavailable and no note).

`description_file` is `.github/branch-description.md` when that description file was found
on the branch (even if a higher-precedence note wins), else empty. The automatic commit
summary (`subject`, `author`, `date`) is always exposed separately.

**Nothing is published by the tool:** notes are local git config; the description file and
the PR-body marker are read-only for the tool — commit the file on the branch or edit the
PR body on GitHub with normal git/GitHub. PR lookup is a read-only `gh pr list`.

### Editing notes (local-only; nothing is pushed)

**Linux CLI** (standalone; no build, no VM; uses the branch-repository lock):

```bash
m2tw-latest-build --set-branch-description my-fix "what this branch is for"
m2tw-latest-build --set-branch-description my-fix ""            # clear the note
m2tw-latest-build --set-remote-branch-description feature-a "note about the remote branch"
m2tw-latest-build --set-remote-branch-description feature-a ""  # clear it
```

An empty `TEXT` clears the note. A local note requires the local branch to exist; a remote
note needs no remote lookup and accepts/strips an `origin/` prefix. Output is `[m2tw]
description set for local branch '<name>'` /
`description cleared for ...` (local or remote); invalid name or missing local branch exits
`2`, and a busy branch-repo lock exits `75`.

**Linux GUI 1.7:** the Branches tab shows descriptions in the local table
(`Name | Commit | Description`) and the remote list, with a details panel (description and
source, automatic commit summary, GitHub PR info) and **Edit local description...** /
**Edit remote description...** buttons. The dialog is prefilled with the current note;
leaving it empty clears it and Cancel does nothing. Notes are local-only writes — no remote
write and no remote confirmation — and the lists refresh after saving.

**Windows:** BranchOps `-Operation set-description -Name <branch> -Description "<text>"
[-Remote]` (one argument; `-Description ""` clears; `-Json` returns
`{operation:'set_description', name, remote, description, cleared}`; exit `0`/`2`/`75`) and
the library helper `Set-BranchDescriptionNote`. The manager (1.3.0) has **Edit local
description...** / **Edit remote description...** prompts and refreshes after saving.

### Reading descriptions and metadata

- **Linux:** `--branch-list` / `--branch-list --json`. **Windows:** `BranchOps.ps1
  -Operation list [-Json]` (the manager's *Refresh branches* uses it). Plain text lines show
  `name  short  description` (falling back to `(no description)` when empty).
- **JSON** keeps the existing keys and adds, for each local branch: `subject`, `author`,
  `date`, `note`, `description`, `description_source`, `description_file`; for each remote
  branch the same fields plus `pr` (`{number, title, state, is_draft, url,
  branch_description}` or `null`); top-level `pr_error` alongside `remote_error`.
  `remote_error` reports remote reachability/metadata problems; `pr_error` reports PR lookup
  problems (gh missing/failed). Both are warnings — local branches still list and notes
  still work.
- **Metadata cost:** a local-path source repository is read directly (no fetch). A network
  repository uses a temporary bare cache repo: a shallow, blobless fetch of all heads
  (`--depth=1 --filter=blob:none`, then `for-each-ref` and the description file lazily via
  `git show`), removed afterwards. On a large repository this takes a few seconds — a
  209-branch GitHub repository took about 5.5 s for the metadata fetch and roughly 17 s for
  a full Windows manager refresh including the PR list and per-branch file checks. Refresh
  is asynchronous in both GUIs.
- **Graceful failure:** if metadata cannot be fetched, remote entries keep name + commit
  (descriptions may be empty) and `remote_error`/the warning explains; notes and PR info
  still work where available. PR info needs a GitHub repository and `gh`; without them it
  is skipped (`pr_error`) and descriptions fall back to the note/file/PR title/commit
  subject. `M2TW_PR_REPO_SLUG` (Linux) / `-PrRepoSlug` (Windows) override the GitHub slug
  for local-path remotes or tests; `-GhExe` overrides the gh executable.
- **Cost/failure never blocks anything:** descriptions are optional metadata; missing
  descriptions, missing `gh` or a failed metadata fetch never stop branch creation,
  merging, pushing or building.

## Headless game-load tests (v0.0022 — opt-in, disabled by default)

The tool can smoke-test that an installed build actually loads. These tests launch the game
non-interactively (Linux: through Proton on a **private Xvfb display**, never the desktop),
wait for the engine's own `system.log.txt` to show the requested screen, close the game and
report PASS/FAIL. Nothing runs unless one of the manual options below is passed or the opt-in
after-build setting is enabled; a failing automatic test only prints a warning — the
build/publish result is unaffected.

The **M2TW Build Manager -> Headless Tests** tab edits the automatic after-build settings:
whether tests run at all (`M2TW_HEADLESS_TESTS`, default **off**), which games
(`M2TW_HEADLESS_TEST_GAMES`: REX/M2EX), which tests
(`M2TW_HEADLESS_TEST_CASES`: main menu / campaign / battle), and the optional campaign/battle/
mod/timeout/output/display values. The Auto Builder runs them after a successful build that
installed the build into a game folder (`M2TW_INSTALL_AFTER_BUILD=1` or a per-branch install
folder); with no install target it warns and skips them. The same nine keys live in
[launcher/m2tw-latest-build.env](launcher/m2tw-latest-build.env).

```bash
# Linux host: Steam must already be running; Proton and Xvfb are required
m2tw-latest-build --test-menu         # REX + M2EX main menu
m2tw-latest-build --test-campaign     # imperial_campaign loads
m2tw-latest-build --test-battle       # shipped custom battle loads
m2tw-latest-build --test-all          # menu, campaign, battle

# modifiers (all optional)
#   --test-game rex|m2ex|both         default: both (an unavailable game is skipped)
#   --test-rex-dir DIR  --test-m2ex-dir DIR
#   --test-mod mods/R2                REX: -mod:...   M2EX: --features.mod=...
#   --test-campaign-name NAME         default: imperial_campaign
#   --test-battle-name NAME           defaults: REX custom/Battle_of_Asculum, M2EX custom/agincourt
#   --test-timeout SECONDS            per case; defaults 90/150/150
#   --test-out DIR                    default: ~/.local/state/m2tw-latest-build/game-tests/<UTC>
#   --test-display :N                 reuse an existing X display instead of a private Xvfb
#   --test-json                       one JSON report on stdout
```

```bat
:: Windows (no VM): Steam must already be running; the game window opens and is auto-closed
M2TW-Build-Manager.cmd -TestAll
M2TW-Build-Manager.cmd -TestCampaign -TestGame rex
M2TW-Build-Manager.cmd -TestBattle -TestM2exDir "D:\Games\Medieval II Total War"
:: switches: -TestMenu -TestCampaign -TestBattle -TestAll
:: modifiers: -TestGame rex|m2ex|both, -TestRexDir, -TestM2exDir, -TestMod,
::            -TestCampaignName, -TestBattleName, -TestTimeoutSec, -TestOutDir, -TestJson
```

Linux runs each engine in its own Proton prefix: REX in the existing
`~/Documents/Proton/env/main` (proton-autogen) prefix, M2EX in its own
`~/Documents/Proton/env/m2ex` prefix (Proton creates it on the first M2EX test run, because
M2TW's Steam state is separate from Rome's). `M2TW_PROTON_DATA_PATH` overrides both;
`M2TW_REX_PROTON_DATA_PATH` / `M2TW_M2EX_PROTON_DATA_PATH` win over it.
The default test mod folder is **`data`**: REX loads the install's own `data/` folder as a
mod (`-mod:data`) and M2EX uses `--features.mod=data`, so an unmodded/base-data build can be
tested exactly as installed. The M2TW Build Manager's Headless Tests tab and the launcher
setting (`M2TW_HEADLESS_TEST_MOD`) both default to `data`; set a real mod (for example
`mods/R2`) to test a modded install, or empty to start M2EX unmodded.

Live check 2026-12-01 (Steam running): REX and M2EX each passed main menu, campaign and
battle in 6–12 s per case, with no leftover game processes. REX was verified with the
default `-mod:data` (unmodded base data) and with `--test-mod mods/R2`; M2EX both
unmodded and with `--test-mod data`.

What is checked (engine log markers): campaign `phase DataBuild -> CampaignStart`; battle
`Conflict Phase`; menu `phase ProcessInit -> DataBuild` + `FrameStats` with a 10 s alive
settle. The game's normal `system.log.txt` is archived to the run folder before/after each
case; per-case logs and `summary.json` stay under `~/.local/state/m2tw-latest-build/game-tests/`
(Linux) or `%LOCALAPPDATA%\M2TW-Build-Manager\game-tests\` (Windows). Exit codes: `0` all
requested cases passed/skipped, `1` at least one failed, `2` setup problem (no game folder,
Steam/Proton/Xvfb missing, the game is already running, bad arguments). The option list and
advanced test hooks are documented in [launcher/m2tw-latest-build.env](launcher/m2tw-latest-build.env)
and [windows/README.md](windows/README.md#headless-game-load-tests-opt-in).

---

## Safety and privacy

- Source imports are local only: no private-repo access, no account data, no network
  fetch for the game source.
- Local branches (v0.0027; Windows manager v0.0028) live in the branch repository on this
  machine, and local create/merge never push, open a pull request or write to `origin`. A
  conflicting auto-merge is rolled back completely, leaving the target branch unchanged; a
  failed one-step create removes the new branch. Since v0.0029 the only remote writes are
  the explicit, confirmed, fast-forward-only `--push-branch`, `--create-branch ... --push`
  and `--merge-remote` operations (and the same actions in both GUIs): never force-pushed,
  only the named branch, only the configured remote URL, and a failed merge/push leaves the
  remote unchanged and restores/removes the local target.
- Branch descriptions (v0.0030) are informational: notes live only in the branch
  repository's local git config (never committed or pushed, no remote confirmation needed);
  `.github/branch-description.md` and the PR-body marker are read-only for the tool
  (users/AI commit/edit them); PR lookup is a read-only `gh pr list` (optional, GitHub
  only); remote metadata uses a temporary shallow cache that is removed afterwards.
  Metadata/PR failures only warn (`remote_error`/`pr_error`) and never change branches or
  block actions.
- Stage 2 fetched one **public** upstream tool package (PowerShell/Win32-OpenSSH) as a bootstrap
  fallback; URL, tag, SHA-256, and size are recorded in
  [bootstrap/OpenSSH-Win64.provenance.txt](bootstrap/OpenSSH-Win64.provenance.txt). The private
  repository was never contacted.
- SSH is key-only; the VM holds only the public key. Keys and local logs stay on the host under
  private permissions; nothing sensitive is bundled, published, or committed.
- Run `share_audit` on any path before sharing it; Stage 1/2 audits are clean, and the
  **v0.0014, v0.0015 and v0.0016 share kits were audited clean** (0 findings: no usernames,
  home-directory paths, e-mail addresses, credentials, keys or logs; the only external names
  in the kits are the public upstream repository references the tool needs). The v0.0016 kit
  build also refuses to ship a runtime file that still contains a build-host filesystem path.
- The tracked `pipeline/config.env` uses portable `$HOME`/`XDG_DATA_HOME` defaults. Put
  machine-specific overrides in `pipeline/config.local.env` (untracked); explicit exported
  environment variables still win. Share kits use the same portable defaults and need no path
  editing after unpacking.

---

## License and distribution

This build tool is free fan content for Rome: Total War and Medieval II: Total War modding,
licensed under the [Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International
license (CC BY-NC-SA 4.0)](https://creativecommons.org/licenses/by-nc-sa/4.0/) plus a
source-availability requirement — see [LICENSE.md](LICENSE.md) for the full terms:

- **Same license:** anyone who uses or includes the tool in their own work must keep these same
  license terms — no re-licensing under more permissive, proprietary or closed-source terms.
- **Open source:** software that includes the tool must make its complete source code available
  under these same terms, at no charge.
- **No price:** nobody may sell the tool, charge money for it, charge for access to it (paywalls,
  paid memberships, ad-gated downloads) or otherwise attach a price to it. Optional donations are
  fine as long as the tool itself stays free.
- **Keep the notice** and mark modified versions. No personal data may be added when the tool is
  passed on.

Game source, game data and game assets are not part of the tool and remain the property of their
rightsholders; this project is unofficial and not affiliated with Creative Assembly / SEGA. The
share kits contain only the tool: no source, builds, VM images, SSH keys, logs or personal data
— which is why they are safe to hand to other people.

---

## Docs

- **New to the tool?** Start with [TLDR.md](TLDR.md) (30 seconds) then
  [START-HERE.md](START-HERE.md) (one page, package-aware reading order). In the Linux share
  kit, double-click the portable
  ["M2TW Auto Builder Setup and Start - Shortcut.desktop"](M2TW%20Auto%20Builder%20Setup%20and%20Start%20-%20Shortcut.desktop)
  for a one-click setup (`SETUP-AND-START.sh` does the same if run directly).
- **Windows build VM:** [launcher/VM-SETUP.md](launcher/VM-SETUP.md) - requirements (including
  disk space), installing VirtualBox, the assisted/guided Windows VM setup, provisioning and
  verification. The helper is [launcher/m2tw-vm-setup.sh](launcher/m2tw-vm-setup.sh);
  `m2tw-latest-build --vm-check` / `--vm-setup` wrap it.
- **M2TW Build Manager GUI:** [gui/README.md](gui/README.md) - **9 tabs** (Build, Branches,
  Storage, Games, Headless Tests, Dependencies, About, GitHub, Modding (beta)): local branch create +
  auto-merge (**Branches** tab, v0.0027; optional merge sources on create, GUI 1.5),
  confirmed remote writes (push local branch, create remote branch, merge remote
  branches; GUI 1.6) and branch descriptions with PR info and edit-note buttons (GUI 1.7),
  branches, build config/target, per-branch retention, **per-branch install folders**,
  game-dir detection, dependencies, in-window GitHub sign-in.
- [PLAN.md](PLAN.md) - updated implementation plan (dual-game facts, completed Stage 2, stages
  3-5, schemas, risks, acceptance criteria).
- [state/stage2.json](state/stage2.json) - Stage 2 completion record and guest inventory.
- [state/stage3.json](state/stage3.json) - Stage 3 prerequisites, scripts, seed, build results,
  and the VM backup summary.
- [state/vm-backups.json](state/vm-backups.json) - full spare clone details, snapshots, and restore
  notes.
- Guest scripts: [apply-bundle.ps1](pipeline/guest/apply-bundle.ps1),
  [build.ps1](pipeline/guest/build.ps1), [check-syntax.ps1](pipeline/guest/check-syntax.ps1).
- Fresh-Windows provisioner: [provision-and-build.ps1](pipeline/guest/provision-and-build.ps1),
  [INSTALL-AND-BUILD.cmd](pipeline/guest/INSTALL-AND-BUILD.cmd),
  [PROVISION-BUILD.md](pipeline/PROVISION-BUILD.md),
  [rex-provision-build.sh](pipeline/rex-provision-build.sh) - includes the optional Visual
  Studio 2026 profile choice (`-VsProfile minimal|readme`), consent-based modification of an
  existing Visual Studio install (`-ModifyExistingVs`) and optional GitHub Desktop install
  (`-InstallOptionalTools github_desktop`).
- Stage 4: [rex-build.sh](pipeline/rex-build.sh), [rex-status.sh](pipeline/rex-status.sh),
  [state/stage4.json](state/stage4.json).
- Stage 5: [rex-menu.sh](pipeline/rex-menu.sh), [rex-cleanup.sh](pipeline/rex-cleanup.sh),
  [pipeline/tests/linux-only.sh](pipeline/tests/linux-only.sh),
  [pipeline/RUNBOOK.md](pipeline/RUNBOOK.md),
  [state/stage5.json](state/stage5.json).
- [build-guide/BUILD-GUIDE.md](build-guide/BUILD-GUIDE.md) - manual Windows VM build recipe
  (dual-game aware), with [build-rex-m2ex.cmd](build-guide/build-rex-m2ex.cmd) beside it.
- M2TW Build Manager GUI: [gui/README.md](gui/README.md) - PyQt5 GUI (1.7) with 8 tabs
  (including **Branches** for local branch create + auto-merge with optional merge sources
  on create, confirmed remote writes: push a local branch, create a remote branch, merge
  remote branches, and branch descriptions with PR info and edit-note buttons) for
  branches, build config, target, per-branch retention, game-directory
  detection/managed-copy installation, and missing-dependency install with disk-space
  estimates.
- Local branches (v0.0027; one-step create+merge and Windows manager in v0.0028), remote
  writes (v0.0029) and branch descriptions (v0.0030):
  [Local branches: create and auto-merge](#local-branches-create-and-auto-merge-v0027),
  [Remote branch operations](#remote-branch-operations-v0029) and
  [Branch descriptions](#branch-descriptions-v0030) - Linux CLI and Branches tab; offline
  suites [launcher/tests/branch-tests.sh](launcher/tests/branch-tests.sh) and
  [windows/tests/branch-tests.ps1](windows/tests/branch-tests.ps1).
- Windows-only manager (no VM, no SSH): [windows/README.md](windows/README.md) - WinForms GUI
  (version 1.3.0) that drives [provision-and-build.ps1](pipeline/guest/provision-and-build.ps1);
  defaults to fetching the newest `2022` branch commit before every build (managed clone; local
  clones are never auto-updated), asks for a Visual Studio 2026 profile (minimal build-only
  recommended vs repository-README parity) and offers the optional GitHub Desktop install.
  v0.0028 adds the **Branches** tab: local branch create (with optional auto-merge sources),
  merge into an existing local branch and local branches buildable from a tool-managed branch
  repository (`BranchRepoPath`, default `F:\m2tw-branches`); v0.0029 adds confirmed
  fast-forward-only remote writes (create remote branch, push selected local branch, merge
  remote branches into a remote branch) through the same tab and terminal helper
  [windows/lib/BranchOps.ps1](windows/lib/BranchOps.ps1) (`push`/`merge-remote`/`create -Push`);
  v0.0030 adds optional branch descriptions (automatic commit summaries, local notes, optional
  `.github/branch-description.md`, GitHub PR info + `Branch-Description:` marker; BranchOps
  `list -Json` / `set-description`) shown in the Branches lists with a details panel and
  edit-note buttons.
- Dependency manager: [launcher/m2tw-deps.sh](launcher/m2tw-deps.sh) - missing tools plus
  download/installed size estimates; used by the launcher and the GUI.
- Game install engine: [pipeline/rex-install-build.sh](pipeline/rex-install-build.sh) - read-only
  Steam/game detection; writes only to managed copies or an explicitly chosen game directory
  (a Steam library is always refused); refuses a target with insufficient free space.
- Full-stack smoke test: [pipeline/tests/full-stack-smoke.sh](pipeline/tests/full-stack-smoke.sh)
  - installed-shortcut/symlink launch, space-plan guards, and every light suite in one run.
- Headless game-load smoke tests (opt-in, v0.0021): Linux
  [launcher/m2tw-game-load-test](launcher/m2tw-game-load-test) via
  `m2tw-latest-build --test-menu|--test-campaign|--test-battle|--test-all`; Windows
  [windows/lib/GameLoadTests.ps1](windows/lib/GameLoadTests.ps1) via
  `windows\M2TW-Build-Manager.cmd -TestAll` (section in
  [windows/README.md](windows/README.md#headless-game-load-tests-opt-in)); fake-fixture suites
  [launcher/tests/game-load-tests.sh](launcher/tests/game-load-tests.sh) and
  [windows/tests/game-load-tests.ps1](windows/tests/game-load-tests.ps1).
- [docs/windows-auto-build-guide-es.md](docs/windows-auto-build-guide-es.md) - Spanish handout for
  building on a standalone Windows machine (no Linux/VM needed); covers the graphical manager
  with the default branch-2022 auto-fetch, the Visual Studio 2026 profile choice, the optional
  GitHub Desktop and the command-line fallback.
- [docs/engine-modding-tutorials/](docs/engine-modding-tutorials/README.md) - source-grounded
  tutorials for modifying the REX/M2EX engine: native events and hooks, conditions, actions,
  campaign-script and plugin outputs, debugging, porting, testing, and packaging.
- [docs/modding-cli.md](docs/modding-cli.md) - headless `m2tw-modding` CLI for terminals and
  AI agents: JSON-default curated hook/action catalogs, mandatory validation, one-shot
  `apply` generation/deployment with conditional headless smokes, native-hook branch
  insertion, advanced condition/EDB/script-command/Squirrel additions, trigger data blocks,
  generic safe data editing, and mod deployment.
- [AGENTS.md](AGENTS.md) - compact agent workflow for routine engine modding without reading
  the engine source.
- One-click launcher, desktop entry and icon: [launcher/](launcher/); the `.desktop` files are
  `@HOME@` templates rendered by [launcher/install.sh](launcher/install.sh), which also installs
  the "M2TW Build Manager" GUI shortcut. The build tool itself is versioned in its own local git
  repository - see [VERSIONING.md](VERSIONING.md) for the commit and tag policy (`v0.0001`, `v0.0002`, ...),
  live paths and restore steps.
- Source tree's own `README.md`, `.github/workflows/build.yml`, `build.py` - authoritative
  upstream build/packaging behaviour.

## Update check

The Build Manager can check GitHub for a newer build-tool release:

- **About tab → “Check for updates”** (also checked once when the tab is first
  opened); the result links to the release page, and the **About** tab section
  turns soft red when a newer release is available.
- **CLI:** `m2tw-build-manager --check-updates` prints the result and exits
  (exit 0 when the check succeeded, even if an update is available).
- `m2tw-build-manager --version` prints the GUI and tool versions.

The check compares the local `VERSION` file with the latest release tag in
`unlimited-fun-ship-it/m2tw-build-tool` on GitHub. It uses the Python standard
library only (`urllib`), makes no background/automatic network requests apart
from the About-tab check, and needs no GitHub sign-in for the public repo.
