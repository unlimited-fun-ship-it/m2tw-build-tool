#!/usr/bin/env bash
# lib/common.sh - shared helpers for the REX/M2EX host pipeline.
#
# Source this file from pipeline scripts; do not execute it directly.
# Keep this file non-sensitive; do not add login data here.

if [ -n "${_REX_COMMON_SH_LOADED:-}" ]; then
  return 0
fi
_REX_COMMON_SH_LOADED=1

umask 077

# --- resolved paths ---------------------------------------------------------
_REX_COMMON_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
REX_LIB_DIR=${_REX_COMMON_DIR}
REX_PIPELINE_DIR=$(cd -- "${_REX_COMMON_DIR}/.." >/dev/null 2>&1 && pwd -P)
REX_WORK_ROOT=${REX_WORK_ROOT:-$(cd -- "${REX_PIPELINE_DIR}/.." >/dev/null 2>&1 && pwd -P)}

# --- logging ----------------------------------------------------------------
# REX_LOG_TAG is set by each script after sourcing this file (default "rex").
now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
now_epoch() { date -u +%s; }

log() {
  if [ "${REX_QUIET:-0}" = "1" ]; then
    return 0
  fi
  printf '%s [%s] %s\n' "$(now_utc)" "${REX_LOG_TAG:-rex}" "$*" >&2
}

warn() {
  printf '%s [%s:warn] %s\n' "$(now_utc)" "${REX_LOG_TAG:-rex}" "$*" >&2
}

err() {
  printf '%s [%s:error] %s\n' "$(now_utc)" "${REX_LOG_TAG:-rex}" "$*" >&2
}

debug() {
  if [ "${REX_DEBUG:-0}" = "1" ]; then
    printf '%s [%s:debug] %s\n' "$(now_utc)" "${REX_LOG_TAG:-rex}" "$*" >&2
  fi
}

# die MESSAGE [EXIT_CODE]
die() {
  local message=${1:-unknown error}
  local code=${2:-1}
  err "$message"
  exit "$code"
}

# --- requirements -----------------------------------------------------------
# require_cmd COMMAND [REMEDY]
require_cmd() {
  local cmd=${1:-}
  local remedy=${2:-}
  if ! command -v -- "$cmd" >/dev/null 2>&1; then
    if [ -n "$remedy" ]; then
      die "missing required command: $cmd ($remedy)" 3
    fi
    die "missing required command: $cmd" 3
  fi
}

# require_cmds COMMAND...
require_cmds() {
  local cmd
  for cmd in "$@"; do
    require_cmd "$cmd"
  done
}

# --- ids and small helpers --------------------------------------------------
rand_hex() {
  local bytes=${1:-4}
  if command -v od >/dev/null 2>&1; then
    od -An -N "$bytes" -tx1 /dev/urandom | tr -d ' \n'
    return 0
  fi
  local i out=""
  for ((i = 0; i < bytes * 2; i++)); do
    out+=$((RANDOM % 16))
  done
  printf '%s' "$out"
}

# run_id - UTC timestamp plus random suffix, e.g. 20261028T192500Z-a1b2c3
run_id() {
  printf '%s-%s' "$(date -u +%Y%m%dT%H%M%SZ)" "$(rand_hex 3)"
}

sha256_file() {
  local file=${1:-}
  [ -n "$file" ] || die "sha256_file: missing file argument" 2
  [ -f "$file" ] || die "sha256_file: no such file: $file" 2
  local out
  out=$(sha256sum -- "$file") || die "sha256_file: failed to hash: $file" 2
  printf '%s\n' "${out%% *}"
}

json_escape() {
  python3 -c 'import json, sys; sys.stdout.write(json.dumps(sys.argv[1]))' "${1:-}"
}

# --- writes -----------------------------------------------------------------
# atomic_write DEST < content
# Write stdin to DEST via a same-directory temporary file, then rename.
atomic_write() {
  local dest=${1:-}
  [ -n "$dest" ] || die "atomic_write: missing destination" 2
  local dir base tmp rc
  dir=$(dirname -- "$dest")
  base=$(basename -- "$dest")
  mkdir -p -- "$dir" || die "atomic_write: cannot create directory: $dir" 2
  tmp=$(mktemp -- "${dir}/.${base}.tmp.XXXXXX") || die "atomic_write: cannot create temp file in $dir" 2
  rc=0
  cat >"$tmp" || rc=$?
  if [ "$rc" -ne 0 ]; then
    rm -f -- "$tmp"
    return "$rc"
  fi
  chmod 600 -- "$tmp" 2>/dev/null || true
  if ! mv -f -- "$tmp" "$dest"; then
    rm -f -- "$tmp"
    die "atomic_write: cannot replace $dest" 2
  fi
}

# --- JSON -------------------------------------------------------------------
# json_get FILE DOTTED.KEY [DEFAULT]
# Print a scalar (or compact JSON for containers).  Exit 1 when the key is
# missing and no default was supplied; exit 2 when FILE is not valid JSON.
json_get() {
  local file=${1:-}
  local key=${2:-}
  local default=${3-}
  [ -n "$file" ] && [ -n "$key" ] || die "json_get: usage: json_get FILE KEY [DEFAULT]" 2
  python3 - "$file" "$key" "$default" <<'PY'
import json
import sys

path, key, default = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(path, "r", encoding="utf-8") as handle:
        value = json.load(handle)
except Exception:
    sys.exit(2)
for part in key.split("."):
    if isinstance(value, dict) and part in value:
        value = value[part]
    else:
        if default != "":
            print(default)
            sys.exit(0)
        sys.exit(1)
if value is None:
    if default != "":
        print(default)
        sys.exit(0)
    sys.exit(1)
print(value if isinstance(value, str) else json.dumps(value, separators=(",", ":")))
PY
}

# --- configuration and directories -----------------------------------------
# load_config [CONFIG_FILE]
# Source config.env, apply config.local.env overrides, resolve REX_WORK_ROOT, and
# derive the standard work dirs. Variables already set by the caller keep
# precedence over config.local.env and config.env.
load_config() {
  local cfg=${1:-${REX_PIPELINE_DIR}/config.env}
  [ -f "$cfg" ] || die "configuration file not found: $cfg" 3

  # Remember caller-provided values (environment or earlier shell assignments)
  # for the configuration keys, so the untracked local file cannot override them.
  local -A caller_values=()
  local name
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if [ "${!name+x}" = x ]; then
      caller_values[$name]=${!name}
    fi
  done < <(sed -nE 's/^[[:space:]]*: "\$\{([A-Za-z_][A-Za-z0-9_]*):=.*/\1/p; s/^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=.*/\1/p' "$cfg" | sort -u)

  # shellcheck disable=SC1090
  . "$cfg"

  # Machine-specific overrides, deliberately untracked (pipeline/config.local.env).
  local local_cfg
  local_cfg="$(dirname -- "$cfg")/config.local.env"
  if [ -f "$local_cfg" ]; then
    # shellcheck disable=SC1090
    . "$local_cfg"
  fi

  for name in "${!caller_values[@]}"; do
    printf -v "$name" '%s' "${caller_values[$name]}"
    export "$name"
  done

  if [ -z "${REX_WORK_ROOT:-}" ]; then
    REX_WORK_ROOT=$(cd -- "${REX_PIPELINE_DIR}/.." >/dev/null 2>&1 && pwd -P)
  fi
  if command -v realpath >/dev/null 2>&1; then
    REX_WORK_ROOT=$(realpath -m -- "$REX_WORK_ROOT") || die "cannot resolve REX_WORK_ROOT: $REX_WORK_ROOT" 3
  fi

  REX_INCOMING_DIR="${REX_WORK_ROOT}/incoming"
  REX_SRC_DIR="${REX_WORK_ROOT}/src"
  REX_BUNDLES_DIR="${REX_WORK_ROOT}/bundles"
  REX_LOGS_DIR="${REX_WORK_ROOT}/logs"
  REX_BOOTSTRAP_DIR="${REX_WORK_ROOT}/bootstrap"
  REX_STATE_DIR="${REX_WORK_ROOT}/state"

  REX_INCOMING_DIR=${REX_INCOMING_DIR%/}
  REX_SRC_DIR=${REX_SRC_DIR%/}
  REX_BUNDLES_DIR=${REX_BUNDLES_DIR%/}
  REX_LOGS_DIR=${REX_LOGS_DIR%/}
  REX_BOOTSTRAP_DIR=${REX_BOOTSTRAP_DIR%/}
  REX_STATE_DIR=${REX_STATE_DIR%/}

  export REX_WORK_ROOT REX_PIPELINE_DIR REX_LIB_DIR
  export REX_INCOMING_DIR REX_SRC_DIR REX_BUNDLES_DIR REX_LOGS_DIR
  export REX_BOOTSTRAP_DIR REX_STATE_DIR
}

# ensure_workdirs - create the standard host work directories (mode 0700).
ensure_workdirs() {
  local dir
  for dir in \
    "$REX_WORK_ROOT" \
    "$REX_INCOMING_DIR" \
    "$REX_SRC_DIR" \
    "$REX_BUNDLES_DIR" \
    "$REX_LOGS_DIR" \
    "$REX_BOOTSTRAP_DIR" \
    "$REX_STATE_DIR"; do
    [ -n "$dir" ] || continue
    if [ ! -d "$dir" ]; then
      mkdir -p -- "$dir" || die "cannot create directory: $dir" 3
    fi
    [ -w "$dir" ] || die "directory is not writable: $dir" 3
  done
}
