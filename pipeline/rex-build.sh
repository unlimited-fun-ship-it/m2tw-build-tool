#!/usr/bin/env bash
# rex-build.sh - Stage 4 host orchestrator for the REX/M2EX pipeline.
#
# One command takes a local source (clone, zip, or directory), imports it,
# transfers the smallest viable bundle, applies it in the guest, builds and
# packages the requested games, verifies the artifacts, and publishes an
# immutable run under ${ARTIFACTS_ROOT}/runs/<run_id>/.
#
# It never contacts a private repository or the network for source.  The guest
# must have completed the Stage 2 SSH bootstrap unless --no-vm-start is used.
#
# Exit codes: 0 success/up-to-date, 2 usage, 3 preflight, 4 source import,
#             5 VM/SSH, 6 bundle/apply, 7 build, 8 artifact verification,
#             9 publish, 75 another Stage 4 run holds the lock.

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"
load_config "${SCRIPT_DIR}/config.env"

REX_LOG_TAG=rex-build

# --- defaults ---------------------------------------------------------------
SOURCE=""
REUSE_SOURCE=0
BRANCH_ARG=""
REF_ARG=""
BRANCH=""
GUEST_BRANCHES=${GUEST_RETENTION_BRANCHES:-2022}
CONFIG=${DEFAULT_CONFIG:-Release}
TARGET=${DEFAULT_TARGET:-all}
FORMAT=7z
PDB=0
FORCE=0
PREPARE_ONLY=0
NO_VM_START=0
STOP_VM=0
DRY_RUN=0
TIMEOUT=${BUILD_TIMEOUT_SECONDS:-7200}
RUN_ID=""
KEEP_RUNS=${RETENTION_RUNS:-1}
KEEP_RUNS_PER_BRANCH=${RETENTION_PER_BRANCH:-1}
# Portable default for kits/checkouts whose config.env does not set it; the
# build host's config.env still supplies its own ARTIFACTS_ROOT and wins.
ARTIFACTS_ROOT=${ARTIFACTS_ROOT:-$HOME/.local/share/m2tw-builds}

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new
    -o "UserKnownHostsFile=${SSH_KNOWN_HOSTS}" -i "${SSH_KEY_PATH}" -p "${SSH_PORT}")
SCP_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new
    -o "UserKnownHostsFile=${SSH_KNOWN_HOSTS}" -i "${SSH_KEY_PATH}" -P "${SSH_PORT}")
REMOTE="${VM_USER}@${SSH_HOST}"

SOURCE_STATE="${REX_STATE_DIR}/source-latest.json"
STAGE4_STATE="${ARTIFACTS_ROOT}/state.json"
LOCK="${REX_STATE_DIR}/rex-build.lock"
LOG=""
TMP_DIR=""
VM_STARTED_BY_US=0
STOP_ACTIVE=0

usage() {
    cat <<EOF
Usage: $(basename -- "$0") [options]

Options:
  --source <path>          source clone, ZIP, or directory (default: reuse latest state)
  --reuse-source           use state/source-latest.json without importing
  --branch <name>          branch label for this build (default: recorded with the
                           source, else derived from its name, e.g.
                           import-family-tree-kin-marriage -> family-tree-kin-marriage).
                           Retention keeps the newest run of every branch on the
                           Linux host (or the newest --keep-per-branch runs).
  --ref <name>             source git ref to import (default: ${SOURCE_REF:-2022};
                           git clone sources only). --branch remains only the
                           retention label. The guest checks out this ref.
  --keep-per-branch N      after publishing, keep the newest N runs of every
                           branch plus the newest RETENTION_RUNS runs overall
                           (default ${KEEP_RUNS_PER_BRANCH}); pinned runs in
                           keep.txt are always kept.
  --guest-branches <list>  branches whose build outbox may stay on the Windows
                           guest (default: ${GUEST_BRANCHES}; '*' = all branches,
                           comma-separated list = those branches). The host always
                           keeps one published build per branch.
  --config Fast|Debug|Release|Bench|Retail
                           default ${CONFIG}; Fast/Bench are dev configs that
                           always use the tool's native zip packager
                           (clang variants are not supported)
  --target all|rex|m2ex    default all (aliases romans/rtw, medieval2/m2)
  --format 7z|zip           default 7z; Fast/Bench force zip (an explicit 7z is
                           overridden, not fatal)
  --pdb                    request symbols (separate symbols archive)
  --force                  ignore up-to-date state and rebuild
  --prepare-only           import + bundle + transfer only; no apply/build
  --no-vm-start            require the VM to be already running
  --stop                   power off the VM after the run
  --dry-run                print the plan; do not start the VM or write artifacts
  --run-id <id>            override the generated run id
  --timeout <seconds>      overall build timeout (default ${TIMEOUT})
  -h, --help

Guest defaults: repo=${REPO_PATH}, root=${PIPELINE_ROOT}
Artifacts: ${ARTIFACTS_ROOT}/runs/<run_id>/
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --source) SOURCE=${2:?--source needs a path}; shift 2 ;;
        --reuse-source) REUSE_SOURCE=1; shift ;;
        --branch) BRANCH_ARG=${2:?--branch needs a name}; shift 2 ;;
        --ref) REF_ARG=${2:?--ref needs a value}; shift 2 ;;
        --keep-per-branch) KEEP_RUNS_PER_BRANCH=${2:?--keep-per-branch needs a number}; shift 2 ;;
        --guest-branches) GUEST_BRANCHES=${2?--guest-branches needs a value}; shift 2 ;;
        --config) CONFIG=${2:?--config needs a value}; shift 2 ;;
        --target) TARGET=${2:?--target needs a value}; shift 2 ;;
        --format) FORMAT=${2:?--format needs a value}; shift 2 ;;
        --pdb) PDB=1; shift ;;
        --force) FORCE=1; shift ;;
        --prepare-only) PREPARE_ONLY=1; shift ;;
        --no-vm-start) NO_VM_START=1; shift ;;
        --stop) STOP_VM=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --run-id) RUN_ID=${2:?--run-id needs a value}; shift 2 ;;
        --timeout) TIMEOUT=${2:?--timeout needs a value}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        *) die "unknown option: $1" 2 ;;
    esac
done
[ "$#" -eq 0 ] || die "unexpected positional arguments: $*" 2
[[ "$TIMEOUT" =~ ^[0-9]+$ ]] || die "--timeout must be an integer" 2
case "$CONFIG" in
    Fast|Debug|Release|Bench|Retail) ;;
    Debug-san|Bench-clang|Retail-clang)
        die "unsupported --config: ${CONFIG} (clang configurations need ClangCL + clang vcpkg triplets; not supported by this tool; see upstream docs/HOW_COMPILE.md)" 2 ;;
    *) die "invalid --config: ${CONFIG} (supported: Fast, Debug, Release, Bench, Retail)" 2 ;;
esac
case "$TARGET" in
    all) ;;
    rex|romans|rtw) TARGET=rex ;;
    m2ex|medieval2|m2) TARGET=m2ex ;;
    *) die "invalid --target: $TARGET" 2 ;;
esac
case "$FORMAT" in
    7z|zip) ;;
    both) die "--format both is not implemented yet; use 7z or zip" 2 ;;
    *) die "invalid --format: $FORMAT" 2 ;;
esac
[ "$REUSE_SOURCE" -eq 0 ] || [ -z "$SOURCE" ] || die "use either --source or --reuse-source, not both" 2
[[ "$KEEP_RUNS_PER_BRANCH" =~ ^[0-9]+$ ]] && [ "$KEEP_RUNS_PER_BRANCH" -ge 1 ] \
    || die "--keep-per-branch must be >= 1" 2
if [ -n "$BRANCH_ARG" ] && { ! [[ "$BRANCH_ARG" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$ ]] || [[ "$BRANCH_ARG" == *..* ]]; }; then
    die "invalid --branch label: ${BRANCH_ARG}" 2
fi
REF=${REF_ARG:-${SOURCE_REF:-2022}}
[ -n "$REF" ] || die "--ref must not be empty" 2
if [ -n "$REF_ARG" ] && [ -z "$SOURCE" ]; then
    die "--ref requires --source (the saved source keeps the ref it was imported with)" 2
fi
if [ -n "$REF_ARG" ] && [ -n "$SOURCE" ] && [ -e "$SOURCE" ] && [ ! -d "$SOURCE/.git" ] && [ ! -f "$SOURCE/.git" ]; then
    die "--ref only works with a git clone source (got: ${SOURCE})" 2
fi
if ! python3 "${REX_LIB_DIR}/runs.py" guest-keep --root "$ARTIFACTS_ROOT" \
    --branches "$GUEST_BRANCHES" --check-spec >/dev/null 2>&1; then
    die "invalid --guest-branches list: ${GUEST_BRANCHES} (use branch names, comma-separated, or '*')" 2
fi
[ -n "$SOURCE" ] || [ "$REUSE_SOURCE" -eq 1 ] || [ -f "$SOURCE_STATE" ] || die "no --source and no saved source state; pass --source" 2
[ -z "$RUN_ID" ] && RUN_ID=$(run_id)

mkdir -p -- "$REX_LOGS_DIR" "$REX_STATE_DIR" "$ARTIFACTS_ROOT"
LOG="${REX_LOGS_DIR}/${RUN_ID}.log"
printf '' > "$LOG"
TMP_DIR=$(mktemp -d "${REX_STATE_DIR}/.stage4-${RUN_ID}.XXXXXX") || die "cannot create temporary directory" 3

log() { printf '%s [%s] %s\n' "$(now_utc)" "$REX_LOG_TAG" "$*" | tee -a "$LOG" >&2; }
warn() { printf '%s [%s:warn] %s\n' "$(now_utc)" "$REX_LOG_TAG" "$*" | tee -a "$LOG" >&2; }
err() { printf '%s [%s:error] %s\n' "$(now_utc)" "$REX_LOG_TAG" "$*" | tee -a "$LOG" >&2; }
die4() { err "$*"; exit "$2"; }

win_path() { printf '%s' "$1" | sed 's#/#\\#g'; }
REPO_WIN=$(win_path "$REPO_PATH")
PIPE_WIN=$(win_path "$PIPELINE_ROOT")
TOOLS_WIN=$(win_path "$GUEST_TOOLS_DIR")

# --- config matrix / packaging rules (contract §A) --------------------------
# Supported configs: Fast, Debug, Release, Bench, Retail (clang variants are
# rejected in argument parsing).  The upstream build.py packager cannot select
# Fast/Bench, so the guest builds them and uses the tool's native zip packager;
# Stage 4 therefore always requests zip for those two configs.  An explicit
# --format 7z is overridden (not fatal) with a clear log note.
case "$CONFIG" in
    Fast|Bench)
        if [ "$FORMAT" != "zip" ]; then
            log "config ${CONFIG}: forcing format zip for the native zip packager (requested ${FORMAT} is overridden, not fatal)"
            FORMAT=zip
        else
            log "config ${CONFIG}: format zip for the native zip packager"
        fi
        ;;
esac

# package_mode_for_format FORMAT - guest packager mode: 7z -> BuildPy (the
# upstream build.py packager), zip -> Native (the tool's zip/native packager).
package_mode_for_format() {
    case "$1" in
        7z) printf '%s\n' BuildPy ;;
        zip) printf '%s\n' Native ;;
        *) return 1 ;;
    esac
}

# artifact_name GAME - package file name for the current CONFIG/FORMAT.
artifact_name() {
    if [ "$FORMAT" = "7z" ]; then
        printf '%s-%s.7z' "$1" "$CONFIG"
    else
        printf '%s-%s.zip' "$1" "$CONFIG"
    fi
}

cleanup() {
    local rc=$?
    if [ "$STOP_ACTIVE" -eq 1 ] && [ "$STOP_VM" -eq 1 ]; then
        stop_vm || true
    fi
    if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then rm -rf -- "$TMP_DIR"; fi
}
trap cleanup EXIT

remote_exec() {
    local label=$1; shift
    timeout "$SSH_TIMEOUT_STEP" ssh "${SSH_OPTS[@]}" -- "$REMOTE" "$@" 2>&1 | tee -a "$LOG"
    return "${PIPESTATUS[0]}"
}

guest_head() {
    timeout "$SSH_TIMEOUT_STEP" ssh "${SSH_OPTS[@]}" -- "$REMOTE" \
        "git -C \"${REPO_WIN}\" rev-parse HEAD" 2>/dev/null | tr -d '\r\n'
}

guest_status() {
    timeout "$SSH_TIMEOUT_STEP" ssh "${SSH_OPTS[@]}" -- "$REMOTE" \
        "git -C \"${REPO_WIN}\" status --porcelain" 2>/dev/null | tr -d '\r'
}

vm_state() {
    # 9>&- : VBoxManage may spawn the long-lived VBoxSVC daemon, which would otherwise
    # inherit the build-lock fd and keep the flock set after this script exits.
    VBoxManage showvminfo "$VM_NAME" --machinereadable 9>&- 2>/dev/null |
        sed -n 's/^VMState="\(.*\)"$/\1/p' || true
}

ensure_vm() {
    local state
    state=$(vm_state)
    if [ "$state" != "running" ]; then
        [ "$NO_VM_START" -eq 1 ] && die4 "VM ${VM_NAME} is ${state:-unknown} and --no-vm-start was given" 5
        log "starting VM ${VM_NAME} headless"
        "${SCRIPT_DIR}/rex-vm.sh" start headless 9>&- >>"$LOG" 2>&1 || die4 "failed to start VM" 5
        VM_STARTED_BY_US=1
    else
        log "VM ${VM_NAME} already running"
    fi
    if ! "${SCRIPT_DIR}/rex-vm.sh" ssh-ready 180 9>&- >>"$LOG" 2>&1; then
        die4 "guest SSH did not become ready" 5
    fi
}

stop_vm() {
    local state
    state=$(vm_state)
    [ "$state" = "running" ] || return 0
    log "stopping VM ${VM_NAME}"
    timeout "$SSH_TIMEOUT_STEP" ssh "${SSH_OPTS[@]}" -- "$REMOTE" 'shutdown /s /f /t 0 /c "Stage 4 rex-build.sh --stop"' >/dev/null 2>&1 || true
    local i
    for i in $(seq 1 60); do
        [ "$(vm_state)" = "poweroff" ] && { log "VM powered off"; return 0; }
        sleep 3
    done
    warn "VM did not power off within timeout"
}

load_source_state() {
    [ -f "$SOURCE_STATE" ] || die4 "source state not found: $SOURCE_STATE (run rex-import-source.sh)" 4
    SRC_COMMIT=$(json_get "$SOURCE_STATE" source.commit) || die4 "source state has no commit" 4
    SRC_COMMIT_SHORT=$(json_get "$SOURCE_STATE" source.commit_short "${SRC_COMMIT:0:12}") || true
    SRC_FINGERPRINT=$(json_get "$SOURCE_STATE" source.fingerprint) || die4 "source state has no fingerprint" 4
    SRC_REF=$(json_get "$SOURCE_STATE" source.ref "${SOURCE_REF:-2022}") || true
    SRC_BRANCH=$(json_get "$SOURCE_STATE" source.branch "") || true
    SRC_INPUT=$(json_get "$SOURCE_STATE" source.input_basename "") || true
    SRC_TREE_DIR=$(json_get "$SOURCE_STATE" source.tree_dir "") || true
    SRC_IMPORT_REPO=$(json_get "$SOURCE_STATE" source.import_repo "") || true
    if [ -n "$SRC_IMPORT_REPO" ] && [ "${SRC_IMPORT_REPO#/}" = "$SRC_IMPORT_REPO" ]; then
        SRC_IMPORT_REPO="${REX_WORK_ROOT}/${SRC_IMPORT_REPO}"
    fi
    SEED_PATH=$(json_get "$SOURCE_STATE" bundles.seed.path "") || true
    SEED_SHA=$(json_get "$SOURCE_STATE" bundles.seed.sha256 "") || true
    DELTA_PATH=$(json_get "$SOURCE_STATE" bundles.delta.path "") || true
    DELTA_SHA=$(json_get "$SOURCE_STATE" bundles.delta.sha256 "") || true
    DELTA_BASE=$(json_get "$SOURCE_STATE" bundles.delta.base_commit "") || true
    REX_DATA_FILES=$(json_get "$SOURCE_STATE" source.targets.rex.data_files 0) || REX_DATA_FILES=0
    M2EX_DATA_FILES=$(json_get "$SOURCE_STATE" source.targets.m2ex.data_files 0) || M2EX_DATA_FILES=0
    [ -n "$SEED_PATH" ] && [ -n "$SEED_SHA" ] || die4 "source state has no seed bundle" 4
    if [ -n "$SEED_PATH" ] && [ "${SEED_PATH#/}" = "$SEED_PATH" ]; then SEED_PATH="${REX_WORK_ROOT}/${SEED_PATH}"; fi
    if [ -n "$DELTA_PATH" ] && [ "${DELTA_PATH#/}" = "$DELTA_PATH" ]; then DELTA_PATH="${REX_WORK_ROOT}/${DELTA_PATH}"; fi
    [ -f "$SEED_PATH" ] || die4 "seed bundle missing: $SEED_PATH" 4
    [ -n "$DELTA_PATH" ] && [ -f "$DELTA_PATH" ] || true
}

resolve_branch() {
    if [ -n "$BRANCH_ARG" ]; then
        BRANCH=$BRANCH_ARG
    elif [ -n "${SRC_BRANCH:-}" ]; then
        BRANCH=$SRC_BRANCH
    else
        local input=${SRC_INPUT:-}
        [ -n "$input" ] || input=$(basename -- "${SOURCE:-}")
        BRANCH=$(python3 "${REX_LIB_DIR}/runs.py" label --input "$input" --ref "${SRC_REF:-2022}" 2>/dev/null) || BRANCH=""
    fi
    [ -n "$BRANCH" ] || BRANCH="unknown"
    if ! [[ "$BRANCH" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$ ]] || [[ "$BRANCH" == *..* ]]; then
        die4 "invalid branch label: ${BRANCH}" 2
    fi
}

import_source_try() {
    local base=${1:-}
    [ -n "$SOURCE" ] || return 1
    [ -e "$SOURCE" ] || return 1
    local args=("$SOURCE" --quiet)
    if [ -d "$SOURCE/.git" ] || [ -f "$SOURCE/.git" ]; then
        args+=(--ref "$REF")
    else
        [ -z "$REF_ARG" ] || die "source import failed: --ref requires a git clone source" 4
    fi
    [ -n "$BRANCH_ARG" ] && args+=(--branch "$BRANCH_ARG")
    [ -n "$base" ] && args+=(--base "$base")
    log "importing source: $SOURCE${base:+ (delta base $base)}"
    if ! "${SCRIPT_DIR}/rex-import-source.sh" "${args[@]}" >>"$LOG" 2>&1; then
        return 1
    fi
    load_source_state
    # A successful staged-ZIP import renames the archive inside incoming/.
    # Follow that renamed path so a subsequent delta/seed retry uses the file
    # that actually exists, instead of the now-missing original name.
    local source_dir
    source_dir=$(dirname -- "$SOURCE")
    if [ -n "$SRC_INPUT" ] && [ -f "${source_dir}/${SRC_INPUT}" ]; then
        SOURCE="${source_dir}/${SRC_INPUT}"
    fi
}

import_source() {
    import_source_try "${1:-}" || die4 "source import failed; see $LOG" 4
}

check_up_to_date() {
    [ "$FORCE" -eq 0 ] || return 1
    [ -f "$STAGE4_STATE" ] || return 1
    python3 - "$STAGE4_STATE" "$ARTIFACTS_ROOT" "$SRC_FINGERPRINT" "$CONFIG" "$TARGET" "$FORMAT" <<'PY'
import hashlib, json, os, sys
state_path, root, fingerprint, config, target, fmt = sys.argv[1:]
try:
    with open(state_path, encoding='utf-8') as f: state = json.load(f)
    latest = state['latest']
    run_id = latest['run_id']
    if latest.get('source_fingerprint') != fingerprint: sys.exit(1)
    if latest.get('config') != config or latest.get('target') != target or latest.get('format') != fmt: sys.exit(1)
    run_dir = os.path.join(root, 'runs', run_id)
    packages = latest.get('packages', [])
    if not packages: sys.exit(1)
    for p in packages:
        path = os.path.join(run_dir, p['name'])
        if not os.path.isfile(path): sys.exit(1)
        h = hashlib.sha256(open(path,'rb').read()).hexdigest()
        if h != p['sha256']: sys.exit(1)
    print(run_id)
except Exception:
    sys.exit(1)
PY
}

verify_guest_checkout() {
    local expected=$1 head status
    head=$(guest_head || true)
    status=$(guest_status || true)
    [ "$head" = "$expected" ] || die4 "guest HEAD is ${head:-missing}, expected $expected" 6
    [ -z "$status" ] || die4 "guest worktree is dirty after apply: $status" 6
    log "guest checkout verified: HEAD=$head clean=true"
}

choose_bundle() {
    local ghead=$1 gstatus=$2
    BUNDLE_MODE=seed
    BUNDLE_PATH="$SEED_PATH"
    BUNDLE_SHA="$SEED_SHA"
    if [ "$ghead" = "$SRC_COMMIT" ] && [ -z "$gstatus" ]; then
        BUNDLE_MODE=none
        BUNDLE_PATH=""
        BUNDLE_SHA=""
    elif [ -n "$DELTA_PATH" ] && [ -n "$DELTA_SHA" ] && [ "$ghead" = "$DELTA_BASE" ]; then
        BUNDLE_MODE=delta
        BUNDLE_PATH="$DELTA_PATH"
        BUNDLE_SHA="$DELTA_SHA"
    fi
    log "bundle selection: mode=${BUNDLE_MODE} guest_head=${ghead:-none} source=${SRC_COMMIT}"
}

make_request() {
    python3 - "$TMP_DIR/request.json" "$RUN_ID" "$SRC_COMMIT" "$SRC_FINGERPRINT" "$CONFIG" "$TARGET" "$FORMAT" "$BUNDLE_MODE" "$BUNDLE_PATH" "$BUNDLE_SHA" "$PDB" "$BRANCH" <<'PY'
import json, sys
out, run_id, commit, fingerprint, config, target, fmt, mode, bundle, sha, pdb, branch = sys.argv[1:]
rec = {
  'schema': 1,
  'run_id': run_id,
  'branch': branch,
  'source_commit': commit,
  'source_fingerprint': fingerprint,
  'config': config,
  'target': target,
  'package_format': fmt,
  'bundle': {'mode': mode, 'name': (bundle.rsplit('/',1)[-1] if bundle else ''), 'sha256': sha},
  'include_symbols': bool(int(pdb)),
}
with open(out, 'w', encoding='utf-8') as f: json.dump(rec, f, indent=2, sort_keys=True)
PY
}

ensure_remote_dirs() {
    local inbox
    inbox="${PIPE_WIN}\\inbox\\${RUN_ID}"
    timeout "$SSH_TIMEOUT_STEP" ssh "${SSH_OPTS[@]}" -- "$REMOTE" \
        "cmd /c if not exist \"${inbox}\" mkdir \"${inbox}\" & if not exist \"C:\\ProgramData\\m2tw-ci\\bin\" mkdir \"C:\\ProgramData\\m2tw-ci\\bin\"" >>"$LOG" 2>&1 ||
        die4 "cannot create guest inbox/scripts directories" 6
}

scp_with_retry() {
    local label=$1; shift
    local attempt rc=1
    for attempt in 1 2 3; do
        if scp "${SCP_OPTS[@]}" -- "$@" >>"$LOG" 2>&1; then
            return 0
        fi
        rc=$?
        warn "$label failed (attempt $attempt/3); retrying in 3s"
        sleep 3
    done
    return "$rc"
}

upload_scripts() {
    log "uploading guest scripts"
    scp_with_retry "guest script upload" \
        "${SCRIPT_DIR}/guest/apply-bundle.ps1" "${SCRIPT_DIR}/guest/build.ps1" \
        "${SCRIPT_DIR}/guest/prune-outbox.ps1" \
        "${REMOTE}:C:/ProgramData/m2tw-ci/bin/" ||
        die4 "failed to upload guest scripts" 5
}

transfer_bundle() {
    local remote_bundle="${PIPE_WIN}\\inbox\\${RUN_ID}\\source.bundle"
    make_request
    scp_with_retry "request.json transfer" "$TMP_DIR/request.json" "${REMOTE}:${PIPELINE_ROOT}/inbox/${RUN_ID}/request.json" ||
        die4 "failed to transfer request.json" 6
    if [ -n "$BUNDLE_PATH" ]; then
        log "uploading ${BUNDLE_MODE} bundle ($(stat -c%s "$BUNDLE_PATH") bytes)"
        scp_with_retry "source bundle transfer" "$BUNDLE_PATH" "${REMOTE}:${PIPELINE_ROOT}/inbox/${RUN_ID}/source.bundle" ||
            die4 "failed to transfer source bundle" 6
        local remote_sha
        remote_sha=$(timeout "$SSH_TIMEOUT_STEP" ssh "${SSH_OPTS[@]}" -- "$REMOTE" \
            "powershell -NoProfile -Command \"(Get-FileHash -LiteralPath '${remote_bundle}' -Algorithm SHA256).Hash.ToLower()\"" 2>/dev/null | tr -d '\r\n')
        [ "$remote_sha" = "$BUNDLE_SHA" ] || die4 "guest bundle SHA mismatch: $remote_sha != $BUNDLE_SHA" 6
        log "guest bundle SHA verified"
    fi
}

apply_bundle() {
    [ "$BUNDLE_MODE" = "none" ] && return 0
    local remote_bundle="${PIPE_WIN}\\inbox\\${RUN_ID}\\source.bundle"
    log "applying ${BUNDLE_MODE} bundle in guest"
    set +e
    timeout "$TIMEOUT" ssh "${SSH_OPTS[@]}" -- "$REMOTE" \
        "powershell -NoProfile -ExecutionPolicy Bypass -File C:\\ProgramData\\m2tw-ci\\bin\\apply-bundle.ps1 -BundlePath ${remote_bundle} -ExpectedSha256 ${BUNDLE_SHA} -Commit ${SRC_COMMIT} -RepoPath ${REPO_WIN} -Ref ${SRC_REF}" 2>&1 |
        tee -a "$LOG"
    local rc=${PIPESTATUS[0]}
    set -e
    [ "$rc" -eq 0 ] || die4 "apply-bundle.ps1 failed (exit $rc)" 6
}

# prune_guest_outbox [reason]
# The host decides which outboxes may stay on the guest: the newest host run of
# every branch listed in GUEST_BRANCHES (default: only the main 2022 branch).
# Everything else is removed from the Windows guest; the Linux host keeps its
# published per-branch builds regardless.
prune_guest_outbox() {
    local why=${1:-retention}
    local json keep_csv keep_note cmd rc
    if ! json=$(python3 "${REX_LIB_DIR}/runs.py" guest-keep --root "$ARTIFACTS_ROOT" \
        --branches "$GUEST_BRANCHES" --json 2>>"$LOG"); then
        warn "cannot compute guest outbox retention; leaving the guest outbox untouched"
        return 0
    fi
    keep_csv=$(printf '%s' "$json" | python3 -c 'import json,sys; print(",".join(json.load(sys.stdin)["keep"]))')
    # The guest helper is uploaded with the build scripts, but the run-start
    # prune can happen first on a fresh guest; upload it on demand.
    if ! timeout 20 ssh "${SSH_OPTS[@]}" -- "$REMOTE" \
        'cmd /c if exist "C:\ProgramData\m2tw-ci\bin\prune-outbox.ps1" (exit /b 0) else (exit /b 1)' >/dev/null 2>&1; then
        timeout 20 ssh "${SSH_OPTS[@]}" -- "$REMOTE" \
            'cmd /c if not exist "C:\ProgramData\m2tw-ci\bin" mkdir "C:\ProgramData\m2tw-ci\bin"' >>"$LOG" 2>&1 || true
        if ! timeout 60 scp "${SCP_OPTS[@]}" -- "${SCRIPT_DIR}/guest/prune-outbox.ps1" \
            "${REMOTE}:C:/ProgramData/m2tw-ci/bin/" >>"$LOG" 2>&1; then
            warn "cannot upload guest prune script; leaving the guest outbox untouched"
            return 0
        fi
    fi
    keep_note=$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(",".join("%s=%s" % (b, r) for b, r in d["branches"].items()) or "none")')
    log "pruning guest outbox (${why}; guest branches='${GUEST_BRANCHES}'; keeps ${keep_note})"
    cmd="powershell -NoProfile -ExecutionPolicy Bypass -File C:\\ProgramData\\m2tw-ci\\bin\\prune-outbox.ps1 -PipelineRoot ${PIPE_WIN}"
    [ -n "$keep_csv" ] && cmd="${cmd} -KeepNames ${keep_csv}"
    set +e
    timeout "$SSH_TIMEOUT_STEP" ssh "${SSH_OPTS[@]}" -- "$REMOTE" "$cmd" 2>&1 | tee -a "$LOG"
    rc=${PIPESTATUS[0]}
    set -e
    [ "$rc" -eq 0 ] || warn "could not prune guest outbox (exit ${rc})"
}

run_build() {
    local mode
    mode=$(package_mode_for_format "$FORMAT") || die4 "unsupported package format: $FORMAT" 2
    log "starting guest build: config=$CONFIG target=$TARGET format=$FORMAT package_mode=$mode"
    local extra=""
    if [ "$PDB" -eq 1 ]; then
        extra="-IncludeSymbols"
        [ "$FORMAT" = "7z" ] && warn "symbols are not included in 7z packages; --pdb currently only affects the native zip path"
    fi
    set +e
    timeout "$TIMEOUT" ssh "${SSH_OPTS[@]}" -- "$REMOTE" \
        "powershell -NoProfile -ExecutionPolicy Bypass -File C:\\ProgramData\\m2tw-ci\\bin\\build.ps1 -RunId ${RUN_ID} -Config ${CONFIG} -Target ${TARGET} -Commit ${SRC_COMMIT} -PackageMode ${mode} -RepoPath ${REPO_WIN} -PipelineRoot ${PIPE_WIN} -ToolsDir ${TOOLS_WIN} ${extra}" 2>&1 |
        tee -a "$LOG"
    local rc=${PIPESTATUS[0]}
    set -e
    if [ "$rc" -ne 0 ]; then
        warn "build.ps1 failed (exit $rc); fetching outbox result for diagnosis"
        fetch_outbox false || true
        die4 "build failed (exit $rc); see $LOG" 7
    fi
}

fetch_outbox() {
    local required=${1:-true}
    local remote_out="${PIPELINE_ROOT}/outbox/${RUN_ID}"
    log "fetching guest outbox: $remote_out"
    local attempt rc=1
    for attempt in 1 2 3; do
        rm -rf -- "$TMP_DIR/${RUN_ID}"
        if scp -r "${SCP_OPTS[@]}" -- "${REMOTE}:${remote_out}" "$TMP_DIR/" >>"$LOG" 2>&1; then
            rc=0; break
        fi
        rc=$?
        warn "outbox fetch failed (attempt $attempt/3); retrying in 3s"
        sleep 3
    done
    if [ "$rc" -ne 0 ]; then
        [ "$required" = "true" ] && die4 "failed to fetch guest outbox after 3 attempts" 8
        return 1
    fi
    OUTBOX="$TMP_DIR/${RUN_ID}"
    [ -d "$OUTBOX" ] || die4 "guest outbox directory missing after fetch" 8
}

archive_has() {
    local archive=$1 member=$2
    case "$archive" in
        # Do NOT use grep -q here: with pipefail, grep exiting early sends
        # SIGPIPE to 7z/awk and turns a real match into a false failure.
        *.7z|*.zip) 7z l "$archive" 2>/dev/null | awk '{print $NF}' | grep -Fx -- "$member" >/dev/null ;;
        *) return 1 ;;
    esac
}

extract_member() {
    local archive=$1 member=$2 dest=$3
    mkdir -p -- "$dest"
    case "$archive" in
        *.7z) 7z e -y -o"$dest" "$archive" "$member" >/dev/null 2>&1 ;;
        *.zip) unzip -o -q "$archive" "$member" -d "$dest" >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}

verify_artifacts() {
    local outbox=$1
    VERIFY_LOG="$TMP_DIR/verification.log"
    : > "$VERIFY_LOG"
    ( cd "$outbox" && sha256sum -c SHA256SUMS ) >>"$VERIFY_LOG" 2>&1 || die4 "SHA256SUMS check failed" 8
    python3 - "$outbox" "$TMP_DIR/verify.json" <<'PY'
import json, os, sys
out, dest = sys.argv[1:]
manifest = json.load(open(os.path.join(out, 'manifest.json'), encoding='utf-8-sig'))
result = json.load(open(os.path.join(out, 'result.json'), encoding='utf-8-sig'))
open(dest, 'w', encoding='utf-8').write(json.dumps({'manifest': manifest, 'result': result}, indent=2))
PY
    local games=()
    [ "$TARGET" = "rex" ] && games=(REX)
    [ "$TARGET" = "m2ex" ] && games=(M2EX)
    [ "$TARGET" = "all" ] && games=(REX M2EX)
    local game archive exe appid data_dir short
    for game in "${games[@]}"; do
        archive="$outbox/$(artifact_name "$game")"
        [ -f "$archive" ] || die4 "expected artifact missing: $archive" 8
        case "$archive" in
            *.7z) 7z t "$archive" >>"$VERIFY_LOG" 2>&1 || die4 "7z integrity failed: $archive" 8 ;;
            *.zip) unzip -t "$archive" >>"$VERIFY_LOG" 2>&1 || die4 "zip integrity failed: $archive" 8 ;;
        esac
        exe="$outbox/.verify-${game}"
        rm -rf -- "$exe"; mkdir -p -- "$exe"
        extract_member "$archive" "${game}.exe" "$exe" || die4 "cannot extract ${game}.exe" 8
        [ -f "$exe/${game}.exe" ] || die4 "archive does not contain ${game}.exe" 8
        # The compiled binaries embed the 8-character git short hash, while
        # source.state.commit_short is the 12-character form.  Accept the
        # 8-character stamp and fall back to the longer form for robustness.
        short="${SRC_COMMIT_SHORT:0:8}"
        if ! grep -aq -- "$short" "$exe/${game}.exe"; then
            grep -aq -- "$SRC_COMMIT_SHORT" "$exe/${game}.exe" ||
                die4 "${game}.exe does not contain commit ${short} (or ${SRC_COMMIT_SHORT})" 8
        fi
        case "$game" in
            REX) appid=$REX_APPID; data_dir=$REX_DATA_DIR ;;
            M2EX) appid=$M2EX_APPID; data_dir=$M2EX_DATA_DIR ;;
        esac
        extract_member "$archive" 'steam_appid.txt' "$exe" || die4 "archive does not contain steam_appid.txt" 8
        got_appid=$(tr -d '[:space:]' < "$exe/steam_appid.txt")
        [ "$got_appid" = "$appid" ] || die4 "${game} steam_appid is ${got_appid}, expected ${appid}" 8

        # The archive root is the game data tree (data_rtw/data_m2tw copied
        # verbatim), not only its data/ subdirectory. Verify every source data
        # file is present. Prefer the retained import tree; if the import did
        # not keep one (e.g. directory imports), derive the exact file list from
        # the import repo commit. This stays valid even after the original
        # source folder/archive is deleted.
        local expected_paths="$TMP_DIR/${game}-expected-data.txt"
        local source_data="$SRC_TREE_DIR/$data_dir"
        if [ -n "$SRC_TREE_DIR" ] && [ -d "$source_data" ]; then
            python3 - "$source_data" "$expected_paths" <<'PY'
import os, sys
source_dir, out = sys.argv[1], sys.argv[2]
with open(out, 'w', encoding='utf-8') as f:
    for root, _dirs, files in os.walk(source_dir):
        for name in files:
            rel = os.path.relpath(os.path.join(root, name), source_dir).replace(os.sep, '/')
            f.write(rel + '\n')
PY
        elif [ -n "$SRC_IMPORT_REPO" ] && [ -d "$SRC_IMPORT_REPO" ]; then
            command -v git >/dev/null 2>&1 || die4 "git is required for source-data verification" 3
            git -C "$SRC_IMPORT_REPO" cat-file -e "${SRC_COMMIT}^{commit}" 2>/dev/null ||
                die4 "source import commit missing from ${SRC_IMPORT_REPO}: ${SRC_COMMIT}" 8
            git -C "$SRC_IMPORT_REPO" ls-tree -r -z --name-only "$SRC_COMMIT" -- "$data_dir" > "$TMP_DIR/${game}-tree-paths0" ||
                die4 "cannot list ${data_dir} from source import commit" 8
            python3 - "$TMP_DIR/${game}-tree-paths0" "$data_dir" "$expected_paths" <<'PY'
import sys
paths0, data_dir, out = sys.argv[1], sys.argv[2], sys.argv[3]
prefix = data_dir + '/'
with open(paths0, 'rb') as f:
    raw = f.read()
with open(out, 'w', encoding='utf-8') as f:
    for item in raw.split(b'\0'):
        if not item:
            continue
        path = item.decode('utf-8', 'replace')
        if path.startswith(prefix):
            path = path[len(prefix):]
        f.write(path + '\n')
PY
        else
            die4 "no retained source tree and no usable import repo for ${game} data verification" 8
        fi
        [ -s "$expected_paths" ] || die4 "source data file list is empty for ${game}" 8
        7z l -slt "$archive" > "$TMP_DIR/${game}-archive-slt.txt" 2>/dev/null || die4 "cannot list archive: $archive" 8
        if ! python3 - "$expected_paths" "$TMP_DIR/${game}-archive-slt.txt" "$VERIFY_LOG" "$game" <<'PY'
import sys
expected_path, slt_path, verify_log, game = sys.argv[1:]
expected = {line.rstrip('\r\n') for line in open(expected_path, encoding='utf-8', errors='replace') if line.rstrip('\r\n')}
archive = set()
for line in open(slt_path, encoding='utf-8', errors='replace'):
    if line.startswith('Path = '):
        # 7z prints native separators: archives built by the Windows native zip
        # packager (Fast/Bench) carry 'data\\x' while the upstream 7z path uses
        # 'data/x'. Compare in the archive's canonical '/'-separated form.
        archive.add(line[7:].rstrip('\r\n').replace('\\', '/'))
missing = sorted(expected - archive)
if missing:
    print(f'MISSING {len(missing)} of {len(expected)} {game} data files; first: {missing[:5]}')
    sys.exit(1)
with open(verify_log, 'a', encoding='utf-8') as f:
    f.write(f'{game}: all {len(expected)} source data files present in archive\n')
PY
        then
            die4 "${game} archive is missing source data files (see $VERIFY_LOG)" 8
        fi
        if [ "$CONFIG" = "Retail" ]; then
            archive_has "$archive" "${game}.xdb" || die4 "${game} Retail package is missing ${game}.xdb" 8
        fi
        printf '%s: source data files verified, appid %s, commit %s\n' "$game" "$got_appid" "$short" >>"$VERIFY_LOG"
        rm -rf -- "$exe"
    done
    log "artifact verification passed"
}

publish_run() {
    local outbox=$1
    local run_dir="${ARTIFACTS_ROOT}/runs/${RUN_ID}"
    [ ! -e "$run_dir" ] || die4 "published run already exists: $run_dir" 9
    local stage="${ARTIFACTS_ROOT}/.stage4-${RUN_ID}.$$"
    rm -rf -- "$stage"; mkdir -p -- "$stage"
    cp -a "$outbox/." "$stage/"
    cp -f "$TMP_DIR/request.json" "$stage/request.json"
    cp -f "$TMP_DIR/verify.json" "$stage/guest-manifest.json" 2>/dev/null || true
    cp -f "$VERIFY_LOG" "$stage/verification.log"
    python3 - "$stage/manifest.json" "$TMP_DIR/request.json" "$SOURCE_STATE" "$TMP_DIR/verify.json" "$RUN_ID" "$CONFIG" "$TARGET" "$FORMAT" "$BRANCH" <<'PY'
import json, os, sys, datetime
dest, request_path, source_path, verify_path, run_id, config, target, fmt, branch = sys.argv[1:]
request = json.load(open(request_path, encoding='utf-8'))
source = json.load(open(source_path, encoding='utf-8'))
verify = json.load(open(verify_path, encoding='utf-8'))
guest = verify.get('manifest', {})
manifest = {
  'schema': 2,
  'stage': 4,
  'run_id': run_id,
  'published_utc': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
  'source': source.get('source', {}),
  'bundles': source.get('bundles', {}),
  'request': request,
  'build': guest.get('build', {}),
  'artifacts': guest.get('artifacts', []),
  'guest': guest.get('guest', {}),
  'verification': {'status': 'pass', 'format': fmt, 'config': config, 'target': target},
  'status': 'success',
}
# Record the branch explicitly: this is what per-branch retention keys on.
manifest.setdefault('source', {})['branch'] = branch
json.dump(manifest, open(dest, 'w', encoding='utf-8'), indent=2, sort_keys=True)
PY
    ( cd "$stage" && rm -f SHA256SUMS.host && find . -maxdepth 1 -type f ! -name 'SHA256SUMS*' -printf '%f\0' | sort -z | xargs -0 -r sha256sum > SHA256SUMS.host )
    mv -T -- "$stage" "$run_dir" || die4 "cannot publish run directory" 9

    ln -sfn "runs/${RUN_ID}" "${ARTIFACTS_ROOT}/latest.tmp"
    mv -Tf -- "${ARTIFACTS_ROOT}/latest.tmp" "${ARTIFACTS_ROOT}/latest" || die4 "cannot update latest" 9

    python3 - "$run_dir" "$ARTIFACTS_ROOT" "$RUN_ID" "$SOURCE_STATE" "$CONFIG" "$TARGET" "$FORMAT" "$KEEP_RUNS" "$BRANCH" <<'PY'
import json, os, sys
run_dir, root, run_id, source_path, config, target, fmt, keep, branch = sys.argv[1:]
keep = int(keep)
manifest = json.load(open(os.path.join(run_dir, 'manifest.json'), encoding='utf-8'))
source = json.load(open(source_path, encoding='utf-8'))
packages = []
for a in manifest.get('artifacts', []):
    packages.append({'name': a.get('name'), 'sha256': a.get('sha256'), 'size': a.get('size')})
state = {
  'schema': 1, 'stage': 4,
  'updated_utc': manifest.get('published_utc'),
  'latest': {
     'run_id': run_id, 'run_dir': run_dir, 'source_fingerprint': source.get('source', {}).get('fingerprint'),
     'source_commit': source.get('source', {}).get('commit'), 'branch': branch,
     'config': config, 'target': target,
     'format': fmt, 'packages': packages,
  },
}
tmp = os.path.join(root, '.state.json.tmp')
json.dump(state, open(tmp, 'w', encoding='utf-8'), indent=2, sort_keys=True)
os.replace(tmp, os.path.join(root, 'state.json'))

# index.tsv -- append the branch column, migrating an older (7-column) index
header = ['run_id','published_utc','config','target','format','source_commit','status','branch']
index = os.path.join(root, 'index.tsv')
rows = []
if os.path.exists(index):
    with open(index, encoding='utf-8') as f:
        lines = [line.rstrip('\n') for line in f]
    if lines:
        old_header = lines[0].split('\t')
        for line in lines[1:]:
            if not line.strip():
                continue
            values = line.split('\t')
            record = dict(zip(old_header, values))
            if len(values) > len(old_header):
                record['branch'] = values[-1]
            record.setdefault('branch', '')
            # backfill the branch of legacy rows whose run is still on disk
            if not record['branch'] and record.get('run_id'):
                run_manifest = os.path.join(root, 'runs', record['run_id'], 'manifest.json')
                if os.path.isfile(run_manifest):
                    try:
                        old = json.load(open(run_manifest, encoding='utf-8'))
                        record['branch'] = (old.get('source') or {}).get('branch', '')
                    except Exception:
                        pass
            rows.append([record.get(name, '') for name in header])
rows.append([run_id, manifest.get('published_utc',''), config, target, fmt,
             source.get('source', {}).get('commit',''), 'success', branch])
tmp = index + '.tmp'
with open(tmp, 'w', encoding='utf-8') as f:
    f.write('\t'.join(header) + '\n')
    for row in rows:
        f.write('\t'.join(str(value) for value in row) + '\n')
os.replace(tmp, index)
PY

    # Retention: newest KEEP runs overall + the newest KEEP_PER_BRANCH runs of
    # every branch (plus keep.txt pins); refreshes the branches/<branch> links.
    if python3 "${REX_LIB_DIR}/runs.py" prune --root "$ARTIFACTS_ROOT" \
        --keep "$KEEP_RUNS" --keep-per-branch "$KEEP_RUNS_PER_BRANCH" \
        --json >"$TMP_DIR/retention.json" 2>>"$LOG"; then
        log "retention: $(python3 - "$TMP_DIR/retention.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
print("kept %d run(s) [%d branch(es), %d per branch], removed %d" % (
    len(d.get('kept', [])), len(d.get('branches', {})),
    d.get('keep_per_branch', 1), len(d.get('removed', []))))
PY
)"
    else
        warn "retention prune failed; run ${REX_LIB_DIR}/runs.py manually"
    fi

    printf '%s\n' "$SRC_FINGERPRINT" > "${REX_STATE_DIR}/last_source_fingerprint"
    log "published ${run_dir}"
}

# --- main -------------------------------------------------------------------
log "run ${RUN_ID}: source=${SOURCE:-<saved state>} ref=${REF:-<from state>} branch=${BRANCH_ARG:-auto} config=${CONFIG} target=${TARGET} format=${FORMAT}"
if [ "$DRY_RUN" -eq 1 ]; then
    if [ -n "$SOURCE" ] && [ "$REUSE_SOURCE" -eq 0 ]; then
        resolve_branch
        log "dry-run with source $SOURCE (import not executed, branch ${BRANCH})"
        log "would import, choose bundle, build ${CONFIG}/${TARGET}, package ${FORMAT} ($(package_mode_for_format "$FORMAT")), verify, publish under ${ARTIFACTS_ROOT}/runs/${RUN_ID}"
        exit 0
    fi
    load_source_state
    resolve_branch
    log "dry-run using saved source state: commit=${SRC_COMMIT} fingerprint=${SRC_FINGERPRINT} branch=${BRANCH}"
    log "would start VM, choose bundle, build ${CONFIG}/${TARGET}, package ${FORMAT} ($(package_mode_for_format "$FORMAT")), verify, publish under ${ARTIFACTS_ROOT}/runs/${RUN_ID}"
    exit 0
fi

exec 9>"$LOCK"
if ! flock -n 9; then
    die4 "another rex-build.sh run holds the lock: $LOCK" 75
fi

require_cmds flock ssh scp python3 sha256sum 7z VBoxManage
# Zip integrity/extraction uses unzip; Fast/Bench always take this path.
if [ "$FORMAT" = "zip" ]; then
    require_cmds unzip
fi
mkdir -p -- "$ARTIFACTS_ROOT/runs"
SSH_TIMEOUT_STEP=60

if [ "$REUSE_SOURCE" -eq 0 ] && [ -n "$SOURCE" ]; then
    import_source
else
    load_source_state
fi
resolve_branch
log "branch: ${BRANCH}"

# Host doctor is read-only; guest checks happen after the VM is ready.
if ! "${SCRIPT_DIR}/rex-doctor.sh" 9>&- >>"$LOG" 2>&1; then
    die4 "host doctor/preflight failed; see $LOG" 3
fi

if [ "$FORCE" -eq 0 ]; then
    if up_run=$(check_up_to_date); then
        log "up-to-date: run ${up_run} already has this fingerprint/config/target/format"
        exit 0
    fi
fi

ensure_vm
STOP_ACTIVE=1
if ! "${SCRIPT_DIR}/rex-doctor.sh" --vm 9>&- >>"$LOG" 2>&1; then
    die4 "guest doctor/preflight failed; see $LOG" 3
fi

prune_guest_outbox "run-start"
GHEAD=$(guest_head || true)
GSTATUS=$(guest_status || true)
log "guest before apply: HEAD=${GHEAD:-missing} status=${GSTATUS:-clean}"

if [ "$REUSE_SOURCE" -eq 0 ] && [ -n "$SOURCE" ] && [ "$GHEAD" != "$SRC_COMMIT" ]; then
    if [ -z "$DELTA_PATH" ] || [ "$DELTA_BASE" != "$GHEAD" ]; then
        log "guest HEAD differs and no matching delta is present; re-importing with delta base ${GHEAD:-none}"
        if [ -n "$GHEAD" ]; then
            if ! import_source_try "$GHEAD"; then
                warn "delta import failed; retrying without a base (seed only)"
                import_source_try || die4 "source import failed; see $LOG" 4
            fi
        else
            import_source_try || die4 "source import failed; see $LOG" 4
        fi
        GHEAD=$(guest_head || true); GSTATUS=$(guest_status || true)
    fi
fi
choose_bundle "$GHEAD" "$GSTATUS"
make_request
ensure_remote_dirs
upload_scripts
transfer_bundle

if [ "$PREPARE_ONLY" -eq 1 ]; then
    log "prepare-only: bundle/request transferred; no apply or build"
    exit 0
fi

apply_bundle
verify_guest_checkout "$SRC_COMMIT"
run_build
fetch_outbox true
verify_artifacts "$OUTBOX"
publish_run "$OUTBOX"
prune_guest_outbox "post-publish"

log "success: ${RUN_ID}"
exit 0
