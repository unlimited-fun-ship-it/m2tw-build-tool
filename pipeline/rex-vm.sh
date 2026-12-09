#!/usr/bin/env bash
# rex-vm.sh - VirtualBox/SSH convenience wrapper for the REX/M2EX pipeline.
#
# Commands:
#   status                  show VM state, SSH key, port and storage summary
#   start [gui|headless]    start the VM (default gui) and add the runtime NAT rule
#   stop                    ACPI shutdown and wait for poweroff
#   ssh -- <remote cmd...>  run a command over the pipeline SSH identity
#   ssh-ready [seconds]     wait until key-only SSH answers
#   nat-add | nat-del       add/remove the runtime SSH port-forward
#   attach-iso <path>       attach a DVD ISO at SATA port 1 (VM must be off)
#   detach-iso              detach the DVD at SATA port 1 (VM must be off)
#
# The NAT rule is runtime-only; it disappears when the VM stops. No persistent
# VM configuration is modified by this script.

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"
load_config "${SCRIPT_DIR}/config.env"

REX_LOG_TAG=rex-vm

usage() {
  cat <<EOF
Usage: $(basename -- "$0") <command> [args]

Commands:
  status                  show VM/SSH/storage status
  start [gui|headless]    start the VM (default gui) and add the SSH NAT rule
  stop                    ACPI shutdown and wait for poweroff
  ssh -- <remote cmd...>  run a remote command over the pipeline SSH identity
  ssh-ready [seconds]     wait until key-only SSH answers (default 120)
  nat-add                 add the runtime SSH port-forward
  nat-del                 remove the runtime SSH port-forward
  attach-iso <path>       attach an ISO at SATA port 1 (VM must be poweroff)
  detach-iso              detach the ISO at SATA port 1 (VM must be poweroff)

VM: ${VM_NAME}  SSH: ${VM_USER}@${SSH_HOST}:${SSH_PORT} (alias ${SSH_ALIAS})
EOF
}

parse_args() {
  [ "$#" -ge 1 ] || { usage >&2; die "missing command" 2; }
  COMMAND=$1
  shift
  case "$COMMAND" in
    status|stop|nat-add|nat-del|detach-iso)
      [ "$#" -eq 0 ] || die "command '$COMMAND' takes no arguments" 2
      ;;
    start)
      START_TYPE=${1:-gui}
      case "$START_TYPE" in
        gui|headless|separate) ;;
        *) die "invalid start type '$START_TYPE' (gui|headless|separate)" 2 ;;
      esac
      [ "$#" -le 1 ] || die "too many arguments for start" 2
      ;;
    ssh-ready)
      SSH_READY_TIMEOUT=${1:-120}
      [[ "$SSH_READY_TIMEOUT" =~ ^[0-9]+$ ]] || die "ssh-ready timeout must be a number" 2
      ;;
    ssh)
      [ "${1:-}" = "--" ] && shift
      [ "$#" -ge 1 ] || die "ssh requires a remote command after --" 2
      SSH_REMOTE_ARGS=("$@")
      ;;
    attach-iso)
      [ "$#" -eq 1 ] || die "attach-iso requires one path" 2
      ISO_PATH=$1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      die "unknown command: $COMMAND" 2
      ;;
  esac
}

require_vbox() {
  require_cmd VBoxManage "install VirtualBox"
}

vm_state() {
  VBoxManage showvminfo "$VM_NAME" --machinereadable 2>/dev/null \
    | sed -n 's/^VMState="\(.*\)"$/\1/p' | head -1
}

vm_field() {
  local key=$1 line
  line=$(VBoxManage showvminfo "$VM_NAME" --machinereadable 2>/dev/null \
    | grep -m1 -E "^\"?${key}\"?=") || return 1
  line=${line#*=}
  line=${line#\"}
  line=${line%\"}
  printf '%s' "$line"
}

sshd_opts() {
  printf '%s\n' \
    -o "BatchMode=yes" \
    -o "ConnectTimeout=5" \
    -o "ServerAliveInterval=10" \
    -o "ServerAliveCountMax=3" \
    -o "StrictHostKeyChecking=accept-new" \
    -o "UserKnownHostsFile=${SSH_KNOWN_HOSTS}" \
    -i "$SSH_KEY_PATH" \
    -p "$SSH_PORT"
}

cmd_status() {
  require_vbox
  local state
  state=$(vm_state)
  state=${state:-unknown}
  echo "VM:          ${VM_NAME}"
  echo "State:       ${state}"
  echo "SSH:         ${VM_USER}@${SSH_HOST}:${SSH_PORT} (alias ${SSH_ALIAS})"
  echo "SSH key:     ${SSH_KEY_PATH} $([ -f "$SSH_KEY_PATH" ] && echo present || echo MISSING)"
  echo "Known hosts: ${SSH_KNOWN_HOSTS} $([ -f "$SSH_KNOWN_HOSTS" ] && echo present || echo missing)"
  if ss -ltn 2>/dev/null | grep -q ":${SSH_PORT}\\b"; then
    echo "Host port:   ${SSH_PORT} listening"
  else
    echo "Host port:   ${SSH_PORT} free"
  fi
  local fwd
  fwd=$(VBoxManage showvminfo "$VM_NAME" --machinereadable 2>/dev/null | grep -cE '^Forwarding\([0-9]+\)=' || true)
  echo "NAT forwards: ${fwd:-0}"
  echo "SATA-1-0:    $(vm_field 'SATA-1-0' 2>/dev/null || echo '?')"
  echo "SATA-3-0:    $(vm_field 'SATA-3-0' 2>/dev/null || echo '?')"
  if [ -f "$BOOTSTRAP_ISO" ]; then
    echo "Bootstrap ISO: ${BOOTSTRAP_ISO}"
  else
    echo "Bootstrap ISO: not built"
  fi
}

cmd_nat_add() {
  require_vbox
  [ "$(vm_state)" = "running" ] || die "VM must be running to add a runtime NAT rule" 5
  VBoxManage controlvm "$VM_NAME" natpf1 delete rex-ssh >/dev/null 2>&1 || true
  VBoxManage controlvm "$VM_NAME" natpf1 "rex-ssh,tcp,${SSH_HOST},${SSH_PORT},,22" \
    || die "failed to add runtime NAT forward" 5
  log "runtime SSH forward: ${SSH_HOST}:${SSH_PORT} -> guest:22"
}

cmd_nat_del() {
  require_vbox
  VBoxManage controlvm "$VM_NAME" natpf1 delete rex-ssh >/dev/null 2>&1 || true
  log "runtime SSH forward removed (if present)"
}

cmd_start() {
  require_vbox
  local state
  state=$(vm_state)
  case "$state" in
    running)
      log "VM is already running"
      ;;
    poweroff|saved|aborted)
      log "starting VM (type: ${START_TYPE})"
      # VirtualBox can briefly hold a machine session after a GUI shutdown.
      # Retry a few times instead of failing the pipeline on that transient.
      local attempt rc=1 out=""
      for attempt in $(seq 1 15); do
        set +e
        out=$(VBoxManage startvm "$VM_NAME" --type "$START_TYPE" 2>&1)
        rc=$?
        set -e
        if [ "$rc" -eq 0 ]; then
          break
        fi
        if printf '%s' "$out" | grep -qi 'already locked by a session'; then
          log "VirtualBox session still locked; retrying start (attempt ${attempt}/15)"
          sleep 2
          continue
        fi
        printf '%s\n' "$out" >&2
        die "VBoxManage startvm failed" 5
      done
      [ "$rc" -eq 0 ] || die "VBoxManage startvm failed after retries" 5
      ;;
    *)
      die "VM state '$state' cannot be started automatically" 5
      ;;
  esac

  local i
  for i in $(seq 1 90); do
    state=$(vm_state)
    [ "$state" = "running" ] && break
    sleep 1
  done
  [ "$(vm_state)" = "running" ] || die "VM did not reach running state" 5
  log "VM running"
  cmd_nat_add
}

cmd_stop() {
  require_vbox
  local state
  state=$(vm_state)
  case "$state" in
    poweroff)
      log "VM is already powered off"
      return 0
      ;;
    running)
      log "requesting ACPI shutdown"
      VBoxManage controlvm "$VM_NAME" acpipowerbutton >/dev/null 2>&1 \
        || die "failed to send ACPI shutdown" 5
      ;;
    paused)
      die "VM is paused; resume/close it manually" 5
      ;;
    *)
      die "VM state '$state' cannot be stopped automatically" 5
      ;;
  esac
  local i
  for i in $(seq 1 180); do
    state=$(vm_state)
    [ "$state" = "poweroff" ] && break
    sleep 1
  done
  [ "$(vm_state)" = "poweroff" ] || die "VM did not power off; shut it down manually" 5
  log "VM powered off"
}

cmd_ssh() {
  require_cmd ssh
  [ -f "$SSH_KEY_PATH" ] || die "SSH key missing: ${SSH_KEY_PATH} (run make-bootstrap-iso.sh)" 3
  local -a opts=()
  mapfile -t opts < <(sshd_opts)
  exec ssh "${opts[@]}" -- "${VM_USER}@${SSH_HOST}" "${SSH_REMOTE_ARGS[@]}"
}

cmd_ssh_ready() {
  require_cmd ssh
  [ -f "$SSH_KEY_PATH" ] || die "SSH key missing: ${SSH_KEY_PATH}" 3
  local -a opts=()
  mapfile -t opts < <(sshd_opts)
  local deadline=$((SECONDS + SSH_READY_TIMEOUT))
  while [ "$SECONDS" -lt "$deadline" ]; do
    if ssh "${opts[@]}" -- "${VM_USER}@${SSH_HOST}" "cmd /c echo SSH_OK" 2>/dev/null | grep -q "SSH_OK"; then
      log "key-only SSH is ready"
      return 0
    fi
    sleep 2
  done
  die "key-only SSH did not become ready within ${SSH_READY_TIMEOUT}s" 5
}

cmd_attach_iso() {
  require_vbox
  [ -f "$ISO_PATH" ] || die "ISO not found: ${ISO_PATH}" 2
  [ "$(vm_state)" = "poweroff" ] || die "VM must be poweroff to attach a DVD" 5
  VBoxManage storageattach "$VM_NAME" --storagectl SATA --port 1 --device 0 \
    --type dvddrive --medium "$ISO_PATH" \
    || die "failed to attach ISO" 5
  log "attached ISO at SATA port 1: ${ISO_PATH}"
}

cmd_detach_iso() {
  require_vbox
  [ "$(vm_state)" = "poweroff" ] || die "VM must be poweroff to detach a DVD" 5
  VBoxManage storageattach "$VM_NAME" --storagectl SATA --port 1 --device 0 \
    --type dvddrive --medium none >/dev/null 2>&1 \
    || VBoxManage storageattach "$VM_NAME" --storagectl SATA --port 1 --device 0 \
         --type dvddrive --medium emptydrive >/dev/null 2>&1 \
    || die "failed to detach ISO at SATA port 1" 5
  log "detached DVD at SATA port 1"
}

main() {
  parse_args "$@"
  case "$COMMAND" in
    status) cmd_status ;;
    start) cmd_start ;;
    stop) cmd_stop ;;
    ssh) cmd_ssh ;;
    ssh-ready) cmd_ssh_ready ;;
    nat-add) cmd_nat_add ;;
    nat-del) cmd_nat_del ;;
    attach-iso) cmd_attach_iso ;;
    detach-iso) cmd_detach_iso ;;
    *) usage >&2; die "unhandled command" 2 ;;
  esac
}

main "$@"
