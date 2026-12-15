# START HERE — REX/M2EX build tool

New to this tool? This page tells you which package you have, how to get it running in a
few minutes, and what to read next (in order). Paths are relative to the package/repository
root. For the 30-second version see `TLDR.md`; the package's own quick start is in
`SHARE-README.md`.

## 1. Which package do you have?

| You were given… | Runs on | Needs | Section |
| --- | --- | --- | --- |
| `m2tw-build-tool-linux-…` | Linux host | VirtualBox Windows 11 build VM (the one-click setup offers the recommended VirtualBox install plus an assisted or guided Windows-VM setup with the full space requirements — `launcher/VM-SETUP.md`), key-only SSH, GitHub CLI (`gh`) installed and signed in with read access to the private `<owner>/<game-repo>` repo (the one-time sign-in is done in the Build Manager's GitHub tab — no terminal needed) | §2 |
| `m2tw-build-tool-windows-…` | Windows 10/11 x64 | Admin rights, internet, and Git + access to the private `<owner>/<game-repo>` repo for the default branch-2022 build (or supply your own source zip/folder, or a local clone); no VM, no SSH, no Linux | §3 |

If you cloned the git repository instead of receiving a package, use the same sections by
platform; everything is in the repository root.

## 2. Linux package — first run (about 10 minutes)

1. Unpack somewhere permanent — the desktop shortcuts link into that folder, so do not move it
   afterwards (re-run `launcher/install.sh` if you do).
2. **Double-click `M2TW Auto Builder Setup and Start - Shortcut.desktop`**. It is portable and
   works wherever the package is unpacked. It installs the two shortcuts and the settings
   file, checks/offers the missing host tools (including the GitHub CLI `gh`), showing the
   download + installed size and asking first; with your permission it then checks the Windows
   build virtual machine (detects VirtualBox/VMware/KVM/libvirt/GNOME Boxes), offers the
   recommended VirtualBox install, and offers either an assisted Windows-VM setup or a guided
   walk-through (with the requirements including the free disk space); finally it offers to
   open the Build Manager. Choose "Allow Launching" if the file manager asks once.
   `SETUP-AND-START.sh` does the same if run directly (`bash SETUP-AND-START.sh` — useful if
   your file manager opens `.sh` files in an editor). No file-manager settings are changed.
3. If double-click is blocked, do the same manually: `bash launcher/install.sh`, then
   `bash launcher/m2tw-deps.sh check` → `plan` → `install`, then
   `bash launcher/m2tw-vm-setup.sh setup` for the Windows VM, then
   `~/.local/bin/m2tw-build-manager`.
4. **Windows build VM (with your permission).** The build runs inside a Windows 11 VM, so the
   tool needs VirtualBox and a Windows VM with key-only SSH. The setup/wizard asks before it
   looks at anything: it reports the VM managers it found, offers to install VirtualBox
   (recommended) if none is present, and then offers to create the VM shell and walk you
   through the Windows 11 install + provisioning, or to guide you through doing it manually.
   The VM must already exist and be reachable for the pipeline to start its Windows guest.
   Requirements are listed before anything happens — roughly 80-100 GiB free disk for the VM,
   ISO and growth, 8-12 GiB RAM for the VM (16+ GiB on the host recommended) and about
   9 GiB download / 23 GiB installed for the Visual Studio prerequisites inside the VM.
   Guide: `launcher/VM-SETUP.md`; read-only diagnosis: `launcher/m2tw-vm-setup.sh check` or
   `m2tw-latest-build --vm-check`; re-run the wizard any time with
   `launcher/m2tw-vm-setup.sh setup` (or `m2tw-latest-build --vm-setup`). The tool never
   downloads Windows and never starts/installs the VM for you.
5. **One-time GitHub sign-in — all inside the Build Manager (no terminal needed).** Builds
   fetch the source from the private `<owner>/<game-repo>` repository, so sign in once with a
   GitHub account that can read it:
   - open **M2TW Build Manager** → **GitHub** tab → **Sign in to GitHub…** (or run
     `m2tw-build-manager --github-signin` to open on that tab with the dialog ready);
   - **personal access token (always available):** click **Create token on GitHub** (opens
     `https://github.com/settings/tokens/new?scopes=repo&description=M2TW%20Build%20Tool`),
     keep the `repo` scope, copy the token and paste it into the dialog's password field. The
     GUI checks the account and repository access, then stores the credential through the
     GitHub CLI (`gh auth login --with-token`, plus `gh auth setup-git` if the git helper
     is missing); the tool itself never keeps or logs the token;
   - **browser sign-in (only when the package enables it):** if a public GitHub OAuth app is
     configured (`M2TW_GITHUB_CLIENT_ID`), one click shows a code and opens
     `github.com/login/device` for device-code sign-in.
   The GitHub CLI `gh` must be installed to store the credential — the dependency check/
   install covers it (Debian/Ubuntu `sudo apt install gh`; Arch/CachyOS
   `sudo pacman -S github-cli`, the package is `github-cli`, not `gh`) and the dialog points
   to the **Dependencies** tab when it is missing. Command-line/headless users can still use
   `gh auth login` and diagnose with `m2tw-latest-build --check-github` (read-only); the SSH
   alternative also remains (`M2TW_REPO_URL=git@github.com:<owner>/<game-repo>.git` in
   `~/.config/m2tw-latest-build.env` after `ssh -T git@github.com` succeeds). Troubleshooting:
   `pipeline/RUNBOOK.md` §"One-click GitHub launcher".
6. In **M2TW Build Manager**: on the **Dependencies** tab let it fix anything missing, then on
   **Build**: tick branches, pick the build config (`Fast`, `Debug`, `Release`, `Bench`,
   `Retail`) and target, press **Dry run** first, then **Build**.
   The space panel tells you before a build whether it will fit.
   Want to work on a **local branch**? The **Branches** tab (v0.0027) creates a
   local branch from a base, optionally auto-merges selected local/remote branches
   into the new branch in one step (v0.0028), and auto-merges branches into an
   existing local branch. Local create/merge never push; a merge with a conflict is
   cancelled with the target left unchanged (a failed create+merge creates no branch).
   Local branches then appear on the Build tab.
   Since v0.0029 the same tab (GUI 1.6) can also perform **explicit remote writes** —
   upload a local branch, create a remote branch (create + push), and merge remote
   branches into a remote branch. Every remote write is confirmed, fast-forward only and
   never force-pushed; a conflict or failed push leaves the remote unchanged. Terminal
   equivalents: `m2tw-latest-build --branch-list`,
   `--create-branch NAME [--from BASE] [--merge SOURCE ...] [--push]`,
   `--merge-into TARGET --merge SOURCE ...`, `--push-branch NAME`,
   `--merge-remote TARGET --merge SOURCE ...`. Details: `README.md` §"Local branches:
   create and auto-merge" and §"Remote branch operations (v0.0029)".
   Since v0.0030 (GUI 1.7) the Branches tab also shows **branch descriptions**: the
   automatic commit summary and an editable local note (the note stays local — nothing is
   pushed), an optional `.github/branch-description.md` committed on the branch, and
   GitHub PR info plus a `Branch-Description:` PR-body line when `gh` is available. Select
   a branch and press **Edit local description...** / **Edit remote description...**;
   terminal: `--set-branch-description NAME TEXT` / `--set-remote-branch-description NAME
   TEXT` (empty clears). Details: `README.md` §"Branch descriptions (v0.0030)".
7. **Games** tab: detect game folders and (optionally) install finished builds automatically.
   **"Per-branch install folders (auto-install)"** lets each built branch go to its own REX/M2EX
   game folder after every build (settings keys `M2TW_BRANCH_REX_DIRS` /
   `M2TW_BRANCH_M2EX_DIRS`); Steam libraries stay read-only.
8. Settings live in the GUI tabs and in `~/.config/m2tw-latest-build.env` (every key is
   documented and commented); VM/SSH paths live in `pipeline/config.env`.

The tool version is shown by the launcher startup banner and by
`m2tw-latest-build --version`, and in the M2TW Build Manager window title, About tab and
GitHub tab; the package's `VERSION` file contains it too.

Read next (in order): `gui/README.md` → `launcher/VM-SETUP.md` → `pipeline/RUNBOOK.md` →
`README.md` §"Space budget" and §"Safety and privacy".

## 3. Windows-only package — first run

1. Unpack on the Windows PC; keep `windows\` next to `pipeline\` (the manager finds the build
   engine relative to itself).
2. Double-click `windows\M2TW-Build-Manager.cmd` and accept the UAC prompt (it self-elevates).
3. **Dependencies** tab: review missing prerequisites and the approximate download/installed
   sizes. Before the first Visual Studio install the tool asks for a **Visual Studio profile** —
   **Minimal build-only** (recommended; quicker and closer to the configuration the build has
   been checked with) or **Repository README parity** (Insiders channel plus the full workload
   list asked for by the m2tw repository README: much bigger download/install, intended for
   people who also work on the code in the IDE). Then **Install missing**. The optional
   **GitHub Desktop** row can be installed separately; it is not needed for a build.
4. **Build** tab: the default source is **git branch `2022`** and every Build first fetches the
   newest commit of that branch from the private repository (Git + access required). A zip file,
   an extracted folder, or your own local clone are selectable alternatives; a local clone is
   never updated by the tool. Choose one of the same five configs (`Fast`, `Debug`, `Release`,
   `Bench`, `Retail`) and the target; press **Build** and watch the log.
   **Storage** controls how many build outputs are kept; **Games** detects game folders and
   installs a finished build into a managed copy of your choice (Steam folders are read-only).
5. **Branches** tab (v0.0028): create a local branch from a local or remote base — optionally
   auto-merging local/remote branches into it in one step — or auto-merge branches into an
   existing local branch. Everything stays in the tool-managed branch repository
   (`BranchRepoPath`, default `F:\m2tw-branches`); local create/merge never push. A conflict
   cancels the whole operation (no new branch is created / the target is unchanged). Local branches are
   listed on the Build tab and built from the branch repository; remote branches remain the
   default source.
   Since v0.0029 (manager 1.2.0) the tab also has **explicit, confirmed remote writes**:
   upload a selected local branch, create a remote branch (create + push), and merge remote
   branches into a remote branch. They are fast-forward only, never force-pushed, push only
   the named branch to the configured remote repository (`SourceRepoUrl` — change the Build
   tab's Repository URL to push elsewhere), and a conflict or failed push leaves the remote
   unchanged and restores/removes the local target. Details:
   `windows\README.md` §"Remote branch operations".
   Since v0.0030 (manager 1.3.0) the lists show **branch descriptions** — the automatic
   commit summary, a local-only note you can edit with **Edit local description...** /
   **Edit remote description...**, an optional `.github/branch-description.md` committed on
   the branch, and GitHub PR info / a `Branch-Description:` PR-body marker when `gh` is
   available. Press **Refresh branches** to update them (it can take a few seconds on a big
   repository). Details: `windows\README.md` §"Branch descriptions".

Read next (in order): `windows\README.md` → `pipeline\PROVISION-BUILD.md`.

## 4. What to read after you are running (in order)

1. `README.md` — project layout, space budget, safety.
2. `launcher/VM-SETUP.md` — how to install VirtualBox and set up the Windows build VM
   (requirements, space, assisted and manual routes).
3. `pipeline/RUNBOOK.md` — the operations manual: first checks, normal build, installing a
   published build into a game directory, troubleshooting, exit codes.
4. `build-guide/BUILD-GUIDE.md` — manual fallback build if the automation cannot run
   (upstream-aligned: full config matrix, build times, troubleshooting).
5. `pipeline/PROVISION-BUILD.md` — provisioning a fresh Windows machine.
6. `docs/windows-auto-build-guide-es.md` — Spanish handout for building on a standalone
   Windows machine.
7. `VERSIONING.md` — version scheme (`v0.NNNN`), tags, restoring an older version.

Skip at first: `PLAN.md`, `pipeline/rex-build.sh`, `pipeline/tests/` — those are contributor and
implementation material.

## 5. Safety notes

- Steam libraries are detection-only/read-only; the installer refuses them as targets. Builds
  are installed into managed copies or a directory you explicitly choose.
- The tool estimates the space needed to download prerequisites and build the requested
  branches/config/target and warns (or refuses) before starting if it will not fit.
- No game source, built packages, VM images, SSH keys or logs are included. Supply your own
  licensed source and your own machine/VM.
- **Privacy-clean by design:** the package contains no personal data — no usernames,
  home-directory paths, e-mail addresses, credentials, keys or logs. Desktop entries are
  rendered for the current user at install time, so the package can be handed on as-is.
- **Free to share, non-commercial:** this is free fan content for Total War modding. Copy it and
  pass it on at no charge, but don't sell it or charge money for it (or paid access to it). Anyone
  who uses it in their own work must keep the same license (CC BY-NC-SA 4.0 plus the
  source-availability requirement), and software that includes it must stay open source. Keep
  `LICENSE.md` with any copy you share — see it for the full terms.
