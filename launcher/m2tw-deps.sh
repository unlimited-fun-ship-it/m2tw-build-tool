#!/usr/bin/env bash
# m2tw-deps.sh - Linux dependency check/plan/install for the REX/M2EX build tool.
#
# What it does:
#   check    report which required/optional commands are present or missing
#   plan     show the packages that would be installed plus the approximate
#            download / installed size (from `apt-get --print-uris` on
#            Debian/Ubuntu/Mint, or `pacman -Si` on Arch/CachyOS; never root)
#   install  install the missing required packages with apt-get or pacman -S,
#            using sudo (terminal) or pkexec (--gui), then re-check the result
#
# Usage:
#   m2tw-deps.sh check   [--json] [--profile host|gui|all] [--only PACKAGE]
#   m2tw-deps.sh plan    [--json] [--profile host|gui|all] [--only PACKAGE]
#   m2tw-deps.sh install [--yes] [--gui] [--json] [--profile host|gui|all] [--only PACKAGE]
#
#   --only PACKAGE restricts check/plan/install to the item(s) that provide
#   PACKAGE (its command name or one of its package names), for example
#   `--only virtualbox`.  It lets another tool offer to install a single
#   dependency; without --only the behaviour is unchanged.
#
# Profiles:
#   host  what launcher/m2tw-latest-build needs on the Linux host (git, gh,
#         python3, rsync, openssh client, 7z, VirtualBox, ...)
#   gui   what gui/m2tw-build-manager needs (Python 3 + PyQt5; zenity optional)
#   all   union of host and gui
#
# Supported package managers (detected automatically, or forced with
# M2TW_PKG_MANAGER):
#   apt     Debian, Ubuntu, Linux Mint, ...  (apt-get)
#   pacman  Arch Linux, CachyOS, ...         (pacman)
# Arch/CachyOS package names differ for some tools (for example gh is
# github-cli and python3 is python); those are mapped automatically, so the
# `packages` lists report the names of the detected manager.
#
# Environment:
#   M2TW_APT_GET      apt-get binary to use (default: apt-get).  Tests point
#                     this at a fake script; it must behave like apt-get.
#   M2TW_PACMAN       pacman binary to use (default: pacman); same for tests.
#   M2TW_PKG_MANAGER  apt|pacman: force a package manager (default: auto).
#
# Exit codes:
#   0  all required dependencies present (check/plan) or install succeeded
#   1  required dependencies missing (check/plan) or install failed
#   2  usage error
#   3  install cannot elevate privileges (no sudo/pkexec or no terminal)
#
# The size numbers are the package manager's own estimates, not measurements;
# they are only shown to help decide whether to install.  check/plan never
# install anything, they only read package metadata.
#
# This file is sourced by nothing; it is executed directly (or through bash).

set -uo pipefail
export LC_ALL=C

PROG=${0##*/}
MODE=""
PROFILE=host
JSON=0
YES=0
GUI=0
ONLY=""
ONLY_SET=0

# The apt binary can be overridden for tests; keep it as a word list so a path
# with no spaces still works and extra apt flags are possible.
_apt_get_str=${M2TW_APT_GET:-apt-get}
# shellcheck disable=SC2206 # intentional word splitting of a command line
APT_GET_CMD=($_apt_get_str)
# pacman is used on Arch/CachyOS; M2TW_PACMAN overrides it the same way.
_pacman_str=${M2TW_PACMAN:-pacman}
# shellcheck disable=SC2206 # intentional word splitting of a command line
PACMAN_CMD=($_pacman_str)

# Which package manager this host uses.  M2TW_PKG_MANAGER forces one (tests);
# otherwise apt wins when it is installed and pacman is the fallback.  When
# neither is installed the tool still reports/installs gracefully (unsupported).
PKG_MANAGER=""
detect_pkg_manager() {
    local forced=${M2TW_PKG_MANAGER:-}
    case "$forced" in
        apt|pacman)
            PKG_MANAGER=$forced
            return 0
            ;;
        '') ;;
        *)
            err "invalid M2TW_PKG_MANAGER: $forced (apt|pacman)"
            exit 2
            ;;
    esac
    if command -v apt-get >/dev/null 2>&1 || [ -n "${M2TW_APT_GET:-}" ]; then
        PKG_MANAGER=apt
    elif command -v pacman >/dev/null 2>&1 || [ -n "${M2TW_PACMAN:-}" ]; then
        PKG_MANAGER=pacman
    else
        PKG_MANAGER=unsupported
    fi
}

# pkg_for_manager APT_PACKAGE_NAME — the package name for the detected manager.
# The profile tables keep the Debian/Ubuntu names, so the apt path stays
# byte-compatible; only the known Arch/CachyOS renames are translated.
pkg_for_manager() {
    if [ "$PKG_MANAGER" != pacman ]; then
        printf '%s' "$1"
        return 0
    fi
    case "$1" in
        gh)             printf 'github-cli' ;;
        python3)        printf 'python' ;;
        openssh-client) printf 'openssh' ;;
        7zip)           printf '7zip' ;;
        libnotify-bin)  printf 'libnotify' ;;
        python3-pyqt5)  printf 'python-pyqt5' ;;
        pkexec)         printf 'polkit' ;;
        virtualbox)     printf 'virtualbox' ;;
        *)              printf '%s' "$1" ;;
    esac
}

# --- profile item tables ----------------------------------------------------
# Items are checked in declaration order.  An item is one of:
#   command  - checked with `command -v`
#   py       - a Python module, checked with `python3 -c 'import <module>'`
ITEM_CMD=()
ITEM_PKGS=()
ITEM_REQ=()
ITEM_REASON=()
ITEM_KIND=()
ITEM_MOD=()

# --- small helpers ----------------------------------------------------------
err() { printf '[m2tw-deps] %s\n' "$*" >&2; }

# Detect the package manager now, so an invalid M2TW_PKG_MANAGER is a usage
# error before any output, and every later step agrees on the manager.
detect_pkg_manager

usage() {
    cat <<'EOF'
m2tw-deps.sh - Linux dependency check/plan/install for the REX/M2EX build tool.

Usage:
  m2tw-deps.sh check   [--json] [--profile host|gui|all] [--only PACKAGE]
  m2tw-deps.sh plan    [--json] [--profile host|gui|all] [--only PACKAGE]
  m2tw-deps.sh install [--yes] [--gui] [--json] [--profile host|gui|all] [--only PACKAGE]

Profiles:
  host  what launcher/m2tw-latest-build needs on the Linux host
  gui   what gui/m2tw-build-manager needs (Python 3 + PyQt5, zenity optional)
  all   union of host and gui

--only PACKAGE restricts the report/plan/install to the item(s) that provide
PACKAGE (its command name or one of its package names, e.g. --only virtualbox).
The default (no --only) is unchanged: every item of the profile is considered.
Unknown PACKAGE names are a usage error (exit 2).

check/plan never install anything.  plan shows the approximate download and
installed sizes from the detected package manager: apt-get --print-uris on
Debian/Ubuntu/Linux Mint, pacman -Si on Arch/CachyOS.  install uses apt-get or
pacman -S, with sudo in a terminal or pkexec with --gui.  Arch/CachyOS package
names are mapped automatically (for example gh -> github-cli, python3 ->
python).

Environment:
  M2TW_APT_GET      apt-get binary to use (default: apt-get)
  M2TW_PACMAN       pacman binary to use (default: pacman)
  M2TW_PKG_MANAGER  apt|pacman: force a package manager (default: auto-detect)

Exit codes: 0 dependencies present / install ok, 1 dependencies missing /
install failed, 2 usage, 3 cannot elevate privileges.
EOF
}

usage_short() {
    printf 'usage: %s check|plan|install [--json] [--yes] [--gui] [--profile host|gui|all] [--only PACKAGE]\n' "$PROG" >&2
}

json_string() { # json_string VALUE -> "value" (values are internal constants)
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    printf '"%s"' "$s"
}

bool_str() { if [ "${1:-0}" -eq 1 ]; then printf 'true'; else printf 'false'; fi; }

human_to_bytes() { # human_to_bytes "18.6 kB" -> integer bytes (empty on bad input)
    printf '%s' "$1" | awk '
        {
            n = $1
            gsub(/,/, "", n)
            u = $2
            mult = 1
            if (u == "kB") mult = 1000
            else if (u == "MB") mult = 1000000
            else if (u == "GB") mult = 1000000000
            else if (u == "KiB") mult = 1024
            else if (u == "MiB") mult = 1048576
            else if (u == "GiB") mult = 1073741824
            printf "%.0f", n * mult
        }'
}

fmt_bytes() {
    awk -v b="${1:-0}" 'BEGIN {
        if (b >= 1073741824) printf "%.1f GiB", b / 1073741824
        else if (b >= 1048576) printf "%.1f MiB", b / 1048576
        else if (b >= 1024) printf "%.1f KiB", b / 1024
        else printf "%d B", b
    }'
}

# --- profiles ---------------------------------------------------------------
add_item() { # CMD PACKAGES(space list) REQUIRED(1/0) REASON
    ITEM_CMD+=("$1")
    ITEM_PKGS+=("$2")
    ITEM_REQ+=("$3")
    ITEM_REASON+=("$4")
    ITEM_KIND+=("cmd")
    ITEM_MOD+=("")
}

add_py_item() { # LABEL MODULE PACKAGES REQUIRED REASON
    ITEM_CMD+=("$1")
    ITEM_PKGS+=("$3")
    ITEM_REQ+=("$4")
    ITEM_REASON+=("$5")
    ITEM_KIND+=("py")
    ITEM_MOD+=("$2")
}

profile_host() {
    add_item bash        bash           1 'the launcher and every pipeline script are bash scripts'
    add_item git         git            1 'fetch the private m2tw source mirror'
    add_item gh          gh             1 'GitHub CLI login for the private m2tw repo (an SSH M2TW_REPO_URL is the alternative)'
    add_item python3     python3        1 'pipeline helpers (lib/runs.py) and JSON handling'
    add_item rsync       rsync          1 'copy a base game install before overlaying a build'
    add_item ssh         openssh-client 1 'control the Windows build VM over SSH'
    add_item scp         openssh-client 1 'copy build bundles to the Windows build VM'
    add_item flock       util-linux     1 'single-instance locks for the launcher and pipeline'
    add_item 7z          '7zip'         1 'unpack source archives and inspect built packages'
    add_item curl        curl           1 'network diagnostics and downloads used by tooling'
    add_item tar         tar            1 'handle .tar/.tgz source and share archives'
    add_item gzip        gzip           1 'handle compressed source archives'
    add_item unzip       unzip          1 'import .zip source trees'
    add_item df          coreutils      1 'free-space preflight checks'
    add_item VBoxManage  virtualbox     1 'start/stop the Windows 11 build VM'
    add_item notify-send libnotify-bin  0 'desktop notifications (optional; the launcher works without them)'
}

profile_gui() {
    add_item python3 python3      1 'the build manager GUI is a Python 3 program'
    add_py_item PyQt5 PyQt5 python3-pyqt5 1 'the build manager window is built with PyQt5'
    add_item pkexec pkexec        1 'graphical privilege prompt to install dependencies'
    add_item zenity zenity        0 'simple fallback dialogs when the GUI is not running (optional)'
}

profile_all() {
    profile_host
    profile_gui
}

dedupe_items() { # keep the first occurrence of every command, in order
    local -a c=() p=() r=() re=() k=() m=()
    local i key seen=" "
    for i in "${!ITEM_CMD[@]}"; do
        key=${ITEM_CMD[$i]}
        case "$seen" in
            *" $key "*) continue ;;
        esac
        seen+=" $key "
        c+=("${ITEM_CMD[$i]}")
        p+=("${ITEM_PKGS[$i]}")
        r+=("${ITEM_REQ[$i]}")
        re+=("${ITEM_REASON[$i]}")
        k+=("${ITEM_KIND[$i]}")
        m+=("${ITEM_MOD[$i]}")
    done
    ITEM_CMD=("${c[@]}")
    ITEM_PKGS=("${p[@]}")
    ITEM_REQ=("${r[@]}")
    ITEM_REASON=("${re[@]}")
    ITEM_KIND=("${k[@]}")
    ITEM_MOD=("${m[@]}")
}

build_profile() {
    case "$PROFILE" in
        host) profile_host ;;
        gui)  profile_gui ;;
        all)  profile_all ;;
    esac
    dedupe_items
}

# filter_items_only — apply --only PACKAGE after the profile is built: keep the
# items whose command is PACKAGE or whose package list contains it (in the
# detected manager's names; the un-mapped apt name is accepted too, so
# `--only virtualbox` works on both apt and pacman hosts).  The default path
# (ONLY empty) does not touch the item tables at all, so existing invocations
# keep their exact behaviour.
filter_items_only() {
    [ -n "$ONLY" ] || return 0
    local -a c=() p=() r=() re=() k=() m=()
    local i pkg hit matched=0
    for i in "${!ITEM_CMD[@]}"; do
        hit=0
        [ "${ITEM_CMD[$i]}" = "$ONLY" ] && hit=1
        if [ "$hit" -eq 0 ]; then
            for pkg in ${ITEM_PKGS[$i]}; do
                if [ "$pkg" = "$ONLY" ] || [ "$(pkg_for_manager "$pkg")" = "$ONLY" ]; then
                    hit=1
                    break
                fi
            done
        fi
        [ "$hit" -eq 1 ] || continue
        matched=1
        c+=("${ITEM_CMD[$i]}")
        p+=("${ITEM_PKGS[$i]}")
        r+=("${ITEM_REQ[$i]}")
        re+=("${ITEM_REASON[$i]}")
        k+=("${ITEM_KIND[$i]}")
        m+=("${ITEM_MOD[$i]}")
    done
    if [ "$matched" -eq 0 ]; then
        err "unknown --only package: $ONLY"
        printf '  valid names are a command or package of the %s profile, e.g. virtualbox\n' \
            "$PROFILE" >&2
        exit 2
    fi
    ITEM_CMD=("${c[@]}")
    ITEM_PKGS=("${p[@]}")
    ITEM_REQ=("${r[@]}")
    ITEM_REASON=("${re[@]}")
    ITEM_KIND=("${k[@]}")
    ITEM_MOD=("${m[@]}")
}

# --- presence detection -----------------------------------------------------
item_present() { # INDEX
    local i=$1
    case "${ITEM_KIND[$i]}" in
        py)
            command -v python3 >/dev/null 2>&1 || return 1
            python3 -c "import ${ITEM_MOD[$i]}" >/dev/null 2>&1 || return 1
            return 0
            ;;
        *)
            command -v -- "${ITEM_CMD[$i]}" >/dev/null 2>&1
            return
            ;;
    esac
}

MISSING=()
MISSING_OPT=()
PRESENT=()

scan_items() {
    MISSING=()
    MISSING_OPT=()
    PRESENT=()
    local i
    for i in "${!ITEM_CMD[@]}"; do
        if item_present "$i"; then
            PRESENT+=("$i")
        elif [ "${ITEM_REQ[$i]}" -eq 1 ]; then
            MISSING+=("$i")
        else
            MISSING_OPT+=("$i")
        fi
    done
}

# --- JSON fragments ---------------------------------------------------------
json_present_array() {
    local i first=1
    printf '['
    for i in "${PRESENT[@]}"; do
        [ "$first" -eq 1 ] || printf ','
        first=0
        json_string "${ITEM_CMD[$i]}"
    done
    printf ']'
}

json_missing_array() { # KIND req|opt
    local kind=$1 i list first=1
    if [ "$kind" = req ]; then list=("${MISSING[@]}"); else list=("${MISSING_OPT[@]}"); fi
    printf '['
    for i in "${list[@]}"; do
        [ "$first" -eq 1 ] || printf ','
        first=0
        printf '{"command":'
        json_string "${ITEM_CMD[$i]}"
        printf ',"packages":['
        local p first_pkg=1
        for p in ${ITEM_PKGS[$i]}; do
            [ "$first_pkg" -eq 1 ] || printf ','
            first_pkg=0
            json_string "$(pkg_for_manager "$p")"
        done
        printf '],"required":%s' "$(bool_str "${ITEM_REQ[$i]}")"
        if [ "${ITEM_KIND[$i]}" = py ]; then
            printf ',"check":'
            json_string "python3 -c 'import ${ITEM_MOD[$i]}'"
        fi
        printf ',"reason":'
        json_string "${ITEM_REASON[$i]}"
        printf '}'
    done
    printf ']'
}

emit_json_check() {
    local ok=1
    [ "${#MISSING[@]}" -eq 0 ] || ok=0
    printf '{"schema":1,"profile":"%s","ok":%s,"present":' "$PROFILE" "$(bool_str "$ok")"
    json_present_array
    printf ',"missing":'
    json_missing_array req
    printf ',"missing_optional":'
    json_missing_array opt
    printf '}\n'
}

# --- apt size estimation ----------------------------------------------------
# apt_sizes PKG... -> one line "download_bytes install_bytes result"
# result is ok or unavailable.  Never needs root; never installs anything.
apt_sizes() {
    local out rc=0 dl_text="" il_text="" dl="" il=""
    if [ "$#" -eq 0 ]; then
        printf '0 0 ok'
        return 0
    fi
    out=$("${APT_GET_CMD[@]}" --print-uris --yes install --no-install-recommends "$@" 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then
        # Keep the first line for the caller's notes (apt errors go to stderr).
        printf '0 0 unavailable'
        return 0
    fi
    dl_text=$(printf '%s\n' "$out" | awk '
        /^Need to get / {
            line = $0
            sub(/^Need to get /, "", line)
            sub(/ of archives.*/, "", line)
        }
        END { print line }')
    il_text=$(printf '%s\n' "$out" | awk '
        /^After this operation, / {
            line = $0
            sub(/^After this operation, /, "", line)
            sub(/ of additional disk space.*/, "", line)
        }
        END { print line }')
    [ -n "$dl_text" ] && dl=$(human_to_bytes "$dl_text")
    [ -n "$il_text" ] && il=$(human_to_bytes "$il_text")
    if [ -z "$dl" ] || [ "$dl" -eq 0 ]; then
        # Fallback: sum the per-deb sizes printed with --print-uris.
        dl=$(printf '%s\n' "$out" | awk '/^\x27/ && $3 ~ /^[0-9]+$/ { sum += $3 } END { printf "%.0f", sum + 0 }')
    fi
    [ -n "$dl" ] || dl=0
    if [ -z "$il" ] || [ "$il" -eq 0 ]; then
        il=$dl
    fi
    printf '%s %s ok' "$dl" "$il"
}

# --- pacman size estimation -------------------------------------------------
# pacman_sizes PKG... -> one line "download_bytes install_bytes result"
# Sizes come from the sync database metadata (`pacman -Si`): "Download Size"
# and "Installed Size", summed over the packages.  The values are normally
# unquoted ("10.11 MiB") but a quoted value is tolerated too ("10.11 MiB").
# result is ok or unavailable.  Never needs root; never installs anything.
pacman_sizes() {
    local out rc=0 dl=0 il=0 value bytes
    if [ "$#" -eq 0 ]; then
        printf '0 0 ok'
        return 0
    fi
    out=$("${PACMAN_CMD[@]}" -Si "$@" 2>/dev/null) || rc=$?
    if [ "$rc" -ne 0 ] || [ -z "$out" ]; then
        printf '0 0 unavailable'
        return 0
    fi
    while IFS= read -r value; do
        [ -n "$value" ] || continue
        bytes=$(human_to_bytes "$value")
        [ -n "$bytes" ] && dl=$((dl + bytes))
    done <<<"$(printf '%s\n' "$out" | sed -nE 's/^[[:space:]]*Download Size[[:space:]]*:[[:space:]]*//p' | tr -d '"')"
    while IFS= read -r value; do
        [ -n "$value" ] || continue
        bytes=$(human_to_bytes "$value")
        [ -n "$bytes" ] && il=$((il + bytes))
    done <<<"$(printf '%s\n' "$out" | sed -nE 's/^[[:space:]]*Installed Size[[:space:]]*:[[:space:]]*//p' | tr -d '"')"
    printf '%s %s ok' "$dl" "$il"
}

# Planned packages: union of the package lists of missing required items,
# counted once (ssh/scp share openssh-client).  Fills PLAN_PKGS and
# PLAN_ITEM_PKGS (index -> space-separated packages allocated to that item).
PLAN_PKGS=()
PLAN_ITEM_PKGS=()

collect_plan_packages() {
    PLAN_PKGS=()
    PLAN_ITEM_PKGS=()
    local -A claimed=()
    local i p
    for i in "${MISSING[@]}"; do
        local -a own=()
        for p in ${ITEM_PKGS[$i]}; do
            # The plan always speaks the detected manager's package names (the
            # apt names on Debian/Ubuntu/Mint, the pacman names on Arch).
            p=$(pkg_for_manager "$p")
            if [ -z "${claimed[$p]:-}" ]; then
                claimed[$p]=1
                PLAN_PKGS+=("$p")
                own+=("$p")
            fi
        done
        PLAN_ITEM_PKGS[$i]="${own[*]:-}"
    done
}

# Compute total + per-item estimates.  Sets PLAN_DL, PLAN_IL, PLAN_SOURCE and
# PLAN_DETAILS ("cmd|pkgs|dl|il" lines).
PLAN_DL=0
PLAN_IL=0
PLAN_SOURCE=not-needed
PLAN_DETAILS=()

compute_plan_sizes() {
    PLAN_DL=0
    PLAN_IL=0
    PLAN_SOURCE=not-needed
    PLAN_DETAILS=()
    if [ "${#PLAN_PKGS[@]}" -eq 0 ]; then
        return 0
    fi
    case "$PKG_MANAGER" in
        pacman)      compute_plan_sizes_pacman ;;
        unsupported) PLAN_SOURCE=unavailable ;;
        *)           compute_plan_sizes_apt ;;
    esac
}

# compute_plan_sizes_apt — the original apt-get --print-uris path.
compute_plan_sizes_apt() {
    local dl il res
    read -r dl il res <<<"$(apt_sizes "${PLAN_PKGS[@]}")"
    if [ "$res" != ok ]; then
        PLAN_SOURCE=unavailable
        PLAN_DL=0
        PLAN_IL=0
        return 0
    fi
    PLAN_SOURCE="apt-get --print-uris"
    PLAN_DL=${dl:-0}
    PLAN_IL=${il:-0}
    if [ "${#MISSING[@]}" -eq 1 ]; then
        # One item owns every package; no need for a second apt run.
        local only=${MISSING[0]}
        PLAN_DETAILS+=("${ITEM_CMD[$only]}|${PLAN_PKGS[*]}|$PLAN_DL|$PLAN_IL")
        return 0
    fi
    local i pkgs idl iil ires
    for i in "${MISSING[@]}"; do
        pkgs=${PLAN_ITEM_PKGS[$i]:-}
        [ -n "$pkgs" ] || continue
        read -r idl iil ires <<<"$(apt_sizes $pkgs)"
        [ "$ires" = ok ] || { idl=0; iil=0; }
        PLAN_DETAILS+=("${ITEM_CMD[$i]}|$pkgs|${idl:-0}|${iil:-0}")
    done
}

# compute_plan_sizes_pacman — the same structure with `pacman -Si` sizes.
compute_plan_sizes_pacman() {
    local dl il res
    read -r dl il res <<<"$(pacman_sizes "${PLAN_PKGS[@]}")"
    if [ "$res" != ok ]; then
        PLAN_SOURCE=unavailable
        PLAN_DL=0
        PLAN_IL=0
        return 0
    fi
    PLAN_SOURCE="pacman -Si"
    PLAN_DL=${dl:-0}
    PLAN_IL=${il:-0}
    if [ "${#MISSING[@]}" -eq 1 ]; then
        local only=${MISSING[0]}
        PLAN_DETAILS+=("${ITEM_CMD[$only]}|${PLAN_PKGS[*]}|$PLAN_DL|$PLAN_IL")
        return 0
    fi
    local i pkgs idl iil ires
    for i in "${MISSING[@]}"; do
        pkgs=${PLAN_ITEM_PKGS[$i]:-}
        [ -n "$pkgs" ] || continue
        read -r idl iil ires <<<"$(pacman_sizes $pkgs)"
        [ "$ires" = ok ] || { idl=0; iil=0; }
        PLAN_DETAILS+=("${ITEM_CMD[$i]}|$pkgs|${idl:-0}|${iil:-0}")
    done
}

# --- plan JSON --------------------------------------------------------------
json_plan_details() {
    local first=1 entry cmd pkgs dl il
    printf '['
    for entry in "${PLAN_DETAILS[@]}"; do
        IFS='|' read -r cmd pkgs dl il <<<"$entry"
        [ "$first" -eq 1 ] || printf ','
        first=0
        printf '{"command":'
        json_string "$cmd"
        printf ',"packages":['
        local first_pkg=1 p
        for p in $pkgs; do
            [ "$first_pkg" -eq 1 ] || printf ','
            first_pkg=0
            json_string "$p"
        done
        printf '],"download_bytes":%s,"install_bytes":%s}' "${dl:-0}" "${il:-0}"
    done
    printf ']'
}

json_plan_notes() {
    local first=1 note
    printf '['
    for note in "$@"; do
        [ "$first" -eq 1 ] || printf ','
        first=0
        json_string "$note"
    done
    printf ']'
}

emit_json_plan() {
    local ok=1
    [ "${#MISSING[@]}" -eq 0 ] || ok=0
    collect_plan_packages
    compute_plan_sizes
    printf '{"schema":1,"profile":"%s","ok":%s,"present":' "$PROFILE" "$(bool_str "$ok")"
    json_present_array
    printf ',"missing":'
    json_missing_array req
    printf ',"missing_optional":'
    json_missing_array opt
    printf ',"packages":['
    local first=1 p
    for p in "${PLAN_PKGS[@]}"; do
        [ "$first" -eq 1 ] || printf ','
        first=0
        json_string "$p"
    done
    printf '],"download_bytes":%s,"install_bytes":%s,"source":' "${PLAN_DL:-0}" "${PLAN_IL:-0}"
    json_string "$PLAN_SOURCE"
    printf ',"details":'
    json_plan_details
    printf ',"notes":'
    if [ "${#PLAN_PKGS[@]}" -eq 0 ]; then
        json_plan_notes 'all required dependencies are already present'
    elif [ "$PLAN_SOURCE" = unavailable ]; then
        case "$PKG_MANAGER" in
            pacman)
                json_plan_notes "size estimate unavailable: '${PACMAN_CMD[*]} -Si' failed or pacman is not installed" \
                                'install will use the system package manager; sizes are unknown'
                ;;
            unsupported)
                json_plan_notes 'no supported package manager (apt-get or pacman) was found' \
                                "install these packages with your package manager: ${PLAN_PKGS[*]}"
                ;;
            *)
                json_plan_notes "size estimate unavailable: '${APT_GET_CMD[*]} --print-uris' failed or apt is not installed" \
                                'install will use the system package manager; sizes are unknown'
                ;;
        esac
    elif [ "$PKG_MANAGER" = pacman ]; then
        json_plan_notes 'sizes are pacman -Si estimates, not measured values' \
                        'shared packages are counted once in the totals'
    else
        json_plan_notes 'sizes are apt estimates, not measured values' \
                        'shared packages are counted once in the totals'
    fi
    printf '}\n'
}

# --- human output -----------------------------------------------------------
# item_packages_display INDEX — the item's packages in the detected manager's
# names (identical to the apt names on Debian/Ubuntu/Mint).
item_packages_display() {
    local i=$1 p out=""
    for p in ${ITEM_PKGS[$i]}; do
        out+="${out:+ }$(pkg_for_manager "$p")"
    done
    printf '%s' "$out"
}

print_missing_human() {
    local i p
    for i in "${MISSING[@]}"; do
        printf '  MISSING  %s\n' "${ITEM_CMD[$i]}"
        printf '             packages: %s\n' "$(item_packages_display "$i")"
        printf '             reason:   %s\n' "${ITEM_REASON[$i]}"
    done
    for i in "${MISSING_OPT[@]}"; do
        printf '  optional %s (%s) - works without it\n' "${ITEM_CMD[$i]}" "$(item_packages_display "$i")"
    done
}

print_check_human() {
    local i
    printf 'dependency check (profile %s):\n' "$PROFILE"
    for i in "${PRESENT[@]}"; do
        printf '  ok       %s\n' "${ITEM_CMD[$i]}"
    done
    print_missing_human
    if [ "${#MISSING[@]}" -eq 0 ]; then
        printf 'all required dependencies are present (profile %s)\n' "$PROFILE"
    else
        printf '%d required dependency(ies) missing; run: %s plan --profile %s\n' \
            "${#MISSING[@]}" "$PROG" "$PROFILE"
    fi
}

print_plan_human() {
    local i
    printf 'dependency plan (profile %s):\n' "$PROFILE"
    if [ "${#PRESENT[@]}" -gt 0 ]; then
        printf '  present:'
        for i in "${PRESENT[@]}"; do printf ' %s' "${ITEM_CMD[$i]}"; done
        printf '\n'
    fi
    print_missing_human
    collect_plan_packages
    compute_plan_sizes
    if [ "${#PLAN_PKGS[@]}" -eq 0 ]; then
        printf 'nothing to install: all required dependencies are present.\n'
        return 0
    fi
    printf '\ninstall plan:\n'
    printf '  packages: %s\n' "${PLAN_PKGS[*]}"
    case "$PLAN_SOURCE" in
        "apt-get --print-uris"|"pacman -Si")
            printf '  download: %s (approximate)\n' "$(fmt_bytes "$PLAN_DL")"
            printf '  install:  %s (approximate)\n' "$(fmt_bytes "$PLAN_IL")"
            ;;
        *)
            case "$PKG_MANAGER" in
                pacman)
                    printf '  download: unknown (pacman size estimate unavailable)\n'
                    ;;
                unsupported)
                    printf '  download: unknown (no supported package manager found)\n'
                    ;;
                *)
                    printf '  download: unknown (apt size estimate unavailable)\n'
                    ;;
            esac
            printf '  install:  unknown\n'
            ;;
    esac
    printf '  source:   %s\n' "$PLAN_SOURCE"
    local entry cmd pkgs dl il
    for entry in "${PLAN_DETAILS[@]}"; do
        IFS='|' read -r cmd pkgs dl il <<<"$entry"
        printf '  - %-12s %s: %s download / %s installed\n' "$cmd" "$pkgs" \
            "$(fmt_bytes "${dl:-0}")" "$(fmt_bytes "${il:-0}")"
    done
    printf '  notes:\n'
    case "$PKG_MANAGER" in
        pacman)      printf '    - sizes are pacman -Si estimates, not measured values\n' ;;
        unsupported) printf '    - no supported package manager (apt-get/pacman) was found\n' ;;
        *)           printf '    - sizes are apt estimates, not measured values\n' ;;
    esac
    printf '    - shared packages are counted once in the totals\n'
    [ "$PLAN_SOURCE" = unavailable ] && \
        printf '    - installing will use the system package manager; sizes are unknown\n'
    printf '  install with: %s install --yes --profile %s\n' "$PROG" "$PROFILE"
    return 0
}

# --- install ----------------------------------------------------------------
elevation_failure() { # COMMAND_STRING
    local cmd_display=$1
    if [ "$JSON" -eq 1 ]; then
        printf '{"ok":false,"installed":[],"command":%s,"exit":3}\n' "$(json_string "$cmd_display")"
    fi
    printf '\n[m2tw-deps] ERROR: cannot elevate privileges to install packages.\n' >&2
    printf '  No usable sudo/pkexec (or no terminal to type a password in).\n' >&2
    printf '  Run this exact command yourself:\n\n    sudo %s\n\n' "$cmd_display" >&2
    [ "$GUI" -eq 1 ] && printf '  Or with a graphical prompt:\n\n    pkexec %s\n\n' "$cmd_display" >&2
    printf '  Then re-run: %s install --profile %s\n' "$PROG" "$PROFILE" >&2
    exit 3
}

# do_install_unsupported — no apt-get/pacman on this host: list the packages
# and stop gracefully instead of failing on a missing command with a traceback.
do_install_unsupported() { # PKG...
    local -a pkgs=("$@")
    if [ "$JSON" -eq 1 ]; then
        printf '{"ok":false,"installed":[],"command":"","exit":1}\n'
    fi
    err 'no supported package manager detected (looked for apt-get and pacman)'
    err "install these packages with your package manager: ${pkgs[*]}"
    err "then re-run: $PROG install --profile $PROFILE"
    exit 1
}

# do_install_manager — install_cmd_display is the package-manager command
# without elevation ("apt-get install -y ..." / "pacman -S ...").
do_install_manager() { # INSTALL_COMMAND_DISPLAY PKG...
    local cmd_display=$1
    shift
    local -a pkgs=("$@")

    local -a elev=()
    if [ "${EUID:-0}" -eq 0 ]; then
        elev=()
    elif [ "$GUI" -eq 1 ]; then
        command -v pkexec >/dev/null 2>&1 || elevation_failure "$cmd_display"
        elev=(pkexec)
    else
        command -v sudo >/dev/null 2>&1 || elevation_failure "$cmd_display"
        if [ ! -t 0 ] && [ ! -t 1 ]; then
            # No terminal to ask for a password: only possible with cached creds.
            sudo -n true >/dev/null 2>&1 || elevation_failure "$cmd_display"
            elev=(sudo -n)
        else
            elev=(sudo)
        fi
    fi

    local shown="${elev[*]:-}"
    [ -n "$shown" ] && shown+=" "
    printf 'installing packages: %s\n' "${pkgs[*]}"
    printf '  command: %s%s\n' "$shown" "$cmd_display"
    local rc=0
    local -a planned=("${MISSING[@]}")
    case "$PKG_MANAGER" in
        pacman)
            "${elev[@]}" "${PACMAN_CMD[@]}" -S --needed --noconfirm "${pkgs[@]}"
            ;;
        *)
            "${elev[@]}" "${APT_GET_CMD[@]}" install -y --no-install-recommends "${pkgs[@]}"
            ;;
    esac
    rc=$?

    # Re-check what is actually usable now.
    scan_items
    local -a installed=()
    local i ok=1
    for i in "${planned[@]}"; do
        if item_present "$i"; then
            installed+=("${ITEM_CMD[$i]}")
        fi
    done
    [ "$rc" -eq 0 ] || ok=0
    if [ "${#MISSING[@]}" -gt 0 ]; then
        local -a still=()
        for i in "${MISSING[@]}"; do still+=("${ITEM_CMD[$i]}"); done
        printf '[m2tw-deps] required command(s) still missing after install: %s\n' "${still[*]}" >&2
        ok=0
    fi
    if [ "$JSON" -eq 1 ]; then
        printf '{"ok":%s,"installed":[' "$(bool_str "$ok")"
        local first=1
        for i in "${installed[@]}"; do
            [ "$first" -eq 1 ] || printf ','
            first=0
            json_string "$i"
        done
        printf '],"command":%s,"exit":%d}\n' "$(json_string "$cmd_display")" "$rc"
    else
        if [ "$ok" -eq 1 ]; then
            printf 'installed: %s\n' "${installed[*]}"
            printf 'all required dependencies are present now (profile %s)\n' "$PROFILE"
        else
            printf '[m2tw-deps] install failed (%s exit %d); see the output above\n' \
                "$PKG_MANAGER" "$rc" >&2
            printf '  retry: %s install --yes --profile %s\n' "$PROG" "$PROFILE" >&2
        fi
    fi
    if [ "$ok" -eq 1 ]; then exit 0; else exit 1; fi
}

do_install() {
    scan_items
    collect_plan_packages
    local -a pkgs=("${PLAN_PKGS[@]}")
    if [ "${#pkgs[@]}" -eq 0 ]; then
        if [ "$JSON" -eq 1 ]; then
            printf '{"ok":true,"installed":[],"command":"","exit":0}\n'
        else
            printf 'nothing to install: all required dependencies are present (profile %s)\n' "$PROFILE"
        fi
        exit 0
    fi

    local cmd_display
    case "$PKG_MANAGER" in
        apt)
            cmd_display="${APT_GET_CMD[*]} install -y --no-install-recommends"
            ;;
        pacman)
            cmd_display="${PACMAN_CMD[*]} -S --needed --noconfirm"
            ;;
        *)
            do_install_unsupported "${pkgs[@]}"
            ;;
    esac
    cmd_display+=" ${pkgs[*]}"
    do_install_manager "$cmd_display" "${pkgs[@]}"
}

# --- argument parsing -------------------------------------------------------
while [ "$#" -gt 0 ]; do
    case "$1" in
        check|plan|install)
            if [ -n "$MODE" ]; then
                err "only one command is allowed (got $MODE and $1)"
                usage_short
                exit 2
            fi
            MODE=$1
            ;;
        --json)     JSON=1 ;;
        --yes|-y)   YES=1 ;;
        --gui)      GUI=1 ;;
        --profile)
            [ "$#" -ge 2 ] || { err '--profile needs a value (host|gui|all)'; exit 2; }
            PROFILE=$2
            shift
            ;;
        --profile=*) PROFILE=${1#*=} ;;
        --only)
            [ "$#" -ge 2 ] || { err '--only needs a package or command name'; exit 2; }
            ONLY=$2
            ONLY_SET=1
            shift
            ;;
        --only=*) ONLY=${1#*=} ; ONLY_SET=1 ;;
        -h|--help)  usage; exit 0 ;;
        *)
            err "unknown option: $1"
            usage_short
            exit 2
            ;;
    esac
    shift
done

[ -n "$MODE" ] || { err 'missing command: check, plan or install'; usage_short; exit 2; }
case "$PROFILE" in
    host|gui|all) ;;
    *) err "invalid --profile: $PROFILE (host|gui|all)"; exit 2 ;;
esac
if [ "$MODE" != install ] && [ "$YES" -eq 1 ]; then
    err '--yes is only valid with install'
    exit 2
fi
if [ "$MODE" != install ] && [ "$GUI" -eq 1 ]; then
    err '--gui is only valid with install'
    exit 2
fi
if [ "$ONLY_SET" -eq 1 ] && [ -z "$ONLY" ]; then
    err '--only needs a non-empty package or command name'
    exit 2
fi

build_profile
filter_items_only

case "$MODE" in
    check)
        scan_items
        if [ "$JSON" -eq 1 ]; then
            emit_json_check
        else
            print_check_human
        fi
        [ "${#MISSING[@]}" -eq 0 ] && exit 0 || exit 1
        ;;
    plan)
        scan_items
        if [ "$JSON" -eq 1 ]; then
            emit_json_plan
        else
            print_plan_human
        fi
        [ "${#MISSING[@]}" -eq 0 ] && exit 0 || exit 1
        ;;
    install)
        do_install
        ;;
esac
