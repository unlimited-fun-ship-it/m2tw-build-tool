#!/usr/bin/env bash
# run-tests.sh - light smoke tests for the REX/M2EX launcher tools.
#
# Covers, without any real build, VM start, network access or real install:
#   * bash -n on every launcher shell script;
#   * launcher/install.sh @HOME@ rendering, --check drift detection, the GUI
#     wrapper symlink lifecycle, idempotence and the printed tool version (fake
#     $HOME, fake repo copy);
#   * launcher/m2tw-deps.sh check/plan --json schema, M2TW_APT_GET override, the
#     new gh host dependency, pacman (Arch/CachyOS) package-name/size/install
#     mapping with a fake pacman, the graceful unsupported-manager message and
#     the "cannot elevate" exit code 3 (restricted PATH with fake tools);
#   * m2tw-latest-build argument validation (including the five real build
#     configurations, the clang-config rejection and M2TW_GH_LOGIN) and a
#     multi-branch dry-run/build/skip/failure run against a throwaway local git
#     repo and a fake pipeline;
#   * the v0.0015 tool version (root VERSION file, git describe fallback,
#     --version, the startup banner and the --help footer);
#   * the early writable-path preflight (exit 4, names the env var + portable
#     suggestion, and fails before any GitHub access) and that read-only modes
#     work with unwritable paths;
#   * --check-github against a throwaway local repo with a fake gh (success
#     report, token redaction, credential helper) and the failure classification
#     for missing credentials / missing repo (file): git/token fakes only;
#   * the guided gh sign-in (M2TW_GH_LOGIN=yes/no/prompt) with fake gh/git;
#   * the v0.0016 GUI-first sign-in (M2TW_GH_LOGIN=gui, M2TW_GUI_CMD,
#     M2TW_GH_GUI_TIMEOUT): GUI hint ordering, fake Build Manager sign-in and
#     poll-until-authenticated, timeout/headless/no-wrapper terminal fallbacks,
#     and the env-template documentation of the new settings.
#   * the v0.0017 per-branch auto-install targets (M2TW_BRANCH_REX_DIRS /
#     M2TW_BRANCH_M2EX_DIRS): format parsing (first "=" split, whitespace trim,
#     empty segments), one warning per key for malformed/relative entries, the
#     branch-target precedence (always installs even with
#     M2TW_INSTALL_AFTER_BUILD=0, wins over the global folders), the global
#     fallback when it is on, the note for a branch with only one of the two
#     targets, Steam-target refusal, warning-only install failures, the
#     --dry-run target report and multi-branch runs installing each branch into
#     its own folder.  A fake installer captures the exact
#     --game/--run/--dir/--copy-from arguments (fake pipeline only).
#
# Nothing outside the mktemp directory is written.  Run:
#   launcher/tests/run-tests.sh

set -uo pipefail

TEST_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
LAUNCHER_DIR=$(cd -- "$TEST_DIR/.." >/dev/null 2>&1 && pwd -P)

TMP=$(mktemp -d "${TMPDIR:-/tmp}/m2tw-launcher-tests.XXXXXX") || {
    printf 'error: cannot create a temporary directory\n' >&2
    exit 3
}
trap 'rm -rf -- "$TMP"' EXIT

# Tests must never launch a real Build Manager window: point the launcher's GUI
# sign-in command at a path that does not exist.  The GUI-flow tests below
# override M2TW_GUI_CMD with a fake script.
export M2TW_GUI_CMD="$TMP/no-such-gui"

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

last_output() { sed -n '1,8p' "$TMP/out" 2>/dev/null; }

expect_ok() { # DESCRIPTION COMMAND...
    local desc=$1
    shift
    if "$@" >"$TMP/out" 2>&1; then
        pass "$desc"
    else
        fail "$desc"
    fi
}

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

expect_link() { # DESCRIPTION LINK TARGET
    if [ -L "$2" ] && [ "$(readlink -f -- "$2")" = "$(readlink -f -- "$3")" ]; then
        pass "$1"
    else
        fail "$1 ($2 is not a symlink to $3)"
    fi
}

expect_no_link() { # DESCRIPTION LINK
    if [ -e "$2" ] || [ -L "$2" ]; then
        fail "$1 ($2 exists)"
    else
        pass "$1"
    fi
}

expect_grep() { # DESCRIPTION PATTERN FILE
    if grep -q -- "$2" "$3" 2>/dev/null; then
        pass "$1"
    else
        fail "$1 (pattern '$2' not in $3)"
    fi
}

expect_no_grep() { # DESCRIPTION PATTERN FILE
    if grep -q -- "$2" "$3" 2>/dev/null; then
        fail "$1 (pattern '$2' found in $3)"
    else
        pass "$1"
    fi
}

# json_plan FILE — validate the plan schema and the per-item sizes.
json_plan() {
    python3 - "$1" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1, "schema"
for key in ("present", "missing", "missing_optional", "packages", "details", "notes"):
    assert isinstance(data[key], list), key
for key in ("download_bytes", "install_bytes"):
    assert isinstance(data[key], int) and data[key] >= 0, key
assert data["source"] in (
    "apt-get --print-uris", "pacman -Si", "unavailable", "not-needed"), "source"
if data["packages"]:
    assert data["source"] in ("apt-get --print-uris", "pacman -Si"), "source for missing packages"
    assert data["download_bytes"] > 0, "download_bytes"
    assert data["install_bytes"] > 0, "install_bytes"
    assert data["details"], "details"
    for item in data["details"]:
        assert isinstance(item["command"], str) and item["command"], "detail command"
        assert isinstance(item["packages"], list) and item["packages"], "detail packages"
        assert isinstance(item["download_bytes"], int), "detail download_bytes"
        assert isinstance(item["install_bytes"], int), "detail install_bytes"
if data["source"] == "unavailable":
    assert data["download_bytes"] == 0 and data["install_bytes"] == 0
    assert data["notes"], "unavailable must have a note"
PY
}

# ===========================================================================
# 1. bash -n
# ===========================================================================
printf '\n--- shell syntax ---\n'
for f in "$LAUNCHER_DIR/m2tw-latest-build" "$LAUNCHER_DIR"/m2tw-deps.sh \
         "$LAUNCHER_DIR"/m2tw-game-load-test "$LAUNCHER_DIR"/install.sh \
         "$TEST_DIR"/run-tests.sh "$TEST_DIR"/game-load-tests.sh; do
    if bash -n "$f" 2>"$TMP/out"; then
        pass "bash -n $(basename -- "$f")"
    else
        fail "bash -n $(basename -- "$f")"
    fi
done

# ===========================================================================
# 2. install.sh: @HOME@ rendering + --check
# ===========================================================================
printf '\n--- install.sh ---\n'
FAKE_HOME="$TMP/home"
FAKE_REPO="$TMP/repo"
mkdir -p "$FAKE_HOME" "$FAKE_REPO"
cp -a "$LAUNCHER_DIR" "$FAKE_REPO/launcher"
run_install() {
    HOME="$FAKE_HOME" M2TW_REPO_DIR="$FAKE_REPO" bash "$FAKE_REPO/launcher/install.sh" "$@"
}
run_check() { run_install --check; }

expect_rc 'install.sh installs' 0 run_install
for entry in "$FAKE_HOME/Desktop/m2tw-autobuild.desktop" \
             "$FAKE_HOME/.local/share/applications/m2tw-autobuild.desktop" \
             "$FAKE_HOME/Desktop/m2tw-build-manager.desktop" \
             "$FAKE_HOME/.local/share/applications/m2tw-build-manager.desktop"; do
    expect_file "entry rendered: ${entry#"$FAKE_HOME"/}" "$entry"
done
expect_grep 'autobuild Exec uses the current HOME' \
    "Exec=$FAKE_HOME/.local/bin/m2tw-latest-build" "$FAKE_HOME/Desktop/m2tw-autobuild.desktop"
expect_grep 'manager Exec uses the current HOME' \
    "Exec=$FAKE_HOME/.local/bin/m2tw-build-manager" "$FAKE_HOME/Desktop/m2tw-build-manager.desktop"
expect_grep 'manager entry has Terminal=false' '^Terminal=false$' \
    "$FAKE_HOME/Desktop/m2tw-build-manager.desktop"
expect_no_grep 'no @HOME@ placeholder leaks into the installed entry' '@HOME@' \
    "$FAKE_HOME/Desktop/m2tw-autobuild.desktop"
expect_no_grep 'no @HOME@ placeholder leaks into the manager entry' '@HOME@' \
    "$FAKE_HOME/.local/share/applications/m2tw-build-manager.desktop"
expect_rc 'install.sh --check reports a current install' 0 run_check

printf 'stale\n' >>"$FAKE_HOME/Desktop/m2tw-autobuild.desktop"
expect_rc 'install.sh --check detects a modified entry' 1 run_check
expect_rc 'install.sh refreshes the modified entry' 0 run_install
expect_rc 'install.sh --check is clean again' 0 run_check

# GUI wrapper symlink lifecycle: absent -> not linked; present -> linked.
expect_no_link 'GUI wrapper symlink not created when gui/ is absent' \
    "$FAKE_HOME/.local/bin/m2tw-build-manager"
mkdir -p "$FAKE_REPO/gui"
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKE_REPO/gui/m2tw-build-manager"
chmod +x "$FAKE_REPO/gui/m2tw-build-manager"
expect_rc 'install.sh with a GUI wrapper present' 0 run_install
expect_link 'GUI wrapper symlinked into ~/.local/bin' \
    "$FAKE_HOME/.local/bin/m2tw-build-manager" "$FAKE_REPO/gui/m2tw-build-manager"
expect_rc 'install.sh --check accepts the GUI link' 0 run_check
rm -f "$FAKE_REPO/gui/m2tw-build-manager"
expect_rc 'install.sh removes the stale GUI link' 0 run_install
expect_no_link 'stale GUI wrapper symlink removed' "$FAKE_HOME/.local/bin/m2tw-build-manager"

# Idempotence + per-user env file is created once and never clobbered.
expect_rc 'second install is idempotent (rc)' 0 run_install
expect_rc 'install.sh --check after two installs' 0 run_check
expect_file 'env file created from the template' "$FAKE_HOME/.config/m2tw-latest-build.env"
printf '# keep me\n' >>"$FAKE_HOME/.config/m2tw-latest-build.env"
expect_rc 'install.sh again does not touch the env file (rc)' 0 run_install
expect_grep 'env file keeps the user edits' '^# keep me$' \
    "$FAKE_HOME/.config/m2tw-latest-build.env"

# ===========================================================================
# 3. m2tw-deps.sh: check/plan --json (real PATH) and fake apt (restricted PATH)
# ===========================================================================
printf '\n--- m2tw-deps.sh ---\n'
DEPS="$LAUNCHER_DIR/m2tw-deps.sh"

if bash "$DEPS" check --json --profile host >"$TMP/check.json" 2>"$TMP/out"; then
    :
fi
if python3 - "$TMP/check.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["profile"] == "host"
assert isinstance(data["present"], list) and isinstance(data["missing"], list)
assert data["ok"] == (len(data["missing"]) == 0)
PY
then
    pass 'check --json (host profile) is a valid report'
else
    fail 'check --json (host profile) is a valid report'
fi

if bash "$DEPS" plan --json --profile host >"$TMP/plan-host.json" 2>"$TMP/out"; then
    :
fi
if json_plan "$TMP/plan-host.json" >/dev/null 2>&1; then
    pass 'plan --json (host profile) is a valid plan'
else
    fail 'plan --json (host profile) is a valid plan'
fi

if bash "$DEPS" check --json --profile gui >"$TMP/check-gui.json" 2>"$TMP/out" \
        && python3 - "$TMP/check-gui.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["profile"] == "gui"
assert data["ok"] == (len(data["missing"]) == 0)
PY
then
    pass 'check --json (gui profile) is a valid report'
else
    fail 'check --json (gui profile) is a valid report'
fi

# Restricted PATH: fake apt-get, almost every command "missing".
BIN="$TMP/minbin"
mkdir -p "$BIN"
ln -s "$(command -v awk)" "$BIN/awk"
APT_MARKER="$TMP/apt-called"
cat >"$BIN/apt-get" <<EOF
#!/bin/bash
printf 'called ' >>"$APT_MARKER"
printf 'Need to get 1,024 kB of archives.\n' >&2
printf 'After this operation, 4,096 kB of additional disk space will be used.\n' >&2
printf "'https://example.invalid/x.deb' x.deb 1048576 MD5Sum:0000\n"
exit 0
EOF
chmod +x "$BIN/apt-get"

restricted_deps() { ( export PATH="$BIN"; /bin/bash "$DEPS" "$@" ); }

restricted_deps check --json --profile host >"$TMP/check-missing.json" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 1 ]; then pass 'check --json exits 1 when required deps are missing'; else
    fail "check --json exit code for missing deps (got $rc)"
fi
if python3 - "$TMP/check-missing.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is False
assert len(data["missing"]) > 0
assert any(item["command"] == "git" for item in data["missing"])
assert any(item["packages"] == ["virtualbox"] for item in data["missing"])
for item in data["missing"]:
    assert item["required"] is True
PY
then
    pass 'check --json lists the missing required commands and packages'
else
    fail 'check --json lists the missing required commands and packages'
fi

restricted_deps plan --json --profile host >"$TMP/plan-missing.json" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 1 ]; then pass 'plan --json exits 1 when required deps are missing'; else
    fail "plan --json exit code for missing deps (got $rc)"
fi
if python3 - "$TMP/plan-missing.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is False and data["packages"]
assert data["source"] == "apt-get --print-uris"
assert data["download_bytes"] > 0 and data["install_bytes"] > 0
assert data["details"], "details"
assert all(item["download_bytes"] > 0 for item in data["details"]), "detail bytes"
assert "shared packages are counted once in the totals" in data["notes"]
PY
then
    pass 'plan --json parses the apt --print-uris sizes and per-item details'
else
    fail 'plan --json parses the apt --print-uris sizes and per-item details'
fi
if [ -s "$APT_MARKER" ]; then pass 'M2TW_APT_GET override is honoured'; else
    fail 'M2TW_APT_GET override is honoured'
fi

( export PATH="$BIN" M2TW_APT_GET="$TMP/no-such-apt"; \
  /bin/bash "$DEPS" plan --json --profile host >"$TMP/plan-noapt.json" 2>"$TMP/out" )
if python3 - "$TMP/plan-noapt.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["source"] == "unavailable"
assert data["download_bytes"] == 0 and data["install_bytes"] == 0
assert data["notes"]
PY
then
    pass 'plan --json reports "unavailable" when apt cannot run'
else
    fail 'plan --json reports "unavailable" when apt cannot run'
fi

( export PATH="$BIN" M2TW_APT_GET="$BIN/apt-get"; \
  /bin/bash "$DEPS" install --yes --profile host >"$TMP/install-out" 2>&1 )
rc=$?
if [ "$rc" -eq 3 ] && grep -q 'cannot elevate' "$TMP/install-out" \
        && grep -q 'install -y --no-install-recommends' "$TMP/install-out"; then
    pass 'install exits 3 with the exact command when it cannot elevate'
else
    fail "install exits 3 with the exact command when it cannot elevate (rc $rc)"
fi

# ===========================================================================
# 4. m2tw-latest-build: argument validation (before any network/state access)
# ===========================================================================
printf '\n--- m2tw-latest-build argument validation ---\n'
L="$LAUNCHER_DIR/m2tw-latest-build"
launcher() { HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state" \
             M2TW_NOTIFY=0 bash "$L" "$@"; }

expect_rc '--help exits 0' 0 launcher --help
expect_grep '--help documents --branches' '--branches' "$TMP/out"
expect_grep '--help documents --repo-url' '--repo-url' "$TMP/out"
expect_grep '--help documents the five build configurations' 'M2TW_CONFIG accepts Fast, Debug, Release, Bench or Retail' "$TMP/out"
expect_grep '--help documents the Fast/Bench native zip packager' 'native zip packager' "$TMP/out"
expect_rc '--repo-url without a value is rejected' 2 launcher --repo-url
expect_rc 'invalid branch name is rejected' 2 launcher --branches 'bad..branch'
expect_rc 'invalid M2TW_INSTALL_MISSING is rejected' 2 \
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state" \
        M2TW_INSTALL_MISSING=maybe M2TW_NOTIFY=0 bash "$L"
expect_rc 'invalid M2TW_INSTALL_MODE is rejected' 2 \
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state" \
        M2TW_INSTALL_MODE=rsync M2TW_NOTIFY=0 bash "$L"
expect_rc 'retention 0 is rejected' 2 \
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state" \
        M2TW_RETENTION_PER_BRANCH=0 M2TW_NOTIFY=0 bash "$L"

# --- v0.0013 configuration matrix -----------------------------------------
# --json without --space-plan exits 2 *after* all argument validation, so it is a
# safe way to prove a config value is accepted (and to read the validation error
# for the rejected ones) without touching the network or the state directory.
config_validation() { # CONFIG -> runs validation-only, output goes to $TMP/out
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state" \
        M2TW_CONFIG="$1" M2TW_NOTIFY=0 bash "$L" --json >"$TMP/out" 2>&1
}
for cfg in Fast Debug Release Bench Retail; do
    config_validation "$cfg"
    rc=$?
    if [ "$rc" -eq 2 ] && ! grep -q 'invalid M2TW_CONFIG\|unsupported M2TW_CONFIG' "$TMP/out"; then
        pass "M2TW_CONFIG=$cfg is accepted"
    else
        fail "M2TW_CONFIG=$cfg is accepted (rc $rc, output: $(head -1 "$TMP/out"))"
    fi
done
for cfg in Debug-san Bench-clang Retail-clang; do
    config_validation "$cfg"
    rc=$?
    if [ "$rc" -eq 2 ] \
            && grep -q 'unsupported M2TW_CONFIG' "$TMP/out" \
            && grep -q 'clang configurations need ClangCL + clang vcpkg triplets' "$TMP/out" \
            && grep -q 'docs/HOW_COMPILE.md' "$TMP/out"; then
        pass "clang configuration $cfg is rejected with the clear message"
    else
        fail "clang configuration $cfg is rejected with the clear message (rc $rc)"
    fi
done
config_validation Fast2
rc=$?
if [ "$rc" -eq 2 ] && grep -q 'invalid M2TW_CONFIG: Fast2 (Fast|Debug|Release|Bench|Retail)' "$TMP/out"; then
    pass 'an unknown config is rejected with the supported list'
else
    fail "an unknown config is rejected with the supported list (rc $rc)"
fi
expect_grep 'env template documents the five configurations' 'Fast|Debug|Release|Bench|Retail' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep 'env template documents the Fast/Bench native zip packager' 'native zip packager' "$LAUNCHER_DIR/m2tw-latest-build.env"

# ===========================================================================
# 5. m2tw-latest-build: multi-branch loop with a local repo + fake pipeline
# ===========================================================================
printf '\n--- m2tw-latest-build multi-branch dry-run/build ---\n'
UP="$TMP/upstream"
PIPE="$TMP/pipeline"
ART="$TMP/artifacts"
ST="$TMP/state"
CL="$TMP/clones"
INST="$TMP/installs"
mkdir -p "$UP" "$PIPE/pipeline" "$ART" "$ST" "$CL" "$INST"

(
    cd "$UP" || exit 1
    git init -q -b main
    git config user.email tests@example.invalid
    git config user.name tests
    printf 'main\n' >main.txt
    git add -A && git commit -qm main
    git branch beta
    git checkout -q beta
    printf 'beta\n' >beta.txt
    git add -A && git commit -qm beta
    git checkout -q main
) >"$TMP/out" 2>&1
if [ -d "$UP/.git" ]; then pass 'test fixture: local upstream git repo'; else
    fail 'test fixture: local upstream git repo'
fi

cat >"$PIPE/pipeline/rex-build.sh" <<EOF
#!/usr/bin/env bash
branch=""
config=""
while [ "\$#" -gt 0 ]; do
    case "\$1" in
        --branch) branch=\$2; shift 2 ;;
        --config) config=\$2; shift 2 ;;
        *) shift ;;
    esac
done
printf 'REXBUILD branch=%s config=%s args=%s retb=%s retr=%s art=%s\n' "\$branch" "\$config" "\$*" \\
    "\${RETENTION_PER_BRANCH:-unset}" "\${RETENTION_RUNS:-unset}" \\
    "\${ARTIFACTS_ROOT:-unset}" >>"$TMP/build-record.log"
if [ -n "\${FAKE_FAIL_BRANCH:-}" ] && [ "\$branch" = "\$FAKE_FAIL_BRANCH" ]; then
    exit 7
fi
exit 0
EOF
printf '#!/usr/bin/env bash\nexit 0\n' >"$PIPE/pipeline/rex-import-source.sh"
cat >"$PIPE/pipeline/rex-install-build.sh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = detect ]; then
    echo '{"schema":1,"steam_libraries":[],"games":{"rex":{"candidates":[]},"m2ex":{"candidates":[]}}}'
    exit 0
fi
printf 'INSTALL art=%s %s\n' "\${ARTIFACTS_ROOT:-unset}" "\$*" >>"$TMP/install-record.log"
exit 0
EOF
chmod +x "$PIPE/pipeline/"*.sh
# A deliberately different config.env default: the launcher must export its own
# M2TW_ARTIFACTS_ROOT to the pipeline/installer as ARTIFACTS_ROOT.
printf 'ARTIFACTS_ROOT=%s\nVM_NAME=nonexistent-test-vm\n' "$TMP/artifacts-default" \
    >"$PIPE/pipeline/config.env"

LAUNCHER_ENV=(
    HOME="$FAKE_HOME"
    M2TW_REPO_URL="file://$UP"
    M2TW_PIPELINE_DIR="$PIPE"
    M2TW_CLONES_DIR="$CL"
    M2TW_ARTIFACTS_ROOT="$ART"
    M2TW_STATE_DIR="$ST"
    M2TW_CONFIG_FILE=/dev/null
    M2TW_MIN_FREE_GIB=0
    M2TW_NOTIFY=0
    M2TW_STOP_VM=0
    M2TW_VM_NAME=nonexistent-test-vm
    M2TW_BRANCHES="main beta"
)
run_launcher() {
    env "${LAUNCHER_ENV[@]}" "$@" bash "$L" "${EXTRA_ARGS[@]}"
}
EXTRA_ARGS=(--dry-run --no-wait)
run_launcher >"$TMP/dryrun.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass 'multi-branch --dry-run exits 0'; else
    fail "multi-branch --dry-run exits 0 (got $rc)"
fi
expect_grep '--dry-run summary covers both branches' 'DRY-RUN SUMMARY — 2 branch(es)' "$TMP/dryrun.log"
expect_grep '--dry-run reports branch main' 'main  *dry-run' "$TMP/dryrun.log"
expect_grep '--dry-run reports branch beta' 'beta  *dry-run' "$TMP/dryrun.log"
expect_grep '--dry-run checkouts the main mirror' 'm2tw-main' "$TMP/dryrun.log"
expect_grep '--dry-run checkouts the beta mirror' 'm2tw-beta' "$TMP/dryrun.log"
if [ -f "$TMP/build-record.log" ]; then fail '--dry-run does not run the pipeline'; else
    pass '--dry-run does not run the pipeline'
fi

EXTRA_ARGS=(--no-wait)
run_launcher M2TW_RETENTION_PER_BRANCH=3 M2TW_RETENTION_RUNS=2 \
    M2TW_INSTALL_AFTER_BUILD=1 M2TW_INSTALL_ROOT="$INST" >"$TMP/build.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass 'multi-branch build exits 0'; else
    fail "multi-branch build exits 0 (got $rc)"
fi
expect_grep 'build summary counts both branches built' 'built 2, up-to-date 0' "$TMP/build.log"
if [ "$(wc -l <"$TMP/build-record.log" 2>/dev/null || echo 0)" -eq 2 ]; then
    pass 'pipeline ran once per branch'
else
    fail 'pipeline ran once per branch'
fi
expect_grep 'RETENTION_PER_BRANCH exported to the pipeline' 'retb=3' "$TMP/build-record.log"
expect_grep 'RETENTION_RUNS exported to the pipeline' 'retr=2' "$TMP/build-record.log"
expect_grep 'ARTIFACTS_ROOT exported to the pipeline' "art=$ART" "$TMP/build-record.log"
expect_grep 'the default config is passed to the pipeline' 'config=Release' "$TMP/build-record.log"
expect_grep 'post-build install called for rex' 'INSTALL art=.* install --game rex' "$TMP/install-record.log"
expect_grep 'post-build install called for m2ex' 'INSTALL art=.* install --game m2ex' "$TMP/install-record.log"
expect_grep 'ARTIFACTS_ROOT exported to the installer' "art=$ART" "$TMP/install-record.log"

# Publish both branches' current commits, then a second run must skip them.
publish_branch() { # BRANCH
    local slug=${1//\//_} sha run
    sha=$(git -C "$CL/m2tw-$slug" rev-parse HEAD) || return 1
    run="$ART/runs/test-$slug"
    mkdir -p "$run"
    printf 'x' >"$run/fake.7z"
    cat >"$run/manifest.json" <<EOF
{"run_id":"test-$slug","source":{"commit":"$sha","branch":"$1"},
 "request":{"config":"Release","target":"all"},"build":{"config":"Release","target":"all","build_started":"test"},
 "published_utc":"test","artifacts":[{"name":"fake.7z","size":1}]}
EOF
    mkdir -p "$ART/branches"
    ln -sfn "../runs/test-$slug" "$ART/branches/$slug"
}
publish_branch main
publish_branch beta
run_launcher >"$TMP/skip.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass 'second build run exits 0 when everything is published'; else
    fail "second build run exits 0 when everything is published (got $rc)"
fi
expect_grep 'already-published branches are skipped' 'built 0, up-to-date 2' "$TMP/skip.log"
if [ "$(wc -l <"$TMP/build-record.log")" -eq 2 ]; then
    pass 'published branches did not rebuild'
else
    fail 'published branches did not rebuild'
fi

# --status covers every configured branch without touching a mirror.
EXTRA_ARGS=(--status --no-wait)
run_launcher >"$TMP/status.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass '--status exits 0 for readable branches'; else
    fail "--status exits 0 for readable branches (got $rc)"
fi
expect_grep '--status summary covers both branches' 'STATUS SUMMARY — 2 branch(es)' "$TMP/status.log"
expect_grep '--status reports branch main as checked' 'main  *checked' "$TMP/status.log"
expect_grep '--status reports an already published branch' 'UP TO DATE' "$TMP/status.log"

# A missing branch is reported per branch; the other branch is still checked.
EXTRA_ARGS=(--status --branches "main no-such-branch" --no-wait)
run_launcher >"$TMP/status-fail.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then pass '--status with a missing branch exits 4'; else
    fail "--status with a missing branch exits 4 (got $rc)"
fi
expect_grep '--status keeps checking the other branch' 'main  *checked' "$TMP/status-fail.log"
expect_grep '--status reports the missing branch' 'no-such-branch  *FAILED  *exit 4' "$TMP/status-fail.log"

# A failing branch stops the loop, is reported, and the exit code is non-zero.
EXTRA_ARGS=(--force --no-wait)
run_launcher FAKE_FAIL_BRANCH=beta >"$TMP/fail.log" 2>&1
rc=$?
if [ "$rc" -eq 7 ]; then pass 'a failing branch decides the exit code (7)'; else
    fail "a failing branch decides the exit code (got $rc)"
fi
expect_grep 'failure is reported in the summary' 'beta  *FAILED  *exit 7' "$TMP/fail.log"
expect_grep 'successful branch is still counted' 'built 1, up-to-date 0, failed/not attempted 1' "$TMP/fail.log"

# --branch wins over M2TW_BRANCHES and builds only that branch.
SINGLE_CL="$TMP/clones-single"
EXTRA_ARGS=(--branch main --dry-run --no-wait)
run_launcher M2TW_CLONES_DIR="$SINGLE_CL" >"$TMP/single.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass '--branch single-branch mode exits 0'; else
    fail "--branch single-branch mode exits 0 (got $rc)"
fi
if [ -d "$SINGLE_CL/m2tw-main" ] && [ ! -e "$SINGLE_CL/m2tw-beta" ]; then
    pass '--branch fetched only the requested branch'
else
    fail '--branch fetched only the requested branch'
fi
expect_no_grep 'single-branch mode prints no aggregate summary' 'DRY-RUN SUMMARY' "$TMP/single.log"

# v0.0013: Fast/Bench are passed through truthfully (no fake mapping) and the
# banner explains the native zip packager.
EXTRA_ARGS=(--force --no-wait)
run_launcher M2TW_CONFIG=Fast >"$TMP/build-fast.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass 'M2TW_CONFIG=Fast build exits 0'; else
    fail "M2TW_CONFIG=Fast build exits 0 (got $rc)"
fi
expect_grep 'Fast is passed to the pipeline as --config Fast' 'config=Fast' "$TMP/build-record.log"
expect_grep 'the Fast banner names the native zip packager' 'native zip packager (<GAME>-Fast.zip)' "$TMP/build-fast.log"
if grep -q 'config=Release' "$TMP/build-fast.log" 2>/dev/null; then
    fail 'Fast is not silently mapped to Release'
else
    pass 'Fast is not silently mapped to Release'
fi
EXTRA_ARGS=(--force --no-wait)
run_launcher M2TW_CONFIG=Bench >"$TMP/build-bench.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass 'M2TW_CONFIG=Bench build exits 0'; else
    fail "M2TW_CONFIG=Bench build exits 0 (got $rc)"
fi
expect_grep 'Bench is passed to the pipeline as --config Bench' 'config=Bench' "$TMP/build-record.log"
expect_grep 'the Bench banner names the native zip packager' 'native zip packager (<GAME>-Bench.zip)' "$TMP/build-bench.log"

# --- post-build install prompt (M2TW_INSTALL_PROMPT) ------------------------
# A fake zenity records the question; its exit code decides install or skip.
PROMPT_BIN="$TMP/fakebin"
mkdir -p "$PROMPT_BIN"
cat >"$PROMPT_BIN/zenity" <<EOF
#!/usr/bin/env bash
printf 'ZENITY %s\n' "\$*" >>"$TMP/install-record.log"
exit "\${FAKE_ZENITY_RC:-0}"
EOF
chmod +x "$PROMPT_BIN/zenity"

PROMPT_INSTALL_ENV=(
    M2TW_INSTALL_AFTER_BUILD=1
    M2TW_INSTALL_PROMPT=1
    M2TW_INSTALL_MODE=inplace
    M2TW_REX_GAME_DIR="$TMP/prompt-game-rex"
    M2TW_M2EX_GAME_DIR="$TMP/prompt-game-m2ex"
)

: >"$TMP/install-record.log"
EXTRA_ARGS=(--branch main --force --no-wait)
run_launcher PATH="$PROMPT_BIN:$PATH" FAKE_ZENITY_RC=0 DISPLAY=:0 "${PROMPT_INSTALL_ENV[@]}" \
    >"$TMP/prompt-yes.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass 'install prompt: yes run exits 0'; else
    fail "install prompt: yes run exits 0 (got $rc)"
fi
expect_grep 'install prompt: a dialog is shown first' 'ZENITY --question' "$TMP/install-record.log"
expect_grep 'install prompt: the dialog names the target folder' 'prompt-game-rex' "$TMP/install-record.log"
expect_grep 'install prompt: yes installs rex' 'INSTALL art=.* install --game rex' "$TMP/install-record.log"
expect_grep 'install prompt: yes installs m2ex' 'INSTALL art=.* install --game m2ex' "$TMP/install-record.log"

: >"$TMP/install-record.log"
run_launcher PATH="$PROMPT_BIN:$PATH" FAKE_ZENITY_RC=1 DISPLAY=:0 "${PROMPT_INSTALL_ENV[@]}" \
    >"$TMP/prompt-no.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass 'install prompt: no run exits 0'; else
    fail "install prompt: no run exits 0 (got $rc)"
fi
expect_grep 'install prompt: declining still shows the dialog' 'ZENITY --question' "$TMP/install-record.log"
expect_no_grep 'install prompt: declining runs no installer' 'INSTALL art=' "$TMP/install-record.log"
expect_grep 'install prompt: declining is reported' 'post-build install skipped' "$TMP/prompt-no.log"

EXTRA_ARGS=(--dry-run --no-wait)
run_launcher M2TW_INSTALL_PROMPT=maybe >"$TMP/prompt-invalid.log" 2>&1
rc=$?
if [ "$rc" -eq 2 ]; then pass 'install prompt: an invalid M2TW_INSTALL_PROMPT is rejected'; else
    fail "install prompt: an invalid M2TW_INSTALL_PROMPT is rejected (got $rc)"
fi
expect_grep 'install prompt: the invalid value is named' 'invalid M2TW_INSTALL_PROMPT' "$TMP/prompt-invalid.log"

# ===========================================================================
# 6. m2tw-latest-build: dependency preflight integration (fake m2tw-deps.sh)
# ===========================================================================
printf '\n--- dependency preflight integration ---\n'
DEPS_REPO="$TMP/repo-deps"
DEPS_STATE="$TMP/deps-installed"
mkdir -p "$DEPS_REPO/launcher"
cp "$L" "$DEPS_REPO/launcher/m2tw-latest-build"
cat >"$DEPS_REPO/launcher/m2tw-deps.sh" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
    check)
        if [ -f "$DEPS_STATE" ]; then
            printf '%s\n' '{"schema":1,"profile":"host","ok":true,"present":["git"],"missing":[],"missing_optional":[]}'
            exit 0
        fi
        printf '%s\n' '{"schema":1,"profile":"host","ok":false,"present":[],"missing":[{"command":"git","packages":["git"],"required":true,"reason":"test dependency"}],"missing_optional":[]}'
        exit 1
        ;;
    plan)
        printf 'fake dependency plan: git 1 KiB download / 2 KiB installed\n'
        exit 1
        ;;
    install)
        : >"$DEPS_STATE"
        printf 'fake install called\n'
        exit 0
        ;;
esac
exit 0
EOF
chmod +x "$DEPS_REPO/launcher/m2tw-deps.sh"

DEPS_ENV=(
    HOME="$FAKE_HOME"
    M2TW_REPO_URL="file://$UP"
    M2TW_PIPELINE_DIR="$PIPE"
    M2TW_CLONES_DIR="$CL"
    M2TW_ARTIFACTS_ROOT="$ART"
    M2TW_STATE_DIR="$ST"
    M2TW_CONFIG_FILE=/dev/null
    M2TW_MIN_FREE_GIB=0
    M2TW_NOTIFY=0
    M2TW_STOP_VM=0
    M2TW_VM_NAME=nonexistent-test-vm
    M2TW_BRANCHES=main
)
DEP_L="$DEPS_REPO/launcher/m2tw-latest-build"

rm -f "$DEPS_STATE"
env "${DEPS_ENV[@]}" M2TW_INSTALL_MISSING=no bash "$DEP_L" --force --no-wait >"$TMP/dep-no.log" 2>&1
rc=$?
if [ "$rc" -eq 3 ]; then pass 'M2TW_INSTALL_MISSING=no stops with exit 3'; else
    fail "M2TW_INSTALL_MISSING=no stops with exit 3 (got $rc)"
fi
expect_grep 'missing deps are named before stopping' 'missing required host dependencies: git' "$TMP/dep-no.log"
expect_grep 'the install hint is printed' 'm2tw-deps.sh install --yes --profile host' "$TMP/dep-no.log"

rm -f "$DEPS_STATE"
env "${DEPS_ENV[@]}" M2TW_INSTALL_MISSING=yes bash "$DEP_L" --force --no-wait >"$TMP/dep-yes.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass 'M2TW_INSTALL_MISSING=yes installs and continues (exit 0)'; else
    fail "M2TW_INSTALL_MISSING=yes installs and continues (got $rc)"
fi
expect_grep 'the fake dependency install ran' 'fake install called' "$TMP/dep-yes.log"
expect_grep 'the launcher re-checks and continues' 'dependencies installed; continuing' "$TMP/dep-yes.log"

rm -f "$DEPS_STATE"
env "${DEPS_ENV[@]}" M2TW_INSTALL_MISSING=prompt bash "$DEP_L" --force --no-wait </dev/null >"$TMP/dep-prompt.log" 2>&1
rc=$?
if [ "$rc" -eq 3 ]; then pass 'prompt mode without a terminal stops with exit 3'; else
    fail "prompt mode without a terminal stops with exit 3 (got $rc)"
fi
expect_grep 'prompt fallback explains the non-interactive case' 'Not running in a terminal' "$TMP/dep-prompt.log"

# ===========================================================================
# 7. m2tw-latest-build --space-plan (v0.0005 free-space budget)
# ===========================================================================
printf '\n--- space plan ---\n'
SPACE_ROOT="$TMP/space"
SPACE_CL="$SPACE_ROOT/clones"
SPACE_ART="$SPACE_ROOT/artifacts"
SPACE_STATE="$SPACE_ROOT/state"
mkdir -p "$SPACE_CL" "$SPACE_ART"
SPACE_ENV=(
    HOME="$FAKE_HOME"
    M2TW_CONFIG_FILE=/dev/null
    M2TW_STATE_DIR="$SPACE_STATE"
    M2TW_NOTIFY=0
    M2TW_CLONES_DIR="$SPACE_CL"
    M2TW_ARTIFACTS_ROOT="$SPACE_ART"
    M2TW_BRANCHES=main
    M2TW_MIN_FREE_GIB=0
    M2TW_EST_SOURCE_GB=0.01
    M2TW_EST_PACKAGE_MULTIPLIER=2.5
    M2TW_EST_TEMP_GB=1
    M2TW_EST_GUEST_GB=20
)
SPACE_ARGS=()
space_launcher() { env "${SPACE_ENV[@]}" "$@" bash "$L" "${SPACE_ARGS[@]}"; }

# Sufficient plan: validate the exact JSON schema and semantics.
SPACE_ARGS=(--space-plan --json)
space_launcher >"$TMP/space-ok.json" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 0 ]; then pass '--space-plan --json exits 0 when space is sufficient'; else
    fail "--space-plan --json exits 0 when space is sufficient (got $rc)"
fi
if python3 - "$TMP/space-ok.json" 0 >"$TMP/out" 2>&1 <<'PYEOF'
import json
import sys

path, reserve = sys.argv[1], int(sys.argv[2])
data = json.load(open(path, encoding="utf-8"))
assert set(data) == {"schema", "ok", "branches", "items", "required_host_bytes",
                     "guest", "notes"}, sorted(data)
assert data["schema"] == 1
assert data["ok"] is True
assert data["branches"] == ["main"]
items = data["items"]
assert [item["name"] for item in items] == ["dependencies", "source:main", "artifacts"]
for item in items:
    assert set(item) == {"name", "kind", "path", "required_bytes",
                         "available_bytes", "free_after_bytes", "ok"}, sorted(item)
    assert item["kind"] == "host"
    assert isinstance(item["path"], str) and item["path"]
    for key in ("required_bytes", "available_bytes", "free_after_bytes"):
        assert isinstance(item[key], int), key
    assert item["required_bytes"] >= 0
    assert item["available_bytes"] > 0
    assert item["free_after_bytes"] == item["available_bytes"] - item["required_bytes"]
    assert item["ok"] is (item["free_after_bytes"] >= reserve)
assert isinstance(data["required_host_bytes"], int)
assert data["required_host_bytes"] == sum(item["required_bytes"] for item in items)
guest = data["guest"]
assert set(guest) == {"estimated_required_bytes", "available_bytes", "ok", "note"}, sorted(guest)
assert guest["estimated_required_bytes"] == 20 * 1024 ** 3
assert guest["available_bytes"] is None
assert guest["ok"] is None
assert isinstance(guest["note"], str) and guest["note"]
assert isinstance(data["notes"], list) and data["notes"]
assert all(isinstance(note, str) and note for note in data["notes"])
assert any(note.startswith("dependencies:") for note in data["notes"])
assert any(note.startswith("guest:") for note in data["notes"])
PYEOF
then
    pass '--space-plan --json matches the documented schema and semantics'
else
    fail '--space-plan --json matches the documented schema and semantics'
fi
if [ -e "$SPACE_STATE" ]; then
    fail '--space-plan does not create the launcher state directory'
else
    pass '--space-plan does not create the launcher state directory'
fi

# Human output ends with SPACE OK.
SPACE_ARGS=(--space-plan)
space_launcher >"$TMP/space-ok.txt" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 0 ] && [ "$(tail -n 1 "$TMP/space-ok.txt")" = 'SPACE OK' ]; then
    pass '--space-plan human output ends with SPACE OK'
else
    fail "--space-plan human output ends with SPACE OK (rc $rc)"
fi
expect_grep 'human table names the plan components' 'source:main' "$TMP/space-ok.txt"

# v0.0013: --space-plan accepts the two development configs and reports them.
for cfg in Fast Bench; do
    SPACE_ARGS=(--space-plan)
    space_launcher M2TW_CONFIG="$cfg" >"$TMP/space-$cfg.txt" 2>"$TMP/out"
    rc=$?
    if [ "$rc" -eq 0 ] && grep -q "space plan — config $cfg" "$TMP/space-$cfg.txt" \
            && [ "$(tail -n 1 "$TMP/space-$cfg.txt")" = 'SPACE OK' ]; then
        pass "M2TW_CONFIG=$cfg works with --space-plan"
    else
        fail "M2TW_CONFIG=$cfg works with --space-plan (rc $rc)"
    fi
done

# Forced-insufficient plan via the estimate overrides (no mirror: estimate used).
SPACE_ARGS=(--space-plan --json)
space_launcher M2TW_EST_SOURCE_GB=999999 >"$TMP/space-bad.json" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 1 ]; then pass '--space-plan exits 1 when it theoretically does not fit'; else
    fail "--space-plan exits 1 when it theoretically does not fit (got $rc)"
fi
if python3 - "$TMP/space-bad.json" >"$TMP/out" 2>&1 <<'PYEOF'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is False
source = [item for item in data["items"] if item["name"] == "source:main"][0]
assert source["ok"] is False
assert data["required_host_bytes"] > 0
PYEOF
then
    pass 'forced-insufficient JSON reports ok=false and the offending item'
else
    fail 'forced-insufficient JSON reports ok=false and the offending item'
fi
SPACE_ARGS=(--space-plan)
space_launcher M2TW_EST_SOURCE_GB=999999 >"$TMP/space-bad.txt" 2>&1
rc=$?
if [ "$rc" -eq 1 ] && grep -q 'WARNING: theoretically not enough free space: short by ' "$TMP/space-bad.txt"; then
    pass 'forced-insufficient human output warns with the shortfall'
else
    fail "forced-insufficient human output warns with the shortfall (rc $rc)"
fi
expect_grep 'the shortfall names the offending item' 'source:main' "$TMP/space-bad.txt"

# Previous matching result.json sizes feed the artifacts estimate.
SPACE_ART_HISTORY="$SPACE_ROOT/artifacts-history"
mkdir -p "$SPACE_ART_HISTORY/runs/20260101T000000Z-test" \
         "$SPACE_ART_HISTORY/runs/20260102T000000Z-retail"
cat >"$SPACE_ART_HISTORY/runs/20260101T000000Z-test/result.json" <<'JSON_EOF'
{"schema":1,"run_id":"20260101T000000Z-test","status":"success","config":"Release","target":"all","artifacts":[{"name":"REX.7z","game":"REX","size":1000000},{"name":"M2EX.7z","game":"M2EX","size":3000000}]}
JSON_EOF
cat >"$SPACE_ART_HISTORY/runs/20260102T000000Z-retail/result.json" <<'JSON_EOF'
{"schema":1,"run_id":"20260102T000000Z-retail","status":"success","config":"Retail","target":"all","artifacts":[{"name":"REX.7z","game":"REX","size":9999999999}]}
JSON_EOF
SPACE_ARGS=(--space-plan --json)
space_launcher M2TW_ARTIFACTS_ROOT="$SPACE_ART_HISTORY" >"$TMP/space-history.json" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 0 ] && python3 - "$TMP/space-history.json" >"$TMP/out" 2>&1 <<'PYEOF'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
artifacts = [item for item in data["items"] if item["name"] == "artifacts"][0]
expected = int((1000000 + 3000000) * 2.5) + 1024 ** 3
assert artifacts["required_bytes"] == expected, (artifacts["required_bytes"], expected)
assert any("20260101T000000Z-test" in note for note in data["notes"]), data["notes"]
assert not any("20260102T000000Z-retail" in note for note in data["notes"])
PYEOF
then
    pass 'artifacts estimate uses the newest matching config result.json sizes'
else
    fail "artifacts estimate uses the newest matching config result.json sizes (rc $rc)"
fi

# An existing mirror contributes du + 15% headroom (minimum 256 MiB).
SPACE_CL_MIRROR="$SPACE_ROOT/clones-mirror"
mkdir -p "$SPACE_CL_MIRROR/m2tw-main"
printf 'x' >"$SPACE_CL_MIRROR/m2tw-main/tiny-file"
SPACE_ARGS=(--space-plan --json)
space_launcher M2TW_CLONES_DIR="$SPACE_CL_MIRROR" >"$TMP/space-mirror.json" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 0 ] && python3 - "$TMP/space-mirror.json" >"$TMP/out" 2>&1 <<'PYEOF'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
source = [item for item in data["items"] if item["name"] == "source:main"][0]
assert source["required_bytes"] == 256 * 1024 ** 2, source
assert any("existing mirror footprint" in note for note in data["notes"])
PYEOF
then
    pass 'source estimate uses the existing mirror footprint with 15% headroom'
else
    fail "source estimate uses the existing mirror footprint with 15% headroom (rc $rc)"
fi

# Guest comparison when the free space is supplied.
SPACE_ARGS=(--space-plan --json)
space_launcher M2TW_GUEST_FREE_GB=1 >"$TMP/space-guest.json" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 1 ] && python3 - "$TMP/space-guest.json" >"$TMP/out" 2>&1 <<'PYEOF'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is False
assert data["guest"]["ok"] is False
assert data["guest"]["available_bytes"] == 1024 ** 3
PYEOF
then
    pass 'M2TW_GUEST_FREE_GB makes the guest comparison fail the plan'
else
    fail "M2TW_GUEST_FREE_GB makes the guest comparison fail the plan (rc $rc)"
fi

# Build-mode preflight refuses before fetching/building.
BEFORE=$( [ -f "$TMP/build-record.log" ] && awk 'END { print NR }' "$TMP/build-record.log" || echo 0 )
EXTRA_ARGS=(--no-wait)
run_launcher M2TW_EST_PACKAGE_MULTIPLIER=1000000 >"$TMP/space-refuse.log" 2>&1
rc=$?
if [ "$rc" -eq 3 ]; then pass 'build preflight refuses when the space plan is not ok (exit 3)'; else
    fail "build preflight refuses when the space plan is not ok (got $rc)"
fi
expect_grep 'the refusal reports the shortfall' 'not enough free space to build: short by' "$TMP/space-refuse.log"
expect_grep 'the refusal mentions the filesystem' ' on /' "$TMP/space-refuse.log"
expect_grep 'the refusal shows the bypass setting' 'M2TW_SPACE_CHECK=0' "$TMP/space-refuse.log"
AFTER=$( [ -f "$TMP/build-record.log" ] && awk 'END { print NR }' "$TMP/build-record.log" || echo 0 )
if [ "$BEFORE" -eq "$AFTER" ]; then
    pass 'refused build fetched/built nothing'
else
    fail "refused build fetched/built nothing (records $BEFORE -> $AFTER)"
fi

# M2TW_SPACE_CHECK=0 bypasses the preflight and the build proceeds.
EXTRA_ARGS=(--force --no-wait)
run_launcher M2TW_EST_PACKAGE_MULTIPLIER=1000000 M2TW_SPACE_CHECK=0 \
    >"$TMP/space-bypass.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass 'M2TW_SPACE_CHECK=0 bypasses the space preflight'; else
    fail "M2TW_SPACE_CHECK=0 bypasses the space preflight (got $rc)"
fi
AFTER2=$( [ -f "$TMP/build-record.log" ] && awk 'END { print NR }' "$TMP/build-record.log" || echo 0 )
if [ "$AFTER2" -eq $((AFTER + 2)) ]; then
    pass 'bypassed build ran the pipeline for both branches'
else
    fail "bypassed build ran the pipeline for both branches ($AFTER -> $AFTER2)"
fi
expect_no_grep 'bypassed build does not print the space warning' \
    'theoretically not enough free space' "$TMP/space-bypass.log"

# --dry-run prints the space plan and continues.
EXTRA_ARGS=(--dry-run --no-wait)
run_launcher >"$TMP/space-dryrun.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass '--dry-run still exits 0 with the space plan'; else
    fail "--dry-run still exits 0 with the space plan (got $rc)"
fi
expect_grep '--dry-run prints the space plan' 'space plan — config Release' "$TMP/space-dryrun.log"
expect_grep '--dry-run space plan ends with SPACE OK' '^SPACE OK$' "$TMP/space-dryrun.log"
expect_grep '--dry-run space plan covers every branch' 'source:beta' "$TMP/space-dryrun.log"

# Dependencies component from a fake m2tw-deps.sh CLI (missing required tools).
SPACE_DEPS_REPO="$TMP/repo-space-deps"
mkdir -p "$SPACE_DEPS_REPO/launcher"
cp "$L" "$SPACE_DEPS_REPO/launcher/m2tw-latest-build"
cat >"$SPACE_DEPS_REPO/launcher/m2tw-deps.sh" <<'SCRIPT_EOF'
#!/usr/bin/env bash
if [ "${1:-}" = plan ]; then
    printf '%s\n' '{"schema":1,"profile":"host","ok":false,"present":[],"missing":[{"command":"git","packages":["git"],"required":true,"reason":"test"}],"missing_optional":[],"packages":["git"],"download_bytes":1000000,"install_bytes":2000000,"source":"apt-get --print-uris","details":[],"notes":[]}'
    exit 1
fi
exit 0
SCRIPT_EOF
chmod +x "$SPACE_DEPS_REPO/launcher/m2tw-deps.sh"
env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/space-deps-state" \
    M2TW_NOTIFY=0 M2TW_CLONES_DIR="$SPACE_ROOT/clones-deps" \
    M2TW_ARTIFACTS_ROOT="$SPACE_ROOT/artifacts-deps" M2TW_BRANCHES=main \
    M2TW_MIN_FREE_GIB=0 M2TW_EST_SOURCE_GB=0.01 M2TW_PIPELINE_DIR="$TMP/no-pipeline" \
    bash "$SPACE_DEPS_REPO/launcher/m2tw-latest-build" --space-plan --json \
    >"$TMP/space-deps.json" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 0 ] && python3 - "$TMP/space-deps.json" >"$TMP/out" 2>&1 <<'PYEOF'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is True
dependencies = [item for item in data["items"] if item["name"] == "dependencies"][0]
assert dependencies["required_bytes"] == 3000000, dependencies
assert any("1 missing host command" in note for note in data["notes"]), data["notes"]
PYEOF
then
    pass 'the dependencies component uses m2tw-deps.sh plan --json'
else
    fail "the dependencies component uses m2tw-deps.sh plan --json (rc $rc)"
fi

# --json is only accepted together with --space-plan.
expect_rc '--json without --space-plan is rejected' 2 launcher --json

# ===========================================================================
# 8. tool version (v0.0015): VERSION file, git describe fallback, --version,
#    startup banner and install.sh version output
# ===========================================================================
printf '\n--- tool version ---\n'
VTOOL="$TMP/tool-version"
mkdir -p "$VTOOL"
printf 'v9.9.9-test\n' >"$VTOOL/VERSION"
ver_launcher() {
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/ver-state" \
        M2TW_PIPELINE_DIR="$VTOOL" M2TW_NOTIFY=0 bash "$L" "$@"
}
expect_rc '--version exits 0' 0 ver_launcher --version
expect_grep '--version prints the name and the VERSION file value' \
    '^m2tw-latest-build v9.9.9-test$' "$TMP/out"
expect_rc '--help exits 0 with a version footer' 0 ver_launcher --help
expect_grep '--help footer prints the tool version' 'm2tw-latest-build v9.9.9-test' "$TMP/out"
expect_grep '--help documents --check-github' 'check-github' "$TMP/out"
expect_grep '--help documents --version' 'print the tool version' "$TMP/out"

VREPO="$TMP/version-git"
mkdir -p "$VREPO"
(
    cd "$VREPO" || exit 1
    git init -q
    git config user.email tests@example.invalid
    git config user.name tests
    printf 'x\n' >x.txt
    git add -A && git commit -qm init
    git tag v7.7.7
) >"$TMP/out" 2>&1
if [ -d "$VREPO/.git" ]; then
    pass 'test fixture: tagged git repo for the version fallback'
else
    fail 'test fixture: tagged git repo for the version fallback'
fi
env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/ver-state" \
    M2TW_PIPELINE_DIR="$VREPO" M2TW_NOTIFY=0 bash "$L" --version >"$TMP/out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'm2tw-latest-build v7.7.7' "$TMP/out"; then
    pass 'version falls back to git describe when VERSION is missing'
else
    fail "version falls back to git describe when VERSION is missing (rc $rc)"
fi

mkdir -p "$TMP/version-none"
env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/ver-state" \
    M2TW_PIPELINE_DIR="$TMP/version-none" M2TW_NOTIFY=0 bash "$L" --version \
    >"$TMP/out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'm2tw-latest-build unknown' "$TMP/out"; then
    pass 'version is "unknown" when VERSION and git describe are unavailable'
else
    fail "version is \"unknown\" when VERSION and git describe are unavailable (rc $rc)"
fi

# The startup banner shows the same version (with a fake tool tree + a copy of
# the existing fake pipeline, so the run itself stays local and temp-only).
VER_PIPE="$TMP/version-pipeline"
VER_CL="$TMP/version-clones"
mkdir -p "$VER_PIPE/pipeline" "$VER_CL"
cp -a "$PIPE/pipeline/." "$VER_PIPE/pipeline/"
printf 'v9.9.9-test\n' >"$VER_PIPE/VERSION"
env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_REPO_URL="file://$UP" \
    M2TW_PIPELINE_DIR="$VER_PIPE" M2TW_CLONES_DIR="$VER_CL" \
    M2TW_ARTIFACTS_ROOT="$ART" M2TW_STATE_DIR="$TMP/version-banner-state" \
    M2TW_MIN_FREE_GIB=0 M2TW_NOTIFY=0 M2TW_STOP_VM=0 \
    M2TW_VM_NAME=nonexistent-test-vm M2TW_SPACE_CHECK=0 M2TW_BRANCHES=main \
    bash "$L" --dry-run --no-wait >"$TMP/version-banner.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'startup banner run (--dry-run) exits 0'
else
    fail "startup banner run (--dry-run) exits 0 (got $rc)"
fi
expect_grep 'the startup banner shows the tool version' \
    'M2TW Auto-Build v9.9.9-test' "$TMP/version-banner.log"
expect_grep 'the startup banner still names the mode' \
    'fetch + validate (no build)' "$TMP/version-banner.log"

# launcher/install.sh reports the same version.
printf 'v9.9.9-test\n' >"$FAKE_REPO/VERSION"
expect_rc 'install.sh installs with a repo VERSION file' 0 run_install
expect_grep 'install.sh prints the tool version' \
    'm2tw-latest-build v9.9.9-test' "$TMP/out"
expect_rc 'install.sh --check accepts the versioned install' 0 run_check
expect_grep 'install.sh --check reports the tool version' \
    'tool version: v9.9.9-test' "$TMP/out"

# ===========================================================================
# 9. early writable-path preflight (before the space plan and GitHub access)
# ===========================================================================
printf '\n--- writable-path preflight ---\n'
RO="$TMP/readonly"
mkdir -p "$RO"
chmod 555 "$RO"
if mkdir -p "$RO/probe" 2>/dev/null; then
    # running as root ignores the mode bits: /proc never allows mkdir
    rm -rf "$RO/probe"
    RO=/proc/m2tw-readonly-test
fi
WP_CL="$TMP/wp-clones"
WP_ART="$TMP/wp-artifacts"
WP_STATE="$TMP/wp-state"
mkdir -p "$WP_CL" "$WP_ART"
WP_SETTINGS="$TMP/wp-settings.env"

wp_build() { # CLONES_DIR ARTIFACTS_ROOT -> one build-mode run
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE="$WP_SETTINGS" M2TW_REPO_URL="file://$UP" \
        M2TW_PIPELINE_DIR="$PIPE" M2TW_CLONES_DIR="$1" \
        M2TW_ARTIFACTS_ROOT="$2" M2TW_STATE_DIR="$WP_STATE" \
        M2TW_MIN_FREE_GIB=0 M2TW_NOTIFY=0 M2TW_STOP_VM=0 \
        M2TW_VM_NAME=nonexistent-test-vm M2TW_BRANCHES=main \
        bash "$L" --no-wait
}

wp_build "$RO/clones" "$WP_ART" >"$TMP/wp-clones.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then
    pass 'an unwritable M2TW_CLONES_DIR exits 4'
else
    fail "an unwritable M2TW_CLONES_DIR exits 4 (got $rc)"
fi
expect_grep 'the writable preflight names M2TW_CLONES_DIR' \
    'M2TW_CLONES_DIR' "$TMP/wp-clones.log"
expect_grep 'the writable preflight prints the current path' \
    "$RO/clones" "$TMP/wp-clones.log"
expect_grep 'the writable preflight suggests a portable replacement' \
    'M2TW_CLONES_DIR=$HOME/.local/share/m2tw-builds/clones' "$TMP/wp-clones.log"
expect_grep 'the writable preflight names the settings file' \
    "$WP_SETTINGS" "$TMP/wp-clones.log"
expect_no_grep 'the writable preflight fails before any GitHub access' \
    'checking GitHub access' "$TMP/wp-clones.log"

wp_build "$WP_CL" "$RO/artifacts" >"$TMP/wp-artifacts.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then
    pass 'an unwritable M2TW_ARTIFACTS_ROOT exits 4'
else
    fail "an unwritable M2TW_ARTIFACTS_ROOT exits 4 (got $rc)"
fi
expect_grep 'the writable preflight names M2TW_ARTIFACTS_ROOT' \
    'M2TW_ARTIFACTS_ROOT' "$TMP/wp-artifacts.log"
expect_grep 'the writable preflight prints the current artifacts path' \
    "$RO/artifacts" "$TMP/wp-artifacts.log"
expect_grep 'the writable preflight suggests a portable artifacts root' \
    'M2TW_ARTIFACTS_ROOT=$HOME/.local/share/m2tw-builds/artifacts' "$TMP/wp-artifacts.log"

# Read-only modes never need the mirror/artifact/state trees to be writable.
env HOME="$FAKE_HOME" M2TW_CONFIG_FILE="$WP_SETTINGS" M2TW_REPO_URL="file://$UP" \
    M2TW_PIPELINE_DIR="$PIPE" M2TW_CLONES_DIR="$RO/clones" \
    M2TW_ARTIFACTS_ROOT="$RO/artifacts" M2TW_STATE_DIR="$RO/state" \
    M2TW_MIN_FREE_GIB=0 M2TW_NOTIFY=0 M2TW_STOP_VM=0 \
    M2TW_VM_NAME=nonexistent-test-vm M2TW_BRANCHES=main \
    bash "$L" --status --no-wait >"$TMP/wp-status.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'read-only --status does not require writable mirror/artifact/state paths'
else
    fail "read-only --status does not require writable mirror/artifact/state paths (got $rc)"
fi
expect_grep 'read-only --status still runs the GitHub check' \
    'checking GitHub access' "$TMP/wp-status.log"
if [ -e "$RO/state" ]; then
    fail 'read-only --status created no state directory'
else
    pass 'read-only --status created no state directory'
fi

# Portable Steam-library protection (v0.0015: no build-machine path is baked
# in; $HOME/.steam, $HOME/.local/share/Steam, the Flatpak install and ~/Steam
# are recognised).
STEAM_DIR="$FAKE_HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam/steamapps/common/Medieval II Total War"
: >"$TMP/install-record.log"
env "${LAUNCHER_ENV[@]}" M2TW_INSTALL_AFTER_BUILD=1 M2TW_INSTALL_MODE=inplace \
    M2TW_REX_GAME_DIR="$STEAM_DIR" M2TW_M2EX_GAME_DIR="$STEAM_DIR" \
    bash "$L" --branch main --force --no-wait >"$TMP/steam-install.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'a post-build install into a Steam library still exits 0'
else
    fail "a post-build install into a Steam library still exits 0 (got $rc)"
fi
expect_grep 'the Flatpak Steam-library target is refused' \
    'refusing Steam library target' "$TMP/steam-install.log"
expect_no_grep 'no installer runs for a Steam-library target' \
    'INSTALL art=' "$TMP/install-record.log"

: >"$TMP/install-record.log"
env "${LAUNCHER_ENV[@]}" M2TW_INSTALL_AFTER_BUILD=1 M2TW_INSTALL_MODE=inplace \
    M2TW_REX_GAME_DIR="$TMP/normal-game" M2TW_M2EX_GAME_DIR="$TMP/normal-game" \
    bash "$L" --branch main --force --no-wait >"$TMP/normal-install.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && grep -q 'INSTALL art=.* install --game rex' "$TMP/install-record.log"; then
    pass 'a normal post-build install target is not treated as a Steam library'
else
    fail "a normal post-build install target is not treated as a Steam library (got $rc)"
fi

# ===========================================================================
# 10. --check-github (read-only diagnosis) and the failure classification
# ===========================================================================
printf '\n--- --check-github ---\n'
GH_UP="$TMP/gh-upstream"
(
    mkdir -p "$GH_UP" && cd "$GH_UP" || exit 1
    git init -q -b 2022
    git config user.email tests@example.invalid
    git config user.name tests
    printf 'x\n' >x.txt
    git add -A && git commit -qm init
) >"$TMP/out" 2>&1
if [ -d "$GH_UP/.git" ]; then
    pass 'test fixture: local repo with branch 2022'
else
    fail 'test fixture: local repo with branch 2022'
fi

GH_BIN="$TMP/gh-bin"
GH_HOME="$TMP/gh-home"
GH_LOGIN_MARKER="$TMP/gh-login-marker"
mkdir -p "$GH_BIN" "$GH_HOME"
printf '[credential "https://github.com"]\n\thelper = !gh auth git-credential\n' \
    >"$GH_HOME/.gitconfig"
cat >"$GH_BIN/gh" <<'GH_SCRIPT'
#!/bin/bash
# Fake GitHub CLI: realistic auth status (with a token that must never leak).
case "${1:-}" in
    --version) printf 'gh version 2.62.0 (2026-01-01)\n'; exit 0 ;;
    auth)
        case "${2:-}" in
            status)
                printf 'github.com\n' >&2
                printf '  ✓ Logged in to github.com account pannonia-test (keyring)\n' >&2
                printf '  - Active account: true\n' >&2
                printf '  - Git operations protocol: https\n' >&2
                printf '  - Token: gho_FAKE1234567890abcdef\n' >&2
                printf "  - Token scopes: 'gist', 'read:org', 'repo', 'workflow'\n" >&2
                exit 0
                ;;
            login)
                printf 'fake gh auth login\n' >&2
                : >"${GH_LOGIN_MARKER:-/dev/null}"
                exit 0
                ;;
            setup-git) printf 'fake gh auth setup-git\n' >&2; exit 0 ;;
        esac
        ;;
esac
exit 0
GH_SCRIPT
chmod +x "$GH_BIN/gh"

gh_check_launcher() {
    env HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_REPO_URL="$GH_UP" \
        M2TW_BRANCHES=2022 M2TW_GH_CMD="$GH_BIN/gh" \
        M2TW_PIPELINE_DIR="$VTOOL" M2TW_STATE_DIR="$TMP/gh-state" \
        M2TW_NOTIFY=0 bash "$L" --check-github
}
expect_rc '--check-github exits 0 when the repo is readable' 0 gh_check_launcher
expect_grep '--check-github prints the tool version' \
    'm2tw-latest-build v9.9.9-test' "$TMP/out"
expect_grep '--check-github names the repo' "$GH_UP" "$TMP/out"
expect_grep '--check-github lists the branches' 'branch(es): 2022' "$TMP/out"
expect_grep '--check-github reports the gh version' 'gh version 2.62.0' "$TMP/out"
expect_grep '--check-github reports the logged-in account' \
    'Logged in to github.com account pannonia-test' "$TMP/out"
expect_grep '--check-github summarises the active account' \
    'account:    pannonia-test (active)' "$TMP/out"
expect_grep '--check-github reports the git protocol' 'protocol:   https' "$TMP/out"
expect_grep '--check-github reports the token scopes' 'scopes:.*repo' "$TMP/out"
expect_grep '--check-github reports the github.com credential helper' \
    '!gh auth git-credential' "$TMP/out"
expect_grep '--check-github runs the documented ls-remote test' \
    'GIT_TERMINAL_PROMPT=0 git ls-remote --heads' "$TMP/out"
expect_grep '--check-github reports the readable branch' 'branch 2022 OK' "$TMP/out"
expect_grep '--check-github ends with the success line' 'GITHUB ACCESS OK' "$TMP/out"
expect_no_grep '--check-github never prints a token value' 'gho_FAKE' "$TMP/out"
expect_no_grep '--check-github never prints the Token line' 'Token: gho' "$TMP/out"
if [ -e "$TMP/gh-state" ]; then
    fail '--check-github writes no state directory'
else
    pass '--check-github writes no state directory'
fi
if [ -e "$GH_LOGIN_MARKER" ]; then
    fail '--check-github never prompts for a login'
else
    pass '--check-github never prompts for a login'
fi

# Missing gh is reported (read-only check still succeeds for a readable repo).
env HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_REPO_URL="$GH_UP" \
    M2TW_BRANCHES=2022 M2TW_GH_CMD="$TMP/no-such-gh" M2TW_PIPELINE_DIR="$VTOOL" \
    M2TW_STATE_DIR="$TMP/gh-state-nogh" M2TW_NOTIFY=0 bash "$L" --check-github \
    >"$TMP/gh-nogh.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass '--check-github exits 0 without gh when the repo is readable'
else
    fail "--check-github exits 0 without gh when the repo is readable (got $rc)"
fi
expect_grep '--check-github reports a missing gh' 'NOT FOUND' "$TMP/gh-nogh.log"
expect_grep '--check-github suggests the gh package names' 'github-cli' "$TMP/gh-nogh.log"

# Read-only mode works with unwritable mirror/artifact/state paths.
env HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_REPO_URL="$GH_UP" \
    M2TW_BRANCHES=2022 M2TW_GH_CMD="$GH_BIN/gh" M2TW_PIPELINE_DIR="$VTOOL" \
    M2TW_STATE_DIR="$RO/gh-state" M2TW_CLONES_DIR="$RO/clones" \
    M2TW_ARTIFACTS_ROOT="$RO/artifacts" M2TW_NOTIFY=0 bash "$L" --check-github \
    >"$TMP/gh-readonly.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass '--check-github works with unwritable mirror/artifact/state paths'
else
    fail "--check-github works with unwritable mirror/artifact/state paths (got $rc)"
fi
if [ -e "$RO/gh-state" ]; then
    fail 'read-only --check-github created no state directory'
else
    pass 'read-only --check-github created no state directory'
fi

# Failure classification with a fake git (no network, no real credentials).
GH_FAIL_BIN="$TMP/gh-fail-bin"
mkdir -p "$GH_FAIL_BIN"
cat >"$GH_FAIL_BIN/git" <<'FAIL_GIT'
#!/bin/bash
# Fake git: `git config` reports no helper; ls-remote fails per FAKE_GIT_MODE.
case "${1:-}" in
    config) exit 0 ;;
    ls-remote)
        case "${FAKE_GIT_MODE:-no-credential}" in
            no-credential)
                printf "fatal: could not read Username for 'https://github.com': terminal prompts disabled\n" >&2
                ;;
            *)
                printf 'remote: Repository not found.\n' >&2
                printf "fatal: repository 'https://github.com/<owner>/<game-repo>.git/' not found\n" >&2
                ;;
        esac
        exit 128
        ;;
esac
exit 0
FAIL_GIT
chmod +x "$GH_FAIL_BIN/git"

gh_fail_launcher() { # MODE
    env HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null \
        M2TW_REPO_URL="https://github.com/<owner>/<game-repo>.git" M2TW_BRANCHES=2022 \
        M2TW_GH_CMD="$GH_BIN/gh" M2TW_PIPELINE_DIR="$VTOOL" \
        M2TW_STATE_DIR="$TMP/gh-fail-state" M2TW_NOTIFY=0 FAKE_GIT_MODE="$1" \
        PATH="$GH_FAIL_BIN:$PATH" bash "$L" --check-github
}

gh_fail_launcher no-credential >"$TMP/gh-fail-nocred.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then
    pass '--check-github exits 4 on a missing login'
else
    fail "--check-github exits 4 on a missing login (got $rc)"
fi
expect_grep 'the missing-login failure is classified' \
    'FAILED (no-credential)' "$TMP/gh-fail-nocred.log"
expect_grep 'the missing-login failure names gh auth status' \
    'gh auth status' "$TMP/gh-fail-nocred.log"
expect_grep 'the missing-login failure names gh auth login' \
    'gh auth login' "$TMP/gh-fail-nocred.log"
expect_grep 'the missing-login failure names gh auth switch' \
    'gh auth switch --user <login>' "$TMP/gh-fail-nocred.log"
expect_grep 'the missing-login failure names gh auth setup-git' \
    'gh auth setup-git' "$TMP/gh-fail-nocred.log"
expect_grep 'the missing-login failure names the gh api check' \
    'gh api repos/<owner>/<game-repo>' "$TMP/gh-fail-nocred.log"
expect_grep 'the missing-login failure shows the manual ls-remote test' \
    'GIT_TERMINAL_PROMPT=0 git ls-remote --heads' "$TMP/gh-fail-nocred.log"
expect_grep 'the missing-login failure shows the SSH alternative' \
    'ssh -T git@github.com' "$TMP/gh-fail-nocred.log"
expect_grep 'the missing-login failure shows the SSH M2TW_REPO_URL' \
    'M2TW_REPO_URL=git@github.com:<owner>/<game-repo>.git' "$TMP/gh-fail-nocred.log"
expect_grep 'the failed check ends with the failure line' \
    'GITHUB ACCESS FAILED' "$TMP/gh-fail-nocred.log"
expect_no_grep 'a failed --check-github never prints a token' \
    'gho_FAKE' "$TMP/gh-fail-nocred.log"
if [ -e "$GH_LOGIN_MARKER" ]; then
    fail '--check-github never offers a sign-in (no prompts)'
else
    pass '--check-github never offers a sign-in (no prompts)'
fi

gh_fail_launcher missing-repo >"$TMP/gh-fail-repo.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then
    pass '--check-github exits 4 when the repo is not found/unreadable'
else
    fail "--check-github exits 4 when the repo is not found/unreadable (got $rc)"
fi
expect_grep 'the missing-repo failure is classified as no-access' \
    'FAILED (no-access)' "$TMP/gh-fail-repo.log"
expect_grep 'the missing-repo failure includes git stderr' \
    'Repository not found' "$TMP/gh-fail-repo.log"
expect_grep 'the missing-repo failure suggests the account switch' \
    'gh auth switch --user <login>' "$TMP/gh-fail-repo.log"
expect_grep 'the missing-repo failure shows the gh api check' \
    'gh api repos/<owner>/<game-repo>' "$TMP/gh-fail-repo.log"

# ===========================================================================
# 11. guided gh sign-in (M2TW_GH_LOGIN / M2TW_GH_CMD)
# ===========================================================================
printf '\n--- guided GitHub sign-in ---\n'
GH_LOGIN_GIT="$TMP/gh-login-git"
mkdir -p "$GH_LOGIN_GIT"
cat >"$GH_LOGIN_GIT/git" <<'LOGIN_GIT'
#!/bin/bash
# Fake git: ls-remote succeeds only after the fake gh login created the marker.
case "${1:-}" in
    config) exit 0 ;;
    ls-remote)
        if [ -n "${GH_LOGIN_MARKER:-}" ] && [ -f "$GH_LOGIN_MARKER" ]; then
            printf '%040d\trefs/heads/main\n' 0
            exit 0
        fi
        printf "fatal: could not read Username for 'https://github.com': terminal prompts disabled\n" >&2
        exit 128
        ;;
esac
exit 0
LOGIN_GIT
chmod +x "$GH_LOGIN_GIT/git"

login_launcher() { # M2TW_GH_LOGIN VALUE
    env HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null \
        M2TW_REPO_URL="https://github.com/<owner>/<game-repo>.git" M2TW_BRANCHES=main \
        M2TW_GH_CMD="$GH_BIN/gh" M2TW_GH_LOGIN="$1" M2TW_PIPELINE_DIR="$PIPE" \
        M2TW_ARTIFACTS_ROOT="$TMP/gh-login-art" \
        M2TW_STATE_DIR="$TMP/gh-login-state-$1" M2TW_NOTIFY=0 M2TW_MIN_FREE_GIB=0 \
        GH_LOGIN_MARKER="$GH_LOGIN_MARKER" PATH="$GH_LOGIN_GIT:$PATH" \
        bash "$L" --status --no-wait
}

rm -f "$GH_LOGIN_MARKER"
login_launcher yes >"$TMP/gh-login-yes.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'M2TW_GH_LOGIN=yes signs in and the retry succeeds (exit 0)'
else
    fail "M2TW_GH_LOGIN=yes signs in and the retry succeeds (got $rc)"
fi
expect_grep 'the guided sign-in starts gh auth login' \
    'starting the GitHub sign-in' "$TMP/gh-login-yes.log"
expect_grep 'the guided sign-in retries the access check' \
    'retrying the repository access check' "$TMP/gh-login-yes.log"
expect_grep 'the retried access check succeeds' \
    'GitHub access works now' "$TMP/gh-login-yes.log"
if [ -e "$GH_LOGIN_MARKER" ]; then
    pass 'the fake gh auth login ran in the guided sign-in'
else
    fail 'the fake gh auth login ran in the guided sign-in'
fi

rm -f "$GH_LOGIN_MARKER"
login_launcher no >"$TMP/gh-login-no.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then
    pass 'M2TW_GH_LOGIN=no exits 4 with the manual steps'
else
    fail "M2TW_GH_LOGIN=no exits 4 with the manual steps (got $rc)"
fi
expect_grep 'M2TW_GH_LOGIN=no says no sign-in is started' \
    'M2TW_GH_LOGIN=no' "$TMP/gh-login-no.log"
expect_grep 'M2TW_GH_LOGIN=no still prints gh auth login' \
    'gh auth login' "$TMP/gh-login-no.log"
if [ -e "$GH_LOGIN_MARKER" ]; then
    fail 'M2TW_GH_LOGIN=no never runs a sign-in'
else
    pass 'M2TW_GH_LOGIN=no never runs a sign-in'
fi

rm -f "$GH_LOGIN_MARKER"
login_launcher prompt </dev/null >"$TMP/gh-login-prompt.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then
    pass 'M2TW_GH_LOGIN=prompt without a terminal exits 4'
else
    fail "M2TW_GH_LOGIN=prompt without a terminal exits 4 (got $rc)"
fi
expect_grep 'the prompt fallback explains the non-interactive case' \
    'not running in a terminal: not offering the GitHub sign-in' \
    "$TMP/gh-login-prompt.log"
if [ -e "$GH_LOGIN_MARKER" ]; then
    fail 'M2TW_GH_LOGIN=prompt without a terminal never runs a sign-in'
else
    pass 'M2TW_GH_LOGIN=prompt without a terminal never runs a sign-in'
fi

expect_rc 'an invalid M2TW_GH_LOGIN is rejected' 2 \
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state" \
        M2TW_GH_LOGIN=later M2TW_NOTIFY=0 bash "$L"
expect_grep 'the invalid M2TW_GH_LOGIN is named' 'invalid M2TW_GH_LOGIN' "$TMP/out"
expect_grep 'env template documents M2TW_GH_LOGIN' \
    'M2TW_GH_LOGIN=prompt' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep 'env template documents M2TW_GH_CMD' \
    'M2TW_GH_CMD=gh' "$LAUNCHER_DIR/m2tw-latest-build.env"

# ===========================================================================
# 12. m2tw-deps.sh: gh host dependency + pacman (Arch/CachyOS) support
# ===========================================================================
printf '\n--- m2tw-deps.sh: gh + pacman ---\n'
bash "$DEPS" check --json --profile host >"$TMP/deps-gh.json" 2>/dev/null || true
if python3 - "$TMP/deps-gh.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["profile"] == "host"
names = list(data["present"]) + [item["command"] for item in data["missing"]]
assert names.count("gh") == 1, names
for item in data["missing"]:
    if item["command"] == "gh":
        assert item["packages"] in (["gh"], ["github-cli"]), item
        assert item["required"] is True
PY
then
    pass 'the host profile includes gh exactly once (apt package name)'
else
    fail 'the host profile includes gh exactly once (apt package name)'
fi

( export PATH="$BIN"; /bin/bash "$DEPS" check --json --profile host \
  >"$TMP/deps-gh-missing.json" 2>/dev/null )
if python3 - "$TMP/deps-gh-missing.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
gh = [item for item in data["missing"] if item["command"] == "gh"]
assert len(gh) == 1, gh
assert gh[0]["packages"] == ["gh"], gh[0]
PY
then
    pass 'a missing gh is reported with the apt package name gh'
else
    fail 'a missing gh is reported with the apt package name gh'
fi

# Fake pacman: deterministic sizes (one quoted value to test tolerance) and an
# install path that records the exact command.
PACMAN_MARKER="$TMP/pacman-marker"
PACMAN_PLAIN="$TMP/pacman-plain"
PACMAN_BIN="$TMP/pacman-bin"
mkdir -p "$PACMAN_PLAIN"
for util in awk sed tr; do
    ln -s "$(command -v "$util")" "$PACMAN_PLAIN/$util"
done
cat >"$PACMAN_PLAIN/pacman" <<EOF
#!/bin/bash
if [ "\${1:-}" = -Si ]; then
    shift
    for p in "\$@"; do
        printf 'Repository      : extra\nName            : %s\nVersion         : 1.0-1\n' "\$p"
        if [ "\$p" = github-cli ]; then
            printf 'Download Size   : "2.5 MiB"\nInstalled Size  : 8 MiB\n'
        else
            printf 'Download Size   : 1 MiB\nInstalled Size  : 2 MiB\n'
        fi
        printf '\n'
    done
    exit 0
fi
printf 'PACMAN %s\n' "\$*" >>"$PACMAN_MARKER"
exit 0
EOF
chmod +x "$PACMAN_PLAIN/pacman"

# The install tests additionally get a fake sudo and pkexec that record the
# elevation and run the real command.
cp -a "$PACMAN_PLAIN" "$PACMAN_BIN"
cat >"$PACMAN_BIN/sudo" <<EOF
#!/bin/bash
printf 'SUDO %s\n' "\$*" >>"$PACMAN_MARKER"
if [ "\${1:-}" = -n ]; then shift; fi
[ "\$#" -gt 0 ] || exit 0
if [ "\$1" = true ]; then exit 0; fi
exec "\$@"
EOF
chmod +x "$PACMAN_BIN/sudo"
cat >"$PACMAN_BIN/pkexec" <<EOF
#!/bin/bash
printf 'PKEXEC %s\n' "\$*" >>"$PACMAN_MARKER"
exec "\$@"
EOF
chmod +x "$PACMAN_BIN/pkexec"

# check/plan use the plain bin; the gui profile then correctly reports pkexec
# missing (no fake pkexec in that PATH).
pacman_deps() {
    ( export PATH="$PACMAN_PLAIN"
      unset M2TW_APT_GET M2TW_PKG_MANAGER M2TW_PACMAN
      M2TW_PKG_MANAGER=pacman M2TW_PACMAN="$PACMAN_PLAIN/pacman" \
      PACMAN_MARKER="$PACMAN_MARKER" /bin/bash "$DEPS" "$@" )
}
# install additionally has fake sudo/pkexec in PATH.
pacman_install_deps() {
    ( export PATH="$PACMAN_BIN"
      unset M2TW_APT_GET M2TW_PKG_MANAGER M2TW_PACMAN
      M2TW_PKG_MANAGER=pacman M2TW_PACMAN="$PACMAN_BIN/pacman" \
      PACMAN_MARKER="$PACMAN_MARKER" /bin/bash "$DEPS" "$@" )
}

pacman_deps check --json --profile host >"$TMP/pacman-check.json" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 1 ]; then
    pass 'pacman check --json exits 1 when required deps are missing'
else
    fail "pacman check --json exits 1 when required deps are missing (got $rc)"
fi
if python3 - "$TMP/pacman-check.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["profile"] == "host"
missing = {item["command"]: item["packages"] for item in data["missing"]}
assert missing["gh"] == ["github-cli"], missing.get("gh")
assert missing["python3"] == ["python"], missing.get("python3")
assert missing["ssh"] == ["openssh"], missing.get("ssh")
assert missing["scp"] == ["openssh"], missing.get("scp")
assert missing["7z"] == ["7zip"], missing.get("7z")
assert missing["flock"] == ["util-linux"], missing.get("flock")
assert missing["VBoxManage"] == ["virtualbox"], missing.get("VBoxManage")
PY
then
    pass 'pacman check maps the Arch package names (gh -> github-cli, ...)'
else
    fail 'pacman check maps the Arch package names (gh -> github-cli, ...)'
fi

pacman_deps plan --json --profile host >"$TMP/pacman-plan.json" 2>"$TMP/out"
rc=$?
if [ "$rc" -eq 1 ]; then
    pass 'pacman plan --json exits 1 when required deps are missing'
else
    fail "pacman plan --json exits 1 when required deps are missing (got $rc)"
fi
if python3 - "$TMP/pacman-plan.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["source"] == "pacman -Si", data["source"]
assert isinstance(data["download_bytes"], int) and data["download_bytes"] > 0
assert isinstance(data["install_bytes"], int) and data["install_bytes"] > 0
# 13 packages at 1 MiB/2 MiB plus github-cli at a quoted 2.5 MiB / 8 MiB.
assert data["download_bytes"] == 13 * 1048576 + 2621440, data["download_bytes"]
assert data["install_bytes"] == 13 * 2097152 + 8388608, data["install_bytes"]
assert "github-cli" in data["packages"] and "gh" not in data["packages"]
assert data["details"], "details"
for item in data["details"]:
    assert isinstance(item["download_bytes"], int) and item["download_bytes"] > 0
    assert isinstance(item["install_bytes"], int) and item["install_bytes"] > 0
assert any("pacman -Si estimates" in note for note in data["notes"]), data["notes"]
PY
then
    pass 'pacman plan parses pacman -Si sizes, mapped names and integer bytes'
else
    fail 'pacman plan parses pacman -Si sizes, mapped names and integer bytes'
fi

pacman_deps check --json --profile gui >"$TMP/pacman-gui-check.json" 2>/dev/null
if python3 - "$TMP/pacman-gui-check.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
missing = {item["command"]: item["packages"] for item in data["missing"]}
assert missing["PyQt5"] == ["python-pyqt5"], missing.get("PyQt5")
assert missing["pkexec"] == ["polkit"], missing.get("pkexec")
PY
then
    pass 'pacman maps the gui profile packages (PyQt5/pkexec)'
else
    fail 'pacman maps the gui profile packages (PyQt5/pkexec)'
fi

rm -f "$PACMAN_MARKER"
pacman_install_deps install --yes --profile host >"$TMP/pacman-install.out" 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then
    pass 'pacman install runs and re-checks the result (exit 1: fake installs nothing)'
else
    fail "pacman install runs and re-checks the result (got $rc)"
fi
expect_grep 'pacman install announces the packages' \
    '^installing packages:' "$TMP/pacman-install.out"
expect_grep 'pacman install elevates with sudo' \
    '^SUDO .*pacman -S --needed --noconfirm' "$PACMAN_MARKER"
expect_grep 'pacman install composes -S --needed --noconfirm' \
    '^PACMAN -S --needed --noconfirm' "$PACMAN_MARKER"
expect_grep 'pacman install uses the mapped github-cli package' \
    'github-cli' "$PACMAN_MARKER"
expect_grep 'pacman install reports the still-missing commands' \
    'still missing after install' "$TMP/pacman-install.out"

rm -f "$PACMAN_MARKER"
pacman_install_deps install --yes --gui --profile host >"$TMP/pacman-gui-install.out" 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then
    pass 'pacman --gui install runs and re-checks the result (exit 1)'
else
    fail "pacman --gui install runs and re-checks the result (got $rc)"
fi
expect_grep 'pacman --gui install elevates with pkexec' \
    '^PKEXEC .*pacman -S --needed --noconfirm' "$PACMAN_MARKER"

# No sudo/pkexec at all: the exact manual command must be printed.
PACMAN_NOELEV="$TMP/pacman-noelev"
mkdir -p "$PACMAN_NOELEV"
for util in awk sed tr; do
    ln -s "$(command -v "$util")" "$PACMAN_NOELEV/$util"
done
cp "$PACMAN_PLAIN/pacman" "$PACMAN_NOELEV/pacman"
( export PATH="$PACMAN_NOELEV"
  unset M2TW_APT_GET M2TW_PKG_MANAGER M2TW_PACMAN
  M2TW_PKG_MANAGER=pacman M2TW_PACMAN="$PACMAN_NOELEV/pacman" \
  /bin/bash "$DEPS" install --yes --profile host >"$TMP/pacman-noelev.out" 2>&1 )
rc=$?
if [ "$rc" -eq 3 ]; then
    pass 'pacman install without sudo/pkexec exits 3'
else
    fail "pacman install without sudo/pkexec exits 3 (got $rc)"
fi
expect_grep 'the pacman elevation failure prints the exact sudo command' \
    'sudo .*pacman -S --needed --noconfirm' "$TMP/pacman-noelev.out"

( export PATH="$PACMAN_NOELEV"
  unset M2TW_APT_GET M2TW_PKG_MANAGER M2TW_PACMAN
  M2TW_PKG_MANAGER=pacman M2TW_PACMAN="$PACMAN_NOELEV/pacman" \
  /bin/bash "$DEPS" install --yes --gui --profile host \
  >"$TMP/pacman-noelev-gui.out" 2>&1 )
rc=$?
if [ "$rc" -eq 3 ]; then
    pass 'pacman --gui install without pkexec exits 3'
else
    fail "pacman --gui install without pkexec exits 3 (got $rc)"
fi
expect_grep 'the pacman --gui elevation failure prints the pkexec command' \
    'pkexec .*pacman -S --needed --noconfirm' "$TMP/pacman-noelev-gui.out"

# Unsupported host: graceful message, no traceback.
UNSUPPORTED_BIN="$TMP/unsupported-bin"
mkdir -p "$UNSUPPORTED_BIN"
ln -s "$(command -v awk)" "$UNSUPPORTED_BIN/awk"
( export PATH="$UNSUPPORTED_BIN"
  unset M2TW_APT_GET M2TW_PKG_MANAGER M2TW_PACMAN
  /bin/bash "$DEPS" install --yes --profile host \
  >"$TMP/unsupported-install.out" 2>&1 )
rc=$?
if [ "$rc" -eq 1 ]; then
    pass 'an unsupported package manager exits 1 gracefully'
else
    fail "an unsupported package manager exits 1 gracefully (got $rc)"
fi
expect_grep 'the unsupported manager is named' \
    'no supported package manager detected' "$TMP/unsupported-install.out"
expect_grep 'the unsupported manager lists the packages to install' \
    'install these packages with your package manager' "$TMP/unsupported-install.out"
expect_grep 'the unsupported manager suggests the rerun' \
    'then re-run: m2tw-deps.sh install' "$TMP/unsupported-install.out"
expect_no_grep 'the unsupported manager prints no shell traceback' \
    'command not found' "$TMP/unsupported-install.out"

( export PATH="$UNSUPPORTED_BIN"
  unset M2TW_APT_GET M2TW_PKG_MANAGER M2TW_PACMAN
  /bin/bash "$DEPS" plan --json --profile host \
  >"$TMP/unsupported-plan.json" 2>/dev/null )
rc=$?
if [ "$rc" -eq 1 ] && python3 - "$TMP/unsupported-plan.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["source"] == "unavailable", data["source"]
assert any("no supported package manager" in note for note in data["notes"]), data["notes"]
assert data["download_bytes"] == 0 and data["install_bytes"] == 0
PY
then
    pass 'unsupported plan --json degrades gracefully to "unavailable"'
else
    fail "unsupported plan --json degrades gracefully to \"unavailable\" (rc $rc)"
fi

( export PATH="$BIN"; M2TW_PKG_MANAGER=dnf /bin/bash "$DEPS" check --json --profile host \
  >"$TMP/out" 2>&1 )
rc=$?
if [ "$rc" -eq 2 ] && grep -q 'invalid M2TW_PKG_MANAGER' "$TMP/out"; then
    pass 'an invalid M2TW_PKG_MANAGER is a usage error'
else
    fail "an invalid M2TW_PKG_MANAGER is a usage error (got $rc)"
fi

# ===========================================================================
# 13. GUI-first GitHub sign-in (v0.0016): hints, M2TW_GH_LOGIN=gui, fallbacks
# ===========================================================================
printf '\n--- GUI-first GitHub sign-in ---\n'
GUI_BIN="$TMP/gui-bin"
GUI_LAUNCHED="$TMP/gui-launched"
GUI_SIGNED_IN="$TMP/gui-signed-in"
mkdir -p "$GUI_BIN"
cat >"$GUI_BIN/m2tw-build-manager" <<'GUI_FAKE'
#!/bin/bash
# Fake Build Manager: records how it was opened and then simulates the user
# finishing the in-window sign-in (or just staying open until the timeout).
printf 'GUI %s cfg=%s\n' "$*" "${M2TW_CONFIG_FILE:-unset}" >>"${GUI_LAUNCHED:-/dev/null}"
case "${FAKE_GUI_MODE:-success}" in
    success) : >"${GUI_SIGNED_IN:-/dev/null}"; exit 0 ;;
    sleep)   sleep "${FAKE_GUI_SLEEP:-30}"; exit 0 ;;
    *)       exit 0 ;;
esac
GUI_FAKE
chmod +x "$GUI_BIN/m2tw-build-manager"

# Fake git for the GUI flow: the repo becomes readable once the fake GUI wrote
# its "signed in" marker (the launcher polls the same probe the build uses).
GUI_GIT="$TMP/gui-git"
mkdir -p "$GUI_GIT"
cat >"$GUI_GIT/git" <<'GUI_GIT_FAKE'
#!/bin/bash
case "${1:-}" in
    config) exit 0 ;;
    ls-remote)
        if [ -n "${GUI_SIGNED_IN:-}" ] && [ -f "$GUI_SIGNED_IN" ]; then
            printf '%040d\trefs/heads/main\n' 0
            exit 0
        fi
        printf "fatal: could not read Username for 'https://github.com': terminal prompts disabled\n" >&2
        exit 128
        ;;
esac
exit 0
GUI_GIT_FAKE
chmod +x "$GUI_GIT/git"

# One --status run routed through the GUI sign-in.  GUI commands are fakes: no
# window is ever shown in the test.
gui_login_launcher() { # GH_LOGIN_MODE [EXTRA env VAR=VALUE...]
    local gh_login=$1
    shift
    env HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null \
        M2TW_REPO_URL="https://github.com/<owner>/<game-repo>.git" M2TW_BRANCHES=main \
        M2TW_GH_CMD="$GH_BIN/gh" M2TW_PIPELINE_DIR="$PIPE" \
        M2TW_GUI_CMD="$GUI_BIN/m2tw-build-manager" \
        M2TW_ARTIFACTS_ROOT="$TMP/gui-art" M2TW_STATE_DIR="$TMP/gui-state" \
        M2TW_NOTIFY=0 M2TW_MIN_FREE_GIB=0 DISPLAY=:0 M2TW_GH_LOGIN="$gh_login" \
        GUI_LAUNCHED="$GUI_LAUNCHED" GUI_SIGNED_IN="$GUI_SIGNED_IN" \
        PATH="$GUI_GIT:$PATH" "$@" bash "$L" --status --no-wait
}

rm -f "$GUI_LAUNCHED" "$GUI_SIGNED_IN"
gui_login_launcher gui >"$TMP/gui-signin.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'M2TW_GH_LOGIN=gui signs in through the GUI window (exit 0)'
else
    fail "M2TW_GH_LOGIN=gui signs in through the GUI window (got $rc)"
fi
expect_grep 'the GUI sign-in window is opened' \
    'opening the M2TW Build Manager GitHub sign-in window' "$TMP/gui-signin.log"
expect_grep 'the GUI command receives --github-signin' \
    '--github-signin' "$GUI_LAUNCHED"
expect_grep 'the GUI window receives the launcher settings file' \
    'cfg=/dev/null' "$GUI_LAUNCHED"
expect_grep 'the GUI command is the Build Manager' \
    'GUI' "$GUI_LAUNCHED"
expect_grep 'the launcher polls until the GUI login is usable' \
    'reports a working GitHub login' "$TMP/gui-signin.log"
expect_grep 'the run continues after the GUI sign-in' \
    'GitHub access works now' "$TMP/gui-signin.log"
expect_no_grep 'the GUI sign-in does not run the terminal gh login' \
    'starting the GitHub sign-in:' "$TMP/gui-signin.log"
expect_file 'the fake GUI wrote its signed-in marker' "$GUI_SIGNED_IN"

# Timeout: the window stays open without a login, so the launcher stops waiting
# after M2TW_GH_GUI_TIMEOUT and falls back to the terminal (headless) path.
rm -f "$GUI_LAUNCHED" "$GUI_SIGNED_IN"
gui_login_launcher gui M2TW_GH_GUI_TIMEOUT=3 FAKE_GUI_MODE=sleep FAKE_GUI_SLEEP=30 \
    </dev/null >"$TMP/gui-timeout.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then
    pass 'a GUI sign-in timeout falls back and exits 4 without a terminal'
else
    fail "a GUI sign-in timeout falls back and exits 4 without a terminal (got $rc)"
fi
expect_grep 'the timeout is reported' \
    'did not report a working GitHub login within 3s' "$TMP/gui-timeout.log"
expect_grep 'the timeout falls back to the terminal flow' \
    'falling back to the terminal sign-in' "$TMP/gui-timeout.log"
expect_grep 'the headless fallback explains the missing terminal' \
    'not running in a terminal: not offering the GitHub sign-in' "$TMP/gui-timeout.log"
expect_grep 'the GUI hint is still part of the failure hints' \
    'No terminal needed: open M2TW Build Manager -> GitHub tab' "$TMP/gui-timeout.log"
if [ -e "$GUI_SIGNED_IN" ]; then
    fail 'the timed-out GUI window did not sign in'
else
    pass 'the timed-out GUI window did not sign in'
fi

# Headless/no-DISPLAY keeps the terminal path even when M2TW_GH_LOGIN=gui.
rm -f "$GUI_LAUNCHED" "$GUI_SIGNED_IN"
env -u DISPLAY -u WAYLAND_DISPLAY HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null \
    M2TW_REPO_URL="https://github.com/<owner>/<game-repo>.git" M2TW_BRANCHES=main \
    M2TW_GH_CMD="$GH_BIN/gh" M2TW_PIPELINE_DIR="$PIPE" \
    M2TW_GUI_CMD="$GUI_BIN/m2tw-build-manager" \
    M2TW_ARTIFACTS_ROOT="$TMP/gui-art-headless" M2TW_STATE_DIR="$TMP/gui-state-headless" \
    M2TW_NOTIFY=0 M2TW_MIN_FREE_GIB=0 M2TW_GH_LOGIN=gui \
    GUI_LAUNCHED="$GUI_LAUNCHED" GUI_SIGNED_IN="$GUI_SIGNED_IN" \
    PATH="$GUI_GIT:$PATH" bash "$L" --status --no-wait \
    </dev/null >"$TMP/gui-headless.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then
    pass 'M2TW_GH_LOGIN=gui without a display keeps the terminal path (exit 4)'
else
    fail "M2TW_GH_LOGIN=gui without a display keeps the terminal path (got $rc)"
fi
expect_grep 'the headless run reports the unavailable GUI window' \
    'sign-in window is unavailable (no GUI wrapper or no graphical session)' \
    "$TMP/gui-headless.log"
expect_grep 'the headless run falls back to the terminal flow' \
    'falling back to the terminal sign-in' "$TMP/gui-headless.log"
if [ -e "$GUI_LAUNCHED" ]; then
    fail 'the headless run did not launch a GUI window'
else
    pass 'the headless run did not launch a GUI window'
fi

# M2TW_GH_LOGIN=yes keeps the v0.0015 terminal `gh auth login` flow even when
# the GUI is available.
rm -f "$GUI_LAUNCHED" "$GUI_SIGNED_IN" "$GH_LOGIN_MARKER"
env HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null \
    M2TW_REPO_URL="https://github.com/<owner>/<game-repo>.git" M2TW_BRANCHES=main \
    M2TW_GH_CMD="$GH_BIN/gh" M2TW_PIPELINE_DIR="$PIPE" \
    M2TW_GUI_CMD="$GUI_BIN/m2tw-build-manager" \
    M2TW_ARTIFACTS_ROOT="$TMP/gui-art-yes" M2TW_STATE_DIR="$TMP/gui-state-yes" \
    M2TW_NOTIFY=0 M2TW_MIN_FREE_GIB=0 DISPLAY=:0 M2TW_GH_LOGIN=yes \
    GH_LOGIN_MARKER="$GH_LOGIN_MARKER" \
    GUI_LAUNCHED="$GUI_LAUNCHED" GUI_SIGNED_IN="$GUI_SIGNED_IN" \
    PATH="$GH_LOGIN_GIT:$PATH" bash "$L" --status --no-wait \
    </dev/null >"$TMP/gui-yes.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'M2TW_GH_LOGIN=yes still runs the terminal gh login (exit 0)'
else
    fail "M2TW_GH_LOGIN=yes still runs the terminal gh login (got $rc)"
fi
expect_grep 'yes mode starts the terminal gh auth login' \
    'starting the GitHub sign-in:' "$TMP/gui-yes.log"
expect_file 'yes mode runs the fake gh auth login' "$GH_LOGIN_MARKER"
if [ -e "$GUI_LAUNCHED" ]; then
    fail 'yes mode does not open the GUI sign-in window'
else
    pass 'yes mode does not open the GUI sign-in window'
fi

# --check-github: the GUI route is the FIRST sign-in next step, and the terminal
# gh commands remain as the fallback.
env HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null \
    M2TW_REPO_URL="https://github.com/<owner>/<game-repo>.git" M2TW_BRANCHES=2022 \
    M2TW_GH_CMD="$GH_BIN/gh" M2TW_GUI_CMD="$GUI_BIN/m2tw-build-manager" \
    M2TW_PIPELINE_DIR="$VTOOL" M2TW_STATE_DIR="$TMP/gui-check-state" \
    M2TW_NOTIFY=0 FAKE_GIT_MODE=no-credential PATH="$GH_FAIL_BIN:$PATH" \
    bash "$L" --check-github >"$TMP/gui-check.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then
    pass '--check-github still exits 4 on a missing login'
else
    fail "--check-github still exits 4 on a missing login (got $rc)"
fi
expect_grep '--check-github prints the GUI sign-in hint' \
    'No terminal needed: open M2TW Build Manager -> GitHub tab (Sign in to GitHub)' \
    "$TMP/gui-check.log"
expect_grep '--check-github keeps the terminal gh fallback' \
    'gh auth login' "$TMP/gui-check.log"
if python3 - "$TMP/gui-check.log" >"$TMP/out" 2>&1 <<'PY'
import sys

lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
gui = next(i for i, line in enumerate(lines) if "No terminal needed" in line)
cli = next(i for i, line in enumerate(lines) if "Check the login:" in line)
assert gui < cli, (gui, cli)
assert "--github-signin" in lines[gui], lines[gui]
PY
then
    pass '--check-github makes the GUI route the first sign-in next step'
else
    fail '--check-github makes the GUI route the first sign-in next step'
fi

# Without a GUI wrapper the hints fall back to the existing gh auth commands.
env HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null \
    M2TW_REPO_URL="https://github.com/<owner>/<game-repo>.git" M2TW_BRANCHES=2022 \
    M2TW_GH_CMD="$GH_BIN/gh" M2TW_GUI_CMD="$TMP/no-such-gui" \
    M2TW_PIPELINE_DIR="$VTOOL" M2TW_STATE_DIR="$TMP/gui-nogui-state" \
    M2TW_NOTIFY=0 FAKE_GIT_MODE=no-credential PATH="$GH_FAIL_BIN:$PATH" \
    bash "$L" --check-github >"$TMP/gui-nogui.log" 2>&1
rc=$?
if [ "$rc" -eq 4 ]; then
    pass '--check-github without a GUI wrapper still exits 4'
else
    fail "--check-github without a GUI wrapper still exits 4 (got $rc)"
fi
expect_no_grep 'no GUI hint is printed when the wrapper is missing' \
    'No terminal needed' "$TMP/gui-nogui.log"
expect_grep 'the CLI sign-in steps remain without a GUI wrapper' \
    'Check the login:' "$TMP/gui-nogui.log"

# --check-github prints the GUI hint when gh is not logged in, even when the
# local repo is readable (exit 0 stays exit 0).
NOTLOGGED="$TMP/gh-notlogged"
mkdir -p "$NOTLOGGED"
cat >"$NOTLOGGED/gh" <<'NOTLOGGED_GH'
#!/bin/bash
case "${1:-}" in
    --version) printf 'gh version 9.9.9\n'; exit 0 ;;
    auth)
        case "${2:-}" in
            status)
                printf '  X Not logged in to any GitHub hosts. Run gh auth login to authenticate.\n' >&2
                exit 1
                ;;
        esac
        ;;
esac
exit 0
NOTLOGGED_GH
chmod +x "$NOTLOGGED/gh"
env HOME="$GH_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_REPO_URL="$GH_UP" \
    M2TW_BRANCHES=2022 M2TW_GH_CMD="$NOTLOGGED/gh" \
    M2TW_GUI_CMD="$GUI_BIN/m2tw-build-manager" M2TW_PIPELINE_DIR="$VTOOL" \
    M2TW_STATE_DIR="$TMP/gui-nologin-state" M2TW_NOTIFY=0 \
    bash "$L" --check-github >"$TMP/gui-nologin.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass '--check-github exits 0 for a readable repo with no gh login'
else
    fail "--check-github exits 0 for a readable repo with no gh login (got $rc)"
fi
expect_grep '--check-github reports the missing gh login' \
    'no GitHub login detected' "$TMP/gui-nologin.log"
expect_grep '--check-github points at the GUI sign-in when the login is missing' \
    'No terminal needed: open M2TW Build Manager -> GitHub tab' "$TMP/gui-nologin.log"
expect_grep '--check-github still reports the readable branch' \
    'branch 2022 OK' "$TMP/gui-nologin.log"
expect_grep '--check-github still ends with the success line' \
    'GITHUB ACCESS OK' "$TMP/gui-nologin.log"

# New settings are documented in the env template and the --help/header text.
expect_grep 'env template documents M2TW_GH_LOGIN=gui' \
    'gui    = open `m2tw-build-manager --github-signin`' \
    "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep 'env template documents M2TW_GUI_CMD' \
    'M2TW_GUI_CMD=' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep 'env template documents M2TW_GH_GUI_TIMEOUT' \
    'M2TW_GH_GUI_TIMEOUT=300' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep 'env template documents M2TW_GITHUB_CLIENT_ID' \
    'M2TW_GITHUB_CLIENT_ID=' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_grep 'env template marks the client id optional and GUI-only' \
    'one-click browser device-code sign-in' "$LAUNCHER_DIR/m2tw-latest-build.env"
expect_rc '--help exits 0 (GUI sign-in docs)' 0 launcher --help
expect_grep '--help documents M2TW_GH_LOGIN=gui' \
    'M2TW_GH_LOGIN=gui' "$TMP/out"
expect_grep '--help documents M2TW_GH_GUI_TIMEOUT' \
    'M2TW_GH_GUI_TIMEOUT' "$TMP/out"
expect_grep '--help documents M2TW_GUI_CMD' \
    'M2TW_GUI_CMD' "$TMP/out"
expect_grep '--help documents M2TW_GITHUB_CLIENT_ID' \
    'M2TW_GITHUB_CLIENT_ID' "$TMP/out"

expect_rc 'M2TW_GH_LOGIN=gui is an accepted value' 2 \
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state" \
        M2TW_GH_LOGIN=gui M2TW_NOTIFY=0 bash "$L" --json
expect_no_grep 'M2TW_GH_LOGIN=gui is not rejected' \
    'invalid M2TW_GH_LOGIN' "$TMP/out"
expect_rc 'a non-numeric M2TW_GH_GUI_TIMEOUT is rejected' 2 \
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state" \
        M2TW_GH_GUI_TIMEOUT=soon M2TW_NOTIFY=0 bash "$L"
expect_grep 'the invalid M2TW_GH_GUI_TIMEOUT is named' \
    'invalid M2TW_GH_GUI_TIMEOUT' "$TMP/out"
expect_rc 'a zero M2TW_GH_GUI_TIMEOUT is rejected' 2 \
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state" \
        M2TW_GH_GUI_TIMEOUT=0 M2TW_NOTIFY=0 bash "$L"

# ===========================================================================
# 14. per-branch auto-install targets (v0.0017, Feature 1b)
# ===========================================================================
printf '\n--- per-branch auto-install targets ---\n'
# An isolated fake pipeline + installer: every install invocation is captured as
# one "ART=..." line plus one "ARGS ..." line so the exact arguments can be
# asserted.  The fake pipeline builds nothing and M2TW_REPO_URL is the local
# file:// fixture, so this section runs no real build, install, network call or
# VM command.
BP="$TMP/branch-pipeline"
BINST="$TMP/branch-install.log"
BZLOG="$TMP/branch-zenity.log"
mkdir -p "$BP/pipeline"
cp "$PIPE/pipeline/rex-build.sh" "$BP/pipeline/rex-build.sh"
cp "$PIPE/pipeline/rex-import-source.sh" "$BP/pipeline/rex-import-source.sh"
cp "$PIPE/pipeline/config.env" "$BP/pipeline/config.env" 2>/dev/null || true
cat >"$BP/pipeline/rex-install-build.sh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = detect ]; then
    if [ -n "\${FAKE_DETECT_PATH:-}" ]; then
        printf '{"schema":1,"steam_libraries":[],"games":{"rex":{"candidates":[{"kind":"vanilla","path":"%s","writable":true}]},"m2ex":{"candidates":[]}}}\n' "\$FAKE_DETECT_PATH"
    else
        printf '%s\n' '{"schema":1,"steam_libraries":[],"games":{"rex":{"candidates":[]},"m2ex":{"candidates":[]}}}'
    fi
    exit 0
fi
{
    printf 'ART=%s\n' "\${ARTIFACTS_ROOT:-unset}"
    printf 'ARGS'
    for arg in "\$@"; do printf ' %s' "\$arg"; done
    printf '\n'
} >>"$BINST"
exit "\${FAKE_INSTALL_RC:-0}"
EOF
chmod +x "$BP/pipeline/"*.sh
: >"$BINST"

BRANCH_ENV=(
    HOME="$FAKE_HOME"
    M2TW_REPO_URL="file://$UP"
    M2TW_PIPELINE_DIR="$BP"
    M2TW_CLONES_DIR="$CL"
    M2TW_ARTIFACTS_ROOT="$ART"
    M2TW_STATE_DIR="$ST"
    M2TW_CONFIG_FILE=/dev/null
    M2TW_MIN_FREE_GIB=0
    M2TW_NOTIFY=0
    M2TW_STOP_VM=0
    M2TW_VM_NAME=nonexistent-test-vm
    M2TW_BRANCHES="main beta"
)
EXTRA_ARGS=(--no-wait)
run_branch_launcher() {
    env "${BRANCH_ENV[@]}" "$@" bash "$L" "${EXTRA_ARGS[@]}"
}
branch_installs() { awk '/^ARGS / { n++ } END { print n + 0 }' "$BINST" 2>/dev/null; }
count_matches() { grep -c -e "$1" -- "$2" 2>/dev/null || true; }

# --- format parsing, trimming and the --dry-run target report --------------
: >"$BINST"
EXTRA_ARGS=(--branch main --dry-run --no-wait)
run_branch_launcher \
    M2TW_BRANCH_REX_DIRS="  main = $TMP/br-dry-rex ; " \
    M2TW_BRANCH_M2EX_DIRS=' main = ' \
    >"$TMP/br-dry.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then pass 'branch targets: --dry-run exits 0'; else
    fail "branch targets: --dry-run exits 0 (got $rc)"
fi
expect_grep 'branch targets: --dry-run reports the resolved branch REX target' \
    "post-build install: REX -> $TMP/br-dry-rex (branch target)" "$TMP/br-dry.log"
expect_grep 'branch targets: --dry-run reports none for a game without a target' \
    'post-build install: M2EX -> none (no branch target; M2TW_INSTALL_AFTER_BUILD=0)' "$TMP/br-dry.log"
if [ "$(count_matches 'M2TW_BRANCH_M2EX_DIRS: ignoring' "$TMP/br-dry.log")" -eq 1 ]; then
    pass 'branch targets: an empty DIR warns once per key'
else
    fail 'branch targets: an empty DIR warns once per key'
fi
if [ ! -s "$BINST" ]; then pass 'branch targets: --dry-run does not run the installer'; else
    fail 'branch targets: --dry-run does not run the installer'
fi

# A DIR with an embedded "=" survives the split on the FIRST "=".
: >"$BINST"
EXTRA_ARGS=(--branch main --dry-run --no-wait)
run_branch_launcher M2TW_BRANCH_REX_DIRS="main=$TMP/br=eq" \
    >"$TMP/br-eq.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] \
        && grep -qF "post-build install: REX -> $TMP/br=eq (branch target)" "$TMP/br-eq.log"; then
    pass 'branch targets: the entry is split on the first "=" only'
else
    fail "branch targets: the entry is split on the first \"=\" only (rc $rc)"
fi

# --dry-run also reports the global fallback when the auto-install is on.
EXTRA_ARGS=(--branch main --dry-run --no-wait)
run_branch_launcher M2TW_INSTALL_AFTER_BUILD=1 M2TW_INSTALL_MODE=copy \
    M2TW_INSTALL_ROOT="$TMP/dry-install-root" >"$TMP/br-dry-global.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] \
        && grep -qF "post-build install: REX -> $TMP/dry-install-root/rex (global target)" "$TMP/br-dry-global.log" \
        && grep -qF "post-build install: M2EX -> $TMP/dry-install-root/m2ex (global target)" "$TMP/br-dry-global.log"; then
    pass 'branch targets: --dry-run reports the global copy-mode fallback'
else
    fail "branch targets: --dry-run reports the global copy-mode fallback (rc $rc)"
fi

# --- malformed / relative entries warn once and are never fatal ------------
: >"$BINST"
EXTRA_ARGS=(--branch main --dry-run --no-wait)
run_branch_launcher \
    M2TW_BRANCH_REX_DIRS="bad-entry;main=relative/dir;main=$TMP/br-valid-rex" \
    >"$TMP/br-warn.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'branch targets: malformed/relative entries do not stop --dry-run'
else
    fail "branch targets: malformed/relative entries do not stop --dry-run (got $rc)"
fi
if [ "$(count_matches 'M2TW_BRANCH_REX_DIRS: ignoring' "$TMP/br-warn.log")" -eq 1 ]; then
    pass 'branch targets: invalid entries warn once per key'
else
    fail 'branch targets: invalid entries warn once per key'
fi
expect_grep 'branch targets: the warning names the first invalid entry' \
    "first: 'bad-entry'" "$TMP/br-warn.log"
expect_grep 'branch targets: a valid entry next to invalid ones still applies' \
    "post-build install: REX -> $TMP/br-valid-rex (branch target)" "$TMP/br-warn.log"

# The build path is unaffected by the same invalid entries.
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher \
    M2TW_BRANCH_REX_DIRS="oops;main=relative/dir;main=$TMP/br-valid-rex" \
    M2TW_INSTALL_AFTER_BUILD=0 >"$TMP/br-warn-build.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'branch targets: a build still succeeds with invalid entries present'
else
    fail "branch targets: a build still succeeds with invalid entries present (got $rc)"
fi
if grep -qxF "ARGS install --game rex --run latest --dir $TMP/br-valid-rex --json" "$BINST"; then
    pass 'branch targets: the valid entry installs after a build with invalid entries'
else
    fail 'branch targets: the valid entry installs after a build with invalid entries'
fi

# A relative DIR (including a ~ path: the launcher does not expand it) warns and
# is ignored, leaving no target for that branch.
: >"$BINST"
EXTRA_ARGS=(--branch main --dry-run --no-wait)
run_branch_launcher M2TW_BRANCH_REX_DIRS='main=relative/game/folder' \
    >"$TMP/br-relative.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] \
        && [ "$(count_matches 'M2TW_BRANCH_REX_DIRS: ignoring' "$TMP/br-relative.log")" -eq 1 ] \
        && grep -q 'relative DIRs are not supported' "$TMP/br-relative.log"; then
    pass 'branch targets: a relative DIR warns once and is ignored'
else
    fail "branch targets: a relative DIR warns once and is ignored (rc $rc)"
fi
expect_grep 'branch targets: the ignored relative DIR leaves no target' \
    'post-build install: REX -> none (no branch target; M2TW_INSTALL_AFTER_BUILD=0)' "$TMP/br-relative.log"

: >"$BINST"
EXTRA_ARGS=(--branch main --dry-run --no-wait)
run_branch_launcher M2TW_BRANCH_REX_DIRS='main=~/Games/Rome' \
    >"$TMP/br-tilde.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] \
        && [ "$(count_matches 'M2TW_BRANCH_REX_DIRS: ignoring' "$TMP/br-tilde.log")" -eq 1 ]; then
    pass 'branch targets: a ~ DIR is not expanded, warns and is ignored'
else
    fail "branch targets: a ~ DIR is not expanded, warns and is ignored (rc $rc)"
fi

# --- branch target install: exact args + copy-mode --copy-from -------------
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher \
    M2TW_BRANCH_REX_DIRS="main=$TMP/br-rex" \
    M2TW_BRANCH_M2EX_DIRS=" main = $TMP/br-m2ex ; " \
    M2TW_INSTALL_AFTER_BUILD=0 \
    M2TW_INSTALL_MODE=copy \
    M2TW_REX_VANILLA_DIR="$TMP/vanilla-rex" \
    M2TW_M2EX_VANILLA_DIR="$TMP/vanilla-m2ex" \
    M2TW_REX_GAME_DIR="$TMP/global-rex-ignored" \
    M2TW_M2EX_GAME_DIR="$TMP/global-m2ex-ignored" \
    >"$TMP/br-install.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'branch targets: a build with branch targets exits 0'
else
    fail "branch targets: a build with branch targets exits 0 (got $rc)"
fi
if [ "$(branch_installs)" -eq 2 ]; then
    pass 'branch targets: both configured games are installed'
else
    fail "branch targets: both configured games are installed ($(branch_installs) installs)"
fi
if grep -qxF "ARGS install --game rex --run latest --dir $TMP/br-rex --json --copy-from $TMP/vanilla-rex" "$BINST"; then
    pass 'branch targets: the REX install gets the exact --game/--run/--dir/--copy-from args'
else
    fail 'branch targets: the REX install gets the exact --game/--run/--dir/--copy-from args'
fi
if grep -qxF "ARGS install --game m2ex --run latest --dir $TMP/br-m2ex --json --copy-from $TMP/vanilla-m2ex" "$BINST"; then
    pass 'branch targets: the M2EX install gets the exact --game/--run/--dir/--copy-from args'
else
    fail 'branch targets: the M2EX install gets the exact --game/--run/--dir/--copy-from args'
fi
expect_no_grep 'branch targets: branch targets win over the configured global folders' \
    'global-rex-ignored' "$BINST"
expect_no_grep 'branch targets: branch targets win over the configured global folders (M2EX)' \
    'global-m2ex-ignored' "$BINST"
expect_grep 'branch targets: ARTIFACTS_ROOT is exported to the branch install' \
    "ART=$ART" "$BINST"
expect_grep 'branch targets: the install log names the branch target' \
    "branch target, branch main" "$TMP/br-install.log"

# --- branch target acts with the global auto-install off (no global folders)
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher \
    M2TW_BRANCH_REX_DIRS="main=$TMP/br-off-rex" \
    M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    >"$TMP/br-off.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && grep -qxF "ARGS install --game rex --run latest --dir $TMP/br-off-rex --json" "$BINST"; then
    pass 'branch targets: the branch target installs with M2TW_INSTALL_AFTER_BUILD=0'
else
    fail "branch targets: the branch target installs with M2TW_INSTALL_AFTER_BUILD=0 (rc $rc)"
fi

# --- precedence with the global auto-install on: branch wins, other game global
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher \
    M2TW_INSTALL_AFTER_BUILD=1 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="main=$TMP/br-win-rex" \
    M2TW_REX_GAME_DIR="$TMP/global-loses-rex" \
    M2TW_M2EX_GAME_DIR="$TMP/global-wins-m2ex" \
    >"$TMP/br-precedence.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] \
        && grep -qxF "ARGS install --game rex --run latest --dir $TMP/br-win-rex --json" "$BINST" \
        && grep -qxF "ARGS install --game m2ex --run latest --dir $TMP/global-wins-m2ex --json" "$BINST"; then
    pass 'branch targets: with auto-install on the branch target wins and the other game uses the global folder'
else
    fail "branch targets: with auto-install on the branch target wins and the other game uses the global folder (rc $rc)"
fi
expect_no_grep 'branch targets: the losing global REX folder is not used' \
    'global-loses-rex' "$BINST"

# --- global fallback still works when the branch has no target --------------
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher \
    M2TW_INSTALL_AFTER_BUILD=1 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="other=$TMP/other-branch-rex" \
    M2TW_REX_GAME_DIR="$TMP/global-fallback-rex" \
    M2TW_M2EX_GAME_DIR="$TMP/global-fallback-m2ex" \
    >"$TMP/br-fallback.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] \
        && grep -qxF "ARGS install --game rex --run latest --dir $TMP/global-fallback-rex --json" "$BINST" \
        && grep -qxF "ARGS install --game m2ex --run latest --dir $TMP/global-fallback-m2ex --json" "$BINST"; then
    pass 'branch targets: the global fallback is unchanged when auto-install is on'
else
    fail "branch targets: the global fallback is unchanged when auto-install is on (rc $rc)"
fi
expect_no_grep 'branch targets: another branch target is not used for the current branch' \
    'other-branch-rex' "$BINST"

# --- a branch with only one of the two targets: note for the other game -----
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher M2TW_BRANCH_REX_DIRS="main=$TMP/only-rex" \
    M2TW_INSTALL_AFTER_BUILD=0 >"$TMP/br-only.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ "$(branch_installs)" -eq 1 ] \
        && grep -qxF "ARGS install --game rex --run latest --dir $TMP/only-rex --json" "$BINST"; then
    pass 'branch targets: an REX-only branch installs only REX'
else
    fail "branch targets: an REX-only branch installs only REX (rc $rc)"
fi
expect_grep 'branch targets: an REX-only branch notes the M2EX skip' \
    'no branch target for M2EX and M2TW_INSTALL_AFTER_BUILD=0' "$TMP/br-only.log"

: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher M2TW_BRANCH_M2EX_DIRS="main=$TMP/only-m2ex" \
    M2TW_INSTALL_AFTER_BUILD=0 >"$TMP/br-only-m2ex.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ "$(branch_installs)" -eq 1 ] \
        && grep -qxF "ARGS install --game m2ex --run latest --dir $TMP/only-m2ex --json" "$BINST"; then
    pass 'branch targets: an M2EX-only branch installs only M2EX'
else
    fail "branch targets: an M2EX-only branch installs only M2EX (rc $rc)"
fi
expect_grep 'branch targets: an M2EX-only branch notes the REX skip' \
    'no branch target for REX and M2TW_INSTALL_AFTER_BUILD=0' "$TMP/br-only-m2ex.log"

# --- Steam-library branch target is refused (warning only, build still ok) --
: >"$BINST"
STEAM_REX="${FAKE_HOME}/.local/share/Steam/steamapps/common/Rome Total War Gold"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher M2TW_BRANCH_REX_DIRS="main=$STEAM_REX" \
    M2TW_INSTALL_AFTER_BUILD=0 >"$TMP/br-steam.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'branch targets: a Steam-library branch target still lets the build exit 0'
else
    fail "branch targets: a Steam-library branch target still lets the build exit 0 (got $rc)"
fi
expect_grep 'branch targets: the Steam-library branch target is refused' \
    'refusing Steam library target for rex' "$TMP/br-steam.log"
if [ ! -s "$BINST" ]; then pass 'branch targets: no installer runs for a Steam branch target'; else
    fail 'branch targets: no installer runs for a Steam branch target'
fi

# --- install failures stay warnings (build is still successful) -------------
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher FAKE_INSTALL_RC=1 \
    M2TW_BRANCH_REX_DIRS="main=$TMP/fail-rex" \
    M2TW_INSTALL_AFTER_BUILD=0 >"$TMP/br-fail-install.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'branch targets: a failing branch install is only a warning'
else
    fail "branch targets: a failing branch install is only a warning (got $rc)"
fi
expect_grep 'branch targets: the failed install is reported' \
    'failed (exit 1); the build itself is still published' "$TMP/br-fail-install.log"
if grep -qxF "ARGS install --game rex --run latest --dir $TMP/fail-rex --json" "$BINST"; then
    pass 'branch targets: the failing install was still attempted with the branch target'
else
    fail 'branch targets: the failing install was still attempted with the branch target'
fi

# --- a missing installer helper is only a warning for a branch target ------
NOPIPE="$TMP/branch-pipeline-noinstall"
mkdir -p "$NOPIPE/pipeline"
cp "$BP/pipeline/rex-build.sh" "$NOPIPE/pipeline/rex-build.sh"
cp "$BP/pipeline/rex-import-source.sh" "$NOPIPE/pipeline/rex-import-source.sh"
printf 'ARTIFACTS_ROOT=%s\nVM_NAME=nonexistent-test-vm\n' "$TMP/noinstall-default" \
    >"$NOPIPE/pipeline/config.env"
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher M2TW_PIPELINE_DIR="$NOPIPE" \
    M2TW_BRANCH_REX_DIRS="main=$TMP/noinstall-rex" \
    M2TW_INSTALL_AFTER_BUILD=0 >"$TMP/br-noinstall.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'branch targets: a missing installer helper does not fail the build'
else
    fail "branch targets: a missing installer helper does not fail the build (got $rc)"
fi
expect_grep 'branch targets: the missing installer is reported' \
    'requested by a per-branch install target but the installer is missing' \
    "$TMP/br-noinstall.log"
if [ ! -s "$BINST" ]; then
    pass 'branch targets: no installer runs when the helper is missing'
else
    fail 'branch targets: no installer runs when the helper is missing'
fi

# --- M2TW_TARGET filters which branch targets install ----------------------
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher \
    M2TW_TARGET=rex M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="main=$TMP/target-rex" \
    M2TW_BRANCH_M2EX_DIRS="main=$TMP/target-m2ex" \
    >"$TMP/br-target-filter.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ "$(branch_installs)" -eq 1 ] \
        && grep -qxF "ARGS install --game rex --run latest --dir $TMP/target-rex --json" "$BINST"; then
    pass 'branch targets: M2TW_TARGET=rex installs only the REX branch target'
else
    fail "branch targets: M2TW_TARGET=rex installs only the REX branch target (rc $rc)"
fi

# --- copy-mode --copy-from auto-detection now applies to the branch target --
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher FAKE_DETECT_PATH="$TMP/auto-vanilla" \
    M2TW_BRANCH_REX_DIRS="main=$TMP/auto-rex" \
    M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=copy \
    >"$TMP/br-detect.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] \
        && grep -qxF "ARGS install --game rex --run latest --dir $TMP/auto-rex --json --copy-from $TMP/auto-vanilla" "$BINST"; then
    pass 'branch targets: copy-mode auto-detection supplies --copy-from for the branch target'
else
    fail "branch targets: copy-mode auto-detection supplies --copy-from for the branch target (rc $rc)"
fi
expect_grep 'branch targets: the auto-detected base copy is reported' \
    "auto-detected base copy for rex: $TMP/auto-vanilla" "$TMP/br-detect.log"

# --- the install prompt lists the branch-resolved targets and branch name ---
BZ_BIN="$TMP/branch-zenity-bin"
mkdir -p "$BZ_BIN"
cat >"$BZ_BIN/zenity" <<EOF
#!/usr/bin/env bash
printf 'ZENITY %s\n' "\$*" >>"$BZLOG"
exit "\${FAKE_ZENITY_RC:-0}"
EOF
chmod +x "$BZ_BIN/zenity"
: >"$BZLOG"
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher PATH="$BZ_BIN:$PATH" DISPLAY=:0 FAKE_ZENITY_RC=0 \
    M2TW_INSTALL_PROMPT=1 M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="main=$TMP/prompt-branch-rex" \
    M2TW_BRANCH_M2EX_DIRS="main=$TMP/prompt-branch-m2ex" \
    >"$TMP/br-prompt-yes.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'branch targets: the install prompt yes run exits 0'
else
    fail "branch targets: the install prompt yes run exits 0 (got $rc)"
fi
expect_grep 'branch targets: the prompt dialog is shown' 'ZENITY --question' "$BZLOG"
expect_grep 'branch targets: the prompt names the branch-resolved target' \
    'branch main target' "$BZLOG"
expect_grep 'branch targets: the prompt names the REX branch folder' \
    'prompt-branch-rex' "$BZLOG"
expect_grep 'branch targets: the prompt names the M2EX branch folder' \
    'prompt-branch-m2ex' "$BZLOG"
expect_grep 'branch targets: accepting the prompt installs the REX branch target' \
    "ARGS install --game rex --run latest --dir $TMP/prompt-branch-rex --json" "$BINST"
expect_grep 'branch targets: accepting the prompt installs the M2EX branch target' \
    "ARGS install --game m2ex --run latest --dir $TMP/prompt-branch-m2ex --json" "$BINST"

: >"$BZLOG"
: >"$BINST"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher PATH="$BZ_BIN:$PATH" DISPLAY=:0 FAKE_ZENITY_RC=1 \
    M2TW_INSTALL_PROMPT=1 M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="main=$TMP/prompt-branch-rex" \
    M2TW_BRANCH_M2EX_DIRS="main=$TMP/prompt-branch-m2ex" \
    >"$TMP/br-prompt-no.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$BINST" ]; then
    pass 'branch targets: declining the prompt runs no branch install'
else
    fail "branch targets: declining the prompt runs no branch install (rc $rc)"
fi
expect_grep 'branch targets: declining the prompt is reported' \
    'post-build install skipped' "$TMP/br-prompt-no.log"

# --- multi-branch run installs each branch into its own target -------------
: >"$BINST"
EXTRA_ARGS=(--force --no-wait)
run_branch_launcher \
    M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="main=$TMP/multi-rex-main;beta=$TMP/multi-rex-beta" \
    >"$TMP/br-multi.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'branch targets: a multi-branch build with per-branch targets exits 0'
else
    fail "branch targets: a multi-branch build with per-branch targets exits 0 (got $rc)"
fi
if [ "$(branch_installs)" -eq 2 ]; then
    pass 'branch targets: a multi-branch run installs once per configured branch'
else
    fail "branch targets: a multi-branch run installs once per configured branch ($(branch_installs) installs)"
fi
if grep -qxF "ARGS install --game rex --run latest --dir $TMP/multi-rex-main --json" "$BINST" \
        && grep -qxF "ARGS install --game rex --run latest --dir $TMP/multi-rex-beta --json" "$BINST"; then
    pass 'branch targets: each branch installs into its own target folder'
else
    fail 'branch targets: each branch installs into its own target folder'
fi
expect_grep 'branch targets: the multi-branch summary counts both branches built' \
    'built 2, up-to-date 0' "$TMP/br-multi.log"

# ===========================================================================
# 14b. automatic headless game-load tests after a successful build (v0.0022)
# ===========================================================================
printf '\n--- after-build headless tests ---\n'
GLOG="$TMP/headless-helper.log"
GHELPER="$TMP/fake-game-load-test"
cat >"$GHELPER" <<GHEOF
#!/usr/bin/env bash
{
    printf 'ARGS'
    for arg in "\$@"; do printf ' %s' "\$arg"; done
    printf '\nOUTROOT=%s\n' "\${M2TW_TEST_OUT_ROOT:-}"
    printf 'DISPLAY=%s\n' "\${M2TW_TEST_DISPLAY:-}"
} >>"$GLOG"
exit "\${FAKE_HEADLESS_RC:-0}"
GHEOF
chmod +x "$GHELPER"
: >"$GLOG"

# OFF by default: a successful build+install does not run any test.
: >"$BINST"; : >"$GLOG"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher M2TW_GAME_LOAD_TEST_SH="$GHELPER" \
    M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="main=$TMP/hl-off-rex" >"$TMP/hl-off.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$GLOG" ]; then
    pass 'after-build headless tests: off by default (no helper run)'
else
    fail "after-build headless tests: off by default (rc $rc, log $(wc -l <"$GLOG" 2>/dev/null) lines)"
fi
expect_no_grep 'after-build headless tests: no test line when disabled' \
    'headless tests:' "$TMP/hl-off.log"

# Enabled for REX with selected cases: exact helper argv after the install.
: >"$BINST"; : >"$GLOG"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher M2TW_GAME_LOAD_TEST_SH="$GHELPER" M2TW_HEADLESS_TESTS=1 \
    M2TW_HEADLESS_TEST_GAMES=rex M2TW_HEADLESS_TEST_CASES="menu battle" \
    M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="main=$TMP/hl-rex" >"$TMP/hl-rex.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && grep -qxF "ARGS --test-menu --test-battle --test-game rex --test-rex-dir $TMP/hl-rex --test-mod data" "$GLOG"; then
    pass 'after-build headless tests: enabled run gets the exact case/game/folder/mod args (default mod data)'
else
    fail "after-build headless tests: enabled run gets the exact case/game/folder/mod args (rc $rc)"
fi
expect_grep 'after-build headless tests: the run announces itself first' \
    "headless tests: running 'menu battle' for 'rex' against the installed build" "$TMP/hl-rex.log"
expect_grep 'after-build headless tests: a passing run is reported' \
    'headless tests: PASS' "$TMP/hl-rex.log"

# Both games + optional settings are passed through, and the pass output root /
# display are exported to the helper.
: >"$BINST"; : >"$GLOG"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher M2TW_GAME_LOAD_TEST_SH="$GHELPER" M2TW_HEADLESS_TESTS=1 \
    M2TW_HEADLESS_TEST_GAMES="rex,m2ex" M2TW_HEADLESS_TEST_CASES="campaign" \
    M2TW_HEADLESS_TEST_CAMPAIGN=test_campaign M2TW_HEADLESS_TEST_MOD=mods/X \
    M2TW_HEADLESS_TEST_TIMEOUT=42 M2TW_HEADLESS_TEST_OUT_ROOT="$TMP/hl-out" \
    M2TW_HEADLESS_TEST_DISPLAY=:42 \
    M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="main=$TMP/hl-both-rex" \
    M2TW_BRANCH_M2EX_DIRS="main=$TMP/hl-both-m2ex" >"$TMP/hl-both.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] \
        && grep -qxF "ARGS --test-campaign --test-game both --test-rex-dir $TMP/hl-both-rex --test-m2ex-dir $TMP/hl-both-m2ex --test-mod mods/X --test-campaign-name test_campaign --test-timeout 42" "$GLOG"; then
    pass 'after-build headless tests: both games + optional settings use the exact helper args'
else
    fail "after-build headless tests: both games + optional settings use the exact helper args (rc $rc)"
fi
expect_grep 'after-build headless tests: M2TW_TEST_OUT_ROOT is exported to the helper' \
    "OUTROOT=$TMP/hl-out" "$GLOG"
expect_grep 'after-build headless tests: M2TW_TEST_DISPLAY is exported to the helper' \
    'DISPLAY=:42' "$GLOG"

# A failing helper is a warning only; the build still succeeds.
: >"$BINST"; : >"$GLOG"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher M2TW_GAME_LOAD_TEST_SH="$GHELPER" FAKE_HEADLESS_RC=3 \
    M2TW_HEADLESS_TESTS=1 M2TW_HEADLESS_TEST_GAMES=rex \
    M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="main=$TMP/hl-fail-rex" >"$TMP/hl-fail.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'after-build headless tests: a failing test does not fail the build'
else
    fail "after-build headless tests: a failing test does not fail the build (got $rc)"
fi
expect_grep 'after-build headless tests: the failure is a warning with the exit code' \
    'headless tests: FAILED (exit 3); the build itself is still published' "$TMP/hl-fail.log"

# Enabled but nothing installed: a clear warning, no helper run.
: >"$BINST"; : >"$GLOG"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher M2TW_GAME_LOAD_TEST_SH="$GHELPER" M2TW_HEADLESS_TESTS=1 \
    M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    >"$TMP/hl-noinstall.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$GLOG" ]; then
    pass 'after-build headless tests: no install means no helper run'
else
    fail "after-build headless tests: no install means no helper run (rc $rc)"
fi
expect_grep 'after-build headless tests: the skipped run explains how to enable installing' \
    'installed no game folder; skipping them (configure M2TW_INSTALL_AFTER_BUILD=1 or a per-branch install folder)' "$TMP/hl-noinstall.log"

# An invalid case list warns and skips the run (the build still succeeds).
: >"$BINST"; : >"$GLOG"
EXTRA_ARGS=(--branch main --force --no-wait)
run_branch_launcher M2TW_GAME_LOAD_TEST_SH="$GHELPER" M2TW_HEADLESS_TESTS=1 \
    M2TW_HEADLESS_TEST_GAMES=rex M2TW_HEADLESS_TEST_CASES=bogus \
    M2TW_INSTALL_AFTER_BUILD=0 M2TW_INSTALL_MODE=inplace \
    M2TW_BRANCH_REX_DIRS="main=$TMP/hl-badcase-rex" >"$TMP/hl-badcase.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$GLOG" ]; then
    pass 'after-build headless tests: an invalid case list skips the run safely'
else
    fail "after-build headless tests: an invalid case list skips the run safely (rc $rc)"
fi
expect_grep 'after-build headless tests: the unknown case is named' \
    "ignoring unknown test 'bogus'" "$TMP/hl-badcase.log"
expect_grep 'after-build headless tests: the empty selection is explained' \
    'no valid test case is selected' "$TMP/hl-badcase.log"

# --dry-run reports the configuration but never runs the helper.
: >"$BINST"; : >"$GLOG"
EXTRA_ARGS=(--branch main --dry-run --no-wait)
run_branch_launcher M2TW_GAME_LOAD_TEST_SH="$GHELPER" M2TW_HEADLESS_TESTS=1 \
    M2TW_HEADLESS_TEST_GAMES=rex M2TW_HEADLESS_TEST_CASES="menu campaign" \
    M2TW_INSTALL_AFTER_BUILD=1 M2TW_INSTALL_MODE=inplace \
    M2TW_REX_GAME_DIR="$TMP/hl-dry-rex" >"$TMP/hl-dry.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$GLOG" ]; then
    pass 'after-build headless tests: --dry-run reports but does not run them'
else
    fail "after-build headless tests: --dry-run reports but does not run them (rc $rc)"
fi
expect_grep 'after-build headless tests: --dry-run shows the configured tests' \
    'headless tests after a successful install: menu campaign for rex (M2TW_HEADLESS_TESTS=1)' "$TMP/hl-dry.log"

# ===========================================================================
# section 15: Windows build VM onboarding (v0.0017 Lead integration)
# ===========================================================================
# The launcher's --vm-check/--vm-setup modes delegate to the new
# launcher/m2tw-vm-setup.sh helper (covered by its own suite).  Here we check
# the integration contract with a fake helper: argv, exit codes, --json
# passthrough and the M2TW_VM_SETUP validation.  Nothing real is touched.
VM_HELPER="$TMP/fake-vm-helper.sh"
cat > "$VM_HELPER" <<'VMEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_VM_LOG:?}"
case "${1:-}" in
    check)
        if [ "${FAKE_VM_CHECK_OK:-0}" = 1 ]; then
            printf '{"schema":1,"ok":true,"managers":[{"id":"virtualbox","name":"VirtualBox","installed":true}],"build_vm":{"manager":"virtualbox","name":"windows11","found":true,"state":"poweroff"}}\n'
            exit 0
        fi
        printf '{"schema":1,"ok":false,"managers":[],"build_vm":{"name":"windows11","found":false}}\n'
        exit 1
        ;;
    setup) exit "${FAKE_VM_SETUP_RC:-0}" ;;
    *) exit 2 ;;
esac
VMEOF
chmod 0755 "$VM_HELPER"
VM_LOG="$TMP/vm-helper.log"
: >"$VM_LOG"

vm_launcher() { # ENV... -- launcher runs the real script with the fake helper
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state-vm" \
        M2TW_VM_SETUP_SH="$VM_HELPER" FAKE_VM_LOG="$VM_LOG" "$@" 9>&-
}

: >"$VM_LOG"
if vm_launcher FAKE_VM_CHECK_OK=1 \
        "$LAUNCHER_DIR/m2tw-latest-build" --vm-check --json >"$TMP/vm-check.json" 2>"$TMP/vm-check.err"; then
    pass 'vm-check: --json exits 0 when the fake manager and build VM are ready'
else
    fail 'vm-check: --json exits 0 when the fake manager and build VM are ready'
    sed -n '1,6p' "$TMP/vm-check.err" >&2 || true
fi
if python3 - "$TMP/vm-check.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding='utf-8'))
assert data['schema'] == 1 and data['ok'] is True
assert data['build_vm']['found'] is True
PY
then
    pass 'vm-check: --json is passed through with the helper JSON schema'
else
    fail 'vm-check: --json is passed through with the helper JSON schema'
fi
expect_grep 'vm-check: the helper receives the check verb' '^check' "$VM_LOG"
expect_no_grep 'vm-check: no VM-management verb reaches the helper' 'startvm\|controlvm' "$VM_LOG"

: >"$VM_LOG"
expect_rc 'vm-check: a not-ready VM exits 1' 1 \
    vm_launcher FAKE_VM_CHECK_OK=0 "$LAUNCHER_DIR/m2tw-latest-build" --vm-check
expect_grep 'vm-check: the human report says the VM is not ready' 'VM NOT READY' "$TMP/out"
expect_grep 'vm-check: the not-ready report names the guided setup' 'run the guided setup' "$TMP/out"

: >"$VM_LOG"
expect_rc 'vm-check: a missing helper is a clear preflight failure' 3 \
    env HOME="$FAKE_HOME" M2TW_CONFIG_FILE=/dev/null M2TW_STATE_DIR="$TMP/state-vm" \
        M2TW_VM_SETUP_SH="$TMP/no-such-vm-helper" \
        "$LAUNCHER_DIR/m2tw-latest-build" --vm-check
expect_grep 'vm-check: the missing-helper error names the helper' 'VM setup helper not found' "$TMP/out"

: >"$VM_LOG"
expect_rc 'vm-setup: the helper exit code is passed through' 2 \
    vm_launcher FAKE_VM_SETUP_RC=2 "$LAUNCHER_DIR/m2tw-latest-build" --vm-setup
expect_grep 'vm-setup: the helper receives the setup verb' '^setup' "$VM_LOG"

: >"$VM_LOG"
expect_rc 'M2TW_VM_SETUP rejects unknown values' 2 \
    vm_launcher M2TW_VM_SETUP=bogus "$LAUNCHER_DIR/m2tw-latest-build" --vm-check
expect_grep 'M2TW_VM_SETUP validation names the accepted values' 'invalid M2TW_VM_SETUP' "$TMP/out"
expect_rc '--json stays restricted to --space-plan/--vm-check/--branch-list' 2 \
    "$LAUNCHER_DIR/m2tw-latest-build" --json --status
expect_grep '--json misuse error mentions the valid modes' 'only valid with --space-plan, --vm-check or --branch-list' "$TMP/out"

# ===========================================================================
# summary
# ===========================================================================
printf '\n%s: %d passed, %d failed\n' "$(basename -- "$0")" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
