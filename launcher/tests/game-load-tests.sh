#!/usr/bin/env bash
# game-load-tests.sh — fake end-to-end tests for the opt-in headless game-load
# smoke tests (launcher/m2tw-game-load-test + m2tw-latest-build forwarding).
#
# No real game, Steam, Proton or Xvfb is used: fixture game directories hold a
# dummy REX.exe/M2EX.exe, a fake Proton script writes the expected
# system.log.txt markers (and stays alive or exits on demand), and a fake Xvfb
# script just sleeps.  Everything lives under one mktemp directory.
#
# Covers:
#   * bash -n + the executable bit on the helper, and its --help options;
#   * REX menu PASS (DataBuild + FrameStats + 10 s alive settle), campaign PASS
#     (DataBuild -> CampaignStart) and battle PASS (Conflict Phase), including
#     the exact engine argv (-battle:... -ai, -mod:...) and the copied
#     <game>-<case>-system.log.txt / console log;
#   * --test-json: one valid JSON document (schema 1) on stdout, progress on
#     stderr, summary.json written, log paths present;
#   * timeout FAIL (exit 1) and early-exit FAIL (captures the game exit code);
#   * missing game directory = setup error exit 2 (explicit selection);
#   * the before-system.log.txt backup of a pre-existing engine log;
#   * both-games matrix (rex + m2ex cases), --test-game rex selection, a skipped
#     game with a warning, and the install-root / env-file game-dir defaults;
#   * M2EX argv (--video.windowed, --misc.bypass_to_strategy=..., custom name);
#   * m2tw-latest-build forwards --test-* to the helper while --help/--version
#     keep their old behaviour;
#   * "close the running game first" for an already-running REX.exe;
#   * clean teardown: the launched Proton wrapper and the private Xvfb are both
#     gone afterwards (only pids recorded by the fixtures are checked);
#   * bad arguments exit 2 (no case, invalid game/timeout/unknown option).
#
# Nothing outside the mktemp directory is written.  Run:
#   launcher/tests/game-load-tests.sh

set -uo pipefail

TEST_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
LAUNCHER_DIR=$(cd -- "$TEST_DIR/.." >/dev/null 2>&1 && pwd -P)
HELPER="$LAUNCHER_DIR/m2tw-game-load-test"
LAUNCHER="$LAUNCHER_DIR/m2tw-latest-build"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/m2tw-game-load-tests.XXXXXX") || {
    printf 'error: cannot create a temporary directory\n' >&2
    exit 3
}

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() {
    FAIL=$((FAIL + 1))
    printf 'FAIL %s\n' "$1"
    if [ -s "$TMP/out" ]; then
        sed -n '1,8p' "$TMP/out" | sed 's/^/     /'
    fi
}
last_output() { sed -n '1,40p' "$TMP/out" 2>/dev/null; }

expect_rc() { # DESCRIPTION WANTED_RC COMMAND...
    local desc=$1 want=$2 got
    shift 2
    "$@" >"$TMP/out" 2>&1
    got=$?
    if [ "$got" -eq "$want" ]; then
        pass "$desc"
    else
        fail "$desc (want exit $want, got $got)"
    fi
}

expect_file() { # DESCRIPTION FILE
    if [ -f "$2" ]; then pass "$1"; else fail "$1 (missing $2)"; fi
}

expect_grep() { # DESCRIPTION PATTERN FILE
    if grep -q -e "$2" -- "$3" 2>/dev/null; then
        pass "$1"
    else
        fail "$1 (pattern '$2' not in $3)"
    fi
}

expect_no_grep() { # DESCRIPTION PATTERN FILE
    if grep -q -e "$2" -- "$3" 2>/dev/null; then
        fail "$1 (pattern '$2' found in $3)"
    else
        pass "$1"
    fi
}

# --- fake fixtures ----------------------------------------------------------
FAKE_HOME="$TMP/home"
FAKE_STATE="$TMP/fake-state"
REX_DIR="$TMP/games/rex"
M2EX_DIR="$TMP/games/m2ex"
mkdir -p "$FAKE_HOME" "$FAKE_STATE" "$REX_DIR" "$M2EX_DIR"

# Dummy executables (the helper only requires the file to exist in the folder).
printf '#!/usr/bin/env bash\nexit 0\n' >"$REX_DIR/REX.exe"
printf '#!/usr/bin/env bash\nexit 0\n' >"$M2EX_DIR/M2EX.exe"
chmod +x "$REX_DIR/REX.exe" "$M2EX_DIR/M2EX.exe"

PROTON_PIDS="$FAKE_STATE/proton-pids.txt"
XVFB_PIDS="$FAKE_STATE/xvfb-pids.txt"
ARGS_FILE="$FAKE_STATE/args.txt"
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"

cat >"$TMP/fake-proton" <<'EOS'
#!/usr/bin/env bash
# Fake Proton (testing only): record the launch, write the marker for the
# requested case into ./system.log.txt and stay alive (or exit on a scenario).
echo $$ >>"${FAKE_PIDFILE:-/dev/null}"
printf '%s\n' "$*" >"${FAKE_ARGSFILE:-/dev/null}"
printf 'PREFIX=%s\n' "${STEAM_COMPAT_DATA_PATH:-}" >>"${FAKE_ARGSFILE:-/dev/null}"
args=" $* "
mode=menu
case "$args" in
    *' -strat:'*|*'--misc.bypass_to_strategy='*) mode=campaign ;;
    *' -battle:'*|*'--debug.bypass_to_battle='*) mode=battle ;;
esac
scenario=${FAKE_SCENARIO:-auto}
: >system.log.txt
echo 'boot: phase ProcessInit -> DataBuild' >>system.log.txt
case "$scenario" in
    timeout) ;; # marker never appears; stay alive until the helper times out
    early-exit) echo 'shutting down before the marker' >>system.log.txt; exit 7 ;;
    auto)
        case "$mode" in
            menu) echo 'FrameStats 60 fps' >>system.log.txt ;;
            campaign) echo 'phase DataBuild -> CampaignStart' >>system.log.txt ;;
            battle) printf 'Battle Setup\nDelay\nDeployment Phase\nConflict Phase\n' >>system.log.txt ;;
        esac
        ;;
esac
sleep 60
EOS
chmod +x "$TMP/fake-proton"

cat >"$TMP/fake-xvfb" <<'EOS'
#!/usr/bin/env bash
# Fake Xvfb (testing only): record the pid and stay alive.
echo $$ >>"${FAKE_XVFB_PIDFILE:-/dev/null}"
sleep 60
EOS
chmod +x "$TMP/fake-xvfb"

# kill_fakes — stop anything the fixtures recorded (tests must leave no
# processes behind even when a helper run is aborted).
kill_fakes() {
    local p f
    for f in "$PROTON_PIDS" "$XVFB_PIDS"; do
        [ -f "$f" ] || continue
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            kill -TERM -- "-$p" 2>/dev/null || kill -TERM "$p" 2>/dev/null || true
        done <"$f"
        : >"$f"
    done
}
trap 'kill_fakes; rm -rf -- "$TMP"' EXIT

# run_helper [ENV...] -- COMMAND... — helper/launcher with a hermetic env.
run_helper() {
    env -u DISPLAY -u WAYLAND_DISPLAY -u M2TW_REX_GAME_DIR -u M2TW_M2EX_GAME_DIR \
        HOME="$FAKE_HOME" \
        M2TW_CONFIG_FILE="${GLT_CONFIG_FILE:-/dev/null}" \
        M2TW_STATE_DIR="$TMP/state" \
        M2TW_INSTALL_ROOT="$TMP/installs" \
        M2TW_TEST_STEAM_CHECK=0 \
        M2TW_TEST_PROTON_CMD="$TMP/fake-proton" \
        M2TW_TEST_XVFB_CMD="$TMP/fake-xvfb" \
        M2TW_TEST_KILL_GRACE_SEC=1 \
        FAKE_PIDFILE="$PROTON_PIDS" \
        FAKE_XVFB_PIDFILE="$XVFB_PIDS" \
        FAKE_ARGSFILE="$ARGS_FILE" \
        "$@"
}

# process_dead PID
process_dead() { ! kill -0 "$1" 2>/dev/null; }

# pids_recorded FILE -> prints recorded pids
pids_recorded() {
    [ -f "$1" ] || return 0
    sed -n '1,200p' "$1"
}

# all_recorded_dead FILE — every pid in FILE is gone
all_recorded_dead() {
    local p any=0
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        any=1
        kill -0 "$p" 2>/dev/null && return 1
    done <"$1" 2>/dev/null
    return 0
}

# ===========================================================================
# 1. syntax, executable bit, help
# ===========================================================================
printf '\n--- syntax / help ---\n'
for f in "$HELPER" "$LAUNCHER" "$LAUNCHER_DIR/install.sh"; do
    if bash -n "$f" 2>"$TMP/out"; then
        pass "bash -n $(basename -- "$f")"
    else
        fail "bash -n $(basename -- "$f")"
    fi
done
if [ -x "$HELPER" ]; then
    pass 'the helper is executable'
else
    fail 'the helper is executable'
fi

expect_rc '--help exits 0' 0 bash "$HELPER" --help
expect_grep '--help documents the case switches' '--test-menu' "$TMP/out"
expect_grep '--help documents --test-game' '--test-game rex|m2ex|both' "$TMP/out"
expect_grep '--help documents --test-json' '--test-json' "$TMP/out"
expect_rc '--help works through the launcher forwarder' 0 \
    run_helper bash "$LAUNCHER" --test-menu --help
bash "$LAUNCHER" --help >"$TMP/launcher-help.txt" 2>&1
expect_grep 'launcher --help mentions --test-menu' '--test-menu' "$TMP/launcher-help.txt"
expect_grep 'launcher --help mentions the helper' 'm2tw-game-load-test' "$TMP/launcher-help.txt"
expect_grep 'the env template documents the opt-in tests section' \
    'headless game-load smoke tests (opt-in)' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep 'the env template documents the advanced test hooks' \
    'M2TW_TEST_STEAM_CHECK' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep 'install.sh links the game-load helper' \
    'm2tw-game-load-test' "$LAUNCHER_DIR/install.sh"

# ===========================================================================
# 2. menu / campaign / battle PASS (REX)
# ===========================================================================
printf '\n--- REX cases ---\n'
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
MENU_OUT="$TMP/out-menu"
expect_rc 'menu case passes (DataBuild + FrameStats + 10 s alive settle)' 0 \
    run_helper bash "$HELPER" --test-menu --test-game rex --test-rex-dir "$REX_DIR" \
        --test-timeout 30 --test-out "$MENU_OUT"
expect_grep 'REX defaults to the proton-autogen main prefix' \
    "PREFIX=$FAKE_HOME/Documents/Proton/env/main" "$ARGS_FILE"
expect_grep 'REX loads the install data folder as a mod by default' \
    '-mod:data' "$ARGS_FILE"
expect_grep 'menu result line says PASS' 'REX menu: PASS' "$TMP/out"
expect_grep 'menu result line names the marker' 'phase ProcessInit -> DataBuild + FrameStats' "$TMP/out"
expect_file 'menu console log written' "$MENU_OUT/rex-menu-console.log"
expect_file 'menu system log copied' "$MENU_OUT/rex-menu-system.log.txt"
expect_grep 'menu system log has the DataBuild marker' 'phase ProcessInit -> DataBuild' \
    "$MENU_OUT/rex-menu-system.log.txt"
expect_grep 'menu system log has FrameStats' 'FrameStats' "$MENU_OUT/rex-menu-system.log.txt"
expect_grep 'menu engine argv has the base args' \
    'waitforexitandrun ./REX.exe -ne -nm -screen_res:1024,768' "$ARGS_FILE"
expect_no_grep 'menu engine argv has no bypass or audio-off arg' \
    '-strat:\|-battle:\|-na ' "$ARGS_FILE"
if all_recorded_dead "$PROTON_PIDS" && all_recorded_dead "$XVFB_PIDS"; then
    pass 'menu case: the launched Proton and Xvfb are gone afterwards'
else
    fail 'menu case: the launched Proton and Xvfb are gone afterwards'
fi

# A pre-existing engine log must be archived before the launch.
printf 'PREVIOUS-RUN-LOG-CONTENT\n' >"$REX_DIR/system.log.txt"
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
CAMP_OUT="$TMP/out-campaign"
expect_rc 'campaign case passes (DataBuild -> CampaignStart)' 0 \
    run_helper bash "$HELPER" --test-campaign --test-game rex --test-rex-dir "$REX_DIR" \
        --test-timeout 20 --test-out "$CAMP_OUT"
expect_grep 'campaign result line says PASS' 'REX campaign: PASS' "$TMP/out"
expect_file 'campaign system log copied' "$CAMP_OUT/rex-campaign-system.log.txt"
expect_grep 'campaign system log has the CampaignStart marker' 'phase DataBuild -> CampaignStart' \
    "$CAMP_OUT/rex-campaign-system.log.txt"
expect_file 'the previous engine log is archived' "$CAMP_OUT/rex-before-system.log.txt"
expect_grep 'the archived log is the pre-run content' 'PREVIOUS-RUN-LOG-CONTENT' \
    "$CAMP_OUT/rex-before-system.log.txt"
expect_grep 'campaign engine argv has -strat:imperial_campaign' \
    '-strat:imperial_campaign' "$ARGS_FILE"
expect_grep 'campaign engine argv keeps the base args' '-screen_res:1024,768' "$ARGS_FILE"

: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
BATTLE_OUT="$TMP/out-battle"
expect_rc 'battle case passes (Conflict Phase)' 0 \
    run_helper bash "$HELPER" --test-battle --test-game rex --test-rex-dir "$REX_DIR" \
        --test-mod mods/R2 --test-battle-name custom/Raphia --test-timeout 20 \
        --test-out "$BATTLE_OUT"
expect_grep 'battle result line says PASS' 'REX battle: PASS' "$TMP/out"
expect_grep 'battle engine argv has -battle:<override> -ai' \
    '-battle:custom/Raphia -ai' "$ARGS_FILE"
expect_grep 'battle engine argv has -mod:<mod> before the case args' \
    '-mod:mods/R2 -battle:custom/Raphia' "$ARGS_FILE"
expect_grep 'battle system log has the conflict marker' 'Conflict Phase' \
    "$BATTLE_OUT/rex-battle-system.log.txt"

# --test-display reuses an existing display: no private Xvfb is started.
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
DISP_OUT="$TMP/out-display"
expect_rc '--test-display reuses an existing display without starting Xvfb' 0 \
    run_helper bash "$HELPER" --test-campaign --test-game rex --test-rex-dir "$REX_DIR" \
        --test-display :77 --test-timeout 20 --test-out "$DISP_OUT"
expect_grep 'the reused display is named in the progress output' 'reusing the existing X display :77' \
    "$TMP/out"
if [ -s "$XVFB_PIDS" ]; then
    fail '--test-display must not start a private Xvfb'
else
    pass '--test-display must not start a private Xvfb'
fi
expect_grep 'the case still passes on the reused display' 'REX campaign: PASS' "$TMP/out"

# --- Proton prefix overrides (v0.0022) --------------------------------------
: >"$ARGS_FILE"
expect_rc 'a shared M2TW_PROTON_DATA_PATH overrides both engines' 0 \
    run_helper M2TW_PROTON_DATA_PATH="$TMP/shared-prefix" \
        bash "$HELPER" --test-menu --test-game rex --test-rex-dir "$REX_DIR" \
        --test-timeout 30 --test-out "$TMP/out-prefix-shared"
expect_grep 'the shared prefix is exported to the game launch' \
    "PREFIX=$TMP/shared-prefix" "$ARGS_FILE"
: >"$ARGS_FILE"
expect_rc 'a per-game prefix wins over the shared prefix' 0 \
    run_helper M2TW_PROTON_DATA_PATH="$TMP/shared-prefix" \
        M2TW_REX_PROTON_DATA_PATH="$TMP/rex-only-prefix" \
        bash "$HELPER" --test-menu --test-game rex --test-rex-dir "$REX_DIR" \
        --test-timeout 30 --test-out "$TMP/out-prefix-rex"
expect_grep 'the per-game REX prefix is exported to the game launch' \
    "PREFIX=$TMP/rex-only-prefix" "$ARGS_FILE"

# ===========================================================================
# 3. M2EX cases (dotted options) + both-games matrix
# ===========================================================================
printf '\n--- M2EX cases and the both-games matrix ---\n'
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
M2_OUT="$TMP/out-m2ex"
expect_rc 'M2EX campaign case passes with a custom campaign name' 0 \
    run_helper bash "$HELPER" --test-campaign --test-game m2ex --test-m2ex-dir "$M2EX_DIR" \
        --test-campaign-name my_campaign --test-timeout 20 --test-out "$M2_OUT"
expect_grep 'M2EX result line says PASS' 'M2EX campaign: PASS' "$TMP/out"
expect_grep 'M2EX engine argv has --video.windowed' '--video.windowed' "$ARGS_FILE"
expect_grep 'M2EX engine argv has --misc.bypass_to_strategy=<name>' \
    '--misc.bypass_to_strategy=my_campaign' "$ARGS_FILE"
expect_grep 'M2EX defaults to its own Proton prefix' \
    "PREFIX=$FAKE_HOME/Documents/Proton/env/m2ex" "$ARGS_FILE"
expect_no_grep 'M2EX engine argv has no REX-style options' \
    '-screen_res:\|-strat:' "$ARGS_FILE"
expect_file 'M2EX system log copied' "$M2_OUT/m2ex-campaign-system.log.txt"
expect_grep 'M2EX system log has the CampaignStart marker' 'phase DataBuild -> CampaignStart' \
    "$M2_OUT/m2ex-campaign-system.log.txt"

: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
BOTH_OUT="$TMP/out-both"
run_helper bash "$HELPER" --test-campaign --test-game both \
    --test-rex-dir "$REX_DIR" --test-m2ex-dir "$M2EX_DIR" \
    --test-timeout 20 --test-out "$BOTH_OUT" --test-json \
    >"$TMP/both.json" 2>"$TMP/both.err"
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'both-games matrix passes (rex + m2ex campaign)'
else
    fail "both-games matrix passes (rex + m2ex campaign) (got $rc)"
    sed -n '1,8p' "$TMP/both.err" >&2 || true
fi
expect_file 'both matrix wrote rex campaign log' "$BOTH_OUT/rex-campaign-system.log.txt"
expect_file 'both matrix wrote m2ex campaign log' "$BOTH_OUT/m2ex-campaign-system.log.txt"
if python3 - "$TMP/both.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
rows = {(r["game"], r["case"]): r for r in data["results"]}
assert set(rows) == {("rex", "campaign"), ("m2ex", "campaign")}, rows.keys()
assert all(r["status"] == "pass" for r in rows.values())
assert data["summary"] == {"pass": 2, "fail": 0, "skipped": 0, "error": 0}
assert data["gameDirs"]["rex"] and data["gameDirs"]["m2ex"]
PY
then
    pass 'both matrix JSON has both games passing'
else
    fail 'both matrix JSON has both games passing'
fi

# ===========================================================================
# 4. JSON report (schema 1) + summary.json
# ===========================================================================
printf '\n--- JSON report ---\n'
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
JSON_OUT="$TMP/out-json"
run_helper bash "$HELPER" --test-campaign --test-game rex --test-rex-dir "$REX_DIR" \
    --test-timeout 20 --test-out "$JSON_OUT" --test-json \
    >"$TMP/report.json" 2>"$TMP/report.err"
rc=$?
if [ "$rc" -eq 0 ]; then
    pass '--test-json run exits 0 on PASS'
else
    fail "--test-json run exits 0 on PASS (got $rc)"
fi
if python3 - "$TMP/report.json" "$JSON_OUT" "$REX_DIR" <<'PY'
import json, os, sys
path, out_dir, rex_dir = sys.argv[1], sys.argv[2], sys.argv[3]
raw = open(path, encoding="utf-8").read()
assert raw.count("\n") == 1, "stdout must be one JSON document"
data = json.loads(raw)
assert data["schema"] == 1
assert data["tool"] == "m2tw-latest-build"
assert isinstance(data["version"], str) and data["version"]
assert data["startedAt"] and data["finishedAt"]
assert data["gameDirs"]["rex"].rstrip("/") == rex_dir.rstrip("/")
assert data["gameDirs"]["m2ex"] == ""
assert len(data["results"]) == 1
row = data["results"][0]
assert row["game"] == "rex" and row["case"] == "campaign"
assert row["status"] == "pass"
assert row["marker"] == "phase DataBuild -> CampaignStart"
assert isinstance(row["durationSeconds"], float) and row["durationSeconds"] >= 0
assert row["exitCode"] is None
assert os.path.isfile(row["consoleLog"]) and row["consoleLog"].startswith(out_dir)
assert os.path.isfile(row["systemLog"]) and row["systemLog"].startswith(out_dir)
assert data["summary"] == {"pass": 1, "fail": 0, "skipped": 0, "error": 0}
PY
then
    pass '--test-json is a valid schema-1 report with log paths'
else
    fail '--test-json is a valid schema-1 report with log paths'
fi
expect_file 'summary.json written into the run output dir' "$JSON_OUT/summary.json"
expect_grep 'progress lines go to stderr in JSON mode' 'REX campaign: PASS' "$TMP/report.err"
expect_no_grep 'stdout carries no progress lines in JSON mode' '\[m2tw\]' "$TMP/report.json"

# ===========================================================================
# 5. FAIL paths: timeout, early exit; setup error: missing game dir
# ===========================================================================
printf '\n--- failure paths ---\n'
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
TMO_OUT="$TMP/out-timeout"
FAKE_SCENARIO=timeout run_helper bash "$HELPER" --test-campaign --test-game rex \
    --test-rex-dir "$REX_DIR" --test-timeout 2 --test-out "$TMO_OUT" \
    >"$TMP/timeout.out" 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then
    pass 'timeout waits for the marker then fails with exit 1'
else
    fail "timeout waits for the marker then fails with exit 1 (got $rc)"
    sed -n '1,8p' "$TMP/timeout.out" >&2 || true
fi
expect_grep 'timeout failure names the timeout and case' \
    'FAIL (.*timeout after 2s waiting for the campaign marker' "$TMP/timeout.out"
expect_file 'timeout still keeps the console log' "$TMO_OUT/rex-campaign-console.log"

# Regression: a stale system.log.txt from the previous case still contains a
# campaign marker when the next case launches.  The freshness gate must ignore
# it, otherwise a broken launch would be misreported as PASS.
printf 'phase DataBuild -> CampaignStart\n' >"$REX_DIR/system.log.txt"
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
STALE_OUT="$TMP/out-stale-log"
FAKE_SCENARIO=timeout run_helper bash "$HELPER" --test-campaign --test-game rex \
    --test-rex-dir "$REX_DIR" --test-timeout 2 --test-out "$STALE_OUT" \
    >"$TMP/stale.out" 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then
    pass 'a stale system.log.txt marker does not produce a false PASS'
else
    fail "a stale system.log.txt marker does not produce a false PASS (got $rc)"
    sed -n '1,8p' "$TMP/stale.out" >&2 || true
fi
expect_grep 'the stale-log run still fails on the timeout' 'timeout after 2s' "$TMP/stale.out"
expect_grep 'timeout detail includes the last log lines' 'boot: phase ProcessInit -> DataBuild' \
    "$TMP/timeout.out"
if all_recorded_dead "$PROTON_PIDS"; then
    pass 'timeout case: the killed game process is gone'
else
    fail 'timeout case: the killed game process is gone'
fi

: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
EARLY_OUT="$TMP/out-early-exit"
set +e
FAKE_SCENARIO=early-exit run_helper bash "$HELPER" --test-campaign --test-game rex \
    --test-rex-dir "$REX_DIR" --test-timeout 20 --test-out "$EARLY_OUT" --test-json \
    >"$TMP/early.json" 2>"$TMP/early.err"
rc=$?
if [ "$rc" -eq 1 ]; then
    pass 'early-exit before the marker fails with exit 1'
else
    fail "early-exit before the marker fails with exit 1 (got $rc)"
fi
if python3 - "$TMP/early.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
row = data["results"][0]
assert row["status"] == "fail"
assert row["exitCode"] == 7
assert "before the campaign marker" in row["detail"]
assert data["summary"]["fail"] == 1
PY
then
    pass 'early-exit JSON keeps the game exit code and a clear detail'
else
    fail 'early-exit JSON keeps the game exit code and a clear detail'
fi
expect_file 'early-exit still keeps the copied system log' "$EARLY_OUT/rex-campaign-system.log.txt"

expect_rc 'missing explicit REX game folder is a setup error (exit 2)' 2 \
    run_helper bash "$HELPER" --test-menu --test-game rex --test-rex-dir "$TMP/no-such-rex"
expect_grep 'the missing-folder error says what is missing' 'REX game folder not found' "$TMP/out"
expect_rc 'an invalid game name is a usage error (exit 2)' 2 \
    run_helper bash "$HELPER" --test-menu --test-game bogus
expect_rc 'no test case selected is a usage error (exit 2)' 2 \
    run_helper bash "$HELPER" --test-json
expect_rc 'an invalid timeout is a usage error (exit 2)' 2 \
    run_helper bash "$HELPER" --test-menu --test-timeout 0
expect_rc 'an unknown option is a usage error (exit 2)' 2 \
    run_helper bash "$HELPER" --test-menu --nonsense

# "close the running game first": a process named exactly REX.exe.
mkdir -p "$TMP/bin"
cp "$(command -v sleep)" "$TMP/bin/REX.exe"
"$TMP/bin/REX.exe" 30 &
RUNNING_PID=$!
sleep 0.2
expect_rc 'an already-running game is a setup error (exit 2)' 2 \
    run_helper bash "$HELPER" --test-menu --test-game rex --test-rex-dir "$REX_DIR"
expect_grep 'the already-running error asks to close the game first' \
    'close the running game first' "$TMP/out"
kill -TERM "$RUNNING_PID" 2>/dev/null || true
wait "$RUNNING_PID" 2>/dev/null || true

# ===========================================================================
# 6. selection, skipping, default dirs (env file + install root)
# ===========================================================================
printf '\n--- selection / defaults / forwarding ---\n'
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
SEL_OUT="$TMP/out-select"
set +e
run_helper bash "$HELPER" --test-campaign --test-game rex \
    --test-rex-dir "$REX_DIR" --test-m2ex-dir "$M2EX_DIR" \
    --test-timeout 20 --test-out "$SEL_OUT" --test-json \
    >"$TMP/select.json" 2>"$TMP/select.err"
rc=$?
if [ "$rc" -eq 0 ] && python3 - "$TMP/select.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["results"], "expected at least one result"
assert all(r["game"] == "rex" for r in data["results"]), data["results"]
PY
then
    pass '--test-game rex runs only REX cases'
else
    fail '--test-game rex runs only REX cases'
fi

: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
SKIP_OUT="$TMP/out-skip"
set +e
run_helper bash "$HELPER" --test-campaign --test-game both --test-rex-dir "$REX_DIR" \
    --test-timeout 20 --test-out "$SKIP_OUT" --test-json \
    >"$TMP/skip.json" 2>"$TMP/skip.err"
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'an uninstalled second game is skipped, not failed (exit 0)'
else
    fail "an uninstalled second game is skipped, not failed (exit 0) (got $rc)"
fi
expect_grep 'the skipped game produces a warning' 'skipping this game' "$TMP/skip.err"
if python3 - "$TMP/skip.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
rows = {r["game"]: r for r in data["results"]}
assert rows["rex"]["status"] == "pass"
assert rows["m2ex"]["status"] == "skipped"
assert data["summary"]["skipped"] == 1
PY
then
    pass 'the skipped game is reported as skipped in JSON'
else
    fail 'the skipped game is reported as skipped in JSON'
fi

# Game dirs from the settings file (M2TW_REX_GAME_DIR / M2TW_M2EX_GAME_DIR).
printf 'M2TW_REX_GAME_DIR=%s\nM2TW_M2EX_GAME_DIR=%s\n' "$REX_DIR" "$M2EX_DIR" >"$TMP/settings.env"
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
ENV_OUT="$TMP/out-envfile"
set +e
GLT_CONFIG_FILE="$TMP/settings.env" run_helper bash "$HELPER" \
    --test-campaign --test-game rex --test-timeout 20 --test-out "$ENV_OUT" --test-json \
    >"$TMP/envfile.json" 2>"$TMP/envfile.err"
rc=$?
if [ "$rc" -eq 0 ] && python3 - "$TMP/envfile.json" "$REX_DIR" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["gameDirs"]["rex"].rstrip("/") == sys.argv[2].rstrip("/")
assert data["results"][0]["status"] == "pass"
PY
then
    pass 'game folders come from ~/.config/m2tw-latest-build.env when not on the command line'
else
    fail 'game folders come from ~/.config/m2tw-latest-build.env when not on the command line'
fi

# Default game dirs: $M2TW_INSTALL_ROOT/rex and /m2ex.
mkdir -p "$TMP/installs/rex" "$TMP/installs/m2ex"
cp -f "$REX_DIR/REX.exe" "$TMP/installs/rex/REX.exe"
cp -f "$M2EX_DIR/M2EX.exe" "$TMP/installs/m2ex/M2EX.exe"
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
DEFAULT_OUT="$TMP/out-default"
set +e
run_helper bash "$HELPER" --test-campaign --test-game rex --test-timeout 20 \
    --test-out "$DEFAULT_OUT" --test-json >"$TMP/default.json" 2>"$TMP/default.err"
rc=$?
if [ "$rc" -eq 0 ] && python3 - "$TMP/default.json" "$TMP/installs/rex" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["gameDirs"]["rex"].rstrip("/") == sys.argv[2].rstrip("/")
PY
then
    pass 'the default game folder is $M2TW_INSTALL_ROOT/rex'
else
    fail 'the default game folder is $M2TW_INSTALL_ROOT/rex'
fi

# --test-out root hook + the launcher forwarder.
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
FWD_OUT="$TMP/out-forward"
expect_rc 'm2tw-latest-build forwards --test-* to the helper' 0 \
    run_helper bash "$LAUNCHER" --test-campaign --test-game rex --test-rex-dir "$REX_DIR" \
        --test-timeout 20 --test-out "$FWD_OUT"
expect_grep 'the forwarded run reports through the helper' 'REX campaign: PASS' "$TMP/out"
expect_grep 'the forwarded run finishes with the helper summary' 'game-load tests: 1 passed' "$TMP/out"
expect_file 'the forwarded run writes its case log' "$FWD_OUT/rex-campaign-system.log.txt"
bash "$LAUNCHER" --version >"$TMP/launcher-version.txt" 2>&1
expect_grep 'launcher --version still works (no test mode)' 'm2tw-latest-build v' \
    "$TMP/launcher-version.txt"
expect_rc 'launcher still rejects unknown options (no test mode)' 2 \
    bash "$LAUNCHER" --definitely-not-an-option

# --test-all = menu + campaign + battle in canonical order, for one game.
: >"$PROTON_PIDS"
: >"$XVFB_PIDS"
ALL_OUT="$TMP/out-all"
expect_rc '--test-all runs menu, campaign and battle (rex)' 0 \
    run_helper bash "$LAUNCHER" --test-all --test-game rex --test-rex-dir "$REX_DIR" \
        --test-timeout 30 --test-out "$ALL_OUT"
expect_grep '--test-all result: menu passed' 'REX menu: PASS' "$TMP/out"
expect_grep '--test-all result: campaign passed' 'REX campaign: PASS' "$TMP/out"
expect_grep '--test-all result: battle passed' 'REX battle: PASS' "$TMP/out"
expect_grep '--test-all summary counts three passes' 'game-load tests: 3 passed, 0 failed' \
    "$TMP/out"
expect_file '--test-all wrote the menu case log' "$ALL_OUT/rex-menu-system.log.txt"
expect_file '--test-all wrote the campaign case log' "$ALL_OUT/rex-campaign-system.log.txt"
expect_file '--test-all wrote the battle case log' "$ALL_OUT/rex-battle-system.log.txt"

# ===========================================================================
# summary
# ===========================================================================
printf '\n%s: %d passed, %d failed\n' "$(basename -- "$0")" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
