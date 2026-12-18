#!/usr/bin/env bash
# install.sh - point the live "M2TW Auto-Build (2022)" and "M2TW Build Manager"
# shortcuts at this repo.
#
# The live launcher, its headless game-load test helper and the icon are
# symlinks into the repository, so checking out a tag changes the version that
# actually runs.  The desktop entries are
# rendered from @HOME@ templates in launcher/ for the current user's $HOME, so
# the tracked templates never contain the builder's personal home path.  The
# GUI wrapper (~/.local/bin/m2tw-build-manager) is only linked when
# gui/m2tw-build-manager exists in this tool version.  The headless Modding
# CLI (~/.local/bin/m2tw-modding) is linked the same way when gui/m2tw-modding
# exists.
#
# Usage:
#   launcher/install.sh          install / refresh the live links and entries
#   launcher/install.sh --check  report drift; change nothing
#
# Run this after changing anything under launcher/ and in VERSIONING.md's
# "Live integration" section.  M2TW_REPO_DIR overrides the repo root (used by
# launcher/tests/run-tests.sh).

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
if [ -n "${M2TW_REPO_DIR:-}" ]; then
    REPO=$(cd -- "$M2TW_REPO_DIR" >/dev/null 2>&1 && pwd -P)
else
    REPO=$(cd -- "$SCRIPT_DIR/.." >/dev/null 2>&1 && pwd -P)
fi

LAUNCHER_SRC="$REPO/launcher/m2tw-latest-build"
GAME_LOAD_TEST_SRC="$REPO/launcher/m2tw-game-load-test"
DEPS_SRC="$REPO/launcher/m2tw-deps.sh"
ICON_SRC="$REPO/launcher/m2tw-autobuild.svg"
DESKTOP_AUTO_SRC="$REPO/launcher/m2tw-autobuild.desktop"
DESKTOP_GUI_SRC="$REPO/launcher/m2tw-build-manager.desktop"
ENV_SRC="$REPO/launcher/m2tw-latest-build.env"
GUI_WRAPPER_SRC="$REPO/gui/m2tw-build-manager"
MODDING_WRAPPER_SRC="$REPO/gui/m2tw-modding"

# --- tool version -----------------------------------------------------------
# Same source of truth as the launcher: the repo's root VERSION file, then
# `git describe --tags --always` for checkouts without it, else "unknown".
tool_version() {
    local value=""
    if [ -r "$REPO/VERSION" ]; then
        value=$(sed -n '1p' "$REPO/VERSION" 2>/dev/null | tr -d '[:space:]')
    fi
    if [ -z "$value" ]; then
        value=$(git -C "$REPO" describe --tags --always 2>/dev/null || true)
    fi
    printf '%s' "${value:-unknown}"
}
TOOL_VERSION=$(tool_version)

BIN="$HOME/.local/bin/m2tw-latest-build"
BIN_GAME_LOAD_TEST="$HOME/.local/bin/m2tw-game-load-test"
BIN_GUI="$HOME/.local/bin/m2tw-build-manager"
BIN_MODDING="$HOME/.local/bin/m2tw-modding"
ICON="$HOME/.local/share/icons/hicolor/scalable/apps/m2tw-autobuild.svg"
DESKTOP_AUTO="$HOME/Desktop/m2tw-autobuild.desktop"
APPS_AUTO="$HOME/.local/share/applications/m2tw-autobuild.desktop"
DESKTOP_GUI="$HOME/Desktop/m2tw-build-manager.desktop"
APPS_GUI="$HOME/.local/share/applications/m2tw-build-manager.desktop"
ENV="$HOME/.config/m2tw-latest-build.env"

MODE=${1:-install}
case "$MODE" in
    install|--check) ;;
    *) printf 'usage: %s [--check]\n' "$(basename -- "$0")" >&2; exit 2 ;;
esac
CHECK=0
[ "$MODE" = "--check" ] && CHECK=1

DRIFT=0
ok() { printf 'ok      %s\n' "$1"; }
info() { printf 'info    %s\n' "$1"; }
drift() { printf 'DRIFT   %s\n' "$1"; DRIFT=$((DRIFT + 1)); }

# --- desktop entry templates ------------------------------------------------
# Every tracked .desktop file is an @HOME@ template: @HOME@ is replaced with the
# current user's $HOME when the entry is installed.  Refuse to install a file
# that has no marker, so a hard-coded home path can never silently come back.
require_template() { # SRC
    if [ ! -f "$1" ]; then
        printf 'missing repo file: %s\n' "$1" >&2
        return 1
    fi
    if ! grep -q -- '@HOME@' "$1"; then
        printf 'error: %s is not an @HOME@ template (refusing to install it verbatim)\n' "$1" >&2
        return 1
    fi
}

render_desktop() { # SRC -> rendered entry on stdout
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        printf '%s\n' "${line//@HOME@/$HOME}"
    done <"$1"
}

rendered_differs() { # LIVE SRC -> 0 equal, 1 differs, 2 cannot render
    local live=$1 src=$2 tmp rc=0
    tmp=$(mktemp "${TMPDIR:-/tmp}/m2tw-render.XXXXXX") || return 2
    if ! render_desktop "$src" >"$tmp" 2>/dev/null; then
        rc=2
    elif ! cmp -s -- "$live" "$tmp"; then
        rc=1
    fi
    rm -f "$tmp"
    return "$rc"
}

# --- check helpers ----------------------------------------------------------
check_link() { # LIVE TARGET
    local live=$1 target=$2
    if [ -L "$live" ] && [ "$(readlink -f -- "$live")" = "$(readlink -f -- "$target")" ]; then
        ok "$live -> $target"
    else
        drift "$live is not a symlink to $target"
    fi
}

check_desktop() { # LIVE SRC
    local live=$1 src=$2 rc=0
    if [ ! -f "$src" ]; then
        drift "$src missing"
        return 0
    fi
    if [ ! -e "$live" ]; then
        drift "$live missing (it should be rendered from $src)"
        return 0
    fi
    rendered_differs "$live" "$src" || rc=$?
    case "$rc" in
        0) ok "$live = rendered $src" ;;
        1) drift "$live differs from rendered $src (run install.sh)" ;;
        *) drift "$live cannot be compared: $src is not an @HOME@ template" ;;
    esac
}

check_env() {
    if [ -e "$ENV" ]; then
        info "$ENV present (per-user settings; template is $ENV_SRC)"
    else
        info "$ENV missing (optional; launcher falls back to defaults)"
    fi
}

# --- install helpers --------------------------------------------------------
install_desktop() { # SRC DEST
    local tmp
    require_template "$1" || exit 3
    tmp=$(mktemp "${TMPDIR:-/tmp}/m2tw-desktop.XXXXXX") || {
        printf 'error: cannot create a temporary file\n' >&2
        exit 3
    }
    render_desktop "$1" >"$tmp"
    install -m 0755 -- "$tmp" "$2"
    rm -f "$tmp"
}

install_gui_link() {
    if [ -f "$GUI_WRAPPER_SRC" ]; then
        ln -sfn -- "$GUI_WRAPPER_SRC" "$BIN_GUI"
    elif [ -L "$BIN_GUI" ]; then
        # The GUI wrapper is not part of this tool version: drop our stale link.
        rm -f -- "$BIN_GUI"
        info "removed stale GUI link $BIN_GUI (gui/m2tw-build-manager is not present)"
    elif [ -e "$BIN_GUI" ]; then
        info "$BIN_GUI exists but is not our symlink and the GUI wrapper is absent; leaving it alone"
    fi
}

install_modding_link() {
    if [ -f "$MODDING_WRAPPER_SRC" ]; then
        ln -sfn -- "$MODDING_WRAPPER_SRC" "$BIN_MODDING"
    elif [ -L "$BIN_MODDING" ]; then
        rm -f -- "$BIN_MODDING"
        info "removed stale modding CLI link $BIN_MODDING (gui/m2tw-modding is not present)"
    elif [ -e "$BIN_MODDING" ]; then
        info "$BIN_MODDING exists but is not our symlink and the modding wrapper is absent; leaving it alone"
    fi
}

# --- check ------------------------------------------------------------------
if [ "$CHECK" -eq 1 ]; then
    info "tool version: $TOOL_VERSION"
    require_template "$DESKTOP_AUTO_SRC" || DRIFT=$((DRIFT + 1))
    require_template "$DESKTOP_GUI_SRC" || DRIFT=$((DRIFT + 1))
    check_link "$BIN" "$LAUNCHER_SRC"
    if [ -f "$GAME_LOAD_TEST_SRC" ]; then
        check_link "$BIN_GAME_LOAD_TEST" "$GAME_LOAD_TEST_SRC"
    else
        info "$GAME_LOAD_TEST_SRC missing (headless game-load tests not installed)"
    fi
    check_link "$ICON" "$ICON_SRC"
    if [ -f "$DEPS_SRC" ] && [ -x "$DEPS_SRC" ]; then
        ok "$DEPS_SRC is executable"
    else
        drift "$DEPS_SRC is missing or not executable"
    fi
    check_desktop "$DESKTOP_AUTO" "$DESKTOP_AUTO_SRC"
    check_desktop "$APPS_AUTO" "$DESKTOP_AUTO_SRC"
    check_desktop "$DESKTOP_GUI" "$DESKTOP_GUI_SRC"
    check_desktop "$APPS_GUI" "$DESKTOP_GUI_SRC"
    if [ -f "$GUI_WRAPPER_SRC" ]; then
        check_link "$BIN_GUI" "$GUI_WRAPPER_SRC"
    elif [ -L "$BIN_GUI" ]; then
        drift "$BIN_GUI is a stale GUI link (gui/m2tw-build-manager is not present)"
    else
        ok "$BIN_GUI not needed (gui/m2tw-build-manager is not in this tool version)"
    fi
    if [ -f "$MODDING_WRAPPER_SRC" ]; then
        check_link "$BIN_MODDING" "$MODDING_WRAPPER_SRC"
    elif [ -L "$BIN_MODDING" ]; then
        drift "$BIN_MODDING is a stale modding CLI link (gui/m2tw-modding is not present)"
    else
        ok "$BIN_MODDING not needed (gui/m2tw-modding is not in this tool version)"
    fi
    check_env
    if [ "$DRIFT" -ne 0 ]; then
        printf 'DRIFT: %d item(s); run %s to fix\n' "$DRIFT" "$0" >&2
        exit 1
    fi
    echo 'all live integration paths are current'
    exit 0
fi

# --- install ----------------------------------------------------------------
for src in "$LAUNCHER_SRC" "$GAME_LOAD_TEST_SRC" "$ICON_SRC" "$DESKTOP_AUTO_SRC" "$DESKTOP_GUI_SRC" "$ENV_SRC"; do
    [ -f "$src" ] || { printf 'missing repo file: %s\n' "$src" >&2; exit 3; }
done
require_template "$DESKTOP_AUTO_SRC" || exit 3
require_template "$DESKTOP_GUI_SRC" || exit 3

mkdir -p -- "$(dirname -- "$BIN")" "$(dirname -- "$ICON")" \
             "$(dirname -- "$DESKTOP_AUTO")" "$(dirname -- "$APPS_AUTO")" \
             "$(dirname -- "$ENV")"

# The live launcher runs through the symlink, so the repo file must be
# executable; only fix the mode when it is actually wrong.
if [ ! -x "$LAUNCHER_SRC" ]; then
    chmod 0755 -- "$LAUNCHER_SRC"
fi
if [ -f "$DEPS_SRC" ] && [ ! -x "$DEPS_SRC" ]; then
    chmod 0755 -- "$DEPS_SRC"
fi
if [ ! -x "$GAME_LOAD_TEST_SRC" ]; then
    chmod 0755 -- "$GAME_LOAD_TEST_SRC"
fi

ln -sfn -- "$LAUNCHER_SRC" "$BIN"
ln -sfn -- "$GAME_LOAD_TEST_SRC" "$BIN_GAME_LOAD_TEST"
ln -sfn -- "$ICON_SRC" "$ICON"
install_desktop "$DESKTOP_AUTO_SRC" "$DESKTOP_AUTO"
install_desktop "$DESKTOP_AUTO_SRC" "$APPS_AUTO"
install_desktop "$DESKTOP_GUI_SRC" "$DESKTOP_GUI"
install_desktop "$DESKTOP_GUI_SRC" "$APPS_GUI"
install_gui_link
install_modding_link

if [ ! -e "$ENV" ]; then
    install -m 0644 -- "$ENV_SRC" "$ENV"
    echo "created $ENV from the tracked template"
fi

echo
printf 'installed (m2tw-latest-build %s):\n' "$TOOL_VERSION"
printf '  %s -> %s\n' "$BIN" "$LAUNCHER_SRC"
printf '  %s -> %s\n' "$BIN_GAME_LOAD_TEST" "$GAME_LOAD_TEST_SRC"
printf '  %s -> %s\n' "$ICON" "$ICON_SRC"
printf '  %s = rendered from %s\n' "$DESKTOP_AUTO" "$DESKTOP_AUTO_SRC"
printf '  %s = rendered from %s\n' "$APPS_AUTO" "$DESKTOP_AUTO_SRC"
printf '  %s = rendered from %s\n' "$DESKTOP_GUI" "$DESKTOP_GUI_SRC"
printf '  %s = rendered from %s\n' "$APPS_GUI" "$DESKTOP_GUI_SRC"
if [ -f "$GUI_WRAPPER_SRC" ]; then
    printf '  %s -> %s\n' "$BIN_GUI" "$GUI_WRAPPER_SRC"
else
    printf '  %s not linked (gui/m2tw-build-manager is not in this tool version)\n' "$BIN_GUI"
fi
if [ -f "$MODDING_WRAPPER_SRC" ]; then
    printf '  %s -> %s\n' "$BIN_MODDING" "$MODDING_WRAPPER_SRC"
else
    printf '  %s not linked (gui/m2tw-modding is not in this tool version)\n' "$BIN_MODDING"
fi
