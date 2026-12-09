#!/usr/bin/env bash
# rex-import-source.sh - validate a local dual-game M2TW/RTW (REX+M2EX)
# source tree and create git bundles.  One tree builds both games:
#   REX  = Rome: Total War       : romans.sln    -> data_rtw
#   M2EX = Medieval II: Total War: medieval2.sln -> data_m2tw
#
# Accepted <source> forms (no network access, ever):
#   * a local git clone/worktree (real commit preserved)
#   * a .zip archive of the source tree (synthetic import commit created)
#   * a plain directory without .git (synthetic import commit created)
#
# The script:
#   1. validates that the tree really is the m2tw source (romans.sln etc.);
#   2. rejects Windows-incompatible paths with lib/winpath_guard.py;
#   3. fingerprints the source (sha256 over sorted "content-hash  path" lines);
#   4. for ZIP/directory sources, commits the tree into a local bare repository
#      on branch "2022" (parent = previous import commit, fixed metadata);
#   5. writes a full seed git bundle, and a thin delta bundle when a known
#      ancestor base is supplied, into <work>/bundles/.
#
# Exit codes: 0 ok, 2 usage, 3 environment, 4 source import/validation,
#             6 bundle creation, 75 another import holds the lock.

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"
load_config "${SCRIPT_DIR}/config.env"

REX_LOG_TAG=import-source

GUARD="${REX_LIB_DIR}/winpath_guard.py"
IMPORT_REF=${SOURCE_REF:-2022}

# --- defaults for options ---------------------------------------------------
BASE_SPEC=""
BRANCH=""
FORCE_SEED=0
KEEP_TREE=1
JSON_OUT=0
QUIET_OUT=0
CHECK_ONLY=0
SOURCE_ARG=""

# --- globals set while running ----------------------------------------------
KIND=""
SOURCE_ABS=""
SOURCE_BASENAME=""
ARCHIVE_SHA=""
WORK_TREE=""
IMPORT_INDEX=""
BARE_REPO=""
BUNDLE_REF=""
COMMIT=""
COMMIT_SHORT=""
FINGERPRINT=""
SRC_FILE_COUNT=""
SRC_TOTAL_BYTES=""
GUARD_CHECKED=""
GUARD_MAX_LEN=""
GUARD_MAX_PATH=""
SEED_BUNDLE=""
SEED_SHA256=""
SEED_SIZE=""
DELTA_BUNDLE=""
DELTA_SHA256=""
DELTA_SIZE=""
DELTA_BASE_COMMIT=""
DELTA_BASE_SHORT=""
DELTA_REASON=""
MODE="seed"
STATE_FILE=""
STATE_JSON=""
TARGETS_JSON=""
STAGE_TMP=""
TMP_FILES=()
NEW_TMP_FILE=""

# new_tmp_file - create a temp file in state/ and record it for EXIT cleanup.
# Sets NEW_TMP_FILE (do not call via command substitution: that subshell would
# not record the file for cleanup).
new_tmp_file() {
  NEW_TMP_FILE=$(mktemp -- "${REX_STATE_DIR}/.tmp.XXXXXX") || die "cannot create temporary file" 3
  TMP_FILES+=("$NEW_TMP_FILE")
}

usage() {
  cat <<EOF
Usage: $(basename -- "$0") <source> [options]

Import the local dual-game M2TW/RTW (REX + M2EX) source tree and create git
seed/delta bundles.  Both games are built from this one tree:
  REX  (Rome: Total War)        romans.sln    -> REX.exe    -> data_rtw
  M2EX (Medieval II: Total War) medieval2.sln -> M2EX.exe   -> data_m2tw
This script never contacts the network and never touches the VM.

<source>:
  * a git clone/worktree (directory containing .git; branch '${IMPORT_REF}' is used)
  * a .zip archive (the tree may be at the archive root or under one wrapper dir)
  * a plain directory without .git at the repository root

Every accepted tree must contain both halves:
  files: ${REQUIRED_SOURCE_FILES}
  dirs:  ${REQUIRED_SOURCE_DIRS}   (non-empty)

Options:
  --base <commit>   Create a thin delta bundle against this commit when it is an
                    ancestor of the imported commit. Otherwise the seed is kept.
  --ref <name>      Source branch/ref to import (default: ${IMPORT_REF}).
                    Only meaningful for git clones.
  --branch <name>   Branch label saved with this source (used by Stage 4
                    retention to keep one published build per branch).
                    Default: derived from the input name, e.g.
                    import-family-tree-kin-marriage -> family-tree-kin-marriage,
                    m2tw-2022.zip -> 2022.
  --force-seed      Always create a full seed bundle.
  --no-keep-tree    Remove the extracted ZIP tree after bundling (ZIP only).
  --check-only      Validate the source and print its target metadata without
                    creating an import commit, bundle, or state file.
  --json            Print the record JSON to stdout (state file is written too).
  --quiet           Suppress progress logs (errors still print).
  -h, --help        Show this help.

Success output (KEY=VALUE, unless --json):
  SOURCE_JSON, KIND, REF, COMMIT, COMMIT_SHORT, FINGERPRINT, FILES,
  TARGETS, MAX_PATH, MODE, SEED_BUNDLE, SEED_SHA256, DELTA_BUNDLE, DELTA_SHA256
--check-only output: CHECK_ONLY=1, KIND, REF, ARCHIVE_SHA256, FINGERPRINT,
  FILES, TARGETS, MAX_PATH (use --json for per-game data counts).

Work directory layout (default ${REX_WORK_ROOT}):
  incoming/ src/ bundles/ logs/ bootstrap/ state/
EOF
}

# ---------------------------------------------------------------------------
# argument parsing
# ---------------------------------------------------------------------------
parse_args() {
  local -a positional=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --base)
        [ "$#" -ge 2 ] || die "--base requires a commit argument" 2
        BASE_SPEC=$2
        shift 2
        ;;
      --base=*)
        BASE_SPEC=${1#*=}
        shift
        ;;
      --ref)
        [ "$#" -ge 2 ] || die "--ref requires a value" 2
        IMPORT_REF=$2
        shift 2
        ;;
      --ref=*)
        IMPORT_REF=${1#*=}
        shift
        ;;
      --branch)
        [ "$#" -ge 2 ] || die "--branch requires a name" 2
        BRANCH=$2
        shift 2
        ;;
      --branch=*)
        BRANCH=${1#*=}
        shift
        ;;
      --force-seed)
        FORCE_SEED=1
        shift
        ;;
      --no-keep-tree)
        KEEP_TREE=0
        shift
        ;;
      --json)
        JSON_OUT=1
        shift
        ;;
      --quiet)
        QUIET_OUT=1
        shift
        ;;
      --check-only)
        CHECK_ONLY=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      --)
        shift
        while [ "$#" -gt 0 ]; do
          positional+=("$1")
          shift
        done
        ;;
      -*)
        die "unknown option: $1 (try --help)" 2
        ;;
      *)
        positional+=("$1")
        shift
        ;;
    esac
  done
  if [ "${#positional[@]}" -ne 1 ]; then
    usage >&2
    die "expected exactly one <source> argument" 2
  fi
  SOURCE_ARG=${positional[0]}
}

# ---------------------------------------------------------------------------
# small helpers
# ---------------------------------------------------------------------------
cleanup() {
  local rc=$? file
  if [ -n "${STAGE_TMP:-}" ] && [ -d "$STAGE_TMP" ]; then
    rm -rf -- "$STAGE_TMP" 2>/dev/null || true
  fi
  for file in ${TMP_FILES[@]+"${TMP_FILES[@]}"}; do
    [ -n "$file" ] && rm -f -- "$file" 2>/dev/null || true
  done
  return "$rc"
}

validate_environment() {
  require_cmds git python3 sha256sum flock mktemp find sort xargs realpath
  [ -f "$GUARD" ] || die "missing path guard: $GUARD" 3
  [ -x "$GUARD" ] || die "path guard is not executable: $GUARD" 3
  case "${WINPATH_MAX_PATH:-}" in
    ''|*[!0-9]*) die "WINPATH_MAX_PATH must be a positive integer (config.env)" 3 ;;
  esac
  case "${WINPATH_MAX_COMPONENT:-}" in
    ''|*[!0-9]*) die "WINPATH_MAX_COMPONENT must be a positive integer (config.env)" 3 ;;
  esac
  if [ "$KIND" = "zip" ]; then
    require_cmd unzip "install unzip"
  fi
}

detect_source_kind() {
  [ -e "$SOURCE_ARG" ] || die "source does not exist: $SOURCE_ARG" 4
  SOURCE_ABS=$(realpath -m -- "$SOURCE_ARG") || die "cannot resolve source path: $SOURCE_ARG" 4
  SOURCE_BASENAME=$(basename -- "$SOURCE_ABS")
  if [ -d "$SOURCE_ABS" ]; then
    if [ -e "$SOURCE_ABS/.git" ]; then
      KIND="clone"
    else
      KIND="dir"
    fi
  elif [ -f "$SOURCE_ABS" ]; then
    case "${SOURCE_ABS,,}" in
      *.zip) KIND="zip" ;;
      *) die "unsupported source archive (only .zip is supported): $SOURCE_ABS" 2 ;;
    esac
  else
    die "source is neither a file nor a directory: $SOURCE_ABS" 2
  fi
  log "source: kind=${KIND} path=${SOURCE_ABS}"
}

# ---------------------------------------------------------------------------
# path guard
# ---------------------------------------------------------------------------
# guard_run GUARD_ARGS... -> fills GUARD_CHECKED, GUARD_MAX_LEN, GUARD_MAX_PATH
# Dies with exit 4 when the guard reports violations.
guard_run() {
  local json_file err_file rc=0
  new_tmp_file; json_file=$NEW_TMP_FILE
  new_tmp_file; err_file=$NEW_TMP_FILE

  set +e
  python3 "$GUARD" "$@" \
    --max-path "$WINPATH_MAX_PATH" \
    --max-component "$WINPATH_MAX_COMPONENT" \
    --json >"$json_file" 2>"$err_file"
  rc=$?
  set -e

  if [ "$rc" -ne 0 ]; then
    if [ -s "$err_file" ]; then
      sed -n '1,20p' "$err_file" >&2
    fi
    # Re-run in human mode for a bounded, readable list of violations.
    python3 "$GUARD" "$@" \
      --max-path "$WINPATH_MAX_PATH" \
      --max-component "$WINPATH_MAX_COMPONENT" \
      --show-limit 50 >&2 || true
    die "Windows path validation failed; fix the source tree before importing" 4
  fi

  GUARD_CHECKED=$(json_get "$json_file" "checked.total" "") || GUARD_CHECKED=""
  GUARD_MAX_LEN=$(json_get "$json_file" "max_path_length" "") || GUARD_MAX_LEN=""
  GUARD_MAX_PATH=$(json_get "$json_file" "max_path_path" "") || GUARD_MAX_PATH=""
  log "Windows path guard clean: checked=${GUARD_CHECKED} max_path_length=${GUARD_MAX_LEN}"
}

# ---------------------------------------------------------------------------
# source validation and fingerprinting
# ---------------------------------------------------------------------------
# validate_source_layout TREE [ALLOW_GIT]
# Verify that TREE is the unified M2TW/RTW source: both game solutions/projects
# and both non-empty per-game data trees must be present.  ALLOW_GIT=1 is used
# for an already-checked-out clone (the caller validates its git tree
# separately, including symlink modes).
validate_source_layout() {
  local tree=$1
  local allow_git=${2:-0}
  [ -d "$tree" ] || die "source tree is not a directory: $tree" 4

  local missing_files=() missing_dirs=() empty_dirs=() f d
  # shellcheck disable=SC2086
  for f in ${REQUIRED_SOURCE_FILES}; do
    [ -f "${tree}/${f}" ] || missing_files+=("$f")
  done
  if [ "${#missing_files[@]}" -gt 0 ]; then
    die "not a complete M2TW/RTW (REX+M2EX) source tree (${tree}): missing files: ${missing_files[*]}" 4
  fi

  # shellcheck disable=SC2086
  for d in ${REQUIRED_SOURCE_DIRS}; do
    if [ ! -d "${tree}/${d}" ]; then
      missing_dirs+=("$d")
    elif [ -z "$(find "${tree}/${d}" -type f -print -quit 2>/dev/null)" ]; then
      empty_dirs+=("$d")
    fi
  done
  if [ "${#missing_dirs[@]}" -gt 0 ] || [ "${#empty_dirs[@]}" -gt 0 ]; then
    die "dual-game source is incomplete: missing data dirs=[${missing_dirs[*]:-none}] empty=[${empty_dirs[*]:-none}]" 4
  fi

  for f in README.md .gitignore; do
    [ -f "${tree}/${f}" ] || warn "source tree is missing expected file: $f (continuing)"
  done

  if [ "$allow_git" -ne 1 ]; then
    if [ -e "${tree}/.git" ] || [ -n "$(find "$tree" -name .git -print -quit 2>/dev/null)" ]; then
      die "unexpected .git inside source tree: ${tree} (pass the clone root instead)" 4
    fi
    if [ -n "$(find "$tree" -type l -print -quit 2>/dev/null)" ]; then
      die "source tree contains symbolic links; Git for Windows may not reproduce them" 4
    fi
  fi

  log "dual-game layout ok: REX ${REX_SOLUTION} -> ${REX_DATA_DIR}, M2EX ${M2EX_SOLUTION} -> ${M2EX_DATA_DIR}"
}

validate_clone() {
  local clone=$1
  local head_commit dirty="" submodules="" lfs=0

  head_commit=$(git -C "$clone" rev-parse HEAD 2>/dev/null) \
    || die "clone has no HEAD: $clone" 4
  if [ "$head_commit" != "$COMMIT" ]; then
    die "clone HEAD (${head_commit}) is not ref '${IMPORT_REF}' (${COMMIT}); check out that ref first" 4
  fi

  dirty=$(git -C "$clone" status --porcelain 2>/dev/null) \
    || die "cannot read clone status: $clone" 4
  if [ -n "$dirty" ]; then
    printf '%s\n' "$dirty" | sed -n '1,20p' >&2
    die "clone has uncommitted changes; refusing to bundle a dirty worktree" 4
  fi

  submodules=$(git -C "$clone" submodule status 2>/dev/null || true)
  if [ -n "$submodules" ]; then
    die "clone has submodules; the build source must be self-contained" 4
  fi
  if git -C "$clone" grep -q -- "filter=lfs" -- .gitattributes 2>/dev/null; then
    lfs=1
  fi
  if [ "$lfs" -eq 1 ]; then
    die "clone uses Git LFS; LFS content is not supported" 4
  fi
  if [ -n "$(git -C "$clone" ls-tree -r "$COMMIT" | awk '$1 == "120000" { print $4; exit }')" ]; then
    die "clone contains symbolic links; Git for Windows may not reproduce them" 4
  fi
}

# compute_tree_fingerprint MODE ROOT [LIST_FILE]
# MODE=tree walks ROOT; MODE=list reads tracked relative paths (NUL-separated).
# Prints three lines: fingerprint, file_count, total_bytes.
compute_tree_fingerprint() {
  python3 - "$@" <<'PY'
import hashlib
import os
import sys

mode, root = sys.argv[1], sys.argv[2]
list_path = sys.argv[3] if len(sys.argv) > 3 else ""

if mode == "tree":
    names = []
    for dirpath, dirnames, filenames in os.walk(root, topdown=True, followlinks=False):
        dirnames[:] = sorted(name for name in dirnames if name != ".git")
        for name in filenames:
            full = os.path.join(dirpath, name)
            if os.path.islink(full):
                continue
            names.append(os.path.relpath(full, root).replace(os.sep, "/"))
elif mode == "list":
    with open(list_path, "rb") as handle:
        raw = handle.read()
    names = []
    for item in raw.split(b"\0"):
        if not item:
            continue
        try:
            names.append(item.decode("utf-8"))
        except UnicodeDecodeError:
            sys.stderr.write("fingerprint: tracked path is not valid UTF-8\n")
            sys.exit(3)
else:
    sys.stderr.write(f"fingerprint: unknown mode {mode!r}\n")
    sys.exit(2)

names.sort()
overall = hashlib.sha256()
total = 0
for rel in names:
    full = os.path.join(root, *rel.split("/"))
    try:
        handle = open(full, "rb")
    except OSError as exc:
        sys.stderr.write(f"fingerprint: cannot read {rel!r}: {exc}\n")
        sys.exit(4)
    file_digest = hashlib.sha256()
    with handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            file_digest.update(chunk)
            total += len(chunk)
    overall.update(f"{file_digest.hexdigest()}  {rel}\n".encode("utf-8"))

print(overall.hexdigest())
print(len(names))
print(total)
PY
}

compute_source_stats() {
  local tree=$1 stats_out=""
  if [ "$KIND" = "clone" ]; then
    local list_file
    new_tmp_file; list_file=$NEW_TMP_FILE
    if ! git -C "$SOURCE_ABS" ls-files -z >"$list_file"; then
      die "cannot list tracked files in clone" 4
    fi
    if ! stats_out=$(compute_tree_fingerprint list "$tree" "$list_file"); then
      die "failed to fingerprint the clone tree" 4
    fi
  else
    if ! stats_out=$(compute_tree_fingerprint tree "$tree"); then
      die "failed to fingerprint the source tree" 4
    fi
  fi

  {
    read -r FINGERPRINT
    read -r SRC_FILE_COUNT
    read -r SRC_TOTAL_BYTES
  } <<<"$stats_out"

  [[ "$FINGERPRINT" =~ ^[0-9a-f]{64}$ ]] || die "internal error: bad fingerprint" 4
  [[ "$SRC_FILE_COUNT" =~ ^[0-9]+$ ]] || die "internal error: bad file count" 4
  [[ "$SRC_TOTAL_BYTES" =~ ^[0-9]+$ ]] || die "internal error: bad byte count" 4

  local max_files=${MAX_SOURCE_FILES:-200000}
  local max_bytes=${MAX_SOURCE_BYTES:-21474836480}
  if ! [[ "$max_files" =~ ^[0-9]+$ ]]; then max_files=200000; fi
  if ! [[ "$max_bytes" =~ ^[0-9]+$ ]]; then max_bytes=21474836480; fi
  if [ "$SRC_FILE_COUNT" -gt "$max_files" ]; then
    die "source tree has ${SRC_FILE_COUNT} files (limit ${max_files}); refusing to import (build tree?)" 4
  fi
  if [ "$SRC_TOTAL_BYTES" -gt "$max_bytes" ]; then
    die "source tree is ${SRC_TOTAL_BYTES} bytes (limit ${max_bytes}); refusing to import (build tree?)" 4
  fi

  log "fingerprint=${FINGERPRINT} files=${SRC_FILE_COUNT} bytes=${SRC_TOTAL_BYTES}"
}

# compute_targets_json TREE
# Print one compact JSON object with per-game target metadata (solutions,
# projects, binaries, data-dir file counts/sizes, package names/appids) plus
# the shared runtime directory totals.
compute_targets_json() {
  local tree=$1
  python3 - "$tree" \
    "$REX_DATA_DIR" "$M2EX_DATA_DIR" "$RUNTIME_DIR" \
    "$REX_SOLUTION" "$M2EX_SOLUTION" "$REX_PROJECT" "$M2EX_PROJECT" \
    "$REX_BINARY" "$M2EX_BINARY" "$REX_TARGET" "$M2EX_TARGET" \
    "$REX_PY_TARGET" "$M2EX_PY_TARGET" "$REX_ARCHIVE" "$M2EX_ARCHIVE" \
    "$REX_APPID" "$M2EX_APPID" "$REX_DISPLAY_NAME" "$M2EX_DISPLAY_NAME" <<'TARGETS_PY'
import json
import os
import sys

tree = sys.argv[1]
keys = [
    "rex_data", "m2ex_data", "runtime_dir",
    "rex_sln", "m2ex_sln", "rex_proj", "m2ex_proj",
    "rex_bin", "m2ex_bin", "rex_target", "m2ex_target",
    "rex_py", "m2ex_py", "rex_archive", "m2ex_archive",
    "rex_appid", "m2ex_appid", "rex_display", "m2ex_display",
]
values = sys.argv[2:]
if len(values) != len(keys):
    sys.stderr.write("compute_targets_json: argument mismatch\n")
    sys.exit(2)
cfg = dict(zip(keys, values))


def dir_stats(relative):
    root = os.path.join(tree, relative)
    files = 0
    total = 0
    for dirpath, _dirnames, filenames in os.walk(root):
        for name in filenames:
            full = os.path.join(dirpath, name)
            if os.path.islink(full):
                continue
            try:
                total += os.path.getsize(full)
                files += 1
            except OSError:
                continue
    return files, total


def file_size(relative):
    try:
        return os.path.getsize(os.path.join(tree, relative))
    except OSError:
        return None


rex_files, rex_bytes = dir_stats(cfg["rex_data"])
m2_files, m2_bytes = dir_stats(cfg["m2ex_data"])
rt_files, rt_bytes = dir_stats(cfg["runtime_dir"])

record = {
    "targets": {
        "rex": {
            "game": cfg["rex_display"],
            "solution": cfg["rex_sln"],
            "solution_bytes": file_size(cfg["rex_sln"]),
            "project": cfg["rex_proj"],
            "project_bytes": file_size(cfg["rex_proj"]),
            "binary": cfg["rex_bin"],
            "build_target": cfg["rex_target"],
            "build_py_target": cfg["rex_py"],
            "data_dir": cfg["rex_data"],
            "data_files": rex_files,
            "data_bytes": rex_bytes,
            "package": cfg["rex_archive"],
            "appid": cfg["rex_appid"],
        },
        "m2ex": {
            "game": cfg["m2ex_display"],
            "solution": cfg["m2ex_sln"],
            "solution_bytes": file_size(cfg["m2ex_sln"]),
            "project": cfg["m2ex_proj"],
            "project_bytes": file_size(cfg["m2ex_proj"]),
            "binary": cfg["m2ex_bin"],
            "build_target": cfg["m2ex_target"],
            "build_py_target": cfg["m2ex_py"],
            "data_dir": cfg["m2ex_data"],
            "data_files": m2_files,
            "data_bytes": m2_bytes,
            "package": cfg["m2ex_archive"],
            "appid": cfg["m2ex_appid"],
        },
    },
    "runtime": {"dir": cfg["runtime_dir"], "files": rt_files, "bytes": rt_bytes},
    "totals": {"data_files": rex_files + m2_files, "data_bytes": rex_bytes + m2_bytes},
}
print(json.dumps(record, separators=(",", ":")))
TARGETS_PY
}

# ---------------------------------------------------------------------------
# ZIP extraction
# ---------------------------------------------------------------------------
extract_zip_source() {
  require_cmd unzip "install unzip"

  log "hashing source archive (sha256) ..."
  ARCHIVE_SHA=$(sha256_file "$SOURCE_ABS") || die "cannot hash archive" 4
  log "archive sha256=${ARCHIVE_SHA}"

  log "validating archive entry names for Windows compatibility ..."
  guard_run --zip "$SOURCE_ABS"

  local final_tree=""
  if [ "$CHECK_ONLY" -eq 0 ]; then
    IMPORT_INDEX=$(next_import_index)
    final_tree="${REX_SRC_DIR}/import-$(printf '%04d' "$IMPORT_INDEX")"
    [ ! -e "$final_tree" ] || die "import tree already exists: ${final_tree}" 4
  fi

  STAGE_TMP=$(mktemp -d -- "${REX_SRC_DIR}/.extract-$(run_id).XXXXXX") \
    || die "cannot create extraction directory" 4

  log "extracting archive (this can take a while for the full source) ..."
  local rc=0
  set +e
  unzip -q -o "$SOURCE_ABS" -d "$STAGE_TMP"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    die "failed to extract archive (unzip exit ${rc})" 4
  fi

  local root="$STAGE_TMP"
  if [ ! -f "${root}/romans.sln" ]; then
    local -a candidates=()
    local candidate
    while IFS= read -r -d '' sln; do
      candidate=$(dirname -- "$sln")
      if [ -f "${candidate}/medieval2.sln" ]; then
        candidates+=("$candidate")
      fi
    done < <(find "$STAGE_TMP" -maxdepth 4 -type f -name romans.sln -print0 2>/dev/null)
    if [ "${#candidates[@]}" -ne 1 ]; then
      die "cannot find a single source root in archive (romans.sln candidates: ${#candidates[@]})" 4
    fi
    root=${candidates[0]}
  fi

  if [ "$CHECK_ONLY" -eq 1 ]; then
    WORK_TREE=$root
    validate_source_layout "$WORK_TREE"
    guard_run --tree "$WORK_TREE"
    compute_source_stats "$WORK_TREE"
    log "check-only: archive accepted (dual-game layout validated); nothing imported or bundled"
    return 0
  fi

  if [ "$root" = "$STAGE_TMP" ]; then
    mv -- "$STAGE_TMP" "$final_tree" || die "cannot move extracted tree" 4
    STAGE_TMP=""
  else
    mv -- "$root" "$final_tree" || die "cannot move extracted source tree" 4
    rm -rf -- "$STAGE_TMP"
    STAGE_TMP=""
  fi

  WORK_TREE=$final_tree
  validate_source_layout "$WORK_TREE"
  guard_run --tree "$WORK_TREE"
  compute_source_stats "$WORK_TREE"
}

# ---------------------------------------------------------------------------
# synthetic import commit
# ---------------------------------------------------------------------------
next_import_index() {
  local max=0 n d
  for d in "${REX_SRC_DIR}"/import-*; do
    [ -d "$d" ] || continue
    n=${d##*/import-}
    if [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -gt "$max" ]; then
      max=$n
    fi
  done
  if [ -d "$REX_SRC_DIR/import-repo.git" ]; then
    while IFS= read -r tag; do
      n=${tag#import/}
      if [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -gt "$max" ]; then
        max=$n
      fi
    done < <(git --git-dir="${REX_SRC_DIR}/import-repo.git" tag -l 'import/*' 2>/dev/null || true)
  fi
  printf '%d' "$((max + 1))"
}

# find_state_commit_by_fingerprint FINGERPRINT
# Print an existing import commit recorded in a prior state file with the same
# source fingerprint (idempotent re-imports).
find_state_commit_by_fingerprint() {
  local fingerprint=$1 file value commit
  [ -d "$REX_STATE_DIR" ] || return 1
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    value=$(json_get "$file" "source.fingerprint" "" 2>/dev/null) || continue
    [ "$value" = "$fingerprint" ] || continue
    commit=$(json_get "$file" "source.commit" "" 2>/dev/null) || continue
    [ -n "$commit" ] || continue
    if git --git-dir="$BARE_REPO" cat-file -e "${commit}^{commit}" 2>/dev/null; then
      printf '%s' "$commit"
      return 0
    fi
  done < <(find "$REX_STATE_DIR" -maxdepth 1 -type f -name 'source-*.json' -print 2>/dev/null | LC_ALL=C sort)
  return 1
}

# find_history_commit_by_tree TREE_OID
# Fallback reuse path when no state file matches: look for an identical tree in
# the linear import history.
find_history_commit_by_tree() {
  local tree_oid=$1 candidate candidate_tree
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    candidate_tree=$(git --git-dir="$BARE_REPO" rev-parse --verify --quiet "${candidate}^{tree}" 2>/dev/null) || continue
    if [ "$candidate_tree" = "$tree_oid" ]; then
      printf '%s' "$candidate"
      return 0
    fi
  done < <(git --git-dir="$BARE_REPO" rev-list "refs/heads/${IMPORT_REF}" 2>/dev/null || true)
  return 1
}

# reuse_commit COMMIT - record an existing import commit instead of adding a
# duplicate history entry; make sure it carries an import/<n> provenance tag.
reuse_commit() {
  local commit=$1 idx=""
  git --git-dir="$BARE_REPO" cat-file -e "${commit}^{commit}" 2>/dev/null \
    || die "cannot reuse missing import commit: ${commit}" 4
  COMMIT=$commit
  idx=$(git --git-dir="$BARE_REPO" tag --points-at "$COMMIT" 2>/dev/null \
        | sed -n 's|^import/||p' | sort -n | tail -1)
  if [ -z "$idx" ]; then
    idx=$(next_import_index)
    git --git-dir="$BARE_REPO" tag -f "import/${idx}" "$COMMIT" >/dev/null \
      || warn "could not tag reused commit as import/${idx}"
  fi
  IMPORT_INDEX=$idx
  log "source fingerprint already imported as commit ${COMMIT:0:12} (import/${IMPORT_INDEX}); reusing it (no duplicate history entry)"
}

create_import_commit() {
  local tree=$1
  BARE_REPO="${REX_SRC_DIR}/import-repo.git"

  # Identical content re-imports reuse their commit: re-running an import (or
  # re-importing a directory unpacked from the same archive) must not add
  # duplicate history/bundles.
  if [ -d "$BARE_REPO" ]; then
    local existing=""
    if existing=$(find_state_commit_by_fingerprint "$FINGERPRINT"); then
      reuse_commit "$existing"
      return 0
    fi
  else
    git init --bare --quiet --initial-branch="$IMPORT_REF" "$BARE_REPO" \
      || die "cannot create import repository: ${BARE_REPO}" 4
  fi
  git --git-dir="$BARE_REPO" config core.autocrlf false
  git --git-dir="$BARE_REPO" config core.longpaths true

  local message=""
  local targets_line="rex: ${REX_SOLUTION} -> ${REX_DATA_DIR}; m2ex: ${M2EX_SOLUTION} -> ${M2EX_DATA_DIR}"
  if [ "$KIND" = "zip" ]; then
    message=$(printf 'M2TW/RTW (REX+M2EX) source import (zip)\n\narchive: %s\narchive-sha256: %s\nfingerprint: %s\nref: %s\nfile-count: %s\nimport-index: %s\ntargets: %s' \
      "$SOURCE_BASENAME" "$ARCHIVE_SHA" "$FINGERPRINT" "$IMPORT_REF" "$SRC_FILE_COUNT" "$IMPORT_INDEX" "$targets_line")
  else
    message=$(printf 'M2TW/RTW (REX+M2EX) source import (directory)\n\nsource: %s\nfingerprint: %s\nref: %s\nfile-count: %s\nimport-index: %s\ntargets: %s' \
      "$SOURCE_BASENAME" "$FINGERPRINT" "$IMPORT_REF" "$SRC_FILE_COUNT" "$IMPORT_INDEX" "$targets_line")
  fi

  log "staging dual-game tree into import repository ${BARE_REPO} ..."
  if ! git -C "$tree" --git-dir="$BARE_REPO" --work-tree="$tree" add -A -f -- .; then
    die "failed to stage source tree into the import repository" 4
  fi

  local tree_oid
  tree_oid=$(git --git-dir="$BARE_REPO" write-tree) \
    || die "failed to write import tree" 4

  local prev=""
  if git --git-dir="$BARE_REPO" rev-parse --verify --quiet "refs/heads/${IMPORT_REF}" >/dev/null 2>&1; then
    prev=$(git --git-dir="$BARE_REPO" rev-parse --verify "refs/heads/${IMPORT_REF}")
  fi

  # Fallback for a lost/old state file: identical tree already in history.
  if [ -n "$prev" ]; then
    local history_match=""
    if history_match=$(find_history_commit_by_tree "$tree_oid"); then
      reuse_commit "$history_match"
      return 0
    fi
  fi

  local -a commit_args=(-m "$message")
  if [ -n "$prev" ]; then
    commit_args+=(-p "$prev")
  fi

  COMMIT=$(GIT_AUTHOR_NAME="REX Import" \
           GIT_AUTHOR_EMAIL="rex-import@localhost" \
           GIT_AUTHOR_DATE="2000-01-01T00:00:00 +0000" \
           GIT_COMMITTER_NAME="REX Import" \
           GIT_COMMITTER_EMAIL="rex-import@localhost" \
           GIT_COMMITTER_DATE="2000-01-01T00:00:00 +0000" \
           git --git-dir="$BARE_REPO" commit-tree "$tree_oid" "${commit_args[@]}") \
    || die "failed to create synthetic import commit" 4

  git --git-dir="$BARE_REPO" update-ref "refs/heads/${IMPORT_REF}" "$COMMIT" \
    || die "failed to update import ref" 4
  git --git-dir="$BARE_REPO" cat-file -e "${COMMIT}^{commit}" \
    || die "import commit was not created correctly" 4

  if [[ "$IMPORT_INDEX" =~ ^[0-9]+$ ]]; then
    git --git-dir="$BARE_REPO" tag -f "import/${IMPORT_INDEX}" "$COMMIT" >/dev/null \
      || warn "could not create import/${IMPORT_INDEX} provenance tag"
  fi

  log "synthetic import commit=${COMMIT} (contains both REX and M2EX targets)"
}

# ---------------------------------------------------------------------------
# git bundle helpers
# ---------------------------------------------------------------------------
git_bundle_cmd() {
  if [ "$KIND" = "clone" ]; then
    git -C "$SOURCE_ABS" bundle "$@"
  else
    git --git-dir="$BARE_REPO" bundle "$@"
  fi
}

bundle_source_ref() {
  if [ "$KIND" = "clone" ]; then
    printf '%s' "$BUNDLE_REF"
  else
    printf 'refs/heads/%s' "$IMPORT_REF"
  fi
}

bundle_has_commit() {
  local bundle=$1 commit=$2 out
  out=$(git_bundle_cmd list-heads "$bundle" 2>/dev/null) || return 1
  printf '%s\n' "$out" \
    | awk -v commit="$commit" '$1 == commit { found = 1 } END { exit(found ? 0 : 1) }'
}

bundle_verify() {
  local bundle=$1
  git_bundle_cmd verify "$bundle" >/dev/null 2>&1
}

write_sha_sidecar() {
  local path=$1 sha=$2
  printf '%s  %s\n' "$sha" "$(basename -- "$path")" | atomic_write "${path}.sha256"
}

create_bundles() {
  local src_ref
  src_ref=$(bundle_source_ref)

  COMMIT_SHORT=${COMMIT:0:12}
  SEED_BUNDLE="${REX_BUNDLES_DIR}/m2tw-${COMMIT_SHORT}-seed.bundle"

  if [ -f "$SEED_BUNDLE" ] && bundle_has_commit "$SEED_BUNDLE" "$COMMIT"; then
    log "reusing existing seed bundle: ${SEED_BUNDLE}"
  else
    log "creating seed bundle: ${SEED_BUNDLE}"
    rm -f -- "$SEED_BUNDLE" "${SEED_BUNDLE}.sha256"
    if ! git_bundle_cmd create "$SEED_BUNDLE" "$src_ref"; then
      die "failed to create seed bundle" 6
    fi
  fi
  if ! bundle_verify "$SEED_BUNDLE"; then
    die "seed bundle failed git bundle verify: ${SEED_BUNDLE}" 6
  fi
  if ! bundle_has_commit "$SEED_BUNDLE" "$COMMIT"; then
    die "seed bundle does not contain the imported commit" 6
  fi
  SEED_SIZE=$(stat -c '%s' -- "$SEED_BUNDLE") || die "cannot stat seed bundle" 6
  SEED_SHA256=$(sha256_file "$SEED_BUNDLE") || die "cannot hash seed bundle" 6
  write_sha_sidecar "$SEED_BUNDLE" "$SEED_SHA256"

  DELTA_BUNDLE=""
  DELTA_SHA256=""
  DELTA_SIZE=""
  DELTA_BASE_COMMIT=""
  DELTA_BASE_SHORT=""
  DELTA_REASON=""
  MODE="seed"

  if [ -z "$BASE_SPEC" ]; then
    return 0
  fi
  if [ "$FORCE_SEED" -eq 1 ]; then
    DELTA_REASON="forced-seed"
    log "delta skipped (--force-seed)"
    return 0
  fi

  if [ "$KIND" = "clone" ]; then
    DELTA_BASE_COMMIT=$(git -C "$SOURCE_ABS" rev-parse --verify --quiet "${BASE_SPEC}^{commit}" 2>/dev/null || true)
  else
    DELTA_BASE_COMMIT=$(git --git-dir="$BARE_REPO" rev-parse --verify --quiet "${BASE_SPEC}^{commit}" 2>/dev/null || true)
  fi
  if [ -z "$DELTA_BASE_COMMIT" ]; then
    die "base commit not found in the source repository: ${BASE_SPEC}" 4
  fi
  DELTA_BASE_SHORT=${DELTA_BASE_COMMIT:0:12}

  if [ "$DELTA_BASE_COMMIT" = "$COMMIT" ]; then
    DELTA_REASON="base-equals-target"
    log "delta not needed: base commit equals the imported commit"
    return 0
  fi

  local ancestor=0
  if [ "$KIND" = "clone" ]; then
    if git -C "$SOURCE_ABS" merge-base --is-ancestor "$DELTA_BASE_COMMIT" "$COMMIT" 2>/dev/null; then
      ancestor=1
    fi
  else
    if git --git-dir="$BARE_REPO" merge-base --is-ancestor "$DELTA_BASE_COMMIT" "$COMMIT" 2>/dev/null; then
      ancestor=1
    fi
  fi
  if [ "$ancestor" -ne 1 ]; then
    DELTA_REASON="base-not-ancestor"
    warn "base commit ${DELTA_BASE_SHORT} is not an ancestor of ${COMMIT_SHORT}; creating a full seed instead"
    return 0
  fi

  DELTA_BUNDLE="${REX_BUNDLES_DIR}/m2tw-${COMMIT_SHORT}-delta-from-${DELTA_BASE_SHORT}.bundle"
  if [ -f "$DELTA_BUNDLE" ] && bundle_has_commit "$DELTA_BUNDLE" "$COMMIT" && bundle_verify "$DELTA_BUNDLE"; then
    log "reusing existing thin delta bundle: ${DELTA_BUNDLE}"
  else
    log "creating thin delta bundle (${DELTA_BASE_SHORT}..${COMMIT_SHORT}): ${DELTA_BUNDLE}"
    rm -f -- "$DELTA_BUNDLE" "${DELTA_BUNDLE}.sha256"
    if ! git_bundle_cmd create "$DELTA_BUNDLE" "$src_ref" "^${DELTA_BASE_COMMIT}"; then
      die "failed to create delta bundle" 6
    fi
    if ! bundle_verify "$DELTA_BUNDLE"; then
      die "delta bundle failed git bundle verify: ${DELTA_BUNDLE}" 6
    fi
    if ! bundle_has_commit "$DELTA_BUNDLE" "$COMMIT"; then
      die "delta bundle does not contain the imported commit" 6
    fi
  fi
  DELTA_SIZE=$(stat -c '%s' -- "$DELTA_BUNDLE") || die "cannot stat delta bundle" 6
  DELTA_SHA256=$(sha256_file "$DELTA_BUNDLE") || die "cannot hash delta bundle" 6

  local use_seed=0
  if ! awk -v delta="$DELTA_SIZE" -v seed="$SEED_SIZE" \
      'BEGIN { exit !(seed > 0 && delta * 100 >= seed * 80) }'; then
    :
  else
    use_seed=1
  fi
  if [ "$use_seed" -eq 1 ]; then
    DELTA_REASON="delta-too-large"
    warn "delta bundle is ${DELTA_SIZE} bytes (>=80% of seed ${SEED_SIZE}); using the seed instead"
    rm -f -- "$DELTA_BUNDLE" "${DELTA_BUNDLE}.sha256"
    DELTA_BUNDLE=""
    DELTA_SHA256=""
    DELTA_SIZE=""
    return 0
  fi

  write_sha_sidecar "$DELTA_BUNDLE" "$DELTA_SHA256"
  MODE="delta"
}

# ---------------------------------------------------------------------------
# state record
# ---------------------------------------------------------------------------
# resolve_branch - use --branch, or derive a label from the source name.
resolve_branch() {
  if [ -z "$BRANCH" ]; then
    BRANCH=$(python3 "${REX_LIB_DIR}/runs.py" label \
      --input "$SOURCE_BASENAME" --ref "$IMPORT_REF" 2>/dev/null) || BRANCH=""
  fi
  [ -n "$BRANCH" ] || BRANCH="unknown"
  if ! [[ "$BRANCH" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$ ]] || [[ "$BRANCH" == *..* ]]; then
    die "invalid --branch label: ${BRANCH}" 2
  fi
}

write_state() {
  local tree_dir=""
  if [ "$KIND" = "clone" ]; then
    # The clone checkout itself is the authoritative source tree. Record it so
    # Stage 4 can verify archived data files even though clone imports have no
    # extracted import-XXXX tree or import repo.
    tree_dir=$SOURCE_ABS
  elif [ "$KIND" = "zip" ] && [ "$KEEP_TREE" -eq 1 ]; then
    tree_dir=$WORK_TREE
  fi

  STATE_JSON=$(REX_ST_CREATED="$(now_utc)" \
    REX_ST_KIND="$KIND" \
    REX_ST_INPUT="$SOURCE_BASENAME" \
    REX_ST_REF="$IMPORT_REF" \
    REX_ST_BRANCH="$BRANCH" \
    REX_ST_COMMIT="$COMMIT" \
    REX_ST_COMMIT_SHORT="${COMMIT:0:12}" \
    REX_ST_ARCHIVE_SHA="$ARCHIVE_SHA" \
    REX_ST_FINGERPRINT="$FINGERPRINT" \
    REX_ST_FILES="$SRC_FILE_COUNT" \
    REX_ST_BYTES="$SRC_TOTAL_BYTES" \
    REX_ST_GUARD_CHECKED="$GUARD_CHECKED" \
    REX_ST_GUARD_MAX_LEN="$GUARD_MAX_LEN" \
    REX_ST_GUARD_MAX_PATH="$GUARD_MAX_PATH" \
    REX_ST_IMPORT_INDEX="$IMPORT_INDEX" \
    REX_ST_TREE_DIR="$tree_dir" \
    REX_ST_TARGETS="$TARGETS_JSON" \
    REX_ST_IMPORT_REPO="$BARE_REPO" \
    REX_ST_BUNDLE_REF="$(bundle_source_ref)" \
    REX_ST_SEED_PATH="$SEED_BUNDLE" \
    REX_ST_SEED_SHA="$SEED_SHA256" \
    REX_ST_SEED_SIZE="$SEED_SIZE" \
    REX_ST_DELTA_PATH="$DELTA_BUNDLE" \
    REX_ST_DELTA_SHA="$DELTA_SHA256" \
    REX_ST_DELTA_SIZE="$DELTA_SIZE" \
    REX_ST_DELTA_BASE="$DELTA_BASE_COMMIT" \
    REX_ST_MODE="$MODE" \
    REX_ST_DELTA_REASON="$DELTA_REASON" \
    python3 - <<'PY'
import json
import os

env = os.environ


def text(name):
    return env.get(name, "")


def number(name):
    value = text(name)
    if value == "":
        return None
    try:
        return int(value)
    except ValueError:
        return None


def optional(name):
    value = text(name)
    return value if value else None


target_info = {}
RAW_TARGETS = text("REX_ST_TARGETS")
if RAW_TARGETS:
    try:
        target_info = json.loads(RAW_TARGETS)
    except ValueError:
        target_info = {}


seed = {
    "path": text("REX_ST_SEED_PATH"),
    "size": number("REX_ST_SEED_SIZE"),
    "sha256": text("REX_ST_SEED_SHA"),
}
delta = None
if text("REX_ST_DELTA_PATH"):
    delta = {
        "path": text("REX_ST_DELTA_PATH"),
        "size": number("REX_ST_DELTA_SIZE"),
        "sha256": text("REX_ST_DELTA_SHA"),
        "base_commit": optional("REX_ST_DELTA_BASE"),
        "base_short": optional("REX_ST_DELTA_BASE")[:12] if optional("REX_ST_DELTA_BASE") else None,
    }

record = {
    "schema": 1,
    "created_utc": text("REX_ST_CREATED"),
    "generator": "rex-import-source.sh",
    "source": {
        "kind": text("REX_ST_KIND"),
        "input_basename": text("REX_ST_INPUT"),
        "ref": text("REX_ST_REF"),
        "branch": text("REX_ST_BRANCH"),
        "commit": text("REX_ST_COMMIT"),
        "commit_short": text("REX_ST_COMMIT_SHORT"),
        "archive_sha256": optional("REX_ST_ARCHIVE_SHA"),
        "fingerprint": text("REX_ST_FINGERPRINT"),
        "file_count": number("REX_ST_FILES"),
        "total_bytes": number("REX_ST_BYTES"),
        "winpath_guard": {
            "clean": True,
            "checked": number("REX_ST_GUARD_CHECKED"),
            "max_path_length": number("REX_ST_GUARD_MAX_LEN"),
            "max_path": text("REX_ST_GUARD_MAX_PATH"),
        },
        "import_index": number("REX_ST_IMPORT_INDEX"),
        "import_repo": optional("REX_ST_IMPORT_REPO"),
        "tree_dir": optional("REX_ST_TREE_DIR"),
        "targets": target_info.get("targets"),
        "runtime": target_info.get("runtime"),
        "totals": target_info.get("totals"),
    },
    "bundles": {
        "ref": text("REX_ST_BUNDLE_REF"),
        "mode": text("REX_ST_MODE"),
        "delta_reason": optional("REX_ST_DELTA_REASON"),
        "seed": seed,
        "delta": delta,
    },
}
print(json.dumps(record, indent=2))
PY
  ) || die "failed to build source state JSON" 4

  local state_name
  if [ "$KIND" = "clone" ]; then
    state_name="source-clone-${COMMIT:0:12}.json"
  else
    state_name="source-$(printf '%04d' "$IMPORT_INDEX")-${COMMIT:0:12}.json"
  fi
  STATE_FILE="${REX_STATE_DIR}/${state_name}"
  printf '%s\n' "$STATE_JSON" | atomic_write "$STATE_FILE"
  printf '%s\n' "$STATE_JSON" | atomic_write "${REX_STATE_DIR}/source-latest.json"
}

print_summary() {
  if [ "$JSON_OUT" -eq 1 ]; then
    printf '%s\n' "$STATE_JSON"
    return 0
  fi
  printf 'SOURCE_JSON=%s\n' "$STATE_FILE"
  printf 'KIND=%s\n' "$KIND"
  printf 'REF=%s\n' "$IMPORT_REF"
  printf 'BRANCH=%s\n' "$BRANCH"
  printf 'COMMIT=%s\n' "$COMMIT"
  printf 'COMMIT_SHORT=%s\n' "${COMMIT:0:12}"
  printf 'FINGERPRINT=%s\n' "$FINGERPRINT"
  printf 'FILES=%s\n' "$SRC_FILE_COUNT"
  printf 'MAX_PATH=%s\n' "$GUARD_MAX_LEN"
  printf 'TARGETS=rex,m2ex\n'
  printf 'MODE=%s\n' "$MODE"
  printf 'SEED_BUNDLE=%s\n' "$SEED_BUNDLE"
  printf 'SEED_SHA256=%s\n' "$SEED_SHA256"
  printf 'DELTA_BUNDLE=%s\n' "${DELTA_BUNDLE:-}"
  printf 'DELTA_SHA256=%s\n' "${DELTA_SHA256:-}"
}

# ---------------------------------------------------------------------------
# check-only report
# ---------------------------------------------------------------------------
print_check_only() {
  local record
  record=$(REX_CHK_CREATED="$(now_utc)" \
    REX_CHK_KIND="$KIND" \
    REX_CHK_INPUT="$SOURCE_BASENAME" \
    REX_CHK_REF="$IMPORT_REF" \
    REX_CHK_BRANCH="$BRANCH" \
    REX_CHK_ARCHIVE="$ARCHIVE_SHA" \
    REX_CHK_FP="$FINGERPRINT" \
    REX_CHK_FILES="$SRC_FILE_COUNT" \
    REX_CHK_BYTES="$SRC_TOTAL_BYTES" \
    REX_CHK_GUARD_CHECKED="$GUARD_CHECKED" \
    REX_CHK_MAX_LEN="$GUARD_MAX_LEN" \
    REX_CHK_MAX_PATH="$GUARD_MAX_PATH" \
    REX_CHK_TARGETS="$TARGETS_JSON" \
    python3 - <<'CHECK_PY'
import json
import os

env = os.environ


def text(name):
    return env.get(name, "")


def number(name):
    value = text(name)
    if value == "":
        return None
    try:
        return int(value)
    except ValueError:
        return None


target_info = {}
raw_targets = text("REX_CHK_TARGETS")
if raw_targets:
    try:
        target_info = json.loads(raw_targets)
    except ValueError:
        target_info = {}

record = {
    "schema": 1,
    "check_only": True,
    "created_utc": text("REX_CHK_CREATED"),
    "generator": "rex-import-source.sh",
    "source": {
        "kind": text("REX_CHK_KIND"),
        "input_basename": text("REX_CHK_INPUT"),
        "ref": text("REX_CHK_REF"),
        "branch": text("REX_CHK_BRANCH"),
        "commit": None,
        "archive_sha256": text("REX_CHK_ARCHIVE") or None,
        "fingerprint": text("REX_CHK_FP"),
        "file_count": number("REX_CHK_FILES"),
        "total_bytes": number("REX_CHK_BYTES"),
        "winpath_guard": {
            "clean": True,
            "checked": number("REX_CHK_GUARD_CHECKED"),
            "max_path_length": number("REX_CHK_MAX_LEN"),
            "max_path": text("REX_CHK_MAX_PATH"),
        },
        "targets": target_info.get("targets"),
        "runtime": target_info.get("runtime"),
        "totals": target_info.get("totals"),
    },
}
print(json.dumps(record, indent=2))
CHECK_PY
  ) || die "failed to build check-only JSON" 4
  if [ "$JSON_OUT" -eq 1 ]; then
    printf '%s\n' "$record"
    return 0
  fi
  printf 'CHECK_ONLY=1\n'
  printf 'KIND=%s\n' "$KIND"
  printf 'REF=%s\n' "$IMPORT_REF"
  printf 'BRANCH=%s\n' "$BRANCH"
  printf 'ARCHIVE_SHA256=%s\n' "${ARCHIVE_SHA:-}"
  printf 'FINGERPRINT=%s\n' "$FINGERPRINT"
  printf 'FILES=%s\n' "$SRC_FILE_COUNT"
  printf 'TARGETS=rex,m2ex\n'
  printf 'MAX_PATH=%s\n' "$GUARD_MAX_LEN"
}

# ---------------------------------------------------------------------------
# incoming ZIP naming
# ---------------------------------------------------------------------------
# Rename a successfully imported ZIP staged in incoming/ so archives from
# different commits do not overwrite each other:
#   incoming/m2tw-2022.zip -> incoming/m2tw-2022-<commit12>.zip
# Only files already inside REX_INCOMING_DIR are renamed; a source ZIP supplied
# from elsewhere is left untouched.
maybe_rename_incoming_zip() {
  [ "$KIND" = "zip" ] || return 0
  [ -n "$COMMIT" ] || return 0
  local incoming_abs source_dir suffix stem target
  incoming_abs=$(realpath -m -- "$REX_INCOMING_DIR") || return 0
  source_dir=$(dirname -- "$SOURCE_ABS")
  [ "$source_dir" = "$incoming_abs" ] || return 0
  suffix="-${COMMIT:0:12}"
  stem="${SOURCE_ABS%.*}"
  case "${SOURCE_ABS,,}" in
    *.zip) ;;
    *) return 0 ;;
  esac
  # Already named with this commit: nothing to do.
  if [ "${stem%"$suffix"}" != "$stem" ]; then
    return 0
  fi
  target="${stem}${suffix}.zip"
  if [ -e "$target" ]; then
    warn "not renaming ${SOURCE_BASENAME}: target already exists: $(basename -- "$target")"
    return 0
  fi
  if mv -- "$SOURCE_ABS" "$target"; then
    SOURCE_ABS=$target
    SOURCE_BASENAME=$(basename -- "$target")
    log "renamed incoming source archive to ${SOURCE_BASENAME}"
  else
    warn "could not rename incoming source archive; import is still valid"
  fi
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
main() {
  parse_args "$@"
  validate_environment
  ensure_workdirs

  REX_QUIET=$QUIET_OUT
  export REX_QUIET

  # Serialise real imports; read-only --check-only runs can proceed in parallel.
  if [ "$CHECK_ONLY" -eq 0 ]; then
    exec 9>"${REX_WORK_ROOT}/.import.lock" || die "cannot open import lock file" 3
    if ! flock -n 9; then
      die "another import is already running (lock: ${REX_WORK_ROOT}/.import.lock)" 75
    fi
  fi

  detect_source_kind
  validate_environment

  case "$KIND" in
    clone)
      BUNDLE_REF=$(resolve_clone_ref "$SOURCE_ABS" "$IMPORT_REF") \
        || die "ref '${IMPORT_REF}' not found in clone: ${SOURCE_ABS}" 4
      COMMIT=$(git -C "$SOURCE_ABS" rev-parse --verify "${BUNDLE_REF}^{commit}") \
        || die "cannot resolve ref '${BUNDLE_REF}' to a commit" 4
      log "clone commit=${COMMIT} (ref=${BUNDLE_REF})"
      validate_clone "$SOURCE_ABS"
      validate_source_layout "$SOURCE_ABS" 1
      local path_list
      new_tmp_file; path_list=$NEW_TMP_FILE
      git -C "$SOURCE_ABS" ls-tree -r -z --name-only "$COMMIT" >"$path_list" \
        || die "cannot list clone tree paths" 4
      guard_run --list0 "$path_list"
      WORK_TREE=$SOURCE_ABS
      compute_source_stats "$SOURCE_ABS"
      ;;
    zip)
      extract_zip_source
      if [ "$CHECK_ONLY" -eq 0 ]; then
        create_import_commit "$WORK_TREE"
        # A reused commit may already have a retained extracted tree; avoid
        # keeping a duplicate 2.5 GB extraction in that case.
        if [ "$KEEP_TREE" -eq 1 ]; then
          local existing_tree
          existing_tree="${REX_SRC_DIR}/import-$(printf '%04d' "$IMPORT_INDEX")"
          if [ -d "$existing_tree" ] && [ "$existing_tree" != "$WORK_TREE" ]; then
            log "reusing retained source tree ${existing_tree}; removing duplicate extraction ${WORK_TREE}"
            rm -rf -- "$WORK_TREE"
            WORK_TREE=$existing_tree
          fi
        fi
      fi
      ;;
    dir)
      if [ "$IMPORT_REF" != "${SOURCE_REF:-2022}" ]; then
        die "synthetic directory imports always use ref '${SOURCE_REF:-2022}'; --ref applies to git clones only" 4
      fi
      IMPORT_INDEX=$(next_import_index)
      WORK_TREE=$SOURCE_ABS
      validate_source_layout "$WORK_TREE"
      guard_run --tree "$WORK_TREE"
      compute_source_stats "$WORK_TREE"
      if [ "$CHECK_ONLY" -eq 0 ]; then
        create_import_commit "$WORK_TREE"
      fi
      ;;
    *)
      die "internal error: unknown source kind '${KIND}'" 4
      ;;
  esac

  TARGETS_JSON=$(compute_targets_json "$WORK_TREE") \
    || die "failed to collect per-game target metadata" 4

  resolve_branch

  if [ "$CHECK_ONLY" -eq 1 ]; then
    log "check-only: dual-game source is valid; no commit, bundle, or state written"
    print_check_only
    return 0
  fi

  create_bundles

  if [ "$KIND" = "zip" ] && [ "$KEEP_TREE" -eq 0 ]; then
    log "removing extracted tree (--no-keep-tree): ${WORK_TREE}"
    rm -rf -- "$WORK_TREE"
  fi

  # Keep commit-distinct input archives when they are staged in incoming/.
  maybe_rename_incoming_zip

  write_state
  print_summary
}

# resolve_clone_ref CLONE REF
resolve_clone_ref() {
  local clone=$1 ref=$2 candidate
  for candidate in "refs/heads/${ref}" "refs/remotes/origin/${ref}" "refs/tags/${ref}" "${ref}"; do
    if git -C "$clone" rev-parse --verify --quiet "${candidate}^{commit}" >/dev/null 2>&1; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  return 1
}

trap cleanup EXIT
main "$@"
