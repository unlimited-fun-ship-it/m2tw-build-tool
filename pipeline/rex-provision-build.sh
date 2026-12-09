#!/usr/bin/env bash
# rex-provision-build.sh - hand a source zip/folder to the Windows provisioner.
#
# This is a convenience wrapper for a VM that is already reachable through the
# Stage 2 key-only SSH identity. It uploads the source archive plus the
# provision/build scripts and runs provision-and-build.ps1 on the guest.
#
# For a genuinely fresh Windows machine without SSH, copy
# pipeline/guest/provision-and-build.ps1, build.ps1, and INSTALL-AND-BUILD.cmd
# to that machine and run the launcher there instead.
#
# Exit codes: 0 success, 2 usage, 3 environment/transfer, otherwise the guest
# provision/build exit code.

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"
load_config "${SCRIPT_DIR}/config.env"

REX_LOG_TAG=rex-provision

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new
    -o "UserKnownHostsFile=${SSH_KNOWN_HOSTS}" -i "${SSH_KEY_PATH}" -p "${SSH_PORT}")
SCP_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new
    -o "UserKnownHostsFile=${SSH_KNOWN_HOSTS}" -i "${SSH_KEY_PATH}" -P "${SSH_PORT}")
REMOTE="${VM_USER}@${SSH_HOST}"

SOURCE=""
REUSE=0
CONFIG="Release"
TARGET="all"
RUN_ID=""
PASS_ARGS=()
KEEP_TEMP=0
KEEP_REMOTE_ARCHIVE=0

usage() {
    cat <<EOF
Usage: $(basename -- "$0") <m2tw-2022.zip|source-dir> [options]
       $(basename -- "$0") --reuse-existing [options]

Options:
  --config Fast|Debug|Release|Bench|Retail
                                    build config (default Release); Fast/Bench
                                    use the tool's native zip packager, and the
                                    clang configurations are not supported
  --target all|romans|medieval2|rex|m2ex|rtw|m2   target (default all)
  --run-id <id>                     log/outbox id (default timestamped)
  --check-only                      only check readiness in the guest
  --preflight-only                  run build.ps1 preflight only
  --skip-install                    do not install missing tools
  --skip-vcpkg                      skip vcpkg install/integrate
  --skip-build                      prepare source/deps but do not build
  --force-source-copy               allow replacing an existing repo path
  --reuse-existing                  use the repo already at REPO_PATH
  --keep-temp                       keep the local temporary zip for a directory source
  --keep-remote-archive             keep the uploaded source zip on the guest
  -h, --help

The guest must be running and reachable by the pipeline SSH keys. For a fresh
Windows install, run provision-and-build.ps1 locally on that machine instead.

Guest defaults: REPO_PATH=${REPO_PATH}, PIPELINE_ROOT=${PIPELINE_ROOT}
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --config) CONFIG=${2:?--config needs a value}; shift 2 ;;
        --target) TARGET=${2:?--target needs a value}; shift 2 ;;
        --run-id) RUN_ID=${2:?--run-id needs a value}; shift 2 ;;
        --check-only) PASS_ARGS+=(-CheckOnly); shift ;;
        --preflight-only) PASS_ARGS+=(-PreflightOnly); shift ;;
        --skip-install) PASS_ARGS+=(-SkipInstall); shift ;;
        --skip-vcpkg) PASS_ARGS+=(-SkipVcpkg); shift ;;
        --skip-build) PASS_ARGS+=(-SkipBuild); shift ;;
        --force-source-copy) PASS_ARGS+=(-ForceSourceCopy); shift ;;
        --reuse-existing) REUSE=1; shift ;;
        --keep-temp) KEEP_TEMP=1; shift ;;
        --keep-remote-archive) KEEP_REMOTE_ARCHIVE=1; shift ;;
        --*) die "unknown option: $1" 2 ;;
        *)
            [ -z "$SOURCE" ] || die "only one source path is accepted" 2
            SOURCE=$1; shift ;;
    esac
done

# Config matrix (contract §A): the five upstream configurations are forwarded
# unchanged; the clang variants need ClangCL + clang vcpkg triplets that the
# tool does not set up, so reject them before any transfer with a clear message.
case "$CONFIG" in
    Fast|Debug|Release|Bench|Retail) ;;
    Debug-san|Bench-clang|Retail-clang)
        die "unsupported --config: ${CONFIG} (clang configurations need ClangCL + clang vcpkg triplets; not supported by this tool; see upstream docs/HOW_COMPILE.md)" 2 ;;
    *) die "invalid --config: ${CONFIG} (supported: Fast, Debug, Release, Bench, Retail)" 2 ;;
esac

[ "$REUSE" -eq 1 ] || [ -n "$SOURCE" ] || die "specify a source zip/folder or --reuse-existing" 2
[ "$REUSE" -eq 0 ] || [ -z "$SOURCE" ] || die "use either a source or --reuse-existing, not both" 2
[ -z "$RUN_ID" ] && RUN_ID="provision-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p -- "$REX_LOGS_DIR"

TMP_DIR=""
cleanup() {
    if [ -n "$TMP_DIR" ] && [ "$KEEP_TEMP" -eq 0 ]; then rm -rf -- "$TMP_DIR"; fi
}
trap cleanup EXIT

if [ "$REUSE" -eq 0 ]; then
    [ -e "$SOURCE" ] || die "source not found: $SOURCE" 2
    if [ -d "$SOURCE" ]; then
        command -v zip >/dev/null 2>&1 || die "zip is required to package a source directory" 3
        TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rex-provision.XXXXXX")
        UPLOAD_ZIP="${TMP_DIR}/m2tw-2022.zip"
        log "packing source directory: $SOURCE"
        ( cd -- "$SOURCE" && zip -qr "$UPLOAD_ZIP" . )
    else
        UPLOAD_ZIP=$SOURCE
    fi
fi

log "checking guest SSH: ${REMOTE} port ${SSH_PORT}"
if ! timeout 30 ssh "${SSH_OPTS[@]}" -- "$REMOTE" 'cmd /c echo REX_PROVISION_SSH_OK' 2>/dev/null | tr -d '\r' | grep -q REX_PROVISION_SSH_OK; then
    die "guest SSH is not ready; start the VM and complete Stage 2 first" 3
fi

REMOTE_PIPELINE=$(printf '%s' "$PIPELINE_ROOT" | sed 's#/#\\#g')
REMOTE_REPO=$(printf '%s' "$REPO_PATH" | sed 's#/#\\#g')
REMOTE_STATE_DIR="${REMOTE_PIPELINE}\\state"
REMOTE_INCOMING_DIR="${REMOTE_PIPELINE}\\incoming"
REMOTE_BIN_DIR='C:\ProgramData\m2tw-ci\bin'
REMOTE_ZIP="${REMOTE_INCOMING_DIR}\\m2tw-2022.zip"

log "creating guest directories"
timeout 60 ssh "${SSH_OPTS[@]}" -- "$REMOTE" \
    "cmd /c if not exist \"${REMOTE_INCOMING_DIR}\" mkdir \"${REMOTE_INCOMING_DIR}\" & if not exist \"${REMOTE_BIN_DIR}\" mkdir \"${REMOTE_BIN_DIR}\" & if not exist \"${REMOTE_STATE_DIR}\" mkdir \"${REMOTE_STATE_DIR}\""

if [ "$REUSE" -eq 0 ]; then
    log "uploading source archive to ${REMOTE_ZIP}"
    timeout 1800 scp "${SCP_OPTS[@]}" -- "$UPLOAD_ZIP" "${REMOTE}:${PIPELINE_ROOT}/incoming/m2tw-2022.zip"
fi

log "uploading provisioner and builder"
timeout 300 scp "${SCP_OPTS[@]}" -- \
    "${SCRIPT_DIR}/guest/provision-and-build.ps1" \
    "${SCRIPT_DIR}/guest/build.ps1" \
    "${REMOTE}:C:/ProgramData/m2tw-ci/bin/"

REMOTE_CMD="powershell -NoProfile -ExecutionPolicy Bypass -File \"C:\ProgramData\m2tw-ci\bin\provision-and-build.ps1\" -RunId ${RUN_ID} -Config ${CONFIG} -Target ${TARGET} -RepoPath \"${REMOTE_REPO}\" -PipelineRoot \"${REMOTE_PIPELINE}\" -ToolsDir \"$(printf '%s' "$GUEST_TOOLS_DIR" | sed 's#/#\\#g')\" -BuildScriptPath \"C:\ProgramData\m2tw-ci\bin\build.ps1\""
if [ "$REUSE" -eq 1 ]; then
    REMOTE_CMD+=" -ReuseExistingRepo"
else
    REMOTE_CMD+=" -SourceZip \"${REMOTE_ZIP}\""
fi
for a in "${PASS_ARGS[@]}"; do
    REMOTE_CMD+=" ${a}"
done

mkdir -p -- "$REX_STATE_DIR"
CONSOLE_LOG="${REX_LOGS_DIR}/${RUN_ID}-provision-console.log"
log "running provisioner on guest: run_id=${RUN_ID} config=${CONFIG} target=${TARGET}"
log "console log: ${CONSOLE_LOG}"
set +e
timeout 14400 ssh "${SSH_OPTS[@]}" -- "$REMOTE" "$REMOTE_CMD" 2>&1 | tee "$CONSOLE_LOG"
RC=${PIPESTATUS[0]}
set -e

log "fetching provision result JSON"
if timeout 60 scp "${SCP_OPTS[@]}" -- \
    "${REMOTE}:${PIPELINE_ROOT}/state/provision-${RUN_ID}.json" \
    "${REX_STATE_DIR}/provision-${RUN_ID}.json" 2>/dev/null; then
    log "result: ${REX_STATE_DIR}/provision-${RUN_ID}.json"
else
    log "warning: provision result not found on guest"
fi

if [ "$RC" -eq 0 ]; then
    log "PROVISION_BUILD_OK run=${RUN_ID}"
    log "guest outbox: ${REMOTE_PIPELINE}\\outbox\\${RUN_ID}"
    if [ "$REUSE" -eq 0 ] && [ "$KEEP_REMOTE_ARCHIVE" -eq 0 ]; then
        log "removing uploaded source archive from guest"
        timeout 60 ssh "${SSH_OPTS[@]}" -- "$REMOTE" "cmd /c del /q \"${REMOTE_ZIP}\"" 2>/dev/null || true
    fi
else
    log "provisioner failed with exit ${RC}; see ${CONSOLE_LOG}"
fi
exit "$RC"
