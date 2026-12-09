#!/usr/bin/env bash
# rex-menu.sh - small interactive menu for the REX/M2EX pipeline.
#
# Read-only status is the default view.  Actions call the same scripts used on
# the CLI (rex-build.sh, rex-doctor.sh, rex-status.sh, rex-cleanup.sh) so the
# menu cannot diverge from the pipeline behaviour.
#
# Non-interactive options:
#   --status     print status and exit
#   --help       show help
#
# The optional desktop launcher runs this script in a terminal.

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"
load_config "${SCRIPT_DIR}/config.env"

REX_LOG_TAG=rex-menu
NO_PAUSE=0

usage() {
    cat <<EOF
Usage: $(basename -- "$0") [--status] [--help]

Interactive menu for:
  status, doctor, build (source/config/target/format), VM start/stop/ssh,
  clean old builds, show latest artifacts.
EOF
}

case "${1:-}" in
    --status) "$SCRIPT_DIR/rex-status.sh"; exit 0 ;;
    --help|-h) usage; exit 0 ;;
    '') ;;
    *) die "unknown option: $1" 2 ;;
esac

pause() {
    [ "$NO_PAUSE" -eq 1 ] && return 0
    printf '\nPress Enter to continue...' >&2
    read -r _ || true
}

status_line() {
    "$SCRIPT_DIR/rex-status.sh" --quiet 2>/dev/null || true
}

show_status() {
    "$SCRIPT_DIR/rex-status.sh" || true
}

doctor() {
    echo
    echo 'Running read-only doctor (host + guest if running)...'
    "$SCRIPT_DIR/rex-doctor.sh" --vm || true
}

start_vm() {
    "$SCRIPT_DIR/rex-vm.sh" start headless && "$SCRIPT_DIR/rex-vm.sh" ssh-ready 180
}

stop_vm() {
    "$SCRIPT_DIR/rex-vm.sh" stop
}

ssh_shell() {
    "$SCRIPT_DIR/rex-vm.sh" ssh
}

cleanup() {
    "$SCRIPT_DIR/rex-cleanup.sh" --dry-run
    echo
    read -r -p 'Delete the listed host runs now? [y/N] ' answer
    case "$answer" in
        y|Y|yes|YES) "$SCRIPT_DIR/rex-cleanup.sh" ;;
        *) echo 'No host runs deleted.' ;;
    esac
}

latest_artifacts() {
    if [ -L "$ARTIFACTS_ROOT/latest" ]; then
        echo "latest -> $(readlink -f "$ARTIFACTS_ROOT/latest" 2>/dev/null || true)"
    fi
    if [ -f "$ARTIFACTS_ROOT/state.json" ]; then
        python3 - "$ARTIFACTS_ROOT/state.json" <<'PY'
import json, sys
try:
    s=json.load(open(sys.argv[1], encoding='utf-8'))['latest']
    print(f"run: {s.get('run_id')}  branch: {s.get('branch','')}  config/target: {s.get('config')}/{s.get('target')}  format: {s.get('format')}")
    for p in s.get('packages', []):
        print(f"  {p.get('name')}  {p.get('size')} bytes")
except Exception as ex:
    print('no published state:', ex)
PY
    else
        echo 'No Stage 4 published state yet.'
    fi
}

build() {
    local mode config target fmt source stop_after source_arg
    echo
    echo 'Build source:'
    echo '  1) saved state (recommended)'
    echo '  2) source zip'
    echo '  3) source directory'
    read -r -p 'Choice [1]: ' mode
    mode=${mode:-1}
    case "$mode" in
        1) source_arg=(--reuse-source) ;;
        2) read -r -p 'Zip path: ' source_arg_path; source_arg=(--source "$source_arg_path") ;;
        3) read -r -p 'Source directory: ' source_arg_path; source_arg=(--source "$source_arg_path") ;;
        *) echo 'Cancelled.'; return 0 ;;
    esac
    while true; do
        read -r -p 'Config [Fast/Debug/Release/Bench/Retail] (Release): ' config
        config=${config:-Release}
        case "$config" in
            Fast|Debug|Release|Bench|Retail) break ;;
            Debug-san|Bench-clang|Retail-clang)
                echo "Unsupported config '${config}': clang configurations need ClangCL + clang vcpkg triplets; choose Fast, Debug, Release, Bench or Retail (see upstream docs/HOW_COMPILE.md)." >&2
                ;;
            *)
                echo "Invalid config '${config}'; choose Fast, Debug, Release, Bench or Retail." >&2
                ;;
        esac
    done
    case "$config" in
        Fast|Bench) echo "note: ${config} uses the tool's native zip packager; rex-build.sh forces zip for it." ;;
    esac
    read -r -p 'Target [all/rex/m2ex] (all): ' target
    target=${target:-all}
    read -r -p 'Format [7z/zip] (7z): ' fmt
    fmt=${fmt:-7z}
    read -r -p 'Stop VM after build? [y/N] ' stop_after
    local args=("$SCRIPT_DIR/rex-build.sh" --config "$config" --target "$target" --format "$fmt" "${source_arg[@]}")
    case "$stop_after" in y|Y|yes|YES) args+=(--stop) ;; esac
    echo
    echo "Running: ${args[*]}"
    echo
    "${args[@]}"
}

while true; do
    clear 2>/dev/null || true
    cat <<EOF
REX/M2EX pipeline menu
=====================
$(status_line)

1) Status
2) Doctor (read-only; guest checks when VM running)
3) Build both games / REX / M2EX
4) Start VM
5) Stop VM
6) Open SSH shell
7) Clean old builds (dry-run first)
8) Show latest artifacts
9) Quit
EOF
    read -r -p 'Choose [1-9]: ' choice
    case "$choice" in
        1) show_status; pause ;;
        2) doctor; pause ;;
        3) build; pause ;;
        4) start_vm; pause ;;
        5) stop_vm; pause ;;
        6) ssh_shell; pause ;;
        7) cleanup; pause ;;
        8) latest_artifacts; pause ;;
        9|q|Q) exit 0 ;;
        *) : ;;
    esac
done
