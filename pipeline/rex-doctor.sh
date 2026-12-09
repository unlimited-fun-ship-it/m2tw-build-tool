#!/usr/bin/env bash
# rex-doctor.sh - read-only preflight for the REX/M2EX host pipeline.
#
# Default mode checks the host plus the VM's configuration (read-only).  It
# NEVER starts the VM and never changes VM configuration.  Pass --vm to add
# guest checks over SSH when the VM is already running and the Stage 2
# bootstrap has completed (otherwise guest checks are reported as SKIP).
#
# Exit codes: 0 all required checks passed, 1 a FAIL (or WARN/SKIP with
# --strict), 2 usage error.

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"
load_config "${SCRIPT_DIR}/config.env"

REX_LOG_TAG=doctor

VM_CHECK=0
JSON_OUT=0
QUIET_OUT=0
STRICT=0

CHECK_IDS=()
declare -A CHECK_STATUS=()
declare -A CHECK_DETAIL=()
declare -A CHECK_REMEDY=()

COUNT_PASS=0
COUNT_WARN=0
COUNT_FAIL=0
COUNT_SKIP=0
COUNT_INFO=0

VM_INFO=""
VM_INFO_OK=0
VM_STATE=""

usage() {
  cat <<EOF
Usage: $(basename -- "$0") [options]

Read-only preflight for the REX/M2EX pipeline.  Never starts the VM.

Options:
  --vm            Also check the guest over SSH (only if the VM is running and
                  the Stage 2 SSH bootstrap is complete; otherwise SKIP).
  --host-only     Host and VM-configuration checks only (default).
  --json          Print a machine-readable JSON report instead of the table.
  --quiet         Only show warnings/failures/skips and the summary.
  --strict        Treat WARN and SKIP as failures for the exit status.
  -h, --help      Show this help.

Exit codes: 0 ok, 1 failures (or strict warnings), 2 usage error.
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --vm)
        VM_CHECK=1
        shift
        ;;
      --host-only|--no-vm)
        VM_CHECK=0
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
      --strict)
        STRICT=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      -*)
        die "unknown option: $1 (try --help)" 2
        ;;
      *)
        die "unexpected argument: $1 (try --help)" 2
        ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# result collection
# ---------------------------------------------------------------------------
add_check() {
  local id=$1 status=$2 detail=$3 remedy=${4:-}
  case "$status" in
    PASS) COUNT_PASS=$((COUNT_PASS + 1)) ;;
    WARN) COUNT_WARN=$((COUNT_WARN + 1)) ;;
    FAIL) COUNT_FAIL=$((COUNT_FAIL + 1)) ;;
    SKIP) COUNT_SKIP=$((COUNT_SKIP + 1)) ;;
    INFO) COUNT_INFO=$((COUNT_INFO + 1)) ;;
    *)
      err "internal error: bad check status '${status}' for ${id}"
      status=FAIL
      COUNT_FAIL=$((COUNT_FAIL + 1))
      ;;
  esac
  CHECK_IDS+=("$id")
  CHECK_STATUS["$id"]=$status
  CHECK_DETAIL["$id"]=$detail
  CHECK_REMEDY["$id"]=$remedy
}

# free_gb PATH -> integer GiB free, or empty
free_gb() {
  local path=$1 kb
  kb=$(df -P -k -- "$path" 2>/dev/null | awk 'NR == 2 { print $4 }') || return 1
  [[ "$kb" =~ ^[0-9]+$ ]] || return 1
  printf '%d' "$((kb / 1024 / 1024))"
}

port_free() {
  python3 - "$1" "$2" <<'PY'
import socket
import sys

host, port = sys.argv[1], int(sys.argv[2])
sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
try:
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind((host, port))
except OSError:
    sys.exit(1)
finally:
    sock.close()
sys.exit(0)
PY
}

# ---------------------------------------------------------------------------
# host checks
# ---------------------------------------------------------------------------
check_host() {
  local os
  os=$(uname -srm 2>/dev/null || true)
  if [ "$(uname -s 2>/dev/null || true)" = "Linux" ]; then
    add_check "host.os" PASS "$os"
  else
    add_check "host.os" FAIL "$os (Linux is required)" "run the pipeline on the Linux host"
  fi

  local bash_major=${BASH_VERSINFO[0]:-0} bash_minor=${BASH_VERSINFO[1]:-0}
  if [ "$bash_major" -gt 4 ] || { [ "$bash_major" -eq 4 ] && [ "$bash_minor" -ge 4 ]; }; then
    add_check "host.bash" PASS "bash ${BASH_VERSION}"
  else
    add_check "host.bash" WARN "bash ${BASH_VERSION} (4.4+ recommended)" "install a newer bash"
  fi

  # Required host commands, grouped for readable output.
  local -a missing=() cmd
  for cmd in git python3 sha256sum sha256_file flock unzip find sort xargs mktemp realpath; do
    [ "$cmd" = "sha256_file" ] && continue
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
  done
  if [ "${#missing[@]}" -eq 0 ]; then
    add_check "host.tools-core" PASS "git $(git --version 2>/dev/null | awk '{print $3}'), python3 $(python3 --version 2>/dev/null | awk '{print $2}')"
  else
    add_check "host.tools-core" FAIL "missing: ${missing[*]}" "install the missing commands"
  fi

  missing=()
  for cmd in ssh scp VBoxManage genisoimage; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
  done
  if [ "${#missing[@]}" -eq 0 ]; then
    local vboxver
    vboxver=$(VBoxManage --version 2>/dev/null | head -1)
    add_check "host.tools-vm" PASS "ssh $(ssh -V 2>&1 | awk '{print $1}'), VBoxManage ${vboxver}"
  else
    add_check "host.tools-vm" FAIL "missing: ${missing[*]}" "install openssh-client, virtualbox, genisoimage"
  fi

  # Work directories.
  local root_ok=1 dir missing_dirs=()
  for dir in "$REX_WORK_ROOT" "$REX_INCOMING_DIR" "$REX_SRC_DIR" "$REX_BUNDLES_DIR" \
             "$REX_LOGS_DIR" "$REX_BOOTSTRAP_DIR" "$REX_STATE_DIR"; do
    if [ ! -d "$dir" ]; then
      missing_dirs+=("$dir")
      root_ok=0
    elif [ ! -w "$dir" ]; then
      root_ok=0
    fi
  done
  if [ "$root_ok" -eq 1 ]; then
    add_check "host.workdirs" PASS "${REX_WORK_ROOT} (7 directories writable)"
  else
    add_check "host.workdirs" FAIL "missing or unwritable: ${missing_dirs[*]:-<root>}" \
      "mkdir -p ${REX_WORK_ROOT}/{incoming,src,bundles,logs,bootstrap,state}"
  fi

  # Disk space.
  local gb
  gb=$(free_gb "$REX_WORK_ROOT" 2>/dev/null || true)
  if [ -n "$gb" ] && [ "$gb" -ge "${MIN_HOST_FREE_GB:-10}" ]; then
    add_check "host.disk-data" PASS "${gb} GiB free on $(df -P -h -- "$REX_WORK_ROOT" 2>/dev/null | awk 'NR == 2 { print $6 }')"
  elif [ -n "$gb" ]; then
    add_check "host.disk-data" FAIL "${gb} GiB free (need >= ${MIN_HOST_FREE_GB:-10} GiB)" "free disk space"
  else
    add_check "host.disk-data" WARN "could not determine free space for ${REX_WORK_ROOT}" "check df"
  fi

  gb=$(free_gb /tmp 2>/dev/null || true)
  if [ -n "$gb" ] && [ "$gb" -ge 2 ]; then
    add_check "host.disk-tmp" PASS "${gb} GiB free on /tmp (bundle round-trip tests)"
  elif [ -n "$gb" ]; then
    add_check "host.disk-tmp" WARN "${gb} GiB free on /tmp (>= 2 GiB recommended for tests)" "free /tmp"
  else
    add_check "host.disk-tmp" WARN "could not determine /tmp free space" "check df /tmp"
  fi

  # SSH port availability. While the VM is running, the pipeline's runtime NAT
  # rule owns this port; that is the healthy expected state.
  if port_free "$SSH_HOST" "$SSH_PORT"; then
    add_check "host.ssh-port" PASS "${SSH_HOST}:${SSH_PORT} is free"
  else
    local port_vm_state="" port_rex_rule=""
    if command -v VBoxManage >/dev/null 2>&1; then
      port_vm_state=$(VBoxManage showvminfo "$VM_NAME" --machinereadable 2>/dev/null |
        sed -n 's/^VMState="\(.*\)"$/\1/p' | head -1)
      port_rex_rule=$(VBoxManage showvminfo "$VM_NAME" --machinereadable 2>/dev/null |
        grep -E '^Forwarding\([0-9]+\)=.*rex-ssh' | head -1)
    fi
    if [ "$port_vm_state" = "running" ] && [ -n "$port_rex_rule" ]; then
      add_check "host.ssh-port" PASS "${SSH_HOST}:${SSH_PORT} held by the pipeline runtime rule (VM running)"
    else
      add_check "host.ssh-port" WARN "${SSH_HOST}:${SSH_PORT} is already in use" \
        "stop the process using it, or set SSH_PORT"
    fi
  fi

  # SSH identity (created by the Stage 2 bootstrap).
  if [ -f "$SSH_KEY_PATH" ]; then
    local perms
    perms=$(stat -c '%a' -- "$SSH_KEY_PATH" 2>/dev/null || echo "?")
    if [ "$perms" = "600" ] || [ "$perms" = "400" ]; then
      add_check "host.ssh-key" PASS "${SSH_KEY_PATH} (mode ${perms})"
    else
      add_check "host.ssh-key" WARN "${SSH_KEY_PATH} has mode ${perms}" "chmod 600 ${SSH_KEY_PATH}"
    fi
  else
    add_check "host.ssh-key" WARN "${SSH_KEY_PATH} missing" \
      "created by the one-time Stage 2 bootstrap; expected until then"
  fi

  if [ -f "$HOME/.ssh/config" ] && grep -qE "^[[:space:]]*Host[[:space:]]+${SSH_ALIAS}([[:space:]]|$)" "$HOME/.ssh/config" 2>/dev/null; then
    add_check "host.ssh-config" PASS "Host ${SSH_ALIAS} present in ~/.ssh/config"
  else
    add_check "host.ssh-config" WARN "no Host ${SSH_ALIAS} entry in ~/.ssh/config" \
      "created by the Stage 2 bootstrap; expected until then"
  fi

  # Numeric configuration sanity.
  local bad_cfg=()
  for name in WINPATH_MAX_PATH WINPATH_MAX_COMPONENT MAX_SOURCE_FILES MAX_SOURCE_BYTES; do
    eval "value=\${$name:-}"
    [[ "$value" =~ ^[0-9]+$ ]] || bad_cfg+=("$name=$value")
  done
  if [ "${#bad_cfg[@]}" -eq 0 ]; then
    add_check "host.config" PASS "path limits and source limits are numeric"
  else
    add_check "host.config" FAIL "invalid numeric config: ${bad_cfg[*]}" "fix pipeline/config.env"
  fi
}

# ---------------------------------------------------------------------------
# VM configuration checks (read-only; never starts the VM)
# ---------------------------------------------------------------------------
vm_field() {
  local key=$1 line
  line=$(printf '%s\n' "$VM_INFO" | grep -m1 -E "^\"?${key}\"?=" 2>/dev/null) || return 1
  line=${line#*=}
  line=${line#\"}
  line=${line%\"}
  printf '%s' "$line"
}

check_vm() {
  if ! command -v VBoxManage >/dev/null 2>&1; then
    add_check "vm.exists" SKIP "VBoxManage not installed"
    return 0
  fi

  if VM_INFO=$(VBoxManage showvminfo "$VM_NAME" --machinereadable 2>/dev/null); then
    VM_INFO_OK=1
    VM_STATE=$(vm_field "VMState" 2>/dev/null || true)
    add_check "vm.exists" PASS "VM '${VM_NAME}' exists (state: ${VM_STATE:-unknown})"
  else
    VM_INFO_OK=0
    add_check "vm.exists" FAIL "VM '${VM_NAME}' not found via VBoxManage" \
      "import/register the VM or set VM_NAME in config.env"
    add_check "vm.state" SKIP "VM not found"
    add_check "vm.config" SKIP "VM not found"
    add_check "vm.storage" SKIP "VM not found"
    add_check "vm.nat-forward" SKIP "VM not found"
    add_check "vm.bootstrap-iso" SKIP "VM not found"
    return 0
  fi

  case "$VM_STATE" in
    poweroff|running|saved|paused|starting|stopping|saving|restoring|aborted|gurumeditation)
      add_check "vm.state" PASS "${VM_STATE} (doctor never starts or stops the VM)"
      ;;
    *)
      add_check "vm.state" WARN "unexpected state: ${VM_STATE:-unknown}" "inspect the VM in VirtualBox"
      ;;
  esac

  local mem cpus fw nat
  mem=$(vm_field "memory" 2>/dev/null || true)
  cpus=$(vm_field "cpus" 2>/dev/null || true)
  fw=$(vm_field "firmware" 2>/dev/null || true)
  nat=$(vm_field "natnet1" 2>/dev/null || true)
  add_check "vm.config" PASS "memory=${mem} MiB cpus=${cpus} firmware=${fw} natnet1=${nat}"

  local boot_slot kit_iso vdi
  boot_slot=$(vm_field "SATA-1-0" 2>/dev/null || true)
  kit_iso=$(vm_field "SATA-3-0" 2>/dev/null || true)
  vdi=$(vm_field "SATA-2-0" 2>/dev/null || true)
  add_check "vm.storage" PASS "SATA-1(port1)=${boot_slot:-?} SATA-2=${vdi:-?} SATA-3=${kit_iso:-?}"

  local fwd_lines fwd rex_rules
  fwd_lines=$(printf '%s\n' "$VM_INFO" | grep -E '^Forwarding\([0-9]+\)=' 2>/dev/null || true)
  fwd=$(printf '%s\n' "$fwd_lines" | grep -c . 2>/dev/null || true)
  rex_rules=$(printf '%s\n' "$fwd_lines" | grep -c 'rex-ssh' 2>/dev/null || true)
  if [ "${rex_rules:-0}" -gt 0 ] && [ "$VM_STATE" = "running" ]; then
    add_check "vm.nat-forward" PASS "runtime rex-ssh forward active (removed when the VM stops)"
  elif [ "${fwd:-0}" -eq 0 ]; then
    add_check "vm.nat-forward" PASS "no NAT port-forward rules"
  else
    add_check "vm.nat-forward" WARN "${fwd} NAT port-forward rule(s) present" \
      "the pipeline uses a runtime-only rule; review with showvminfo"
  fi

  # Accept the ISO where make-bootstrap-iso.sh writes it: either the work-root
  # bootstrap dir or the configured BOOTSTRAP_ISO (VM_DISKS_DIR based, supplied
  # by config.env -- portable, so no build-machine path is hardcoded here).
  local iso_path config_iso iso_found=""
  iso_path="${REX_BOOTSTRAP_DIR}/rex-bootstrap.iso"
  config_iso=${BOOTSTRAP_ISO:-}
  if [ -f "$iso_path" ]; then
    iso_found=$iso_path
  elif [ -n "$config_iso" ] && [ -f "$config_iso" ]; then
    iso_found=$config_iso
  fi
  if [ -n "$iso_found" ]; then
    add_check "vm.bootstrap-iso" PASS "Stage 2 bootstrap ISO exists (${iso_found})"
  else
    add_check "vm.bootstrap-iso" WARN "Stage 2 bootstrap ISO not built yet" \
      "run make-bootstrap-iso.sh before the first SSH bootstrap"
  fi
}

# ---------------------------------------------------------------------------
# pipeline state checks
# ---------------------------------------------------------------------------
check_pipeline() {
  local latest="${REX_STATE_DIR}/source-latest.json"
  if [ -f "$latest" ]; then
    local kind commit fingerprint mode
    kind=$(json_get "$latest" "source.kind" "?") || kind="?"
    commit=$(json_get "$latest" "source.commit_short" "?") || commit="?"
    fingerprint=$(json_get "$latest" "source.fingerprint" "?") || fingerprint="?"
    mode=$(json_get "$latest" "bundles.mode" "?") || mode="?"
    add_check "pipeline.source" PASS "kind=${kind} commit=${commit} fingerprint=${fingerprint:0:16}… mode=${mode}"

    local rex_files m2ex_files rex_dir m2ex_dir
    rex_files=$(json_get "$latest" "source.targets.rex.data_files" "" 2>/dev/null) || rex_files=""
    m2ex_files=$(json_get "$latest" "source.targets.m2ex.data_files" "" 2>/dev/null) || m2ex_files=""
    rex_dir=$(json_get "$latest" "source.targets.rex.data_dir" "" 2>/dev/null) || rex_dir=""
    m2ex_dir=$(json_get "$latest" "source.targets.m2ex.data_dir" "" 2>/dev/null) || m2ex_dir=""
    if [[ "$rex_files" =~ ^[0-9]+$ ]] && [[ "$m2ex_files" =~ ^[0-9]+$ ]]; then
      add_check "pipeline.targets" PASS \
        "REX ${rex_dir:-data_rtw} (${rex_files} files) + M2EX ${m2ex_dir:-data_m2tw} (${m2ex_files} files)"
    else
      add_check "pipeline.targets" WARN "source state has no dual-game target metadata" \
        "re-run rex-import-source.sh to refresh the source record"
    fi
  else
    add_check "pipeline.source" INFO "no source imported yet" "run rex-import-source.sh <zip|clone|dir>"
    add_check "pipeline.targets" INFO "no dual-game target metadata yet" "run rex-import-source.sh"
  fi

  local bundles
  bundles=$(find "$REX_BUNDLES_DIR" -maxdepth 1 -type f -name '*.bundle' 2>/dev/null | wc -l)
  if [ "${bundles:-0}" -gt 0 ]; then
    add_check "pipeline.bundles" PASS "${bundles} git bundle(s) in ${REX_BUNDLES_DIR}"
  else
    add_check "pipeline.bundles" INFO "no git bundles yet" "run rex-import-source.sh"
  fi
}

# ---------------------------------------------------------------------------
# guest checks (opt-in; SSH only, no VM start)
# ---------------------------------------------------------------------------
guest_ssh() {
  timeout 25 ssh \
    -o BatchMode=yes \
    -o ConnectTimeout=5 \
    -o ServerAliveInterval=10 \
    -o ServerAliveCountMax=3 \
    -o StrictHostKeyChecking=accept-new \
    -o "UserKnownHostsFile=${SSH_KNOWN_HOSTS}" \
    -i "$SSH_KEY_PATH" \
    -p "$SSH_PORT" \
    -- "${VM_USER}@${SSH_HOST}" "$@"
}

check_guest() {
  if [ "$VM_CHECK" -eq 0 ]; then
    return 0
  fi
  if [ "$VM_INFO_OK" -ne 1 ] || [ "$VM_STATE" != "running" ]; then
    add_check "guest.ssh" SKIP "VM is ${VM_STATE:-not running}; doctor never starts the VM" \
      "start the VM manually, then re-run with --vm"
    return 0
  fi
  if [ ! -f "$SSH_KEY_PATH" ]; then
    add_check "guest.ssh" SKIP "SSH key ${SSH_KEY_PATH} missing" \
      "run the Stage 2 bootstrap"
    return 0
  fi

  local out=""
  if ! out=$(guest_ssh "cmd /c echo SSH_OK" 2>&1) || ! printf '%s' "$out" | grep -q "SSH_OK"; then
    add_check "guest.ssh" SKIP "SSH not reachable (bootstrap not complete?)" \
      "run the Stage 2 bootstrap; last error: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-160)"
    return 0
  fi
  add_check "guest.ssh" PASS "key-only SSH to ${VM_USER}@${SSH_HOST}:${SSH_PORT}"

  if out=$(guest_ssh "whoami" 2>/dev/null); then
    add_check "guest.identity" PASS "$(printf '%s' "$out" | tr -d '\r' | head -1)"
  else
    add_check "guest.identity" FAIL "could not run whoami over SSH" "check sshd/service"
  fi

  if out=$(guest_ssh "where git" 2>/dev/null) && printf '%s' "$out" | grep -q "git"; then
    add_check "guest.git" PASS "$(printf '%s' "$out" | tr -d '\r' | head -1)"
  else
    add_check "guest.git" FAIL "git not found on guest PATH" \
      "add C:\\Program Files\\Git\\cmd to PATH or install Git for Windows"
  fi

  if out=$(guest_ssh 'cmd /c if exist "C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe" (echo YES) else (echo NO)' 2>/dev/null) \
      && printf '%s' "$out" | grep -q "YES"; then
    add_check "guest.vswhere" PASS "vswhere.exe present"
  else
    add_check "guest.vswhere" FAIL "vswhere.exe not found" "install the Visual Studio Installer/VS"
  fi

  if out=$(guest_ssh 'cmd /c if exist "C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0" (echo YES) else (echo NO)' 2>/dev/null) \
      && printf '%s' "$out" | grep -q "YES"; then
    add_check "guest.sdk" PASS "Windows SDK 10.0.26100.0 present"
  else
    add_check "guest.sdk" FAIL "Windows SDK 10.0.26100.0 not found" \
      "install the pinned SDK via the Visual Studio Installer"
  fi

  local repo_path=${REPO_PATH}
  local drive_letter=${REPO_PATH%%:*}

  if out=$(guest_ssh "powershell -NoProfile -Command \"if (Test-Path '$repo_path/romans.sln') { 'YES' } else { 'NO' }\"" 2>/dev/null) \
      && printf '%s' "$out" | grep -q "YES"; then
    add_check "guest.repo" PASS "${repo_path} existing source tree found (will be seeded in place)"
  else
    add_check "guest.repo" WARN "${repo_path} source tree not found" \
      "the first apply-bundle.ps1 run will create it"
  fi

  local vcpkg=NO nuget=NO packages=NO
  out=$(guest_ssh "powershell -NoProfile -Command \"if ((Test-Path '$repo_path/vcpkg.exe') -or (Test-Path '$repo_path/vcpkg/vcpkg.exe')) { 'YES' } else { 'NO' }\"" 2>/dev/null) || true
  printf '%s' "$out" | grep -q "YES" && vcpkg=YES
  out=$(guest_ssh "powershell -NoProfile -Command \"if ((Test-Path '$NUGET_PATH') -or (Get-Command nuget.exe -ErrorAction SilentlyContinue)) { 'YES' } else { 'NO' }\"" 2>/dev/null) || true
  printf '%s' "$out" | grep -q "YES" && nuget=YES
  out=$(guest_ssh "powershell -NoProfile -Command \"if (Test-Path '$repo_path/packages') { 'YES' } else { 'NO' }\"" 2>/dev/null) || true
  printf '%s' "$out" | grep -q "YES" && packages=YES
  if [ "$vcpkg" = YES ] && [ "$nuget" = YES ] && [ "$packages" = YES ]; then
    add_check "guest.build-tools" PASS "vcpkg, ${NUGET_PATH} and packages/ present"
  else
    add_check "guest.build-tools" WARN "vcpkg=${vcpkg} nuget=${nuget} packages=${packages}" \
      "the build wrapper can bootstrap vcpkg/NuGet, but offline builds need these caches"
  fi

  # Visual Studio / Preview MSVC toolset.
  local vs_test
  vs_test=$(guest_ssh "powershell -NoProfile -Command \"\$vs=(& 'C:/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe' -latest -prerelease -products * -property installationPath); if (\$vs) { 'VS='+\$vs; \$m=Join-Path \$vs 'VC/Auxiliary/Build/Microsoft.VCToolsVersion.Preview.txt'; if (Test-Path \$m) { 'PREVIEW='+(Get-Content \$m -Raw).Trim() } else { 'PREVIEW=missing' } } else { 'VS=missing' }\"" 2>/dev/null) || true
  if printf '%s' "$vs_test" | grep -q "PREVIEW=missing"; then
    add_check "guest.toolset" WARN "Preview MSVC toolset marker missing" \
      "VS Installer > Modify > add 'MSVC Build Tools for x64/x86 (Preview)'"
  elif printf '%s' "$vs_test" | grep -qE "PREVIEW=.|VS=."; then
    add_check "guest.toolset" PASS "$(printf '%s' "$vs_test" | tr '\n' ' ' | tr -s ' ' | cut -c1-160)"
  else
    add_check "guest.toolset" FAIL "could not query Visual Studio" "install Visual Studio 2026 Insiders"
  fi

  # Python 3 (needed by build.py packaging).
  if out=$(guest_ssh "cmd /c python --version" 2>/dev/null) && printf '%s' "$out" | grep -q "Python 3"; then
    add_check "guest.python" PASS "$(printf '%s' "$out" | tr -d '\r' | head -1)"
  else
    add_check "guest.python" WARN "Python 3 not found on PATH" "install Python 3 for build.py packaging"
  fi

  # 7-Zip (build.py packaging; fallback packager otherwise).
  if out=$(guest_ssh "powershell -NoProfile -Command \"if (Test-Path '$SEVENZIP_PATH') { 'YES' } else { 'NO' }\"" 2>/dev/null) \
      && printf '%s' "$out" | grep -q "YES"; then
    add_check "guest.7zip" PASS "$SEVENZIP_PATH present"
  else
    add_check "guest.7zip" WARN "$SEVENZIP_PATH not found" \
      "Stage 3 will use the native archive fallback until 7-Zip is installed"
  fi

  if [ -z "$drive_letter" ]; then drive_letter=C; fi
  out=$(guest_ssh "powershell -NoProfile -Command \"[int]((Get-PSDrive $drive_letter).Free/1GB)\"" 2>/dev/null) || true
  if [[ "$(printf '%s' "$out" | tr -d '\r' | tr -d '[:space:]')" =~ ^[0-9]+$ ]]; then
    local guest_gb
    guest_gb=$(printf '%s' "$out" | tr -d '\r' | tr -d '[:space:]')
    if [ "$guest_gb" -ge "${MIN_GUEST_FREE_GB:-20}" ]; then
      add_check "guest.disk" PASS "${guest_gb} GiB free on ${drive_letter}:"
    else
      add_check "guest.disk" FAIL "${guest_gb} GiB free on ${drive_letter}: (need >= ${MIN_GUEST_FREE_GB:-20} GiB)" \
        "free space on the M2TW_BUILD volume"
    fi
  else
    add_check "guest.disk" WARN "could not read ${drive_letter}: free space over SSH" "check manually"
  fi
}

# ---------------------------------------------------------------------------
# reporting
# ---------------------------------------------------------------------------
json_report() {
  local items="" sep="" id item ok="true"
  if [ "$COUNT_FAIL" -gt 0 ] || { [ "$STRICT" -eq 1 ] && [ $((COUNT_WARN + COUNT_SKIP)) -gt 0 ]; }; then
    ok="false"
  fi
  for id in "${CHECK_IDS[@]}"; do
    item=$(printf '{"id":%s,"status":%s,"detail":%s,"remedy":%s}' \
      "$(json_escape "$id")" \
      "$(json_escape "${CHECK_STATUS[$id]}")" \
      "$(json_escape "${CHECK_DETAIL[$id]}")" \
      "$(json_escape "${CHECK_REMEDY[$id]}")")
    items+="${sep}${item}"
    sep=","
  done
  printf '{"schema":1,"generated_utc":%s,"mode":%s,"vm_name":%s,"checks":[%s],"summary":{"pass":%d,"warn":%d,"fail":%d,"skip":%d,"info":%d},"ok":%s}\n' \
    "$(json_escape "$(now_utc)")" \
    "$(json_escape "$([ "$VM_CHECK" -eq 1 ] && echo "host+vm" || echo "host")")" \
    "$(json_escape "$VM_NAME")" \
    "$items" \
    "$COUNT_PASS" "$COUNT_WARN" "$COUNT_FAIL" "$COUNT_SKIP" "$COUNT_INFO" \
    "$ok"
}

human_report() {
  local id status detail remedy
  printf 'REX/M2EX doctor - %s (mode: %s; doctor never starts the VM)\n' \
    "$(now_utc)" "$([ "$VM_CHECK" -eq 1 ] && echo "host+vm" || echo "host")"
  for id in "${CHECK_IDS[@]}"; do
    status=${CHECK_STATUS[$id]}
    detail=${CHECK_DETAIL[$id]}
    remedy=${CHECK_REMEDY[$id]}
    if [ "$QUIET_OUT" -eq 1 ] && { [ "$status" = "PASS" ] || [ "$status" = "INFO" ]; }; then
      continue
    fi
    printf '[%-4s] %-22s %s\n' "$status" "$id" "$detail"
    if [ -n "$remedy" ] && { [ "$status" = "FAIL" ] || [ "$status" = "WARN" ] || [ "$status" = "SKIP" ]; }; then
      printf '        remedy: %s\n' "$remedy"
    fi
  done
  printf 'Summary: pass=%d warn=%d fail=%d skip=%d info=%d\n' \
    "$COUNT_PASS" "$COUNT_WARN" "$COUNT_FAIL" "$COUNT_SKIP" "$COUNT_INFO"
  if [ "$COUNT_FAIL" -gt 0 ]; then
    printf 'Result: FAIL (%d required check(s) failed)\n' "$COUNT_FAIL"
  elif [ "$STRICT" -eq 1 ] && [ $((COUNT_WARN + COUNT_SKIP)) -gt 0 ]; then
    printf 'Result: FAIL (strict: %d warning/skip(s))\n' "$((COUNT_WARN + COUNT_SKIP))"
  else
    printf 'Result: OK\n'
  fi
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
main() {
  parse_args "$@"
  REX_QUIET=$QUIET_OUT
  export REX_QUIET

  check_host
  check_vm
  check_pipeline
  check_guest

  if [ "$JSON_OUT" -eq 1 ]; then
    json_report
  else
    human_report
  fi

  if [ "$COUNT_FAIL" -gt 0 ]; then
    exit 1
  fi
  if [ "$STRICT" -eq 1 ] && [ $((COUNT_WARN + COUNT_SKIP)) -gt 0 ]; then
    exit 1
  fi
  exit 0
}

main "$@"
