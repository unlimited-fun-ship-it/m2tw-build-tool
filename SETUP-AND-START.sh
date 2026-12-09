#!/usr/bin/env bash
# SETUP-AND-START.sh - one double-click setup for the REX/M2EX build tool (Linux kit).
#
# What it does, in order:
#   1. installs the two desktop shortcuts and the settings file
#      (launcher/install.sh);
#   2. checks the host for missing required programs, shows the approximate
#      download + installed disk space, and - with your consent - installs them
#      (launcher/m2tw-deps.sh);
#   3. with your permission, checks the Windows build virtual machine, offers to
#      install a VM manager (VirtualBox recommended) and offers to set up/guide a
#      Windows VM, listing the requirements including the space needed
#      (launcher/m2tw-vm-setup.sh; guide: launcher/VM-SETUP.md);
#   4. offers to open the M2TW Build Manager configuration GUI.
#
# Double-click this file (choose "Run" if the file manager asks what to do) or
# run it in a terminal:
#   bash SETUP-AND-START.sh
#
# Advanced options:
#   --check        only report what is installed/missing; change nothing
#   --no-install   install the shortcuts, but never install missing packages
#   --no-launch    do not offer to start the GUI at the end
#   --no-shortcut  do not create/refresh the setup shortcut in the package folder
#   --no-vm        do not check/offer the Windows build VM in this run
#   -h, --help     show this help
#
# When run from a share-kit folder it also creates (or repairs) the double-click
# shortcut "M2TW Auto Builder Setup and Start - Shortcut.desktop" next to this
# file. The shortcut is portable (it resolves the folder it lives in when it is
# launched, so it keeps working if the package is moved), and when gio is
# available it also gets the per-file "trusted launcher" flag. No file-manager
# preference is ever changed.
#
# Environment (mainly for automation/tests):
#   M2TW_SETUP_NO_TERMINAL=1   do not relaunch inside a terminal window
#   M2TW_SETUP_ASSUME_YES=1    answer "yes" to the prompts
#   M2TW_SETUP_DEPS_SH=PATH    override launcher/m2tw-deps.sh (tests)
#   M2TW_SETUP_VM_SETUP_SH=PATH  override launcher/m2tw-vm-setup.sh (tests)
#   M2TW_SETUP_NO_VM=1         same as --no-vm (tests/non-graphical automation)
#
# Exit codes: 0 setup complete, 1 setup incomplete/failed, 2 usage,
#             3 environment problem (this file is not inside a complete kit).

set -u

MODE_CHECK=0
NO_INSTALL=0
NO_LAUNCH=0
NO_SHORTCUT=0
NO_VM=0

usage() {
    sed -n '2,43p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --check) MODE_CHECK=1; shift ;;
        --no-install) NO_INSTALL=1; shift ;;
        --no-launch) NO_LAUNCH=1; shift ;;
        --no-shortcut) NO_SHORTCUT=1; shift ;;
        --no-vm) NO_VM=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'unknown option: %s (try --help)\n' "$1" >&2; exit 2 ;;
    esac
done

if [ -n "${M2TW_SETUP_NO_VM:-}" ]; then
    NO_VM=1
fi

# --- locate the package root (follow the file through any symlink) ----------
resolve_real_path() {
    local target=$1 resolved="" dir base link attempts=0
    if command -v readlink >/dev/null 2>&1; then
        resolved=$(readlink -f -- "$target" 2>/dev/null) || resolved=""
        [ -n "$resolved" ] && { printf '%s' "$resolved"; return 0; }
    fi
    if command -v realpath >/dev/null 2>&1; then
        resolved=$(realpath -- "$target" 2>/dev/null) || resolved=""
        [ -n "$resolved" ] && { printf '%s' "$resolved"; return 0; }
    fi
    while [ -L "$target" ] && [ "$attempts" -lt 40 ]; do
        dir=$(cd -- "$(dirname -- "$target")" >/dev/null 2>&1 && pwd -P) || break
        link=$(readlink -- "$target" 2>/dev/null) || break
        case "$link" in
            /*) target=$link ;;
            *) target=$dir/$link ;;
        esac
        attempts=$((attempts + 1))
    done
    dir=$(cd -- "$(dirname -- "$target")" >/dev/null 2>&1 && pwd -P) || return 1
    base=${target##*/}
    printf '%s/%s' "${dir%/}" "$base"
}

SELF=$(resolve_real_path "${BASH_SOURCE[0]}") || SELF=${BASH_SOURCE[0]}
REPO=$(cd -- "$(dirname -- "$SELF")" >/dev/null 2>&1 && pwd -P) || {
    printf 'error: cannot determine the package folder.\n' >&2
    exit 3
}

INSTALL_SH="$REPO/launcher/install.sh"
DEPS_SH=${M2TW_SETUP_DEPS_SH:-"$REPO/launcher/m2tw-deps.sh"}
VM_SETUP_SH=${M2TW_SETUP_VM_SETUP_SH:-"$REPO/launcher/m2tw-vm-setup.sh"}
GUI_SH="$REPO/gui/m2tw-build-manager"

PASS=1
say() { printf '%s\n' "$*"; }
step() { printf '\n== %s ==\n' "$*"; }
ok() { printf '  ok    %s\n' "$*"; }
warn() { printf '  warn  %s\n' "$*" >&2; }
fail_setup() { printf '\nERROR: %s\n' "$*" >&2; PASS=0; }

version() {
    local v=""
    # The root VERSION file is the shipped single source of truth.
    if [ -f "$REPO/VERSION" ]; then
        v=$(head -n 1 "$REPO/VERSION" 2>/dev/null | tr -d '[:space:]') || v=""
    fi
    if [ -z "$v" ] && [ -d "$REPO/.git" ] && command -v git >/dev/null 2>&1; then
        v=$(git -C "$REPO" describe --tags 2>/dev/null) || v=""
    fi
    if [ -z "$v" ] && [ -f "$REPO/SHARE-README.md" ]; then
        v=$(sed -n 's/.*version \*\*\(v[0-9.]*\)\*\*.*/\1/p' "$REPO/SHARE-README.md" 2>/dev/null | head -1)
    fi
    printf '%s' "${v:-unknown}"
}

ask() { # ask QUESTION [default_yes=1]
    local question=$1 default_yes=${2:-1} reply=""
    if [ "${M2TW_SETUP_ASSUME_YES:-}" = 1 ]; then return 0; fi
    if [ ! -t 0 ]; then return 1; fi
    if [ "$default_yes" = 1 ]; then
        printf '%s [Y/n] ' "$question"
    else
        printf '%s [y/N] ' "$question"
    fi
    read -r reply || return 1
    case "$reply" in
        [Yy]*) return 0 ;;
        '') [ "$default_yes" = 1 ] && return 0 || return 1 ;;
        *) return 1 ;;
    esac
}

SHORTCUT_NAME='M2TW Auto Builder Setup and Start - Shortcut.desktop'

# ensure_shortcut - create/refresh the double-click setup shortcut in this package
# folder (only in an unpacked share kit; the git checkout does not need one).
# Uses the current absolute path, so moving the folder requires running this file
# once more. Sets the per-file 'trusted launcher' metadata when gio is available;
# it never changes file-manager preferences.
ensure_shortcut() {
    [ "$NO_SHORTCUT" -eq 0 ] || return 0
    [ -f "$REPO/SHARE-README.md" ] || return 0
    local shortcut="$REPO/$SHORTCUT_NAME"
    if [ ! -f "$shortcut" ]; then
        warn "the shipped portable shortcut is missing: $SHORTCUT_NAME"
        warn "run this setup again after re-extracting the package, or start it with: bash SETUP-AND-START.sh"
        return 0
    fi
    if [ ! -w "$REPO" ]; then
        warn "cannot update the setup shortcut (folder is not writable): $REPO"
        return 0
    fi
    chmod 0755 "$shortcut" 2>/dev/null || true
    if command -v gio >/dev/null 2>&1; then
        # Per-file "trusted launcher" metadata only (no file-manager preference
        # is changed). Retry once in case the metadata daemon was just started.
        local attempt=0 trusted=0
        while [ "$attempt" -lt 3 ]; do
            gio set "$shortcut" metadata::trusted true 2>/dev/null || true
            if gio info -a metadata::trusted "$shortcut" 2>/dev/null | grep -q 'metadata::trusted: true'; then
                trusted=1
                break
            fi
            attempt=$((attempt + 1))
            sleep 0.3 2>/dev/null || sleep 1
        done
        if [ "$trusted" -eq 0 ]; then
            warn 'shortcut is present, but could not be marked as trusted; right-click it -> "Allow Launching" if needed'
        fi
    fi
    ok "portable shortcut ready: $SHORTCUT_NAME (double-click it next time)"
}

# --- if double-clicked without a terminal, reopen inside one ----------------
if [ "$NO_SHORTCUT" -eq 0 ] && [ -n "${M2TW_SETUP_NO_SHORTCUT:-}" ]; then
    NO_SHORTCUT=1
fi

if [ "$MODE_CHECK" -eq 0 ] && [ -z "${M2TW_SETUP_NO_TERMINAL:-}" ] && [ ! -t 0 ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
    for term in x-terminal-emulator gnome-terminal cinnamon-terminal xfce4-terminal konsole xterm; do
        command -v "$term" >/dev/null 2>&1 || continue
        case "$term" in
            gnome-terminal|cinnamon-terminal|xfce4-terminal)
                exec "$term" -- bash "$SELF" "$@" ;;
            *)
                exec "$term" -e bash "$SELF" "$@" ;;
        esac
    done
fi

# --- validate that this really is a complete Linux package ------------------
[ -f "$INSTALL_SH" ] || { printf 'error: %s is missing - this is not a complete package.\n' "$INSTALL_SH" >&2; exit 3; }
[ -f "$DEPS_SH" ] || { printf 'error: %s is missing - this is not a complete package.\n' "$DEPS_SH" >&2; exit 3; }
[ -d "$REPO/pipeline" ] || { printf 'error: pipeline/ is missing - this is not a complete package.\n' >&2; exit 3; }

printf 'REX/M2EX build tool - setup (%s)\n' "$(version)"
printf 'package: %s\n' "$REPO"
if [ "$MODE_CHECK" -eq 1 ]; then
    printf 'mode: check only (nothing will be changed)\n'
fi

# --- 1. shortcuts / settings -----------------------------------------------
step '1/4: desktop shortcuts'
if [ "$MODE_CHECK" -eq 1 ]; then
    if bash "$INSTALL_SH" --check; then
        ok 'shortcuts and settings are installed'
    else
        warn 'shortcuts are not installed yet - run this file without --check to install them'
    fi
    if [ -f "$REPO/$SHORTCUT_NAME" ]; then
        ok "setup shortcut present: $SHORTCUT_NAME"
    else
        warn "setup shortcut not created yet: $SHORTCUT_NAME (run without --check)"
    fi
else
    if bash "$INSTALL_SH"; then
        ok 'shortcuts installed (M2TW Auto-Build + M2TW Build Manager)'
    else
        fail_setup 'could not install the desktop shortcuts (see the output above)'
    fi
    ensure_shortcut
fi

# --- 2. required programs --------------------------------------------------
step '2/4: required programs'
MISSING=0
if bash "$DEPS_SH" check --profile all >/tmp/m2tw-setup-deps-check.$$ 2>&1; then
    ok 'all required programs are present'
else
    MISSING=1
    cat /tmp/m2tw-setup-deps-check.$$ 2>/dev/null || true
fi
rm -f "/tmp/m2tw-setup-deps-check.$$"

if [ "$MISSING" -eq 1 ]; then
    if [ "$MODE_CHECK" -eq 1 ]; then
        warn 'some required programs are missing; run this file without --check to install them'
        bash "$DEPS_SH" plan --profile all 2>/dev/null || true
    elif [ "$NO_INSTALL" -eq 1 ]; then
        warn 'required programs are missing and --no-install was given; not installing them'
        bash "$DEPS_SH" plan --profile all 2>/dev/null || true
        PASS=0
    else
        say ''
        say 'The following downloads/installs are needed (approximate sizes):'
        bash "$DEPS_SH" plan --profile all 2>/dev/null || true
        say ''
        if ask 'Install the missing requirements now?' 1; then
            if bash "$DEPS_SH" install --yes --profile all; then
                if bash "$DEPS_SH" check --profile all >/dev/null 2>&1; then
                    ok 'missing requirements installed'
                else
                    fail_setup 'requirements are still missing after the install'
                fi
            else
                fail_setup 'installing the missing requirements failed (see the output above)'
            fi
        else
            fail_setup 'missing requirements were not installed; the build tool cannot build yet'
        fi
    fi
else
    say '  nothing to install - all required programs are present.'
fi

# --- 3. windows build virtual machine --------------------------------------
# The pipeline compiles inside a Windows VM.  The helper asks for permission
# before it looks at anything, offers the recommended VirtualBox install when no
# manager is present, and then offers to create the Windows VM shell (manual
# Windows install, guided) or to walk through the manual route.  Declining the
# VM is not an error: the rest of the tool still works and the wizard can be
# re-run later.
step '3/4: Windows build virtual machine'
if [ "$NO_VM" -eq 1 ]; then
    say '  skipped (--no-vm); a build still needs a Windows VM (see launcher/VM-SETUP.md)'
elif [ ! -f "$VM_SETUP_SH" ]; then
    warn "VM setup helper missing: $VM_SETUP_SH (this package is incomplete)"
    warn 'A build needs a Windows build VM; see launcher/VM-SETUP.md.'
    [ "$MODE_CHECK" -eq 1 ] || fail_setup 'the VM setup helper is missing; the tool cannot build yet'
elif [ "$MODE_CHECK" -eq 1 ]; then
    # Read-only report: requirements + space estimate (never starts a VM).
    bash "$VM_SETUP_SH" plan || true
else
    vm_args=(setup)
    if [ "${M2TW_SETUP_ASSUME_YES:-}" = 1 ]; then
        vm_args+=(--yes)
    fi
    if bash "$VM_SETUP_SH" "${vm_args[@]}"; then
        ok 'virtual machine step finished (details above)'
    else
        fail_setup 'the Windows build VM step reported a problem; re-run the wizard with: bash launcher/m2tw-vm-setup.sh setup'
    fi
fi

# --- 4. start the Build Manager -------------------------------------------
step '4/4: start the Build Manager'
if [ "$MODE_CHECK" -eq 1 ] || [ "$NO_LAUNCH" -eq 1 ]; then
    say '  skipped; start "M2TW Build Manager" from the menu/Desktop later'
elif [ ! -x "$GUI_SH" ]; then
    warn "GUI launcher not found or not executable: $GUI_SH"
elif [ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
    say '  no graphical session detected; start "M2TW Build Manager" from the menu later'
elif ask 'Open the M2TW Build Manager now?' 1; then
    say '  starting the M2TW Build Manager ...'
    GUI_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/m2tw-build-manager"
    GUI_LOG="$GUI_STATE_DIR/launch.log"
    mkdir -p "$GUI_STATE_DIR" 2>/dev/null || true
    : > "$GUI_LOG" 2>/dev/null || true
    if command -v setsid >/dev/null 2>&1; then
        nohup setsid "$GUI_SH" >"$GUI_LOG" 2>&1 </dev/null &
    else
        nohup "$GUI_SH" >"$GUI_LOG" 2>&1 </dev/null &
    fi
    gui_started=0
    # Wait (up to ~10 s) for the GUI process to appear. Tracking the launcher PID
    # is not reliable (setsid/nohup may fork), so look for the Python GUI process.
    # Keep this terminal open until the window has had time to initialise: if the
    # terminal closes too early the desktop session can tear the new window down.
    for _ in $(seq 1 20); do
        sleep 0.5
        if pgrep -f 'python3 .*m2tw_build_manager/__main__\.py' >/dev/null 2>&1; then
            gui_started=1
            break
        fi
    done
    if [ "$gui_started" -eq 1 ]; then
        sleep 2
        pgrep -f 'python3 .*m2tw_build_manager/__main__\.py' >/dev/null 2>&1 || gui_started=0
    fi
    if [ "$gui_started" -eq 1 ]; then
        ok 'Build Manager started (its window may take a couple of seconds)'
    else
        warn 'the Build Manager exited right after starting. Its output:'
        sed -n '1,40p' "$GUI_LOG" 2>/dev/null | sed 's/^/  | /' >&2 || true
        warn "you can also start it from the M2TW Build Manager menu entry, or run: $GUI_SH"
        if [ -t 0 ]; then
            printf '\nPress Enter to close this window... '
            read -r _ || true
        fi
    fi
else
    say '  skipped; start "M2TW Build Manager" from the menu/Desktop later'
fi

# --- summary ---------------------------------------------------------------
printf '\n'
if [ "$PASS" -eq 1 ]; then
    if [ "$MODE_CHECK" -eq 1 ]; then
        printf 'Check finished. Run this file without --check to install anything missing.\n'
    else
        printf 'Setup complete.\n'
        printf 'Next: "M2TW Build Manager" (menu/Desktop):\n'
        printf '  - GitHub tab: if you have not signed in yet, press "Sign in to GitHub"\n'
        printf '    (no terminal needed; the Dependencies tab can install the GitHub CLI);\n'
        printf '  - Dependencies tab first if you like, then Build: choose branches,\n'
        printf '    configuration and target, press Dry run, then Build.\n'
        printf '  - A build needs the Windows build virtual machine; if it is not set up\n'
        printf '    yet, run: bash launcher/m2tw-vm-setup.sh setup   (guide: launcher/VM-SETUP.md)\n'
    fi
    exit 0
fi
printf 'Setup is incomplete - see the messages above.\n'
printf 'You can re-run this file at any time, or run the individual commands from TLDR.md.\n'
exit 1
