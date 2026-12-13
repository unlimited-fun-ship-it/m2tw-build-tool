#!/usr/bin/env bash
# make-share-kit.sh - build shareable distribution kits from this checkout.
#
# Two flavours are produced from the tracked tool tree (never from runtime data):
#   linux   - REX/M2EX build tool for a Linux host: launcher (one-click desktop
#             shortcuts + configuration GUI), pipeline, build guide, docs.
#   windows - Windows-only tool: no VM, no SSH; WinForms build manager plus the
#             Windows build engine it drives (provision-and-build.ps1/build.ps1).
#
# Each kit is a staging directory with SHARE-README.md, LICENSE.md,
# MANIFEST.json and SHA256SUMS, optionally packed as .tar.gz + .zip under
# dist/. It never copies game source, built packages, VM images, SSH keys,
# logs, state, bundles or local overrides. The kits are privacy-audited and portable: tracked defaults
# already use $HOME/XDG locations, so a kit runs from wherever it is unpacked.
#
# Usage: pipeline/make-share-kit.sh [--flavor linux|windows|all] [--out DIR]
#                                  [--version VERSION] [--no-archive] [--dry-run]

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
ROOT=$(cd -- "$SCRIPT_DIR/.." >/dev/null 2>&1 && pwd -P)
OUT_ROOT="$ROOT/dist"
FLAVORS="all"
ARCHIVE=1
DRY_RUN=0
VERSION=""
DATE=$(date -u +%Y%m%d)

usage() {
    cat <<EOF
Usage: $(basename -- "$0") [options]
  --flavor linux|windows|all  which kit(s) to build (default: $FLAVORS)
  --out DIR                   parent directory for kits (default: $OUT_ROOT)
  --version VERSION           version label (default: the root VERSION file,
                              then git describe --tags)
  --no-archive                create staging dirs + checksums only
  --dry-run                   print what would be created; change nothing
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --flavor) FLAVORS=${2:?--flavor needs a value}; shift 2 ;;
        --out) OUT_ROOT=${2:?--out needs a directory}; shift 2 ;;
        --version) VERSION=${2:?--version needs a value}; shift 2 ;;
        --no-archive) ARCHIVE=0; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

case "$FLAVORS" in
    linux|windows|all) ;;
    *) echo "invalid --flavor: $FLAVORS (use linux, windows or all)" >&2; exit 2 ;;
esac

if [ -z "$VERSION" ]; then
    # The root VERSION file is the tool's single source of truth and is shipped
    # in every kit; fall back to git only for odd checkouts that lack it.
    if [ -r "$ROOT/VERSION" ]; then
        VERSION=$(head -n 1 "$ROOT/VERSION" 2>/dev/null | tr -d '[:space:]' || true)
    fi
    if [ -z "$VERSION" ]; then
        VERSION=$(git -C "$ROOT" describe --tags --always 2>/dev/null || true)
    fi
    [ -n "$VERSION" ] || VERSION="unknown"
fi

fail() { echo "make-share-kit: $*" >&2; exit 3; }

copy_file() { # copy_file REL
    local rel=$1
    [ -f "$ROOT/$rel" ] || fail "missing required file: $rel"
    [ "$DRY_RUN" -eq 1 ] && return 0
    mkdir -p -- "$STAGE/$(dirname -- "$rel")"
    cp -a -- "$ROOT/$rel" "$STAGE/$rel"
}

copy_dir() { # copy_dir REL — copy a tracked tool directory, no caches/runtime
    local rel=$1
    [ -d "$ROOT/$rel" ] || fail "missing required directory: $rel"
    [ "$DRY_RUN" -eq 1 ] && return 0
    mkdir -p -- "$STAGE/$rel"
    rsync -a \
        --exclude '__pycache__' --exclude '*.pyc' --exclude '.pytest_cache' \
        --exclude '*.log' --exclude 'state/' --exclude 'logs/' --exclude '.git/' \
        --exclude 'config.local.env' \
        --exclude 'make-share-kit.sh' \
        -- "$ROOT/$rel/" "$STAGE/$rel/"
}

sanitize_linux_kit() {
    # A kit must run from wherever it is unpacked. The source config.env already
    # uses portable $HOME/XDG defaults, so only drop the repo-only optional menu
    # launcher (its Exec= is path-specific) and add a short portability note.
    rm -f -- "$STAGE/pipeline/m2tw-pipeline.desktop"
    python3 - "$STAGE/README.md" <<'PY'
import sys

path = sys.argv[1]
note = (
    "> **Share-kit note:** this kit is portable. The launcher resolves the\n"
    "> pipeline from the folder you unpacked, and published builds default to\n"
    "> `$HOME/.local/share/m2tw-builds`. See `SHARE-README.md` for the kit defaults.\n"
)
with open(path, encoding='utf-8') as fh:
    text = fh.read()
heading, sep, rest = text.partition('\n')
if not heading.startswith('# '):
    raise SystemExit('make-share-kit: unexpected README heading')
text = heading + '\n\n' + note + '\n' + rest.lstrip('\n')
with open(path, 'w', encoding='utf-8') as fh:
    fh.write(text)
PY
    # A kit must never reference a build-host filesystem location. Runtime files
    # (shell/python/env/json/desktop entries) are scanned; docs and fixtures may
    # discuss paths generically.
    python3 - "$STAGE" <<'PY'
import os
import sys

stage = sys.argv[1]
runtime_prefixes = ('launcher/', 'pipeline/', 'gui/')
runtime_suffixes = ('.sh', '.py', '.env', '.json', '.desktop', '.cmd', '.ps1', '.nut')
skip_suffixes = ('.md', '.pyc')
skip_dirs = {'tests', '__pycache__', '.git'}
skip_names = {'make-share-kit.sh'}  # builder-side release tool, not in kits
bad = ('/' + 'mnt/', '/' + 'home/')
offenders = []
for root, dirs, names in os.walk(stage):
    dirs[:] = [d for d in dirs if d not in skip_dirs]
    for name in names:
        if name in skip_names:
            continue
        rel = os.path.relpath(os.path.join(root, name), stage)
        if name.endswith(skip_suffixes):
            continue
        in_runtime_dir = rel.startswith(runtime_prefixes)
        if not in_runtime_dir and (os.sep in rel or not name.endswith(runtime_suffixes)):
            continue
        try:
            with open(os.path.join(root, name), encoding='utf-8', errors='replace') as fh:
                text = fh.read()
        except OSError:
            continue
        if any(token in text for token in bad):
            offenders.append(rel)
if offenders:
    sys.exit('make-share-kit: staged runtime files still contain a build-host path: '
             + ', '.join(sorted(offenders)))
PY
}

write_manifest() { # write_manifest DESCRIPTION NAME
    python3 - "$STAGE" "$1" "$2" "$VERSION" <<'PY'
import datetime
import hashlib
import json
import os
import sys

stage, description, name, version = sys.argv[1:5]
files = []
for root, dirs, names in os.walk(stage):
    dirs.sort()
    for n in sorted(names):
        p = os.path.join(root, n)
        rel = os.path.relpath(p, stage)
        if rel in ('SHA256SUMS', 'MANIFEST.json'):
            continue
        h = hashlib.sha256(open(p, 'rb').read()).hexdigest()
        files.append({'path': rel, 'size': os.path.getsize(p), 'sha256': h})
manifest = {
    'schema': 2,
    'name': name,
    'tool_version': version,
    'description': description,
    'created_utc': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
    'file_count': len(files),
    'files': files,
}
with open(os.path.join(stage, 'MANIFEST.json'), 'w', encoding='utf-8') as fh:
    json.dump(manifest, fh, indent=2, sort_keys=True)
with open(os.path.join(stage, 'SHA256SUMS'), 'w', encoding='utf-8') as fh:
    for item in files:
        fh.write("%s  %s\n" % (item['sha256'], item['path']))
PY
}

write_linux_share_readme() {
    cat > "$STAGE/SHARE-README.md" <<MD
# REX/M2EX build tool — Linux share package

Complete Linux-host copy of the REX/M2EX build tool, version **${VERSION}**
(packed ${DATE}): the one-click **M2TW Auto-Build (2022)** shortcut, the
**M2TW Build Manager** configuration GUI, and the host/guest build pipeline
behind them.

The tool version is also shown in obvious places: the launcher window title and
startup banner, \`m2tw-latest-build --version\`, the Build Manager's window title,
About tab and GitHub tab, and this kit's \`VERSION\` file.

**New here?** Read \`TLDR.md\` first (30 seconds), then \`START-HERE.md\` (one page with
the package-aware reading order); this file is the package's quick start.

## Included

| Path | What it is |
| --- | --- |
| \`launcher/\` | one-click launcher, desktop-entry templates, icon, install.sh, settings template, VM setup wizard |
| \`launcher/m2tw-deps.sh\` | dependency checker/installer for this host: missing packages + download/installed size, then installs with apt (Debian/Ubuntu/Mint) or pacman (Arch/CachyOS) |
| \`launcher/m2tw-vm-setup.sh\`, \`launcher/VM-SETUP.md\` | Windows build VM helper + guide: read-only detection of VirtualBox/VMware/KVM/libvirt/GNOME Boxes and the build VM, requirements + free-space plan, consent-based VirtualBox install offer, VirtualBox VM-shell creation or guided manual setup (never downloads Windows, never starts a VM) |
| \`gui/\` | PyQt5 configuration GUI: branches to build, per-branch retention, build config,target (REX/M2EX/both), per-branch auto-install folders, game-dir detection, in-window GitHub sign-in (no terminal) and managed-copy installation |
| \`pipeline/\` | host pipeline + Windows-guest scripts (import, VM/SSH, build, verify, publish, retention, cleanup, tests, install-to-game) |
| \`build-guide/\` | manual Windows-VM build recipe (fallback) |
| \`docs/\` | Spanish handout for building on a standalone Windows machine |
| \`TLDR.md\`, \`START-HERE.md\` | 30-second and one-page newcomer guides (reading order) |
| \`SETUP-AND-START.sh\` | one double-click setup: installs shortcuts, checks/offers requirements (with sizes), offers the Windows build VM setup (with sizes and space requirements), opens the Build Manager |
| \`M2TW Auto Builder Setup and Start - Shortcut.desktop\` | portable double-click launcher for the setup (works wherever the package is unpacked) |
| \`README.md\`, \`PLAN.md\`, \`VERSIONING.md\` | pipeline overview, plan, tool versioning |
| \`LICENSE.md\` | license and distribution terms (CC BY-NC-SA 4.0 + source availability: share-alike, open source, no charge; keep it with copies) |
| \`VERSION\` | the tool version this kit contains (single source of truth) |

## Quick start

1. Unpack the kit somewhere stable (the shortcuts symlink into it), e.g.
   \`~/m2tw-build-tool-${VERSION}\`.
2. **Double-click \`M2TW Auto Builder Setup and Start - Shortcut.desktop\`**. It is
   portable: it works wherever the package is unpacked (and if you move it later).
   It installs the shortcuts and settings, checks/offers the missing host
   requirements (showing the download + installed size first); with your
   permission it then checks the **Windows build VM** (detects VirtualBox and
   other VM managers, offers the recommended VirtualBox install, offers to
   create or guide a Windows VM and shows the requirements including the disk
   space); finally it offers to open the Build Manager. If your file manager asks
   once, choose "Allow Launching"; if double-clicking does nothing, run
   \`bash SETUP-AND-START.sh\` in this folder instead (it also creates/repairs the
   shortcut). No file-manager settings change.
3. Manual equivalent (or if double-click is blocked):
   \`\`\`bash
   bash launcher/install.sh
   bash launcher/m2tw-deps.sh check   # then: plan -> install
   bash launcher/m2tw-vm-setup.sh setup   # Windows build VM (guide: launcher/VM-SETUP.md)
   ~/.local/bin/m2tw-build-manager
   \`\`\`
4. In the Build Manager: **Dependencies** tab first if you like, then **Build**
   (branches, configuration, target, Dry run, Build). **Games** tab = install
   settings, including per-branch install folders. Settings live in
   \`~/.config/m2tw-latest-build.env\` and \`pipeline/config.env\`; the GUI edits the
   former for you.

## Windows build VM (one-time setup)

Building REX/M2EX needs the Microsoft C++ toolchain, so it runs in a **Windows 11
VirtualBox VM** on this machine (the pipeline talks to it over key-only SSH on
127.0.0.1:2222). You do not need to work out the setup yourself:

\`\`\`bash
bash launcher/m2tw-vm-setup.sh check   # read-only: which VM managers / build VM exist
bash launcher/m2tw-vm-setup.sh plan    # requirements + free-space estimate
bash launcher/m2tw-vm-setup.sh setup   # consent wizard: VirtualBox + Windows VM
bash launcher/m2tw-vm-setup.sh guide   # requirements + assisted/manual paths
\`\`\`

- With your permission the tool detects **VirtualBox**, VMware, KVM/QEMU with
  libvirt and GNOME Boxes, and whether the expected build VM exists
  (\`M2TW_VM_NAME\`, default \`windows11\`). If no manager is present it offers the
  recommended **VirtualBox** install through the dependency manager (with the
  download/installed size).
- Then it offers to create the VM **shell** (VM + sparse 80 GiB disk + SATA
  controller + Windows 11 ISO attachment + SSH port-forward) or to walk you
  through the manual route; the Windows installation itself is manual (you
  supply an official Windows 11 x64 ISO - the tool never downloads Windows).
- Requirements shown before anything happens: Windows 11 ISO ~6.5 GiB
  (user-supplied), ~80-100 GiB free host disk (100+ recommended), 8-12 GiB RAM
  for the VM (16+ GiB host recommended), 4-8 vCPU, 20 GiB free inside the guest,
  and about 9 GiB download / 23 GiB installed for the Visual Studio 2026 Build
  Tools + Windows 11 SDK + vcpkg inside Windows. Time: Windows install 30-60 min,
  provisioning/first build another 30-60+ min.
- The launcher also asks once per build/dry run (only with your permission, in a
  terminal) whether it may check the VM: \`m2tw-latest-build --vm-check\` is the
  read-only report, \`m2tw-latest-build --vm-setup\` the wizard, and
  \`M2TW_VM_SETUP=0\` in the settings file turns the build-time check off. A
  missing VM is only a warning - the build itself reports the hard VM/SSH error.
- Verify at any time with \`pipeline/rex-vm.sh status\` or
  \`m2tw-latest-build --vm-check\`. Full guide: \`launcher/VM-SETUP.md\`; the SSH
  key is \`~/.ssh/m2tw_vm\` and the provisioning step is documented in
  \`pipeline/PROVISION-BUILD.md\`.

## GitHub sign-in (one-time, no terminal needed)

The source repository \`<owner>/<game-repo>\` is **private**, so the tool needs a GitHub
login with read access. The **M2TW Build Manager handles the sign-in in its
window** — you do not run any commands or use a terminal:

1. If the GitHub CLI (\`gh\`) is missing, install it first (it is what keeps the
   credential in your system credential store; no token is written by the tool):
   - Debian / Ubuntu / Linux Mint: \`sudo apt install gh\`
   - Arch / CachyOS: \`sudo pacman -S github-cli\` (the package is \`github-cli\`)
   - or <https://cli.github.com>; the Build Manager's **Dependencies** tab can
     also offer the install.
2. Open **M2TW Build Manager** -> **GitHub** tab -> **Sign in to GitHub...** and
   choose one method:
   - **Personal access token (always available):** click **Create token on
     GitHub** (a browser page opens with the \`repo\` scope preselected), create the
     token, paste it into the password field and press **Sign in**. The GUI
     validates the account and repository access and hands the token to the
     GitHub CLI credential store; the token is never written to tool files or logs.
   - **Browser sign-in (one-click, when enabled in this kit):** the dialog shows a
     code and opens <https://github.com/login/device>; paste the code there and
     approve. (The packager enables this by setting \`M2TW_GITHUB_CLIENT_ID\` to a
     public GitHub OAuth App client id with device flow enabled.)
3. The GitHub tab then shows the signed-in account, the git credential helper and
   **Check repository access**. From a terminal, \`m2tw-latest-build --check-github\`
   prints the same diagnosis.
4. Direct shortcut: \`~/.local/bin/m2tw-build-manager --github-signin\` opens the
   Build Manager on the GitHub tab with the sign-in dialog open.
5. SSH alternative (no GitHub CLI/token): after \`ssh -T git@github.com\` succeeds,
   set \`M2TW_REPO_URL=git@github.com:<owner>/<game-repo>.git\` in
   \`~/.config/m2tw-latest-build.env\`; the launcher then uses SSH.
6. If your account did get access but the check says "Repository not found",
   you are signed in as a different account: sign in again with the right account
   in the GUI (or \`gh auth switch --user <login>\` from a terminal).

Command-line users only: the one-click launcher opens the same GUI sign-in when a
graphical session is available (\`M2TW_GH_LOGIN=gui\`, or the default prompt), and
\`gh auth login\` remains the headless fallback. The dependency manager checks for
\`gh\` and installs it with apt or pacman when a supported package manager is present.

## Portable defaults (no path editing needed)

The kit runs from wherever it is unpacked; its launcher and configuration point
at the kit folder, not at the original build machine:

- the launcher resolves the **pipeline** from the kit's own folder
  (\`launcher/..\`), and source mirrors default to \`<kit folder>/clones\`;
- published builds default to \`\$HOME/.local/share/m2tw-builds\` (override
  \`ARTIFACTS_ROOT\` in \`pipeline/config.env\`);
- game-folder detection scans \`\$HOME/Games\` by default (override
  \`REX_GAME_SEARCH_ROOTS\` in \`pipeline/config.env\` or pass \`--roots\`);
- VM helper disk files default to \`\$HOME/.local/share/m2tw-builds/vm-disks\`
  (\`VM_DISKS_DIR\` in \`pipeline/config.env\`);
- \`M2TW_PIPELINE_DIR\` / \`M2TW_CLONES_DIR\` / \`M2TW_ARTIFACTS_ROOT\` in
  \`~/.config/m2tw-latest-build.env\` are only needed for custom layouts.

\`README.md\` uses portable \`\$HOME/...\` examples; the kit defaults above match
them. Machine-specific overrides belong in \`pipeline/config.local.env\` (not shipped).

## Requirements

- Linux host (tested on Linux Mint 22.x) with \`bash\`, \`python3\` and either
  \`sudo\` or \`pkexec\` for dependency installs.
- The **Windows 11 build VM** (VirtualBox) with key-only SSH; the one-click setup
  offers the VirtualBox install and the assisted/guided Windows-VM setup
  (\`launcher/VM-SETUP.md\`), and \`pipeline/RUNBOOK.md\` /
  \`pipeline/make-bootstrap-iso.sh\` / \`build-guide/BUILD-GUIDE.md\` document the
  manual and fallback routes. Building needs roughly 80-100 GiB free disk for the
  VM; see **Windows build VM** above for all requirements.
- Access to the private source repository \`<owner>/<game-repo>\`: a one-time GitHub
  sign-in in the Build Manager's **GitHub** tab (see **GitHub sign-in** above;
  the GitHub CLI is needed to store the credential). The one-click launcher
  fetches the newest branch commit itself; the pipeline never fetches source over
  the network.
- ~10 GiB free disk (enforced by the launcher preflight).

## Installing builds into game directories

Finished builds can be installed automatically after a build (GUI: **Games**
tab, or \`M2TW_INSTALL_AFTER_BUILD=1\` in the settings). The installer
**detects** Steam and local game folders but treats Steam libraries as
**read-only**: it only writes into the managed copy / game directory you
explicitly choose. It never touches a Steam library.

With several branches, **Games tab -> "Per-branch install folders
(auto-install)"** gives each branch its own REX/M2EX game folder
(settings keys \`M2TW_BRANCH_REX_DIRS\` / \`M2TW_BRANCH_M2EX_DIRS\`, format
\`branch=/absolute/game/folder\` entries separated by \`;\`). A branch with a
target is installed after every successful build of that branch even when the
global auto-install toggle is off; the GUI writes the values for you and
\`m2tw-latest-build --dry-run\` shows the resolved targets. Steam libraries are
still always refused.

## Not included

Game source, built \`REX\`/\`M2EX\` packages, VM disks/ISOs/snapshots, SSH keys
or known-hosts files, logs, state and source bundles. Supply your own licensed
source and your own VM. Never copy a \`.ssh\` directory into a copy of this kit.
The repository-only interactive menu (\`pipeline/rex-menu.sh\`,
whose \`Exec\` line is machine-specific) is not shipped; the two desktop
shortcuts installed by the setup cover the normal workflows.

## License and distribution

This is free fan content for Rome: Total War / Medieval II: Total War modding,
licensed under the Creative Commons Attribution-NonCommercial-ShareAlike 4.0
International license (CC BY-NC-SA 4.0) plus a source-availability requirement
(see \`LICENSE.md\` for the full terms): anyone who uses the tool in their own
work must keep the same license, software that includes it must stay open
source, and nobody may sell it or charge money (or paid access) for it. It is
unofficial and not affiliated with Creative Assembly/SEGA; no game source, game
data or game assets are included. Keep \`LICENSE.md\` with any copy you share.

## Checksums

\`\`\`bash
sha256sum -c SHA256SUMS
\`\`\`
MD
}

write_windows_share_readme() {
    cat > "$STAGE/SHARE-README.md" <<MD
# REX/M2EX build tool — Windows share package (no VM)

Windows-only copy of the REX/M2EX build tool, version **${VERSION}**
(packed ${DATE}). It builds REX and/or M2EX directly on a Windows PC — **no
VirtualBox, no SSH, no VM**. The GUI is \`windows/M2TW-Build-Manager.ps1\`; the
Windows build engine it drives is \`pipeline/guest/provision-and-build.ps1\` +
\`build.ps1\`.

By default the manager builds the newest commit of the **git branch \`2022\`**
(fetched automatically before each build). A source zip, an extracted folder, or
your own local clone (never auto-updated) can be used instead.

The tool version this kit contains is in its \`VERSION\` file (and in the
\`MANIFEST.json\`); the manager's About page shows it.

**New here?** Read \`TLDR.md\` first (30 seconds), then \`START-HERE.md\` (one page with
the package-aware reading order); this file is the package's quick start.

## Included

| Path | What it is |
| --- | --- |
| \`windows/\` | WinForms build manager: prerequisites check/install with size estimates, source selection (git branch 2022 with auto-fetch, zip, folder, local clone), Visual Studio 2026 profile choice, build config, target (REX/M2EX/both), retention, game-dir detection, managed-copy install, log |
| \`pipeline/guest/provision-and-build.ps1\` | fresh-Windows provisioner: installs the VS 2026 toolchain (minimal profile or repository-README parity), Git, Python, 7-Zip, NuGet, vcpkg; stages the source, builds and packages; optional GitHub Desktop |
| \`pipeline/guest/build.ps1\` | build engine used by the provisioner |
| \`pipeline/guest/INSTALL-AND-BUILD.cmd\` | classic self-elevating launcher (fallback) |
| \`pipeline/PROVISION-BUILD.md\` | provisioner reference |
| \`build-guide/\` | manual Windows/VM build recipe (fallback): prerequisites, configuration matrix, command line, build times, troubleshooting |
| \`docs/windows-auto-build-guide-es.md\` | Spanish handout for building on a standalone Windows machine |
| \`TLDR.md\`, \`START-HERE.md\` | 30-second and one-page newcomer guides (reading order) |
| \`LICENSE.md\` | license and distribution terms (CC BY-NC-SA 4.0 + source availability: share-alike, open source, no charge; keep it with copies) |
| \`VERSION\` | the tool version this kit contains (single source of truth) |

## Quick start

1. Unpack the kit on the Windows machine, e.g. \`C:\m2tw-build-tool\` (keep the
   folder layout; the manager finds the build engine relative to itself).
2. Run \`windows\M2TW-Build-Manager.cmd\` (it asks for elevation).
3. **Dependencies** tab: review what is missing and the approximate download +
   installed disk space. Before the first Visual Studio install the tool asks
   which **Visual Studio profile** to use (see below; it defaults to the
   recommended *Minimal build-only*), then click **Install missing**. The
   optional **GitHub Desktop** row can be installed separately.
4. **Build** tab: the default source is the **git branch \`2022\`** and every
   Build fetches the newest commit of it first (Git plus read access to the
   private repository required). A zip file, an extracted folder, or your own
   local clone can be selected instead; a local clone is never auto-updated.
   Choose build config and target, press **Build**; the log streams live. The
   five build configurations are \`Fast\`, \`Debug\`, \`Release\`, \`Bench\` and \`Retail\`
   (default \`Release\`); \`Debug\`/\`Release\`/\`Retail\` are packaged as \`.7z\` by the
   repository's own packager, while the development configs \`Fast\`/\`Bench\` are
   packaged as \`.zip\` by the tool.
5. **Storage** tab: choose how many finished build outputs to keep (older ones
   are pruned). **Games** tab (optional): detect game installs and install the
   finished build into a managed copy / game directory of your choice.

## Visual Studio 2026 profiles

- **Minimal build-only** (default/recommended at the first-use prompt): Stable
  channel; C++ desktop workload, latest MSVC, Windows SDK 10.0.26100 and MFC;
  roughly 4.5 GB download / ~15 GB installed. This is the configuration the
  build has been checked with.
- **Repository README parity** (opt-in): Insiders channel plus the full
  workload/component list requested by the m2tw repository README step 3
  (\`.NET desktop development\`, \`Desktop development with C++\`,
  \`Game development with C++\`, Preview MSVC/ATL/MFC, CMake tools, Boost.Test
  adapter, AddressSanitizer, Build Insights, profiling, IntelliCode, JIT
  debugger, .NET/Roslyn components, Git for Windows, vcpkg); roughly 9-10 GB
  download / ~23 GB installed (estimate) and 60-90+ minutes. It is an **attempt
  to mirror** <https://github.com/<owner>/<game-repo>/blob/2022/README.md>; upstream
  may change that list. It installs the **Preview** MSVC toolset, which builds
  use automatically — builds verified so far used the stable toolset.

An existing Visual Studio install is never changed silently: the tool asks
before switching it to Insiders / adding components (with a "stop asking"
checkbox), and the Settings tab has an explicit **Apply profile** action.

## GitHub sign-in (one-time)

The default source is the **private** \`<owner>/<game-repo>\` repository, so the
automatic branch fetch needs Git credentials for an account that has access to
it. The manager stores no token:

- easiest: install the GitHub CLI (\`winget install --id GitHub.cli\`, or
  <https://cli.github.com>), then in a normal terminal run \`gh auth login\`
  (GitHub.com -> HTTPS -> "Authenticate Git with your GitHub credentials? Yes")
  and \`gh auth setup-git\`, and verify with \`gh auth status\`;
- or sign in once with Git Credential Manager;
- a signed-in account **without** access to the private repository shows up as
  "Repository not found" when fetching - check the account or ask for access;
- no Git credentials at all? Use the **zip**, **folder** or **local clone**
  source modes in the Build tab instead.

## GitHub Desktop (optional)

The Dependencies tab detects GitHub Desktop and can install it on request (about
270 MB download). It is **not required to build**. Its GitHub sign-in does not
provide credentials to the build engine's \`git.exe\`; for the automatic branch
fetch, sign in once with Git Credential Manager or \`gh auth login\`.

## Requirements

- Windows 10/11 x64, administrator rights for prerequisite installation.
- Internet for the one-time toolchain install and (with the default source mode)
  the \`2022\` branch clone (several GB).
- Free disk: roughly 45-60 GB for the default minimal setup (Visual Studio +
  source + build workspace); the repository-README parity profile needs more
  (about 60-75 GB comfortable; the estimate is shown in the Dependencies tab
  before installing).
- A source: the default git branch \`2022\` clone needs Git and read access to
  the private \`<owner>/<game-repo>\` repository (see **GitHub sign-in** above);
  alternatively supply your own licensed \`m2tw-2022.zip\`/folder or a local
  clone.

## Installing builds into game directories

Finished builds are installed only into a local copy or a game directory you
explicitly choose. Steam libraries are detected read-only and are **blocked as
install targets by default** (an advanced opt-in exists but is off and clearly
warned; do not enable it unless you know what you are doing).

## Not included

Game source, built \`REX\`/\`M2EX\` packages, VM images, SSH keys, logs, state.
The recipient supplies their own licensed source. Never copy a \`.ssh\`
directory into a copy of this kit.

## License and distribution

This is free fan content for Rome: Total War / Medieval II: Total War modding,
licensed under the Creative Commons Attribution-NonCommercial-ShareAlike 4.0
International license (CC BY-NC-SA 4.0) plus a source-availability requirement
(see \`LICENSE.md\` for the full terms): anyone who uses the tool in their own
work must keep the same license, software that includes it must stay open
source, and nobody may sell it or charge money (or paid access) for it. It is
unofficial and not affiliated with Creative Assembly/SEGA; no game source, game
data or game assets are included. Keep \`LICENSE.md\` with any copy you share.

## Checksums

\`\`\`powershell
Get-FileHash -Algorithm SHA256 <file>
\`\`\`
MD
}

build_linux() {
    local name="m2tw-build-tool-linux-${VERSION}-${DATE}"
    STAGE="$OUT_ROOT/$name"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "would create: $STAGE"
        echo "  README.md PLAN.md VERSIONING.md START-HERE.md TLDR.md LICENSE.md VERSION SETUP-AND-START.sh"
        echo "  M2TW Auto Builder Setup and Start - Shortcut.desktop"
        echo "  launcher/ pipeline/ (portable defaults, no repo-only menu launcher) gui/"
        echo "  build-guide/ docs/"
        return 0
    fi
    rm -rf -- "$STAGE"
    mkdir -p -- "$STAGE"
    copy_file README.md
    copy_file PLAN.md
    copy_file VERSIONING.md
    copy_file START-HERE.md
    copy_file TLDR.md
    copy_file LICENSE.md
    copy_file VERSION
    copy_file SETUP-AND-START.sh
    copy_file 'M2TW Auto Builder Setup and Start - Shortcut.desktop'
    copy_dir launcher
    copy_dir pipeline
    copy_dir gui
    copy_dir build-guide
    copy_dir docs
    sanitize_linux_kit
    write_linux_share_readme
    write_manifest "REX/M2EX build tool (Linux host)" "$name"
    pack "$name"
}

build_windows() {
    local name="m2tw-build-tool-windows-${VERSION}-${DATE}"
    STAGE="$OUT_ROOT/$name"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "would create: $STAGE"
        echo "  START-HERE.md TLDR.md LICENSE.md VERSION windows/ pipeline/guest/{provision-and-build.ps1,build.ps1,INSTALL-AND-BUILD.cmd}"
        echo "  pipeline/PROVISION-BUILD.md docs/windows-auto-build-guide-es.md build-guide/"
        return 0
    fi
    rm -rf -- "$STAGE"
    mkdir -p -- "$STAGE"
    copy_file START-HERE.md
    copy_file TLDR.md
    copy_file LICENSE.md
    copy_file VERSION
    copy_dir windows
    for rel in \
        pipeline/guest/provision-and-build.ps1 \
        pipeline/guest/build.ps1 \
        pipeline/guest/INSTALL-AND-BUILD.cmd \
        pipeline/PROVISION-BUILD.md \
        docs/windows-auto-build-guide-es.md
    do
        copy_file "$rel"
    done
    # The manual Windows/VM build recipe (BUILD-GUIDE.md + build-rex-m2ex.cmd)
    # is the documented fallback for Windows-only recipients too.
    copy_dir build-guide
    write_windows_share_readme
    write_manifest "REX/M2EX build tool (Windows-only, no VM)" "$name"
    pack "$name"
}

pack() { # pack NAME
    [ "$ARCHIVE" -eq 1 ] || return 0
    tar -czf "$OUT_ROOT/$1.tar.gz" -C "$OUT_ROOT" "$1"
    ( cd "$OUT_ROOT" && zip -qr "$1.zip" "$1" )
    local sums="$OUT_ROOT/SHA256SUMS"
    touch "$sums"
    # Replace any previous lines for these two archives, then sort.
    grep -v -E " (${1}\.tar\.gz|${1}\.zip)$" "$sums" > "$sums.tmp" || true
    ( cd "$OUT_ROOT" && sha256sum "$1.tar.gz" "$1.zip" >> SHA256SUMS.tmp )
    sort -k2 "$sums.tmp" > "$sums"
    rm -f "$sums.tmp"
    echo "archives: $OUT_ROOT/$1.tar.gz"
    echo "          $OUT_ROOT/$1.zip"
}

mkdir -p -- "$OUT_ROOT"
case "$FLAVORS" in
    linux) build_linux ;;
    windows) build_windows ;;
    all) build_linux; build_windows ;;
esac

if [ "$DRY_RUN" -eq 1 ]; then
    echo "dry run: nothing written"
    exit 0
fi
echo "staging dirs under: $OUT_ROOT"
echo "checksums: $OUT_ROOT/SHA256SUMS"
