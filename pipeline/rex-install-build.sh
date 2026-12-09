#!/usr/bin/env bash
# rex-install-build.sh - detect game installs and install a published REX/M2EX
# build package into a safe local game copy.
#
# Detection is read-only: Steam libraries are found from Steam's
# libraryfolders.vdf files plus appmanifest_4700.acf / appmanifest_4760.acf, and
# configured scan roots are searched for medieval2.exe (M2EX) or RomeTW.exe
# (REX).  Steam installs are reported with writable:false and are never written.
#
# Install copies the package (`7z x`) into a target game directory.  With
# --copy-from the directory is first refreshed from a vanilla copy with `rsync
# -a` (never deleting extra files), then the package is overlaid.  On Linux the
# known Windows case-collision data/Animations -> data/animations is merged like
# the tw-normalize-copy helper does, and any other collisions are reported.
# The expected exe and steam_appid.txt are verified afterwards, and an install
# record is written atomically to ${REX_WORK_ROOT}/state/installs.json.
#
# Space safety: the target filesystem's free space is measured against the
# uncompressed package size (plus the --copy-from tree size).  A real install
# refuses with exit 4 when there is not enough room, showing need/available and
# the filesystem; M2TW_INSTALL_ALLOW_LOW_SPACE=1 overrides that check only.
# --dry-run reports required_bytes/target_free_bytes/space_ok without writing.
#
# Safety: this tool refuses to write into a Steam library, into `/`, or into
# $HOME (exit 4).  Extra directories can be protected with
# REX_INSTALL_PROTECTED_DIRS (colon-separated, default empty).  Detection is
# read-only; --dry-run writes nothing.
#
# This command never starts the VM and never builds anything.
#
# Commands:
#   rex-install-build.sh detect [--json] [--roots DIR[,DIR...]]
#   rex-install-build.sh install --game rex|m2ex --run latest|<run-id> --dir PATH
#           [--copy-from PATH] [--dry-run] [--json] [--force]
#   rex-install-build.sh list [--json]
#
# Exit codes: 0 success, 2 usage, 3 package/run missing,
#             4 unsafe target or not enough free space, 5 copy failed,
#             6 extract failed, 7 verify failed.

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"
load_config "${SCRIPT_DIR}/config.env"

REX_LOG_TAG=rex-install-build
# Portable default for kits/checkouts whose config.env does not set it; the
# build host's config.env still supplies its own ARTIFACTS_ROOT and wins.
ARTIFACTS_ROOT=${ARTIFACTS_ROOT:-$HOME/.local/share/m2tw-builds}
STATE_FILE="${REX_STATE_DIR}/installs.json"
# Scan roots for detect: config.env may supply the build host's extra roots
# (REX_GAME_SEARCH_ROOTS, which the share kit rewrites to a portable default);
# without it only $HOME/Games is scanned.  --roots / M2TW_GAME_SEARCH_ROOTS win.
DEFAULT_GAME_ROOTS=${REX_GAME_SEARCH_ROOTS:-${HOME}/Games}

TMP_DIR=""
cleanup() {
    if [ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ]; then
        rm -rf -- "$TMP_DIR"
    fi
}
trap cleanup EXIT

usage() {
    cat <<EOF
Usage: $(basename -- "$0") <command> [options]

Commands:
  detect  [--json] [--roots DIR[,DIR...]]
          List Steam libraries and detected game directories (read-only).
  install --game rex|m2ex --run latest|<run-id> --dir PATH
          [--copy-from PATH] [--dry-run] [--json] [--force]
          Install a published REX/M2EX package into a local game directory.
  list    [--json]
          Show the recorded installs (state/installs.json).

Common options:
  --json        machine-readable JSON on stdout (logs go to stderr)
  -h, --help    this help

Space safety:
  install measures the free space on the target filesystem and refuses (exit 4,
  with need/available/filesystem in the message) when the package plus the
  --copy-from tree would not fit.  --dry-run reports required_bytes,
  target_free_bytes and space_ok without writing anything.  The space refusal
  can be overridden for a known-good case, e.g. an existing partial copy:
      M2TW_INSTALL_ALLOW_LOW_SPACE=1
  This override never bypasses the Steam library / "/" / $HOME refusals.
  Testing hook: M2TW_INSTALL_FAKE_TARGET_FREE_BYTES=N pretends the target
  filesystem has N free bytes (useful to exercise the insufficient-space path).

Detection scan roots default to
  ${DEFAULT_GAME_ROOTS}
and can be overridden with --roots or M2TW_GAME_SEARCH_ROOTS.
Steam libraries under ~/.steam and ~/.local/share/Steam are detection-only.

Steam/library protection:
  install refuses Steam libraries found by detection and the standard Steam
  folders.  To protect an extra directory that detection cannot see (for
  example a manually moved Steam library), list it in REX_INSTALL_PROTECTED_DIRS
  as colon-separated absolute paths (default: empty); entries are never
  written.  This does not loosen the built-in Steam protection.
Artifacts root: ${ARTIFACTS_ROOT}
Install records: ${STATE_FILE}
EOF
}

# ---------------------------------------------------------------------------
# Steam libraries (read-only)
# ---------------------------------------------------------------------------
steam_libraries_json() {
    python3 - "$HOME" <<'PY'
import json, os, re, sys

home = sys.argv[1]
vdfs = [
    os.path.join(home, '.steam', 'steam', 'steamapps', 'libraryfolders.vdf'),
    os.path.join(home, '.local', 'share', 'Steam', 'steamapps', 'libraryfolders.vdf'),
]
libs = []
seen = set()


def add(path):
    path = (path or '').strip()
    if not path:
        return
    path = os.path.expanduser(path)
    if not os.path.isabs(path):
        return
    real = os.path.realpath(path)
    if real in seen:
        return
    seen.add(real)
    libs.append(real)


for vdf in vdfs:
    if not os.path.isfile(vdf):
        continue
    try:
        with open(vdf, encoding='utf-8', errors='replace') as handle:
            text = handle.read()
    except OSError:
        continue
    # Current VDF: "path" "/some/lib".  Legacy VDF: "1" "/some/lib".
    for match in re.finditer(r'"path"\s+"([^"]+)"', text):
        add(match.group(1).replace('\\\\', '\\'))
    for match in re.finditer(r'^\s*"\d+"\s+"([^"]+)"', text, re.M):
        add(match.group(1).replace('\\\\', '\\'))
    # The directory holding the libraryfolders.vdf is itself a Steam root.
    add(os.path.dirname(os.path.dirname(vdf)))

# Standard Steam roots even when no libraryfolders.vdf exists (detection only).
for default in (os.path.join(home, '.steam', 'steam'),
                os.path.join(home, '.local', 'share', 'Steam')):
    if os.path.isdir(default):
        add(default)

print(json.dumps([lib for lib in libs if os.path.isdir(lib)]))
PY
}

# ---------------------------------------------------------------------------
# detect
# ---------------------------------------------------------------------------
cmd_detect() {
    local json_out=0 roots_arg=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json_out=1; shift ;;
            --roots) roots_arg=${2:?--roots needs a comma-separated list}; shift 2 ;;
            -h|--help) usage; exit 0 ;;
            *) die "detect: unknown option: $1 (try --help)" 2 ;;
        esac
    done

    local roots steam_libs
    if [ -n "$roots_arg" ]; then
        roots=$roots_arg
    else
        roots=${M2TW_GAME_SEARCH_ROOTS:-$DEFAULT_GAME_ROOTS}
    fi
    steam_libs=$(steam_libraries_json) || die "cannot read Steam library metadata" 3

    DETECT_ROOTS="$roots" STEAM_LIBS_JSON="$steam_libs" DETECT_JSON="$json_out" \
        python3 - <<'PY'
import json, os, re, sys

GAMES = {
    'rex': {'exe': 'RomeTW.exe', 'build': 'REX.exe', 'appid': '4760',
            'label': 'REX (Rome: Total War)'},
    'm2ex': {'exe': 'medieval2.exe', 'build': 'M2EX.exe', 'appid': '4700',
             'label': 'M2EX (Medieval II: Total War)'},
}

roots = [item.strip() for item in os.environ.get('DETECT_ROOTS', '').split(',')
         if item.strip()]
libs = json.loads(os.environ.get('STEAM_LIBS_JSON') or '[]')
json_out = os.environ.get('DETECT_JSON') == '1'
max_depth = int(os.environ.get('M2TW_GAME_SCAN_DEPTH', '3'))


def under(path, prefix):
    prefix = prefix.rstrip(os.sep)
    if not prefix:
        return False
    return path == prefix or path.startswith(prefix + os.sep)


def steam_library_for(path):
    for lib in libs:
        if under(path, lib):
            return lib
    return ''


result = {'schema': 1, 'steam_libraries': list(libs), 'games': {}}
candidates = {'rex': [], 'm2ex': []}
seen = {'rex': set(), 'm2ex': set()}


def add_candidate(game, path, source, library=''):
    conf = GAMES[game]
    real = os.path.realpath(path)
    if real in seen[game]:
        return
    seen[game].add(real)
    steam = source == 'steam' or bool(library)
    has_build = os.path.isfile(os.path.join(real, conf['build']))
    if steam:
        kind = 'steam'
    elif has_build:
        kind = 'patched-copy'
    else:
        kind = 'vanilla'
    candidates[game].append({
        'path': real,
        'kind': kind,
        'source': 'steam' if steam else 'scan',
        'exe': conf['exe'],
        'has_build': has_build,
        'writable': (not steam) and os.access(real, os.W_OK),
    })


# Steam app manifests first: authoritative and never writable.
for lib in libs:
    for game, conf in GAMES.items():
        acf = os.path.join(lib, 'steamapps', 'appmanifest_%s.acf' % conf['appid'])
        if not os.path.isfile(acf):
            continue
        try:
            with open(acf, encoding='utf-8', errors='replace') as handle:
                text = handle.read()
        except OSError:
            continue
        match = re.search(r'"installdir"\s+"([^"]+)"', text)
        if not match:
            continue
        installdir = match.group(1).replace('\\\\', '\\')
        path = os.path.join(lib, 'steamapps', 'common', installdir)
        if os.path.isdir(path):
            add_candidate(game, path, 'steam', lib)

# Scan configured roots for vanilla / patched game copies.
for root in roots:
    root = os.path.expanduser(root)
    if not os.path.isdir(root):
        continue
    real_root = os.path.realpath(root)
    for current, dirs, files in os.walk(real_root):
        if current == real_root:
            depth = 0
        else:
            depth = current[len(real_root) + 1:].count(os.sep) + 1
        dirs[:] = sorted(d for d in dirs if not d.startswith('.'))
        if depth >= max_depth:
            dirs[:] = []
        current_real = os.path.realpath(current)
        library = steam_library_for(current_real)
        for game, conf in GAMES.items():
            if conf['exe'] in files or conf['build'] in files:
                add_candidate(game, current_real, 'scan', library)

for game in ('rex', 'm2ex'):
    candidates[game].sort(key=lambda item: (item['kind'] != 'patched-copy',
                                            item['kind'] == 'steam',
                                            item['path']))
    result['games'][game] = {'candidates': candidates[game]}

if json_out:
    print(json.dumps(result, indent=2))
else:
    if libs:
        print('Steam libraries (read-only):')
        for lib in libs:
            print('  %s' % lib)
    else:
        print('Steam libraries: none found')
    for game in ('rex', 'm2ex'):
        print('%s:' % GAMES[game]['label'])
        game_candidates = result['games'][game]['candidates']
        if not game_candidates:
            print('  no candidates found')
            continue
        for item in game_candidates:
            notes = []
            if item['kind'] == 'steam' or not item['writable']:
                notes.append('read-only')
            if item['has_build']:
                notes.append('has build')
            print('  [%-12s] %s%s' % (
                item['kind'], item['path'],
                (' (%s)' % ', '.join(notes)) if notes else ''))
PY
}

# ---------------------------------------------------------------------------
# list
# ---------------------------------------------------------------------------
cmd_list() {
    local json_out=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --json) json_out=1; shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "list: unknown option: $1 (try --help)" 2 ;;
        esac
    done
    python3 - "$STATE_FILE" "$json_out" <<'PY'
import json, os, sys

state_path, json_out = sys.argv[1], sys.argv[2] == '1'
data = {'schema': 1, 'installs': []}
if os.path.isfile(state_path):
    try:
        with open(state_path, encoding='utf-8') as handle:
            loaded = json.load(handle)
        if isinstance(loaded, dict) and isinstance(loaded.get('installs'), list):
            data = loaded
            data.setdefault('schema', 1)
    except Exception:
        pass
if json_out:
    out = dict(data)
    out['state_file'] = state_path
    print(json.dumps(out, indent=2))
else:
    installs = data.get('installs') or []
    if not installs:
        print('no installed builds recorded in %s' % state_path)
    else:
        print('%-5s %-20s %-22s %s' % ('game', 'installed_utc', 'run_id', 'dir'))
        for item in installs:
            print('%-5s %-20s %-22s %s' % (
                item.get('game', ''), item.get('installed_utc', ''),
                item.get('run_id', ''), item.get('dir', '')))
PY
}

# ---------------------------------------------------------------------------
# install helpers
# ---------------------------------------------------------------------------
# safe_target_check TARGET - exit 0 when the target may be written, else print
# the reason on stdout and exit 3.  Steam libraries come from read-only
# detection (no machine-specific literal); REX_INSTALL_PROTECTED_DIRS adds
# extra protected directories (colon-separated, default empty).
safe_target_check() {
    local target=$1 libs_json
    libs_json=$(steam_libraries_json) || true
    python3 - "$target" "$HOME" "$libs_json" <<'PY'
import json, os, sys

target = os.path.normpath(os.path.realpath(sys.argv[1]))
home = os.path.normpath(os.path.realpath(sys.argv[2])) if sys.argv[2] else ''
try:
    libs = json.loads(sys.argv[3] or '[]')
except Exception:
    libs = []
if target == '/':
    print('refusing to install into the filesystem root (/)')
    sys.exit(3)
if home and target == home:
    print('refusing to install into the home directory (%s)' % home)
    sys.exit(3)
protected = []
for lib in libs:
    protected.append(lib)
    protected.append(os.path.realpath(lib))
if home:
    protected.extend([
        os.path.join(home, '.steam'),
        os.path.join(home, '.steam', 'steam'),
        os.path.join(home, '.local', 'share', 'Steam'),
    ])
# Generic operator override instead of a machine-specific Steam path: a
# colon-separated list of extra directories that must never be install targets
# (e.g. a Steam library the detection above cannot see).  Default: empty.
for entry in os.environ.get('REX_INSTALL_PROTECTED_DIRS', '').split(':'):
    entry = entry.strip()
    if not entry:
        continue
    entry = os.path.expanduser(entry)
    if not os.path.isabs(entry):
        continue
    protected.append(os.path.realpath(entry))
for prefix in protected:
    if not prefix:
        continue
    prefix = os.path.normpath(prefix)
    if target == prefix or target.startswith(prefix + os.sep):
        print('refusing to install into a protected path (%s); '
              'Steam libraries and REX_INSTALL_PROTECTED_DIRS entries are '
              'read-only' % prefix)
        sys.exit(3)
sys.exit(0)
PY
}

# json_field FILE KEY [DEFAULT] - scalar from a JSON file, '' when missing/null.
json_field() {
    local file=$1 key=$2 default=${3-} value
    value=$(json_get "$file" "$key" '__missing__' 2>/dev/null) || value=''
    if [ "$value" = "__missing__" ]; then
        value=$default
    fi
    printf '%s' "$value"
}

# --- free-space helpers ----------------------------------------------------
# human_bytes BYTES - short human-readable size for messages.
human_bytes() {
    awk -v bytes="$1" 'BEGIN {
        if (bytes >= 1099511627776) printf "%.1f TiB", bytes / 1099511627776;
        else if (bytes >= 1073741824) printf "%.1f GiB", bytes / 1073741824;
        else if (bytes >= 1048576) printf "%.1f MiB", bytes / 1048576;
        else if (bytes >= 1024) printf "%.1f KiB", bytes / 1024;
        else printf "%d B", bytes;
    }'
}

# dir_size_bytes PATH - apparent size of a directory tree in bytes (du -sb).
dir_size_bytes() {
    du -sb -- "$1" 2>/dev/null | awk 'NR == 1 { print $1 }'
}

# nearest_existing_dir PATH - PATH itself when it is a directory, else the
# nearest existing parent (a target directory need not exist yet).
nearest_existing_dir() {
    local probe=$1
    while [ -n "$probe" ] && [ "$probe" != "/" ] && [ ! -d "$probe" ]; do
        probe=$(dirname -- "$probe")
    done
    [ -d "$probe" ] || probe=/
    printf '%s' "$probe"
}

# target_space_info PATH - print "<free_bytes>\t<filesystem>\t<mountpoint>"
# for the filesystem that holds PATH (or its nearest existing parent).
# M2TW_INSTALL_FAKE_TARGET_FREE_BYTES overrides the measured free bytes; this
# keeps the refusal paths testable without filling a real filesystem.
target_space_info() {
    local path=$1 probe fake=${M2TW_INSTALL_FAKE_TARGET_FREE_BYTES:-}
    probe=$(nearest_existing_dir "$path")
    if [ -n "$fake" ]; then
        if ! [[ "$fake" =~ ^[0-9]+$ ]]; then
            die "M2TW_INSTALL_FAKE_TARGET_FREE_BYTES must be a non-negative integer: $fake" 2
        fi
        printf '%s\t%s\t%s\n' "$((10#$fake))" "fake" "$probe"
        return 0
    fi
    local line fs avail_kb mount
    line=$(df -P -k -- "$probe" 2>/dev/null | awk 'NR == 2 { print $1 "\t" $4 "\t" $6 }') || true
    IFS=$'\t' read -r fs avail_kb mount <<< "$line"
    if [ -z "${avail_kb:-}" ] || ! [[ "$avail_kb" =~ ^[0-9]+$ ]]; then
        die "install: cannot determine free space for $probe (df failed)" 2
    fi
    printf '%s\t%s\t%s\n' "$((avail_kb * 1024))" "${fs:-unknown}" "${mount:-$probe}"
}

# write_install_record ... - atomically merge one record into STATE_FILE and
# print the --json install result on stdout.
write_install_record() {
    local game=$1 target=$2 run_id=$3 run_dir=$4 branch=$5 commit=$6 config=$7
    local package=$8 package_size=$9 files=${10} extracted_bytes=${11}
    local normalized=${12} other_collisions=${13} copy_from=${14}
    python3 - "$STATE_FILE" "$game" "$target" "$run_id" "$run_dir" "$branch" \
        "$commit" "$config" "$package" "$package_size" "$files" \
        "$extracted_bytes" "$normalized" "$other_collisions" "$copy_from" <<'PY'
import datetime, json, os, sys

(state_path, game, target, run_id, run_dir, branch, commit, config, package,
 package_size, files, extracted_bytes, normalized_json, collisions_json,
 copy_from) = sys.argv[1:]
now = datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def parse_list(text):
    try:
        value = json.loads(text) if text else []
    except Exception:
        return []
    return value if isinstance(value, list) else []


record = {
    'game': game,
    'dir': target,
    'run_id': run_id,
    'run_dir': run_dir,
    'branch': branch or 'unknown',
    'commit': commit,
    'config': config,
    'package': package,
    'package_name': os.path.basename(package),
    'package_size': int(package_size),
    'files': int(files),
    'extracted_bytes': int(extracted_bytes),
    'normalized': parse_list(normalized_json),
    'other_collisions': parse_list(collisions_json),
    'copy_from': copy_from or None,
    'installed_utc': now,
}
data = {'schema': 1, 'updated_utc': now, 'installs': []}
if os.path.isfile(state_path):
    try:
        with open(state_path, encoding='utf-8') as handle:
            old = json.load(handle)
        if isinstance(old, dict) and isinstance(old.get('installs'), list):
            data['installs'] = old['installs']
    except Exception:
        pass
data['installs'] = [
    item for item in data['installs']
    if not (isinstance(item, dict) and item.get('game') == game
            and item.get('dir') == target)
]
data['installs'].append(record)
data['installs'].sort(
    key=lambda item: (str(item.get('game', '')), str(item.get('dir', ''))))
os.makedirs(os.path.dirname(state_path), exist_ok=True)
tmp = '%s.tmp.%d' % (state_path, os.getpid())
with open(tmp, 'w', encoding='utf-8') as handle:
    json.dump(data, handle, indent=2, sort_keys=True)
os.replace(tmp, state_path)

print(json.dumps({
    'ok': True,
    'game': game,
    'dir': target,
    'run_id': run_id,
    'branch': record['branch'],
    'commit': commit,
    'config': config,
    'package': package,
    'package_size': int(package_size),
    'files': int(files),
    'extracted_bytes': int(extracted_bytes),
    'normalized': record['normalized'],
    'other_collisions': record['other_collisions'],
    'copy_from': copy_from or None,
    'installed_utc': now,
    'state_file': state_path,
}, indent=2))
PY
}

# normalize_copy DIR - merge data/Animations into data/animations and report
# other case collisions; prints {"normalized": [...], "other_collisions": [...]}.
normalize_copy() {
    python3 - "$1" <<'PY'
import json, os, shutil, sys

root = sys.argv[1]
actions = []
other = []


def merge_pair(cap, low, cap_label, low_label):
    if not os.path.isdir(cap):
        return
    if not os.path.isdir(low):
        actions.append('%s (capitalised only; left alone)' % cap_label)
        return
    moved = kept = 0
    try:
        names = sorted(os.listdir(cap))
    except OSError as exc:
        raise SystemExit('cannot list %s: %s' % (cap, exc))
    for name in names:
        source = os.path.join(cap, name)
        dest = os.path.join(low, name)
        if os.path.lexists(dest):
            kept += 1
            continue
        shutil.move(source, dest)
        moved += 1
    try:
        os.rmdir(cap)
        cap_removed = True
    except OSError:
        cap_removed = False
    actions.append('%s -> %s (moved %d, kept %d existing%s)' % (
        cap_label, low_label, moved, kept,
        '' if cap_removed else '; capitalised dir kept because of name clashes'))


# Known Medieval II collision: packed animation data vs the build overlay.
merge_pair(os.path.join(root, 'data', 'Animations'),
           os.path.join(root, 'data', 'animations'),
           'data/Animations', 'data/animations')

# Report any other case-collisions so nothing hides silently (left untouched).
seen = {}
for base, dirs, files in os.walk(root):
    for name in list(dirs) + list(files):
        rel = os.path.relpath(os.path.join(base, name), root).replace(os.sep, '/')
        key = rel.lower()
        previous = seen.get(key)
        if previous is None:
            seen[key] = rel
        elif previous != rel:
            other.append('%s <-> %s' % (previous, rel))

print(json.dumps({'normalized': actions, 'other_collisions': sorted(other)}))
PY
}

# ---------------------------------------------------------------------------
# install
# ---------------------------------------------------------------------------
cmd_install() {
    local game="" run="" dir="" copy_from="" dry_run=0 json_out=0 force=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --game) game=${2:?--game needs rex or m2ex}; shift 2 ;;
            --run) run=${2:?--run needs latest or a run id}; shift 2 ;;
            --dir) dir=${2:?--dir needs a path}; shift 2 ;;
            --copy-from) copy_from=${2:?--copy-from needs a path}; shift 2 ;;
            --dry-run) dry_run=1; shift ;;
            --json) json_out=1; shift ;;
            --force) force=1; shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "install: unknown option: $1 (try --help)" 2 ;;
        esac
    done
    [ -n "$game" ] || die "install: --game rex|m2ex is required" 2
    [ -n "$run" ] || die "install: --run latest|<run-id> is required" 2
    [ -n "$dir" ] || die "install: --dir PATH is required" 2

    local game_artifact vanilla_exe build_exe appid label
    case "$game" in
        rex)
            game_artifact=REX
            vanilla_exe=RomeTW.exe
            build_exe=${REX_BINARY:-REX.exe}
            appid=${REX_APPID:-4760}
            label=${REX_DISPLAY_NAME:-REX}
            ;;
        m2ex)
            game_artifact=M2EX
            vanilla_exe=medieval2.exe
            build_exe=${M2EX_BINARY:-M2EX.exe}
            appid=${M2EX_APPID:-4700}
            label=${M2EX_DISPLAY_NAME:-M2EX}
            ;;
        *) die "install: --game must be rex or m2ex" 2 ;;
    esac

    require_cmd 7z "install p7zip-full"
    [ -z "$copy_from" ] || require_cmd rsync "install rsync"
    TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rex-install.XXXXXX") \
        || die "install: cannot create a temporary directory" 3

    # --- target path and safety -------------------------------------------
    local target
    target=$(realpath -m -- "$dir") || die "install: cannot resolve --dir: $dir" 4
    local unsafe_reason
    if ! unsafe_reason=$(safe_target_check "$target"); then
        die "${unsafe_reason:-refusing unsafe --dir: $target}" 4
    fi
    if [ -e "$target" ] && [ ! -d "$target" ]; then
        die "install: --dir exists and is not a directory: $target" 4
    fi
    if [ "$force" -eq 0 ] && [ -d "$target" ] \
        && [ -n "$(ls -A -- "$target" 2>/dev/null || true)" ] \
        && [ ! -f "$target/$vanilla_exe" ] && [ ! -f "$target/$build_exe" ] \
        && [ ! -f "$target/steam_appid.txt" ]; then
        die "install: --dir is not empty and is not an existing game copy: $target (use --force to install anyway)" 4
    fi

    # --- optional base copy -------------------------------------------------
    local copy_from_real=""
    if [ -n "$copy_from" ]; then
        copy_from_real=$(realpath -e -- "$copy_from" 2>/dev/null) \
            || die "install: --copy-from does not exist: $copy_from" 5
        [ -d "$copy_from_real" ] \
            || die "install: --copy-from is not a directory: $copy_from" 5
        if [ "$target" = "$copy_from_real" ] \
            || [[ "$target" == "$copy_from_real"/* ]] \
            || [[ "$copy_from_real" == "$target"/* ]]; then
            die "install: --copy-from and --dir overlap: $copy_from_real / $target" 2
        fi
        [ -f "$copy_from_real/$vanilla_exe" ] \
            || warn "--copy-from has no ${vanilla_exe}; copying it anyway"
    fi

    # --- resolve the run and package --------------------------------------
    local run_dir run_id manifest
    case "$run" in
        latest)
            [ -e "${ARTIFACTS_ROOT}/latest" ] \
                || die "install: no published runs (missing ${ARTIFACTS_ROOT}/latest)" 3
            run_dir=$(realpath -e -- "${ARTIFACTS_ROOT}/latest" 2>/dev/null) \
                || die "install: cannot resolve ${ARTIFACTS_ROOT}/latest" 3
            ;;
        *)
            if ! [[ "$run" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]] \
                || [[ "$run" == *..* ]]; then
                die "install: invalid run id: $run" 2
            fi
            run_dir="${ARTIFACTS_ROOT}/runs/${run}"
            ;;
    esac
    [ -d "$run_dir" ] || die "install: run directory not found: $run_dir" 3
    manifest="${run_dir}/manifest.json"
    [ -f "$manifest" ] || die "install: run manifest missing: $manifest" 3
    run_id=$(basename -- "$run_dir")

    python3 - "$manifest" "$game_artifact" >"$TMP_DIR/package.json" <<'PY'
import json, os, sys

manifest_path, artifact = sys.argv[1:]
try:
    with open(manifest_path, encoding='utf-8') as handle:
        manifest = json.load(handle)
except Exception:
    manifest = {}
run_dir = os.path.dirname(manifest_path)
request = manifest.get('request') or {}
source = manifest.get('source') or {}
names = []
for item in manifest.get('artifacts') or []:
    if not isinstance(item, dict):
        continue
    if str(item.get('game', '')).upper() != artifact.upper():
        continue
    name = item.get('name') or ''
    if name and os.path.isfile(os.path.join(run_dir, name)):
        names.append(name)
names.sort()
commit = source.get('commit') or request.get('source_commit') or ''
print(json.dumps({
    'package': os.path.join(run_dir, names[-1]) if names else '',
    'run_id': manifest.get('run_id') or os.path.basename(run_dir),
    'branch': source.get('branch') or '',
    'commit': commit,
    'commit_short': source.get('commit_short') or commit[:12],
    'config': request.get('config') or (manifest.get('build') or {}).get('config') or '',
}, sort_keys=True))
PY

    local package branch commit config
    package=$(json_field "$TMP_DIR/package.json" package '')
    branch=$(json_field "$TMP_DIR/package.json" branch '')
    commit=$(json_field "$TMP_DIR/package.json" commit '')
    config=$(json_field "$TMP_DIR/package.json" config '')
    if [ -z "$package" ]; then
        # The manifest lookup can miss (older or edited manifests). Fall back to
        # the package files themselves, accepting both the upstream .7z packages
        # and the tool's native .zip packages (Fast/Bench).
        local candidate matches=() preferred=""
        for candidate in "$run_dir/$game_artifact"-*.7z "$run_dir/$game_artifact"-*.zip; do
            if [ -e "$candidate" ]; then
                matches+=("$candidate")
            fi
        done
        if [ "${#matches[@]}" -eq 0 ]; then
            die "install: no $game_artifact-*.7z or $game_artifact-*.zip package in $run_dir" 3
        fi
        # Prefer the package whose config matches the manifest request.
        if [ -n "$config" ]; then
            for candidate in "$run_dir/$game_artifact-$config.7z" "$run_dir/$game_artifact-$config.zip"; do
                if [ -e "$candidate" ]; then
                    preferred=$candidate
                    break
                fi
            done
        fi
        if [ -n "$preferred" ]; then
            package=$preferred
        else
            if [ "${#matches[@]}" -gt 1 ]; then
                warn "multiple $game_artifact packages in run; using ${matches[0]##*/}"
            fi
            package=${matches[0]}
        fi
    fi
    [ -f "$package" ] || die "install: package not found: $package" 3
    if [ -z "$branch" ]; then
        branch=$(python3 "${REX_LIB_DIR}/runs.py" label --manifest "$manifest" 2>/dev/null) || branch=''
    fi
    branch=${branch:-unknown}

    # --- package plan (size, files, uncompressed bytes) -------------------
    local package_size files extracted_bytes
    package_size=$(stat -c %s -- "$package") || die "install: cannot stat package: $package" 3
    if ! 7z l -slt "$package" >"$TMP_DIR/list.slt" 2>"$TMP_DIR/list.err"; then
        sed -n '1,5p' "$TMP_DIR/list.err" >&2 || true
        die "install: cannot list package: $package" 6
    fi
    python3 - "$TMP_DIR/list.slt" >"$TMP_DIR/stats.json" <<'PY'
import json, sys

entries = 0
total = 0
with open(sys.argv[1], encoding='utf-8', errors='replace') as handle:
    blocks = handle.read().split('\n\n')
for block in blocks:
    path = size = attrs = None
    for line in block.splitlines():
        if line.startswith('Path = '):
            path = line[7:]
        elif line.startswith('Size = '):
            try:
                size = int(line[7:].strip())
            except ValueError:
                size = 0
        elif line.startswith('Attributes = '):
            attrs = line[13:].strip()
    if not path or attrs is None or attrs.startswith('D'):
        continue
    entries += 1
    total += size or 0
print(json.dumps({'files': entries, 'extracted_bytes': total}))
PY
    files=$(json_get "$TMP_DIR/stats.json" files 0)
    extracted_bytes=$(json_get "$TMP_DIR/stats.json" extracted_bytes 0)

    # --- target free space -------------------------------------------------
    # Required = uncompressed package bytes (+ the base-copy tree when used).
    # The measured filesystem is the one holding --dir (or its nearest existing
    # parent when the directory does not exist yet).
    local copy_from_bytes=0 required_bytes target_free_bytes space_ok
    if [ -n "$copy_from_real" ]; then
        copy_from_bytes=$(dir_size_bytes "$copy_from_real") || copy_from_bytes=''
        if [ -z "$copy_from_bytes" ] || ! [[ "$copy_from_bytes" =~ ^[0-9]+$ ]]; then
            die "install: cannot measure --copy-from tree size: $copy_from_real" 5
        fi
    fi
    required_bytes=$((extracted_bytes + copy_from_bytes))
    local space_info target_fs target_mount
    space_info=$(target_space_info "$target") \
        || die "install: cannot determine free space for $target" 2
    IFS=$'\t' read -r target_free_bytes target_fs target_mount <<< "$space_info"
    space_ok=0
    [ "$target_free_bytes" -ge "$required_bytes" ] && space_ok=1

    # --- dry run ----------------------------------------------------------
    if [ "$dry_run" -eq 1 ]; then
        if [ "$json_out" -eq 1 ]; then
            python3 - "$game" "$target" "$run_id" "$branch" "$commit" \
                "$package" "$package_size" "$files" "$extracted_bytes" \
                "$copy_from_real" "$config" "$required_bytes" \
                "$target_free_bytes" "$space_ok" <<'PY'
import json, sys

(game, target, run_id, branch, commit, package, package_size, files,
 extracted_bytes, copy_from, config, required_bytes, target_free_bytes,
 space_ok) = sys.argv[1:]
print(json.dumps({
    'ok': True,
    'dry_run': True,
    'game': game,
    'dir': target,
    'run_id': run_id,
    'branch': branch,
    'commit': commit,
    'config': config,
    'package': package,
    'package_size': int(package_size),
    'files': int(files),
    'extracted_bytes': int(extracted_bytes),
    'required_bytes': int(required_bytes),
    'target_free_bytes': int(target_free_bytes),
    'space_ok': space_ok == '1',
    'copy_from': copy_from or None,
}, indent=2))
PY
        else
            local space_note="OK"
            if [ "$space_ok" -eq 0 ]; then
                space_note="NOT ENOUGH (install would be refused; override with M2TW_INSTALL_ALLOW_LOW_SPACE=1)"
            fi
            echo "Dry run: no files will be written"
            echo "  game:     ${game} (${label})"
            echo "  dir:      ${target}"
            echo "  run:      ${run_id} (branch ${branch}, commit ${commit:-unknown})"
            echo "  package:  ${package}"
            echo "  size:     ${package_size} bytes on disk, ${files} files, ${extracted_bytes} bytes extracted"
            if [ -n "$copy_from_real" ]; then
                echo "  base copy: ${copy_from_real} (rsync -a, no deletions; ${copy_from_bytes} bytes)"
            fi
            echo "  space:    need $(human_bytes "$required_bytes") [${required_bytes} B], free $(human_bytes "$target_free_bytes") [${target_free_bytes} B] on ${target_mount} (${target_fs}) -> ${space_note}"
            echo "  then:     extract package, merge data/Animations, verify ${build_exe} + steam_appid.txt"
        fi
        exit 0
    fi

    # --- target space guard (real install only) ---------------------------
    # A dry run reports space_ok instead of refusing, so callers can preview.
    if [ "$space_ok" -eq 0 ]; then
        if [ "${M2TW_INSTALL_ALLOW_LOW_SPACE:-0}" != "1" ]; then
            die "install: not enough free space on ${target_mount} (${target_fs}) for ${target}: need $(human_bytes "$required_bytes") (${required_bytes} bytes), available $(human_bytes "$target_free_bytes") (${target_free_bytes} bytes); free space or set M2TW_INSTALL_ALLOW_LOW_SPACE=1 to override the space check" 4
        fi
        warn "low target space at ${target} on ${target_mount}: need $(human_bytes "$required_bytes") [${required_bytes} B], available $(human_bytes "$target_free_bytes") [${target_free_bytes} B] - continuing because M2TW_INSTALL_ALLOW_LOW_SPACE=1"
    fi

    # --- copy base / extract overlay --------------------------------------
    mkdir -p -- "$target" \
        || die "install: cannot create target directory: $target" 5
    if [ -n "$copy_from_real" ]; then
        log "copying base install: $copy_from_real -> $target"
        if ! rsync -a -- "$copy_from_real/" "$target/" 2>"$TMP_DIR/rsync.err"; then
            sed -n '1,10p' "$TMP_DIR/rsync.err" >&2 || true
            die "install: rsync copy from $copy_from_real failed" 5
        fi
    fi
    log "extracting ${package##*/} into $target"
    if ! 7z x -y -bso0 -bsp0 "-o${target}" -- "$package" \
        >"$TMP_DIR/7z.log" 2>&1; then
        sed -n '1,15p' "$TMP_DIR/7z.log" >&2 || true
        die "install: 7z extraction failed: ${package##*/}" 6
    fi

    # --- Linux case-collision normalisation ------------------------------
    if ! normalize_copy "$target" >"$TMP_DIR/normalize.json" 2>"$TMP_DIR/normalize.err"; then
        sed -n '1,10p' "$TMP_DIR/normalize.err" >&2 || true
        die "install: case-collision normalisation failed" 6
    fi
    local normalized other_collisions
    normalized=$(json_get "$TMP_DIR/normalize.json" normalized '[]') \
        || normalized='[]'
    other_collisions=$(json_get "$TMP_DIR/normalize.json" other_collisions '[]') \
        || other_collisions='[]'

    # --- verify -----------------------------------------------------------
    [ -f "$target/$build_exe" ] \
        || die "install: verification failed: ${build_exe} is missing from $target" 7
    [ -f "$target/steam_appid.txt" ] \
        || die "install: verification failed: steam_appid.txt is missing from $target" 7
    local got_appid
    got_appid=$(tr -d '[:space:]' < "$target/steam_appid.txt" 2>/dev/null || true)
    [ "$got_appid" = "$appid" ] \
        || die "install: verification failed: steam_appid.txt is '${got_appid}', expected ${appid}" 7

    # --- record and report ------------------------------------------------
    local result_json
    result_json=$(write_install_record "$game" "$target" "$run_id" "$run_dir" \
        "$branch" "$commit" "$config" "$package" "$package_size" "$files" \
        "$extracted_bytes" "$normalized" "$other_collisions" "$copy_from_real") \
        || die "install: cannot write install record: $STATE_FILE" 1
    if [ "$json_out" -eq 1 ]; then
        printf '%s\n' "$result_json"
    else
        echo "Installed ${label} build"
        echo "  dir:     ${target}"
        echo "  run:     ${run_id} (branch ${branch}, commit ${commit:-unknown})"
        echo "  package: ${package} (${files} files, ${extracted_bytes} bytes)"
        if [ -n "$copy_from_real" ]; then
            echo "  base:    ${copy_from_real}"
        fi
        echo "  record:  ${STATE_FILE}"
    fi
    exit 0
}

# ---------------------------------------------------------------------------
# dispatch
# ---------------------------------------------------------------------------
COMMAND=${1:-}
if [ "$#" -gt 0 ]; then
    shift
fi
case "$COMMAND" in
    detect) cmd_detect "$@" ;;
    install) cmd_install "$@" ;;
    list) cmd_list "$@" ;;
    -h|--help|help) usage; exit 0 ;;
    '') usage >&2; exit 2 ;;
    *) die "unknown command: $COMMAND (try --help)" 2 ;;
esac
exit 0
