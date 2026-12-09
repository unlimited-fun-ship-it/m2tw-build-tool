#!/usr/bin/env bash
# rex-status.sh - read-only Stage 4 status for the REX/M2EX pipeline.
#
# Shows the VM/SSH state, saved source, latest published run, artifact
# verification state, running build lock, and free disk. It never starts the
# VM and never modifies anything.
#
# Exit codes: 0 status printed, 2 usage, 3 environment.

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"
load_config "${SCRIPT_DIR}/config.env"

REX_LOG_TAG=rex-status
JSON_OUT=0
QUIET_OUT=0
# Portable default for kits/checkouts whose config.env does not set it; the
# build host's config.env still supplies its own ARTIFACTS_ROOT and wins.
ARTIFACTS_ROOT=${ARTIFACTS_ROOT:-$HOME/.local/share/m2tw-builds}

usage() {
    cat <<EOF
Usage: $(basename -- "$0") [--json] [--quiet]
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --json) JSON_OUT=1; shift ;;
        --quiet) QUIET_OUT=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1" 2 ;;
    esac
done

vm_state() {
    VBoxManage showvminfo "$VM_NAME" --machinereadable 2>/dev/null |
        sed -n 's/^VMState="\(.*\)"$/\1/p' || true
}

ssh_ok() {
    timeout 8 ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
        -o "UserKnownHostsFile=${SSH_KNOWN_HOSTS}" -i "${SSH_KEY_PATH}" -p "${SSH_PORT}" \
        -- "${VM_USER}@${SSH_HOST}" 'cmd /c echo REX_STATUS_SSH_OK' 2>/dev/null |
        tr -d '\r' | grep -q REX_STATUS_SSH_OK
}

source_info() {
    if [ -f "${REX_STATE_DIR}/source-latest.json" ]; then
        python3 - "${REX_STATE_DIR}/source-latest.json" <<'PY'
import json, sys
try:
    d=json.load(open(sys.argv[1], encoding='utf-8'))
    s=d.get('source',{}) or {}; b=d.get('bundles',{}) or {}
    seed=b.get('seed') or {}; delta=b.get('delta') or {}
    print('\t'.join([
      str(s.get('commit_short','')), str(s.get('fingerprint','')), str(s.get('file_count','')),
      str(s.get('archive_sha256','')), str(b.get('mode','')),
      str(seed.get('path','')), str(delta.get('path','')),
    ]))
except Exception:
    print('\t'.join(['']*7))
PY
    else
        printf '\t\t\t\t\t\t\n'
    fi
}

latest_info() {
    if [ -f "$ARTIFACTS_ROOT/state.json" ]; then
        python3 - "$ARTIFACTS_ROOT/state.json" <<'PY'
import json, os, sys
try:
    d=json.load(open(sys.argv[1], encoding='utf-8'))['latest']
    pkgs=d.get('packages',[])
    branch=d.get('branch','')
    if not branch:
        run_id=d.get('run_id','')
        run_manifest=os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), 'runs', run_id, 'manifest.json')
        if os.path.isfile(run_manifest):
            try:
                branch=(json.load(open(run_manifest, encoding='utf-8')).get('source') or {}).get('branch','')
            except Exception:
                branch=''
    out=[d.get('run_id',''),d.get('source_commit',''),d.get('source_fingerprint',''),
         d.get('config',''),d.get('target',''),d.get('format',''),branch or '']
    for p in pkgs:
        out += [p.get('name',''), str(p.get('size','')), p.get('sha256','')]
    print('\t'.join(out))
except Exception:
    print('\t'.join(['']*7))
PY
    else
        printf '\t\t\t\t\t\n'
    fi
}

VM_STATE=$(vm_state)
SSH_STATE=no
[ "$VM_STATE" = "running" ] && { if ssh_ok; then SSH_STATE=ok; else SSH_STATE=no; fi; }
SRC=$(source_info)
LATEST=$(latest_info)
BRANCHES_JSON=$(python3 "${REX_LIB_DIR}/runs.py" list --root "$ARTIFACTS_ROOT" --json 2>/dev/null || printf '{"branches":{}}')
BRANCHES_TEXT=$(printf '%s' "$BRANCHES_JSON" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print("  ".join("%s=%s" % (b, r) for b, r in sorted(d.get("branches", {}).items())))
except Exception:
    print("")
')
LOCK_STATE=free
[ -f "${REX_STATE_DIR}/rex-build.lock" ] && { if flock -n "${REX_STATE_DIR}/rex-build.lock" true 2>/dev/null; then LOCK_STATE=free; else LOCK_STATE=busy; fi; }
FREE_GIB=$(df -BG --output=avail "$ARTIFACTS_ROOT" 2>/dev/null | tail -1 | tr -dc '0-9' || echo 0)
LATEST_LINK=$(readlink -f "$ARTIFACTS_ROOT/latest" 2>/dev/null || true)

if [ "$JSON_OUT" -eq 1 ]; then
    python3 - "$VM_STATE" "$SSH_STATE" "$LOCK_STATE" "$SRC" "$LATEST" "$LATEST_LINK" "$FREE_GIB" "$ARTIFACTS_ROOT" "$VM_NAME" "$BRANCHES_JSON" <<'PY'
import json, sys
vm, ssh, lock, src, latest, link, free, root, name, branches_json = sys.argv[1:]
s = src.split('\t'); l = latest.split('\t')
out = {
  'vm': {'name': name, 'state': vm, 'ssh': ssh},
  'lock': lock,
  'source': {'commit_short': s[0], 'fingerprint': s[1], 'files': s[2], 'archive_sha256': s[3],
             'bundle_mode': s[4], 'seed': s[5], 'delta': s[6]},
  'latest': {'run_id': l[0], 'source_commit': l[1], 'source_fingerprint': l[2],
             'config': l[3] if len(l)>3 else '', 'target': l[4] if len(l)>4 else '',
             'format': l[5] if len(l)>5 else '', 'branch': l[6] if len(l)>6 else '',
             'packages': []},
  'branches': (json.loads(branches_json or '{}').get('branches', {})),
  'latest_run_dir': link,
  'artifacts_root': root,
  'free_gib': int(free or 0),
}
if len(l) > 7:
    for i in range(7, len(l)-2, 3):
        out['latest']['packages'].append({'name': l[i], 'size': int(l[i+1] or 0), 'sha256': l[i+2]})
json.dump(out, sys.stdout, indent=2)
print()
PY
    exit 0
fi

[ "$QUIET_OUT" -eq 1 ] && { echo "vm=$VM_STATE ssh=$SSH_STATE lock=$LOCK_STATE latest=${LATEST%%$'\t'*}"; exit 0; }
echo "VM:       ${VM_NAME}  state=${VM_STATE}  ssh=${SSH_STATE}"
echo "Lock:     ${LOCK_STATE}"
echo "Source:   commit=${SRC%%$'\t'*}  fingerprint=$(printf '%s' "$SRC" | cut -f2)  files=$(printf '%s' "$SRC" | cut -f3)"
echo "Bundles:  mode=$(printf '%s' "$SRC" | cut -f5)"
printf '%s\n' "          seed=$(printf '%s' "$SRC" | cut -f6)"
printf '%s\n' "          delta=$(printf '%s' "$SRC" | cut -f7)"
echo "Latest:   run=$(printf '%s' "$LATEST" | cut -f1)  config=$(printf '%s' "$LATEST" | cut -f4)  target=$(printf '%s' "$LATEST" | cut -f5)  format=$(printf '%s' "$LATEST" | cut -f6)"
echo "          source=$(printf '%s' "$LATEST" | cut -f2)  branch=$(printf '%s' "$LATEST" | cut -f7)"
[ -n "$LATEST_LINK" ] && echo "          dir=$LATEST_LINK"
[ -n "$BRANCHES_TEXT" ] && echo "Branches: ${BRANCHES_TEXT}"
[ -d "$ARTIFACTS_ROOT/branches" ] && echo "Branch view: $ARTIFACTS_ROOT/branches/<branch> -> runs/<run-id>"
echo "Artifacts root: $ARTIFACTS_ROOT  free=${FREE_GIB} GiB"
exit 0
