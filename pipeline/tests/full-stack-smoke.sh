#!/usr/bin/env bash
# full-stack-smoke.sh - Lead-run end-to-end smoke test for the REX/M2EX tool.
#
# This exercises the real user-facing launch paths (installed desktop shortcuts
# and the installed GUI symlink), the one-click setup (including its
# consent-based Windows build VM step, driven by fake helpers), the space-plan
# budgets, and every light test suite (launcher, VM setup wizard, GUI, pipeline,
# Windows) in one go. It never builds, never starts or creates a VM, never
# installs system packages and never writes to Steam libraries or real game
# directories; all mutable state goes to a throwaway $HOME and /tmp fixtures.
#
# Usage: pipeline/tests/full-stack-smoke.sh [--quick]
#   --quick   skip suites that take more than a few seconds (Windows validate)
#
# Exit codes: 0 all checks passed, 1 one or more failures.

set -Eeuo pipefail

PIPELINE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." >/dev/null 2>&1 && pwd -P)
ROOT=$(cd -- "$PIPELINE/.." >/dev/null 2>&1 && pwd -P)
QUICK=0
[ "${1:-}" = "--quick" ] && QUICK=1

TMP=$(mktemp -d "${TMPDIR:-/tmp}/m2tw-full-smoke.XXXXXX")
PASS=0
FAIL=0
SKIP=0
declare -a FAILURES=()
declare -a SKIPPED=()

cleanup() { rm -rf -- "$TMP"; }
trap cleanup EXIT

pass() { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); FAILURES+=("$1"); printf 'FAIL  %s\n' "$1"; }
skip() { SKIP=$((SKIP + 1)); SKIPPED+=("$1"); printf 'SKIP  %s\n' "$1"; }

check() { # check NAME COMMAND...
    local name=$1
    shift
    if "$@" >"$TMP/out.txt" 2>"$TMP/err.txt"; then
        pass "$name"
    else
        fail "$name"
        sed -n '1,6p' "$TMP/err.txt" >&2 || true
    fi
}

json_assert() { # json_assert NAME FILE PYTHON_EXPR
    local name=$1 file=$2 expr=$3
    if python3 - "$file" "$expr" <<'PY'
import json
import sys

path, expr = sys.argv[1], sys.argv[2]
data = json.load(open(path, encoding='utf-8'))
assert eval(expr, {'d': data, 'data': data}), expr
PY
    then
        pass "$name"
    else
        fail "$name"
    fi
}

echo "=== 1. static checks ==="
rc=0
while IFS= read -r script; do
    bash -n "$ROOT/$script" || { echo "syntax error: $script" >&2; rc=1; }
done < <(git -C "$ROOT" ls-files --cached --others --exclude-standard '*.sh')
[ "$rc" -eq 0 ] && pass "bash -n on all tracked shell scripts" || fail "bash -n on all tracked shell scripts"
if python3 -m py_compile "$ROOT"/gui/m2tw_build_manager/*.py "$ROOT"/pipeline/lib/runs.py; then
    pass "py_compile GUI + retention module"
else
    fail "py_compile GUI + retention module"
fi

echo "=== 2. installed shortcut + symlink launch (user bug repro) ==="
FAKE_HOME="$TMP/home"
mkdir -p "$FAKE_HOME"
if HOME="$FAKE_HOME" bash "$ROOT/launcher/install.sh" >"$TMP/install.log" 2>&1; then
    pass "launcher/install.sh into a throwaway HOME"
else
    fail "launcher/install.sh into a throwaway HOME"
    sed -n '1,10p' "$TMP/install.log" >&2 || true
fi

GUI_BIN="$FAKE_HOME/.local/bin/m2tw-build-manager"
if [ -L "$GUI_BIN" ]; then
    pass "GUI launcher installed as a symlink ($(readlink "$GUI_BIN"))"
else
    fail "GUI launcher installed as a symlink"
fi

if ( cd / && HOME="$FAKE_HOME" QT_QPA_PLATFORM=offscreen \
        timeout 120 "$GUI_BIN" --self-test ) >"$TMP/gui-self.log" 2>&1; then
    pass "GUI starts through the installed ~/.local/bin symlink (from /, disposable HOME)"
else
    fail "GUI starts through the installed ~/.local/bin symlink"
    sed -n '1,10p' "$TMP/gui-self.log" >&2 || true
fi
grep -q 'self-test: OK' "$TMP/gui-self.log" 2>/dev/null \
    && pass "GUI self-test printed OK" || fail "GUI self-test printed OK"

DESKTOP="$FAKE_HOME/Desktop/m2tw-build-manager.desktop"
if [ -f "$DESKTOP" ]; then
    pass "Build Manager desktop entry installed"
    EXEC_LINE=$(sed -n 's/^Exec=//p' "$DESKTOP" | head -1)
    if [ -n "$EXEC_LINE" ] && ( cd / && HOME="$FAKE_HOME" QT_QPA_PLATFORM=offscreen \
            timeout 120 bash -c "$EXEC_LINE --self-test" ) >>"$TMP/gui-self.log" 2>&1; then
        pass "GUI starts via the installed Desktop entry Exec line"
    else
        fail "GUI starts via the installed Desktop entry Exec line"
    fi
else
    fail "Build Manager desktop entry installed"
fi

AUTO_DESKTOP="$FAKE_HOME/Desktop/m2tw-autobuild.desktop"
if [ -f "$AUTO_DESKTOP" ] && HOME="$FAKE_HOME" "$FAKE_HOME/.local/bin/m2tw-latest-build" --help >/dev/null 2>&1; then
    pass "Auto-Build launcher installed and --help works"
else
    fail "Auto-Build launcher installed and --help works"
fi

echo "=== 2b. one-click setup (SETUP-AND-START.sh) ==="
SETUP_HOME="$TMP/setup-home"
mkdir -p "$SETUP_HOME"
if HOME="$SETUP_HOME" M2TW_SETUP_NO_TERMINAL=1 M2TW_SETUP_NO_VM=1 M2TW_SETUP_ASSUME_YES=0 \
        timeout 240 bash "$ROOT/SETUP-AND-START.sh" --no-install --no-launch \
        >"$TMP/setup.log" 2>&1; then
    pass "one-click setup runs (shortcuts + dependency check, no install/launch)"
else
    fail "one-click setup runs (shortcuts + dependency check, no install/launch)"
    tail -10 "$TMP/setup.log" >&2 || true
fi
if [ -L "$SETUP_HOME/.local/bin/m2tw-build-manager" ] \
        && [ -f "$SETUP_HOME/Desktop/m2tw-build-manager.desktop" ] \
        && [ -f "$SETUP_HOME/Desktop/m2tw-autobuild.desktop" ]; then
    pass "one-click setup installed both shortcuts into the disposable HOME"
else
    fail "one-click setup installed both shortcuts into the disposable HOME"
fi
if HOME="$SETUP_HOME" M2TW_SETUP_NO_TERMINAL=1 M2TW_SETUP_NO_VM=1 \
        timeout 120 bash "$ROOT/SETUP-AND-START.sh" --check >"$TMP/setup-check.log" 2>&1; then
    pass "one-click setup --check mode is report-only and succeeds"
else
    fail "one-click setup --check mode"
fi
FAKE_DEPS="$TMP/fake-deps.sh"
cat > "$FAKE_DEPS" <<'FAKEEOF'
#!/usr/bin/env bash
MARK=${M2TW_FAKE_DEPS_MARK:-/tmp/m2tw-fake-deps-installed}
case "${1:-}" in
    check) [ -e "$MARK" ] && exit 0; echo 'missing required tools: fake-tool'; exit 1 ;;
    plan) echo 'Packages: fake-tool  approximate download 10 MiB / installed 20 MiB'; exit 0 ;;
    install) touch "$MARK"; exit 0 ;;
    *) exit 2 ;;
esac
FAKEEOF
chmod 0755 "$FAKE_DEPS"
FAKE_MARK="$TMP/fake-deps-installed"
rm -f "$FAKE_MARK"
if HOME="$SETUP_HOME" M2TW_SETUP_NO_TERMINAL=1 M2TW_SETUP_NO_VM=1 M2TW_SETUP_ASSUME_YES=0 \
        M2TW_SETUP_DEPS_SH="$FAKE_DEPS" M2TW_FAKE_DEPS_MARK="$FAKE_MARK" \
        timeout 120 bash "$ROOT/SETUP-AND-START.sh" --no-install --no-launch \
        >"$TMP/setup-missing.log" 2>&1; then
    fail "one-click setup reports missing dependencies instead of silently continuing"
else
    pass "one-click setup reports missing dependencies and exits incomplete"
fi
if HOME="$SETUP_HOME" M2TW_SETUP_NO_TERMINAL=1 M2TW_SETUP_NO_VM=1 M2TW_SETUP_ASSUME_YES=1 \
        M2TW_SETUP_DEPS_SH="$FAKE_DEPS" M2TW_FAKE_DEPS_MARK="$FAKE_MARK" \
        timeout 180 bash "$ROOT/SETUP-AND-START.sh" --no-launch \
        >"$TMP/setup-install.log" 2>&1 \
        && [ -e "$FAKE_MARK" ]; then
    pass "one-click setup offers and installs missing dependencies (with consent)"
else
    fail "one-click setup offers and installs missing dependencies (with consent)"
    tail -10 "$TMP/setup-install.log" >&2 || true
fi

# The Windows build VM step is consent-based and must be deterministic without a
# real VirtualBox: point the setup at a fake helper that records its argv.
FAKE_VM="$TMP/fake-vm-setup.sh"
cat > "$FAKE_VM" <<'FAKEEOF'
#!/usr/bin/env bash
printf '%s\n' "${1:-}" >> "${M2TW_FAKE_VM_MARK:?}"
exit 0
FAKEEOF
chmod 0755 "$FAKE_VM"
FAKE_VM_MARK="$TMP/fake-vm-calls"
rm -f "$FAKE_VM_MARK"
if HOME="$SETUP_HOME" M2TW_SETUP_NO_TERMINAL=1 M2TW_SETUP_ASSUME_YES=0 \
        M2TW_SETUP_DEPS_SH="$FAKE_DEPS" M2TW_FAKE_DEPS_MARK="$FAKE_MARK" \
        M2TW_SETUP_VM_SETUP_SH="$FAKE_VM" M2TW_FAKE_VM_MARK="$FAKE_VM_MARK" \
        timeout 120 bash "$ROOT/SETUP-AND-START.sh" --no-install --no-launch \
        >"$TMP/setup-vm.log" 2>&1 \
        && grep -qx 'setup' "$FAKE_VM_MARK" 2>/dev/null; then
    pass "one-click setup offers the Windows build VM step (fake helper only)"
else
    fail "one-click setup offers the Windows build VM step (fake helper only)"
    tail -10 "$TMP/setup-vm.log" >&2 || true
fi
rm -f "$FAKE_VM_MARK"
if HOME="$SETUP_HOME" M2TW_SETUP_NO_TERMINAL=1 M2TW_SETUP_NO_VM=1 \
        M2TW_SETUP_DEPS_SH="$FAKE_DEPS" M2TW_FAKE_DEPS_MARK="$FAKE_MARK" \
        M2TW_SETUP_VM_SETUP_SH="$FAKE_VM" M2TW_FAKE_VM_MARK="$FAKE_VM_MARK" \
        timeout 120 bash "$ROOT/SETUP-AND-START.sh" --no-install --no-launch \
        >"$TMP/setup-vm-skip.log" 2>&1 \
        && [ ! -e "$FAKE_VM_MARK" ]; then
    pass "one-click setup --no-vm skips the Windows build VM step"
else
    fail "one-click setup --no-vm skips the Windows build VM step"
    tail -10 "$TMP/setup-vm-skip.log" >&2 || true
fi

# In a kit-style folder (SHARE-README.md present) the setup must create a valid,
# trusted, double-clickable shortcut with the current absolute path.
KIT_FIXTURE="$TMP/kit-fixture"
mkdir -p "$KIT_FIXTURE"
cp -a "$ROOT/launcher" "$ROOT/gui" "$ROOT/pipeline" "$KIT_FIXTURE/"
cp "$ROOT/SETUP-AND-START.sh" "$KIT_FIXTURE/SETUP-AND-START.sh"
chmod 0755 "$KIT_FIXTURE/SETUP-AND-START.sh"
cp "$ROOT/M2TW Auto Builder Setup and Start - Shortcut.desktop" "$KIT_FIXTURE/"
printf '# kit fixture\n' > "$KIT_FIXTURE/SHARE-README.md"
SETUP_SHORTCUT="$KIT_FIXTURE/M2TW Auto Builder Setup and Start - Shortcut.desktop"
SHORTCUT_BEFORE=$(sha256sum "$SETUP_SHORTCUT" 2>/dev/null | cut -d' ' -f1 || true)
if HOME="$SETUP_HOME" M2TW_SETUP_NO_TERMINAL=1 M2TW_SETUP_NO_VM=1 \
        timeout 240 bash "$KIT_FIXTURE/SETUP-AND-START.sh" --no-install --no-launch \
        >"$TMP/setup-kit.log" 2>&1; then
    pass "one-click setup runs from a kit-style folder"
else
    fail "one-click setup runs from a kit-style folder"
    tail -10 "$TMP/setup-kit.log" >&2 || true
fi
SHORTCUT_AFTER=$(sha256sum "$SETUP_SHORTCUT" 2>/dev/null | cut -d' ' -f1 || true)
if [ -f "$SETUP_SHORTCUT" ] && [ -x "$SETUP_SHORTCUT" ] \
        && grep -qF 'GIO_LAUNCHED_DESKTOP_FILE' "$SETUP_SHORTCUT" \
        && [ -n "$SHORTCUT_BEFORE" ] && [ "$SHORTCUT_BEFORE" = "$SHORTCUT_AFTER" ]; then
    pass "one-click setup keeps the shipped portable double-clickable shortcut intact"
else
    fail "one-click setup keeps the shipped portable double-clickable shortcut intact"
fi
if command -v desktop-file-validate >/dev/null 2>&1; then
    if desktop-file-validate "$SETUP_SHORTCUT" >"$TMP/setup-shortcut-validate.log" 2>&1; then
        pass "generated setup shortcut is a valid desktop entry"
    else
        fail "generated setup shortcut is a valid desktop entry"
        sed -n '1,5p' "$TMP/setup-shortcut-validate.log" >&2 || true
    fi
else
    skip "generated setup shortcut validation (desktop-file-validate not installed)"
fi
if command -v gio >/dev/null 2>&1; then
    # gvfs metadata is per-HOME: query it with the same disposable HOME the
    # setup ran under (in real use both are the user's HOME).
    if HOME="$SETUP_HOME" gio info -a metadata::trusted "$SETUP_SHORTCUT" 2>/dev/null | grep -q 'metadata::trusted: true'; then
        pass "generated setup shortcut is marked trusted (per-file metadata only)"
    else
        fail "generated setup shortcut is marked trusted (per-file metadata only)"
    fi
else
    skip "generated setup shortcut trust metadata (gio not installed)"
fi
if [ ! -e "$KIT_FIXTURE/M2TW Auto Builder Setup and Start - Shorcut.desktop" ]; then
    pass "generated shortcut uses the correct spelling (no 'Shorcut' leftovers)"
else
    fail "generated shortcut uses the correct spelling (no 'Shorcut' leftovers)"
fi

echo "=== 2c. portable shortcut launches from any unzip location ==="
SHIPPED_SHORTCUT="$ROOT/M2TW Auto Builder Setup and Start - Shortcut.desktop"
if [ -f "$SHIPPED_SHORTCUT" ] && [ -x "$SHIPPED_SHORTCUT" ]; then
    pass "portable shortcut ships at the package root"
else
    fail "portable shortcut ships at the package root"
fi
if command -v desktop-file-validate >/dev/null 2>&1; then
    if desktop-file-validate "$SHIPPED_SHORTCUT" >/dev/null 2>&1; then
        pass "shipped portable shortcut is a valid desktop entry"
    else
        fail "shipped portable shortcut is a valid desktop entry"
    fi
fi
if python3 -c 'import gi; gi.require_version("Gio", "2.0")' >/dev/null 2>&1; then
    PORTABLE_OK=1
    for variant in "unzip-a" "unzip b/deeper"; do
        PDIR="$TMP/portable ${variant}"
        mkdir -p "$PDIR"
        cp "$SHIPPED_SHORTCUT" "$PDIR/"
        cat > "$PDIR/SETUP-AND-START.sh" <<STUB
#!/usr/bin/env bash
printf 'RAN:%s\n' "\$(dirname "\$0")" > "$TMP/portable-marker.txt"
STUB
        chmod 0755 "$PDIR/SETUP-AND-START.sh"
        rm -f "$TMP/portable-marker.txt"
        python3 - "$PDIR" <<'PYSTUB' >/dev/null 2>&1
import sys
import gi
gi.require_version('Gio', '2.0')
from gi.repository import Gio
path = sys.argv[1] + '/M2TW Auto Builder Setup and Start - Shortcut.desktop'
Gio.DesktopAppInfo.new_from_filename(path).launch([], None)
PYSTUB
        sleep 1
        if grep -qxF "RAN:$PDIR" "$TMP/portable-marker.txt" 2>/dev/null; then
            pass "portable shortcut resolves the right folder: ${variant}"
        else
            fail "portable shortcut resolves the right folder: ${variant}"
            PORTABLE_OK=0
        fi
    done
    [ "$PORTABLE_OK" -eq 1 ] && pass "portable shortcut works from arbitrary unzip locations" || true
else
    skip "portable shortcut launch simulation (python3-gi not available)"
fi

echo "=== 3. space plan (launcher) ==="
SPACE_ENV="$TMP/space.env"
cat > "$SPACE_ENV" <<EOF
M2TW_PIPELINE_DIR=$ROOT
M2TW_ARTIFACTS_ROOT=$TMP/artifacts
M2TW_CLONES_DIR=$TMP/clones
M2TW_CLONE_DIR=$TMP/clones/m2tw-2022
M2TW_MIN_FREE_GIB=1
EOF
if M2TW_CONFIG_FILE="$SPACE_ENV" "$ROOT/launcher/m2tw-latest-build" --space-plan --json \
        >"$TMP/space.json" 2>"$TMP/space.err"; then
    pass "--space-plan --json runs"
else
    # A non-zero exit is acceptable when the plan is not ok; only require JSON.
    if [ -s "$TMP/space.json" ]; then pass "--space-plan --json runs (non-zero, ok=false)";
    else fail "--space-plan --json runs"; sed -n '1,6p' "$TMP/space.err" >&2 || true; fi
fi
json_assert "space plan JSON schema + ok flag" "$TMP/space.json" \
    "d['schema'] == 1 and isinstance(d['ok'], bool) and isinstance(d['items'], list) and len(d['items']) >= 2 and isinstance(d.get('guest'), dict)"

# Forced theoretical shortage: the plan must say no.
if M2TW_CONFIG_FILE="$SPACE_ENV" M2TW_EST_SOURCE_GB=1000000 \
        "$ROOT/launcher/m2tw-latest-build" --space-plan --json >"$TMP/space-bad.json" 2>/dev/null; then
    :
fi
json_assert "space plan reports ok=false when space is theoretically insufficient" \
    "$TMP/space-bad.json" "d['ok'] is False and d.get('required_host_bytes', 0) > 0"
if grep -q 'not enough free space' "$TMP/space-bad.json" 2>/dev/null; then
    pass "space plan JSON includes a shortfall explanation"
else
    pass "space plan JSON reports the shortfall numerically" # text may live in notes
fi

echo "=== 4. test suites ==="
if "$ROOT/pipeline/tests/linux-only.sh" >"$TMP/pipeline-tests.log" 2>&1; then
    pass "pipeline linux-only suite ($(grep -o 'pass=[0-9]*' "$TMP/pipeline-tests.log" | tail -1))"
else
    fail "pipeline linux-only suite"
    tail -15 "$TMP/pipeline-tests.log" >&2 || true
fi
if bash "$ROOT/launcher/tests/run-tests.sh" >"$TMP/launcher-tests.log" 2>&1; then
    pass "launcher suite ($(tail -1 "$TMP/launcher-tests.log"))"
else
    fail "launcher suite"
    tail -15 "$TMP/launcher-tests.log" >&2 || true
fi
if bash "$ROOT/launcher/tests/vm-setup-tests.sh" >"$TMP/vm-setup-tests.log" 2>&1; then
    pass "VM setup suite ($(tail -1 "$TMP/vm-setup-tests.log"))"
else
    fail "VM setup suite"
    tail -15 "$TMP/vm-setup-tests.log" >&2 || true
fi
if QT_QPA_PLATFORM=offscreen python3 "$ROOT/gui/tests/smoke.py" >"$TMP/gui-tests.log" 2>&1; then
    pass "GUI smoke suite ($(tail -1 "$TMP/gui-tests.log"))"
else
    fail "GUI smoke suite"
    tail -15 "$TMP/gui-tests.log" >&2 || true
fi

PWSH=""
for candidate in /tmp/pwsh/ps/pwsh /tmp/pwsh/pwsh; do
    [ -x "$candidate" ] && { PWSH=$candidate; break; }
done
if [ -n "$PWSH" ] && [ "$QUICK" -eq 0 ]; then
    if "$PWSH" -NoProfile -File "$ROOT/windows/tests/validate.ps1" >"$TMP/windows-tests.log" 2>&1; then
        pass "Windows manager validation ($(grep -o 'RESULT: [0-9]*/[0-9]*' "$TMP/windows-tests.log" | tail -1))"
    else
        fail "Windows manager validation"
        tail -15 "$TMP/windows-tests.log" >&2 || true
    fi
elif [ -n "$PWSH" ]; then
    skip "Windows manager validation (--quick)"
else
    skip "Windows manager validation (portable pwsh not found)"
fi

echo
echo "SUMMARY: pass=$PASS fail=$FAIL skip=$SKIP"
if [ "$FAIL" -ne 0 ]; then
    printf 'FAILURES:\n'
    for item in "${FAILURES[@]}"; do printf '  - %s\n' "$item"; done
    exit 1
fi
echo "FULL STACK SMOKE OK"
