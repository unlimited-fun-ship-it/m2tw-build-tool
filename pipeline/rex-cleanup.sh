#!/usr/bin/env bash
# rex-cleanup.sh - prune old Stage 4 published runs and/or old guest outboxes.
#
# Default policy: keep the newest ${RETENTION_RUNS} (default 1) published host
# runs overall, the newest ${RETENTION_PER_BRANCH} (default 1) published runs of
# every branch, and any run ids listed in keep.txt.  The branches/<branch> links
# are refreshed so the saved build of every branch stays easy to find.
#
# With --guest, the Windows outbox is pruned by branch: it keeps the newest
# outbox of every branch listed in GUEST_RETENTION_BRANCHES (default: only the
# main 2022 branch; '*' keeps all branches).  Every other outbox directory is
# removed.  Published Linux-host builds are unaffected by guest pruning.
#
# This command never starts the VM.  --guest requires the VM to be running.
#
# Exit codes: 0 success, 2 usage, 3 environment, 5 VM/SSH required for --guest.

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"
load_config "${SCRIPT_DIR}/config.env"

REX_LOG_TAG=rex-cleanup
# Portable default for kits/checkouts whose config.env does not set it; the
# build host's config.env still supplies its own ARTIFACTS_ROOT and wins.
ARTIFACTS_ROOT=${ARTIFACTS_ROOT:-$HOME/.local/share/m2tw-builds}
KEEP=${RETENTION_RUNS:-1}
KEEP_PER_BRANCH=${RETENTION_PER_BRANCH:-1}
GUEST_BRANCHES=${GUEST_RETENTION_BRANCHES:-2022}
DRY_RUN=0
DO_GUEST=0
JSON_OUT=0
PIPE_WIN=$(printf '%s' "$PIPELINE_ROOT" | tr / '\\')
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new
    -o "UserKnownHostsFile=${SSH_KNOWN_HOSTS}" -i "${SSH_KEY_PATH}" -p "${SSH_PORT}")
SCP_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new
    -o "UserKnownHostsFile=${SSH_KNOWN_HOSTS}" -i "${SSH_KEY_PATH}" -P "${SSH_PORT}")
REMOTE="${VM_USER}@${SSH_HOST}"

usage() {
    cat <<EOF
Usage: $(basename -- "$0") [--dry-run] [--keep N] [--keep-per-branch N]
       [--guest|--all] [--json]

Default: prune host Stage 4 runs, keeping the newest ${KEEP} overall plus the
newest ${KEEP_PER_BRANCH} run(s) of every branch, plus keep.txt.
branches/<branch> links are refreshed to point at each branch's saved run.
--guest: also prune the Windows guest outbox (VM must be running).
--all:   host + guest.
--dry-run: print what would be removed; change nothing.
--keep N: keep N newest host runs overall (default ${KEEP}).
--keep-per-branch N: keep the newest N host runs of every branch (default
          ${KEEP_PER_BRANCH}) on top of --keep; pinned runs in keep.txt are kept.
--guest-branches <list>: branches whose outbox may stay on the guest (default:
          ${GUEST_BRANCHES}; '*' = all branches, comma-separated list = those).
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --keep) KEEP=${2:?--keep needs a number}; shift 2 ;;
        --keep-per-branch) KEEP_PER_BRANCH=${2:?--keep-per-branch needs a number}; shift 2 ;;
        --guest-branches) GUEST_BRANCHES=${2?--guest-branches needs a value}; shift 2 ;;
        --guest) DO_GUEST=1; shift ;;
        --all) DO_GUEST=1; shift ;;
        --json) JSON_OUT=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1" 2 ;;
    esac
done
[[ "$KEEP" =~ ^[0-9]+$ ]] && [ "$KEEP" -ge 1 ] || die "--keep must be >= 1" 2
[[ "$KEEP_PER_BRANCH" =~ ^[0-9]+$ ]] && [ "$KEEP_PER_BRANCH" -ge 1 ] \
    || die "--keep-per-branch must be >= 1" 2
if ! python3 "${REX_LIB_DIR}/runs.py" guest-keep --root "$ARTIFACTS_ROOT" \
    --branches "$GUEST_BRANCHES" --check-spec >/dev/null 2>&1; then
    die "invalid --guest-branches list: ${GUEST_BRANCHES} (use branch names, comma-separated, or '*')" 2
fi

vm_state() {
    VBoxManage showvminfo "$VM_NAME" --machinereadable 2>/dev/null |
        sed -n 's/^VMState="\(.*\)"$/\1/p' || true
}

HOST_RESULT='{"kept":[],"removed":[]}'
HOST_REMOVE=''
HOST_KEEP=''
if [ -d "$ARTIFACTS_ROOT/runs" ]; then
    prune_args=(prune --root "$ARTIFACTS_ROOT" --keep "$KEEP" --keep-per-branch "$KEEP_PER_BRANCH" --json)
    [ "$DRY_RUN" -eq 1 ] && prune_args+=(--dry-run)
    HOST_RESULT=$(python3 "${REX_LIB_DIR}/runs.py" "${prune_args[@]}") \
        || die "host retention failed" 9
    HOST_KEEP=$(printf '%s' "$HOST_RESULT" | python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)["kept"]))')
    HOST_REMOVE=$(printf '%s' "$HOST_RESULT" | python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)["removed"]))')
fi

GUEST_RESULT='{}'
if [ "$DO_GUEST" -eq 1 ]; then
    state=$(vm_state)
    [ "$state" = "running" ] || die "VM ${VM_NAME} is ${state:-unknown}; --guest requires it running" 5
    if ! timeout 15 ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
        -o "UserKnownHostsFile=${SSH_KNOWN_HOSTS}" -i "${SSH_KEY_PATH}" -p "${SSH_PORT}" \
        -- "${VM_USER}@${SSH_HOST}" 'cmd /c echo REX_CLEANUP_SSH_OK' 2>/dev/null | tr -d '\r' | grep -q REX_CLEANUP_SSH_OK; then
        die "guest SSH is not ready" 5
    fi
    if ! GUEST_KEEP_JSON=$(python3 "${REX_LIB_DIR}/runs.py" guest-keep --root "$ARTIFACTS_ROOT" \
        --branches "$GUEST_BRANCHES" --json); then
        die "cannot compute guest outbox retention" 9
    fi
    GUEST_CSV=$(printf '%s' "$GUEST_KEEP_JSON" | python3 -c 'import json,sys; print(",".join(json.load(sys.stdin)["keep"]))')
    GUEST_KEEP_NOTE=$(printf '%s' "$GUEST_KEEP_JSON" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(",".join("%s=%s" % (b, r) for b, r in d["branches"].items()) or "none")')
    # The guest helper is normally uploaded by rex-build.sh; make sure it is present.
    timeout 20 ssh "${SSH_OPTS[@]}" -- "$REMOTE" \
        'cmd /c if not exist "C:\ProgramData\m2tw-ci\bin" mkdir "C:\ProgramData\m2tw-ci\bin"' >/dev/null 2>&1 || true
    timeout 60 scp "${SCP_OPTS[@]}" -- "${SCRIPT_DIR}/guest/prune-outbox.ps1" \
        "${REMOTE}:C:/ProgramData/m2tw-ci/bin/" >/dev/null 2>&1 || warn "could not upload guest prune-outbox.ps1"
    GUEST_CMD="powershell -NoProfile -ExecutionPolicy Bypass -File C:\\ProgramData\\m2tw-ci\\bin\\prune-outbox.ps1 -PipelineRoot ${PIPE_WIN}"
    [ "$DRY_RUN" -eq 1 ] && GUEST_CMD="${GUEST_CMD} -DryRun"
    [ -n "$GUEST_CSV" ] && GUEST_CMD="${GUEST_CMD} -KeepNames ${GUEST_CSV}"
    GUEST_OUT=$(timeout 120 ssh "${SSH_OPTS[@]}" -- "$REMOTE" "$GUEST_CMD" 2>&1 | tr -d '\r') \
        || warn "could not prune guest outbox"
    GUEST_RESULT=$(GUEST_OUT="$GUEST_OUT" SPEC="$GUEST_BRANCHES" NOTE="$GUEST_KEEP_NOTE" DRY="$DRY_RUN" python3 - <<'PY'
import json, os
out = os.environ.get('GUEST_OUT', '')
kept, removed, would = [], [], []
for line in out.splitlines():
    line = line.strip()
    if line.startswith('PRUNE_KEPT='):
        kept = [x for x in line.split('=', 1)[1].split(',') if x]
    elif line.startswith('PRUNE_REMOVED='):
        removed = [x for x in line.split('=', 1)[1].split(',') if x]
    elif line.startswith('PRUNE_WOULD_REMOVE='):
        would = [x for x in line.split('=', 1)[1].split(',') if x]
print(json.dumps({
    'spec': os.environ.get('SPEC', ''),
    'branch_keeps': os.environ.get('NOTE', ''),
    'kept': kept,
    'removed': removed,
    'would_remove': would,
    'dry_run': os.environ.get('DRY') == '1',
}))
PY
)
    GUEST_REMOVED=$(printf '%s' "$GUEST_RESULT" | python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)["removed"]))')
    GUEST_WOULD_REMOVE=$(printf '%s' "$GUEST_RESULT" | python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)["would_remove"]))')
fi

if [ "$JSON_OUT" -eq 1 ]; then
    python3 - "$HOST_RESULT" "$GUEST_RESULT" "$KEEP" "$KEEP_PER_BRANCH" "$DRY_RUN" <<'PY'
import json, sys
h = json.loads(sys.argv[1] or '{"kept":[],"removed":[]}')
g = json.loads(sys.argv[2] or '{}')
out = {'keep': int(sys.argv[3]), 'keep_per_branch': int(sys.argv[4]),
       'dry_run': sys.argv[5] == '1', 'host': h, 'guest': g}
print(json.dumps(out, indent=2))
PY
else
    [ "$DRY_RUN" -eq 1 ] && echo 'DRY RUN — no files removed'
    echo "Host runs kept:       ${HOST_KEEP:-none}"
    echo "Host runs removed:    ${HOST_REMOVE:-none}"
    echo "Keep per branch:      ${KEEP_PER_BRANCH}"
    if [ -n "$HOST_RESULT" ]; then
        printf '%s' "$HOST_RESULT" | python3 -c '
import json, sys
d = json.load(sys.stdin)
for branch, run_id in sorted(d.get("branches", {}).items()):
    print("Branch build kept: %s -> %s" % (branch, run_id))
'
    fi
    if [ "$DO_GUEST" -eq 1 ]; then
        echo "Guest outbox policy:  branches='${GUEST_BRANCHES}'  newest per branch: ${GUEST_KEEP_NOTE:-none}"
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "Guest outbox would remove: ${GUEST_WOULD_REMOVE:-none}"
        else
            echo "Guest outbox removed: ${GUEST_REMOVED:-none}"
        fi
    fi
fi
exit 0
