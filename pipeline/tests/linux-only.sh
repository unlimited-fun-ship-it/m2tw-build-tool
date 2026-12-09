#!/usr/bin/env bash
# linux-only.sh - automated, isolated regression tests for the REX/M2EX pipeline.
#
# These tests are Linux-host only. They never start the VM and never touch the
# real pipeline state, logs, bundles, or artifacts: every mutating test uses a
# temporary sandbox. Run:
#
#   pipeline/tests/linux-only.sh
#
# Exit codes: 0 all tests passed, 1 one or more failed.

set -Eeuo pipefail

PIPELINE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." >/dev/null 2>&1 && pwd -P)
ROOT=$(cd -- "$PIPELINE/.." >/dev/null 2>&1 && pwd -P)
PYTHON=${PYTHON:-python3}
GUARD="$PIPELINE/lib/winpath_guard.py"
IMPORT="$PIPELINE/rex-import-source.sh"
BUILD="$PIPELINE/rex-build.sh"
STATUS="$PIPELINE/rex-status.sh"
CLEANUP="$PIPELINE/rex-cleanup.sh"
MENU="$PIPELINE/rex-menu.sh"
INSTALL="$PIPELINE/rex-install-build.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/rex-linux-tests.XXXXXX")
PASS=0
FAIL=0
declare -a FAILURES=()

cleanup() { rm -rf -- "$TMP"; }
trap cleanup EXIT

pass() { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); FAILURES+=("$1"); printf 'FAIL  %s\n' "$1"; }

expect_ok() {
    local name=$1; shift
    if "$@" >"$TMP/out.txt" 2>"$TMP/err.txt"; then pass "$name"; else fail "$name"; sed -n '1,5p' "$TMP/err.txt" >&2; fi
}

expect_fail() {
    local name=$1; shift
    if "$@" >"$TMP/out.txt" 2>"$TMP/err.txt"; then fail "$name (unexpected success)"; else pass "$name"; fi
}

make_fixture() {
    local src=$1
    mkdir -p "$src/data_rtw/data" "$src/data_m2tw/data" "$src/runtime"
    for f in romans.sln medieval2.sln romans.vcxproj medieval2.vcxproj .gitattributes; do
        printf 'fixture\n' > "$src/$f"
    done
    printf 'r\n' > "$src/data_rtw/data/readme.txt"
    printf 'm\n' > "$src/data_m2tw/data/readme.txt"
    printf 'runtime\n' > "$src/runtime/runtime.txt"
}

# extract_function NAME - print one top-level function body from rex-build.sh.
# Brace/heredoc aware: helpers with an embedded column-0 python dict close or
# heredoc terminator (e.g. make_request) are copied intact.
extract_function() {
    awk -v fn="$1" '
        $0 == fn "() {" { on = 1 }
        on {
            print
            if (!in_heredoc && $0 ~ /<<.PY.$/) { in_heredoc = 1; next }
            if (in_heredoc && $0 == "PY") { in_heredoc = 0; next }
            if (!in_heredoc && $0 == "}") { exit }
        }
    ' "$BUILD"
}

echo "=== 1. shell syntax ==="
while IFS= read -r script; do
    if bash -n "$script"; then pass "bash -n ${script##*/}"; else fail "bash -n ${script##*/}"; fi
done < <(find "$PIPELINE" -maxdepth 2 -type f -name '*.sh' | sort)
for py in "$PIPELINE"/lib/*.py; do
    if "$PYTHON" - "$py" <<'PY'
import sys
src = open(sys.argv[1], encoding='utf-8').read()
compile(src, sys.argv[1], 'exec')
PY
    then pass "syntax ${py##*/}"; else fail "syntax ${py##*/}"; fi
done

echo "=== 2. Windows path guard ==="
mkdir -p "$TMP/guard-ok/dir"
: > "$TMP/guard-ok/a.txt"
: > "$TMP/guard-ok/dir/b.txt"
if "$PYTHON" "$GUARD" --tree "$TMP/guard-ok" --json >"$TMP/guard-ok.json" 2>/dev/null; then
    if "$PYTHON" - "$TMP/guard-ok.json" <<'PY'
import json, sys
d=json.load(open(sys.argv[1], encoding='utf-8'))
sys.exit(0 if d.get('clean') else 1)
PY
    then pass 'guard accepts a clean tree'; else fail 'guard accepts a clean tree'; fi
else
    fail 'guard accepts a clean tree'
fi

mkdir -p "$TMP/guard-bad"
: > "$TMP/guard-bad/CON"
: > "$TMP/guard-bad/bad:name"
: > "$TMP/guard-bad/trailing."
: > "$TMP/guard-bad/A.txt"
: > "$TMP/guard-bad/a.txt"
set +e
"$PYTHON" "$GUARD" --tree "$TMP/guard-bad" --json >"$TMP/guard-bad.json" 2>/dev/null
rc=$?
set -e
if [ "$rc" -eq 1 ] && "$PYTHON" - "$TMP/guard-bad.json" <<'PY'
import json, sys
d=json.load(open(sys.argv[1], encoding='utf-8'))
sys.exit(0 if d.get('violations') else 1)
PY
then pass 'guard rejects Windows-invalid paths'; else fail 'guard rejects Windows-invalid paths'; fi

echo "=== 3. source validation (check-only) ==="
make_fixture "$TMP/src"
if REX_WORK_ROOT="$TMP/work" "$IMPORT" --check-only --json --quiet "$TMP/src" >"$TMP/check.json" 2>"$TMP/check.err"; then
    if "$PYTHON" - "$TMP/check.json" <<'PY'
import json, sys
d=json.load(open(sys.argv[1], encoding='utf-8'))
assert d.get('check_only') is True
assert d['source']['fingerprint']
assert d['source']['winpath_guard']['clean'] is True
assert d['source']['targets']['rex']['data_files'] == 1
assert d['source']['targets']['m2ex']['data_files'] == 1
PY
    then pass 'check-only accepts a valid fixture'; else fail 'check-only fixture metadata'; fi
else
    fail 'check-only accepts a valid fixture'; sed -n '1,8p' "$TMP/check.err" >&2
fi

echo "=== 4. synthetic import + bundle ==="
if REX_WORK_ROOT="$TMP/work" "$IMPORT" --json --quiet "$TMP/src" >"$TMP/import.json" 2>"$TMP/import.err"; then
    if "$PYTHON" - "$TMP/work/state/source-latest.json" <<'PY'
import json, os, sys
d=json.load(open(sys.argv[1], encoding='utf-8'))
s=d['source']; b=d['bundles']
assert len(s['commit']) == 40
assert s['fingerprint']
assert os.path.isfile(b['seed']['path'])
assert b['seed']['sha256']
PY
    then pass 'synthetic import creates a commit and seed bundle'; else fail 'synthetic import metadata'; fi
else
    fail 'synthetic import'; sed -n '1,8p' "$TMP/import.err" >&2
fi
first_commit=$("$PYTHON" -c 'import json,sys; print(json.load(open(sys.argv[1]))["source"]["commit"])' "$TMP/work/state/source-latest.json" 2>/dev/null || true)
if REX_WORK_ROOT="$TMP/work" "$IMPORT" --json --quiet "$TMP/src" >/dev/null 2>>"$TMP/import.err"; then
    second_commit=$("$PYTHON" -c 'import json,sys; print(json.load(open(sys.argv[1]))["source"]["commit"])' "$TMP/work/state/source-latest.json" 2>/dev/null || true)
    if [ -n "$first_commit" ] && [ "$first_commit" = "$second_commit" ]; then pass 're-import is idempotent'; else fail 're-import is idempotent'; fi
else
    fail 're-import is idempotent'
fi

echo "=== 4b. incoming ZIP gets commit suffix ==="
if command -v zip >/dev/null 2>&1; then
    mkdir -p "$TMP/zipwork/incoming"
    ( cd "$TMP/src" && zip -qr "$TMP/zipwork/incoming/m2tw-2022.zip" . )
    if REX_WORK_ROOT="$TMP/zipwork" "$IMPORT" --json --quiet "$TMP/zipwork/incoming/m2tw-2022.zip" >"$TMP/zipimport.json" 2>"$TMP/zipimport.err"; then
        renamed=$(find "$TMP/zipwork/incoming" -maxdepth 1 -type f -name 'm2tw-2022-*.zip' -printf '%f\n' | head -1)
        short=$("$PYTHON" -c 'import json,sys; print(json.load(open(sys.argv[1]))["source"]["commit_short"])' "$TMP/zipwork/state/source-latest.json" 2>/dev/null || true)
        if [ -n "$renamed" ] && [ -n "$short" ] && [[ "$renamed" == *"-${short}.zip" ]] && [ ! -e "$TMP/zipwork/incoming/m2tw-2022.zip" ]; then
            pass 'incoming ZIP renamed with commit suffix'
        else
            fail 'incoming ZIP renamed with commit suffix'
        fi
    else
        fail 'incoming ZIP renamed with commit suffix'
        sed -n '1,5p' "$TMP/zipimport.err" >&2
    fi
else
    fail 'incoming ZIP renamed with commit suffix (zip missing)'
fi

echo "=== 4c. clone import records clone tree ==="
git init -q "$TMP/clone"
cp -a "$TMP/src/." "$TMP/clone/"
git -C "$TMP/clone" add .
git -C "$TMP/clone" -c user.name='Test' -c user.email='test@example.invalid' commit -qm fixture
git -C "$TMP/clone" branch -M 2022
if REX_WORK_ROOT="$TMP/clonework" "$IMPORT" --json --quiet "$TMP/clone" >"$TMP/cloneimport.json" 2>"$TMP/cloneimport.err"; then
    if "$PYTHON" - "$TMP/clonework/state/source-latest.json" "$TMP/clone" <<'PY'
import json, os, sys
s=json.load(open(sys.argv[1], encoding='utf-8'))['source']
expected=os.path.realpath(sys.argv[2])
sys.exit(0 if s.get('kind')=='clone' and s.get('tree_dir')==expected else 1)
PY
    then pass 'clone import records tree_dir'; else fail 'clone import records tree_dir'; fi
else
    fail 'clone import records tree_dir'
    sed -n '1,5p' "$TMP/cloneimport.err" >&2
fi

echo "=== 4d. importer --branch records the branch label ==="
if REX_WORK_ROOT="$TMP/clonework-branch" "$IMPORT" --json --quiet --branch test/branch \
    "$TMP/clone" >"$TMP/cloneimport-branch.json" 2>"$TMP/cloneimport-branch.err"; then
    if "$PYTHON" - "$TMP/clonework-branch/state/source-latest.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1], encoding='utf-8'))['source']
sys.exit(0 if s.get('branch') == 'test/branch' else 1)
PY
    then pass 'importer --branch records label'; else fail 'importer --branch records label'; fi
else
    fail 'importer --branch records label'
    sed -n '1,5p' "$TMP/cloneimport-branch.err" >&2
fi
if REX_WORK_ROOT="$TMP/clonework-branch-bad" "$IMPORT" --json --quiet --branch 'bad name' \
    "$TMP/clone" >/dev/null 2>&1; then
    fail 'importer rejects invalid --branch'
else
    pass 'importer rejects invalid --branch'
fi

echo "=== 5. Stage 4 dry-run/status (no VM) ==="
mkdir -p "$TMP/work2/state" "$TMP/artifacts"
cp "$ROOT/state/source-latest.json" "$TMP/work2/state/source-latest.json"
if REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$TMP/artifacts" "$BUILD" --dry-run --reuse-source >"$TMP/dry.log" 2>&1; then
    grep -q 'would start VM' "$TMP/dry.log" && pass 'rex-build dry-run works offline' || fail 'rex-build dry-run output'
else
    fail 'rex-build dry-run works offline'; tail -10 "$TMP/dry.log" >&2 || true
fi
if REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$TMP/artifacts" "$BUILD" --dry-run --reuse-source \
    --branch dry/test >"$TMP/dry-branch.log" 2>&1; then
    grep -q 'branch=dry/test' "$TMP/dry-branch.log" && pass 'rex-build dry-run --branch works' || fail 'rex-build dry-run --branch output'
else
    fail 'rex-build dry-run --branch works'; tail -5 "$TMP/dry-branch.log" >&2 || true
fi
if REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$TMP/artifacts" "$BUILD" --dry-run --reuse-source \
    --branch 'bad name' >/dev/null 2>&1; then
    fail 'rex-build rejects invalid --branch'
else
    pass 'rex-build rejects invalid --branch'
fi
if REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$TMP/artifacts" "$BUILD" --dry-run --source "$TMP/clone" \
    --ref test/ref --branch dry/ref >"$TMP/dry-ref.log" 2>&1; then
    grep -q 'ref=test/ref' "$TMP/dry-ref.log" && pass 'rex-build dry-run accepts --ref' || fail 'rex-build dry-run --ref output'
else
    fail 'rex-build dry-run accepts --ref'; tail -5 "$TMP/dry-ref.log" >&2 || true
fi
if ! REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$TMP/artifacts" "$BUILD" --dry-run --ref test/ref >/dev/null 2>&1; then
    pass 'rex-build rejects --ref without --source'
else
    fail 'rex-build rejects --ref without --source'
fi
mkdir -p "$TMP/not-a-clone"
printf 'src\n' > "$TMP/not-a-clone/romans.sln"
if ! REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$TMP/artifacts" "$BUILD" --dry-run --source "$TMP/not-a-clone" \
    --ref test/ref >/dev/null 2>&1; then
    pass 'rex-build rejects --ref for a non-clone source'
else
    fail 'rex-build rejects --ref for a non-clone source'
fi
if grep -qF -- '--ref "$REF"' "$BUILD" \
   && grep -qF -- '-Ref ${SRC_REF}' "$BUILD" \
   && grep -qF -- '--ref <name>' "$BUILD"; then
    pass 'rex-build forwards --ref to import and the guest apply'
else
    fail 'rex-build forwards --ref to import and the guest apply'
fi
if REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$TMP/artifacts" "$STATUS" --json >"$TMP/status.json" 2>"$TMP/status.err"; then
    if "$PYTHON" - "$TMP/status.json" <<'PY'
import json, sys
d=json.load(open(sys.argv[1], encoding='utf-8'))
assert d['vm']['name'] == 'windows11'
assert d['source']['commit_short']
assert 'branches' in d
PY
    then pass 'rex-status JSON is valid'; else fail 'rex-status JSON schema'; fi
else
    fail 'rex-status JSON'; sed -n '1,8p' "$TMP/status.err" >&2
fi

echo "=== 5b. build config matrix (five configs, clang rejected) ==="
CFG_ENV=(env REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$TMP/artifacts")
for cfg in Fast Debug Release Bench Retail; do
    if "${CFG_ENV[@]}" "$BUILD" --dry-run --reuse-source --config "$cfg" >"$TMP/config-${cfg}.log" 2>&1 \
       && grep -q "config=${cfg} " "$TMP/config-${cfg}.log"; then
        pass "rex-build accepts --config ${cfg}"
    else
        fail "rex-build accepts --config ${cfg}"
    fi
done
if "${CFG_ENV[@]}" "$BUILD" --help >"$TMP/build-help.txt" 2>&1 \
   && grep -q 'Fast|Debug|Release|Bench|Retail' "$TMP/build-help.txt"; then
    pass 'rex-build --help lists the five configs'
else
    fail 'rex-build --help lists the five configs'
fi
for cfg in Debug-san Bench-clang Retail-clang; do
    if "${CFG_ENV[@]}" "$BUILD" --dry-run --reuse-source --config "$cfg" >"$TMP/config-${cfg}.log" 2>&1; then
        fail "rex-build rejects --config ${cfg}"
    else
        rc=$?
        if [ "$rc" -eq 2 ] \
           && grep -q 'clang configurations need ClangCL + clang vcpkg triplets' "$TMP/config-${cfg}.log" \
           && grep -q 'HOW_COMPILE.md' "$TMP/config-${cfg}.log"; then
            pass "rex-build rejects --config ${cfg} (exit 2, clang message)"
        else
            fail "rex-build rejects --config ${cfg} (exit $rc)"
        fi
    fi
done
if "${CFG_ENV[@]}" "$BUILD" --dry-run --reuse-source --config nonsense >/dev/null 2>&1; then
    fail 'rex-build rejects an unknown --config (exit 2)'
else
    rc=$?
    if [ "$rc" -eq 2 ]; then pass 'rex-build rejects an unknown --config (exit 2)'; else fail "rex-build rejects an unknown --config (exit $rc)"; fi
fi

echo "=== 5c. Fast/Bench force zip + native packaging ==="
for cfg in Fast Bench; do
    if "${CFG_ENV[@]}" "$BUILD" --dry-run --reuse-source --config "$cfg" >"$TMP/config-${cfg}.log" 2>&1 \
       && grep -q 'forcing format zip for the native zip packager' "$TMP/config-${cfg}.log" \
       && grep -q 'format=zip' "$TMP/config-${cfg}.log" \
       && grep -q 'package zip (Native)' "$TMP/config-${cfg}.log"; then
        pass "${cfg} forces zip + native mode over the default 7z"
    else
        fail "${cfg} forces zip + native mode over the default 7z"
    fi
    if "${CFG_ENV[@]}" "$BUILD" --dry-run --reuse-source --config "$cfg" --format 7z >"$TMP/config-${cfg}-7z.log" 2>&1 \
       && grep -q 'requested 7z is overridden, not fatal' "$TMP/config-${cfg}-7z.log" \
       && grep -q 'format=zip' "$TMP/config-${cfg}-7z.log"; then
        pass "${cfg} overrides an explicit --format 7z (not fatal)"
    else
        fail "${cfg} overrides an explicit --format 7z (not fatal)"
    fi
    if "${CFG_ENV[@]}" "$BUILD" --dry-run --reuse-source --config "$cfg" --format zip >"$TMP/config-${cfg}-zip.log" 2>&1 \
       && grep -q 'format zip for the native zip packager' "$TMP/config-${cfg}-zip.log"; then
        pass "${cfg} keeps an explicit --format zip"
    else
        fail "${cfg} keeps an explicit --format zip"
    fi
done
if "${CFG_ENV[@]}" "$BUILD" --dry-run --reuse-source --config Debug >"$TMP/config-Debug.log" 2>&1 \
   && grep -q 'format=7z' "$TMP/config-Debug.log" \
   && grep -q 'package 7z (BuildPy)' "$TMP/config-Debug.log"; then
    pass 'Debug keeps the upstream 7z/build.py packaging path'
else
    fail 'Debug keeps the upstream 7z/build.py packaging path'
fi
if "${CFG_ENV[@]}" "$BUILD" --dry-run --source "$TMP/new-source.zip" --config Fast >"$TMP/dry-source-fast.log" 2>&1 \
   && grep -q 'would import' "$TMP/dry-source-fast.log" \
   && grep -q 'package zip (Native)' "$TMP/dry-source-fast.log"; then
    pass 'Fast dry-run with a new --source path plans zip/native'
else
    fail 'Fast dry-run with a new --source path plans zip/native'
fi

echo "=== 5d. guest request, package mode and artifact names ==="
eval "$(extract_function package_mode_for_format)"
eval "$(extract_function artifact_name)"
eval "$(extract_function make_request)"
if [ "$(package_mode_for_format 7z)" = BuildPy ] && [ "$(package_mode_for_format zip)" = Native ]; then
    pass 'format -> guest package mode: 7z=BuildPy, zip=Native'
else
    fail 'format -> guest package mode: 7z=BuildPy, zip=Native'
fi
REQ_COMMIT=0123456789abcdef0123456789abcdef01234567
request_json_for() {
    local cfg=$1 fmt=$2 out=$3
    local dir="$TMP/request-${cfg}"
    (
        TMP_DIR=$dir
        RUN_ID=test-run
        SRC_COMMIT=$REQ_COMMIT
        SRC_FINGERPRINT=req-fp
        CONFIG=$cfg
        TARGET=all
        FORMAT=$fmt
        BUNDLE_MODE=seed
        BUNDLE_PATH="$TMP/source.bundle"
        BUNDLE_SHA=req-sha
        PDB=0
        BRANCH=2022
        mkdir -p "$TMP_DIR"
        make_request
        cp "$TMP_DIR/request.json" "$out"
    )
}
for spec in 'Fast zip' 'Debug 7z' 'Release 7z' 'Bench zip' 'Retail 7z'; do
    read -r req_cfg req_fmt <<< "$spec"
    request_json_for "$req_cfg" "$req_fmt" "$TMP/request-${req_cfg}.json"
    if "$PYTHON" - "$TMP/request-${req_cfg}.json" "$req_cfg" "$req_fmt" <<'PY'
import json, sys
path, config, fmt = sys.argv[1:]
d = json.load(open(path, encoding='utf-8'))
assert d['schema'] == 1, d
assert d['config'] == config, d
assert d['package_format'] == fmt, d
assert d['target'] == 'all', d
PY
    then pass "guest request ${req_cfg}: config + package_format ${req_fmt}"
    else fail "guest request ${req_cfg}: config + package_format ${req_fmt}"; fi
done
artifact_name_for() { local fmt=$1 cfg=$2 game=$3; ( FORMAT=$fmt CONFIG=$cfg; artifact_name "$game" ); }
if [ "$(artifact_name_for zip Fast REX)" = 'REX-Fast.zip' ] \
   && [ "$(artifact_name_for zip Bench M2EX)" = 'M2EX-Bench.zip' ] \
   && [ "$(artifact_name_for 7z Release REX)" = 'REX-Release.7z' ] \
   && [ "$(artifact_name_for 7z Retail M2EX)" = 'M2EX-Retail.7z' ]; then
    pass 'package names are <GAME>-<Config>.<format>'
else
    fail 'package names are <GAME>-<Config>.<format>'
fi
if grep -qF '$(artifact_name "$game")' "$BUILD"; then
    pass 'artifact verification uses the config/format package names'
else
    fail 'artifact verification uses the config/format package names'
fi
if grep -qF 'mode=$(package_mode_for_format "$FORMAT")' "$BUILD"; then
    pass 'guest build uses the format -> package mode mapping'
else
    fail 'guest build uses the format -> package mode mapping'
fi
if ( . "$PIPELINE/config.env"; [ "$DEFAULT_CONFIG" = Release ] ); then
    pass 'config.env DEFAULT_CONFIG stays Release'
else
    fail 'config.env DEFAULT_CONFIG stays Release'
fi
if grep -q 'Fast, Debug, Release, Bench, Retail' "$PIPELINE/config.env"; then
    pass 'config.env documents the five configs'
else
    fail 'config.env documents the five configs'
fi

echo "=== 6. cleanup retention (isolated fake runs) ==="
mkdir -p "$TMP/artifacts/runs/r1" "$TMP/artifacts/runs/r2" "$TMP/artifacts/runs/r3"
for i in 1 2 3; do
    cat > "$TMP/artifacts/runs/r$i/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"r$i","published_utc":"2026-10-29T0${i}:00:00Z","status":"success"}
JSON
done
if ARTIFACTS_ROOT="$TMP/artifacts" "$CLEANUP" --dry-run --keep 1 >"$TMP/cleanup-dry.txt" 2>&1; then
    grep -q 'DRY RUN' "$TMP/cleanup-dry.txt" && pass 'cleanup dry-run reports without deleting' || fail 'cleanup dry-run output'
else
    fail 'cleanup dry-run'
fi
if ARTIFACTS_ROOT="$TMP/artifacts" "$CLEANUP" --keep 1 >/dev/null 2>&1; then
    if [ -d "$TMP/artifacts/runs/r3" ] && [ ! -e "$TMP/artifacts/runs/r1" ] && [ ! -e "$TMP/artifacts/runs/r2" ]; then
        pass 'cleanup keeps newest run only'
    else
        fail 'cleanup keeps newest run only'
    fi
else
    fail 'cleanup keeps newest run only'
fi

echo "=== 6a. branch label derivation ==="
if [ "$("$PYTHON" "$PIPELINE/lib/runs.py" label --input import-family-tree-kin-marriage --ref 2022)" = "family-tree-kin-marriage" ] \
   && [ "$("$PYTHON" "$PIPELINE/lib/runs.py" label --input m2tw-2022.zip --ref 2022)" = "2022" ] \
   && [ "$("$PYTHON" "$PIPELINE/lib/runs.py" label --input plain-name)" = "plain-name" ]; then
    pass 'branch labels derive from source names'
else
    fail 'branch labels derive from source names'
fi

echo "=== 6b. retention keeps one newest run per branch ==="
BR="$TMP/artifacts-branch"
mkdir -p "$BR/runs/rb1-main-old" "$BR/runs/rb2-main-new" "$BR/runs/rb3-feature" "$BR/runs/rb4-other"
cat > "$BR/runs/rb1-main-old/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"rb1-main-old","published_utc":"2026-11-01T01:00:00Z","status":"success","source":{"input_basename":"import-m2tw-2022","ref":"2022"},"request":{"config":"Release","target":"all"}}
JSON
cat > "$BR/runs/rb2-main-new/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"rb2-main-new","published_utc":"2026-11-02T01:00:00Z","status":"success","source":{"input_basename":"import-m2tw-2022","ref":"2022","branch":"2022"},"request":{"config":"Release","target":"all"}}
JSON
cat > "$BR/runs/rb3-feature/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"rb3-feature","published_utc":"2026-11-02T02:00:00Z","status":"success","source":{"input_basename":"import-feature-x","ref":"2022","branch":"feature-x"},"request":{"config":"Release","target":"all"}}
JSON
cat > "$BR/runs/rb4-other/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"rb4-other","published_utc":"2026-11-02T03:00:00Z","status":"success","source":{"input_basename":"import-other","ref":"2022","branch":"other"},"request":{"config":"Release","target":"all"}}
JSON
if ARTIFACTS_ROOT="$BR" "$CLEANUP" --keep 1 >"$TMP/cleanup-branch.txt" 2>&1; then
    if [ -d "$BR/runs/rb2-main-new" ] && [ -d "$BR/runs/rb3-feature" ] && [ -d "$BR/runs/rb4-other" ] \
       && [ ! -e "$BR/runs/rb1-main-old" ]; then
        pass 'retention keeps newest run per branch'
    else
        fail 'retention keeps newest run per branch'; ls "$BR/runs" >&2 || true
    fi
    if [ -L "$BR/branches/2022" ] && [ -L "$BR/branches/feature-x" ] && [ -L "$BR/branches/other" ] \
       && [ "$(readlink -f "$BR/branches/2022")" = "$(readlink -f "$BR/runs/rb2-main-new")" ] \
       && [ "$(readlink -f "$BR/branches/feature-x")" = "$(readlink -f "$BR/runs/rb3-feature")" ] \
       && grep -q 'feature-x' "$BR/branches/index.tsv"; then
        pass 'branch links point at the saved run'
    else
        fail 'branch links point at the saved run'; ls -l "$BR/branches" >&2 || true
    fi
else
    fail 'retention keeps newest run per branch'
fi
mkdir -p "$BR/runs/rb5-main-newer"
cat > "$BR/runs/rb5-main-newer/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"rb5-main-newer","published_utc":"2026-11-02T04:00:00Z","status":"success","source":{"input_basename":"import-m2tw-2022","ref":"2022","branch":"2022"},"request":{"config":"Release","target":"all"}}
JSON
if ARTIFACTS_ROOT="$BR" "$CLEANUP" --keep 1 >/dev/null 2>&1 \
   && [ -d "$BR/runs/rb5-main-newer" ] && [ ! -e "$BR/runs/rb2-main-new" ] \
   && [ "$(readlink -f "$BR/branches/2022")" = "$(readlink -f "$BR/runs/rb5-main-newer")" ]; then
    pass 'rebuilding a branch replaces its saved build'
else
    fail 'rebuilding a branch replaces its saved build'
fi
DR="$TMP/artifacts-dryrun"
mkdir -p "$DR/runs/rd1"
cat > "$DR/runs/rd1/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"rd1","published_utc":"2026-11-02T05:00:00Z","status":"success","source":{"input_basename":"import-dry","ref":"2022","branch":"dry"},"request":{"config":"Release","target":"all"}}
JSON
if ARTIFACTS_ROOT="$DR" "$CLEANUP" --dry-run --keep 1 >"$TMP/cleanup-dry-branch.txt" 2>&1 \
   && [ -d "$DR/runs/rd1" ] && [ ! -e "$DR/branches" ]; then
    pass 'cleanup dry-run writes no branch links'
else
    fail 'cleanup dry-run writes no branch links'
fi

echo "=== 6c. legacy index/state migrate to branch-aware metadata ==="
SR="$TMP/artifacts-legacy"
mkdir -p "$SR/runs/root-legacy-run"
cat > "$SR/runs/root-legacy-run/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"root-legacy-run","published_utc":"2026-11-02T06:00:00Z","status":"success","source":{"input_basename":"import-old-branch","ref":"2022"},"request":{"config":"Release","target":"all"}}
JSON
cat > "$SR/index.tsv" <<'TSV'
run_id	published_utc	config	target	format	source_commit	status
root-legacy-run	2026-11-02T06:00:00Z	Release	all	7z	abc123	success
TSV
cat > "$SR/state.json" <<JSON
{"schema":1,"stage":4,"latest":{"run_id":"root-legacy-run","source_commit":"abc123","config":"Release","target":"all","format":"7z","packages":[]}}
JSON
cat > "$TMP/legacy-source.json" <<JSON
{"schema":1,"source":{"kind":"clone","input_basename":"import-old-branch","ref":"2022","commit":"abc123"},"bundles":{"mode":"seed"}}
JSON
if "$PYTHON" "$PIPELINE/lib/runs.py" sync --root "$SR" --source-state "$TMP/legacy-source.json" --json >"$TMP/sync.json" 2>"$TMP/sync.err"; then
    if "$PYTHON" - "$SR" "$TMP/legacy-source.json" <<'PY'
import json, os, sys
root, source_state = sys.argv[1:]
header = open(os.path.join(root, 'index.tsv'), encoding='utf-8').read().splitlines()[0]
assert 'branch' in header.split('	'), header
branch = json.load(open(os.path.join(root, 'state.json'), encoding='utf-8'))['latest']['branch']
assert branch == 'old-branch', branch
src_branch = json.load(open(source_state, encoding='utf-8'))['source']['branch']
assert src_branch == 'old-branch', src_branch
assert os.path.islink(os.path.join(root, 'branches', 'old-branch')), 'missing branch link'
PY
    then pass 'legacy metadata migrates to branch-aware'; else fail 'legacy metadata migrates to branch-aware'; fi
else
    fail 'legacy metadata migrates to branch-aware'; sed -n '1,5p' "$TMP/sync.err" >&2 || true
fi

echo "=== 6d. guest outbox branch retention decisions ==="
# Reuses $BR from 6b: runs rb3-feature (feature-x), rb4-other (other), rb5-main-newer (2022).
GK="$PIPELINE/lib/runs.py"
if [ "$("$PYTHON" "$GK" guest-keep --root "$BR" --branches 2022 --json | "$PYTHON" -c 'import json,sys; print(",".join(json.load(sys.stdin)["keep"]))')" = "rb5-main-newer" ]; then
    pass 'guest keeps only the 2022 branch by default'
else
    fail 'guest keeps only the 2022 branch by default'
fi
if [ "$("$PYTHON" "$GK" guest-keep --root "$BR" --branches 'feature-x,2022' --json | "$PYTHON" -c 'import json,sys; print(",".join(sorted(json.load(sys.stdin)["keep"])))')" = "rb3-feature,rb5-main-newer" ]; then
    pass 'guest can keep a configured set of branches'
else
    fail 'guest can keep a configured set of branches'
fi
if [ "$("$PYTHON" "$GK" guest-keep --root "$BR" --branches '*' --json | "$PYTHON" -c 'import json,sys; print(",".join(sorted(json.load(sys.stdin)["keep"])))')" = "rb3-feature,rb4-other,rb5-main-newer" ]; then
    pass "guest can keep every branch ('*')"
else
    fail "guest can keep every branch ('*')"
fi
if [ -z "$("$PYTHON" "$GK" guest-keep --root "$BR" --branches '' --json | "$PYTHON" -c 'import json,sys; print(",".join(json.load(sys.stdin)["keep"]))')" ]; then
    pass 'empty guest branch list keeps no guest build'
else
    fail 'empty guest branch list keeps no guest build'
fi
if "$PYTHON" "$GK" guest-keep --root "$BR" --branches 'bad name' --check-spec >/dev/null 2>&1; then
    fail 'guest branch list rejects invalid labels'
else
    pass 'guest branch list rejects invalid labels'
fi
if REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$TMP/artifacts" "$BUILD" --dry-run --reuse-source \
    --guest-branches 'bad name' >/dev/null 2>&1; then
    fail 'rex-build rejects invalid --guest-branches'
else
    pass 'rex-build rejects invalid --guest-branches'
fi
if REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$TMP/artifacts" "$BUILD" --dry-run --reuse-source \
    --guest-branches '2022' >"$TMP/dry-guest-branch.log" 2>&1; then
    pass 'rex-build accepts --guest-branches'
else
    fail 'rex-build accepts --guest-branches'; tail -5 "$TMP/dry-guest-branch.log" >&2 || true
fi

echo "=== 7. source-data membership check algorithm ==="
mkdir -p "$TMP/data/one" "$TMP/arc/one"
printf x > "$TMP/data/one/a.txt"
printf x > "$TMP/arc/one/a.txt"
( cd "$TMP/arc" && 7z a -t7z "$TMP/test.7z" . >/dev/null )
7z l -slt "$TMP/test.7z" > "$TMP/list.slt"
if "$PYTHON" - "$TMP/data" "$TMP/list.slt" <<'PY'
import os, sys
src, slt = sys.argv[1:]
expected = {os.path.relpath(os.path.join(r, n), src).replace(os.sep, '/') for r, _, fs in os.walk(src) for n in fs}
archive = {line[7:].rstrip('\r\n') for line in open(slt, encoding='utf-8', errors='replace') if line.startswith('Path = ')}
sys.exit(0 if not (expected - archive) else 1)
PY
then pass 'source-data membership check'; else fail 'source-data membership check'; fi

echo "=== 7b. archive_has does not false-negative under pipefail ==="
mkdir -p "$TMP/arcbig"
for i in $(seq 1 2500); do printf x > "$TMP/arcbig/file-$i.bin"; done
printf x > "$TMP/arcbig/M2EX.xdb"
( cd "$TMP/arcbig" && 7z a -t7z "$TMP/big.7z" . >/dev/null )
eval "$(sed -n '/^archive_has()/,/^}/p' "$BUILD")"
if archive_has "$TMP/big.7z" 'M2EX.xdb'; then pass 'archive_has exact match'; else fail 'archive_has exact match'; fi
if archive_has "$TMP/big.7z" 'missing.xdb'; then fail 'archive_has rejects missing member'; else pass 'archive_has rejects missing member'; fi

echo "=== 8. menu/docs presence ==="
if [ -x "$MENU" ] && "$MENU" --help >/dev/null 2>&1; then pass 'menu help works'; else fail 'menu help works'; fi
for f in "$PIPELINE/RUNBOOK.md" "$PIPELINE/rex-cleanup.sh" "$PIPELINE/rex-install-build.sh" "$PIPELINE/tests/linux-only.sh" "$PIPELINE/guest/prune-outbox.ps1" "$PIPELINE/guest/provision-and-build.ps1"; do
    [ -f "$f" ] && pass "present ${f##*/}" || fail "present ${f##*/}"
done
if grep -q 'prune-outbox.ps1' "$PIPELINE/rex-build.sh" && grep -q 'guest-keep' "$PIPELINE/rex-cleanup.sh"; then
    pass 'guest outbox retention is wired into build and cleanup'
else
    fail 'guest outbox retention is wired into build and cleanup'
fi

echo "=== 9. state JSON schema ==="
if "$PYTHON" - "$ROOT" <<'PY'
import json, os, sys
root=sys.argv[1]
for name in ('source-latest.json','stage2.json','stage3.json','stage4.json','vm-backups.json'):
    p=os.path.join(root,'state',name)
    if os.path.isfile(p):
        json.load(open(p, encoding='utf-8'))
PY
then pass 'state JSON files parse'; else fail 'state JSON files parse'; fi

echo "=== 10. retention per branch ==="
PB="$TMP/artifacts-perbranch"
for spec in 'p0|2026-11-01T00:00:00Z|2022' 'p1|2026-11-01T01:00:00Z|2022' \
            'p2|2026-11-01T02:00:00Z|2022' 'f1|2026-11-01T03:00:00Z|feature' \
            'f2|2026-11-01T04:00:00Z|feature'; do
    IFS='|' read -r id published branch <<< "$spec"
    mkdir -p "$PB/runs/$id"
    printf '{"schema":2,"stage":4,"run_id":"%s","published_utc":"%s","status":"success","source":{"branch":"%s"},"request":{"config":"Release","target":"all"}}\n' \
        "$id" "$published" "$branch" > "$PB/runs/$id/manifest.json"
done
if "$PYTHON" "$PIPELINE/lib/runs.py" prune --root "$PB" --keep 1 --keep-per-branch 2 \
    --dry-run --json >"$TMP/prune-kpb.json" 2>"$TMP/prune-kpb.err"; then
    if "$PYTHON" - "$TMP/prune-kpb.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert d['keep_per_branch'] == 2, d
assert d['removed'] == ['p0'], d['removed']
assert sorted(d['kept']) == ['f1', 'f2', 'p1', 'p2'], d['kept']
assert d['kept_per_branch'] == {'feature': ['f2', 'f1'], '2022': ['p2', 'p1']}, d['kept_per_branch']
assert d['branches'] == {'feature': 'f2', '2022': 'p2'}, d['branches']
PY
    then pass 'runs.py prune keeps the N newest runs of every branch (dry-run)'
    else fail 'runs.py prune keeps the N newest runs of every branch (dry-run)'; cat "$TMP/prune-kpb.json" >&2 || true; fi
else
    fail 'runs.py prune keeps the N newest runs of every branch (dry-run)'; sed -n '1,5p' "$TMP/prune-kpb.err" >&2 || true
fi
printf 'p0\n' > "$PB/keep.txt"
if "$PYTHON" "$PIPELINE/lib/runs.py" prune --root "$PB" --keep 1 --keep-per-branch 2 \
    --json >"$TMP/prune-kpb-pin.json" 2>/dev/null; then
    if "$PYTHON" - "$TMP/prune-kpb-pin.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert 'p0' in d['kept'], d['kept']
assert d['removed'] == [], d['removed']
assert d['kept_per_branch']['2022'] == ['p2', 'p1', 'p0'], d['kept_per_branch']
PY
    then pass 'pinned runs survive per-branch retention'
    else fail 'pinned runs survive per-branch retention'; fi
else
    fail 'pinned runs survive per-branch retention'
fi
if "$PYTHON" "$PIPELINE/lib/runs.py" prune --root "$PB" --keep-per-branch 0 >/dev/null 2>&1; then
    fail 'runs.py prune rejects --keep-per-branch 0'
else
    pass 'runs.py prune rejects --keep-per-branch 0'
fi
if ARTIFACTS_ROOT="$PB" "$CLEANUP" --dry-run --keep-per-branch 3 --json >"$TMP/cleanup-kpb.json" 2>/dev/null; then
    if "$PYTHON" - "$TMP/cleanup-kpb.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert d['keep_per_branch'] == 3, d
assert d['host']['keep_per_branch'] == 3, d['host']
PY
    then pass 'rex-cleanup passes --keep-per-branch to runs.py'
    else fail 'rex-cleanup passes --keep-per-branch to runs.py'; fi
else
    fail 'rex-cleanup passes --keep-per-branch to runs.py'
fi
if ARTIFACTS_ROOT="$PB" "$CLEANUP" --dry-run --keep-per-branch 0 >/dev/null 2>&1; then
    fail 'rex-cleanup rejects --keep-per-branch 0'
else
    pass 'rex-cleanup rejects --keep-per-branch 0'
fi
if REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$PB" "$BUILD" --dry-run --reuse-source \
    --keep-per-branch 2 >"$TMP/build-kpb.log" 2>&1; then
    pass 'rex-build accepts --keep-per-branch'
else
    fail 'rex-build accepts --keep-per-branch'; tail -5 "$TMP/build-kpb.log" >&2 || true
fi
if REX_WORK_ROOT="$TMP/work2" ARTIFACTS_ROOT="$PB" "$BUILD" --dry-run --reuse-source \
    --keep-per-branch 0 >/dev/null 2>&1; then
    fail 'rex-build rejects --keep-per-branch 0'
else
    pass 'rex-build rejects --keep-per-branch 0'
fi

echo "=== 11. rex-install-build: detection + safe install (fixtures only) ==="
GH="$TMP/fakehome"
mkdir -p "$GH/.steam/steam/steamapps" "$TMP/steamlib/steamapps/common/Medieval II Total War"
printf x > "$TMP/steamlib/steamapps/common/Medieval II Total War/medieval2.exe"
cat > "$TMP/steamlib/steamapps/appmanifest_4700.acf" <<'JSON'
"AppState"
{
	"appid"		"4700"
	"installdir"		"Medieval II Total War"
}
JSON
cat > "$GH/.steam/steam/steamapps/libraryfolders.vdf" <<VDF
"libraryfolders"
{
	"0"
	{
		"path"		"$TMP/steamlib"
	}
}
VDF
GAMES="$TMP/games"
mkdir -p "$GAMES/m2tw-vanilla" "$GAMES/m2tw-patched" "$GAMES/rtw-vanilla" "$GAMES/rtw-patched"
printf x > "$GAMES/m2tw-vanilla/medieval2.exe"
printf x > "$GAMES/m2tw-patched/medieval2.exe"
printf x > "$GAMES/m2tw-patched/M2EX.exe"
printf x > "$GAMES/rtw-vanilla/RomeTW.exe"
printf x > "$GAMES/rtw-patched/RomeTW.exe"
printf x > "$GAMES/rtw-patched/REX.exe"
if HOME="$GH" REX_WORK_ROOT="$TMP/install-work" ARTIFACTS_ROOT="$TMP/artifacts-install" \
    "$INSTALL" detect --json --roots "$GAMES" >"$TMP/detect.json" 2>"$TMP/detect.err"; then
    if "$PYTHON" - "$TMP/detect.json" "$TMP" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
tmp = sys.argv[2]
steam = os.path.realpath(os.path.join(tmp, 'steamlib'))
games = os.path.join(tmp, 'games')
assert d['schema'] == 1, d
assert steam in d['steam_libraries'], d['steam_libraries']

def by_path(game, path):
    for candidate in d['games'][game]['candidates']:
        if candidate['path'] == os.path.realpath(path):
            return candidate
    raise AssertionError('missing %s candidate %s: %s' % (game, path, d['games'][game]['candidates']))

steam_m2ex = by_path('m2ex', os.path.join(steam, 'steamapps/common/Medieval II Total War'))
assert steam_m2ex['kind'] == 'steam' and steam_m2ex['source'] == 'steam', steam_m2ex
assert steam_m2ex['writable'] is False, steam_m2ex
patched = by_path('rex', os.path.join(games, 'rtw-patched'))
assert patched['kind'] == 'patched-copy' and patched['has_build'] is True, patched
assert patched['writable'] is True, patched
vanilla = by_path('rex', os.path.join(games, 'rtw-vanilla'))
assert vanilla['kind'] == 'vanilla' and vanilla['has_build'] is False, vanilla
m2_patched = by_path('m2ex', os.path.join(games, 'm2tw-patched'))
assert m2_patched['kind'] == 'patched-copy' and m2_patched['has_build'] is True, m2_patched
PY
    then pass 'install-build detect classifies steam/vanilla/patched-copy'
    else fail 'install-build detect classifies steam/vanilla/patched-copy'; cat "$TMP/detect.json" >&2 || true; fi
else
    fail 'install-build detect classifies steam/vanilla/patched-copy'; sed -n '1,5p' "$TMP/detect.err" >&2 || true
fi
if HOME="$GH" REX_WORK_ROOT="$TMP/install-work" ARTIFACTS_ROOT="$TMP/artifacts-install" \
    M2TW_GAME_SEARCH_ROOTS="$GAMES" "$INSTALL" detect --json >"$TMP/detect-env.json" 2>/dev/null \
    && "$PYTHON" -c 'import json,sys; d=json.load(open(sys.argv[1], encoding="utf-8"));
assert any(c["kind"] == "vanilla" for c in d["games"]["rex"]["candidates"])' "$TMP/detect-env.json"; then
    pass 'detect honours M2TW_GAME_SEARCH_ROOTS'
else
    fail 'detect honours M2TW_GAME_SEARCH_ROOTS'
fi

IA="$TMP/artifacts-install"
RUNID=20260101T000000Z-test01
RUNDIR="$IA/runs/$RUNID"
mkdir -p "$RUNDIR" "$TMP/install-stage/data/Animations" "$TMP/install-stage/data/animations" \
    "$TMP/install-vanilla" "$TMP/install-work"
printf 'rex-exe' > "$TMP/install-stage/REX.exe"
printf '4760' > "$TMP/install-stage/steam_appid.txt"
printf 'packed' > "$TMP/install-stage/data/Animations/pack.dat"
printf 'overlay' > "$TMP/install-stage/data/animations/overlay.txt"
( cd "$TMP/install-stage" && 7z a -t7z "$RUNDIR/REX-Release.7z" . >/dev/null )
cat > "$RUNDIR/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"$RUNID","published_utc":"2026-01-01T00:00:00Z","status":"success",
 "source":{"branch":"2022","commit":"0123456789abcdef0123456789abcdef01234567","commit_short":"0123456789ab"},
 "request":{"config":"Release","target":"rex","source_commit":"0123456789abcdef0123456789abcdef01234567"},
 "artifacts":[{"game":"REX","name":"REX-Release.7z","size":1,"sha256":"x"}]}
JSON
ln -sfn "runs/$RUNID" "$IA/latest"
printf 'vanilla' > "$TMP/install-vanilla/RomeTW.exe"
printf 'extra' > "$TMP/install-vanilla/extra.dat"
INSTALL_ENV=(env HOME="$GH" REX_WORK_ROOT="$TMP/install-work" ARTIFACTS_ROOT="$IA")
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run latest --dir "$TMP/install-target" \
    --dry-run --json >"$TMP/install-dry.json" 2>"$TMP/install-dry.err"; then
    if "$PYTHON" - "$TMP/install-dry.json" "$TMP/install-target" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
target = sys.argv[2]
assert d['ok'] is True and d['dry_run'] is True, d
assert d['game'] == 'rex' and d['run_id'] == '20260101T000000Z-test01', d
assert d['files'] == 4 and d['extracted_bytes'] > 0, d
assert d['required_bytes'] == d['extracted_bytes'], d
assert isinstance(d['target_free_bytes'], int) and d['target_free_bytes'] > 0, d
assert d['space_ok'] is (d['target_free_bytes'] >= d['required_bytes']), d
assert not os.path.exists(target), 'dry-run created the target directory'
PY
    then pass 'install --dry-run reports the plan and writes nothing'
    else fail 'install --dry-run reports the plan and writes nothing'; fi
else
    fail 'install --dry-run reports the plan and writes nothing'; sed -n '1,5p' "$TMP/install-dry.err" >&2 || true
fi
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run latest --dir "$TMP/install-target" \
    --json >"$TMP/install-result.json" 2>"$TMP/install.err"; then
    if "$PYTHON" - "$TMP" <<'PY'
import json, os, sys
tmp = sys.argv[1]
target = os.path.join(tmp, 'install-target')
result = json.load(open(os.path.join(tmp, 'install-result.json'), encoding='utf-8'))
assert result['ok'] is True and result['game'] == 'rex', result
assert os.path.isfile(os.path.join(target, 'REX.exe')), 'REX.exe missing'
assert open(os.path.join(target, 'steam_appid.txt'), encoding='utf-8').read().strip() == '4760'
assert os.path.isfile(os.path.join(target, 'data', 'animations', 'pack.dat')), \
    'data/Animations was not merged into data/animations'
assert not os.path.isdir(os.path.join(target, 'data', 'Animations')), \
    'data/Animations should have been merged away'
assert any('data/Animations' in item for item in result['normalized']), result['normalized']
state = json.load(open(os.path.join(tmp, 'install-work', 'state', 'installs.json'), encoding='utf-8'))
assert state['schema'] == 1 and len(state['installs']) == 1, state
record = state['installs'][0]
assert record['game'] == 'rex' and record['dir'] == target, record
assert record['run_id'] == '20260101T000000Z-test01', record
assert record['branch'] == '2022' and record['commit'].startswith('0123456789ab'), record
PY
    then pass 'install extracts, merges case collisions, verifies and records'
    else fail 'install extracts, merges case collisions, verifies and records'; fi
else
    fail 'install extracts, merges case collisions, verifies and records'; sed -n '1,8p' "$TMP/install.err" >&2 || true
fi
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run latest --dir "$TMP/install-target" \
    --json >/dev/null 2>&1 \
    && "$PYTHON" - "$TMP/install-work/state/installs.json" <<'PY'
import json, sys
state = json.load(open(sys.argv[1], encoding='utf-8'))
assert len(state['installs']) == 1, state['installs']
PY
then pass 'reinstalling the same directory replaces its install record'
else fail 'reinstalling the same directory replaces its install record'; fi
if "${INSTALL_ENV[@]}" "$INSTALL" list --json >"$TMP/install-list.json" 2>/dev/null \
    && "$PYTHON" - "$TMP/install-list.json" "$TMP/install-target" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert d.get('state_file'), d
assert any(item.get('dir') == sys.argv[2] for item in d.get('installs', [])), d
PY
then pass 'install-build list reports recorded installs as JSON'
else fail 'install-build list reports recorded installs as JSON'; fi
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run latest --dir "$TMP/install-copy" \
    --copy-from "$TMP/install-vanilla" --json >/dev/null 2>"$TMP/install-copy.err"; then
    if [ -f "$TMP/install-copy/extra.dat" ] && [ -f "$TMP/install-copy/RomeTW.exe" ] \
        && [ -f "$TMP/install-copy/REX.exe" ]; then
        pass 'install --copy-from refreshes from the vanilla copy, then overlays'
    else
        fail 'install --copy-from refreshes from the vanilla copy, then overlays'
    fi
else
    fail 'install --copy-from refreshes from the vanilla copy, then overlays'; sed -n '1,8p' "$TMP/install-copy.err" >&2 || true
fi
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run latest --dir / >/dev/null 2>&1; then
    fail 'install refuses /'
else
    rc=$?
    if [ "$rc" -eq 4 ]; then pass 'install refuses / (exit 4)'; else fail "install refuses / (exit $rc)"; fi
fi
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run latest --dir "$GH" >/dev/null 2>&1; then
    fail 'install refuses $HOME'
else
    rc=$?
    if [ "$rc" -eq 4 ]; then pass 'install refuses $HOME (exit 4)'; else fail "install refuses \$HOME (exit $rc)"; fi
fi
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run latest \
    --dir "$TMP/steamlib/steamapps/common/Medieval II Total War" >/dev/null 2>&1; then
    fail 'install refuses a Steam library target'
else
    rc=$?
    if [ "$rc" -eq 4 ]; then pass 'install refuses a Steam library target (exit 4)'; else fail "install refuses a Steam library target (exit $rc)"; fi
fi
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run no-such-run --dir "$TMP/install-missing" >/dev/null 2>&1; then
    fail 'install reports a missing run'
else
    rc=$?
    if [ "$rc" -eq 3 ]; then pass 'install reports a missing run (exit 3)'; else fail "install reports a missing run (exit $rc)"; fi
fi
mkdir -p "$TMP/install-junk"
printf 'keep' > "$TMP/install-junk/random.txt"
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run latest --dir "$TMP/install-junk" >/dev/null 2>&1; then
    rc=0
else
    rc=$?
fi
if [ "$rc" -eq 4 ] && "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run latest \
    --dir "$TMP/install-junk" --force --json >/dev/null 2>&1; then
    pass 'install refuses a foreign non-empty dir unless --force'
else
    fail "install refuses a foreign non-empty dir unless --force (exit $rc)"
fi
BADRUN="$IA/runs/20260102T000000Z-bad001"
mkdir -p "$BADRUN" "$TMP/bad-stage"
printf 'nope' > "$TMP/bad-stage/steam_appid.txt"
( cd "$TMP/bad-stage" && 7z a -t7z "$BADRUN/REX-Release.7z" . >/dev/null )
cat > "$BADRUN/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"20260102T000000Z-bad001","published_utc":"2026-01-02T00:00:00Z","status":"success",
 "source":{"branch":"bad","commit":"bad"},"request":{"config":"Release","target":"rex"},
 "artifacts":[{"game":"REX","name":"REX-Release.7z"}]}
JSON
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run 20260102T000000Z-bad001 \
    --dir "$TMP/install-bad" >/dev/null 2>&1; then
    fail 'install verifies the built exe (missing exe)'
else
    rc=$?
    if [ "$rc" -eq 7 ]; then pass 'install verifies the built exe (missing exe, exit 7)'; else fail "install verifies the built exe (exit $rc)"; fi
fi
M2RUN="$IA/runs/20260103T000000Z-m2ex01"
mkdir -p "$M2RUN" "$TMP/m2ex-stage"
printf 'm2ex-exe' > "$TMP/m2ex-stage/M2EX.exe"
printf '4700' > "$TMP/m2ex-stage/steam_appid.txt"
( cd "$TMP/m2ex-stage" && 7z a -t7z "$M2RUN/M2EX-Release.7z" . >/dev/null )
cat > "$M2RUN/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"20260103T000000Z-m2ex01","published_utc":"2026-01-03T00:00:00Z","status":"success",
 "source":{"branch":"m2-ex","commit":"abc"},"request":{"config":"Release","target":"m2ex"},
 "artifacts":[{"game":"M2EX","name":"M2EX-Release.7z"}]}
JSON
if "${INSTALL_ENV[@]}" "$INSTALL" install --game m2ex --run 20260103T000000Z-m2ex01 \
    --dir "$TMP/install-m2ex" --json >"$TMP/install-m2ex.json" 2>/dev/null \
    && "$PYTHON" - "$TMP/install-m2ex.json" "$TMP/install-m2ex" <<'PY'
import json, os, sys
result = json.load(open(sys.argv[1], encoding='utf-8'))
target = sys.argv[2]
assert result['ok'] is True and result['game'] == 'm2ex', result
assert result['branch'] == 'm2-ex', result
assert os.path.isfile(os.path.join(target, 'M2EX.exe'))
assert open(os.path.join(target, 'steam_appid.txt'), encoding='utf-8').read().strip() == '4700'
PY
then pass 'install --game m2ex installs the M2EX package'
else fail 'install --game m2ex installs the M2EX package'; fi

echo "=== 11b. install fallback package glob accepts .7z and .zip ==="
# The manifest-based lookup can miss; the fallback glob must find both the
# upstream .7z packages and the tool's native .zip packages (Fast/Bench), and
# prefer the package whose config matches the manifest request.
FB="$IA/runs/20260104T000000Z-fallback1"
mkdir -p "$FB" "$TMP/fallback-stage"
printf 'rex-exe' > "$TMP/fallback-stage/REX.exe"
printf '4760' > "$TMP/fallback-stage/steam_appid.txt"
( cd "$TMP/fallback-stage" && 7z a -t7z "$FB/REX-Release.7z" . >/dev/null )
( cd "$TMP/fallback-stage" && 7z a -tzip "$FB/REX-Fast.zip" . >/dev/null )
cat > "$FB/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"20260104T000000Z-fallback1","published_utc":"2026-01-04T00:00:00Z","status":"success",
 "source":{"branch":"2022","commit":"0123456789abcdef0123456789abcdef01234567"},
 "request":{"config":"Fast","target":"all"},"artifacts":[]}
JSON
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run 20260104T000000Z-fallback1 \
    --dir "$TMP/install-fallback1" --dry-run --json >"$TMP/fallback1.json" 2>"$TMP/fallback1.err"; then
    if "$PYTHON" - "$TMP/fallback1.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert d['ok'] is True and d['dry_run'] is True, d
assert d['config'] == 'Fast', d
assert d['package'].endswith('REX-Fast.zip'), d['package']
PY
    then pass 'install fallback glob accepts .zip and prefers the manifest config'
    else fail 'install fallback glob accepts .zip and prefers the manifest config'; fi
else
    fail 'install fallback glob accepts .zip and prefers the manifest config'
    sed -n '1,3p' "$TMP/fallback1.err" >&2 || true
fi
FB2="$IA/runs/20260104T000000Z-fallback2"
mkdir -p "$FB2"
( cd "$TMP/fallback-stage" && 7z a -t7z "$FB2/REX-Release.7z" . >/dev/null )
cat > "$FB2/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"20260104T000000Z-fallback2","published_utc":"2026-01-04T00:00:00Z","status":"success",
 "source":{"branch":"2022","commit":"0123456789abcdef0123456789abcdef01234567"},
 "request":{"config":"Release","target":"all"},"artifacts":[]}
JSON
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run 20260104T000000Z-fallback2 \
    --dir "$TMP/install-fallback2" --dry-run --json >"$TMP/fallback2.json" 2>"$TMP/fallback2.err" \
    && "$PYTHON" -c 'import json,sys; d=json.load(open(sys.argv[1], encoding="utf-8")); assert d["package"].endswith("REX-Release.7z"), d["package"]' "$TMP/fallback2.json"; then
    pass 'install fallback glob still accepts .7z packages'
else
    fail 'install fallback glob still accepts .7z packages'
fi
FB3="$IA/runs/20260104T000000Z-fallback3"
mkdir -p "$FB3"
( cd "$TMP/fallback-stage" && 7z a -t7z "$FB3/M2EX-Release.7z" . >/dev/null )
cat > "$FB3/manifest.json" <<JSON
{"schema":2,"stage":4,"run_id":"20260104T000000Z-fallback3","published_utc":"2026-01-04T00:00:00Z","status":"success",
 "source":{"branch":"2022","commit":"0123456789abcdef0123456789abcdef01234567"},
 "request":{"config":"Release","target":"rex"},"artifacts":[]}
JSON
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run 20260104T000000Z-fallback3 \
    --dir "$TMP/install-fallback3" --dry-run >/dev/null 2>"$TMP/fallback3.err"; then
    fail 'install fallback reports both package formats when none matches'
else
    rc=$?
    if [ "$rc" -eq 3 ] && grep -q 'no REX-\*\.7z or REX-\*\.zip package' "$TMP/fallback3.err"; then
        pass 'install fallback reports both package formats when none matches (exit 3)'
    else
        fail "install fallback reports both package formats when none matches (exit $rc)"
    fi
fi

echo "=== 12. install target-space guard (v5) ==="
# Deterministic low-space cases via the documented test hook.
SPACE_LOW_ENV=("${INSTALL_ENV[@]}" M2TW_INSTALL_FAKE_TARGET_FREE_BYTES=1)
SPACE_ALLOW_ENV=("${SPACE_LOW_ENV[@]}" M2TW_INSTALL_ALLOW_LOW_SPACE=1)
SPACE_DRY="$TMP/space-dry"
if "${SPACE_LOW_ENV[@]}" "$INSTALL" install --game rex --run latest --dir "$SPACE_DRY" \
    --dry-run --json >"$TMP/space-dry.json" 2>/dev/null; then
    if "$PYTHON" - "$TMP/space-dry.json" "$SPACE_DRY" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
target = sys.argv[2]
assert d['ok'] is True and d['dry_run'] is True, d
assert d['target_free_bytes'] == 1, d
assert d['space_ok'] is False, d
assert d['required_bytes'] == d['extracted_bytes'], d
assert d['required_bytes'] > d['target_free_bytes'], d
assert not os.path.exists(target), 'dry-run created the target directory'
PY
    then pass 'dry-run reports required_bytes/target_free_bytes/space_ok (forced low space)'
    else fail 'dry-run space fields (forced low space)'; cat "$TMP/space-dry.json" >&2 || true; fi
else
    fail 'dry-run space fields (forced low space)'
fi
VANILLA_BYTES=$(du -sb -- "$TMP/install-vanilla" | awk 'NR == 1 { print $1 }')
if "${INSTALL_ENV[@]}" "$INSTALL" install --game rex --run latest --dir "$TMP/space-copy-dry" \
    --copy-from "$TMP/install-vanilla" --dry-run --json >"$TMP/space-copy.json" 2>/dev/null \
    && "$PYTHON" - "$TMP/space-copy.json" "$VANILLA_BYTES" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
vanilla = int(sys.argv[2])
assert d['extracted_bytes'] > 0, d
assert d['required_bytes'] == d['extracted_bytes'] + vanilla, d
PY
then pass 'dry-run required_bytes includes the --copy-from tree size'
else fail 'dry-run required_bytes includes the --copy-from tree size'; fi
SPACE_REFUSED="$TMP/space-refused"
if "${SPACE_LOW_ENV[@]}" "$INSTALL" install --game rex --run latest --dir "$SPACE_REFUSED" \
    >/dev/null 2>"$TMP/space-refused.err"; then
    fail 'low-space install is refused'
else
    rc=$?
    if [ "$rc" -eq 4 ] \
        && grep -q 'not enough free space' "$TMP/space-refused.err" \
        && grep -q 'need' "$TMP/space-refused.err" \
        && grep -q 'available' "$TMP/space-refused.err" \
        && grep -q 'M2TW_INSTALL_ALLOW_LOW_SPACE=1' "$TMP/space-refused.err" \
        && [ ! -e "$SPACE_REFUSED" ]; then
        pass 'low-space install is refused (exit 4, need/available breakdown, nothing written)'
    else
        fail "low-space install is refused (exit $rc)"; sed -n '1,2p' "$TMP/space-refused.err" >&2 || true
    fi
fi
if "${SPACE_ALLOW_ENV[@]}" "$INSTALL" install --game rex --run latest \
    --dir "$TMP/space-forced" --json >"$TMP/space-forced.json" 2>"$TMP/space-forced.err"; then
    if "$PYTHON" - "$TMP/space-forced.json" "$TMP/space-forced" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
target = sys.argv[2]
assert d['ok'] is True, d
assert os.path.isfile(os.path.join(target, 'REX.exe')), 'REX.exe missing'
PY
    then pass 'M2TW_INSTALL_ALLOW_LOW_SPACE=1 overrides the low-space refusal'
    else fail 'M2TW_INSTALL_ALLOW_LOW_SPACE=1 overrides the low-space refusal'; fi
else
    fail 'M2TW_INSTALL_ALLOW_LOW_SPACE=1 overrides the low-space refusal'; sed -n '1,3p' "$TMP/space-forced.err" >&2 || true
fi
if "${SPACE_ALLOW_ENV[@]}" "$INSTALL" install --game rex --run latest \
    --dir "$TMP/steamlib/steamapps/common/Medieval II Total War" >/dev/null 2>&1; then
    fail 'space override does not bypass Steam target refusal'
else
    rc=$?
    if [ "$rc" -eq 4 ]; then
        pass 'space override does not bypass Steam target refusal (exit 4)'
    else
        fail "space override does not bypass Steam target refusal (exit $rc)"
    fi
fi

echo "=== 13. portable defaults (no build-host paths) ==="
# The repository's runtime scripts must not embed a build host's filesystem
# paths. Portable $HOME/XDG defaults are expected; machine-specific overrides
# belong in the untracked pipeline/config.local.env.
BAD_HOST_PATH='/(mnt|home)/'
portable_hits=$(
    grep -rnE -- "$BAD_HOST_PATH" "$PIPELINE"/*.sh "$PIPELINE"/lib/*.py "$PIPELINE"/lib/*.sh 2>/dev/null \
        | grep -v '/make-share-kit\.sh:' \
        || true
)
if [ -z "$portable_hits" ]; then
    pass 'runtime scripts contain no build-host filesystem path'
else
    fail 'runtime scripts contain no build-host filesystem path'
    printf '%s\n' "$portable_hits" >&2
fi

# A local override file must win over the portable tracked defaults.
LOCAL_CFG_DIR="$TMP/local-config"
mkdir -p "$LOCAL_CFG_DIR"
cp "$PIPELINE/config.env" "$LOCAL_CFG_DIR/config.env"
printf 'ARTIFACTS_ROOT=%s\n' "$TMP/local-artifacts" > "$LOCAL_CFG_DIR/config.local.env"
if local_artifacts=$(
    PATH="$PATH" bash -c 'source "$1/lib/common.sh"; load_config "$2/config.env"; printf "%s" "$ARTIFACTS_ROOT"' _ "$PIPELINE" "$LOCAL_CFG_DIR" 2>"$TMP/local-config.err"
) && [ "$local_artifacts" = "$TMP/local-artifacts" ]; then
    pass 'config.local.env overrides tracked config.env defaults'
else
    fail "config.local.env overrides tracked config.env defaults (got: ${local_artifacts:-<empty>})"
    sed -n '1,5p' "$TMP/local-config.err" >&2 || true
fi

PORTABLE_ARTIFACTS='ARTIFACTS_ROOT=${ARTIFACTS_ROOT:-$HOME/.local/share/m2tw-builds}'
portable_missing=""
for script in rex-build.sh rex-status.sh rex-cleanup.sh rex-install-build.sh; do
    grep -qF -- "$PORTABLE_ARTIFACTS" "$PIPELINE/$script" || portable_missing="$portable_missing $script"
done
if [ -z "$portable_missing" ]; then
    pass 'host scripts default ARTIFACTS_ROOT to a portable $HOME path'
else
    fail "host scripts default ARTIFACTS_ROOT to a portable \$HOME path (missing:${portable_missing})"
fi

if grep -qF 'DEFAULT_GAME_ROOTS=${REX_GAME_SEARCH_ROOTS:-${HOME}/Games}' "$INSTALL"; then
    pass 'install-build scan roots fall back to the portable $HOME/Games'
else
    fail 'install-build scan roots fall back to the portable $HOME/Games'
fi

PORTABLE_HOME="$TMP/portable-home"
mkdir -p "$PORTABLE_HOME"
if HOME="$PORTABLE_HOME" REX_GAME_SEARCH_ROOTS="$PORTABLE_HOME/Games" "$INSTALL" --help \
        >"$TMP/portable-install-help.txt" 2>"$TMP/portable-install-help.err" \
    && grep -qF "$PORTABLE_HOME/Games" "$TMP/portable-install-help.txt" \
    && grep -q 'REX_INSTALL_PROTECTED_DIRS' "$TMP/portable-install-help.txt"; then
    pass 'install --help documents the portable scan root and protection override'
else
    fail 'install --help documents the portable scan root and protection override'
    sed -n '1,5p' "$TMP/portable-install-help.err" >&2 || true
fi

# The ARTIFACTS_ROOT fallback is only exercised when config.env does not set
# the value (a sanitized kit sets it; a partial checkout may not).
PORTABLE_PIPE="$TMP/portable-pipeline"
mkdir -p "$PORTABLE_PIPE/lib"
cp -a -- "$BUILD" "$PORTABLE_PIPE/rex-build.sh"
cp -a -- "$PIPELINE/lib/common.sh" "$PORTABLE_PIPE/lib/common.sh"
grep -v 'ARTIFACTS_ROOT:=' "$PIPELINE/config.env" >"$PORTABLE_PIPE/config.env"
if env -u ARTIFACTS_ROOT HOME="$PORTABLE_HOME" "$PORTABLE_PIPE/rex-build.sh" --help \
        >"$TMP/portable-build-help.txt" 2>&1 \
    && grep -qF "Artifacts: $PORTABLE_HOME/.local/share/m2tw-builds/runs/<run_id>/" \
        "$TMP/portable-build-help.txt"; then
    pass 'rex-build falls back to $HOME/.local/share/m2tw-builds without a config value'
else
    fail 'rex-build falls back to $HOME/.local/share/m2tw-builds without a config value'
    sed -n '1,5p' "$TMP/portable-build-help.txt" >&2 || true
fi

# Default detection must scan only the portable ~/Games root, never the old
# build host's game trees (which exist on the dev machine and would mask a
# regression here).  The build host's config.env contributes extra roots via
# REX_GAME_SEARCH_ROOTS, so exercise the portable default with a temp pipeline
# copy that does not set it.
DETECT_HOME="$TMP/portable-home-scan"
mkdir -p "$DETECT_HOME/Games/m2tw-vanilla"
printf x >"$DETECT_HOME/Games/m2tw-vanilla/medieval2.exe"
PORTABLE_INSTALL_PIPE="$TMP/portable-install-pipeline"
mkdir -p "$PORTABLE_INSTALL_PIPE/lib"
cp -a -- "$INSTALL" "$PORTABLE_INSTALL_PIPE/rex-install-build.sh"
cp -a -- "$PIPELINE/lib/common.sh" "$PORTABLE_INSTALL_PIPE/lib/common.sh"
grep -v 'REX_GAME_SEARCH_ROOTS:=' "$PIPELINE/config.env" >"$PORTABLE_INSTALL_PIPE/config.env"
if env -u M2TW_GAME_SEARCH_ROOTS -u REX_GAME_SEARCH_ROOTS HOME="$DETECT_HOME" \
        REX_WORK_ROOT="$TMP/portable-detect-work" \
        ARTIFACTS_ROOT="$TMP/portable-detect-artifacts" \
        "$PORTABLE_INSTALL_PIPE/rex-install-build.sh" detect --json \
        >"$TMP/portable-detect.json" 2>"$TMP/portable-detect.err"; then
    if "$PYTHON" - "$TMP/portable-detect.json" "$DETECT_HOME/Games" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
games = os.path.realpath(sys.argv[2])
paths = [c['path'] for game in d['games'].values() for c in game['candidates']]
expected = os.path.join(games, 'm2tw-vanilla')
assert expected in paths, paths
assert all(p == games or p.startswith(games + os.sep) for p in paths), paths
PY
    then pass 'detect scans only the portable ~/Games default'
    else fail 'detect scans only the portable ~/Games default'; cat "$TMP/portable-detect.json" >&2 || true; fi
else
    fail 'detect scans only the portable ~/Games default'
    sed -n '1,5p' "$TMP/portable-detect.err" >&2 || true
fi

# Generic protection override: replaces the old hardcoded Steam library with an
# operator-configurable list; default empty keeps current behaviour.
PROTECTED_ROOT="$TMP/install-protected"
if "${INSTALL_ENV[@]}" REX_INSTALL_PROTECTED_DIRS="$PROTECTED_ROOT" \
        "$INSTALL" install --game rex --run latest --dir "$PROTECTED_ROOT/sub" \
        --dry-run >/dev/null 2>"$TMP/protected.err"; then
    fail 'REX_INSTALL_PROTECTED_DIRS refuses a protected install target'
else
    rc=$?
    if [ "$rc" -eq 4 ] && grep -q 'REX_INSTALL_PROTECTED_DIRS' "$TMP/protected.err"; then
        pass 'REX_INSTALL_PROTECTED_DIRS refuses a protected install target (exit 4)'
    else
        fail "REX_INSTALL_PROTECTED_DIRS refuses a protected install target (exit $rc)"
        sed -n '1,3p' "$TMP/protected.err" >&2 || true
    fi
fi

echo
printf 'SUMMARY: pass=%d fail=%d\n' "$PASS" "$FAIL"
if [ "$FAIL" -gt 0 ]; then
    printf 'FAILED: %s\n' "${FAILURES[*]}" >&2
    exit 1
fi
echo 'ALL TESTS PASSED'
exit 0
