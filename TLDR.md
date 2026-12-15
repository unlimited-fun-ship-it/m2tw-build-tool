# REX/M2EX build tool — TL;DR

Use the package you were given; both bundles describe themselves in `SHARE-README.md`.

## Linux package (needs a Windows build VM)

**Double-click `M2TW Auto Builder Setup and Start - Shortcut.desktop`** (it is portable and
works wherever you unzip the package): it installs the shortcuts, checks/offers missing
requirements (with sizes), and — with your permission — checks the Windows build virtual
machine, offers to install VirtualBox and offers to create or guide you through a Windows VM
(including the disk-space requirements), then offers to open the Build Manager. If the file
manager asks once, choose **Allow Launching**. If you prefer the script: `SETUP-AND-START.sh`
does the same (run `bash SETUP-AND-START.sh` if your file manager opens `.sh` files in an
editor).

Manual equivalent:

```bash
cd /path/to/m2tw-build-tool-linux-*/
bash launcher/install.sh                  # installs the two desktop shortcuts
bash launcher/m2tw-deps.sh check          # what is missing on this host
bash launcher/m2tw-deps.sh plan           # + download/installed size estimate
bash launcher/m2tw-deps.sh install        # asks first, then installs
bash launcher/m2tw-vm-setup.sh setup      # checks/offers the Windows build VM (guide: launcher/VM-SETUP.md)
```

Then open **M2TW Build Manager** from the menu/Desktop (or run
`~/.local/bin/m2tw-build-manager`): pick branches · config · target → **Dry run** → **Build**.
**Before the first build, do the one-time GitHub sign-in in the Build Manager's GitHub tab**
(see "Both cases" below) — the launcher fetches the source from the private repository.
Read next: `gui/README.md`, `launcher/VM-SETUP.md`, then `pipeline/RUNBOOK.md`.

**Local branches (Linux, v0.0027; one-step create+merge in v0.0028; remote writes in
v0.0029; descriptions in v0.0030):** branch creation/merging was not in the tool before. The Build Manager's
**Branches** tab creates a local branch from a local/remote base — optionally
auto-merging selected branches into the new branch in one step — and auto-merges branches
into an existing local branch (`--create-branch NAME [--from BASE] [--merge SOURCE ...]`,
`--merge-into TARGET --merge SOURCE ...`, `--branch-list [--json]` on the command line).
Local create/merge never push, and a conflict cancels the operation: the target is left
unchanged, and a failed create+merge creates no branch. Local branches can be built like
any other branch (`--branch NAME`). Since v0.0029 the tab can also do **explicit remote
writes** — upload a local branch, create a remote branch and merge remote branches into a
remote branch (`--push-branch NAME`, `--create-branch ... --push`,
`--merge-remote TARGET --merge SOURCE ...`): every write is confirmed, fast-forward only,
never force-pushed, and only the configured remote repository is used. Since v0.0030 the
Branches tab (GUI 1.7) also shows **branch descriptions** — automatic commit summary, an
editable local note (local only; nothing pushed), an optional `.github/branch-description.md`
committed on the branch, and GitHub PR info / a `Branch-Description:` PR-body line when
`gh` is available (`--set-branch-description` / `--set-remote-branch-description` on the
command line; empty clears). Details in `README.md` §"Local branches: create and
auto-merge", §"Remote branch operations (v0.0029)" and §"Branch descriptions (v0.0030)".

## Windows-only package (no VM, no Linux)

1. Unpack on the Windows PC — keep `windows\` next to `pipeline\`.
2. Double-click `windows\M2TW-Build-Manager.cmd` (accept the UAC prompt).
3. **Dependencies** tab → review what is missing and the download/installed size. Before the
   first Visual Studio install the tool asks which **Visual Studio profile** to use:
   **Minimal build-only** (recommended: quicker, the configuration the build has been checked
   with) or **Repository README parity** (Insiders channel plus the full workload list asked for
   by the m2tw repository README; much bigger download and install time). → **Install missing**.
   **GitHub Desktop** is offered there as an optional install (never required for a build).
4. **Build** tab → config and target → **Build**. By default the source is the **git branch
   `2022`** and the manager fetches the newest commit of it before every build; a zip file, an
   extracted folder, or your own local clone (which the tool never updates) are also available.
   **Storage** tab = retention; **Games** tab = install a finished build.
5. **Branches** tab (v0.0028) → create a local branch from a local/remote base (optionally
   auto-merging local/remote branches into it in one step) or merge branches into an
   existing local branch. Local create/merge never push; a conflict cancels the whole
   operation (no new branch / target unchanged). Local branches are listed on the Build
   tab and built from the tool-managed branch repository (`BranchRepoPath`, default
   `F:\m2tw-branches`); remote branches remain the default source.
   Since v0.0029 (manager 1.2.0) the tab also offers **explicit, confirmed remote writes**:
   push a selected local branch, create a remote branch (create + push), and merge remote
   branches into a remote branch — fast-forward only, never force-pushed, only the named
   branch, only the configured remote (`SourceRepoUrl`); a conflict or failed push leaves
   the remote unchanged and restores/removes the local target.
   Since v0.0030 (manager 1.3.0) the lists show **branch descriptions** (automatic commit
   summary, a local-only note you edit with **Edit local description...** / **Edit remote
   description...**, an optional `.github/branch-description.md`, and GitHub PR info when
   `gh` is available); **Refresh branches** updates them (can take a few seconds on a big
   repository). Descriptions are optional and never block branch actions.
   Read next: `windows\README.md`, then `pipeline\PROVISION-BUILD.md`.

## Both cases

- **One-time GitHub sign-in (no terminal needed):** the source comes from the private
  `<owner>/<game-repo>` repo, so each user needs a GitHub account with read access. **Linux
  package:** open **M2TW Build Manager** → **GitHub** tab → **Sign in to GitHub…** (direct:
  `m2tw-build-manager --github-signin`). The always-available method is a **personal access
  token** with `repo` scope — the dialog's **Create token on GitHub** button opens
  `https://github.com/settings/tokens/new?scopes=repo&description=M2TW%20Build%20Tool`; paste
  the token into the password field and the GUI validates and stores it (the tool keeps no
  token). When the package enables it (`M2TW_GITHUB_CLIENT_ID`), a one-click **browser
  sign-in** is offered instead. `gh` must be installed to store the credential (the dependency
  check/install covers it: `sudo apt install gh` / Arch `sudo pacman -S github-cli`).
  CLI/headless users: `gh auth login` + `m2tw-latest-build --check-github`; SSH alternative:
  `M2TW_REPO_URL=git@github.com:<owner>/<game-repo>.git` in `~/.config/m2tw-latest-build.env`
  after `ssh -T git@github.com` succeeds. **Windows package:** sign in once in a normal
  terminal (`gh auth login` or Git Credential Manager) with an account that has access.
  Troubleshooting: `pipeline/RUNBOOK.md`.
- **Tool version:** `VERSION` in the package root; the Linux package also shows it in the
  launcher startup banner / `m2tw-latest-build --version` and in the M2TW Build Manager
  window title, About tab and GitHub tab.
- **Smoke-test that an installed build loads (opt-in, off by default):** Linux
  `m2tw-latest-build --test-all` (needs Steam running, Proton and Xvfb; the tests use a
  private virtual display) or Windows `windows\M2TW-Build-Manager.cmd -TestAll` (needs Steam
  running) load the main menu, a campaign and a battle for REX/M2EX and print PASS/FAIL.
  `--test-menu|--test-campaign|--test-battle` and `--test-game rex|m2ex|both` (Linux) or
  `-TestMenu`/`-TestCampaign`/`-TestBattle` and `-TestGame` (Windows) narrow it. **Linux GUI:
  M2TW Build Manager -> Headless Tests** switches the tests on and chooses the games/tests;
  with it enabled the Auto Builder runs them after a successful build that installed the build
  into a game folder (a failure only warns). Details in `README.md`.
- **Windows build VM (Linux package):** builds compile inside a Windows 11 VirtualBox VM. You
  need VirtualBox and a Windows 11 VM (the tool **never downloads Windows** — you supply your
  own ISO/licence). The setup and `m2tw-latest-build --vm-setup` ask first, list what they
  find (VirtualBox, VMware, KVM/QEMU/libvirt, GNOME Boxes), offer the recommended VirtualBox
  install, and then either create the VM shell + walk you through the Windows install and
  provisioning or guide you through doing it by hand. Expect roughly **80-100 GiB free disk**
  for the VM/ISO/space to grow, 8-12 GiB RAM for the VM (16+ GiB on the host recommended) and
  ~9 GiB download / ~23 GiB installed for the Visual Studio build prerequisites inside the VM;
  full details and exact steps: `launcher/VM-SETUP.md`. Read-only diagnosis:
  `m2tw-latest-build --vm-check`.
- **Per-branch install folders (Linux package):** by default a finished build can be installed
  automatically after each build (Games tab, "Install the newest build…"). With several
  branches, **Games tab → "Per-branch install folders (auto-install)"** (settings keys
  `M2TW_BRANCH_REX_DIRS` / `M2TW_BRANCH_M2EX_DIRS`) lets each branch be installed into its own
  REX/M2EX game folder after every successful build of that branch — e.g. the release branch in
  one folder and a feature branch in another. Those entries work even with the global
  auto-install toggle off; Steam libraries are never written.
- Build configs: **Fast · Debug · Release · Bench · Retail** (default **Release**). `Retail`
  ships; `Debug`/`Release`/`Retail` are packaged as `.7z` by the repo's `build.py`, while
  `Fast`/`Bench` are dev configs the tool packages as `.zip` with its native packager.
- Missing-tool and disk-space checks run before anything is downloaded or built; the tool tells
  you what it needs and refuses/warns early instead of failing halfway.
- Steam libraries are read-only for installs; builds go to managed copies or a directory you choose.
- Nothing private ships with the tool (no source, builds, VM images, SSH keys or logs) — supply
  your own licensed source and machine.
- **Free to share:** the tool has no personal data in it and may be copied and passed on for
  free. Anyone who uses it must keep these same terms (CC BY-NC-SA 4.0 plus the source-availability
  requirement), software that includes it must stay open source, and nobody may sell it or charge
  money for it; keep `LICENSE.md` with any copy.

More detail: `START-HERE.md` → `README.md` → your platform's README.
