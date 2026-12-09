#!/usr/bin/env bash
# m2tw-vm-setup.sh - Linux host helper for the Windows build VM of the REX/M2EX
# auto-build tool.
#
# What it does:
#   check            read-only: report the CPU/virtualization features, which VM
#                    managers are installed (VirtualBox, VMware, KVM/QEMU with
#                    libvirt, GNOME Boxes) and whether the Windows build VM
#                    (M2TW_VM_NAME / pipeline/config.env VM_NAME, default
#                    windows11) is registered.  Never prompts.
#   plan             read-only: print the full requirement + disk-space estimate
#                    for the build VM (manager package sizes from
#                    launcher/m2tw-deps.sh, Windows 11 ISO, VM disk, guest
#                    prerequisites, RAM/vCPU and time estimates).
#   guide            print the same short guidance as launcher/VM-SETUP.md (no
#                    probes, no prompts).  --json prints it as a data structure.
#   install-manager  install the recommended VM manager (VirtualBox) through
#                    launcher/m2tw-deps.sh (with its --only virtualbox filter).
#                    Asks for consent unless --yes.
#   create-vm        create a VirtualBox VM *shell* only: register the VM, the
#                    disk, the SATA controller, the Windows 11 ISO attachment
#                    and the NAT/SSH port-forward.  It NEVER starts the VM,
#                    NEVER installs Windows and NEVER downloads an ISO; it
#                    prints the manual Windows-install + provisioning guide.
#                    --dry-run prints the exact VBoxManage command lines and
#                    changes nothing.
#   setup            interactive consent wizard: check, offer the manager
#                    install (VirtualBox recommended), re-check, offer the VM
#                    shell creation and/or print the guide.  Never starts the
#                    VM and never blocks without a terminal/desktop session.
#
# Usage:
#   m2tw-vm-setup.sh check [--json]
#   m2tw-vm-setup.sh plan [--json]
#   m2tw-vm-setup.sh guide [--json]
#   m2tw-vm-setup.sh install-manager [--yes] [--json]
#   m2tw-vm-setup.sh create-vm [--name NAME] [--iso PATH] [--disk-gb N]
#                              [--memory-mib N] [--cpus N] [--dry-run] [--force]
#                              [--yes] [--json]
#   m2tw-vm-setup.sh setup [--yes] [--guide-only] [--json]
#
# Prompts: a desktop dialog (zenity) is preferred when a graphical session is
# available, otherwise the terminal [Y/n] style is used.  Without a terminal
# and without --yes the wizard only prints a pointer and changes nothing, so a
# build/CI environment is never blocked.  Prefer the Python Build Manager or
# the launcher (`m2tw-latest-build --vm-setup`) over typing commands.
#
# Environment:
#   M2TW_VBOXMANAGE   VBoxManage binary to use (default: VBoxManage).  Tests
#                     and alternative VirtualBox installs point this at a path.
#   M2TW_VM_DEPS_SH   dependency helper (default: <script dir>/m2tw-deps.sh);
#                     used for the manager package size estimate and install.
#   M2TW_VM_ZENITY    zenity binary for the desktop prompts (default: zenity).
#   M2TW_VM_DIR       folder that holds the created VM (default:
#                     $HOME/.local/share/m2tw-vms; the pipeline can point it at
#                     an existing VM folder with M2TW_VM_DIR).
#   M2TW_VM_ISO       Windows 11 x64 ISO path (user-supplied; the tool never
#                     downloads it).  Also settable with create-vm --iso.
#   M2TW_VM_DISK_GB   default VM disk size in GiB (default: 80; sparse VDI).
#   M2TW_VM_MEMORY_MIB  VM RAM in MiB (default: min(12288, host MiB - 4096),
#                     floor 4096).  Plan/create-vm default.
#   M2TW_VM_CPUS      VM vCPUs (default: min(8, host logical CPUs - 2), floor
#                     2).  Plan/create-vm default.
#   M2TW_VM_NAME      build VM name (default: VM_NAME from pipeline/config.env,
#                     else windows11).
#   M2TW_PIPELINE_DIR tool root used to find pipeline/config.env (default: the
#                     parent of this script's launcher/ folder).
#   M2TW_VM_SETUP     auto|1|0.  setup defaults: auto = normal wizard, 1 = same
#                     as --yes (automation), 0 = guide only.  Consumed by the
#                     launcher integration for the VM health preflight.
#
# Size constants (overridable for deterministic tests/plan tweaks):
#   M2TW_VM_ISO_GIB              Windows 11 ISO estimate (default 6.5)
#   M2TW_VM_GUEST_GIB            planned VM disk use (default 60)
#   M2TW_VM_HOST_RESERVE_GIB     free space kept after growth (default 20)
#   M2TW_VM_GUEST_PREREQ_DOWNLOAD_GIB  guest toolchain download (default 9)
#   M2TW_VM_GUEST_PREREQ_INSTALL_GIB   guest toolchain installed (default 23)
#   M2TW_VM_HOST_RAM_MIN_MIB / M2TW_VM_HOST_RAM_RECOMMENDED_MIB
#   M2TW_VM_HOST_REQUIRED_GIB    override the required free-space total
#
# Read-only detection overrides (tests / unusual hosts; the real values come
# from /proc/cpuinfo, /proc/meminfo, /dev/kvm, nproc and df):
#   M2TW_VM_ARCH, M2TW_VM_KVM (0|1), M2TW_VM_VMX_SVM (0|1),
#   M2TW_VM_HOST_RAM_MIB, M2TW_VM_HOST_CPUS, M2TW_VM_FREE_GIB,
#   M2TW_VM_ISO_FREE_GIB (free space used for the ISO folder when set)
#
# Safety:
#   * check/plan only ever run read-only commands: `VBoxManage --version`,
#     `VBoxManage list vms`, `VBoxManage showvminfo NAME --machinereadable`,
#     `virsh --version`, plus /proc, /dev/kvm, nproc and df.  Every VBoxManage
#     call has a timeout and is captured through a temp file (never a pipe), so
#     a leftover VirtualBox daemon cannot keep the caller alive.
#   * VM GUI binaries (vmware, gnome-boxes) are never executed.
#   * create-vm creates a VM shell; it never runs startvm/controlvm, never
#     starts Windows and never downloads anything.
#   * install-manager only runs the repository's m2tw-deps.sh helper and only
#     after consent (or --yes).
#   * nothing is written outside a temporary directory, except the VM files
#     create-vm creates in M2TW_VM_DIR after confirmation.
#
# JSON modes (all have "schema": 1; stdout is the JSON document, diagnostics go
# to stderr):
#   check            ok, virtualization{}, managers[], vms[], build_vm{},
#                    recommendations[], notes[]
#   plan             ok, requirements{manager,iso,vm,guest,ram,cpu,time},
#                    space{vm_dir,vm_dir_free_bytes,iso_dir,iso_dir_free_bytes,
#                    host_required_bytes,host_recommended_bytes,ok}, notes[]
#   install-manager  ok, manager, command, exit
#   create-vm        ok, dry_run, vm{name,dir,disk_gb,memory_mib,cpus,iso},
#                    commands[], next_steps[]
#   guide            ok, requirements[], assisted_path[], manual_path[],
#                    after_windows[], verification[], safety[]
#   setup            schema, ok, mode, guide_only, check{}, actions[], notes[]
#
# Exit codes:
#   0  ready / plan fits / guide printed / install ok / VM created /
#      setup completed or deliberately skipped (declined, guide-only, non-TTY
#      pointer)
#   1  check: something is missing; plan: does not fit host space; create-vm:
#      refused (no manager, VM name taken, ISO missing, not enough free space);
#      install-manager: install failed; setup: an attempted step failed
#   2  usage error, or consent needed in a non-interactive environment (the
#      exact command to run is printed)
#   3  environment/internal error (e.g. VBoxManage command failed)
#
# This file is executed directly (or through bash); it is not sourced.

set -uo pipefail
export LC_ALL=C

PROG=${0##*/}
TITLE="M2TW VM setup"
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
PIPELINE_DIR=${M2TW_PIPELINE_DIR:-$(cd -- "$SCRIPT_DIR/.." >/dev/null 2>&1 && pwd -P)}
PIPELINE_CONFIG="$PIPELINE_DIR/pipeline/config.env"

# --- configurable commands --------------------------------------------------
VBOXMANAGE=${M2TW_VBOXMANAGE:-VBoxManage}
VM_DEPS_SH=${M2TW_VM_DEPS_SH:-$SCRIPT_DIR/m2tw-deps.sh}
ZENITY=${M2TW_VM_ZENITY:-zenity}

# Every VBoxManage call gets a timeout like the launcher's `timeout 30`.
VBOX_TIMEOUT=30
# virsh version probes are cheap; keep them short too.
PROBE_TIMEOUT=10

# --- documented requirement figures ----------------------------------------
DISK_GB_DEFAULT=80
MEMORY_MAX_DEFAULT_MIB=12288
MEMORY_FLOOR_MIB=4096
MEMORY_MIN_MIB=8192           # 8 GiB documented minimum
MEMORY_RECOMMENDED_MIB=12288  # 12 GiB
CPUS_MAX_DEFAULT=8
CPUS_FLOOR=2
CPUS_MIN=4                    # 4 vCPU documented minimum
CPUS_RECOMMENDED=8
HOST_RAM_MIN_MIB=8192
HOST_RAM_RECOMMENDED_MIB=16384
ISO_GIB=${M2TW_VM_ISO_GIB:-6.5}
GUEST_GIB=${M2TW_VM_GUEST_GIB:-60}
HOST_RESERVE_GIB=${M2TW_VM_HOST_RESERVE_GIB:-20}
GUEST_PREREQ_DOWNLOAD_GIB=${M2TW_VM_GUEST_PREREQ_DOWNLOAD_GIB:-9}
GUEST_PREREQ_INSTALL_GIB=${M2TW_VM_GUEST_PREREQ_INSTALL_GIB:-23}
WINDOWS_INSTALL_TIME="30-60 min"
PROVISION_TIME="30-60+ min"

# --- pieces filled in from command line / environment / config -------------
MODE=""
JSON=0
YES=0
DRY_RUN=0
FORCE=0
GUIDE_ONLY=0
NAME_ARG=""
ISO_ARG=""
DISK_ARG=""
MEM_ARG=""
CPU_ARG=""

BUILD_VM_NAME=""
CONFIG_VM_NAME=""
CONFIG_MIN_GUEST_GB=""
CONFIG_SSH_HOST="127.0.0.1"
CONFIG_SSH_PORT="2222"
VM_DIR=""
ISO_PATH=""
MIN_GUEST_GB=20
TMPD=""

# detection results
VIRT_ARCH=""
VIRT_KVM=0
VIRT_VMX_SVM=0
VIRT_RAM_BYTES=0
VIRT_RAM_OK=0
MGR_ID=()
MGR_NAME=()
MGR_CMD=()
MGR_INSTALLED=()
MGR_VERSION=()
MGR_RECOMMENDED=()
VM_NAMES=()
VM_STATES=()
VM_OSTYPES=()
VM_COUNT=0
BUILD_VM_FOUND=0
BUILD_VM_STATE=""
BUILD_VM_OSTYPE=""
CHECK_RECS=()
CHECK_NOTES=()

# plan results
PLAN_HOST_RAM_MIB=0
PLAN_HOST_CPUS=0
PLAN_DISK_GB=0
PLAN_MEMORY_MIB=0
PLAN_CPUS=0
PLAN_CPUS_OK=0
MGR_DL_BYTES=0
MGR_IL_BYTES=0
MGR_SIZE_SOURCE="unavailable"
MGR_SIZE_NOTE=""
PLAN_VM_FREE=0
PLAN_ISO_FREE=0
PLAN_HOST_REQUIRED=0
PLAN_HOST_RECOMMENDED=0
PLAN_SPACE_OK=0
PLAN_NOTES=()

# create-vm / install-manager results
CMDS=()
CMD_COUNT=0
NEXT_STEPS=()
CREATE_STATUS=""
INSTALL_STATUS=""
INSTALL_CMD=""
INSTALL_RC=0
ACTION_NOTES=()
SETUP_FAILED=0

# --- output helpers ---------------------------------------------------------
# say/info go to stderr in --json mode so stdout stays a pure JSON document.
say()  { printf '[m2tw-vm] %s\n' "$*"; }
info() {
    if [ "$JSON" -eq 1 ]; then
        printf '[m2tw-vm] %s\n' "$*" >&2
    else
        printf '[m2tw-vm] %s\n' "$*"
    fi
}
warn() { printf '[m2tw-vm] warning: %s\n' "$*" >&2; }
err()  { printf '[m2tw-vm] error: %s\n' "$*" >&2; }

usage_short() {
    printf 'usage: %s check|plan|guide|install-manager|create-vm|setup [--json] [--yes] [--help]\n' "$PROG" >&2
}

usage() {
    cat <<'EOF'
m2tw-vm-setup.sh - Linux host helper for the Windows build VM of the
REX/M2EX auto-build tool.

Usage:
  m2tw-vm-setup.sh check [--json]
        Read-only report: CPU/virtualization features, installed VM managers
        (VirtualBox, VMware, KVM/QEMU+libvirt, GNOME Boxes) and the Windows
        build VM.  Never prompts.  Exit 0 when a usable manager and the build
        VM are ready, 1 when something is missing (JSON is still printed).

  m2tw-vm-setup.sh plan [--json]
        Read-only requirement + space estimate: VirtualBox package size (from
        launcher/m2tw-deps.sh), user-supplied Windows 11 x64 ISO (~6.5 GiB),
        default 80 GiB sparse VM disk (~60 GiB planned use), guest free-space
        minimum (20 GiB from pipeline/config.env), guest toolchain
        prerequisites (~9 GiB download / ~23 GiB installed), host RAM/vCPU
        minimums and recommendations, time estimates, and the free space of
        the VM folder.  Exit 0 when it fits, 1 when it theoretically does not,
        2 usage error.

  m2tw-vm-setup.sh guide [--json]
        Print the same short guidance as launcher/VM-SETUP.md (requirements,
        assisted and manual setup paths, what to do after Windows is installed,
        how to verify).  No probes, no prompts.  Exit 0.

  m2tw-vm-setup.sh install-manager [--yes] [--json]
        Install VirtualBox (the recommended manager) through
        launcher/m2tw-deps.sh (--only virtualbox).  Asks for consent first; a
        non-interactive environment without --yes prints the exact command to
        run and exits 2.  Never runs a package manager directly.

  m2tw-vm-setup.sh create-vm [options]
        Create a VirtualBox VM shell only.  It registers the VM, its disk, a
        SATA controller, the Windows 11 ISO attachment and the NAT SSH
        port-forward, then prints the manual Windows-install + provisioning
        guide.  It NEVER starts the VM, installs Windows or downloads an ISO.
        Options:
          --name NAME      VM name (default: M2TW_VM_NAME / pipeline VM_NAME /
                           windows11)
          --iso PATH       Windows 11 x64 ISO (or M2TW_VM_ISO).  Required for a
                           real create, optional for --dry-run.
          --disk-gb N      disk size in GiB (default M2TW_VM_DISK_GB / 80)
          --memory-mib N   VM RAM in MiB (default min(12288, host-4096), floor
                           4096)
          --cpus N         vCPUs (default min(8, host logical CPUs - 2), floor 2)
          --dry-run        print the exact VBoxManage command lines and change
                           nothing (no probe, no write)
          --force          create even when the free-space preflight fails
          --yes            do not ask for confirmation
          --json           machine-readable result
        Exit 0 created/dry-run, 1 refused (missing manager/ISO/space or name
        already used), 2 usage or consent needed non-interactively, 3 a
        VBoxManage command failed.

  m2tw-vm-setup.sh setup [--yes] [--guide-only] [--json]
        Interactive consent wizard: ask first, then check, print the report,
        offer the VirtualBox install (default recommendation), re-check, then
        offer the VM shell creation + guide, the guide alone, or skip.  It
        never starts the VM.  With --guide-only it only prints the guide.
        --yes answers yes to prompts (automation/tests).
        Non-interactive (no terminal and no desktop session) WITHOUT --yes:
        it probes nothing, changes nothing, prints a short pointer plus the
        requirements summary and exits 0.  With --yes a non-interactive run may
        probe/act (automation) but still never starts the VM.
        Exit 0 completed or deliberately skipped, 1 an attempted step failed,
        2 usage error.

Environment:
  M2TW_VBOXMANAGE        VBoxManage binary (default: VBoxManage)
  M2TW_VM_DEPS_SH        dependency helper (default: <script dir>/m2tw-deps.sh)
  M2TW_VM_ZENITY         zenity binary for desktop prompts (default: zenity)
  M2TW_VM_DIR            VM folder (default: $HOME/.local/share/m2tw-vms)
  M2TW_VM_ISO            Windows 11 x64 ISO path (user-supplied)
  M2TW_VM_DISK_GB        default VM disk size in GiB (default: 80)
  M2TW_VM_MEMORY_MIB     VM RAM in MiB (default: min(12288, host-4096), floor 4096)
  M2TW_VM_CPUS           VM vCPUs (default: min(8, host logical CPUs - 2), floor 2)
  M2TW_VM_NAME           build VM name (default: pipeline/config.env VM_NAME,
                         else windows11)
  M2TW_PIPELINE_DIR      tool root holding pipeline/config.env (default: the
                         parent folder of this script)
  M2TW_VM_SETUP          auto|1|0 (setup defaults; 1 = --yes, 0 = guide only;
                         consumed by the launcher VM health preflight)

Size constants (overridable so plans/tests are deterministic):
  M2TW_VM_ISO_GIB                      Windows 11 ISO estimate (default 6.5)
  M2TW_VM_GUEST_GIB                    planned VM disk use (default 60)
  M2TW_VM_HOST_RESERVE_GIB             free space kept free (default 20)
  M2TW_VM_GUEST_PREREQ_DOWNLOAD_GIB    guest toolchain download (default 9)
  M2TW_VM_GUEST_PREREQ_INSTALL_GIB     guest toolchain installed (default 23)
  M2TW_VM_HOST_REQUIRED_GIB            override required free-space total
  M2TW_VM_HOST_RAM_MIN_MIB             host RAM minimum (default 8192)
  M2TW_VM_HOST_RAM_RECOMMENDED_MIB     host RAM recommendation (default 16384)

Read-only detection overrides (tests / unusual hosts):
  M2TW_VM_ARCH, M2TW_VM_KVM (0|1), M2TW_VM_VMX_SVM (0|1),
  M2TW_VM_HOST_RAM_MIB, M2TW_VM_HOST_CPUS, M2TW_VM_FREE_GIB,
  M2TW_VM_ISO_FREE_GIB

Requirement figures (also in launcher/VM-SETUP.md):
  manager        VirtualBox 7.x (recommended; other managers are detected but
                 the tool only creates VirtualBox VMs)
  Windows ISO    Windows 11 x64, ~6.5 GiB download, user-supplied (never
                 downloaded by this tool)
  VM disk        default 80 GiB sparse VDI, ~60 GiB planned use; the Windows
                 guest needs MIN_GUEST_FREE_GB (20 GiB) free for a build
  host space     at least ~80 GiB free in the VM folder filesystem
                 (100+ GiB recommended)
  host RAM       8 GiB minimum, 16+ GiB recommended; VM memory 8-12 GiB
  vCPU           4 minimum, 8 recommended (leave 2+ host cores)
  guest prereqs  Visual Studio 2026 Build Tools + Windows 11 SDK + vcpkg ~=
                 9 GiB download / ~23 GiB installed (build-guide/BUILD-GUIDE.md)
  time           Windows install 30-60 min manual; provisioning + first build
                 30-60+ min

Exit codes: see the per-command notes above.  General: 0 ok, 1 something
missing/refused/failed, 2 usage, 3 environment/internal error.

Read-only probes are time-limited (VBoxManage: 30 s) and captured through temp
files, never pipes.  JSON modes print one document on stdout (schema 1) and
send every diagnostic to stderr.  Nothing is written outside a temporary
directory except the VM files create-vm creates in M2TW_VM_DIR after
confirmation.
EOF
}

# --- small helpers ----------------------------------------------------------
is_uint() { # is_uint VALUE -> 0 when a non-negative whole number
    case ${1:-} in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

is_positive_num() { # is_positive_num VALUE -> whole or decimal > 0
    case ${1:-} in
        ''|.|*[!0-9.]*|*.*.*) return 1 ;;
    esac
    awk -v v="$1" 'BEGIN { exit !((v + 0) > 0) }'
}

json_string() {
    local s=${1:-}
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\r'/\\r}
    s=${s//$'\t'/\\t}
    printf '"%s"' "$s"
}

bool_str() { if [ "${1:-0}" -eq 1 ]; then printf 'true'; else printf 'false'; fi; }

json_string_array() {
    local first=1 item
    printf '['
    for item in "$@"; do
        [ "$first" -eq 1 ] || printf ','
        first=0
        json_string "$item"
    done
    printf ']'
}

fmt_bytes() { # human-readable size
    awk -v b="${1:-0}" 'BEGIN {
        if (b >= 1073741824) printf "%.1f GiB", b / 1073741824
        else if (b >= 1048576) printf "%.1f MiB", b / 1048576
        else if (b >= 1024) printf "%.1f KiB", b / 1024
        else printf "%d B", b
    }'
}

gib_to_bytes() { awk -v g="${1:-0}" 'BEGIN { printf "%.0f", g * 1073741824 }'; }

expand_tilde() { # expand a leading ~/ to $HOME (users type paths with ~)
    local p=${1:-}
    case "$p" in
        '~')   printf '%s' "$HOME" ;;
        '~/'*) printf '%s/%s' "$HOME" "${p#\~/}" ;;
        *)     printf '%s' "$p" ;;
    esac
}

trim_ws() { printf '%s' "${1:-}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }

# --- scratch directory ------------------------------------------------------
cleanup() {
    if [ -n "${TMPD:-}" ] && [ -d "$TMPD" ]; then
        rm -rf -- "$TMPD"
    fi
}
init_scratch() {
    TMPD=$(mktemp -d "${TMPDIR:-/tmp}/m2tw-vm-setup.XXXXXX") || {
        err 'cannot create a temporary directory'
        exit 3
    }
    trap cleanup EXIT
}

# --- read-only probes -------------------------------------------------------
have_cmd() { # have_cmd PATH_OR_NAME
    case ${1:-} in
        '') return 1 ;;
        */*) [ -x "$1" ] ;;
        *) command -v -- "$1" >/dev/null 2>&1 ;;
    esac
}

# run_probe TIMEOUT OUTFILE COMMAND... - run a read-only command with a timeout,
# writing stdout+stderr to OUTFILE.  Always a temp file, never a pipe: left-over
# VirtualBox daemons otherwise inherit the pipe and can keep a caller waiting.
run_probe() {
    local t=$1 out=$2
    shift 2
    : >"$out" 2>/dev/null || true
    if have_cmd timeout; then
        timeout "$t" "$@" >"$out" 2>&1 9>&-
    else
        "$@" >"$out" 2>&1 9>&-
    fi
}

detect_host_ram_mib() {
    if is_uint "${M2TW_VM_HOST_RAM_MIB:-}"; then
        printf '%s' "$M2TW_VM_HOST_RAM_MIB"
        return 0
    fi
    local kb
    kb=$(sed -n 's/^MemTotal:[[:space:]]*\([0-9][0-9]*\).*/\1/p' /proc/meminfo 2>/dev/null | head -1)
    if is_uint "$kb"; then
        printf '%s' $((kb / 1024))
    else
        printf '0'
    fi
}

detect_host_cpus() {
    if is_uint "${M2TW_VM_HOST_CPUS:-}"; then
        printf '%s' "$M2TW_VM_HOST_CPUS"
        return 0
    fi
    local n=""
    n=$(nproc 2>/dev/null || true)
    if ! is_uint "$n"; then
        n=$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)
    fi
    if is_uint "$n"; then printf '%s' "$n"; else printf '0'; fi
}

probe_virtualization() {
    if [ -n "${M2TW_VM_ARCH:-}" ]; then
        VIRT_ARCH=$M2TW_VM_ARCH
    else
        VIRT_ARCH=$(uname -m 2>/dev/null || printf 'unknown')
    fi
    case ${M2TW_VM_KVM:-} in
        1) VIRT_KVM=1 ;;
        0) VIRT_KVM=0 ;;
        '')
            if [ -e /dev/kvm ] && [ -r /dev/kvm ]; then VIRT_KVM=1; else VIRT_KVM=0; fi
            ;;
    esac
    case ${M2TW_VM_VMX_SVM:-} in
        1) VIRT_VMX_SVM=1 ;;
        0) VIRT_VMX_SVM=0 ;;
        '')
            if grep -m1 -qE '^flags[[:space:]]*:.*[[:space:]](vmx|svm)([[:space:]]|$)' /proc/cpuinfo 2>/dev/null; then
                VIRT_VMX_SVM=1
            else
                VIRT_VMX_SVM=0
            fi
            ;;
    esac
    local ram_mib
    ram_mib=$(detect_host_ram_mib)
    is_uint "$ram_mib" || ram_mib=0
    VIRT_RAM_BYTES=$((ram_mib * 1048576))
    VIRT_RAM_OK=0
    [ "$VIRT_RAM_BYTES" -ge $((HOST_RAM_MIN_MIB * 1048576)) ] && VIRT_RAM_OK=1
}

detect_managers() {
    MGR_ID=(virtualbox vmware kvm-qemu-libvirt gnome-boxes)
    MGR_NAME=("VirtualBox" "VMware Workstation/Player" "KVM/QEMU (libvirt)" "GNOME Boxes")
    MGR_CMD=("$VBOXMANAGE" "vmrun" "virsh" "gnome-boxes")
    MGR_INSTALLED=(0 0 0 0)
    MGR_VERSION=("" "" "" "")
    MGR_RECOMMENDED=(1 0 0 0)
    local out ver

    # VirtualBox is the manager the pipeline uses.  M2TW_VBOXMANAGE points both
    # detection and the later commands at the same binary (tests/other installs).
    if have_cmd "$VBOXMANAGE"; then
        MGR_INSTALLED[0]=1
        out="$TMPD/vbox-version.out"
        run_probe "$VBOX_TIMEOUT" "$out" "$VBOXMANAGE" --version
        ver=$(sed -n '1p' "$out" 2>/dev/null | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        [ -n "$ver" ] && MGR_VERSION[0]=$ver
    fi
    # VMware is detection only: running `vmware`/`vmrun` may start the GUI.
    if have_cmd vmrun || have_cmd vmware; then
        MGR_INSTALLED[1]=1
    fi
    # KVM/QEMU + libvirt: `virsh --version` is a safe read-only probe.
    if have_cmd virsh; then
        MGR_INSTALLED[2]=1
        out="$TMPD/virsh-version.out"
        run_probe "$PROBE_TIMEOUT" "$out" virsh --version
        ver=$(sed -n '1p' "$out" 2>/dev/null | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        [ -n "$ver" ] && MGR_VERSION[2]=$ver
    elif have_cmd qemu-system-x86_64; then
        MGR_INSTALLED[2]=1
    fi
    # GNOME Boxes is detection only: `gnome-boxes --version` launches the GUI.
    if have_cmd gnome-boxes; then
        MGR_INSTALLED[3]=1
    fi
}

# ostype_display RAW - the human name for the VirtualBox ostype id.
ostype_display() {
    case ${1:-} in
        Windows11_64) printf 'Windows 11 (64-bit)' ;;
        Windows11)    printf 'Windows 11 (32-bit)' ;;
        Windows10_64) printf 'Windows 10 (64-bit)' ;;
        Windows10)    printf 'Windows 10 (32-bit)' ;;
        Win7_64)      printf 'Windows 7 (64-bit)' ;;
        Win7)         printf 'Windows 7 (32-bit)' ;;
        WindowsXP_64) printf 'Windows XP (64-bit)' ;;
        WindowsXP)    printf 'Windows XP (32-bit)' ;;
        '')           printf '' ;;
        *)            printf '%s' "${1:-}" ;;
    esac
}

is_windows_ostype() { # DISPLAY RAW
    case "$1 $2" in
        *[Ww]indows*) return 0 ;;
        *) return 1 ;;
    esac
}

# probe_vbox_vms - read-only listing of the registered VirtualBox VMs.
probe_vbox_vms() {
    VM_NAMES=()
    VM_STATES=()
    VM_OSTYPES=()
    VM_COUNT=0
    [ "${MGR_INSTALLED[0]:-0}" -eq 1 ] || return 0
    local list="$TMPD/vbox-list.out" line name info state ostype
    run_probe "$VBOX_TIMEOUT" "$list" "$VBOXMANAGE" list vms
    while IFS= read -r line; do
        case "$line" in
            \"*) ;;
            *) continue ;;
        esac
        name=${line#\"}
        name=${name%%\"*}
        [ -n "$name" ] || continue
        info="$TMPD/vbox-info.out"
        run_probe "$VBOX_TIMEOUT" "$info" "$VBOXMANAGE" showvminfo "$name" --machinereadable
        state=$(sed -n 's/^VMState="\(.*\)"$/\1/p' "$info" 2>/dev/null | head -1)
        ostype=$(sed -n 's/^ostype="\(.*\)"$/\1/p' "$info" 2>/dev/null | head -1)
        VM_NAMES+=("$name")
        VM_STATES+=("${state:-unknown}")
        VM_OSTYPES+=("${ostype:-}")
        VM_COUNT=$((VM_COUNT + 1))
    done <"$list"
}

resolve_build_vm() {
    BUILD_VM_FOUND=0
    BUILD_VM_STATE=""
    BUILD_VM_OSTYPE=""
    local i
    for i in "${!VM_NAMES[@]}"; do
        if [ "${VM_NAMES[$i]}" = "$BUILD_VM_NAME" ]; then
            BUILD_VM_FOUND=1
            BUILD_VM_STATE=${VM_STATES[$i]}
            BUILD_VM_OSTYPE=${VM_OSTYPES[$i]}
            return 0
        fi
    done
}

build_vm_is_ready() {
    [ "${MGR_INSTALLED[0]:-0}" -eq 1 ] || return 1
    [ "$BUILD_VM_FOUND" -eq 1 ] || return 1
    is_windows_ostype "$(ostype_display "$BUILD_VM_OSTYPE")" "$BUILD_VM_OSTYPE" || return 1
    return 0
}

# free_bytes_for PATH [OVERRIDE_GIB] - free bytes of the filesystem holding
# PATH.  The override (M2TW_VM_ISO_FREE_GIB) and M2TW_VM_FREE_GIB keep the plan
# deterministic in tests; otherwise df is used on the nearest existing folder.
free_bytes_for() {
    local path=${1:-} override=${2:-} dir out
    if [ -n "$override" ]; then
        gib_to_bytes "$override"
        return 0
    fi
    if [ -n "${M2TW_VM_FREE_GIB:-}" ]; then
        gib_to_bytes "$M2TW_VM_FREE_GIB"
        return 0
    fi
    [ -n "$path" ] || { printf '0'; return 0; }
    dir=$path
    [ -d "$dir" ] || dir=$(dirname -- "$path" 2>/dev/null || true)
    while [ -n "$dir" ] && [ ! -d "$dir" ]; do
        case "$dir" in
            /|.) dir=""; break ;;
        esac
        dir=$(dirname -- "$dir" 2>/dev/null || true)
    done
    if [ -z "$dir" ] || [ ! -d "$dir" ]; then
        printf '0'
        return 0
    fi
    out=$(df -P -B1 -- "$dir" 2>/dev/null | awk 'NR==2 { print $4 }' | tr -d '[:space:]')
    if is_uint "$out"; then printf '%s' "$out"; else printf '0'; fi
}

# load_pipeline_config - read VM_NAME / MIN_GUEST_FREE_GB / SSH_HOST / SSH_PORT
# from pipeline/config.env with a throw-away bash subshell (same pattern as the
# launcher; no side effects on this shell) and fall back to 20/127.0.0.1/2222.
load_pipeline_config() {
    CONFIG_VM_NAME=""
    CONFIG_MIN_GUEST_GB=""
    CONFIG_SSH_HOST="127.0.0.1"
    CONFIG_SSH_PORT="2222"
    [ -r "$PIPELINE_CONFIG" ] || return 0
    local dump line
    dump=$(bash -c 'source "$1" >/dev/null 2>&1; printf "%s\n" \
        "VM_NAME=${VM_NAME:-}" \
        "MIN_GUEST_FREE_GB=${MIN_GUEST_FREE_GB:-}" \
        "SSH_HOST=${SSH_HOST:-127.0.0.1}" \
        "SSH_PORT=${SSH_PORT:-2222}"' _ "$PIPELINE_CONFIG" 2>/dev/null) || true
    while IFS= read -r line; do
        case "$line" in
            VM_NAME=*)            CONFIG_VM_NAME=$(trim_ws "${line#VM_NAME=}") ;;
            MIN_GUEST_FREE_GB=*)  CONFIG_MIN_GUEST_GB=$(trim_ws "${line#MIN_GUEST_FREE_GB=}") ;;
            SSH_HOST=*)           CONFIG_SSH_HOST=$(trim_ws "${line#SSH_HOST=}") ;;
            SSH_PORT=*)           CONFIG_SSH_PORT=$(trim_ws "${line#SSH_PORT=}") ;;
        esac
    done <<<"$dump"
}

resolve_settings() {
    load_pipeline_config
    BUILD_VM_NAME=${M2TW_VM_NAME:-${CONFIG_VM_NAME:-windows11}}
    BUILD_VM_NAME=$(trim_ws "$BUILD_VM_NAME")
    [ -n "$BUILD_VM_NAME" ] || BUILD_VM_NAME=windows11

    if [ -n "${NAME_ARG:-}" ]; then
        BUILD_VM_NAME=$NAME_ARG
    fi
    if is_uint "$CONFIG_MIN_GUEST_GB" && [ "$CONFIG_MIN_GUEST_GB" -gt 0 ]; then
        MIN_GUEST_GB=$CONFIG_MIN_GUEST_GB
    else
        MIN_GUEST_GB=20
    fi
    VM_DIR=$(expand_tilde "${M2TW_VM_DIR:-$HOME/.local/share/m2tw-vms}")
    ISO_PATH=$(expand_tilde "${ISO_ARG:-${M2TW_VM_ISO:-}}")
    # VBoxManage wants absolute --basefolder/--medium paths; make relative
    # user-supplied paths absolute against the current directory.
    local cwd=${PWD:-}
    [ -n "$cwd" ] || cwd=$(pwd)
    case "$VM_DIR" in
        /*) ;;
        *) VM_DIR="$cwd/$VM_DIR" ;;
    esac
    if [ -n "$ISO_PATH" ]; then
        case "$ISO_PATH" in
            /*) ;;
            *) ISO_PATH="$cwd/$ISO_PATH" ;;
        esac
    fi
}

# --- request validation -----------------------------------------------------
usage_error() {
    err "$*"
    usage_short
    exit 2
}

validate_env() {
    local name val
    for name in M2TW_VM_DISK_GB M2TW_VM_MEMORY_MIB M2TW_VM_CPUS; do
        val=${!name:-}
        if [ -n "$val" ]; then
            is_uint "$val" || { err "$name must be a whole number (got '$val')"; exit 2; }
        fi
    done
    if [ -n "${M2TW_VM_DISK_GB:-}" ]; then
        [ "$M2TW_VM_DISK_GB" -ge 1 ] && [ "$M2TW_VM_DISK_GB" -le 65536 ] \
            || { err "M2TW_VM_DISK_GB must be between 1 and 65536 (got $M2TW_VM_DISK_GB)"; exit 2; }
    fi
    if [ -n "${M2TW_VM_MEMORY_MIB:-}" ]; then
        [ "$M2TW_VM_MEMORY_MIB" -ge 512 ] && [ "$M2TW_VM_MEMORY_MIB" -le 1048576 ] \
            || { err "M2TW_VM_MEMORY_MIB must be between 512 and 1048576 (got $M2TW_VM_MEMORY_MIB)"; exit 2; }
        [ $((M2TW_VM_MEMORY_MIB % 4)) -eq 0 ] \
            || { err "M2TW_VM_MEMORY_MIB must be a multiple of 4 (VirtualBox rounds it otherwise)"; exit 2; }
    fi
    if [ -n "${M2TW_VM_CPUS:-}" ]; then
        [ "$M2TW_VM_CPUS" -ge 1 ] && [ "$M2TW_VM_CPUS" -le 256 ] \
            || { err "M2TW_VM_CPUS must be between 1 and 256 (got $M2TW_VM_CPUS)"; exit 2; }
    fi
    for name in M2TW_VM_ISO_GIB M2TW_VM_GUEST_GIB M2TW_VM_HOST_RESERVE_GIB \
                M2TW_VM_GUEST_PREREQ_DOWNLOAD_GIB M2TW_VM_GUEST_PREREQ_INSTALL_GIB; do
        val=${!name:-}
        if [ -n "$val" ]; then
            is_positive_num "$val" \
                || { err "$name must be a positive number of GiB (got '$val')"; exit 2; }
        fi
    done
    for name in M2TW_VM_HOST_REQUIRED_GIB M2TW_VM_HOST_RAM_MIN_MIB \
                M2TW_VM_HOST_RAM_RECOMMENDED_MIB M2TW_VM_HOST_RAM_MIB \
                M2TW_VM_HOST_CPUS M2TW_VM_ISO_FREE_GIB; do
        val=${!name:-}
        if [ -n "$val" ]; then
            is_positive_num "$val" \
                || { err "$name must be a positive number (got '$val')"; exit 2; }
        fi
    done
    for name in M2TW_VM_KVM M2TW_VM_VMX_SVM; do
        case ${!name:-} in
            ''|0|1) ;;
            *) err "$name must be 0 or 1 (got '${!name:-}')"; exit 2 ;;
        esac
    done
    case ${M2TW_VM_SETUP:-auto} in
        auto|1|0) ;;
        *) err "M2TW_VM_SETUP must be auto, 1 or 0 (got '${M2TW_VM_SETUP}')"; exit 2 ;;
    esac
}

validate_names() {
    case "$BUILD_VM_NAME" in
        ''|*/*|*\\*|*\"*|*$'\n'*|*$'\r'*)
            usage_error "invalid VM name: '$BUILD_VM_NAME' (no slashes, quotes or newlines)"
            ;;
    esac
}

validate_mode_options() {
    local opt
    if [ "$YES" -eq 1 ]; then
        case "$MODE" in
            install-manager|create-vm|setup) ;;
            *) usage_error '--yes is only valid with install-manager, create-vm and setup' ;;
        esac
    fi
    for opt in DRY_RUN FORCE; do
        if [ "${!opt}" -eq 1 ] && [ "$MODE" != create-vm ]; then
            case "$opt" in
                DRY_RUN) usage_error '--dry-run is only valid with create-vm' ;;
                FORCE)   usage_error '--force is only valid with create-vm' ;;
            esac
        fi
    done
    if [ -n "$NAME_ARG$ISO_ARG$DISK_ARG$MEM_ARG$CPU_ARG" ] && [ "$MODE" != create-vm ]; then
        usage_error '--name/--iso/--disk-gb/--memory-mib/--cpus are only valid with create-vm'
    fi
    if [ "$GUIDE_ONLY" -eq 1 ] && [ "$MODE" != setup ]; then
        usage_error '--guide-only is only valid with setup'
    fi
}

# --- create-vm option values ------------------------------------------------
# resolve_disk_gb / resolve_memory_mib / resolve_cpus — command line wins, then
# the environment, then the documented defaults.
default_disk_gb() {
    if [ -n "${DISK_ARG:-}" ]; then
        printf '%s' "$DISK_ARG"
    elif is_uint "${M2TW_VM_DISK_GB:-}"; then
        printf '%s' "$M2TW_VM_DISK_GB"
    else
        printf '%s' "$DISK_GB_DEFAULT"
    fi
}

default_memory_mib() {
    local host_ram_mib=${1:-0} mem
    if [ -n "${MEM_ARG:-}" ]; then
        printf '%s' "$MEM_ARG"
        return 0
    fi
    if is_uint "${M2TW_VM_MEMORY_MIB:-}"; then
        printf '%s' "$M2TW_VM_MEMORY_MIB"
        return 0
    fi
    mem=$((host_ram_mib - 4096))
    [ "$mem" -gt "$MEMORY_MAX_DEFAULT_MIB" ] && mem=$MEMORY_MAX_DEFAULT_MIB
    [ "$mem" -lt "$MEMORY_FLOOR_MIB" ] && mem=$MEMORY_FLOOR_MIB
    printf '%s' "$mem"
}

default_cpus() {
    local host_cpus=${1:-0} cpus
    if [ -n "${CPU_ARG:-}" ]; then
        printf '%s' "$CPU_ARG"
        return 0
    fi
    if is_uint "${M2TW_VM_CPUS:-}"; then
        printf '%s' "$M2TW_VM_CPUS"
        return 0
    fi
    cpus=$((host_cpus - 2))
    [ "$cpus" -gt "$CPUS_MAX_DEFAULT" ] && cpus=$CPUS_MAX_DEFAULT
    [ "$cpus" -lt "$CPUS_FLOOR" ] && cpus=$CPUS_FLOOR
    printf '%s' "$cpus"
}

# --- check ------------------------------------------------------------------
build_check_recommendations() {
    CHECK_RECS=()
    [ "${MGR_INSTALLED[0]:-0}" -eq 1 ] || CHECK_RECS+=("install-virtualbox")
    if [ "$BUILD_VM_FOUND" -eq 0 ]; then
        CHECK_RECS+=("create-build-vm")
    elif ! is_windows_ostype "$(ostype_display "$BUILD_VM_OSTYPE")" "$BUILD_VM_OSTYPE"; then
        CHECK_RECS+=("check-build-vm-ostype")
    fi
}

build_check_notes() {
    CHECK_NOTES=()
    local i other=""
    if [ "${MGR_INSTALLED[0]:-0}" -eq 0 ]; then
        CHECK_NOTES+=("VirtualBox is not installed; it is the recommended manager for the build VM")
        CHECK_NOTES+=("install it with: bash $SCRIPT_DIR/m2tw-vm-setup.sh install-manager")
    fi
    if [ "${MGR_INSTALLED[0]:-0}" -eq 1 ] && [ "$BUILD_VM_FOUND" -eq 0 ]; then
        CHECK_NOTES+=("the build VM '$BUILD_VM_NAME' is not registered in VirtualBox")
        CHECK_NOTES+=("create the VM shell with: bash $SCRIPT_DIR/m2tw-vm-setup.sh create-vm --dry-run")
    fi
    if [ "$BUILD_VM_FOUND" -eq 1 ] && ! is_windows_ostype "$(ostype_display "$BUILD_VM_OSTYPE")" "$BUILD_VM_OSTYPE"; then
        CHECK_NOTES+=("VM '$BUILD_VM_NAME' is not a Windows guest (ostype '${BUILD_VM_OSTYPE:-unknown}'); the build VM must be Windows 11 x64")
    fi
    for i in 1 2 3; do
        if [ "${MGR_INSTALLED[$i]:-0}" -eq 1 ]; then
            other+="${other:+, }${MGR_NAME[$i]}"
        fi
    done
    if [ -n "$other" ]; then
        CHECK_NOTES+=("also detected: $other (detection only; this tool creates VirtualBox VMs)")
    fi
    if [ "$BUILD_VM_FOUND" -eq 1 ]; then
        case "${BUILD_VM_STATE:-}" in
            ''|poweroff|running|paused) ;;
            *) CHECK_NOTES+=("the build VM '$BUILD_VM_NAME' is in state '${BUILD_VM_STATE}'; restore or power it off cleanly in VirtualBox before a build") ;;
        esac
    fi
    if [ "$VIRT_RAM_OK" -eq 0 ] && [ "$VIRT_RAM_BYTES" -gt 0 ]; then
        CHECK_NOTES+=("host RAM is $(fmt_bytes "$VIRT_RAM_BYTES"); the build needs at least 8 GiB (16+ GiB recommended)")
    elif [ "$VIRT_RAM_BYTES" -eq 0 ]; then
        CHECK_NOTES+=("host RAM could not be detected")
    fi
    if [ "${MGR_INSTALLED[0]:-0}" -eq 1 ] && [ "$VIRT_KVM" -eq 0 ]; then
        CHECK_NOTES+=("no usable /dev/kvm; VirtualBox uses VT-x/AMD-V directly (normally fine)")
    fi
    if [ "$VIRT_VMX_SVM" -eq 0 ]; then
        CHECK_NOTES+=("CPU virtualization (VT-x/AMD-V) was not reported by /proc/cpuinfo; enable it in the firmware if VirtualBox refuses to start")
    fi
}

emit_check_json() {
    local ok=0
    build_vm_is_ready && ok=1
    local i first windows isbuild vm_display
    printf '{"schema":1,"ok":%s,' "$(bool_str "$ok")"
    printf '"virtualization":{"arch":%s,"kvm_device":%s,"vmx_svm":%s,"ram_bytes":%d,"ram_ok":%s},' \
        "$(json_string "$VIRT_ARCH")" "$(bool_str "$VIRT_KVM")" \
        "$(bool_str "$VIRT_VMX_SVM")" "$VIRT_RAM_BYTES" "$(bool_str "$VIRT_RAM_OK")"
    printf '"managers":['
    first=1
    for i in "${!MGR_ID[@]}"; do
        [ "$first" -eq 1 ] || printf ','
        first=0
        printf '{"id":%s,"name":%s,"command":%s,"installed":%s,"version":%s,"recommended":%s}' \
            "$(json_string "${MGR_ID[$i]}")" \
            "$(json_string "${MGR_NAME[$i]}")" \
            "$(json_string "${MGR_CMD[$i]}")" \
            "$(bool_str "${MGR_INSTALLED[$i]}")" \
            "$(json_string "${MGR_VERSION[$i]}")" \
            "$(bool_str "${MGR_RECOMMENDED[$i]}")"
    done
    printf '],"vms":['
    first=1
    for i in "${!VM_NAMES[@]}"; do
        [ "$first" -eq 1 ] || printf ','
        first=0
        windows=0
        vm_display=$(ostype_display "${VM_OSTYPES[$i]}")
        is_windows_ostype "$vm_display" "${VM_OSTYPES[$i]}" && windows=1
        isbuild=0
        [ "${VM_NAMES[$i]}" = "$BUILD_VM_NAME" ] && isbuild=1
        printf '{"manager":"virtualbox","name":%s,"state":%s,"ostype":%s,"windows":%s,"build_vm":%s}' \
            "$(json_string "${VM_NAMES[$i]}")" \
            "$(json_string "${VM_STATES[$i]}")" \
            "$(json_string "$vm_display")" \
            "$(bool_str "$windows")" \
            "$(bool_str "$isbuild")"
    done
    printf '],"build_vm":{"manager":"virtualbox","name":%s,"found":%s,"state":%s},' \
        "$(json_string "$BUILD_VM_NAME")" "$(bool_str "$BUILD_VM_FOUND")" \
        "$(json_string "$BUILD_VM_STATE")"
    printf '"recommendations":'
    json_string_array "${CHECK_RECS[@]}"
    printf ',"notes":'
    json_string_array "${CHECK_NOTES[@]}"
    printf '}\n'
}

print_check_human() {
    local i windows vm_display
    printf 'VM setup check (read-only)\n\n'
    printf '  host         %s, %s RAM (minimum 8 GiB)%s, /dev/kvm %s, VT-x/AMD-V %s\n' \
        "${VIRT_ARCH:-unknown}" \
        "$(fmt_bytes "$VIRT_RAM_BYTES")" \
        "$([ "$VIRT_RAM_OK" -eq 1 ] && printf ' OK' || printf ' - below 8 GiB')" \
        "$([ "$VIRT_KVM" -eq 1 ] && printf present || printf absent)" \
        "$([ "$VIRT_VMX_SVM" -eq 1 ] && printf present || printf absent)"
    for i in "${!MGR_ID[@]}"; do
        if [ "${MGR_INSTALLED[$i]}" -eq 1 ]; then
            if [ -n "${MGR_VERSION[$i]}" ]; then
                printf '  %-12s installed - %s\n' "${MGR_NAME[$i]}" "${MGR_VERSION[$i]}"
            else
                printf '  %-12s installed\n' "${MGR_NAME[$i]}"
            fi
        else
            printf '  %-12s not installed\n' "${MGR_NAME[$i]}"
        fi
    done
    if [ "$VM_COUNT" -gt 0 ]; then
        printf '\n  VirtualBox VMs:\n'
        for i in "${!VM_NAMES[@]}"; do
            windows=0
            vm_display=$(ostype_display "${VM_OSTYPES[$i]}")
            is_windows_ostype "$vm_display" "${VM_OSTYPES[$i]}" && windows=1
            printf '    %-24s %-10s %s%s\n' \
                "${VM_NAMES[$i]}" "${VM_STATES[$i]}" \
                "${vm_display:-unknown ostype}" \
                "$([ "${VM_NAMES[$i]}" = "$BUILD_VM_NAME" ] && printf '  [build VM]')"
        done
    fi
    if [ "$BUILD_VM_FOUND" -eq 1 ]; then
        printf '\n  build VM     %s: found (%s, %s)\n' \
            "$BUILD_VM_NAME" "${BUILD_VM_STATE:-unknown}" \
            "$(ostype_display "$BUILD_VM_OSTYPE")"
    else
        printf '\n  build VM     %s: not found\n' "$BUILD_VM_NAME"
    fi
    if build_vm_is_ready; then
        printf '  result       ready\n\n'
        printf '  next: bash %s/pipeline/rex-vm.sh status  (or the launcher --vm-check)\n' "$PIPELINE_DIR"
    else
        printf '  result       not ready (%s)\n\n' "${CHECK_RECS[*]:-unknown}"
        for i in "${CHECK_RECS[@]}"; do
            case "$i" in
                install-virtualbox)
                    printf '  next: install VirtualBox: bash %s/m2tw-vm-setup.sh install-manager\n' "$SCRIPT_DIR" ;;
                create-build-vm)
                    printf '  next: create the VM shell: bash %s/m2tw-vm-setup.sh create-vm --dry-run\n' "$SCRIPT_DIR" ;;
                check-build-vm-ostype)
                    printf '  next: check the VM ostype: it must be Windows 11 x64\n' ;;
            esac
        done
    fi
    if [ "${#CHECK_NOTES[@]}" -gt 0 ]; then
        printf '\n  notes:\n'
        local note
        for note in "${CHECK_NOTES[@]}"; do
            printf '    - %s\n' "$note"
        done
    fi
}

cmd_check() {
    probe_virtualization
    detect_managers
    probe_vbox_vms
    resolve_build_vm
    build_check_recommendations
    build_check_notes
    if [ "$JSON" -eq 1 ]; then
        emit_check_json
    else
        print_check_human
    fi
    if build_vm_is_ready; then exit 0; else exit 1; fi
}

# --- plan -------------------------------------------------------------------
load_deps_plan_sizes() {
    # Desktop/host package metadata from launcher/m2tw-deps.sh --only virtualbox
    # (read-only: apt-get --print-uris / pacman -Si; never root, never installs).
    MGR_DL_BYTES=0
    MGR_IL_BYTES=0
    MGR_SIZE_SOURCE="unavailable"
    MGR_SIZE_NOTE=""
    if [ "${MGR_INSTALLED[0]:-0}" -eq 1 ]; then
        MGR_SIZE_SOURCE="not-needed"
        MGR_SIZE_NOTE="VirtualBox is already installed; no package download is needed"
        return 0
    fi
    if [ ! -f "$VM_DEPS_SH" ]; then
        MGR_SIZE_NOTE="dependency helper not found: $VM_DEPS_SH"
        return 0
    fi
    if ! have_cmd python3; then
        MGR_SIZE_NOTE="python3 is not available; package size estimate unavailable"
        return 0
    fi
    local out="$TMPD/deps-plan.json" rc=0 parser="$TMPD/parse-deps-plan.py" dl il source
    cat >"$parser" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    sys.exit(1)
if not isinstance(data, dict) or data.get("schema") != 1:
    sys.exit(1)
try:
    download = int(data.get("download_bytes") or 0)
    install = int(data.get("install_bytes") or 0)
except Exception:
    sys.exit(1)
print(download, install, data.get("source") or "unavailable")
PY
    run_probe 60 "$out" bash "$VM_DEPS_SH" plan --json --profile host --only virtualbox
    rc=$?
    if [ "$rc" -ne 0 ]; then
        MGR_SIZE_NOTE="package size estimate unavailable (m2tw-deps.sh plan exited $rc)"
        return 0
    fi
    if ! read -r dl il source < <(python3 "$parser" "$out" 2>/dev/null); then
        MGR_SIZE_NOTE="package size estimate unavailable (could not parse m2tw-deps.sh plan JSON)"
        return 0
    fi
    is_uint "$dl" || dl=0
    is_uint "$il" || il=0
    MGR_DL_BYTES=$dl
    MGR_IL_BYTES=$il
    MGR_SIZE_SOURCE=${source:-unavailable}
    case "$MGR_SIZE_SOURCE" in
        "apt-get --print-uris"|"pacman -Si")
            MGR_SIZE_NOTE="sizes are $MGR_SIZE_SOURCE estimates, not measured values" ;;
        *)
            MGR_SIZE_NOTE="package size estimate unavailable from the package manager" ;;
    esac
}

compute_plan_values() {
    PLAN_HOST_RAM_MIB=$(detect_host_ram_mib)
    is_uint "$PLAN_HOST_RAM_MIB" || PLAN_HOST_RAM_MIB=0
    PLAN_HOST_CPUS=$(detect_host_cpus)
    is_uint "$PLAN_HOST_CPUS" || PLAN_HOST_CPUS=0
    PLAN_DISK_GB=$(default_disk_gb)
    PLAN_MEMORY_MIB=$(default_memory_mib "$PLAN_HOST_RAM_MIB")
    PLAN_CPUS=$(default_cpus "$PLAN_HOST_CPUS")
    PLAN_CPUS_OK=0
    [ "$PLAN_HOST_CPUS" -ge "$CPUS_MIN" ] && PLAN_CPUS_OK=1
}

compute_space_plan() {
    local iso_dir="" iso_bytes required recommended
    iso_bytes=$(gib_to_bytes "$ISO_GIB")
    required=$(gib_to_bytes $(awk -v a="$GUEST_GIB" -v b="$HOST_RESERVE_GIB" 'BEGIN { printf "%.3f", a + b }'))
    if [ -n "${M2TW_VM_HOST_REQUIRED_GIB:-}" ]; then
        required=$(gib_to_bytes "$M2TW_VM_HOST_REQUIRED_GIB")
    fi
    recommended=$(awk -v r="$required" 'BEGIN { printf "%.0f", r + 20 * 1073741824 }')
    PLAN_HOST_REQUIRED=$required
    PLAN_HOST_RECOMMENDED=$recommended
    PLAN_VM_FREE=$(free_bytes_for "$VM_DIR")
    is_uint "$PLAN_VM_FREE" || PLAN_VM_FREE=0
    PLAN_ISO_FREE=0
    PLAN_SPACE_OK=1
    [ "$PLAN_VM_FREE" -ge "$PLAN_HOST_REQUIRED" ] || PLAN_SPACE_OK=0
    if [ -n "$ISO_PATH" ]; then
        iso_dir=$(dirname -- "$ISO_PATH" 2>/dev/null || true)
        if [ -n "$iso_dir" ]; then
            PLAN_ISO_FREE=$(free_bytes_for "$iso_dir" "${M2TW_VM_ISO_FREE_GIB:-}")
            is_uint "$PLAN_ISO_FREE" || PLAN_ISO_FREE=0
            # On the same filesystem the VM-folder total already covers the ISO;
            # only a separate filesystem needs its own free space.
            case "$iso_dir/" in
                "$VM_DIR"/*) : ;;
                *)
                    case "$VM_DIR/" in
                        "$iso_dir"/*) : ;;
                        *) [ "$PLAN_ISO_FREE" -ge "$iso_bytes" ] || PLAN_SPACE_OK=0 ;;
                    esac
                    ;;
            esac
        fi
    fi
}

build_plan_notes() {
    PLAN_NOTES=()
    PLAN_NOTES+=("the Windows 11 x64 ISO is user-supplied (~$(printf '%s' "$ISO_GIB") GiB); this tool never downloads it")
    PLAN_NOTES+=("the VM disk is sparse: the ${PLAN_DISK_GB} GiB VDI only uses what the guest writes; plan for ~${GUEST_GIB} GiB of growth")
    PLAN_NOTES+=("the Windows guest needs at least ${MIN_GUEST_GB} GiB free inside Windows for a build")
    PLAN_NOTES+=("guest toolchain prerequisites: Visual Studio 2026 Build Tools + Windows 11 SDK + vcpkg ~= ${GUEST_PREREQ_DOWNLOAD_GIB} GiB download / ${GUEST_PREREQ_INSTALL_GIB} GiB installed (build-guide/BUILD-GUIDE.md)")
    PLAN_NOTES+=("time: Windows install ${WINDOWS_INSTALL_TIME} (manual, from your ISO); provisioning + first build ${PROVISION_TIME}")
    if [ -n "$MGR_SIZE_NOTE" ]; then
        PLAN_NOTES+=("manager package: $MGR_SIZE_NOTE")
    fi
    if [ "${MGR_INSTALLED[0]:-0}" -eq 0 ]; then
        PLAN_NOTES+=("VirtualBox is not installed; install it with: bash $SCRIPT_DIR/m2tw-vm-setup.sh install-manager")
    fi
    if [ -z "$ISO_PATH" ]; then
        PLAN_NOTES+=("no Windows 11 ISO path is configured; set M2TW_VM_ISO or pass --iso to create-vm")
    elif [ ! -f "$ISO_PATH" ]; then
        PLAN_NOTES+=("the configured Windows 11 ISO was not found: $ISO_PATH")
    fi
    if [ ! -d "$VM_DIR" ]; then
        PLAN_NOTES+=("the VM folder does not exist yet; create-vm creates it: $VM_DIR")
    fi
    if [ "$VIRT_RAM_OK" -eq 0 ]; then
        PLAN_NOTES+=("host RAM is below the 8 GiB minimum; the VM may be slow or fail to build")
    fi
    if [ "$PLAN_CPUS_OK" -eq 0 ] && [ "$PLAN_HOST_CPUS" -gt 0 ]; then
        PLAN_NOTES+=("only $PLAN_HOST_CPUS host logical CPU(s) detected; 4+ is recommended")
    fi
    if [ "$PLAN_SPACE_OK" -eq 0 ]; then
        PLAN_NOTES+=("not enough free space for the plan; free space or set M2TW_VM_DIR/--disk-gb to another filesystem")
    fi
}

emit_plan_json() {
    local iso_dir="" iso_present=0
    [ -n "$ISO_PATH" ] && iso_dir=$(dirname -- "$ISO_PATH" 2>/dev/null || true)
    [ -n "$ISO_PATH" ] && [ -f "$ISO_PATH" ] && iso_present=1
    printf '{"schema":1,"ok":%s,"requirements":{' "$(bool_str "$PLAN_SPACE_OK")"
    printf '"manager":{"id":"virtualbox","name":"VirtualBox","packages":["virtualbox"],"installed":%s,"version":%s,"download_bytes":%d,"install_bytes":%d,"size_source":%s},' \
        "$(bool_str "${MGR_INSTALLED[0]:-0}")" "$(json_string "${MGR_VERSION[0]:-}")" \
        "$MGR_DL_BYTES" "$MGR_IL_BYTES" "$(json_string "$MGR_SIZE_SOURCE")"
    printf '"iso":{"name":"Windows 11 x64 ISO","user_supplied":true,"download_bytes":%s,"path":%s,"present":%s},' \
        "$(gib_to_bytes "$ISO_GIB")" "$(json_string "$ISO_PATH")" "$(bool_str "$iso_present")"
    printf '"vm":{"disk_gb":%d,"planned_use_gib":%s,"memory_mib":%d,"memory_min_mib":%d,"memory_recommended_mib":%d,"cpus":%d,"cpus_min":%d,"cpus_recommended":%d},' \
        "$PLAN_DISK_GB" "$GUEST_GIB" "$PLAN_MEMORY_MIB" "$MEMORY_MIN_MIB" \
        "$MEMORY_RECOMMENDED_MIB" "$PLAN_CPUS" "$CPUS_MIN" "$CPUS_RECOMMENDED"
    printf '"guest":{"min_free_gb":%d,"prereq_download_bytes":%s,"prereq_install_bytes":%s},' \
        "$MIN_GUEST_GB" "$(gib_to_bytes "$GUEST_PREREQ_DOWNLOAD_GIB")" \
        "$(gib_to_bytes "$GUEST_PREREQ_INSTALL_GIB")"
    printf '"ram":{"host_ram_bytes":%d,"ok":%s,"min_bytes":%d,"recommended_bytes":%d},' \
        "$VIRT_RAM_BYTES" "$(bool_str "$VIRT_RAM_OK")" \
        $((HOST_RAM_MIN_MIB * 1048576)) $((HOST_RAM_RECOMMENDED_MIB * 1048576))
    printf '"cpu":{"host_cpus":%d,"ok":%s,"min":%d,"recommended":%d},' \
        "$PLAN_HOST_CPUS" "$(bool_str "$PLAN_CPUS_OK")" "$CPUS_MIN" "$CPUS_RECOMMENDED"
    printf '"time":{"windows_install":%s,"provision_and_first_build":%s}' \
        "$(json_string "$WINDOWS_INSTALL_TIME")" "$(json_string "$PROVISION_TIME")"
    printf '},"space":{"vm_dir":%s,"vm_dir_free_bytes":%d,"iso_dir":%s,"iso_dir_free_bytes":%d,"host_required_bytes":%d,"host_recommended_bytes":%d,"ok":%s},' \
        "$(json_string "$VM_DIR")" "$PLAN_VM_FREE" "$(json_string "$iso_dir")" \
        "$PLAN_ISO_FREE" "$PLAN_HOST_REQUIRED" "$PLAN_HOST_RECOMMENDED" \
        "$(bool_str "$PLAN_SPACE_OK")"
    printf '"notes":'
    json_string_array "${PLAN_NOTES[@]}"
    printf '}\n'
}

print_plan_human() {
    local manager_state
    if [ "${MGR_INSTALLED[0]:-0}" -eq 1 ]; then
        manager_state="installed${MGR_VERSION[0]:+ ${MGR_VERSION[0]}}"
    else
        manager_state="not installed"
        if [ "$MGR_DL_BYTES" -gt 0 ] || [ "$MGR_IL_BYTES" -gt 0 ]; then
            manager_state+=" (download $(fmt_bytes "$MGR_DL_BYTES") / install $(fmt_bytes "$MGR_IL_BYTES") via ${MGR_SIZE_SOURCE})"
        elif [ -n "$MGR_SIZE_NOTE" ]; then
            manager_state+=" ($MGR_SIZE_NOTE)"
        fi
    fi
    printf 'Requirement plan for the Windows 11 build VM\n\n'
    printf '  manager      VirtualBox 7.x (recommended) - %s\n' "$manager_state"
    if [ -n "$ISO_PATH" ]; then
        if [ -f "$ISO_PATH" ]; then
            printf '  ISO          Windows 11 x64 ISO ~%s GiB - found: %s\n' "$ISO_GIB" "$ISO_PATH"
        else
            printf '  ISO          Windows 11 x64 ISO ~%s GiB - NOT FOUND: %s\n' "$ISO_GIB" "$ISO_PATH"
        fi
    else
        printf '  ISO          Windows 11 x64 ISO ~%s GiB - user-supplied, not configured (M2TW_VM_ISO)\n' "$ISO_GIB"
    fi
    printf '  VM disk      %d GiB sparse (plan ~%s GiB of use)\n' "$PLAN_DISK_GB" "$GUEST_GIB"
    printf '  guest free   at least %d GiB free inside Windows for a build\n' "$MIN_GUEST_GB"
    printf '  host RAM     %s (minimum 8 GiB)%s; VM memory %d MiB\n' \
        "$(fmt_bytes "$VIRT_RAM_BYTES")" \
        "$([ "$VIRT_RAM_OK" -eq 1 ] && printf ' OK' || printf ' - BELOW MINIMUM')" \
        "$PLAN_MEMORY_MIB"
    printf '  vCPU         %s host logical CPU(s) (minimum 4)%s; VM vCPUs %d\n' \
        "$PLAN_HOST_CPUS" \
        "$([ "$PLAN_CPUS_OK" -eq 1 ] && printf ' OK' || printf ' - BELOW MINIMUM')" \
        "$PLAN_CPUS"
    printf '  guest tools  VS 2026 Build Tools + Windows 11 SDK + vcpkg ~= %s GiB download / %s GiB installed\n' \
        "$GUEST_PREREQ_DOWNLOAD_GIB" "$GUEST_PREREQ_INSTALL_GIB"
    printf '  time         Windows install %s; provisioning + first build %s\n' \
        "$WINDOWS_INSTALL_TIME" "$PROVISION_TIME"
    printf '\n  space        VM folder %s: %s free (need %s, recommended %s)%s\n' \
        "$VM_DIR" "$(fmt_bytes "$PLAN_VM_FREE")" \
        "$(fmt_bytes "$PLAN_HOST_REQUIRED")" "$(fmt_bytes "$PLAN_HOST_RECOMMENDED")" \
        "$([ "$PLAN_SPACE_OK" -eq 1 ] && printf ' OK' || printf ' - NOT ENOUGH')"
    if [ -n "$ISO_PATH" ]; then
        printf '               ISO folder %s: %s free (ISO ~%s)\n' \
            "$(dirname -- "$ISO_PATH")" "$(fmt_bytes "$PLAN_ISO_FREE")" \
            "$(fmt_bytes "$(gib_to_bytes "$ISO_GIB")")"
    fi
    if [ "${#PLAN_NOTES[@]}" -gt 0 ]; then
        printf '\n  notes:\n'
        local note
        for note in "${PLAN_NOTES[@]}"; do
            printf '    - %s\n' "$note"
        done
    fi
    if [ "$PLAN_SPACE_OK" -eq 1 ]; then
        printf '\nplan fits. Create the VM shell with: bash %s/m2tw-vm-setup.sh create-vm --dry-run\n' "$SCRIPT_DIR"
    else
        printf '\nplan does NOT fit in the current free space (exit 1).\n'
    fi
}

cmd_plan() {
    probe_virtualization
    detect_managers
    load_deps_plan_sizes
    compute_plan_values
    compute_space_plan
    build_plan_notes
    if [ "$JSON" -eq 1 ]; then
        emit_plan_json
    else
        print_plan_human
    fi
    [ "$PLAN_SPACE_OK" -eq 1 ] && exit 0 || exit 1
}

# --- guide ------------------------------------------------------------------
guide_requirements() {
    cat <<'EOF'
VirtualBox 7.x (recommended manager) - the tool detects other managers but
  creates VirtualBox VMs; install VirtualBox with the setup wizard,
  `install-manager` or `bash launcher/m2tw-deps.sh install --yes --profile host
  --only virtualbox` (Debian/Ubuntu/Mint: package `virtualbox`).
Windows 11 x64 ISO, ~6.5 GiB download - USER-SUPPLIED; the tool never downloads
  Windows. Any official Windows 11 x64 English ISO works.
VM disk: default 80 GiB sparse VDI; plan for ~60 GiB of use. The Windows guest
  needs at least 20 GiB free (MIN_GUEST_FREE_GB in pipeline/config.env) for a build.
Host free space: at least ~80 GiB in the VM folder's filesystem, 100+ GiB
  recommended (VM disk growth + snapshots).
Host RAM: 8 GiB minimum, 16+ GiB recommended. VM memory: 8-12 GiB
  (12 GiB is the default when the host has enough).
vCPU: 4 minimum, 8 recommended (leave 2+ host cores for Linux).
Guest prerequisites: Visual Studio 2026 Build Tools + Windows 11 SDK + vcpkg
  ~= 9 GiB download / ~23 GiB installed (build-guide/BUILD-GUIDE.md), plus the
  source and build trees.
Time: Windows install 30-60 minutes (manual); provisioning + first build
  30-60+ minutes.
EOF
}

guide_text() {
    cat <<'EOF'
M2TW/REX build VM setup (Linux host)

Why a Windows VM?
  The REX (Rome: Total War) and M2EX (Medieval II) builds use the Microsoft C++
  toolchain (Visual Studio 2026 Build Tools, Windows 11 SDK, vcpkg, MSBuild).
  The Linux host cannot compile them directly, so the build tool runs the build
  in a Windows 11 guest on the same machine and copies the finished packages
  back over SSH. Everything below runs on the Linux host except the Windows
  installation and the toolchain provisioning, which happen inside the guest.

Requirements
EOF
    guide_requirements
    cat <<'EOF'

Recommended managers and detection
  `bash launcher/m2tw-vm-setup.sh check` reports which VM managers are
  installed: VirtualBox (recommended), VMware Workstation/Player, KVM/QEMU with
  libvirt and GNOME Boxes. Only VirtualBox is used by this tool because the
  build pipeline drives `VBoxManage`; the others are detection only.
  Install VirtualBox (no terminal needed: use M2TW Build Manager -> Dependencies,
  or run the setup wizard below; the direct command is):
      m2tw-vm-setup.sh install-manager          # asks first, then runs
      bash launcher/m2tw-deps.sh install --yes --profile host --only virtualbox
  On Mint/Ubuntu the package manager downloads and installs VirtualBox; log out
  and back in (or reboot) after installing so the vboxdrv kernel module loads.

Assisted path (recommended, few commands)
  1. `bash launcher/m2tw-vm-setup.sh setup` (or the Build Manager/setup step):
     it checks the host, offers VirtualBox, creates the VM shell and prints this
     guide. `create-vm --dry-run` shows the exact VBoxManage commands first;
     nothing is changed or started.
  2. Put your Windows 11 x64 ISO somewhere with ~6.5 GiB free and pass it with
     `--iso /path/to/Windows11.iso` (or set M2TW_VM_ISO). The VM shell gets:
     80 GiB sparse disk, 8 vCPU, 12 GiB RAM, SATA DVD with the ISO, NAT and an
     SSH port-forward (127.0.0.1:2222 -> guest:22).
  3. Start the VM in the VirtualBox GUI and install Windows 11 manually. The
     tool never starts the VM and never installs Windows for you. Boot order is
     set to the DVD first; press a key at "Press any key to boot from CD or DVD".
     Choose Windows 11 Pro, install Guest Additions and enable OpenSSH Server in
     Windows (Settings -> Apps -> Optional features, or the OpenSSH Server MSI).
  4. Create the key-only SSH identity on the host and put the public key in the
     guest:  ssh-keygen -t ed25519 -f ~/.ssh/m2tw_vm -N ''
     Then add ~/.ssh/m2tw_vm.pub to the guest user's
     C:\Users\<user>\.ssh\authorized_keys (Administrators group key file is
     C:\ProgramData\ssh\administrators_authorized_keys). The pipeline's NAT
     forward on port 2222 is already configured.
  5. Provision the build toolchain in the guest: see pipeline/PROVISION-BUILD.md
     and run pipeline/guest/provision-and-build.ps1 (it installs Visual Studio
     2026 Build Tools, the Windows 11 SDK and vcpkg). Then take a clean
     VirtualBox snapshot of the provisioned guest.
  6. Verify: `bash pipeline/rex-vm.sh status` and `m2tw-latest-build --vm-check`;
     then run a dry run from the launcher/Build Manager before the first build.

Manual path (VirtualBox GUI)
  1. Install VirtualBox (above), open it and create a new VM named `windows11`:
     type "Microsoft Windows", version "Windows 11 (64-bit)", 8 GiB+ RAM
     (12 GiB with a 16 GiB+ host), 4-8 vCPUs, and a dynamically allocated
     80 GiB VDI on a disk with 100+ GiB free.
  2. Settings -> System: enable EFI and TPM 2.0. Settings -> Network: NAT.
     Settings -> Storage: attach the Windows 11 ISO to the SATA DVD drive.
  3. Install Windows 11 from the ISO, then install Guest Additions, enable
     OpenSSH Server, and add the host's public key as described in step 4 above.
  4. In the VM settings add a NAT port-forward named `rex-ssh`:
     protocol TCP, host 127.0.0.1 port 2222, guest port 22 (the pipeline
     `pipeline/rex-vm.sh start` adds it at runtime too).
  5. Provision with pipeline/PROVISION-BUILD.md and
     pipeline/guest/provision-and-build.ps1, then take a snapshot.
  The detailed Windows build recipe (toolchain components, vcpkg, MSBuild
  command lines) is build-guide/BUILD-GUIDE.md section 2 ("VM sizing") and the
  rest of that guide.

After Windows is installed
  * Use the project's own Windows tooling (pipeline/PROVISION-BUILD.md) to
    install Visual Studio 2026 Build Tools + Windows 11 SDK + vcpkg; the
    minimal profile is enough (see BUILD-GUIDE.md section 4).
  * Take a snapshot after provisioning and after every good build environment
    change, so a broken update can be rolled back.
  * Keep the guest at F: (or another data volume) for build work; the pipeline
    uses F:\m2tw and F:\m2tw-ci by default.
  * Do not install game copies into the VM: builds are published on the Linux
    host and installed into game folders there (never into Steam libraries).

How to verify
  * `bash launcher/m2tw-vm-setup.sh check`            host + manager + build VM ready?
  * `bash launcher/m2tw-vm-setup.sh plan`             requirements + free space
  * `bash pipeline/rex-vm.sh status`                  VM state, SSH key, NAT forwards
  * `m2tw-latest-build --vm-check`                    the launcher's read-only VM check
  * `m2tw-latest-build --dry-run`                     validate a build without starting it
  * First real build: `m2tw-latest-build --branch 2022` (or the Build Manager).

Safety notes
  * This tool never starts the VM, never installs Windows, never downloads the
    Windows ISO and never installs packages without asking.
  * check/plan only run read-only probes; the VBoxManage calls are
    time-limited and captured through temp files.
  * Snapshots are recommended before Windows updates and toolchain changes.
  * The VM is not a place for the game installs or for published builds: the
    pipeline copies finished packages back to the Linux host.
EOF
}

emit_guide_json() {
    printf '{"schema":1,"ok":true,"requirements":'
    json_string_array \
        "VirtualBox 7.x (recommended): package virtualbox; install with the setup wizard, install-manager or launcher/m2tw-deps.sh --only virtualbox" \
        "Windows 11 x64 ISO: ~6.5 GiB download, user-supplied (the tool never downloads it)" \
        "VM disk: default 80 GiB sparse VDI, plan ~60 GiB of use" \
        "Guest free space: at least 20 GiB inside Windows for a build (MIN_GUEST_FREE_GB)" \
        "Host free space: at least ~80 GiB in the VM folder filesystem, 100+ GiB recommended" \
        "Host RAM: 8 GiB minimum, 16+ GiB recommended; VM memory 8-12 GiB" \
        "vCPU: 4 minimum, 8 recommended (leave 2+ host cores)" \
        "Guest prerequisites: Visual Studio 2026 Build Tools + Windows 11 SDK + vcpkg ~= 9 GiB download / ~23 GiB installed (build-guide/BUILD-GUIDE.md)" \
        "Time: Windows install 30-60 min; provisioning + first build 30-60+ min"
    printf ',"assisted_path":'
    json_string_array \
        "Run: bash launcher/m2tw-vm-setup.sh setup (asks first; offers VirtualBox, the VM shell and this guide)" \
        "Put the Windows 11 x64 ISO on disk (~6.5 GiB) and supply it with create-vm --iso PATH or M2TW_VM_ISO" \
        "Start the VM manually in the VirtualBox GUI and install Windows 11 from the ISO (never started by the tool)" \
        "Create ~/.ssh/m2tw_vm and add the public key to the guest's authorized_keys; the NAT forward 127.0.0.1:2222 -> 22 is configured" \
        "Provision the toolchain with pipeline/PROVISION-BUILD.md / pipeline/guest/provision-and-build.ps1" \
        "Take a clean snapshot, then verify (see verification)"
    printf ',"manual_path":'
    json_string_array \
        "Install VirtualBox 7.x and open its GUI" \
        "New VM named windows11: Microsoft Windows / Windows 11 (64-bit), 8+ GiB RAM, 4-8 vCPU, dynamically allocated 80 GiB VDI" \
        "Enable EFI + TPM 2.0, NAT networking, attach the Windows 11 ISO to the SATA DVD drive" \
        "Install Windows 11, Guest Additions and OpenSSH Server, add the host public key" \
        "Add the NAT port-forward rex-ssh: TCP 127.0.0.1:2222 -> guest:22" \
        "Provision with pipeline/PROVISION-BUILD.md (provision-and-build.ps1) and snapshot; see build-guide/BUILD-GUIDE.md"
    printf ',"after_windows":'
    json_string_array \
        "Provision Visual Studio 2026 Build Tools + Windows 11 SDK + vcpkg (pipeline/PROVISION-BUILD.md, minimal profile)" \
        "Use F:\\m2tw and F:\\m2tw-ci (the pipeline defaults) for source and build work" \
        "Snapshot the provisioned guest; keep snapshots before Windows updates and toolchain changes" \
        "Never install game copies or published builds in the VM; the host installs them"
    printf ',"verification":'
    json_string_array \
        "bash launcher/m2tw-vm-setup.sh check" \
        "bash launcher/m2tw-vm-setup.sh plan" \
        "bash pipeline/rex-vm.sh status" \
        "m2tw-latest-build --vm-check" \
        "m2tw-latest-build --dry-run"
    printf ',"safety":'
    json_string_array \
        "The tool never starts the VM and never installs Windows" \
        "The tool never downloads the Windows 11 ISO" \
        "install-manager never runs a package manager without consent" \
        "check/plan only use read-only, time-limited probes captured through temp files" \
        "Snapshots are recommended before Windows updates and toolchain changes"
    printf '}\n'
}

cmd_guide() {
    if [ "$JSON" -eq 1 ]; then
        emit_guide_json
    else
        guide_text
    fi
    exit 0
}

# --- prompts ----------------------------------------------------------------
zenity_available() {
    have_cmd "$ZENITY" && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]
}

interactive_available() {
    [ -t 0 ] || zenity_available
}

# ask_yes_no TEXT - 0 = yes, 1 = no.  Desktop dialog first, terminal fallback;
# never blocks without a TTY (returns 1 = no).
ask_yes_no() {
    local text=$1 rc=0
    if [ "${YES:-0}" -eq 1 ]; then
        return 0
    fi
    if zenity_available; then
        "$ZENITY" --question --title="$TITLE" --text="$text" --no-markup \
            --width=620 --ok-label="Yes" --cancel-label="No" \
            --icon-name='gtk-dialog-question' 9>&-
        rc=$?
        case "$rc" in
            0) return 0 ;;
            1) return 1 ;;
        esac
        warn "the desktop dialog failed (zenity exit $rc); falling back to the terminal"
    fi
    if [ -t 0 ]; then
        printf '\n[m2tw-vm] %s\n' "$text"
        local answer=""
        read -r -p 'Continue? [Y/n] ' answer || return 1
        case "${answer:-y}" in
            y|Y|yes|YES) return 0 ;;
            *) return 1 ;;
        esac
    fi
    return 1
}

# zenity_info TEXT - best-effort desktop information dialog (the user prefers
# dialogs over terminal text); silent when there is no graphical session.
zenity_info() {
    zenity_available || return 0
    "$ZENITY" --info --title="$TITLE" --text="$1" --no-markup --width=620 \
        --icon-name='gtk-dialog-info' 9>&- >/dev/null 2>&1 || true
    return 0
}

# --- install-manager --------------------------------------------------------
deps_install_display() {
    printf 'bash %q install --yes --profile host --only virtualbox' "$VM_DEPS_SH"
}

emit_install_json() { # OK RC
    printf '{"schema":1,"ok":%s,"manager":"virtualbox","command":%s,"exit":%d}\n' \
        "$(bool_str "$1")" "$(json_string "$INSTALL_CMD")" "$2"
}

# run_install_manager - the actual install, no prompt, no JSON.  Returns 0 on
# success, 1 when the install failed/unavailable.  Sets INSTALL_STATUS/INSTALL_RC.
run_install_manager() {
    INSTALL_RC=0
    detect_managers
    if [ "${MGR_INSTALLED[0]:-0}" -eq 1 ]; then
        INSTALL_STATUS="already-installed"
        INSTALL_CMD=""
        info "VirtualBox is already installed${MGR_VERSION[0]:+ (version ${MGR_VERSION[0]})}"
        return 0
    fi
    INSTALL_CMD=$(deps_install_display)
    if [ ! -f "$VM_DEPS_SH" ]; then
        INSTALL_STATUS="no-helper"
        warn "dependency helper not found: $VM_DEPS_SH"
        return 1
    fi
    info "installing VirtualBox: $INSTALL_CMD"
    local out="$TMPD/deps-install.out" rc=0
    run_probe 1800 "$out" bash "$VM_DEPS_SH" install --yes --profile host --only virtualbox
    rc=$?
    INSTALL_RC=$rc
    if [ -s "$out" ]; then
        sed -n '1,40p' "$out" | while IFS= read -r line; do
            info "  deps: $line"
        done
    fi
    if [ "$rc" -ne 0 ]; then
        INSTALL_STATUS="failed"
        warn "the VirtualBox install failed (m2tw-deps.sh exit $rc)"
        warn "run it yourself: $INSTALL_CMD"
        return 1
    fi
    detect_managers
    if [ "${MGR_INSTALLED[0]:-0}" -eq 1 ]; then
        INSTALL_STATUS="installed"
        info "VirtualBox installed${MGR_VERSION[0]:+ (version ${MGR_VERSION[0]})}; log out/in or reboot if the vboxdrv module is not loaded yet"
        return 0
    fi
    INSTALL_STATUS="installed-not-detected"
    warn "the install command succeeded but VBoxManage is still not detected"
    warn "log out and back in (or reboot) so the VirtualBox kernel module is loaded, then re-run: bash $SCRIPT_DIR/m2tw-vm-setup.sh check"
    return 1
}

cmd_install_manager() {
    if [ "$YES" -ne 1 ] && [ ! -t 0 ]; then
        INSTALL_CMD=$(deps_install_display)
        if [ "$JSON" -eq 1 ]; then
            emit_install_json 0 2
        fi
        err 'consent is required to install VirtualBox and no terminal is available'
        printf '  run this exact command yourself:\n\n    %s\n\n' "$INSTALL_CMD" >&2
        exit 2
    fi
    if [ "$YES" -ne 1 ]; then
        local text="VirtualBox is not installed. Install it now with the system package manager? This runs launcher/m2tw-deps.sh (apt-get/pacman) and may ask for your password."
        if ! ask_yes_no "$text"; then
            INSTALL_CMD=$(deps_install_display)
            if [ "$JSON" -eq 1 ]; then
                emit_install_json 0 0
            fi
            info 'VirtualBox install declined; nothing was changed.'
            info "run it later with: $INSTALL_CMD"
            exit 0
        fi
    fi
    run_install_manager
    local rc=$?
    if [ "$JSON" -eq 1 ]; then
        emit_install_json "$([ "${MGR_INSTALLED[0]:-0}" -eq 1 ] && printf 1 || printf 0)" "$INSTALL_RC"
    else
        case "$INSTALL_STATUS" in
            already-installed) say 'VirtualBox is already installed; nothing to do.' ;;
            installed)         say 'VirtualBox is installed.' ;;
            declined)          say 'install declined' ;;
            *)                 say "VirtualBox is still not installed; run: $INSTALL_CMD" ;;
        esac
    fi
    if [ "$rc" -eq 0 ] && [ "${MGR_INSTALLED[0]:-0}" -eq 1 ]; then exit 0; fi
    if [ "$INSTALL_RC" -eq 3 ]; then exit 3; fi
    exit 1
}

# --- create-vm --------------------------------------------------------------
validate_vm_name_arg() {
    case "$BUILD_VM_NAME" in
        ''|*/*|*\\*|*\"*|*$'\n'*|*$'\r'*)
            err "invalid VM name: '$BUILD_VM_NAME' (no slashes, quotes or newlines)"
            exit 2
            ;;
    esac
}

# shell_quote ARG - display quoting for the golden `VBoxManage ...` lines: keep
# ordinary path/argument characters (including the commas of the NAT rule)
# readable, %q-quote anything unusual so the line is still copyable.
shell_quote() {
    local a=${1:-}
    case "$a" in
        ''|*[!A-Za-z0-9_./:@%+=,-]*)
            printf '%q' "$a"
            ;;
        *)
            printf '%s' "$a"
            ;;
    esac
}

add_vbox_cmd() { # ARGS... - record a VBoxManage command (display + argv)
    local a disp idx
    disp=$(shell_quote "$VBOXMANAGE")
    for a in "$@"; do
        disp+=" $(shell_quote "$a")"
    done
    CMDS+=("$disp")
    idx=$CMD_COUNT
    declare -g -a "CREATE_CMD_$idx"
    local -n ref="CREATE_CMD_$idx"
    ref=("$@")
    CMD_COUNT=$((CMD_COUNT + 1))
}

set_next_steps() {
    NEXT_STEPS=(
        "Start the VM in the VirtualBox GUI (or run pipeline/rex-vm.sh start) and install Windows 11 from the attached ISO - the tool never starts the VM or installs Windows."
        "Install the VirtualBox Guest Additions and enable OpenSSH Server inside Windows."
        "Create the key-only SSH identity: ssh-keygen -t ed25519 -f ~/.ssh/m2tw_vm -N \"\" and add ~/.ssh/m2tw_vm.pub to the guest user's authorized_keys."
        "The NAT SSH port-forward is already configured (127.0.0.1:2222 -> guest:22; pipeline/config.env SSH_HOST/SSH_PORT)."
        "Provision the build toolchain inside Windows: pipeline/PROVISION-BUILD.md and pipeline/guest/provision-and-build.ps1."
        "Take a clean snapshot, then verify: bash pipeline/rex-vm.sh status and m2tw-latest-build --vm-check."
    )
}

build_create_plan() {
    local host_ram_mib host_cpus memory cpus disk vdi iso_display
    host_ram_mib=$(detect_host_ram_mib)
    host_cpus=$(detect_host_cpus)
    memory=$(default_memory_mib "$host_ram_mib")
    cpus=$(default_cpus "$host_cpus")
    disk=$(default_disk_gb)
    validate_vm_name_arg
    is_uint "$disk" && [ "$disk" -ge 1 ] && [ "$disk" -le 65536 ] \
        || { err "invalid disk size: '$disk' GiB (use --disk-gb 1..65536)"; exit 2; }
    is_uint "$memory" && [ "$memory" -ge 512 ] && [ "$memory" -le 1048576 ] \
        || { err "invalid memory: '$memory' MiB (use --memory-mib 512..1048576)"; exit 2; }
    [ $((memory % 4)) -eq 0 ] \
        || { err "invalid memory: $memory MiB (must be a multiple of 4)"; exit 2; }
    is_uint "$cpus" && [ "$cpus" -ge 1 ] && [ "$cpus" -le 256 ] \
        || { err "invalid CPU count: '$cpus' (use --cpus 1..256)"; exit 2; }

    VM_JSON_NAME=$BUILD_VM_NAME
    VM_JSON_DIR=$VM_DIR
    VM_JSON_DISK=$disk
    VM_JSON_MEMORY=$memory
    VM_JSON_CPUS=$cpus
    VM_JSON_ISO=$ISO_PATH
    vdi="$VM_DIR/$BUILD_VM_NAME/$BUILD_VM_NAME.vdi"
    if [ -n "$ISO_PATH" ]; then
        iso_display=$ISO_PATH
    else
        # Dry runs are allowed without an ISO; a real create is refused below.
        iso_display='/path/to/Windows11.iso'
    fi
    CMDS=()
    CMD_COUNT=0
    add_vbox_cmd createvm --name "$BUILD_VM_NAME" --ostype Windows11_64 \
        --register --basefolder "$VM_DIR"
    add_vbox_cmd modifyvm "$BUILD_VM_NAME" --memory "$memory" --cpus "$cpus" \
        --vram 128 --ioapic on --firmware efi --tpm-type 2.0 \
        --graphicscontroller vmsvga --nic1 nat --audio-enabled off \
        --boot1 dvd --boot2 disk --boot3 none --boot4 none
    add_vbox_cmd createmedium disk --filename "$vdi" \
        --size "$((disk * 1024))" --format VDI --variant Standard
    add_vbox_cmd storagectl "$BUILD_VM_NAME" --name SATA --add sata \
        --controller IntelAhci --portcount 2 --bootable on
    add_vbox_cmd storageattach "$BUILD_VM_NAME" --storagectl SATA \
        --port 0 --device 0 --type hdd --medium "$vdi"
    add_vbox_cmd storageattach "$BUILD_VM_NAME" --storagectl SATA \
        --port 1 --device 0 --type dvddrive --medium "$iso_display"
    add_vbox_cmd modifyvm "$BUILD_VM_NAME" --natpf1 \
        "rex-ssh,tcp,${CONFIG_SSH_HOST:-127.0.0.1},${CONFIG_SSH_PORT:-2222},,22"
    set_next_steps
}

# create_required_bytes / create_space_ok - the refusal preflight: the sparse
# disk size + the ISO + the host reserve must fit in the VM folder filesystem.
create_required_bytes() {
    local disk_bytes iso_bytes reserve_bytes
    disk_bytes=$(gib_to_bytes "$VM_JSON_DISK")
    iso_bytes=$(gib_to_bytes "$ISO_GIB")
    reserve_bytes=$(gib_to_bytes "$HOST_RESERVE_GIB")
    printf '%s' $((disk_bytes + iso_bytes + reserve_bytes))
}

create_space_ok() {
    local need free
    need=$(create_required_bytes)
    free=$(free_bytes_for "$VM_DIR")
    is_uint "$free" || free=0
    CREATE_NEED=$need
    CREATE_FREE=$free
    [ "$free" -ge "$need" ]
}

emit_create_json() { # OK DRY_RUN
    local iso_field
    iso_field=${VM_JSON_ISO:-}
    printf '{"schema":1,"ok":%s,"dry_run":%s,"vm":{"name":%s,"dir":%s,"disk_gb":%d,"memory_mib":%d,"cpus":%d,"iso":%s},"commands":' \
        "$(bool_str "$1")" "$(bool_str "$2")" \
        "$(json_string "$VM_JSON_NAME")" "$(json_string "$VM_JSON_DIR")" \
        "$VM_JSON_DISK" "$VM_JSON_MEMORY" "$VM_JSON_CPUS" "$(json_string "$iso_field")"
    json_string_array "${CMDS[@]}"
    printf ',"next_steps":'
    json_string_array "${NEXT_STEPS[@]}"
    printf '}\n'
}

print_create_next_steps() {
    printf '\nNext steps:\n'
    local step
    for step in "${NEXT_STEPS[@]}"; do
        printf '  - %s\n' "$step"
    done
    printf '\nFull guide: bash %s/m2tw-vm-setup.sh guide   (or launcher/VM-SETUP.md)\n' "$SCRIPT_DIR"
}

execute_one_vbox_cmd() { # VARNAME INDEX
    local var=$1 idx=$2 rc=0
    local -n args="$var"
    run_probe "$VBOX_TIMEOUT" "$TMPD/vbox-create.out" "$VBOXMANAGE" "${args[@]}"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        warn "VBoxManage failed (exit $rc): ${CMDS[$idx]}"
        if [ -s "$TMPD/vbox-create.out" ]; then
            sed -n '1,20p' "$TMPD/vbox-create.out" | while IFS= read -r line; do
                printf '    %s\n' "$line" >&2
            done
        fi
        return "$rc"
    fi
    info "  ok: ${CMDS[$idx]}"
    return 0
}

execute_create_commands() {
    local i=0 rc=0
    while [ "$i" -lt "$CMD_COUNT" ]; do
        execute_one_vbox_cmd "CREATE_CMD_$i" "$i"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            return "$rc"
        fi
        i=$((i + 1))
    done
    return 0
}

cmd_create_vm() {
    build_create_plan

    if [ "$DRY_RUN" -eq 1 ]; then
        if [ "$JSON" -eq 1 ]; then
            emit_create_json 1 1
        else
            say "dry run: the following VBoxManage commands would create the VM shell (nothing is changed):"
            local cmd
            for cmd in "${CMDS[@]}"; do
                printf '  %s\n' "$cmd"
            done
            if [ -z "$ISO_PATH" ]; then
                printf '\n  note: no Windows 11 ISO configured; a real create needs --iso PATH or M2TW_VM_ISO\n'
            fi
            print_create_next_steps
        fi
        exit 0
    fi

    # A real create needs VirtualBox, an existing ISO and enough free space.
    detect_managers
    if [ "${MGR_INSTALLED[0]:-0}" -eq 0 ]; then
        if [ "$JSON" -eq 1 ]; then
            emit_create_json 0 0
        fi
        err "VirtualBox is not installed; run: bash $SCRIPT_DIR/m2tw-vm-setup.sh install-manager"
        exit 1
    fi
    probe_vbox_vms
    local i
    for i in "${!VM_NAMES[@]}"; do
        if [ "${VM_NAMES[$i]}" = "$BUILD_VM_NAME" ]; then
            if [ "$JSON" -eq 1 ]; then
                emit_create_json 0 0
            fi
            err "a VirtualBox VM named '$BUILD_VM_NAME' is already registered; nothing was changed"
            err "choose another name with --name, or manage the existing VM in the VirtualBox GUI"
            exit 1
        fi
    done
    if [ -z "$ISO_PATH" ]; then
        if [ "$JSON" -eq 1 ]; then
            emit_create_json 0 0
        fi
        err 'no Windows 11 ISO configured; pass --iso PATH or set M2TW_VM_ISO (the tool never downloads it)'
        exit 1
    fi
    if [ ! -f "$ISO_PATH" ] || [ ! -s "$ISO_PATH" ]; then
        if [ "$JSON" -eq 1 ]; then
            emit_create_json 0 0
        fi
        err "the Windows 11 ISO was not found (or is empty): $ISO_PATH"
        err 'download it yourself from Microsoft, then pass --iso PATH or set M2TW_VM_ISO'
        exit 1
    fi
    if ! create_space_ok; then
        if [ "$FORCE" -eq 1 ]; then
            warn "free-space preflight failed ($(fmt_bytes "$CREATE_FREE") free, need $(fmt_bytes "$CREATE_NEED")); continuing because --force was given"
        else
            if [ "$JSON" -eq 1 ]; then
                emit_create_json 0 0
            fi
            err "not enough free space in $VM_DIR: $(fmt_bytes "$CREATE_FREE") free, need $(fmt_bytes "$CREATE_NEED")"
            err '(disk + ISO + host reserve). Free space or use --force to override.'
            exit 1
        fi
    fi

    if [ "$YES" -ne 1 ]; then
        if [ ! -t 0 ]; then
            if [ "$JSON" -eq 1 ]; then
                emit_create_json 0 0
            fi
            err 'confirmation is required to create the VM and no terminal is available'
            printf '  run this exact command yourself:\n\n    bash %q create-vm --yes\n\n' "$SCRIPT_DIR/m2tw-vm-setup.sh" >&2
            exit 2
        fi
        local text="Create the VirtualBox VM shell '$BUILD_VM_NAME' now?

This creates (and does not start):
  - a VM named $BUILD_VM_NAME (Windows 11 x64)
  - an ${VM_JSON_DISK} GiB sparse VDI in $VM_DIR
  - ${VM_JSON_MEMORY} MiB RAM, ${VM_JSON_CPUS} vCPUs
  - a SATA controller and the Windows 11 ISO attachment
  - a NAT SSH port-forward ${CONFIG_SSH_HOST:-127.0.0.1}:${CONFIG_SSH_PORT:-2222} -> guest:22

The VM is not started, Windows is not installed and nothing is downloaded."
        if ! ask_yes_no "$text"; then
            if [ "$JSON" -eq 1 ]; then
                emit_create_json 0 0
            else
                say 'VM creation cancelled; nothing was changed.'
            fi
            exit 0
        fi
    fi

    mkdir -p -- "$VM_DIR" 2>/dev/null || {
        err "cannot create the VM folder: $VM_DIR"
        if [ "$JSON" -eq 1 ]; then emit_create_json 0 0; fi
        exit 3
    }
    info "creating the VM shell '$BUILD_VM_NAME' in $VM_DIR (the VM will not be started)"
    if ! execute_create_commands; then
        if [ "$JSON" -eq 1 ]; then
            emit_create_json 0 0
        fi
        err 'VM shell creation failed; see the VBoxManage output above.'
        err "clean up any partial VM in the VirtualBox GUI (or VBoxManage unregistervm '$BUILD_VM_NAME' --delete) and retry"
        exit 3
    fi
    if [ "$JSON" -eq 1 ]; then
        emit_create_json 1 0
    else
        say "VM shell '$BUILD_VM_NAME' created (not started)."
        print_create_next_steps
    fi
    exit 0
}

# --- setup ------------------------------------------------------------------
setup_pointer() {
    # Non-interactive without --yes: never probe, never prompt, never change
    # anything.  This keeps build/CI environments away from the real inventory.
    local summary
    summary="VirtualBox 7.x; a user-supplied Windows 11 x64 ISO (~6.5 GiB); an 80 GiB sparse VM disk (~60 GiB used); at least ~80 GiB free in the VM folder (100+ GiB recommended); host RAM 8 GiB minimum (16+ recommended); 4 vCPU minimum (8 recommended)."
    if [ "$JSON" -eq 1 ]; then
        printf '{"schema":1,"ok":true,"mode":"pointer","guide_only":false,"check":null,"actions":[],"notes":%s}\n' \
            "$(json_string_array \
                "no terminal or desktop session: nothing was checked or changed" \
                "run this from a terminal or desktop session: bash launcher/m2tw-vm-setup.sh setup (or m2tw-latest-build --vm-setup)" \
                "read the full guide: launcher/VM-SETUP.md" \
                "$summary")"
        exit 0
    fi
    say 'this step needs a terminal or desktop session, so nothing was checked or changed.'
    printf '\nRun one of:\n'
    printf '  bash %s/m2tw-vm-setup.sh setup     # interactive setup wizard\n' "$SCRIPT_DIR"
    printf '  bash %s/m2tw-vm-setup.sh guide     # requirements + both setup paths\n' "$SCRIPT_DIR"
    printf '  m2tw-latest-build --vm-setup       # from the auto-build tool (desktop session)\n'
    printf '\nFull guide: launcher/VM-SETUP.md\n'
    printf 'Requirements: %s\n' "$summary"
    exit 0
}

setup_check_report() {
    info 'checking the VM manager and the build VM (read-only)...'
    probe_virtualization
    detect_managers
    probe_vbox_vms
    resolve_build_vm
    build_check_recommendations
    build_check_notes
    if [ "$JSON" -ne 1 ]; then
        print_check_human
    fi
}

print_setup_requirements_summary() {
    printf 'Requirements: VirtualBox 7.x, a user-supplied Windows 11 x64 ISO (~6.5 GiB), an 80 GiB sparse VM disk (~60 GiB used), ~80 GiB free host space in the VM folder (100+ GiB recommended), 8 GiB host RAM minimum (16+ recommended), 4 vCPU minimum (8 recommended).\n'
}

cmd_setup() {
    local actions=() action_ok notes=()
    case ${M2TW_VM_SETUP:-auto} in
        0) GUIDE_ONLY=1 ;;
        1) YES=1 ;;
    esac

    if [ "$GUIDE_ONLY" -eq 1 ]; then
        if [ "$JSON" -eq 1 ]; then
            printf '{"schema":1,"ok":true,"mode":"guide-only","guide_only":true,"check":null,"actions":[],"notes":%s}\n' \
                "$(json_string_array "guide only: no host probing and nothing was changed")"
        else
            guide_text
            printf '\n(guide only: nothing was checked or changed)\n'
        fi
        exit 0
    fi

    if [ "$YES" -ne 1 ] && ! interactive_available; then
        setup_pointer
    fi

    # Consent first: the user asked for the wizard, but confirm before probing.
    if [ "$YES" -ne 1 ]; then
        local intro="Set up the Windows 11 build VM?

The wizard will:
  - check this machine for a VM manager (VirtualBox recommended) and the build VM
  - offer to install VirtualBox if it is missing (asks again)
  - offer to create the VM shell and/or show the setup guide

It never starts the VM, never installs Windows, never downloads the Windows ISO
and never installs packages without asking.

Continue?"
        if ! ask_yes_no "$intro"; then
            if [ "$JSON" -eq 1 ]; then
                printf '{"schema":1,"ok":true,"mode":"setup","guide_only":false,"check":null,"actions":[],"notes":%s}\n' \
                    "$(json_string_array 'setup declined; nothing was checked or changed')"
            else
                say 'setup declined; nothing was checked or changed.'
                say "run it later with: bash $SCRIPT_DIR/m2tw-vm-setup.sh setup"
            fi
            exit 0
        fi
    fi

    setup_check_report

    # Offer the manager install (VirtualBox recommended).
    if [ "${MGR_INSTALLED[0]:-0}" -eq 0 ]; then
        info 'VirtualBox is not installed; it is the recommended manager for the build VM.'
        if ask_yes_no "Install VirtualBox now? This runs launcher/m2tw-deps.sh (apt-get/pacman) and may ask for your password."; then
            if run_install_manager; then
                actions+=('install-manager: ok')
            else
                actions+=('install-manager: failed')
                SETUP_FAILED=1
                notes+=("the VirtualBox install did not complete; run: $(deps_install_display)")
            fi
        else
            actions+=('install-manager: declined')
            notes+=("VirtualBox is still missing; install it with: $(deps_install_display)")
        fi
        # Re-check after the install attempt.
        detect_managers
        probe_vbox_vms
        resolve_build_vm
    fi

    # Create the VM shell when the manager is available and the VM is missing.
    if [ "${MGR_INSTALLED[0]:-0}" -eq 1 ] && [ "$BUILD_VM_FOUND" -eq 0 ]; then
        if [ -n "$ISO_PATH" ]; then
            build_create_plan
            if ask_yes_no "Create the VirtualBox VM shell '$BUILD_VM_NAME' now (it is not started, Windows is not installed)?"; then
                mkdir -p -- "$VM_DIR" 2>/dev/null || true
                if execute_create_commands; then
                    actions+=("create-vm: ok ($BUILD_VM_NAME)")
                else
                    actions+=('create-vm: failed')
                    SETUP_FAILED=1
                    notes+=('VM shell creation failed; see the VBoxManage output above')
                fi
                detect_managers
                probe_vbox_vms
                resolve_build_vm
            else
                actions+=('create-vm: declined')
            fi
        else
            actions+=('create-vm: skipped (no ISO configured)')
            notes+=("no Windows 11 ISO configured; create the VM later with: bash $SCRIPT_DIR/m2tw-vm-setup.sh create-vm --iso /path/to/Windows11.iso")
        fi
    elif [ "${MGR_INSTALLED[0]:-0}" -eq 1 ] && [ "$BUILD_VM_FOUND" -eq 1 ]; then
        actions+=("check: build VM '$BUILD_VM_NAME' found (${BUILD_VM_STATE:-unknown})")
    fi

    # Then offer the guide (or just show it when --yes).
    if [ "$YES" -eq 1 ] || ask_yes_no 'Print the Windows installation + verification guide?'; then
        if [ "$JSON" -eq 1 ]; then
            info 'guide requested (suppressed in --json mode; use the guide command for the text)'
        else
            printf '\n'
            guide_text
            printf '\n'
        fi
        actions+=('guide: printed')
    else
        actions+=('guide: skipped')
    fi

    local ok=1
    [ "$SETUP_FAILED" -eq 0 ] || ok=0
    if [ "$JSON" -eq 1 ]; then
        local check_json
        check_json=$(emit_check_json)
        printf '{"schema":1,"ok":%s,"mode":"setup","guide_only":false,"check":%s,"actions":' \
            "$(bool_str "$ok")" "$check_json"
        json_string_array "${actions[@]}"
        printf ',"notes":'
        json_string_array "${notes[@]}"
        printf '}\n'
    else
        printf '\n'
        if [ "$ok" -eq 1 ]; then
            say 'setup wizard finished.'
            if build_vm_is_ready; then
                say "build VM '$BUILD_VM_NAME' is ready; verify with: bash $PIPELINE_DIR/pipeline/rex-vm.sh status"
                zenity_info "Setup finished. The build VM '$BUILD_VM_NAME' is ready.

Verify with:
  bash pipeline/rex-vm.sh status
  m2tw-latest-build --vm-check

The full guide is launcher/VM-SETUP.md."
            else
                zenity_info "Setup finished. The build VM is not ready yet - see the terminal output and launcher/VM-SETUP.md for the next steps."
            fi
            printf '  verify: bash %s/pipeline/rex-vm.sh status   and   m2tw-latest-build --vm-check\n' "$PIPELINE_DIR"
        else
            say 'setup finished with failures; see the notes above.'
            zenity_info "Setup did not finish cleanly. See the terminal output and launcher/VM-SETUP.md, then re-run the wizard."
            printf '  re-run: bash %s/m2tw-vm-setup.sh setup\n' "$SCRIPT_DIR"
        fi
    fi
    [ "$ok" -eq 1 ] && exit 0 || exit 1
}

# --- argument parsing -------------------------------------------------------
parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            check|plan|guide|install-manager|create-vm|setup)
                if [ -n "$MODE" ]; then
                    usage_error "only one command is allowed (got $MODE and $1)"
                fi
                MODE=$1
                ;;
            --json)     JSON=1 ;;
            --yes|-y)   YES=1 ;;
            --dry-run)  DRY_RUN=1 ;;
            --force)    FORCE=1 ;;
            --guide-only) GUIDE_ONLY=1 ;;
            --name)
                [ "$#" -ge 2 ] || usage_error '--name needs a value'
                NAME_ARG=$2
                shift
                ;;
            --name=*)    NAME_ARG=${1#*=} ;;
            --iso)
                [ "$#" -ge 2 ] || usage_error '--iso needs a path'
                ISO_ARG=$2
                shift
                ;;
            --iso=*)     ISO_ARG=${1#*=} ;;
            --disk-gb)
                [ "$#" -ge 2 ] || usage_error '--disk-gb needs a value'
                DISK_ARG=$2
                shift
                ;;
            --disk-gb=*) DISK_ARG=${1#*=} ;;
            --memory-mib)
                [ "$#" -ge 2 ] || usage_error '--memory-mib needs a value'
                MEM_ARG=$2
                shift
                ;;
            --memory-mib=*) MEM_ARG=${1#*=} ;;
            --cpus)
                [ "$#" -ge 2 ] || usage_error '--cpus needs a value'
                CPU_ARG=$2
                shift
                ;;
            --cpus=*)    CPU_ARG=${1#*=} ;;
            -h|--help)   usage; exit 0 ;;
            *)
                usage_error "unknown option or command: $1"
                ;;
        esac
        shift
    done
    [ -n "$MODE" ] || usage_error 'missing command: check, plan, guide, install-manager, create-vm or setup'
    validate_mode_options
}

# --- main -------------------------------------------------------------------
parse_args "$@"
validate_env
resolve_settings
validate_names
init_scratch

case "$MODE" in
    check)           cmd_check ;;
    plan)            cmd_plan ;;
    guide)           cmd_guide ;;
    install-manager) cmd_install_manager ;;
    create-vm)       cmd_create_vm ;;
    setup)           cmd_setup ;;
    *)               usage_error "unhandled command: $MODE" ;;
esac
