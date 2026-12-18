# Versioning the REX/M2EX build tool

This directory is the build tool's **own local-only git repository**. It exists
so that every version of the build tool can be inspected, compared, or restored.

- The public repository is
  <https://github.com/unlimited-fun-ship-it/m2tw-build-tool>. Pushing happens only
  when the user explicitly asks; GitHub releases and annotated tags are separate
  and are not created until requested.
- The **m2tw game source** and the **built REX/M2EX packages are not part of this
  repository** (they are build inputs/outputs and are ignored, see below).
- The live one-click shortcuts and the live launcher point into this repository,
  so checking out a tag switches the tool version that actually runs.

Repo root: `$HOME/m2tw-build-tool`

## What the tool is (tracked)

| Path | What it is |
| --- | --- |
| `pipeline/` | Host pipeline: import, doctor, status, build, cleanup, interactive menu, VM helper, provisioner, plus `lib/` and `tests/` |
| `pipeline/guest/` | Windows guest side: bundle apply, build, SSH bootstrap/hardening, fresh-Windows provisioner, outbox prune |
| `pipeline/RUNBOOK.md`, `pipeline/PROVISION-BUILD.md` | Operations runbook and Windows provision/build reference |
| `pipeline/config.env` | Host-side pipeline configuration (non-sensitive; SSH keys only) |
| `pipeline/rex-menu.sh` | Optional "REX/M2EX Pipeline" menu/desktop launcher |
| `launcher/m2tw-latest-build` | The one-click wrapper: fetch the newest `2022` commit from the private repo, then build REX + M2EX |
| `launcher/m2tw-latest-build.env` | Default settings template for the launcher (the live per-user copy is `~/.config/m2tw-latest-build.env`, not tracked) |
| `launcher/m2tw-autobuild.desktop` | Desktop shortcut "M2TW Auto-Build (2022)" |
| `launcher/m2tw-autobuild.svg` | Shortcut/menu icon |
| `launcher/install.sh` | (Re)installs the live shortcuts/icon/config from this repo, rendering the `.desktop` templates for the current `$HOME` |
| `launcher/m2tw-deps.sh` | Linux dependency checker/installer: missing host tools, apt download + installed size estimates, sudo/pkexec install, `--json` for the GUI |
| `launcher/m2tw-autobuild.desktop`, `launcher/m2tw-build-manager.desktop` | Desktop-entry **templates** (`@HOME@` placeholders rendered by `install.sh`) for the Auto-Build shortcut and the Build Manager GUI |
| `launcher/tests/run-tests.sh` | Light launcher test suite (shortcut rendering, dependency JSON, multi-branch launcher behaviour) |
| `gui/` | PyQt5 M2TW Build Manager: branches, build config, target, per-branch retention, game-dir detection/installation, dependency tab |
| `windows/` | Windows-only, no-VM WinForms build manager, libraries, validation tests and README |
| `pipeline/rex-install-build.sh` | Read-only Steam/game-dir detection and safe managed-copy installation of published REX/M2EX packages |
| `README.md`, `PLAN.md` | Pipeline overview and implementation plan |
| `LICENSE.md` | License and distribution terms (CC BY-NC-SA 4.0 + source availability: share-alike, open source, no charge; privacy-clean) |
| `build-guide/BUILD-GUIDE.md`, `build-guide/build-rex-m2ex.cmd` | Manual Windows VM build reference and its helper script |
| `docs/windows-auto-build-guide-es.md` | Spanish handout for building on a standalone Windows machine |
| `VERSIONING.md` | This file |

## What is NOT in the repository (ignored)

Runtime data, build inputs/outputs and VM artifacts are excluded via
[.gitignore](.gitignore), including:

- `src/`, `clones/`, `incoming/` - game source, source mirrors, imported archives
- `bundles/`, `dist/` - generated source bundles and tools-only share kits
- `logs/`, `state/`, `bootstrap/` - run logs, run state, VM bootstrap ISO workspace
- VM/ISO artifacts (`*.iso`, `*.vdi`, `*.vmdk`, `*.ova`, `*.vbox`, ...)
- built packages/archives (`*.7z`, `*.zip`, `*.tar.gz`, ...), lock files, caches

The built packages live outside the repo under
`$HOME/.local/share/m2tw-builds/`; the build VM lives under `$HOME/.local/share/m2tw-builds/vm/`.
The manual fallback kit in `$HOME/.local/share/m2tw-builds/legacy-build-kit/`
is a VM-side artifact and is not tracked; its `BUILD-GUIDE.md` /
`build-rex-m2ex.cmd` source copies live in `build-guide/` here.

Because `state/`, `logs/` etc. are untracked, links to them in `README.md` and
`PLAN.md` only resolve on this machine while that runtime data exists.

## Live integration

| Live path | How it is wired |
| --- | --- |
| `~/.local/bin/m2tw-latest-build` | symlink -> `launcher/m2tw-latest-build` |
| `~/.local/share/icons/hicolor/scalable/apps/m2tw-autobuild.svg` | symlink -> `launcher/m2tw-autobuild.svg` |
| `~/.local/bin/m2tw-build-manager` | symlink -> `gui/m2tw-build-manager` (created when the GUI wrapper exists) |
| `~/.local/bin/m2tw-modding` | symlink -> `gui/m2tw-modding` (created when the headless Modding CLI wrapper exists) |
| `~/Desktop/m2tw-autobuild.desktop` | rendered from `launcher/m2tw-autobuild.desktop` (`@HOME@` -> current home) |
| `~/.local/share/applications/m2tw-autobuild.desktop` | rendered from the same template |
| `~/Desktop/m2tw-build-manager.desktop` | rendered from `launcher/m2tw-build-manager.desktop` |
| `~/.local/share/applications/m2tw-build-manager.desktop` | rendered from the same template |
| `~/.config/m2tw-latest-build.env` | per-user settings; template tracked in `launcher/` |
| `<DSH workspace>/build-guide` | symlink -> `build-guide/` |
| `<DSH workspace>/windows - how to use the auto build program (es).txt` | symlink -> `docs/windows-auto-build-guide-es.md` |

Run `launcher/install.sh` after changing anything under `launcher/` (it refreshes
the live symlinks and desktop entries); `launcher/install.sh --check` reports
drift without changing anything.

## Commit and tag policy

- Every change to the tool is committed, **one commit per change**, with a clear
  one-line message.
- Releases are tagged only when the user asks for one; pushing to `main` is not itself
  a release or tag.
- Version numbers are expressed as `v0.NNNN`, the integer version divided by 10000
  (so the former `v5` is now `v0.0005` and the next versions continue `v0.0006`,
  `v0.0007`, ...). Working versions may add a fourth, zero-padded component
  `v0.NNNN.PPPP` (for example `v0.0030.0001`) until a release tag is chosen; the update
  checker compares the first three numeric groups, so the third group acts as the patch.
- `v0.0001` is the initial import of the working tool (2026-11-03). The last known-good
  build of that version: `Release` / target `all`, upstream commit
  `cb3481129e14`, run `20261103T081617Z-b86a78` (built 2026-11-03, both packages
  verified).
- `v0.0002` (2026-11-08): portable desktop shortcuts (`.desktop` templates rendered for the
  current `$HOME`), Linux dependency manager with size estimates, multi-branch builds,
  retention settings and optional post-build installation.
- `v0.0003` (2026-11-08): per-branch retention engine, read-only Steam/game detection with only
  safe managed-copy installation, and the PyQt5 M2TW Build Manager GUI.
- `v0.0004` (2026-11-08): Windows-only no-VM build manager, plus additive
  `-PrerequisitesOnly`/`-PreflightReportPath` switches in the fresh-Windows provisioner.
- `v0.0005` (2026-11-08): installed-shortcut launcher fix (the GUI wrapper resolves symlinks to the
  real repo path); disk-space budgeting: launcher `--space-plan` + build preflight refusal,
  GUI space panels/confirmation guards, installer target-space guard,
  Windows manager predicted-space planner; full-stack smoke test.
- `v0.0006` (2026-11-08): fixed unreliable child-process exit codes in the Windows manager on
  Windows PowerShell 5.1 (`Start-Process` without `-Wait` reported 0, which could hide failed
  builds); deterministic prerequisite-summary test; the Windows-only tool was then executed and
  validated on a real Windows 11 VM (manager self-test 9/9, 184-check validation suite).
- `v0.0007` (2026-11-08): documentation-only: new `TLDR.md` (30-second quick start) and
  `START-HERE.md` (one-page package-aware reading order), shipped in the repository root and
  in both share kits.
- `v0.0008` (2026-11-08): one-click Linux setup: `SETUP-AND-START.sh` at the share-kit root (and
  repository root) installs the shortcuts/settings, checks missing requirements and offers to
  install them with download/installed sizes, then offers to start the Build Manager.
- `v0.0009` (2026-11-08): SETUP-AND-START.sh now creates/repairs a
  `M2TW Auto Builder Setup and Start - Shortcut.desktop` in the package folder with the current
  absolute path and the per-file trusted-launcher metadata, for file managers configured to
  display (rather than run) executable text files. No file-manager preference is changed.
- `v0.0010` (2026-11-08): the `M2TW Auto Builder Setup and Start - Shortcut.desktop` launcher is
  now **portable** and ships inside the Linux package: it resolves the folder it was launched
  from (`GIO_LAUNCHED_DESKTOP_FILE`), so it works wherever the package is unzipped and after the
  folder is moved; SETUP-AND-START.sh writes the same portable form when it creates the shortcut.
- `v0.0011` (2026-11-08): fixed the one-click setup closing its terminal too early after answering
  "open the Build Manager now?", which could take the newly-starting GUI window down with it. The
  setup now detaches the GUI with `nohup setsid`, waits for the real GUI process (up to ~10 s) plus
  a short settle, captures the GUI output in `~/.local/state/m2tw-build-manager/launch.log`, and
  reports a launch failure instead of closing silently.
- `v0.0012` (2026-11-09): Windows-only manager — the default source is now the **git branch
  `2022`** and every Build fetches the newest commit of it first (managed clone; "Local clone…"
  mode is never auto-updated, and zip/folder modes are unchanged). Adds the optional Visual
  Studio 2026 profiles: the first-use question defaults to **minimal build-only**; the
  **repository-README parity** option installs the Insiders channel plus the full workload list
  asked for by the m2tw repository README (including the Preview MSVC/ATL/MFC components), and an
  existing Visual Studio install is only switched/modified with consent (ask every time, with a
  "stop asking" checkbox; an explicit "Apply profile" action is always available). Adds
  **GitHub Desktop** as an optional, user-initiated install (never required for a build), and
  extends the Windows validation suite plus the Windows/provisioner docs. The Windows-only
  manager was not re-executed on a real Windows machine in this change; the new behaviour is
  validated by the cross-platform suite on Linux PowerShell 7 and parser checks only.
- `v0.0013` (2026-11-12): aligns the tool with the upstream `docs/HOW_COMPILE.md` build guide
  (branch `2022`, commit `52ef1850`):
  - **Five configurations end to end**: `Fast`, `Debug`, `Release`, `Bench`, `Retail` in the
    guest engine (`build.ps1`, `provision-and-build.ps1`), host pipeline (`rex-build.sh`), GUI,
    Windows manager and launcher. `Fast`/`Bench` are development configurations that upstream
    `build.py` cannot select, so they are packaged by the tool's native zip packager
    (`<GAME>-<Config>.zip`; the host pipeline forces `--format zip` and logs the override);
    `Debug`/`Release`/`Retail` keep the upstream `build.py` `.7z` packaging. The clang variants
    (`Debug-san`, `Bench-clang`, `Retail-clang`) are rejected with a clear message (they need
    ClangCL + clang vcpkg triplets). The Windows manager's old fake `Fast -> Release` mapping
    and its engine-invalid `-SkipVcpkg` argument are gone; the success dialog names the right
    package extension.
  - **Stale-unity auto-recovery**: a failed full-solution build is retried after deleting the
    affected generated `obj\<sln>\<project>-<Config>` unity-bundle directories (validated under
    `<repo>\obj\<sln>`, max 2 attempts per solution, whole-`obj\<sln>` fallback, log line
    `unity recovery: attempt N, removed <dirs>`). Manifest/result gained additive
    `build.seconds`, `build.solutions[]` (per-solution timings) and `build.unity_recovery[]`.
  - **Dependency repair**: vcpkg bootstrap is retried up to 3 times, 30 s apart, in both the
    fresh-Windows provisioner and the build engine; `packages.config` NuGet packages are
    restored with `nuget.exe` when available, else with
    `msbuild <sln> /t:Restore /p:RestorePackagesConfig=true` (the upstream HOW_COMPILE method),
    and `preflight.restore` records what was used. The build guarantees
    `core.autocrlf=false` (enforced in the build path so `-PreflightOnly` stays read-only), and
    the Windows managed clone is created with `core.autocrlf=false` and persists it.
  - **Docs/tests/kit**: `build-guide/BUILD-GUIDE.md` (prerequisites, command line, full
    configuration matrix, build times, build organisation, gotchas), `pipeline/RUNBOOK.md`,
    `pipeline/PROVISION-BUILD.md`, the Spanish handout, TLDR/START-HERE and the share kits were
    aligned with HOW_COMPILE; the Windows kit now also ships `build-guide/`. Suites: pipeline
    114 pass, launcher 135 pass, Windows validation 376/376 (it now also covers the engine's
    package-mode and stale-unity helpers), GUI smoke 16.
  - **Real build verification**: Windows-VM **Release/all** build of upstream `2022` commit
    `52ef1850846e35f583d3498ba4a23c5afe3463d4` through the v0.0013 host pipeline, run
    `20261111T234813Z-245544` (published 2026-11-12T00:10:54Z): `BUILD_OK`; guest build
    1149.2 s total (`romans` 505.3 s, `medieval2` 643.9 s; stable v145 toolset fallback
    `14.52.37025`; `core.autocrlf=false`; NuGet restore skipped because the packages were
    present). Packages: `REX-Release.7z` 157,605,902 B
    SHA-256 `8abf94f845bb74d6633de7fa83ffa3bde53d9a2065991e3edbb49f98fb4d306b` and
    `M2EX-Release.7z` 279,869,306 B
    SHA-256 `d7fd26b07b6baada4500b5e9a22bf61d37bba1c8881f37f4915849e28d63f4de`; SHA-256,
    7z integrity, source-data membership (REX 1109/1109, M2EX 1737/1737), app ids 4760/4700
    and the `52ef1850` commit stamp were all verified; the VM was powered off after the run.
    The stale-unity recovery did **not** fire on this run (the upstream unity reshuffle was
    picked up cleanly), so that path is covered by the deterministic tests rather than live
    evidence. The Windows manager GUI was validated statically/cross-platform (376/376) but was
    not executed on a real Windows desktop in this change; the real build used the Linux host
    pipeline.
- `v0.0014` (2026-11-16): distribution and share-readiness release.
  - **Distribution terms:** new root `LICENSE.md` — a plain-language license for free,
    non-commercial sharing (use/copy/redistribute at no charge; nobody may sell it or charge
    money or paid access for it; game rights stay with Creative Assembly/SEGA; keep the notice;
    no warranty). Matching notices/links were added to `README.md`, `START-HERE.md`, `TLDR.md`,
    the Linux GUI About tab, `windows/README.md`, the Windows manager About page and both share
    packages' `SHARE-README.md`. The share kits now ship `LICENSE.md`.
  - **Portable Linux share kit:** the launcher resolves the pipeline and its source mirrors
    from its own tool folder (the parent of `launcher/`) instead of the builder's absolute
    `$HOME` paths (`M2TW_PIPELINE_DIR` default; `M2TW_CLONES_DIR` default
    `<tool folder>/clones`); help/error text and the settings template are path-neutral.
    `pipeline/make-share-kit.sh` rewrites the two host-only `pipeline/config.env` defaults
    (`ARTIFACTS_ROOT`, `VM_DISKS_DIR`) to `$HOME/.local/share/m2tw-builds...`, drops the
    repo-only path-specific `pipeline/rex-menu.sh` from the kit, and adds a
    share-kit note to the packaged `README.md`. The GUI's last-resort artifacts fallback is
    portable as well (`$HOME/.local/share/m2tw-builds`). The Windows kit was already
    self-contained.
  - **Post-build install prompt:** the one-click launcher can ask with a desktop dialog before
    installing a finished build into the configured game folders (`M2TW_INSTALL_PROMPT=1`;
    zenity dialog, terminal fallback, install skipped when neither is available); default off.
  - **Pipeline fixes:** the build lock file descriptor is closed for `VBoxManage`/VM/doctor
    children so a long-lived `VBoxSVC` cannot keep the build lock after the launcher exits;
    native-zip (`Fast`/`Bench`) package verification compares archive paths in `/`-separated
    form.
  - **Privacy audit:** both v0.0014 share packages were scanned with `share_audit` and a
    dedicated PII scan — **0 findings** (no usernames, home-directory paths, e-mail addresses,
    credentials, SSH keys, tokens, logs, `.git`/state/source data; the only external names are
    the public `<owner>/<game-repo>` upstream references the tool needs).
  - **Verification:** launcher suite **146 pass** (including the post-build-prompt tests and the
    new `M2TW_INSTALL_PROMPT` validation), pipeline Linux-only suite **114 pass**, GUI
    self-test + smoke **16 pass**, `launcher/install.sh --check` clean, and the generated kit
    was installed into a throwaway `HOME` where its launcher resolved the kit's own pipeline
    and portable artifacts/mirror defaults and its GUI self-test passed (portability check).
    A real Windows-VM build was **not** re-run for this release: v0.0014 adds no build-engine
    output change (the pipeline fixes affect locking and post-build verification), so the last
    real build verification remains v0.0013's Release/all build of `52ef1850`. The Windows
    validation suite was not re-run because PowerShell is not installed on the current host;
    the Windows-side change is limited to the About text and the README license section.
- `v0.0015` (2026-11-17): onboarding and portability release.
  - **Tool version is explicit and visible:** new root [VERSION](VERSION) file (`v0.0015`) is the
    single source of truth and is shipped in both share kits; `pipeline/make-share-kit.sh`
    defaults its version label and `MANIFEST.json` `tool_version` from it (git-describe
    fallback), `SETUP-AND-START.sh` prints it, and the launcher resolves it from
    `<tool>/VERSION` (git-describe fallback). The M2TW Build Manager shows it in the window
    title, initial status bar, About tab (source-labelled) and the new **GitHub** tab.
  - **Launcher:** tool version in terminal title/banner/`--help` plus a new `--version`;
    a new read-only `--check-github` diagnosis (tool version, repo/branch, gh CLI + filtered
    `gh auth status` account/active account/protocol/scopes, git credential helper for
    github.com, and the `git ls-remote` access test; exit 0 only when access works, else 4;
    tokens are dropped/redacted and nothing is fetched/built/logged). GitHub failures are
    classified (missing credential vs logged-in-but-no-repo-access — including GitHub's
    "Repository not found" for private repos — vs network) and print concrete next commands
    (`gh auth status`, `gh auth login`, `gh auth switch --user`, `gh auth setup-git`,
    `gh api repos/<owner>/<game-repo>`, the exact manual `ls-remote` test) and the SSH alternative.
    When the login is missing and a terminal is attached, the launcher offers to run
    `gh auth login` once (`M2TW_GH_LOGIN=prompt|yes|no`), then wires git via
    `gh auth setup-git`, then retries the probe; it never auto-logs-in on wrong-account /
    repo-not-found cases. New `M2TW_GH_CMD` test override. A new early writable-path
    preflight (build/dry-run, before deps/space/GitHub) creates/tests
    `M2TW_STATE_DIR`/`M2TW_CLONES_DIR`/`M2TW_ARTIFACTS_ROOT` and fails fast with exit 4,
    naming the env var, current path, portable `$HOME` suggestion and settings file; read-only
    modes (`--status`, `--check-github`, `--space-plan`) need no writable paths and
    `--status` no longer writes state/log or takes the lock. `is_steam_path` no longer carries
    a machine-specific `$HOME` literal (keeps `~/.steam`, `~/.local/share/Steam`, adds
    Flatpak/Snap/`~/Steam`).
  - **Dependency manager:** `gh` is now a required host dependency. It supports `apt-get`
    (Debian/Ubuntu/Mint; existing JSON/human behaviour unchanged) and `pacman`
    (Arch/CachyOS), with per-item package-name mapping (`gh`→`github-cli`, `python3`→`python`,
    `openssh-client`→`openssh`, `libnotify-bin`→`libnotify`, `python3-pyqt5`→`python-pyqt5`,
    `pkexec`→`polkit`), pacman size estimates (`pacman -Si`, download+installed) and
    `sudo`/`pkexec pacman -S --needed --noconfirm` installs; unsupported package managers get
    a clear manual instruction instead of a traceback. New `M2TW_PKG_MANAGER`/`M2TW_PACMAN`
    overrides for tests.
  - **Build Manager (GUI):** new 6th **GitHub** tab — repo URL/branch/version, gh presence and
    sign-in status (active account, protocol, scopes; no token handling), git credential-helper
    wiring with a "Set up git credential helper" action, an explicit "Check repository access"
    button (`GIT_TERMINAL_PROMPT=0 git ls-remote`, friendly auth/access/network hints and
    copyable commands), a non-blocking "Sign in with GitHub (terminal)" action (8-terminal
    detection, copyable fallback), and "Copy manual steps" including the SSH alternative. The
    pure helpers live in `gui/m2tw_build_manager/github.py`; construction is inert (no
    subprocess/network); `--version` prints GUI + tool version.
  - **Portable pipeline defaults (share-kit fix):** `ARTIFACTS_ROOT` fallbacks in
    `rex-build.sh`/`rex-status.sh`/`rex-cleanup.sh`/`rex-install-build.sh` now default to
    `$HOME/.local/share/m2tw-builds`; `rex-install-build.sh` game-dir detection defaults to
    `$HOME/Games` (`REX_GAME_SEARCH_ROOTS` in `config.env` supplies the build host's extra
    roots, and the share-kit sanitizer rewrites it to the portable default; `--roots` /
    `M2TW_GAME_SEARCH_ROOTS` still win); the hardcoded `$HOME/SteamLibrary` protection
    literal is replaced by Steam-library detection + the new documented
    `REX_INSTALL_PROTECTED_DIRS` (colon-separated, default empty); `rex-doctor.sh` uses the
    configured `BOOTSTRAP_ISO` instead of a literal. `make-share-kit.sh` reads/packs `VERSION`,
    excludes the builder-side packaging script, rewrites the new host-only config default, and
    now aborts if any staged runtime file (launcher/pipeline/gui, excluding tests/docs) still
    contains `$HOME`.
  - **Docs:** START-HERE/TLDR/README/RUNBOOK document the one-time GitHub sign-in (gh install
    incl. Arch `github-cli`, `gh auth login`, `--check-github`, SSH alternative, wrong-account
    pitfalls), where the version is shown, and the writable-path fail-fast; the generated
    Linux/Windows `SHARE-README.md` gained a "GitHub sign-in (one-time)" section and version
    visibility.
  - **Privacy audit:** the v0.0015 share kits and the changed tool tree were scanned with
    `share_audit` + a PII/token scan — **0 findings** (no usernames, home paths, e-mail
    addresses, credentials or real tokens; test fixtures only use an obviously fake
    `gho_FAKE…` placeholder; the only external name is the public `<owner>/<game-repo>` upstream).
  - **Verification:** launcher suite **262 pass** (146 baseline + 116 new: version/writable
    preflight/`--check-github`/guided-login/gh+pacman deps), pipeline Linux-only suite
    **121 pass** (114 baseline + 7 portability tests), GUI smoke **22 checks pass** and module +
    wrapper `--self-test` OK, host-only full-stack smoke **31 pass / 0 fail / 1 skip**
    (skip = Windows manager validation, no PowerShell on this host), `launcher/install.sh
    --check` clean, real `m2tw-latest-build --check-github` on this host reports
    `GITHUB ACCESS OK` for `2022` (`82c5c294db53`), and the wrong/unwritable-path preflight was
    exercised (`M2TW_CLONES_DIR=/proc/...` → exit 4 with the setting named).
  - **Share kits (regenerated from v0.0015):** `m2tw-build-tool-linux-v0.0015-20261117`
    (74 files) and `m2tw-build-tool-windows-v0.0015-20261117` (21 files), each with
    `VERSION` = `v0.0015`, `MANIFEST.json` `tool_version` = `v0.0015`, and a passing
    `sha256sum -c SHA256SUMS`; the archive checksums and sizes are recorded in
    `dist/SHA256SUMS` (the staged copies under `dist/` are not tracked). The Linux kit was
    installed into a throwaway `HOME` where its launcher prints `m2tw-latest-build v0.0015`
    and its `--check-github`/GUI `--version` resolve the kit's own `VERSION`; the packaged
    `SETUP-AND-START.sh` banner shows `setup (v0.0015)`.
  - A real Windows-VM build was **not** re-run: v0.0015 changes no build-engine output (launcher
    UX, dependency manager, GUI, portability defaults, packaging and docs only), so the last
    real build verification remains v0.0013's Release/all build of `52ef1850`. The Windows
    validation suite was not re-run (no PowerShell on this host); the Windows package was
    regenerated with the shared `VERSION`/GitHub-auth docs and contains no Windows-code change
    beyond the regenerated README.
- `v0.0016` (2026-11-17): in-window GitHub sign-in — no terminal needed for users.
  - **Build Manager (GUI):** GitHub sign-in is now completely in-window; no terminal
    emulator is launched and the user never types `gh` commands. New modal **Sign in to
    GitHub…** dialog with two methods: (1) **personal access token** (always available) —
    "Create token on GitHub" opens a prefilled `repo`-scope token page, the token is entered
    in a masked field, validated in-process for the account and `<owner>/<game-repo>` read
    access, then handed to the GitHub CLI credential store with
    `gh auth login --with-token` (token on **stdin** only, never argv/env/files/logs/status),
    followed by `gh auth setup-git` when the helper is missing and a status/access refresh;
    (2) **browser device-code sign-in** (one-click) when the packager sets the new optional
    `M2TW_GITHUB_CLIENT_ID` (a public GitHub OAuth App client id with device flow enabled) —
    the dialog shows a code and opens `github.com/login/device`, polls with
    pending/slow_down/expiry/denial handling and completes automatically. gh-missing shows a
    "Go to Dependencies tab" path (apt `gh` / pacman `github-cli`), and the dialog keeps the
    token cleared, unlogged and never echoed. New `m2tw-build-manager --github-signin`
    (window on the GitHub tab with the dialog open) and `--github` (window on the tab); GUI
    program version 1.1 → 1.2.
  - **Launcher:** GUI-first authentication flow. Missing-login failures now lead with the
    GUI hint ("open M2TW Build Manager → GitHub tab", or `<gui> --github-signin`) when the
    GUI wrapper exists; the terminal `gh auth login` steps stay as the headless/CLI
    fallback (wrong-account/no-access and network failures still never offer a sign-in). New
    `M2TW_GH_LOGIN=gui` opens the Build Manager sign-in and polls the repo probe every ~2 s
    up to `M2TW_GH_GUI_TIMEOUT` (default 300 s), then continues the run; `prompt` offers the
    same on a graphical session, `yes`/`no` keep the terminal semantics, and headless
    sessions fall back to the terminal flow. `--check-github` prints the GUI hint when
    sign-in is missing; new `M2TW_GUI_CMD` test override, and the env template documents
    `M2TW_GITHUB_CLIENT_ID` (GUI-only, optional) and the new GUI knobs.
  - **Terminal users keep the full alternative:** `m2tw-latest-build --check-github`,
    `gh auth login` / `gh auth status` / `gh auth setup-git` hints in the launcher, and the
    GUI's "Copy manual steps" / command-line notes remain available — the GUI is never
    required.
  - **Docs:** README/START-HERE/TLDR/RUNBOOK describe the in-window sign-in (token scope
    `repo` + creation URL, security guarantees, optional browser flow and how a tool owner
    enables it via an OAuth App, GUI tab actions, the launcher GUI-first flow, and the
    headless/CLI fallback); the generated Linux share-kit `SHARE-README.md` leads with the
    no-terminal GUI sign-in and `SETUP-AND-START.sh` points at the GitHub tab.
  - **Token safety:** the tool never writes or logs the token (in-process validation; token
    passed to `gh` on stdin only); tests assert it never appears in argv/log/status/repr,
    use a loopback mock GitHub server for the HTTP paths and fake `gh`/`git` commands, and a
    source scan asserts no terminal-emulator launch path remains in the GUI.
  - **Privacy audit:** `share_audit` on the tree and both v0.0016 share kits reports
    **0 findings** (no real tokens, usernames, home paths or credentials; test fixtures use
    only an obviously fake `gho_FAKE…` placeholder; the only external name is the public
    `<owner>/<game-repo>` upstream).
  - **Verification:** launcher suite **312 pass** (262 baseline + 50 GUI-first sign-in
    tests), pipeline Linux-only suite **121 pass**, GUI smoke **27 checks pass** (22
    baseline + token/device sign-in flows, stdin-only store, CLI flags and the
    no-terminal source scan), module + wrapper `--self-test` OK including
    `--github`/`--github-signin`, host-only full-stack smoke **31 pass / 0 fail / 1 skip**
    (skip = Windows manager validation, no PowerShell on this host), `launcher/install.sh
    --check` clean, and launcher/GUI version surfaces show `v0.0016` (GUI program 1.2). A
    real GitHub sign-in was **not** executed: no real token was used, and the browser device
    flow needs a registered OAuth App client id; both flows are covered by the loopback mock
    server tests instead. No real Windows-VM build was re-run: v0.0016 changes no
    build-engine output, so the last real build verification remains v0.0013's Release/all
    build of `52ef1850`.
  - **Share kits (regenerated from v0.0016):** `m2tw-build-tool-linux-v0.0016-<date>` and
    `m2tw-build-tool-windows-v0.0016-<date>` with `VERSION`/`MANIFEST.json` `tool_version`
    = `v0.0016` and passing `sha256sum -c SHA256SUMS`; archive checksums/sizes are recorded
    in `dist/SHA256SUMS` (staged copies under `dist/` are untracked). The Linux kit was
    installed into a throwaway `HOME` where the launcher prints `m2tw-latest-build v0.0016`
    and the GUI prints `Tool version: v0.0016`.
- `v0.0017` (2026-11-18): onboarding for new machines + per-branch installs.
  - **VM setup wizard (new `launcher/m2tw-vm-setup.sh`, new guide `launcher/VM-SETUP.md`).**
    With the user's permission it checks whether a virtual machine is installed: read-only
    detection of VirtualBox (`VBoxManage`), VMware (`vmrun`), KVM/QEMU with libvirt
    (`virsh`) and GNOME Boxes, the CPU virtualization support (`/dev/kvm`, vmx/svm), RAM,
    vCPU and free space, and the expected build VM (`M2TW_VM_NAME` -> `pipeline/config.env`
    `VM_NAME` -> `windows11`) plus any Windows guests. Commands: `check [--json]`,
    `plan [--json]`, `guide [--json]`, `install-manager`, `create-vm [--dry-run]`, `setup`.
    It offers the recommended **VirtualBox** install through `launcher/m2tw-deps.sh` (new
    backward-compatible `--only PACKAGE` filter), offers a VirtualBox VM *shell* (VM + sparse
    80 GiB disk + SATA controller + Windows 11 ISO attachment + SSH NAT port-forward on
    127.0.0.1:2222) or a guided manual route, and lists all requirements including space:
    Windows 11 x64 ISO ~6.5 GiB **user-supplied**, 80 GiB sparse disk (~60 GiB planned),
    ~80-100 GiB free host disk (100+ recommended), 8-12 GiB VM RAM (16+ GiB host
    recommended), 4-8 vCPU, 20 GiB guest free minimum, guest toolchain ~9 GiB download /
    ~23 GiB installed, and time estimates. Safety: it never downloads Windows, never
    installs Windows and never starts/stops a VM for the wizard; every probe is read-only
    and time-limited (temp-file capture, no pipes), prompts are zenity-first with a terminal
    fallback, and a non-TTY run without `--yes` only prints a pointer (never blocks).
  - **Launcher integration:** `m2tw-latest-build --vm-check [--json]` (read-only report;
    exit 0 ready / 1 missing) and `--vm-setup` (wizard), plus a consent-based build/dry-run
    preflight controlled by `M2TW_VM_SETUP=auto|1|0` (default `auto`: asks once per run in a
    terminal; `1` always checks; `0` never). A missing VM is **warning-only** - the pipeline
    still reports the hard VM/SSH failure. `SETUP-AND-START.sh` gained a VM step
    (`--no-vm` / `M2TW_SETUP_NO_VM=1` to skip it; exit 0 = done/skipped, 1 = an attempted
    step failed) and the env template documents the new keys.
  - **Per-branch auto-install locations:** `M2TW_BRANCH_REX_DIRS` / `M2TW_BRANCH_M2EX_DIRS`
    (`branch=/absolute/game/folder` entries separated by `;`, split on the first `=`;
    malformed/relative entries warn and are ignored, never fatal). A branch with a target is
    installed after every successful build of that branch **even when
    `M2TW_INSTALL_AFTER_BUILD=0`**, and its target wins over the global `M2TW_*_GAME_DIR`; a
    branch that sets only one key installs that game and says why the other is skipped;
    copy-mode base-copy auto-detection, Steam refusal, `M2TW_INSTALL_PROMPT` (now listing the
    branch-resolved paths) and warning-only install failures are preserved; `--dry-run`
    prints the resolved targets read-only.
  - **Build Manager GUI:** the Games tab gained the **"Per-branch install folders
    (auto-install)"** table for the same keys (Branch | REX folder | M2EX folder, line edit +
    Browse per folder, row sync with the Build tab, save-time warnings for Steam/relative/
    unrepresentable entries - warning-only, save never blocked). GUI program version
    1.2 -> 1.3.
  - **Docs:** README (new "Virtual machine setup and onboarding" and "Per-branch build
    installation" sections), TLDR, START-HERE, PLAN, gui/README and the generated Linux
    share-kit `SHARE-README.md` cover both features; `launcher/m2tw-latest-build.env`
    documents every new key (`M2TW_VM_SETUP`, `M2TW_VM_NAME`, `M2TW_VM_DIR`, `M2TW_VM_ISO`,
    `M2TW_BRANCH_REX_DIRS`, `M2TW_BRANCH_M2EX_DIRS`, ...).
  - **Privacy audit:** `share_audit` on the tree and both v0.0017 share kits reports
    **0 findings** (no real tokens, usernames, home paths or credentials; new docs/tests use
    `$HOME`/placeholders only).
  - **Verification:** launcher suite **385 pass** (312 baseline + 58 per-branch-install + 15
    launcher/VM-integration checks), new VM setup suite **278 pass**, GUI smoke **31 checks
    pass** (27 baseline + 4 per-branch-folder checks), pipeline Linux-only suite **121
    pass**, host full-stack smoke **34 pass / 0 fail / 1 skip** (skip = Windows manager
    validation, no PowerShell on this host), `launcher/install.sh --check` clean, `bash -n`
    on every launcher shell script and `py_compile` clean. A single **read-only**
    `--vm-check` against the real host (approved by the user) detected VirtualBox 7.0.16 and
    the existing `windows11` VM (poweroff) and reported `VM READY`; no VM was started, no
    package was installed, and no real build or game install ran. No real Windows-VM build
    was re-run: v0.0017 changes no build-engine output, so the last real build verification
    remains v0.0013's Release/all build of `52ef1850`.
  - **Share kits (regenerated from v0.0017):** `m2tw-build-tool-linux-v0.0017-20261118` and
    `m2tw-build-tool-windows-v0.0017-20261118` with `VERSION`/`MANIFEST.json`
    `tool_version` = `v0.0017`, passing `sha256sum -c SHA256SUMS`; archive
    checksums/sizes are recorded in `dist/SHA256SUMS` (staged copies under `dist/` are
    untracked). The Linux kit was installed into a throwaway `HOME` where the launcher prints
    `m2tw-latest-build v0.0017`, the GUI prints `Tool version: v0.0017`, and the new
    `launcher/m2tw-vm-setup.sh`, `launcher/VM-SETUP.md` and GUI per-branch keys are present.
- `v0.0018` (2026-11-22): non-2022 git branch builds.
  - **`rex-build.sh --ref <name>`**: the source git ref to import (default `SOURCE_REF`/
    `2022`, git-clone sources only). It is forwarded to `rex-import-source.sh --ref` and the
    guest `apply-bundle.ps1 -Ref`, so the guest checks out and builds that ref. `--branch`
    remains only the retention/saved-build label. ZIP/directory sources keep their synthetic
    ref and reject `--ref` with a clear error. Guest `apply-bundle.ps1` still defaults to
    `-Ref 2022`, so older host tools keep working.
  - **Docs/tests**: README and RUNBOOK document `--ref` including the clone + non-2022
    example; `linux-only.sh` gained dry-run/validation/forwarding checks. Pipeline Linux-only
    suite: **125 pass / 0 fail**.
  - **Verification (real build):** `rex-build.sh --source <game-source clone>
    --ref 2026-engine-parity/0 --branch engine-parity-0 --config Release --target all`
    published run `20261122T025827Z-ca6388` (commit `2ee18b7ef`, 187.6 s): both `REX.exe`
    and `M2EX.exe` built, build stamp verified, archives verified; host log shows
    `fetching 2026-engine-parity/0 from bundle`. This is also the first end-to-end use of
    the v0.0018 path (no temporary 2022-named source clone needed).
- `v0.0019` (2026-11-22): shared-private-repository sanitization.
  - Tracked configuration is portable: `pipeline/config.env` defaults to
    `$HOME`/`XDG_DATA_HOME` locations; machine-specific values go in the untracked
    `pipeline/config.local.env`, sourced after the tracked file. Explicit environment
    variables still take precedence over both.
  - Removed build-host filesystem paths and private-repository references from tracked
    content; docs use portable placeholders. The path-specific optional
    `pipeline/m2tw-pipeline.desktop` launcher was removed (use `pipeline/rex-menu.sh`).
  - The shared private repository starts a fresh history at this version with one
    sanitized commit; earlier commits and tags remain in the local-only history archive.
  - Verification: pipeline Linux-only suite **126 pass**, GUI smoke **31 pass**,
    launcher suite **385 pass / 0 fail**.
- `v0.0020` (2026-11-22): user-selectable game source repository.
  - **Linux Build Manager:** Build tab gained an editable **Source repository** field
    (`M2TW_REPO_URL`, saved in the managed settings block; a Default button restores
    the upstream default). It is used by *Refresh from remote* and passed to the
    launcher (and therefore the build) immediately.
  - **Linux launcher:** new `--repo-url URL` option; `M2TW_REPO_URL` and the settings
    file remain supported.
  - **Windows Build Manager:** Build tab gained an editable **Repository URL** field
    bound to the existing `SourceRepoUrl` setting; *Refresh list*, the managed-clone
    source stage and the next build use it.
  - Docs (README, GUI README, Windows README, launcher env template) explain that any
    repository with the dual-game layout works.
  - Verification: GUI smoke **32 pass** (new source-repository test), launcher suite
    **387 pass / 0 fail** (new `--repo-url` checks), pipeline Linux-only suite
    **126 pass**; Windows validation checks were updated statically but cannot run on
    this Linux host (no PowerShell).
- `v0.0021` (2026-12-01): opt-in headless game-load smoke tests for both tools (off by default).
  - **Linux tool:** new `launcher/m2tw-game-load-test` runner plus
    `m2tw-latest-build --test-menu|--test-campaign|--test-battle|--test-all` (options:
    `--test-game rex|m2ex|both`, `--test-rex-dir`/`--test-m2ex-dir`, `--test-mod`,
    `--test-campaign-name`, `--test-battle-name`, `--test-timeout`, `--test-out`,
    `--test-display`, `--test-json`; exit 0/1/2). It launches REX.exe/M2EX.exe through Proton
    on a private Xvfb display (:90-:120; never :0), requires Steam to be running, waits for
    engine `system.log.txt` markers (menu: `phase ProcessInit -> DataBuild` + `FrameStats` +
    10 s alive settle; campaign: `phase DataBuild -> CampaignStart`; battle: `Conflict Phase`),
    kills only the processes it started, archives the before/after engine logs into the run
    folder and writes `summary.json`; `M2TW_TEST_*` hooks exist for the fake-fixture tests.
    `launcher/install.sh` also links `~/.local/bin/m2tw-game-load-test`.
  - **Windows tool:** new `windows/lib/GameLoadTests.ps1` runner plus
    `M2TW-Build-Manager.cmd -TestMenu|-TestCampaign|-TestBattle|-TestAll` (same
    game/mod/timeout/json/output options). The switches run after module loading and before the
    WinForms requirement, so no GUI opens; with no switch the manager is unchanged. Launch
    matrix: REX `-ne -nm -screen_res:1024,768` (+ `-mod:`, `-strat:`, `-battle: ... -ai`),
    M2EX `--video.windowed` (+ `--features.mod=`, `--misc.bypass_to_strategy=`,
    `--debug.bypass_to_battle= ... --ai.debug`); Steam must be running; only its own process
    tree is stopped.
  - Docs: README, TLDR, Windows README, launcher env template; new suites
    `launcher/tests/game-load-tests.sh` (95 checks) and
    `windows/tests/game-load-tests.ps1` (142 checks), both fake-fixture based.
  - Verification: launcher suite **387 pass/0 fail** (unchanged), Linux game-load suite
    **95 pass/0 fail**, Windows validation suite **377 pass**, Windows game-load suite
    **142 pass**; no live game launch was possible on this host (Steam not running) — the
    engine recipes and log markers follow the proven REX headless notes from the earlier
    engine validation (campaign `-strat:`, battle `-battle: ... -ai`, `phase DataBuild ->
    CampaignStart`, `Conflict Phase`).
- `v0.0022` (2026-12-01): opt-in **Headless Tests** GUI tab + after-build automatic game-load tests.
  - **Linux Build Manager:** new **Headless Tests** tab (tab order Build, Storage, Games, Headless
    Tests, Dependencies, About, GitHub) with the master switch (`M2TW_HEADLESS_TESTS`, default off),
    REX/M2EX game checkboxes, main-menu/campaign/battle test checkboxes and campaign/battle/mod/
    timeout/output/display options. Settings persist in the managed env block (nine keys matching
    the launcher defaults); validation is advisory only and the tab never runs anything;
    `gui/tests/smoke.py` now runs 35 checks (seven tabs).
  - **Linux launcher:** with `M2TW_HEADLESS_TESTS=1` the Auto Builder runs the headless tests after
    a successful build that installed the build into a game folder (global auto-install or a
    per-branch target), for the selected games/tests. A failing test only prints a warning; the
    build/publish result is unaffected. New settings:
    `M2TW_HEADLESS_TEST_GAMES|CASES|CAMPAIGN|BATTLE|MOD|TIMEOUT|OUT_ROOT|DISPLAY` plus the helper
    path override `M2TW_GAME_LOAD_TEST_SH`; `--dry-run` reports the configured tests.
  - **Game-load helper (Linux):** per-game Proton prefixes — REX keeps the proton-autogen
    `~/Documents/Proton/env/main` prefix, M2EX gets its own `~/Documents/Proton/env/m2ex` prefix
    (created on first use; its Steam API state differs from Rome's); `M2TW_PROTON_DATA_PATH`
    overrides both and the per-game variables win over it. Prefix wineserver sessions are
    terminated after each case (a wineserver that outlived its private Xvfb could hang the next
    launch) and engine processes that escaped the wrapper process group are swept by pid diff.
    The M2EX battle default is `custom/agincourt` (the battle worlds live under `battle/custom/`).
  - Tests: launcher suite **406 pass** (new after-build headless assertions), game-load helper
    suite **101 pass** (new prefix/override checks), GUI smoke **35 pass**. Windows files are
    unchanged from v0.0021 (its 377/142 checks were recorded there).
  - Live Linux validation on this host (Steam running): REX `--test-all --test-mod mods/R2` —
    menu 12.1 s, campaign 7.6 s, battle 8.1 s, all PASS; M2EX `--test-all` — menu 12.1 s,
    campaign 5.6 s, battle 8.6 s, all PASS; no leftover game/wineserver processes. Note: the REX
    campaign/battle bypass needed the R2 mod folder on the authoring machine's test install;
    `--test-mod` / the GUI "mod" field cover that.
- `v0.0023` (2026-12-01): REX headless tests load the install's own data folder as a mod by default.
  - The REX `-strat:`/`-battle:` bypass needs an explicit setup-path override; without `-mod:` the
    command-line bypass fell back to the front end on an unmodded install.  The game-load helper now
    passes `-mod:data` for REX when no mod is configured; a real mod still overrides it (for example
    `--test-mod mods/R2`).  M2EX starts unmodded by default (`--features.mod=data` also works when
    requested).  The GUI mod field placeholder/README and the launcher env template explain the
    default.
  - Verification: helper suite **102 pass** (new default `-mod:data` assertion), launcher suite
    **406 pass**, GUI smoke **35 pass**; Windows files unchanged.  Live Linux check (Steam running):
    REX with the new default passed menu 12.1 s / campaign 6.1 s / battle 6.6 s; REX with
    `--test-mod mods/R2` also all pass; M2EX passed all three unmodded and with `--test-mod data`;
    no leftover processes.
- `v0.0024` (2026-12-01): the default headless-test mod folder is `data`.
  - The REX default — and the launcher / M2TW Build Manager setting
    `M2TW_HEADLESS_TEST_MOD` — is now `data`: the tests load the install's own data folder as a
    mod (`-mod:data` for REX, `--features.mod=data` for M2EX) instead of starting unmodded.  Set
    a real mod (for example `mods/R2`) to test a modded install, or empty to start M2EX
    unmodded.  GUI placeholder/tooltip, env template and README explain the default.
  - Verification: launcher suite **406 pass** (default `--test-mod data` passed through the
    after-build hook), helper suite **102 pass**, GUI smoke **35 pass**; Windows files
    unchanged.  Live Linux check (Steam running): M2EX with `--test-mod data` passed menu
    12.1 s / campaign 6.1 s / battle 9.1 s; REX with the data folder passed 12.1 / 6.1 / 6.6 s.
  - Repository note: this version and the v0.0021-v0.0023 history were pushed to the GitHub
    build-tool repository (`unlimited-fun-ship-it/m2tw-build-tool`) at the user's request.
- `v0.0027` (2026-12-15): local branch create + auto-merge for the Linux tool.
  - Question answered: branch creation/merging was **not** in the tool before. The existing
    capability was building branches that already existed on the source repository
    (`--branch`/`--branches`, including non-`2022` remote branches), keeping one published
    build per branch, per-branch install folders and choosing the source repository
    (`--repo-url` / `M2TW_REPO_URL`). v0.0027 adds local branch creation and auto-merge;
    the Windows-only Build Manager is unchanged.
  - **Local branch repository:** a tool-managed **bare** git repo at `M2TW_BRANCH_REPO`
    (default `$M2TW_CLONES_DIR/branch-repo`; `M2TW_CLONES_DIR` defaults to
    `<tool folder>/clones`). Local branches are `refs/heads/<name>`; remote branches are
    fetched on demand into `refs/remotes/origin/<name>`. The tool never pushes, opens a
    pull request, creates a release or writes to `origin`; creating and merging are local
    only. A local branch **wins** over a same-named remote branch when building. The new
    env key is documented in the launcher help header and the env template. An existing
    empty directory at `M2TW_BRANCH_REPO` is initialised as the bare repo by the first
    create/merge; `--branch-list` reports it absent (`branch_repo_exists=false`,
    `local=[]`). A non-empty non-bare path is refused with a hint (exit `4`), an unreadable
    path reports permission denied (exit `4`), and during a build/`--status` run a
    non-bare or unreadable `M2TW_BRANCH_REPO` is ignored with a warning (local branches are
    not used).
  - **CLI** (`launcher/m2tw-latest-build`; standalone, before the build preflights, no VM,
    no build):
    - `--branch-list [--json]` — read-only list of local branches (branch repo) and remote
      branches (`git ls-remote --heads`), sorted by name, no lock and nothing written. JSON:
      `repo_url`, `branch_repo`, `branch_repo_exists`, `local` (`name`, `commit`, `short`,
      `subject`), `remote` (`name`, `commit`), `remote_error`; `local` is `[]` when the
      branch repo does not exist. An unreadable remote prints a warning, returns an empty
      remote list and exits `0`. `--json` is accepted only with `--space-plan`,
      `--vm-check` and `--branch-list`.
    - `--create-branch NAME [--from BASE]` — create a **local** branch. Base defaults to
      `M2TW_BRANCH`; resolution: `origin/<name>` forces the remote branch, otherwise local
      if present, else remote (fetched from `M2TW_REPO_URL`, which may be a local path).
      Created with `git branch --no-track`, so there is **no upstream tracking** and a later
      `git push` cannot target a remote branch by accident. Refuses an invalid name, an
      existing local name, an existing remote name, and a name that collides with the
      local branch **hierarchy** (exit `2`; for example local `foo/bar` blocks creating
      `foo` or `foo/bar/baz` — "branch names form a hierarchy"; a failed remote lookup
      only warns and continues); an invalid base name exits `2` and a missing base
      exits `4`.
    - `--merge-into TARGET --merge SOURCE [--merge SOURCE ...]` — merge one or more branches
      into an existing **local** `TARGET` (missing or remote-only target: exit `2` with a
      `--create-branch` hint; at least one `--merge` required; a source equal to the target
      by plain name refused: exit `2`, while `origin/TARGET` is a different ref and is
      allowed — it merges the remote branch of that name into the local `TARGET`; a
      `TARGET` checked out in another worktree refused: exit `2`, `TARGET` unchanged).
      Sources resolve like the base; duplicates are merged once.
      Fast-forward merges are allowed and "Already up to date" is success. **Auto-merge
      only:** the merge runs in a temporary worktree next to the branch repository (a
      uniquely named `.m2tw-merge.*` directory) with `git merge --no-edit`; on any
      failure (conflict, missing git identity, …) the
      in-progress merge is aborted, `TARGET` is restored to its original tip, the worktree
      is removed, the command prints which source failed and that the target is unchanged,
      and it exits `4`. No conflict markers or partial merge are left behind. Mutation lock
      (`flock` on `${M2TW_BRANCH_REPO}.lock`); exit `75` when busy.
    - **Build integration:** `--branch`/`--branches` accept local branch names (local wins
      over a same-named remote). The per-branch mirror comes from the local branch repo,
      `HEAD_SHA` is the local tip (committed changes only — uncommitted edits in a worktree
      are not built), and the GitHub branch probe is skipped for local branches.
      `--status` reports "status for local branch …" with no GitHub wording, `--dry-run`
      works, `--check-github` reports the branch as local and verifies the remote
      repository is reachable, and builds and per-branch installs work.
      The launcher now passes `--ref <branch>` to `pipeline/rex-build.sh` for **every**
      branch; this also fixes non-`2022` remote branch builds (the mirror is checked out on
      the branch, and before this `rex-build.sh` imported ref `2022`). `--dry-run` prints
      the same command including `--ref <branch>`.
  - **GUI** (Linux M2TW Build Manager, GUI version `1.4`): new 8th tab **Branches**, after
    Build — tabs are now Build, Branches, Storage, Games, Headless Tests, Dependencies,
    About, GitHub. The tab shows the source repository URL, the local branch repository
    path (`M2TW_BRANCH_REPO`, editable; empty = launcher default; saved in the managed env
    block and passed to child launchers) and the note "Local only — nothing is pushed.";
    **Refresh branches** calls `--branch-list --json` and lists local (Name | Commit |
    Subject) and remote branches; **Create local branch** calls
    `--create-branch NAME --from BASE` and adds (checks) the branch in the Build tab;
    **Merge into target** calls `--merge-into TARGET --merge SRC ...` with the
    auto-merge-only explanation and a log panel, and the target stays unchanged on
    failure; it hides both `TARGET` and `origin/TARGET` from the source list (the
    terminal can still merge `origin/TARGET`). The Build tab's
    **Refresh from remote** also discovers local branches via `--branch-list --json`
    (fallback `git ls-remote --heads`) and marks them as local. Branch operations only call
    the launcher; the GUI runs no git commands for them. `gui/README.md` documents the tab.
  - **Safety:** create/merge never touch the remote (the tests verify origin refs are
    unchanged); a conflicting merge rolls the target back atomically, leaves no conflict
    markers and no leftover worktree; created/merged branches are local only and nothing is
    pushed. A `TARGET` already checked out in another worktree is refused before any fetch
    or worktree mutation (exit `2`, target unchanged), so the tool never moves a
    checked-out branch; the temporary merge worktree is added without `--force`. Because
    the branch repository is bare and merges use a temporary worktree there are no
    dirty-tree/autostash cases. A worktree can be used to edit a local branch; remove it
    (or switch it away) before merging into that branch. Windows-only manager unchanged.
  - **Files:** `launcher/m2tw-latest-build`, `launcher/m2tw-latest-build.env`, `VERSION`
    (`v0.0027`), `gui/**` (Branches tab, smoke tests, `gui/README.md`), new
    `launcher/tests/branch-tests.sh`, and the docs `README.md`, `START-HERE.md`, `TLDR.md`,
    `VERSIONING.md`.
  - **Verification:** new self-contained offline branch suite (`launcher/tests/branch-tests.sh`;
    temp dirs and local git repos only, no network/VM/real build) **683 pass** (0 fail);
    existing launcher suite **406 pass** (0 fail); GUI smoke **40 pass** (was 35; 8 tabs).
- `v0.0028` (2026-12-15): merge remote branches into a NEW branch in one step + Windows
  Build Manager branch create/merge.
  - User request answered: "allow users to merge remote branches into new branches through
    the tool" and "add this merge feature to the Windows build manager (at least for local
    branches, and also for remote branches if feasible)". v0.0027 could only create a
    branch and then merge into it as a separate step, and the Windows manager had no
    branch create/merge.
  - **Linux CLI — one-step create + merge** (`launcher/m2tw-latest-build`):
    `--create-branch NAME [--from BASE] [--merge SOURCE ...]` (repeatable `--merge`;
    sources local or `origin/NAME`, remote fetched on demand; every base and source is
    resolved BEFORE the branch is created). Creates with `git branch --no-track`, then
    auto-merges each source into the new branch using the `--merge-into` rules
    (fast-forward allowed, "already up to date" is success, merge message
    `Merge branch '<source>' into <name>`). It is **atomic**: a missing/unresolvable base
    or source exits `4` and leaves no new branch (`New local branch '<name>' was not
    created.`); any merge failure deletes the new branch again, removes the worktree and
    exits `4` (`auto-merge failed for source '<s>' into new branch '<name>' (conflict or
    merge error); the new branch was removed and NOTHING was changed` + hint `New local
    branch '<name>' was removed again; nothing was changed.`). A plain self-source is
    refused (exit `2`); a new name colliding with an existing remote branch is still
    refused (exit `2`), so `--create-branch foo --merge origin/foo` is refused while
    remote `foo` exists. No `--merge` = unchanged v0.0027 output. `--merge` remains valid
    with `--merge-into`; with neither create nor merge-into it is a usage error.
    `--help` and the env template document the one-step form.
  - **Linux GUI** (version `1.5`): the **Branches** tab **Create local branch** form has an
    optional merge-source checklist (local + remote entries); Create runs
    `--create-branch NAME --from BASE --merge SRC ...`. A failure reports that no local
    branch was created (the operation is atomic); success adds the branch to the Build tab
    as before. `gui/README.md` documents it.
  - **Windows Build Manager** (version `1.1.0`): new **Branches** tab — tab order is now
    Build, Branches, Dependencies, Storage, Games, Settings / About (6 tabs); new setting
    `BranchRepoPath` (default `F:\m2tw-branches`), a tool-managed **bare** branch
    repository (`core.autocrlf=false`, `core.longpaths=true`, `origin` = `SourceRepoUrl`);
    an existing empty folder is initialised in place, a non-empty non-bare path is
    refused. Local branches are `refs/heads/<name>`; remote branches are fetched on
    demand; nothing is pushed. The tab lists local and remote branches (refreshed through
    the Build tab's *Refresh list* / the tab's *Refresh branches*; a remote failure is
    tolerated while local branches exist), creates a local branch from a local or
    `origin/NAME` base with an optional auto-merge source checklist (one step, `git branch
    --no-track`; name/hierarchy checks case-insensitive on Windows), and merges
    local/remote sources into an existing local branch (auto-merge only; fast-forward
    allowed; conflict restores the target; a target checked out in another worktree is
    refused exit `2`; `origin/TARGET` allowed, plain self-source refused; lock file
    `${BranchRepoPath}.lock` -> exit `75` when busy, or exit `4` with `cannot open the
    local branch repository lock: <path>` on a permission/path problem). A failed one-step
    create removes the new branch and leaves no conflict markers or temporary
    `.m2tw-merge-<guid>` worktree. The
    Build tab branch list includes local branches (local wins over a same-named remote);
    selecting a local branch stages the managed clone from the branch repository (its
    `origin` is synced to it) and builds the committed tip; remote branches remain the
    default source from `SourceRepoUrl`.
  - **Windows library/terminal**: new `windows/lib/Branches.ps1` (name validation,
    hierarchy conflicts, ls-remote/for-each-ref parsing, inventory, repo init, source
    resolution, `New-LocalBranchWithMerge`, `Merge-BranchesIntoLocal`, worktree-safe lock)
    and `windows/lib/BranchOps.ps1` command-line wrapper (`-Operation list|create|merge`,
    `-Json`, exit codes 0/2/4/75; list JSON uses the same fields as the Linux
    `--branch-list --json`; create/merge output mirrors the manager log). Both are
    PowerShell 5.1/7 compatible and usable directly from a terminal.
  - **Tests**: new offline `windows/tests/branch-tests.ps1` (pwsh 5.1/7, temp dirs, local
    git repos only) **736 pass** (0 fail); `windows/tests/validate.ps1` extended
    (Branches tab, `BranchRepoPath`, branch API, 6-tab layout, README checks)
    **398/398 checks**; the manager self-test now defines **17 checks**; Linux suites:
    launcher run-tests **406 pass** (0 fail), branch-tests **961 pass** (0 fail), GUI
    smoke **41 pass** (was 40; GUI 1.5). The Windows branch helpers and BranchOps wrapper were
    exercised cross-platform on PowerShell 7 on Linux; the WinForms Branches tab is
    validated statically/self-test definition, so a real-Windows manager run remains the
    end-to-end validation step.
  - **Files**: `launcher/m2tw-latest-build`, `launcher/m2tw-latest-build.env`, `gui/**`
    (create-form merge sources, smoke tests, `gui/README.md`), `windows/lib/Branches.ps1`,
    `windows/lib/BranchOps.ps1`, `windows/M2TW-Build-Manager.ps1`,
    `windows/lib/Settings.ps1`, `windows/tests/validate.ps1`, new
    `windows/tests/branch-tests.ps1`, `windows/README.md`, `VERSION` (`v0.0028`), and the
    root docs `README.md`, `START-HERE.md`, `TLDR.md`, `VERSIONING.md`.
- `v0.0029` (2026-12-15): remote branch operations — create/push remote branches, merge
  remote branches into a remote branch, upload local branches.
  - User request answered: "allow people to create remote branches and merge remote
    branches into other remote branches and upload their local branches to a repo?" The
    tool had **never pushed** before v0.0029; it only fetched and built. v0.0029 adds
    **explicit, confirmed, fast-forward-only remote writes** in the Linux launcher/GUI and
    the Windows manager/library. The remote is the already-configured source repository
    only (`M2TW_REPO_URL` / Windows `SourceRepoUrl`; change it on the Build tab or with
    `--repo-url` / `BranchOps.ps1 -RepoUrl` to push elsewhere, e.g. a fork). Nothing
    creates tags, releases or PRs, and nothing force-pushes.
  - **Safety rules (both platforms):** pushes use `git push <url>
    refs/heads/<local>:refs/heads/<remote>` with `GIT_TERMINAL_PROMPT=0`; no `--force` /
    `--force-with-lease` ever. Only the named branch is pushed. Every remote write in a
    GUI is preceded by a **confirmation dialog** showing the remote URL and branch(es); on
    the CLI the flags are explicit. Remote writes take the branch-repository lock (busy
    -> exit `75`; a lock permission/path problem exits `4`). For a remote merge, a
    conflict, merge failure, rejected push or fetch error leaves the remote branch
    unchanged and restores the local target (or removes it if the operation had just
    created it). A failed create+push keeps the local branch and leaves the remote branch
    uncreated/unchanged; a failed push-branch changes neither side.
  - **Linux CLI** (`launcher/m2tw-latest-build`):
    - `--push-branch NAME` — upload local `NAME` to remote `NAME` (standalone; no
      build/VM). Remote missing -> created (`created remote branch '<name>' at <12>
      (pushed local branch '<name>')`); fast-forward (`pushed local branch '<name>' to
      remote: <old12> -> <new12>`); equal (`remote branch '<name>' is already up to date
      at <12>`). Missing local branch exits `2`; remote has commits not in the local
      branch (diverged / local behind) is refused (exit `4`, "remote branch has commits
      that are not in the local branch ... nothing was pushed"); push failure exits `4`
      (`pushing local branch '<name>' failed; the remote branch was not changed`); lock
      busy `75`.
    - `--merge-remote TARGET --merge SOURCE [--merge SOURCE ...]` — merge **remote**
      sources into a **remote** target (plain names are remote; optional `origin/`
      accepted and stripped). The target must exist remotely; sources are fetched and
      validated before anything is changed; the merge runs in the existing unique temp
      worktree (auto-merge only, fast-forward allowed, "already up to date" is success,
      merge message `Merge branch '<src>' into <TARGET>`). The local branch named like the
      target is handled safely: absent -> created at the remote tip and kept; behind ->
      fast-forwarded to the remote tip; ahead/diverged -> refused (exit `2`; push it first
      with `--push-branch TARGET` or move/delete it); checked out in a worktree ->
      refused (exit `2`). On conflict/merge failure: local target restored (or deleted if
      just created), exit `4`, `auto-merge failed for source '<s>' into remote branch
      '<T>' (conflict or merge error); NOTHING was pushed`. On push failure/remote moved:
      exit `4`, local target restored/deleted, `pushing remote branch '<T>' failed; the
      remote branch was not changed`. On success local target == merged tip == remote
      target and only remote `TARGET` is pushed: per-source lines, `merged N source(s)
      into remote branch '<T>' (M already up to date)`, `remote branch '<T>' updated:
      <old12> -> <new12>` (or `... is already up to date at <12>`), `local branch '<T>'
      now at <12>`, `only remote branch '<T>' was pushed (nothing else was changed).`
    - `--create-branch NAME [--from BASE] [--merge SOURCE ...] [--push]` — `--push` (only
      valid with `--create-branch`) pushes the new local branch to create the remote
      branch of the same name; the remote name must not already exist. If the push fails
      the **local branch is kept**, the remote branch is not created, and the command
      exits `4` (`local branch '<name>' was created locally, but the push failed; the
      remote branch was not changed`); success prints the create output
      (without its `local only: nothing was pushed.` line when `--push` is given) then the
      push lines. No `--push` = unchanged v0.0028 behaviour.
    - `--merge` remains valid with `--create-branch`, `--merge-into` and `--merge-remote`;
      `--help`, the env template and the exit-code docs updated. Exit codes: `0` ok, `2`
      usage/validation, `4` fetch/merge/push, `75` busy.
  - **Linux GUI** (version `1.6`): Create form checkbox **"Also push the new branch to the
    remote (create remote branch)"** (`--create-branch ... --push`, confirmed); local
    branches table selection + **"Push selected local branch to remote"**
    (`--push-branch NAME`, confirmed); new **"Merge remote branches into a remote branch"**
    group (remote target combo, remote sources checklist with the target excluded,
    **"Merge remote branches"** -> `--merge-remote TARGET --merge SRC ...`, confirmed).
    Statuses make clear when the remote was unchanged and when a local branch was kept but
    not pushed; the GUI only calls the launcher. `gui/README.md` documents it.
  - **Windows Build Manager** (version `1.2.0`): Branches tab gains the checkbox
    **"Also create the remote branch (push the new branch to the remote)"**
    (`chkPushNewBranch`), selectable local branches + **"Push selected local branch to
    remote..."** (`btnPushLocalBranch`), and the group **"Merge remote branches into a
    remote branch (push; confirmed, fast-forward only)"** with remote target/sources and
    **"Merge remote branches..."** (`btnMergeRemoteBranches`). Every write is confirmed
    (remote URL + branches); new buttons disable while a run is active; completion
    messages cover push, merge-remote and create+push (remote unchanged / local kept not
    pushed); lists refresh on success. `windows/lib/Branches.ps1` gains
    `Push-LocalBranch` / `Merge-RemoteBranches`; `windows/lib/BranchOps.ps1` gains
    `-Operation push`, `-Operation merge-remote`, `create -Push` and `-Json` fields, and
    the same no-force/atomic/local-target rules.
  - **Tests**: Linux `launcher/tests/run-tests.sh` **406 pass**; `branch-tests.sh`
    **1420 pass**; GUI smoke **43 pass** (was 41; GUI 1.6); `pipeline/tests/linux-only.sh`
    **126 pass**; Windows `windows/tests/branch-tests.ps1` **1123 pass**;
    `windows/tests/validate.ps1` **404/404 checks**; Windows self-test **17 checks**.
    Remote-write tests use local
    bare git repos as the remote (no network) and verify origin non-target refs are
    unchanged, no force push, and atomic restore/delete of the local target. The Windows
    branch helpers/BranchOps wrapper were exercised cross-platform on PowerShell 7 on
    Linux; the WinForms remote controls are validated statically/self-test, so a
    real-Windows manager run remains the end-to-end validation step.
  - **Files**: `launcher/m2tw-latest-build`, `launcher/m2tw-latest-build.env`, `gui/**`
    (remote controls, smoke tests, `gui/README.md`), `windows/lib/Branches.ps1`,
    `windows/lib/BranchOps.ps1`, `windows/M2TW-Build-Manager.ps1`,
    `windows/tests/validate.ps1`, `windows/tests/branch-tests.ps1`, `windows/README.md`,
    `VERSION` (`v0.0029`), and the root docs `README.md`, `START-HERE.md`, `TLDR.md`,
    `VERSIONING.md`.
- `v0.0030` (2026-12-15): branch descriptions — automatic summaries, editable local notes,
  optional description file, GitHub PR info.
  - User request answered: "Can we get descriptions of the branches? is that feasible?"
    v0.0030 adds an **optional**, best-effort description for every local and remote
    branch. Descriptions never block branch actions; missing metadata, missing `gh` or a
    failed PR lookup only warn. The tool **never publishes** descriptions to the remote:
    notes are local git config, and the description file / PR-body marker are read-only
    for the tool (users or an AI commit/edit them with normal git/GitHub).
  - **Model (both platforms):** an automatic **commit summary** (latest commit subject,
    author, date; always exposed separately and never hidden by a description), an
    editable **local note**, an optional **description file** `.github/branch-description.md`
    at the branch tip (plain text/Markdown, trimmed, max 4000 characters, never required;
    read via `git show`; works with any remote), **GitHub PR info** for remote branches
    (number, title, state `OPEN`/`CLOSED`/`MERGED`, draft flag, URL; OPEN wins when several
    PRs share a head branch, else the most recently updated; no PR lookup for local
    branches), and a **PR-body marker** `Branch-Description: <text>` (case-insensitive key;
    HTML-comment form accepted; first non-empty match; edited on GitHub, not by the tool).
    Precedence: local note -> description file -> commit subject (`note`, `file`,
    `commit`); remote note -> PR marker -> description file -> PR title -> commit subject
    (`note`, `pr-marker`, `file`, `pr-title`, `commit`; `''` when none). `description_file`
    is `.github/branch-description.md` when that description file was found at the branch
    tip — even when a higher-precedence note/PR marker/PR title wins — else empty.
  - **Editable notes (local-only; nothing is pushed):** `branch.<name>.description` for a
    local branch (git-native; `git branch --edit-description` compatible) and
    `m2tw-remote.<name>.description` for a remote branch in the branch repository's git
    config; an empty note clears it. Linux launcher: `--set-branch-description NAME TEXT`
    and `--set-remote-branch-description NAME TEXT` (standalone; empty TEXT clears; remote
    note accepts/strips an `origin/` prefix; no remote lookup; branch-repo lock busy ->
    exit `75`; invalid name or missing local branch -> exit `2`), printing `description
    set/cleared for local|remote branch '<name>'`. Windows: `Set-BranchDescriptionNote` and
    BranchOps `-Operation set-description -Name <branch> -Description "<text>" [-Remote]`
    (`-Description ""` clears; `-Json` returns `{operation:'set_description', name, remote,
    description, cleared}`; exit `0`/`2`/`75`). Linux GUI 1.7 and Windows manager 1.3.0
    edit buttons/prompts prefill the current note; empty clears; cancel does nothing; no
    remote confirmation is needed because it is a local config write.
  - **GitHub PR info / marker:** read-only `gh pr list` when the source repository is a
    GitHub repository and `gh` is installed/authenticated; skipped gracefully otherwise.
    The PR-body marker overrides the description file and the PR title; the PR title is
    the fallback when there is no higher-precedence source. Linux slug comes from the
    GitHub URL or `M2TW_PR_REPO_SLUG`; Windows uses `-PrRepoSlug` / `-GhExe` (default
    `gh`).
  - **Metadata:** a local-path remote is read directly (no fetch); a network remote uses a
    temporary bare cache repo with a shallow, blobless fetch of all heads (`git fetch
    --force --no-tags --prune --depth=1 --filter=blob:none origin
    '+refs/heads/*:refs/remotes/origin/*'`), metadata from `for-each-ref` and the
    description file lazily via `git show`; the cache is removed afterwards. A metadata
    failure sets `remote_error` and keeps names+hashes (local branches still list; notes
    and PR info still work). A real-repository check (209 remote branches, 130 with PR
    info) resolved descriptions as designed; the metadata fetch took about 5.5 s and a
    full Windows manager refresh about 17 s (PR list + per-branch file checks). Refresh is
    asynchronous in both GUIs; `--branch-list` writes nothing to the branch repository or
    state (temp metadata cache only).
  - **Listing:** Linux `--branch-list [--json]`, Windows `BranchOps.ps1 -Operation list
    [-Json]` (the manager's *Refresh branches* uses it). JSON keeps existing keys and adds,
    per local branch: `subject`, `author`, `date`, `note`, `description`,
    `description_source`, `description_file`; per remote branch the same plus `pr`
    (`{number, title, state, is_draft, url, branch_description}` or `null`); top-level
    `pr_error` alongside `remote_error`. Plain text shows `name  short  description`
    (multi-line collapsed; `(no description)` fallback).
  - **Linux GUI 1.7:** local table `Name | Commit | Description`, remote list with
    descriptions; a details area/tooltips with description and source, commit summary and
    GitHub PR info; **Edit local description...** / **Edit remote description...** dialogs
    prefill the note (empty clears; cancel does nothing), save through the launcher and
    refresh the lists.
  - **Windows manager 1.3.0:** local/remote lists show descriptions; a details label shows
    the full description and source, commit summary, local note and PR info; **Edit local
    description...** / **Edit remote description...** prompts run BranchOps
    `set-description` and refresh; *Refresh branches* runs BranchOps `list -Json`
    asynchronously with gh when available (the old local-branch fallback stays if the JSON
    refresh fails); the self-test now defines **18 checks** (adds description precedence).
  - **Tests:** Linux `launcher/tests/run-tests.sh` **406 pass**; `branch-tests.sh`
    **1752 pass**; GUI smoke **45 pass** (was 43; GUI 1.7);
    `pipeline/tests/linux-only.sh` **126 pass**; Windows `windows/tests/branch-tests.ps1`
    **1279 pass**; `windows/tests/validate.ps1` **410/410 checks**; Windows self-test
    **18 checks**.
    Offline tests use local bare git repos and a fake `gh` (no network); a real-repository
    smoke check verified the PR title/commit-subject fallbacks and the refresh cost. The
    Windows branch helpers/BranchOps wrapper were exercised cross-platform on PowerShell 7
    on Linux; the WinForms description controls are validated statically/self-test, so a
    real-Windows manager run remains the end-to-end validation step.
  - **Files**: `launcher/m2tw-latest-build`, `launcher/m2tw-latest-build.env`, `gui/**`
    (description display/details/edit buttons, smoke tests, `gui/README.md`),
    `windows/lib/Branches.ps1`, `windows/lib/BranchOps.ps1`,
    `windows/M2TW-Build-Manager.ps1`, `windows/tests/validate.ps1`,
    `windows/tests/branch-tests.ps1`, `windows/README.md`, `VERSION` (`v0.0030`), and the
    root docs `README.md`, `START-HERE.md`, `TLDR.md`, `VERSIONING.md`.
- v0.0002-v0.0012 do not change build outputs; the v0.0001 record above remains the last full
  REX+M2EX build verification of the early pipeline. v0.0013 was separately verified end to end
  by the real Release/all build listed above (run `20261111T234813Z-245544`).
- `v0.0030.0001` (2026-12-18; working version, not tagged or released): adds the
  prototype **Modding** tab to the Linux GUI: generated engine event/condition vocabulary,
  derived-event drafts, and per-event native-event trigger sources (script-fired,
  state-evaluated, both, or advanced generated native hook with vetted engine templates).
  Native-event code generation, branch creation and build integration remain future work.
  Linux GUI smoke tests: 45 pass.
- `v0.0030.0002` (2026-12-18; working version, not tagged or released): adds a
  full-screen toggle to the Build Manager (F11 and the bottom-bar **Full screen** button)
  and a **Show generated C++** switch to the Modding preview. The preview shows a draft
  event class/trigger registration and the selected script/state/native-hook firing paths.
  Still preview-only; no generated code is compiled yet. Linux GUI smoke tests: 45 pass.
- `v0.0030.0003` (2026-12-18; working version, not tagged or released): adds an optional
  event-counter marker to the Modding designer (0 until the event fires, then 1, using
  `event_manager.event_counter_set` in the C++ preview), removes the main window's outer
  spacing so the tab bar starts at the top-left, and enables document-mode tabs.
  Linux GUI smoke tests: 45 pass.
- `v0.0030.0004` (2026-12-18; working version, not tagged or released): the Modding tab
  is labelled **Modding (beta)**; condition rows expand in the designer instead of using
  a nested scroll area; mouse-wheel changes a dropdown only after it has focus (otherwise
  the wheel scrolls the designer); REX's port label no longer says Rome Remastered;
  checking the counter marker auto-suggests a snake_case counter name.
  Linux GUI smoke tests: 45 pass.
- `v0.0030.0005` (2026-12-18; working version, not tagged or released): trial
  edge-to-edge Modding layout (page margins removed, no builder frame, smaller group-box
  padding) and footer controls moved into the bottom status strip (settings filename,
  dirty state, fullscreen, save, reload); startup status message shortened so it does not
  collide at 1250 px. Linux GUI smoke tests: 45 pass.
- `v0.0030.0006` (2026-12-18; working version, not tagged or released): restores the
  footer controls to a separate bottom bar and gives the Modding (beta) tab 6 px of
  internal edge padding, while keeping the tab bar flush to the top-left. Linux GUI
  smoke tests: 45 pass.
- `v0.0030.0007` (2026-12-18; working version, not tagged or released): the footer bar's
  vertical margin is removed, and the QStatusBar auto-hides whenever it has no message so
  the bottom footer is only as tall as needed. The GUI smoke test now covers window layouts
  at 960×640, 1024×768, 1366×768, 1920×1080 and 2560×1440. Linux GUI smoke tests: 45 pass.
- `v0.0030.0008` (2026-12-18; working version, not tagged or released): replaces the
  single event-counter marker with a block-style **DO — when this event fires** action
  list. Supported action blocks: Set event counter and Increment event counter (counter
  name + integer value). The C++ preview emits the matching
  `event_manager.event_counter_set/inc` calls. Linux GUI smoke tests: 45 pass.
- `v0.0030.0009` (2026-12-18; working version, not tagged or released): adds script-counter
  actions, condition AND/OR match mode, focus-gated wheel handling for every nested scrollable
  (lists, text views, spin boxes, combos), and a **Generate C++ file…** button that writes a
  header-included `.generated.cpp`. Branch/hook integration and actual compilation remain
  future work. Linux GUI smoke tests: 45 pass.
- `v0.0030.0010` (2026-12-18; working version, not tagged or released): **Insert into source
  tree…** for brand-new native-hook events patches the existing trigger header/implementation,
  hook source, and generated event-export table in a chosen engine checkout. Conditions are
  compiled into a C++ guard using the engine condition parser; actions are inserted beside the
  firing call. Existing source line endings are preserved. Branch creation and compilation
  remain future work. Linux GUI smoke tests: 46 pass.
- `v0.0030.0011` (2026-12-18; working version, not tagged or released): adds a **Branch to
  modify** picker to the Modding tab, populated from the Branches-tab catalog, with local and
  remote-only branches. **Insert into branch…** now commits the generated event into the chosen
  local branch through a temporary git worktree (or the existing clean worktree); a remote-only
  choice is fetched into a local branch first. It does not push or compile. Linux GUI smoke
  tests: 47 pass.
- `v0.0030.0012` (2026-12-18; working version, not tagged or released): fixes remote-only
  branch insertion when the local branch repository does not exist yet. The tool now creates
  the bare branch repository and configures its `origin` from the source repository URL before
  fetching the selected remote branch. Linux GUI smoke tests: 47 pass.
- `v0.0030.0013` (2026-12-18; working version, not tagged or released): branch insertion now
  runs in a background `QThread` with disabled controls and a status message, so a remote fetch
  no longer freezes the window. Git commands have timeouts and disabled terminal prompts; queued
  capture callbacks are guarded against a deleted window. Linux GUI smoke tests: 47 pass.
- `v0.0030.0014` (2026-12-18; working version, not tagged or released): generated event
  condition guards now pass synthetic condition lines with the leading `and` parser token, so
  `FactionType`, `I_EventCounter`, and other conditions parse correctly instead of being shifted
  to their argument token. This fixes the engine log errors emitted from `faction.cpp` at the
  FactionTurnStart hook. Linux GUI smoke tests: 47 pass.
- `v0.0030.0015` (2026-12-18; released as GitHub release `v0.0030.0015`): adds **Both games**
  to Modding-tab branch insertion. One commit now patches both the REX and M2EX source trees
  and both generated event-export tables; selected conditions are checked against both
  vocabularies and missing ones are refused before anything is written. Linux GUI smoke tests:
  48 pass.
- `v0.0030.0016` (2026-12-18; working version, not tagged or released): the **About** tab
  label in the top tab bar turns red when the update checker finds a newer release and clears
  the highlight when up to date or when the check fails. Linux GUI smoke tests: 49 pass.
- `v0.0030.0017` (2026-12-18; working version, not tagged or released): the entire
  **About** tab section (background with a white label) turns red when a newer release is
  available, instead of only coloring the tab text; the highlight clears on up-to-date or
  failed checks. Linux GUI smoke tests: 49 pass.
- `v0.0030.0018` (2026-12-18; working version, not tagged or released): the **About** tab
  update highlight is now a lighter semi-red (`#f5c2c7`) background with dark red text
  instead of the stronger red fill. Linux GUI smoke tests: 49 pass.
- `v0.0030.0019` (2026-12-18; working version, not tagged or released): the **About** tab
  highlight is slightly deeper semi-red (`#f0b1b6`) with a near-black dark red label
  (`#300000`, contrast about 10.4:1). Linux GUI smoke tests: 49 pass.
- `v0.0030.0020` (2026-12-18; working version, not tagged or released): engine-modding
  expansion. Adds 20 reviewed native-hook templates (24 total, including global campaign
  start/reload/new-turn), shared hook metadata, global event generation, an action library
  (counters, money, traits, ancillaries, settlement handover, building-chain destruction,
  whitelisted immediate script commands), condition context warnings, action-context
  enforcement, campaign-script and Squirrel/EOP-Lua output for script/state/both/derived
  modes via an event-counter carrier, safe mod deployment with managed include/require
  blocks and backups, and the corresponding smoke tests. Linux GUI smoke tests: 53 pass.
  Compile validation: local test branch `2022_modding_expansion_test` commit `4d9f6db6`
  with all 24 hooks and action emitters built successfully for REX and M2EX
  (Retail/all, run `20261218T092113Z-f319e8`).
- `v0.0030.0021` (2026-12-18; released as GitHub release `v0.0030.0021`): publishes the
  REX/M2EX engine-modding tutorial set under
  `docs/engine-modding-tutorials/` (19 tutorials plus an index) and links it from the
  main README. Documentation-only change.
- `v0.0030.0022` (2026-12-18; working version, not tagged or released): adds the
  headless `m2tw-modding` CLI for terminals and AI agents. It exposes the curated
  hook/action catalogs, engine event/condition search, draft validation (including
  output-format checks), campaign/Squirrel/Lua rendering, native-hook branch
  insertion, and safe mod deployment without importing PyQt. Adds the
  `gui/m2tw-modding` wrapper, optional `~/.local/bin/m2tw-modding` install link,
  `docs/modding-cli.md`, `AGENTS.md`, and CLI smoke coverage. Linux GUI smoke tests:
  54 pass.
- `v0.0030.0023` (2026-12-18; released as GitHub release `v0.0030.0023`): makes the
  agent CLI workflow safe-by-default. JSON is now the default for `m2tw-modding`
  commands (`--text` opts into human output); validation always runs before
  render/insert/deploy/apply writes; adds the one-shot `apply` command that
  validates, generates, deploys (or previews without `--mod-root`), and runs a
  short headless `menu` smoke check automatically when headless testing is
  enabled for that game. Adds explicit `--check menu|campaign|battle|all` and
  `--no-check`, with check skip/error reasons reported in JSON. Linux GUI smoke
  tests: 54 pass.
- `v0.0030.0024` (2026-12-18; working version, not tagged or released): condenses
  the root `AGENTS.md` into a ~270-word token-lean quickstart for small-context
  agents, with one draft JSON example, the catalog/apply/insert workflow,
  defaults, exit codes, and limits; detailed reference remains in
  `docs/modding-cli.md`.
- `v0.0030.0025` (2026-12-18; released as GitHub release `v0.0030.0025`): extends
  agent authoring beyond events. Adds `m2tw-modding add` for conditions,
  EDB conditions, campaign-script commands, Squirrel accessors and trait/
  ancillary trigger blocks, plus `edit-data` for safe explicit mod data edits.
  New modules cover condition/EDB/command/Squirrel code generation, shared
  source-branch patching, trigger data, and transactional text/binary data
  edits (CRLF/mode preservation, backups, path/cache protections, XML checks).
  Linux GUI smoke tests: 56 pass. Compile validation: local test branch
  `modding_advanced_test` commit `141bbff1` with generated condition, EDB
  condition, script command and Squirrel binding built successfully for both
  REX and M2EX (Retail/all, run `20261218T112423Z-9f012f`).
- Keep releases/tags deliberate: do not publish a new GitHub release or tag unless the
  user asks. Pushing to `main` is separate and only when requested.

Inspect versions:

```bash
cd $HOME/m2tw-build-tool
git log --oneline --decorate
git tag -n
git show v0.0001 --stat
git diff v0.0001..v0.0002  # once a second version exists
```

Restore a version:

```bash
cd $HOME/m2tw-build-tool

# the whole tool
git checkout v0.0005     # or: git switch --detach v0.0005
launcher/install.sh      # refresh live shortcuts if launcher files changed

# a single file
git checkout v0.0005 -- pipeline/rex-build.sh
```

After restoring an older tool version for a build and making a new working
version, commit it and tag it (`v0.0006`, `v0.0007`, ...).

## Adding a change / a new version

```bash
cd $HOME/m2tw-build-tool
# ... edit the tool ...
git add -A
git commit -m "Short one-line description of the change"
launcher/install.sh --check        # if launcher/ changed

# once the new version is confirmed working:
git tag -a v0.0006 -m "v0.0006: one-line description of what works in this version"
```
