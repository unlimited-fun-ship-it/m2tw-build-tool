# REX/M2EX pipeline runbook

This runbook is for the Linux Mint host. The guest VM does the compilation;
the host orchestrates it.

## First checks

```bash
cd $HOME/m2tw-build-tool
./pipeline/rex-doctor.sh             # host + read-only VM config
./pipeline/rex-status.sh             # VM/SSH, source, latest published run
./pipeline/rex-status.sh --json      # machine-readable status
```

`rex-status.sh` never starts the VM.

## Normal build

```bash
./pipeline/rex-build.sh --reuse-source --config Release --target all --stop
```

- Uses the saved source state.
- Starts the original `windows11` VM automatically.
- Selects no bundle / delta / seed based on the guest `HEAD`.
- Builds both games by default.
- Publishes only after verification.
- `--stop` powers the VM off after the run.

Build from a new source:

```bash
./pipeline/rex-build.sh --source /path/to/m2tw-2022.zip --config Release --target all --stop
./pipeline/rex-build.sh --source /path/to/m2tw-2022/ --config Debug --target rex --stop
```

Useful flags: `--dry-run`, `--prepare-only`, `--no-vm-start`, `--force`,
`--format zip`, `--timeout <seconds>`, `--target rex|m2ex|all`, `--branch <name>`,
`--ref <name>`.

### Build configurations

`--config` accepts the five upstream configurations, in the order the UIs list
them:

| Config | Use it for | Packaging | Artifact |
|---|---|---|---|
| `Fast` | quickest compile check of an edit (`/Od`, no PDB) | tool's native zip packager | `<GAME>-Fast.zip` |
| `Debug` | stepping through code (W4 + `/analyze`) | upstream `build.py` | `<GAME>-Debug.7z` |
| `Release` | optimised build with warnings (default) | upstream `build.py` | `<GAME>-Release.7z` |
| `Bench` | profiling (optimised, no LTCG) | tool's native zip packager | `<GAME>-Bench.zip` |
| `Retail` | shipping build (`FINAL_RELEASE`, LTCG) | upstream `build.py` | `<GAME>-Retail.7z` |

- `Debug`, `Release` and `Retail` keep the existing upstream `build.py`
  packaging path and flags; `--pdb` still only affects the native package path.
- `Fast` and `Bench` are dev configurations that the upstream `build.py` cannot
  select. The guest builds them and packages with the tool's native packager,
  so the host **forces `--format zip`** for these two configs and logs a note.
  An explicit `--format 7z` is overridden, not fatal. The published run
  therefore contains `REX-<Config>.zip` / `M2EX-<Config>.zip`; SHA-256, zip
  integrity (`unzip -t`), data-membership and commit-stamp verification run
  unchanged.
- `Debug-san`, `Bench-clang` and `Retail-clang` are rejected before any source
  is imported (exit code 2): they need ClangCL plus clang vcpkg triplets, which
  the tool does not set up. See the upstream `docs/HOW_COMPILE.md` on the `2022`
  branch.
- Iterate in `Fast` or `Release`, not `Retail`: upstream measurements show a
  one-file edit at ~22 s (Fast), ~74 s (Release) and ~416 s (Retail), because a
  Retail link re-runs link-time code generation for the whole program.

```bash
./pipeline/rex-build.sh --reuse-source --config Fast --target all --stop
./pipeline/rex-build.sh --reuse-source --config Bench --target m2ex --stop
```

### Building a branch

Label the build so its saved copy survives later builds of other branches:

```bash
./pipeline/rex-build.sh --source $HOME/m2tw-branches/import-family-tree-kin-marriage \
  --branch family-tree-kin-marriage --config Release --target all --stop
```

For a **non-2022 git branch**, pass the ref too (a clone source is required):

```bash
./pipeline/rex-build.sh --source /path/to/game-source \
  --ref 2026-engine-parity/0 --branch engine-parity-0 \
  --config Release --target all --stop
```

`--ref` defaults to `SOURCE_REF` (`2022`) and is what the guest checks out;
`--branch` is only the retention/saved-build label. ZIP/directory imports are
synthetic commits, so they accept `--branch` but not `--ref`.

Then find it again with `ls -l $HOME/.local/share/m2tw-builds/branches/`.
Without `--branch`, the label is derived from the source name
(`m2tw-2022.zip` -> `2022`, `import-<branch>` -> `<branch>`).

### Staged source archives

A successful import of a ZIP **from `incoming/`** renames it in place:

```text
incoming/m2tw-2022.zip -> incoming/m2tw-2022-<commit12>.zip
```

This keeps different GitHub snapshots side by side and prevents a new download
from overwriting an older input. ZIPs supplied from elsewhere are not renamed.
Use `--reuse-source` to build the imported state later; the original staged path
is no longer valid after the rename.

Verification of data files uses the retained import tree when available, or the
exact `git ls-tree` file list at the imported commit. Deleting the original
source folder/archive therefore does not break verification.

## Where things are

```text
$HOME/m2tw-build-tool/logs/<run-id>.log       # host orchestrator log
$HOME/.local/share/m2tw-builds/runs/<run-id>/   # published packages + manifest
$HOME/.local/share/m2tw-builds/latest           # newest published run
$HOME/.local/share/m2tw-builds/branches/        # one saved build per branch
$HOME/.local/share/m2tw-builds/branches/<branch> -> ../runs/<run-id>
$HOME/.local/share/m2tw-builds/branches/index.tsv
$HOME/.local/share/m2tw-builds/state.json       # newest run summary
$HOME/.local/share/m2tw-builds/index.tsv        # append-only run index
```

Guest intermediates are under `F:\m2tw-ci\outbox\<run-id>\` while a run is
active; published artifacts are copied to the host and the old guest outboxes
are pruned automatically.

## Retention / cleanup

Policy: **keep the newest published build overall, plus the newest published
build of every branch** (configurable with `RETENTION_PER_BRANCH` /
`--keep-per-branch N`), plus any run ids in
`$HOME/.local/share/m2tw-builds/keep.txt`. Building another branch therefore
never deletes the saved build of an earlier branch; rebuilding the same branch
replaces its older builds beyond the kept count. Older guest outbox directories
are pruned too, whether or not they were published.

```bash
./pipeline/rex-cleanup.sh --dry-run          # show host runs that would go
./pipeline/rex-cleanup.sh                    # keep RETENTION_RUNS=1 overall + 1 per branch
./pipeline/rex-cleanup.sh --keep-per-branch 2   # keep the 2 newest runs of every branch
./pipeline/rex-cleanup.sh --guest --dry-run  # include guest outboxes (VM running)
./pipeline/rex-cleanup.sh --all              # host + guest
```

`--keep-per-branch N` (also `rex-build.sh --keep-per-branch N`, or
`RETENTION_PER_BRANCH` in `config.env`) keeps the newest N published runs of
every branch on top of the newest `RETENTION_RUNS` runs overall. The automatic
retention after a publish uses the same policy. Pinned `keep.txt` ids are always
kept.

Each branch's saved build is linked at
`$HOME/.local/share/m2tw-builds/branches/<branch>` (a `/` in the branch name
becomes `_` in the link name) and listed in `branches/index.tsv`. The links and
the automatic retention are refreshed after every publish and by
`rex-cleanup.sh`.

Pin an extra run by adding its id to `keep.txt`; `rex-cleanup.sh` and the
automatic retention never delete a pinned run.

**Windows guest outbox:** pruned by branch as well. By default the guest keeps
only the newest outbox of the main `2022` branch; other branches' outboxes are
removed after the host has published them (the Linux copy is kept). Control it
with `GUEST_RETENTION_BRANCHES` in `config.env` or `--guest-branches` on
`rex-build.sh`/`rex-cleanup.sh`: `'*'` = one outbox per branch, comma-separated
branches = just those, empty = none.

```bash
./pipeline/rex-cleanup.sh --guest --dry-run --guest-branches 2022
./pipeline/rex-cleanup.sh --all     # host runs + guest outbox (VM running)
```

Set `RETENTION_RUNS` in `pipeline/config.env` if a different per-run default is
wanted (one build per branch is always kept on top of it); set
`RETENTION_PER_BRANCH` (default 1) to keep more runs of every branch. The same
values can be overridden per command with `--keep`/`--keep-per-branch` on
`rex-cleanup.sh` and `--keep-per-branch` on `rex-build.sh`.

## Installing a published build into a game directory

`rex-install-build.sh` detects game installs and installs a published REX/M2EX
package into a local game copy. It **never writes to a Steam library**
(`~/.steam`, `~/.local/share/Steam`, or any path listed in Steam's
`libraryfolders.vdf`), to `/`, or to `$HOME`: those targets are refused with
exit 4. Steam libraries are detection-only. Detection itself is read-only.

```bash
# Read-only detection: Steam libraries + vanilla/patched copies.
./pipeline/rex-install-build.sh detect
./pipeline/rex-install-build.sh detect --json
./pipeline/rex-install-build.sh detect --roots "$HOME/Games,$HOME/Games/13_Latest_Build"

# Preview, then install the newest published REX build into a private copy.
./pipeline/rex-install-build.sh install --game rex --run latest \
    --dir ~/.local/share/m2tw-builds/installs/rex --dry-run
./pipeline/rex-install-build.sh install --game rex --run latest \
    --dir ~/.local/share/m2tw-builds/installs/rex \
    --copy-from "/path/to/vanilla/Rome Total War Gold"

# M2EX build from a specific published run.
./pipeline/rex-install-build.sh install --game m2ex \
    --run 20261103T081617Z-b86a78 --dir "$HOME/Games/M2TW-REX" \
    --copy-from "/path/to/vanilla/Medieval II Total War"

./pipeline/rex-install-build.sh list          # recorded installs
./pipeline/rex-install-build.sh list --json
```

- `--copy-from` refreshes the target from a vanilla copy first (`rsync -a`,
  never deleting extra files), then overlays the package.
- **Free space is checked before writing:** the target filesystem must hold the
  uncompressed package (plus the `--copy-from` tree when used). `--dry-run`
  reports `required_bytes`, `target_free_bytes` and `space_ok`; a real install
  refuses with exit 4 when `space_ok` is false, printing the need/available
  amounts and the filesystem. Override a known-good case (for example an
  existing partial copy) with `M2TW_INSTALL_ALLOW_LOW_SPACE=1`; that override
  never bypasses the Steam library / `/` / `$HOME` refusals. Tests can force a
  size with `M2TW_INSTALL_FAKE_TARGET_FREE_BYTES=N`.
- On Linux the known Windows case collision `data/Animations` is merged into
  `data/animations` (same behaviour as the `tw-normalize-copy` helper); other
  collisions are reported in `normalized`/`other_collisions` and left alone.
- The built exe (`REX.exe` / `M2EX.exe`) and `steam_appid.txt` are verified.
- Each install is recorded atomically in `state/installs.json` under the
  repository root (`REX_WORK_ROOT`), replacing the record for the same game
  directory. `--json` reports run id, branch, commit, file count and
  uncompressed bytes.
- `--force` only bypasses the "target is not an existing game copy" guard; it
  never bypasses the Steam `/` / `$HOME` refusals.
- Exit codes: 0 ok, 2 usage, 3 run/package missing, 4 unsafe target or not
  enough free space, 5 copy failed, 6 extract failed, 7 verify failed.

## Interactive menu / desktop launcher

```bash
./pipeline/rex-menu.sh
./pipeline/rex-menu.sh --status
```

The interactive menu is `pipeline/rex-menu.sh`; `launcher/install.sh` installs the
normal desktop shortcuts for the one-click launcher and Build Manager.

## One-click GitHub launcher ("M2TW Auto-Build (2022)")

The pipeline itself never touches the network: source acquisition is a local
clone, ZIP, or directory.  The one-click host wrapper adds only the fetch step
on top of it:

```text
~/.local/bin/m2tw-latest-build          # the launcher script
~/Desktop/m2tw-autobuild.desktop        # double-click shortcut (also in the app menu)
~/.config/m2tw-latest-build.env        # optional settings
~/.local/state/m2tw-latest-build/      # last-run transcript + launcher lock
```

What a double-click does:

1. preflight (commands, disk, pipeline, VM state, pipeline lock);
2. check GitHub access; when the sign-in is missing or expired, open the
   **M2TW Build Manager** sign-in dialog (GUI-first: `M2TW_GH_LOGIN=gui`, or
   `prompt` on a graphical session) and wait up to `M2TW_GH_GUI_TIMEOUT`
   (default 300 s) for it, then continue — the terminal `gh auth login` is
   only the headless fallback;
3. `git fetch --force` the private repo, then hard-reset the mirror
   `clones/m2tw-2022` to `origin/2022` (the branch is force-pushed
   occasionally, so a merge is not used; local changes in the mirror are
   discarded and listed before the reset);
4. stop early when that exact commit is already published for branch `2022`
   (unless `--force`);
5. run `rex-build.sh --source clones/m2tw-2022 --branch 2022 --config Release
   --target all [--stop]`, then publish as usual;
6. show the package paths and send a desktop notification.

`M2TW_STOP_VM=auto` (default) adds `--stop` only when the VM was not already
running, so a VM session you opened yourself is left alone.

The tool version comes from the `VERSION` file in the tool folder: the
startup banner prints it, `m2tw-latest-build --version` prints it on demand,
and the same version is shown in the M2TW Build Manager window title, About
tab and GitHub tab.

Useful terminal commands:

```bash
m2tw-latest-build                  # same as the double-click
m2tw-latest-build --status         # is there a newer commit? (no build)
m2tw-latest-build --dry-run        # fetch/validate, stop before building
m2tw-latest-build --force          # rebuild even if already published
m2tw-latest-build --branch NAME    # use another branch
m2tw-latest-build --version        # print the tool version
m2tw-latest-build --check-github   # read-only GitHub login/access diagnosis
m2tw-build-manager --github-signin # open the GUI GitHub sign-in dialog
```

### GitHub sign-in (once per user)

The launcher fetches the private `<owner>/<game-repo>` repository over HTTPS with
the system Git; Git authenticates through the GitHub CLI's credential helper
(`credential.https://github.com.helper=!gh auth git-credential`). **The tool
stores no token**, the pipeline and the Windows VM never contact GitHub, and
only the host-side launcher runs `git ls-remote`/`git fetch`, with an account
that can already read the repository. Users sign in **inside the M2TW Build
Manager** — no terminal is needed.

#### In the Build Manager (recommended)

Open **M2TW Build Manager** → **GitHub** tab → **Sign in to GitHub…**, or
start it directly on that dialog:

```bash
m2tw-build-manager --github-signin
```

The dialog has two methods:

1. **Personal access token — always available.**
   - Click **Create token on GitHub**: it opens
     `https://github.com/settings/tokens/new?scopes=repo&description=M2TW%20Build%20Tool`.
   - Keep the `repo` scope (the private repository needs it), create the token
     and copy it.
   - Paste it into the dialog's password field and confirm.
   The GUI validates the token in-process (which account it is, and that the
   account can read `<owner>/<game-repo>`), stores it in the GitHub CLI credential
   store with `gh auth login --with-token` (token on **stdin**), wires the git
   credential helper with `gh auth setup-git` when it is missing, and refreshes
   the status. A token is a password: the dialog masks it, the GUI sends it
   only to GitHub (to check the account and repository access) and to `gh` on
   **stdin**, and it is never written to the tool's files, settings, transcript
   or logs, and never put on a command line (`argv`) or into the environment.
   The dialog does not echo it and the tool keeps no copy.
2. **Browser device-code sign-in — only when the package enables it.** If the
   tool owner/packager configured a public GitHub OAuth App client id
   (`M2TW_GITHUB_CLIENT_ID`, with device flow enabled), the dialog offers a
   one-click sign-in: it shows a short code and opens
   `https://github.com/login/device`; confirm the code there and the dialog
   completes automatically. Without that setting the browser section is shown
   disabled with a one-line explanation — use the token method.

`gh` is still required to store the credential. If it is missing, the dialog
offers **Go to Dependencies tab**; the dependency manager installs it with
apt on Debian/Ubuntu/Mint or pacman on Arch/CachyOS (`gh` → `github-cli`;
`bash launcher/m2tw-deps.sh install` does the same from a terminal). The
GitHub tab also has **Check repository access** (read-only `git ls-remote`
test, with the account/branch/commit or the failure class), **Set up git
credential helper** (runs `gh auth setup-git`) and a manual-steps/SSH
fallback text; see `gui/README.md` for the tab.

Tool owners: to enable the optional browser sign-in, create a GitHub **OAuth
App** (Settings → Developer settings → OAuth Apps) with **device flow
enabled** and set its public client id in `M2TW_GITHUB_CLIENT_ID` (the kit's
environment or `~/.config/m2tw-latest-build.env`). No client secret is needed
or accepted.

#### How the launcher uses the sign-in (GUI-first)

- `M2TW_GH_LOGIN` selects the flow: `gui` opens the Build Manager sign-in
  dialog and waits for it; `prompt` (default) asks once and prefers the GUI on
  a graphical session; `yes`/`no` keep the terminal behaviour (run the
  terminal `gh auth login` without asking / never start a sign-in and print
  the commands).
- On a graphical session (`DISPLAY`/`WAYLAND_DISPLAY` set) with the GUI
  installed, the launcher runs `m2tw-build-manager --github-signin`, polls the
  sign-in state every ~2 s and continues as soon as it succeeds;
  `M2TW_GH_GUI_TIMEOUT` (default 300 seconds) bounds that wait. Headless
  sessions and timeouts fall back to the terminal `gh auth login` hint/flow.
- `m2tw-latest-build --check-github` is read-only and prints the GUI hint when
  the sign-in is missing; `--status` and `--check-github` never need the
  writable build paths.
- The launcher never auto-logs-in when the active account simply lacks
  repository access: sign in with an account that has access (GUI token
  method), or switch the active account afterwards.

Alternative without the GitHub CLI (SSH): sign in once over SSH, then point
the launcher at the SSH URL:

```bash
ssh -T git@github.com          # must greet you as <your-account>
```

Add to `~/.config/m2tw-latest-build.env`:

```bash
M2TW_REPO_URL=git@github.com:<owner>/<game-repo>.git
```

Manual verification commands (CLI/debug users):

```bash
gh auth status
gh api user --jq .login                        # which account is active
gh api repos/<owner>/<game-repo> --jq .full_name    # 404 => that account has no access
GIT_TERMINAL_PROMPT=0 git ls-remote --heads https://github.com/<owner>/<game-repo>.git refs/heads/2022
git config --show-origin --get-all credential.helper
printf 'protocol=https\nhost=github.com\n\n' | git credential fill | sed -n 's/^username=//p'   # username only
```

- Several accounts: `gh auth switch --user <your-account>`, then check
  `gh auth status` again or reopen the GitHub tab.
- Git credential helper missing: the GitHub tab's **Set up git credential
  helper** (or `gh auth setup-git`) wires
  `credential.https://github.com.helper=!gh auth git-credential`; re-run the
  access test afterwards.
- Stale stored credentials (old account, revoked token):
  `printf 'protocol=https\nhost=github.com\n\n' | git credential reject`,
  then sign in again from the **GitHub** tab (or `gh auth login`).

### GitHub access troubleshooting

| Symptom | Fix |
|---|---|
| `gh` is missing — the sign-in dialog points to the **Dependencies** tab, or the dependency check reports `gh` missing | Open the **Dependencies** tab in the Build Manager and install it, or use the distro package: Debian/Ubuntu/Mint `sudo apt install gh`; Arch/CachyOS `sudo pacman -S github-cli` (the package name is `github-cli`, not `gh`). `bash launcher/m2tw-deps.sh install` does the same from a terminal. |
| Launcher says the GitHub sign-in is missing or expired | **M2TW Build Manager** → **GitHub** tab → **Sign in to GitHub…** (direct: `m2tw-build-manager --github-signin`). The launcher opens it for you with `M2TW_GH_LOGIN=gui` (and by default with `prompt` on a graphical session) and waits up to `M2TW_GH_GUI_TIMEOUT` (300 s). |
| The token is rejected, expired or revoked | Create a replacement in the sign-in dialog: **Create token on GitHub**, keep the `repo` scope, paste it again. The tool keeps no copy, so a revoked or expired token must be re-entered; an "insufficient permissions"/403 message means the token was created without the `repo` scope. |
| Signed in, but GitHub says `Repository not found` / `404` for `<owner>/<game-repo>` | A private repository is reported as "not found" to an account without access — this is not a network error. You are signed in as an account that cannot read the repo (or the wrong one): sign in again with an account that has access, or switch the active account afterwards (`gh auth switch --user <your-account>`). |
| Several `gh` accounts and the wrong one is active | `gh auth switch --user <your-account>`, then reopen the **GitHub** tab or run `m2tw-latest-build --check-github`. |
| The browser sign-in button is missing | Expected unless the package has a public OAuth client id configured (`M2TW_GITHUB_CLIENT_ID`): use the personal access token method. |
| No graphical session (headless/SSH host) | The GUI cannot open; the launcher falls back to the terminal `gh auth login`, or run it (and `m2tw-latest-build --check-github`) yourself. |
| Git still asks for a password or uses an old account | **GitHub** tab → **Set up git credential helper** (runs `gh auth setup-git`); from a terminal: `git config --show-origin --get-all credential.helper`, then clear stale entries with `git credential reject` (see above). |
| SSH-only setup | `ssh -T git@github.com` must succeed, then set `M2TW_REPO_URL=git@github.com:<owner>/<game-repo>.git` in `~/.config/m2tw-latest-build.env`. |
| Old kit fails on `$HOME/...` paths | Legacy share kits (before v0.0014/v0.0015) predate the portable paths: reinstall the current package. Never edit the kit's launcher template; the live settings file is `~/.config/m2tw-latest-build.env`. |
| Launcher stops at a writable-path error naming `M2TW_CLONES_DIR` or `M2TW_ARTIFACTS_ROOT` | The launcher now fails fast instead of failing halfway through a build: set those variables to writable directories in `~/.config/m2tw-latest-build.env` (for example `$HOME/.local/share/m2tw-builds/clones` and `$HOME/.local/share/m2tw-builds/artifacts`). |

The writable-path preflight runs before GitHub access and the space plan, so
a missing or read-only clone/artifact location is reported by name there
instead of surfacing later as a build failure; `--status` and `--check-github`
skip the writability requirement because they write nothing.

## Troubleshooting

### VM is already locked / start fails

Usually a stale VirtualBox GUI session after a crash or a shutdown still in
progress.

```bash
VBoxManage showvminfo windows11 --machinereadable | grep VMState
VBoxManage list runningvms
./pipeline/rex-vm.sh start headless
```

Close any VirtualBox GUI still holding the machine, wait a few seconds, then
retry. Do not run the original and the spare clone simultaneously on the same
NAT ports.

### SSH is not ready

```bash
./pipeline/rex-vm.sh status
./pipeline/rex-vm.sh nat-add
./pipeline/rex-vm.sh ssh-ready 180
```

Host key pins live in `~/.ssh/known_hosts_m2tw`; the key is
`~/.ssh/m2tw_vm`.

### `message authentication code incorrect` / connection closed

This has been observed as a transient VirtualBox NAT error on large `scp`
transfers. `rex-build.sh` retries request/bundle/outbox transfers three times.
If it still fails, rerun `rex-status.sh`, ensure only one VM is running, and
retry the build. Published runs are not affected by a failed fetch; guest
outboxes are pruned only after a successful publish.

### Dependency repair (vcpkg, NuGet) and `lua.hpp`

Before compiling, the guest `build.ps1` repairs missing dependencies and logs
what it did:

- **vcpkg:** when the luajit header is missing and `vcpkg.exe` is not
  bootstrapped yet, it runs `bootstrap_vcpkg.bat` with up to **3 attempts, 30 s
  apart** (upstream CI parity), then `vcpkg install --triplet
  x64-windows-static-md` and `vcpkg integrate install` as before. If the
  bootstrap still fails after 3 attempts the run fails with a clear message.
- **NuGet:** when `packages\Microsoft.DXSDK.D3DX.9.29.952.8` is missing, the
  solution(s) being built are restored before building (both for
  `--target all`): `nuget.exe restore <sln>` when `nuget.exe` is available,
  otherwise `msbuild <sln> /t:Restore /p:RestorePackagesConfig=true` (the
  upstream `docs/HOW_COMPILE.md` method; plain `dotnet restore` does not
  restore `packages.config` C++ projects). The run metadata records the method
  as `preflight.restore` (`nuget`, `msbuild` or `skipped`).
- The build then follows the upstream command line: the `NvTriStrip`
  prerequisite into the output tree first, then the full solution build with
  `/m`. On a truly fresh clone the first build may bootstrap vcpkg and need a
  second build (upstream gotcha); a no-change build is cheap, so just rerun.

Manual fallback if a repair still fails: confirm the vcpkg cache has
`luajit\include\lua.hpp` and rerun the guest preflight (or `rex-build.sh` again
after fixing the cache; the repair runs before the next build). The old kit
wrapper's trailing-backslash problem no longer applies: `build.ps1` invokes
MSBuild directly with `VcpkgInstalledDir=<repo>\vcpkg_installed\`.

### Build stops with `error C1083` for `obj\...\unity_*.cpp` (auto-recovered)

MSVC unity-build files are generated into `obj\<solution>\<project>-<Config>\`
when a project starts building. After a large upstream change (for example the
v0.0013 reshuffle of which files land in which unity bucket), the generated
`unity_*.cpp` files can be missing while the compiler is still told to compile
them, so a normal incremental build fails with:

```text
F:\m2tw\obj\romans\ca_libs-Release\unity_XXXX.cpp(1,1): error C1083:
  Cannot open source file: '...\unity_XXXX.cpp': No such file or directory
```

The guest build engine recovers automatically on a failed full solution build:

1. it scans the build log for a unity `C1083` (`error C1083:` or
   `Cannot open source file:` mentioning `unity_*.cpp`);
2. it parses the affected `obj\<solution>\<project>-<Config>` directories and
   deletes **only** directories validated underneath `<repo>\obj\<solution>\`;
   if the marker matches but no project directory can be parsed, it deletes the
   whole `<repo>\obj\<solution>` directory instead;
3. it retries the full solution build, at most **2 recovery attempts per
   solution**, logging `unity recovery: attempt N, removed <dirs>` for every
   cleanup. If the build still fails, the run fails with exit code 7 as before.

The recovery is recorded additively in the run's guest `manifest.json` /
`result.json` under `build.solutions[]` (each solution's
`unity_recovery_attempts`) and `build.unity_recovery[]` (`attempt`,
`solution`, `removed_dirs`), plus the total wall clock `build.seconds`. The
first failure stays in the run log, so it is visible whether recovery fired.

No manual action is needed for the normal reshuffle case. If a build fails
outside the guest engine's recovery path, the manual fix is still to delete the
affected project object directory on the guest (a second full build after that
is incremental again):

```bash
./pipeline/rex-vm.sh ssh -- cmd /c "rmdir /s /q F:\m2tw\obj\romans\ca_libs-Release"
```

For a large reshuffle, delete the whole `obj` tree instead (this forces a full
clean rebuild, 40–90 min):

```bash
./pipeline/rex-vm.sh ssh -- cmd /c "rmdir /s /q F:\m2tw\obj\romans"
```

### Verification fails after a successful build

- Commit stamp: the binary carries the 8-character short hash; Stage 4 checks
  that first and accepts the 12-character form too.
- Source data: Stage 4 checks that every file in `data_rtw`/`data_m2tw` exists
  in the archive, rather than comparing a partial `data/` count.
- The run is not published if verification fails. The existing guest outbox can
  be fetched for inspection; see the run log.

### Disk space

```bash
df -h $HOME
./pipeline/rex-status.sh
./pipeline/rex-cleanup.sh --dry-run
```

The build volume is `F:` in the guest. Do not let the guest or host fill; clean
old runs before a new build. The clean builder clone intentionally has no build
outputs.

### Retail build / `.xdb`

Retail packages should contain `REX.xdb` and `M2EX.xdb`; Stage 4 fails Retail
verification if either is missing. Signing is optional/network-certificate
dependent; a missing certificate is a warning, not a Stage 4 failure.

### Fresh Windows machine

Use `pipeline/guest/provision-and-build.ps1` (and `build.ps1` next to it) or
`pipeline/rex-provision-build.sh` for an already-reachable VM. See
`PROVISION-BUILD.md`.

## Exit codes for `rex-build.sh`

| Code | Meaning |
|---:|---|
| 0 | success or up-to-date |
| 2 | usage |
| 3 | preflight/doctor |
| 4 | source import |
| 5 | VM/SSH |
| 6 | bundle transfer/apply |
| 7 | build |
| 8 | artifact verification/fetch |
| 9 | publish |
| 75 | another run holds the lock |
