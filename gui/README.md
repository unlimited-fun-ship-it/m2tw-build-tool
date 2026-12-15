# M2TW Build Manager (Linux host GUI)

PyQt5 configuration front-end for the REX/M2EX build tool.  It edits the
launcher settings file and drives the existing command line tools; it never
builds, installs or deletes anything by itself.

- Launcher: `gui/m2tw-build-manager` (resolves its own real path, so the
  installed `~/.local/bin/m2tw-build-manager` symlink and the desktop shortcut
  work; checks `python3` + PyQt5 and offers to install missing GUI packages
  through `launcher/m2tw-deps.sh` + zenity/pkexec).
- Application: `gui/m2tw_build_manager/` (`python3 -m gui.m2tw_build_manager`).
- Settings: `~/.config/m2tw-latest-build.env` (override with `--config`).
  Only a marked *managed block* at the end of the file is written; comments,
  unknown keys and user lines are preserved byte-for-byte.
- Versions: the **tool version** comes from the repository's `VERSION` file.
  The **GUI program version** is the separate `__version__` in
  `gui/m2tw_build_manager/__init__.py` (currently `1.5`); both are shown
  distinctly.

## Version display (v0.0015)

| Surface | What it shows |
| --- | --- |
| Window title | `M2TW Build Manager <tool version> — REX/M2EX build tool (GUI 1.5)` |
| Initial status bar | the same tool version + GUI version + settings file |
| About tab | title with the tool version, a first-class `Tool version: … (from …)` row labelling the source, and the `git describe --tags` refresh as a fallback |
| GitHub tab | header with the tool version plus a `Tool version` row |
| `--version` | both versions on stdout, e.g. `python3 -m gui.m2tw_build_manager --version` or `gui/m2tw-build-manager --version` |

Resolution order for the tool version (`paths.tool_version_details`, cached and
never raising): `<repo>/VERSION` → `<repo>/MANIFEST.json` `tool_version` (share
kits) → `git -C <repo> describe --tags --always` (5 s timeout) → `unknown`.
The window constructor only performs the two file reads (`git_fallback=False`)
so startup stays inert; the `git describe` fallback is fetched by the About
tab's async "Refresh version info" button.

## Run

```bash
gui/m2tw-build-manager                      # normal desktop launch
python3 -m gui.m2tw_build_manager --help    # CLI options
# installed shortcut (a symlink) works too:
~/.local/bin/m2tw-build-manager --self-test
```

## Tabs

| Tab | What it does |
| --- | --- |
| Build | **source repository URL** (`M2TW_REPO_URL`, editable; Default resets it to the upstream default), branch checkboxes (`M2TW_BRANCHES`, "Refresh from remote" via `launcher/m2tw-latest-build --branch-list --json` with a `git ls-remote --heads` fallback — local branches are included and marked via tooltip), config Fast/Debug/Release/Bench/Retail, target REX-only/M2EX-only/Both, force, Build / Dry run / Stop, streaming log; a one-line note explains that **Fast/Bench** use the tool's native zip packager (`<GAME>-<Config>.zip`) because upstream `build.py` cannot select them; **space budget panel** from `launcher/m2tw-latest-build --space-plan --json` (host need vs free, guest estimate, auto-refresh) and a blocking "Build anyway" confirmation when the plan says the build may not fit |
| Branches | **v0.0027/v0.0028** local branch repository: read-only info (source repository URL, branch repo path, "Local only — nothing is pushed."), editable `M2TW_BRANCH_REPO` (empty = launcher default), "Refresh branches" via `launcher/m2tw-latest-build --branch-list --json` (local table Name \| Commit \| Subject + remote list), **Create local branch** (`--create-branch NAME --from BASE [--merge SOURCE ...]` — optional merge-source checklist for one-step create+merge, v0.0028) and **Merge into local branch** (`--merge-into TARGET --merge SOURCE [...]`, auto-merge only, atomic) with a streaming log — see [Branches tab](#branches-tab-v0027--local-branch-create--auto-merge) |
| Storage | copies per branch (`M2TW_RETENTION_PER_BRANCH`) and newest runs overall (`M2TW_RETENTION_RUNS`), published-build table from `${ARTIFACTS_ROOT}/index.tsv`, cleanup via `pipeline/rex-cleanup.sh --dry-run --json` -> confirm -> run |
| Games | "Detect game folders" via `pipeline/rex-install-build.sh detect --json`, per-game target + base-copy-source choosers, install-after-build toggle, "Install latest now" with dry-run preview + confirm. **v0.0017: "Per-branch install folders (auto-install)" table** (Branch \| REX folder \| M2EX folder, each a line edit + "Browse...") mapping to `M2TW_BRANCH_REX_DIRS` / `M2TW_BRANCH_M2EX_DIRS` — see [Per-branch install folders](#per-branch-install-folders-v0017). The dry-run `required_bytes`/`target_free_bytes`/`space_ok` fields are checked against the target filesystem before the real install (explicit "Install anyway" when it may not fit). Steam entries are shown read-only and refused as install targets |
| Headless Tests | **v0.0022** opt-in headless REX/M2EX game-load tests after a successful build + install: master switch, games (REX/M2EX), tests (main menu/campaign/battle) and the optional campaign/battle/mod/timeout/output-root/display settings (`M2TW_HEADLESS_TESTS` + eight `M2TW_HEADLESS_TEST_*` keys) — see [Headless Tests tab](#headless-tests-tab-v0022). The tab only holds read-only information and settings; it never launches a test itself |
| Dependencies | `launcher/m2tw-deps.sh check/plan --json`: present/missing/optional table with approximate download/install sizes, "Install missing" via the CLI's pkexec path; also shows the dependency install space together with the estimated build space versus the host's free space |
| About | tool version (VERSION file first, `MANIFEST.json`/`git describe --tags` fallbacks, source labelled), resolved paths, CLI tool status, runtime versions |
| GitHub | repository URL + branch (`M2TW_REPO_URL` / `M2TW_BRANCH`, read-only; edit the URL on the Build tab), `gh` presence/sign-in status, git credential-helper wiring, a read-only repository access check, and a **purely in-window sign-in dialog** (personal access token; optional browser device flow) — see [GitHub tab (v0.0016)](#github-tab-v0016--gui-only-sign-in) |

### Changing the source repository

The Build tab's **Source repository** field edits `M2TW_REPO_URL` - the game
source repository the launcher fetches. It is saved through the normal managed
settings block, used by **Refresh from remote** (which saves the settings
before calling the launcher's `--branch-list --json`, so the edited URL is
what the launcher reads from the settings file), and passed to the launcher
for the next build. **Default** restores the upstream default URL. The
repository must have the dual-game layout (`romans.sln` + `medieval2.sln`,
`data_rtw` + `data_m2tw`, `runtime`) on the selected branches.

## Branches tab (v0.0027 — local branch create + auto-merge)

The **Branches** tab (second tab, right after Build) works on the tool-managed
**local branch repository** — a bare git repository on this machine at
`M2TW_BRANCH_REPO`, default `$M2TW_CLONES_DIR/branch-repo`.  The GUI is a thin
front-end: every action runs `launcher/m2tw-latest-build` with an argv list
(never a shell), and the GUI issues no git branch command of its own.  The
launcher owns the branch repository; the GUI only edits `M2TW_BRANCH_REPO`,
passes it to child launchers through `launch_env()` and displays what
`--branch-list --json` reports.  Since v0.0028 the create form can also merge
local and/or remote branches into the new branch in the same action (one-step
create+merge, atomic — see [Create local branch](#create-local-branch)); the
separate **Merge into local branch** form below still merges into an existing
local branch.

**Local only — nothing is pushed.**  Creating or merging a branch never writes
to the remote: no push, no PR, no release.  The remote source repository is
read only (listed, and fetched as a base/source).  Local branches are built
like any other branch: a local branch that has the same name as a remote branch
**wins** (the launcher builds the local tip), and the Build tab's "Refresh from
remote" lists local branches too (exact branch name as the item text, local
ones marked by tooltip).  Use the checked local branch with Build / Dry run as
usual.

### Info and `M2TW_BRANCH_REPO`

The top box shows, read-only:

- **Source repository** — the Build tab's `M2TW_REPO_URL` (the remote repo that
  bases/sources are fetched from);
- **Branch repository** — the path of the local branch repo: the field value
  when set, otherwise the launcher default as reported by `--branch-list
  --json` (`$M2TW_CLONES_DIR/branch-repo` before the first refresh);
- the note **"Local only — nothing is pushed."**

The **`M2TW_BRANCH_REPO`** field edits the branch repository location.  Leave it
empty to use the launcher default.  The value is stored in the managed block of
`~/.config/m2tw-latest-build.env` (like every other GUI setting), passed to
every child launcher through `MainWindow._gather_state()` / `launch_env()`
(an empty value means "launcher default"), and validated by the launcher.
`M2TW_BRANCH_REPO` is a `gui/m2tw_build_manager/config.py` managed key with
default `''`.

### Refresh branches

**Refresh branches** first saves the current GUI settings to the managed block
(then the tab is no longer dirty) and runs
`launcher/m2tw-latest-build --branch-list --json` with the launcher env from
`launch_env()`.  Saving first matters because `launcher/m2tw-latest-build`
sources the settings file (`M2TW_CONFIG_FILE`) after its own environment: the
edited `M2TW_BRANCH_REPO` (and `M2TW_REPO_URL`) must be in the settings file
for the launcher to see the same values the GUI passes.  The same rule applies
to the Build tab's **Refresh from remote** when it uses the launcher.  The JSON
payload fills:

- the **Local branches** table (`Name | Commit | Subject`; the Commit column
  shows the 8-character short SHA with the full SHA as tooltip; sorted by name);
- the **Remote branches** list (`name  (short-sha)`; read-only, sorted by name);
- the **Create** base combo and the **Merge** target/source lists (see below).

If the remote cannot be read the launcher still exits 0 and sets
`remote_error`: the local branches stay listed, the remote list is empty and the
warning is shown in the remote status, the tab status and the log.  When the
local branch repo does not exist yet, the local table is empty with a hint that
creating a branch initialises it.  A failed refresh (non-zero exit or no usable
JSON) is shown in the status and log; no branch data is changed.

No process is started when the window is constructed or when the tab is
selected — only the explicit buttons run the launcher (self-test/smoke stay
inert and offscreen).

### Create local branch

The form has a **New branch name** field, a **Base branch** combo populated
from local + remote branches, and an optional **"Also merge these branches into
the new branch"** checklist (v0.0028) in the same local + `origin/NAME` style as
the merge form:

| Entry (base combo and create checklist) | Sent as | Meaning |
| --- | --- | --- |
| `NAME  (local)` | `NAME` | a local branch (local wins by name) |
| `origin/NAME  (remote)` | `origin/NAME` | force the remote branch, even when a local branch with that name exists |

The create checklist offers **every local + remote entry** (nothing is hidden
there, and all entries start unticked; ticks are preserved across **Refresh
branches** by source ref).  Leave it empty to only create the branch — the
v0.0027 behaviour.  Ticked entries are merged into the new branch in the same
action (the **Merge into local branch** form below is separate and hides the
target).

The default base is `2022` when it exists locally or remotely; otherwise the
first checked branch on the Build tab (remote-only selections become
`origin/NAME`); otherwise the first local branch, else the first remote branch.
**Create local branch** runs, with the launcher env from `launch_env()` and the
launcher's argv list (one `--merge` per ticked source, in checklist order:
local entries first, then remote entries, each group sorted by name):

```
launcher/m2tw-latest-build --create-branch NAME --from BASE
launcher/m2tw-latest-build --create-branch NAME --from BASE --merge SRC [--merge SRC ...]
```

The launcher accepts the repeated `--merge` option; `origin/NAME` sources merge
the remote branch.  If the typed name exactly equals a ticked *plain* source,
the GUI refuses before starting the launcher: *"The new branch name 'X' cannot
also be a merge source — untick X or choose another name (nothing was
created)"*.  The launcher itself refuses a plain source equal to the new branch
(exit 2); `origin/NAME` is the remote counterpart, not a self-merge.

One-step create+merge is **auto-merge only and atomic** (same auto-merge rules
as `--merge-into`): fast-forward merges are allowed, "already up to date" is
success, and if any source cannot be resolved the new branch is **never
created**; if a merge fails (e.g. a conflict) the launcher deletes the new
branch again and nothing is changed.  Nothing is pushed.

On exit 0 the launcher output is shown in the monospace **Branches log**
(`created local branch ...`, per-source `source '<s>': merged` /
`already up to date`, the `merged N source(s) into new branch '<name>' (...)` /
`new tip:` / `local only:` lines), the branch list is refreshed, and the new
branch is **added (checked) to the Build tab branch list** so it can be built
immediately (the exact name is the item text, with the local tooltip; the
Games tab per-branch rows follow).  The name field and the ticked create
sources are cleared after success, and the follow-up refresh saves the settings
first, so the new branch selection is also persisted in the managed block.  The
status names the base and, when used, the merge sources, e.g. `Created local
branch merged-feature from 2022 (merge sources: feature/local, origin/beta).`

On failure the log shows the launcher error and the status makes the atomic
outcome clear; nothing is added to the Build tab, the typed name and ticked
sources stay in the form for a retry, and no refresh is done:

- create without merge sources: `Create failed (exit N) — no local branch was
  created; nothing was changed. See the log.`
- create+merge: `Create failed (exit N) — no local branch was created (a failed
  create+merge removes the new branch again); nothing was changed. See the
  log.`  (missing/unresolvable source: branch never created, exit 4; merge
  failure/conflict: new branch removed again, exit 4; lock busy: exit 75.)

An empty name or a plain self-source is refused in the GUI (no process is
started).  Note: the launcher refuses names that already exist locally or
remotely (exit 2), a plain self-merge source (exit 2) and missing/invalid
bases (exit 2/4); it creates the branch with `git branch --no-track` so it has
no upstream tracking.

### Merge into local branch (auto-merge only)

- **Target local branch** — combo of local branches only (a merge target must
  already exist locally; create one first if the list is empty, and the Merge
  button stays disabled until then).
- **Sources** — checkable list of local + remote branches.  The GUI
  intentionally hides any entry whose plain branch name equals the target:
  both the local target and its remote `origin/TARGET` counterpart.  This is a
  GUI-only restriction — the launcher refuses only a plain `--merge TARGET`;
  merging the remote branch of the same name is allowed from the terminal
  (`m2tw-latest-build --merge-into TARGET --merge origin/TARGET` updates the
  local `TARGET` from the remote branch of the same name).  Local sources are
  sent as `NAME`; remote sources as `origin/NAME`.  At least one source must
  be ticked; otherwise the GUI refuses without starting the launcher.

**Merge into target** runs:

```
launcher/m2tw-latest-build --merge-into TARGET --merge SRC [--merge SRC ...]
```

Sources are passed in the order shown in the list (local entries first, then
remote entries; each group sorted by name).  The explanatory text in the tab
states: **auto-merge only — a conflict (or any other merge failure) cancels the
whole merge and leaves the target unchanged**; all ticked sources are merged
together or none are.  On exit 0 the output is logged, the target status names
the merged sources and the branch list is refreshed.  On failure (e.g. exit 4
for a conflict, exit 75 when another branch operation holds the lock) the log
shows the launcher output and the status names the failed target as
**unchanged**; no refresh is done, so the displayed branch tips stay as they
were.  Fast-forward merges and "Already up to date" count as success in the
launcher.  Nothing is ever pushed.

### Log and busy state

The right-hand **Branches log** is a read-only monospace pane that receives the
launcher output of create / create+merge / merge (streamed through
`MainWindow.start_stream()`)
and the commands/status lines written by the tab (the `--branch-list` refresh
uses `MainWindow.start_capture()` because its JSON is parsed).  Every launcher
argv is shown as a shell-quoted line; no shell is used to run it.  While a
command runs (refresh, create or merge) the **Refresh branches**, **Create
local branch** and **Merge into target** buttons are disabled; a failure to
start the launcher (or no launcher at all) is reported in the status and log
instead of crashing.  Run the launcher with `--branch-list`, `--create-branch`
or `--merge-into` in a terminal for the same operations; the GUI writes the
same env values the launcher reads.

## Per-branch install folders (v0.0017)

The Games tab has a **"Per-branch install folders (auto-install)"** box between
"Install settings" and the two game boxes.  It configures where the launcher
installs a build *per branch*, without changing the global install settings.

| Column | Meaning |
| --- | --- |
| Branch | a branch from `M2TW_BRANCHES` (Build tab) or a branch already present in the two env keys; read-only |
| REX folder | absolute game folder used for `REX` builds of that branch |
| M2EX folder | absolute game folder used for `M2EX` builds of that branch |

Each folder cell is a `QLineEdit` plus a **Browse...** button
(`QFileDialog.getExistingDirectory`).  An empty field means "no branch target":
that branch follows the global install settings.  Clearing the edit clears the
target.  The rows re-sync with the Build tab branch selection (and after
load/save); a row with a configured folder is kept even when its branch is not
selected, so a target is never dropped by unchecking a branch by accident.

The table maps to two launcher env keys, written in the managed block and passed
to child tools through `MainWindow.launch_env()`:

| Env key | Table column |
| --- | --- |
| `M2TW_BRANCH_REX_DIRS` | REX folder |
| `M2TW_BRANCH_M2EX_DIRS` | M2EX folder |

Format for both values: `;`-separated `BRANCH=DIR` entries, each split on the
**first** `=`; whitespace around branch and folder is trimmed and empty entries
are ignored, e.g.
`M2TW_BRANCH_REX_DIRS=2022=/games/Rome Gold;beta=/games/Rome beta`.
`DIR` is the game folder itself (the same kind of target as
`M2TW_REX_GAME_DIR` / `M2TW_M2EX_GAME_DIR`) and must be **absolute** — the
launcher does not expand `~`.  The helpers are `config.parse_branch_dirs()` and
`config.format_branch_dirs()` (formatting is sorted/stable, so the same mapping
always produces the same text).  The keys are optional; empty means no branch
targets.

Behaviour: a branch with a folder here is installed automatically after each
successful build of that branch, **even when the global "install after build"
box is off**; branches without entries follow the global install settings.
Steam libraries are detection-only/read-only and are refused as install
targets (the launcher and installer enforce this independently of the GUI).

On **Save settings** the rows are validated and the warnings are shown in the
Games tab status label; the save itself is never blocked or aborted:

- a branch name containing `;` or `=` is unsupported: the row stays in the
  table with a warning but is not written to the env file;
- a folder containing `;` cannot be encoded in the key format and is not
  written;
- a relative folder is warned about (the launcher ignores it);
- a folder inside a Steam library (including the libraries reported by
  "Detect game folders") is warned about, as is an unsafe root such as `/` or
  `$HOME`; the launcher/installer remain the enforcing guard.

The GUI only writes the settings and passes them to the child tools; the
per-branch install decision itself is made by
`launcher/m2tw-latest-build` (Feature 1b).

## Headless Tests tab (v0.0022)

The **Headless Tests** tab controls the Auto Builder's opt-in headless
REX/M2EX **game-load tests**.  The tab is a settings editor plus read-only
information: the GUI never starts a test or a build itself.  The launcher
(`launcher/m2tw-latest-build`) reads these values after a successful build and
runs `launcher/m2tw-game-load-test` against the installed build.

- **Off by default.**  `M2TW_HEADLESS_TESTS=0` is the default; while the master
  switch is off the launcher ignores every other test value.
- **Only after a successful build + install.**  The tests verify the build the
  launcher has just installed into a game folder — either because
  "Install the newest build … after each build" is on (Games tab) or because the
  built branch has a **per-branch install folder** configured.  With no install
  target the launcher prints a warning and skips the tests.
- **Failures are warnings only.**  A failing test never changes the build or
  publish result; the launcher prints a warning and keeps the published build.
  For reference `m2tw-latest-build --test-*` exits `0` = pass/skipped, `1` =
  failed test, `2` = setup error.
- **Linux only:** Steam must be running, and **Proton + Xvfb** are required.
  The launcher uses a private Xvfb display (never the desktop); one test takes
  roughly 10–60 s per game.

| Env key | Default | Meaning |
| --- | --- | --- |
| `M2TW_HEADLESS_TESTS` | `0` | master switch: `1` = run the tests after a successful build that installs the build into a game folder |
| `M2TW_HEADLESS_TEST_GAMES` | `rex m2ex` | space-separated games to test: subset of `rex m2ex` |
| `M2TW_HEADLESS_TEST_CASES` | `menu campaign battle` | space-separated tests: subset of `menu campaign battle` |
| `M2TW_HEADLESS_TEST_CAMPAIGN` | `imperial_campaign` | campaign name for the campaign test |
| `M2TW_HEADLESS_TEST_BATTLE` | *(empty)* | battle name override; empty = engine default (REX `custom/Battle_of_Asculum`, M2EX `custom/agincourt`) |
| `M2TW_HEADLESS_TEST_MOD` | `data` | mod folder loaded by the tests (REX `-mod:…`, M2EX `--features.mod=…`); the default `data` loads the install's own `data/` folder as a mod, which is right for an unmodded build. Use e.g. `mods/R2` for a modded install, or empty to start M2EX unmodded |
| `M2TW_HEADLESS_TEST_TIMEOUT` | *(empty)* | per-test timeout in seconds; empty/0 = built-in default (90/150/150 s) |
| `M2TW_HEADLESS_TEST_OUT_ROOT` | *(empty)* | parent folder for the test logs; empty = `$M2TW_STATE_DIR/game-tests/<UTC>` |
| `M2TW_HEADLESS_TEST_DISPLAY` | *(empty)* | reuse an existing X display; empty = private Xvfb |

The tab widgets:

- the master `QCheckBox` "Run headless game-load tests after a successful build
  + install" (`M2TW_HEADLESS_TESTS`);
- **Games**: `REX` / `M2EX` checkboxes (`M2TW_HEADLESS_TEST_GAMES`);
- **Tests**: `Main menu`, `Campaign`, `Battle` checkboxes
  (`M2TW_HEADLESS_TEST_CASES`);
- **Test options**: campaign name (default `imperial_campaign`), battle name
  (placeholder "engine default"), mod folder (default `data`; placeholder "data (game data folder)"), per-test
  timeout (`QSpinBox` 0–3600 s, 0 = default), output root plus **Browse...**,
  and X display (placeholder "private Xvfb");
- a read-only note listing the game folders the launcher would test: the Games
  tab global install target (when "install after build" is on) and the
  configured **per-branch install folders**, refreshed after the Games tab
  loads/changes and after a save.

Only checked entries are written, always in the canonical order
(`rex m2ex`, `menu campaign battle`); a comma/space or mixed-case value in the
env file is normalised on load.  Values are written in the managed block of
`~/.config/m2tw-latest-build.env` like every other GUI setting.

Validation is advisory and **never blocks saving** (same policy as the Games
tab): the tab status label warns when the tests are enabled but no game or no
test is selected, and when a selected game has no install target ("enable
'Install after build' on the Games tab or set a per-branch install folder") —
the launcher also warns and skips the tests in those cases.

## GitHub tab (v0.0016 — GUI-only sign-in)

Sign-in happens **entirely inside the Build Manager window**: no terminal
emulator is opened and the user never has to type a `gh` command.  The tab
constructor only reads local data (settings values, the tool version, a `PATH`
lookup for `gh`); every probe runs through the existing async runner with a
timeout, so window construction stays inert and nothing blocks the GUI.

### Sign-in dialog ("Sign in to GitHub…")

Both methods validate the credentials against GitHub, then hand them to the
GitHub CLI (`gh`) on **stdin** so it keeps them in the system credential store.
The Build Manager itself never stores the token.

- **Personal access token** (always available): the dialog links to
  <https://github.com/settings/tokens/new?scopes=repo&description=M2TW%20Build%20Tool>,
  takes the token in a password field, validates it (`GET /user` + read access
  to `<owner>/<game-repo>`), reports mapped errors (invalid/expired 401, missing
  scope/403, private-repo 404 = no access, network) and only then stores it via
  `gh auth login --with-token` + `gh auth setup-git` (when the helper is
  missing).  On success the dialog closes and the tab re-checks the sign-in
  state, the credential helper and repository access.
- **Browser sign-in (device code)**: when `M2TW_GITHUB_CLIENT_ID` is configured
  with a public GitHub OAuth App client id (device flow enabled), "Sign in with
  browser" starts the device authorization grant, shows the one-time `user_code`
  in large selectable text (with "Copy code" and "Open github.com/login/device"
  buttons), opens the page in the default browser and polls in the background
  (`authorization_pending` / `slow_down` +5 s / expiry / denial are handled).
  When no client id is configured the dialog explains how the tool owner can
  enable it; the token method works regardless.
- **`gh` missing**: sign-in is disabled with an explanation that the GitHub CLI
  is needed to keep the token in the system credential store, plus a
  **"Go to Dependencies tab"** button.  Nothing is launched from this tab.

Security notes: the token field is a password field; the token is cleared from
the field and every local reference as soon as it is stored; it is never put in
argv, the environment, status text, logs, the clipboard, files or exception
messages.  `gh auth status` is only parsed for its non-secret summary (never a
token value, and no token-printing flag is ever passed).

### Other blocks

- **Repository block**: effective `M2TW_REPO_URL` (default
  `https://github.com/<owner>/<game-repo>.git`), effective `M2TW_BRANCH` (default
  `2022`; falls back to the first `M2TW_BRANCHES` entry), the tool version and
  whether browser sign-in is configured — all read-only/selectable.
- **Sign-in status block**: `gh` presence (`gh --version`) and `gh auth status`
  parsed into hosts/accounts with the **ACTIVE** account, git protocol and
  token scopes; "not signed in" points at the in-window sign-in button.
- **Git credential wiring block**: current
  `git config --get credential.https://github.com.helper` value (with generic
  `credential.helper` fallback) and whether it is `gh auth git-credential`;
  "Set up git credential helper" runs `gh auth setup-git` asynchronously and
  re-checks.
- **Repository access block**: "Check repository access" runs
  `GIT_TERMINAL_PROMPT=0 git ls-remote --heads <url> refs/heads/<branch>`
  (local process, no interactive prompt) and shows the commit + branch on
  success.  Failures are mapped to friendly cases — missing credentials →
  sign in; "Repository not found"/"Permission … denied"/403 → signed in but no
  access / wrong active account (`gh auth switch`, `gh api repos/OWNER/REPO`);
  DNS/connection errors → check the network — with the exact commands shown as
  selectable/copyable text.  This is the only network action and it runs only
  when you press the button.
- **Copy manual steps**: GUI-first instructions; the `gh auth login` /
  `gh auth setup-git` / `git ls-remote` commands are kept as an optional
  command-line alternative for CLI users (clearly secondary), plus the SSH
  alternative (`M2TW_REPO_URL=git@github.com:<owner>/<game-repo>.git`).

### CLI entry points

`--github` opens the window on the GitHub tab; `--github-signin` additionally
opens the in-window sign-in dialog once the window is shown (in
`--self-test` mode the request is only reported: `self-test: sign-in
requested = yes`).

### Enabling browser sign-in (tool owner)

1. Register a **public GitHub OAuth App** (Settings → Developer settings →
   OAuth Apps) and enable **Device Flow** on it.
2. Add `M2TW_GITHUB_CLIENT_ID=<client id>` to the launcher settings file
   (`~/.config/m2tw-latest-build.env`).  No client secret is used or needed.
3. Reopen the GitHub tab; the repository block shows browser sign-in as
   configured and the dialog offers "Sign in with browser".

## Path overrides (tests/packaging)

`M2TW_REPO_DIR`, `M2TW_DEPS_SH`, `M2TW_INSTALL_SH`, `M2TW_LAUNCHER_SH`,
`M2TW_CLEANUP_SH`, `M2TW_CONFIG_FILE`.  `M2TW_BRANCH_REPO` is a normal
GUI-managed setting (Branches tab / managed env block), not a path override.
The GitHub tab additionally honours
`M2TW_REPO_URL`, `M2TW_BRANCH` (or `M2TW_BRANCHES`), `M2TW_GITHUB_CLIENT_ID`
(browser sign-in) and `M2TW_GH_CMD` (gh executable override, used by tests).
Missing workstream tools are reported as "not available yet" instead of
crashing.

## Verification (light, headless)

```bash
cd $HOME/m2tw-build-tool
QT_QPA_PLATFORM=offscreen python3 -m gui.m2tw_build_manager --self-test
QT_QPA_PLATFORM=offscreen python3 -m gui.m2tw_build_manager --self-test --github
QT_QPA_PLATFORM=offscreen python3 -m gui.m2tw_build_manager --self-test --github-signin
QT_QPA_PLATFORM=offscreen python3 -m gui.m2tw_build_manager --version
QT_QPA_PLATFORM=offscreen gui/m2tw-build-manager --version
QT_QPA_PLATFORM=offscreen python3 gui/tests/smoke.py
python3 -m py_compile gui/m2tw_build_manager/*.py
bash -n gui/m2tw-build-manager
```

The smoke test (41 checks) covers the launcher-env round-trip, JSON fixtures,
the **installed-symlink and desktop-`Exec=`** launch paths, the space-budget
fixtures and both insufficient-space guards (with fake CLI scripts), the
**version surfaces** (window title, status bar, About, GitHub header,
`--version`), the eight-tab contract, the `github.py` pure helpers
(auth-status/version/credential-helper parsing, `git ls-remote` error
classification, no token material), and the v0.0016 GUI-only sign-in:
`github_auth.py` token validation against a loopback mock GitHub server
(valid/401/403/private-404/network + scopes), device-flow classification
(pending/slow_down/expired/denied/success), redaction, the token store via a
fake `gh` (token only on stdin; never in argv/logs; `gh auth setup-git` when
needed; gh-missing state), the sign-in dialog token + browser state machines,
the `--github`/`--github-signin` flags and a source scan proving **no
terminal-emulator launch path remains**.  The v0.0027 **Branches tab** is
covered with fake launchers only (no git branch command, no network): 8-tab
placement, read-only info and the "Local only — nothing is pushed." note, the
`M2TW_BRANCH_REPO` managed-block round-trip and `launch_env()` pass-through,
`--branch-list --json` parsing (local table with full-SHA tooltip, remote list,
base/target/source combos including the target exclusion, remote-error and
empty-repo states, default base 2022 / first checked build branch), the create
argv (`--create-branch NAME --from BASE`, including `origin/NAME`), create
success adding the branch to the Build tab selection + refresh, create failure
leaving the selection unchanged, merge argv order (`--merge-into TARGET
--merge SRC ...`), no-source/no-target refusals, post-merge refresh, atomic
merge failure ("unchanged", no refresh), and the button busy-state.  The
v0.0028 **one-step create+merge** is covered too: the create checklist's refs
and labels (all local + remote entries, same style as the merge form), ticks
preserved across a refresh, plain self-source pre-validation (no process
started), argv with repeated `--merge` in checklist order (`--create-branch
NAME --from BASE --merge feature/local --merge origin/beta`), success
output/log/status (per-source lines, summary, new tip) + name/source clearing
+ Build selection + persisted `M2TW_BRANCHES` + refresh, conflict exit 4
("no local branch was created ... nothing was changed", "new branch was
removed again" output in the log, new branch not added anywhere, no refresh,
typed name + ticks kept for a retry), and an unresolvable source (exit 4, "New
local branch ... was not created", no branch row/Build item).  The Build
tab refresh is checked both for `--branch-list --json` (local branches with
exact names + local tooltips, `M2TW_BRANCH_REPO` pass-through) and for the
`git ls-remote --heads` fallback (older launcher rejects the option, or the
launcher is missing) through a fake capture, so no real git/remote call runs.
The smoke test also covers the v0.0017
per-branch install folders: the parse/format helpers (first-`=` split,
empty/malformed entries, stable order), the managed-block round-trip of
`M2TW_BRANCH_REX_DIRS` / `M2TW_BRANCH_M2EX_DIRS` preserving user lines, the
Games-tab table (one row per branch, configured folders, branch sync that
keeps targets), and the save warnings for invalid branch names, relative
folders and Steam-library folders.  The v0.0022 **Headless Tests tab** is
covered too: the nine `M2TW_HEADLESS_*` keys and their contract defaults
(master switch off, canonical games/cases lists), the list normalisation
helpers (canonical order, unknown/duplicate entries dropped), the
managed-block round-trip (save → reload → same values, user lines preserved),
the tab's fixture load + `state()` output, the advisory validation warnings
("enabled but no game/test selected", "no install target") with the save still
allowed, the read-only install-target note (per-branch folders + the global
copy-mode target) and that the tab stays inert (no process is started).  It
uses fixtures and temporary directories only: no builds, no installs, no
writes to Steam or game folders, no real `gh`/`git` remote access; the only
network is the 127.0.0.1 mock server.


## Known limitations

- The Branches tab (v0.0027, extended in v0.0028) is a front-end for
  `launcher/m2tw-latest-build`: local branches only exist in the local branch
  repository, and nothing is pushed.  **Merge is auto-merge only** (no manual
  conflict resolution in the GUI): a conflict or any other merge failure
  cancels the entire merge and the launcher restores the target to its
  original tip; for a one-step create+merge a failure deletes the new branch
  again (or never creates it when a source cannot be resolved), so nothing is
  changed.  The GUI shows the log and the status (target unchanged / no local
  branch was created) and does not refresh after a failure.  The GUI itself
  never runs git for branch operations; the only git command it may run is the
  read-only `git ls-remote --heads` fallback of the Build tab refresh when the
  launcher is missing or does not support `--branch-list`.
- The create form's optional merge-source checklist offers every local +
  remote entry (nothing hidden); a plain source equal to the typed new branch
  name is refused in the GUI before launching, and the launcher also refuses
  it (exit 2).  `origin/NAME` is the remote counterpart, not a self-merge, but
  creating `NAME` still fails with exit 2 when a remote branch `NAME` exists
  (the launcher refuses names that already exist remotely), so a remote source
  of the same name as the new branch cannot be used in one step.
- Merge sources in the GUI intentionally exclude any entry whose plain name
  equals the target — both the local target branch and the remote
  `origin/TARGET` entry.  This is a GUI-side choice only: the terminal command
  `m2tw-latest-build --merge-into TARGET --merge origin/TARGET` works and
  updates the local branch from the remote branch of the same name (the
  launcher refuses only a plain `--merge TARGET`).  The GUI's source list does
  not offer `origin/TARGET` when `TARGET` is selected, so use that terminal
  command to update a local branch from its remote counterpart.
- The Build tab's `git ls-remote --heads` fallback cannot discover local
  branches; local branches already known from the last `--branch-list` refresh
  (and checked build branches) are kept in the list/tooltips.  Use the Branches
  tab's refresh to see the full local inventory.
- Changing `M2TW_BRANCH_REPO` in the Branches tab affects the next refresh /
  create / merge (the field value is passed through `launch_env()`); press
  **Refresh branches** after editing to show the branches of the new repository.
  The tab does not auto-refresh on construction or tab selection.
- The Branches tab keeps the branch data from the last refresh; a **Reload**
  of the settings file clears the tables (press **Refresh branches** again).
  The launcher reports lock contention (`--merge-into` exit 75) as a failure;
  the GUI shows the target as unchanged.
- Per-branch install folders (v0.0017) are validated only on save and the
  warnings go to the Games tab status label; a branch name containing `;`/`=`
  or a folder containing `;` cannot be represented in the env format, so that
  row is kept in the table (so the user can fix it) but not written to the
  settings file.  Folder existence is not checked by the GUI; the launcher and
  installer check the target at install time (Steam and unsafe roots are
  refused there too).
- The per-branch auto-install itself runs in `launcher/m2tw-latest-build`
  (Feature 1b); the GUI only writes the settings and passes them to the child
  tools through `launch_env()`.
- The Headless Tests tab only **persists and validates** the settings.  The
  actual after-build hook (reading the keys after a successful install and
  running `launcher/m2tw-game-load-test`) is implemented in the launcher; the
  GUI never launches a test, Proton, Steam or Xvfb.  The real game-load path
  was therefore not executed here (no live Steam/Proton run was possible);
  the smoke test only exercises the offscreen widgets with temp dirs.
- Headless-test validation is advisory: warnings ("enabled but no game/test
  selected", "no install target") are shown in the tab status label but never
  block **Save settings**; the launcher prints its own warnings and skips the
  tests in those cases.  The install-target note is informational — the
  launcher resolves the actual folders (per-branch first, then the global
  target) when it runs the tests.
- Supported build configurations are `Fast`, `Debug`, `Release`, `Bench` and
  `Retail` (the same set the launcher, pipeline and guest build engine accept).
  `Fast` and `Bench` are development configurations: upstream `build.py` cannot
  select them, so the pipeline uses the tool's native zip packager and the
  published packages are `<GAME>-Fast.zip` / `<GAME>-Bench.zip`.
  `Debug`/`Release`/`Retail` keep the upstream `build.py` packaging path.
- Published runs that no longer have a run directory (old `index.tsv` rows) are
  listed with "run folder missing"; their branch can be unknown.
- Installing a game build is a user action on real folders; it was not executed
  in this round (dry-run/preview paths were).
- Space numbers are **theoretical estimates** (`--space-plan`): source mirrors,
  packages from previous runs, temp files and the guest build estimate.  The
  launcher still enforces its own preflight, and the pipeline re-checks the
  Windows guest free space when the VM starts.  If `M2TW_GUEST_FREE_GB` is set,
  the plan compares the guest estimate against it; otherwise the guest number
  is shown without a verdict.
- If the launcher in a mixed checkout does not support `--space-plan`, the
  Build tab says so and builds run without the GUI guard (the launcher's own
  preflight still applies).  The explicit guard overrides are
  `M2TW_SPACE_CHECK=0` (build anyway) and `M2TW_INSTALL_ALLOW_LOW_SPACE=1`
  (install anyway); neither is set unless the user confirms the dialog.
- The GitHub tab opens unchecked: sign-in status and credential wiring are
  probed the first time the tab is opened (local commands only), and the
  repository access check runs only when its button is pressed.  Without `gh`
  installed the tab shows install hints, and the sign-in dialog disables the
  sign-in fields and offers "Go to Dependencies tab"; a manually configured git
  credential helper still works.
- GitHub sign-in is GUI-only.  The token flow always works but needs the
  GitHub CLI (`gh`) to keep the token in the system credential store; without
  `gh` the dialog points at the Dependencies tab.
- Browser (device-code) sign-in requires the tool owner to configure a public
  GitHub OAuth App client id in `M2TW_GITHUB_CLIENT_ID`; it cannot be exercised
  here without such a client id (the device-flow logic is tested against a
  loopback mock server and a fake client only).
- The token is validated with the GitHub API before storage, so a live
  sign-in needs network access to github.com (the access check is the only
  other network action and runs only from its button).
- No GitHub token is ever displayed, logged, stored, copied or put in argv; the
  GUI parses only the non-secret `gh auth status` summary and hands the token
  to `gh` on stdin.
