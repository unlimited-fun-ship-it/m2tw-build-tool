#!/usr/bin/env bash
# make-bootstrap-iso.sh - build the one-time Stage 2 SSH bootstrap ISO.
#
# The ISO contains:
#   * bootstrap-ssh.ps1, harden-ssh.ps1, RUN-BOOTSTRAP-AS-ADMIN.cmd, README.txt
#   * authorized_keys (the pipeline public key only; never the private key)
#   * optional OpenSSH-Win64.zip fallback for offline guests
#   * SHA256SUMS for the media files
#
# It also generates the host SSH identity and ~/.ssh/config entry if missing.
# It never contacts the network and stores no account data.

set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
# shellcheck source=lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"
load_config "${SCRIPT_DIR}/config.env"

REX_LOG_TAG=bootstrap-iso

GUEST_DIR="${REX_PIPELINE_DIR}/guest"
OUT_ISO=${BOOTSTRAP_ISO}
OPENSSH_ZIP=""
FORCE=0

SSH_CONFIG_BEGIN="# >>> rex-m2tw pipeline (managed) >>>"
SSH_CONFIG_END="# <<< rex-m2tw pipeline (managed) <<<"

usage() {
  cat <<EOF
Usage: $(basename -- "$0") [options]

Build the one-time REX/M2EX SSH bootstrap ISO and the host SSH identity.

Options:
  --out PATH          ISO output path (default: ${BOOTSTRAP_ISO})
  --openssh-zip PATH  Optional local OpenSSH-Win64.zip fallback to include
                      (no download is attempted; without it the guest uses the
                      in-box Windows OpenSSH Server capability)
  --force             Overwrite an existing ISO
  -h, --help          Show this help.

Outputs:
  ISO path, ISO SHA-256, public-key fingerprint, staging directory.

The ISO contains only the PUBLIC key. The private key stays in ${SSH_KEY_PATH}.
EOF
}

make_tmp_file() {
  local file
  file=$(mktemp -- "${REX_BOOTSTRAP_DIR}/.tmp.XXXXXX") || die "cannot create temporary file" 3
  printf '%s' "$file"
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --out)
        [ "$#" -ge 2 ] || die "--out requires a path" 2
        OUT_ISO=$2
        shift 2
        ;;
      --out=*)
        OUT_ISO=${1#*=}
        shift
        ;;
      --openssh-zip)
        [ "$#" -ge 2 ] || die "--openssh-zip requires a path" 2
        OPENSSH_ZIP=$2
        shift 2
        ;;
      --openssh-zip=*)
        OPENSSH_ZIP=${1#*=}
        shift
        ;;
      --force)
        FORCE=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown argument: $1 (try --help)" 2
        ;;
    esac
  done
}

init_ssh_identity() {
  local ssh_dir
  ssh_dir=$(dirname -- "$SSH_KEY_PATH")
  mkdir -p -- "$ssh_dir" || die "cannot create SSH directory: $ssh_dir" 3
  chmod 700 -- "$ssh_dir" 2>/dev/null || true

  if [ ! -f "$SSH_KEY_PATH" ]; then
    log "generating SSH identity (ed25519, no passphrase): ${SSH_KEY_PATH}"
    ssh-keygen -q -t ed25519 -N "" -C "rex-m2tw-pipeline" -f "$SSH_KEY_PATH" \
      || die "ssh-keygen failed" 3
  else
    log "using existing SSH identity: ${SSH_KEY_PATH}"
  fi
  chmod 600 -- "$SSH_KEY_PATH"

  if [ ! -s "${SSH_KEY_PATH}.pub" ]; then
    ssh-keygen -y -f "$SSH_KEY_PATH" > "${SSH_KEY_PATH}.pub" \
      || die "cannot derive public key" 3
  fi
  chmod 644 -- "${SSH_KEY_PATH}.pub"

  if [ ! -f "$SSH_KNOWN_HOSTS" ]; then
    : > "$SSH_KNOWN_HOSTS"
  fi
  chmod 600 -- "$SSH_KNOWN_HOSTS"
}

ensure_ssh_config() {
  local cfg="${HOME}/.ssh/config"
  if [ ! -f "$cfg" ]; then
    : > "$cfg"
  fi
  chmod 600 -- "$cfg" 2>/dev/null || true

  if grep -qF -- "$SSH_CONFIG_BEGIN" "$cfg"; then
    log "SSH config block already present in ${cfg}"
    return 0
  fi
  if grep -qE "^[[:space:]]*Host[[:space:]]+${SSH_ALIAS}([[:space:]]|$)" "$cfg"; then
    warn "an existing 'Host ${SSH_ALIAS}' entry is present; leaving ${cfg} unchanged"
    return 0
  fi

  log "adding 'Host ${SSH_ALIAS}' to ${cfg}"
  {
    printf '\n%s\n' "$SSH_CONFIG_BEGIN"
    printf 'Host %s\n' "$SSH_ALIAS"
    printf '    HostName %s\n' "$SSH_HOST"
    printf '    Port %s\n' "$SSH_PORT"
    printf '    User %s\n' "$VM_USER"
    printf '    IdentityFile %s\n' "$SSH_KEY_PATH"
    printf '    IdentitiesOnly yes\n'
    printf '    UserKnownHostsFile %s\n' "$SSH_KNOWN_HOSTS"
    printf '    StrictHostKeyChecking accept-new\n'
    printf '    ServerAliveInterval 30\n'
    printf '    ServerAliveCountMax 6\n'
    printf '    ConnectTimeout 10\n'
    printf '%s\n' "$SSH_CONFIG_END"
  } >> "$cfg"
  chmod 600 -- "$cfg"
}

find_local_openssh_zip() {
  local candidates=(
    "${REX_BOOTSTRAP_DIR}/OpenSSH-Win64.zip"
    "${REX_INCOMING_DIR}/OpenSSH-Win64.zip"
    "${VM_DISKS_DIR}/OpenSSH-Win64.zip"
  )
  local path
  for path in "${candidates[@]}"; do
    if [ -f "$path" ]; then
      printf '%s' "$path"
      return 0
    fi
  done
  return 1
}

build_iso() {
  require_cmds ssh-keygen genisoimage sha256sum
  init_ssh_identity
  ensure_ssh_config

  local stage="${REX_BOOTSTRAP_DIR}/staging"
  rm -rf -- "$stage"
  mkdir -p -- "$stage" || die "cannot create staging directory" 3

  local name
  for name in bootstrap-ssh.ps1 harden-ssh.ps1 RUN-BOOTSTRAP-AS-ADMIN.cmd; do
    [ -f "${GUEST_DIR}/${name}" ] || die "missing guest bootstrap file: ${GUEST_DIR}/${name}" 3
    cp -- "${GUEST_DIR}/${name}" "${stage}/${name}"
  done

  cp -- "${SSH_KEY_PATH}.pub" "${stage}/authorized_keys"
  chmod 600 -- "${stage}/authorized_keys"

  local iso_zip=""
  if [ -n "$OPENSSH_ZIP" ]; then
    [ -f "$OPENSSH_ZIP" ] || die "OpenSSH fallback ZIP not found: ${OPENSSH_ZIP}" 3
    iso_zip=$OPENSSH_ZIP
  elif iso_zip=$(find_local_openssh_zip); then
    log "including local OpenSSH fallback ZIP: ${iso_zip}"
  else
    iso_zip=""
    warn "no local OpenSSH-Win64.zip fallback; the guest will use the in-box Windows OpenSSH Server capability"
  fi
  if [ -n "$iso_zip" ]; then
    cp -- "$iso_zip" "${stage}/OpenSSH-Win64.zip"
  fi

  cat > "${stage}/README.txt" <<EOF
REX/M2EX BUILD PIPELINE - ONE-TIME WINDOWS SSH BOOTSTRAP
========================================================

This ISO is attached by the Linux host. This is a one-time step.

1. Log in to Windows with your normal administrator account.
2. Open File Explorer -> This PC -> the DVD drive labelled ${BOOTSTRAP_VOLUME}.
3. Double-click RUN-BOOTSTRAP-AS-ADMIN.cmd.
4. Click "Yes" on the Windows administrator prompt (UAC).
5. Wait until the elevated PowerShell window prints:

       SSH READY

   Leave that window open and tell the Linux host that SSH READY was shown.
   The host will verify key-only access and then disable interactive
   authentication.

What this does:
  * installs/enables the Windows OpenSSH Server feature
  * adds the pipeline PUBLIC key to the local Administrators authorized keys
  * opens TCP 22 in Windows Firewall and starts the sshd service

No account details are read, written, or transmitted. The private key never
leaves the Linux host.

If something fails, copy the error text from the window (log:
C:\\ProgramData\\m2tw-ci\\bootstrap.log) back to the host.
EOF

  local -a checksum_targets=(README.txt authorized_keys bootstrap-ssh.ps1 harden-ssh.ps1 RUN-BOOTSTRAP-AS-ADMIN.cmd)
  if [ -n "$iso_zip" ]; then
    checksum_targets+=(OpenSSH-Win64.zip)
  fi
  ( cd "$stage" && sha256sum -- "${checksum_targets[@]}" > SHA256SUMS )

  local out_dir
  out_dir=$(dirname -- "$OUT_ISO")
  mkdir -p -- "$out_dir" || die "cannot create ISO output directory: $out_dir" 3
  if [ -e "$OUT_ISO" ] && [ "$FORCE" -ne 1 ]; then
    die "ISO already exists: ${OUT_ISO} (use --force to overwrite)" 2
  fi

  local tmp_iso
  tmp_iso=$(make_tmp_file)
  rm -f -- "$tmp_iso"
  log "building ISO: ${OUT_ISO}"
  genisoimage -quiet -J -joliet-long -r \
    -V "$BOOTSTRAP_VOLUME" \
    -o "$tmp_iso" "$stage" \
    || die "genisoimage failed" 3
  mv -f -- "$tmp_iso" "$OUT_ISO"
  chmod 600 -- "$OUT_ISO"

  local iso_sha size pub_fp
  iso_sha=$(sha256_file "$OUT_ISO")
  size=$(stat -c '%s' -- "$OUT_ISO")
  pub_fp=$(ssh-keygen -lf "${SSH_KEY_PATH}.pub" | awk '{print $2}')
  printf '%s  %s\n' "$iso_sha" "$(basename -- "$OUT_ISO")" | atomic_write "${OUT_ISO}.sha256"

  if command -v 7z >/dev/null 2>&1; then
    if ! 7z l "$OUT_ISO" >/dev/null 2>&1; then
      die "built ISO cannot be listed by 7z: ${OUT_ISO}" 3
    fi
  fi

  log "ISO built: ${OUT_ISO} (${size} bytes)"
  printf 'ISO_PATH=%s\n' "$OUT_ISO"
  printf 'ISO_SIZE=%s\n' "$size"
  printf 'ISO_SHA256=%s\n' "$iso_sha"
  printf 'ISO_SHA256_FILE=%s\n' "${OUT_ISO}.sha256"
  printf 'PUBLIC_KEY=%s\n' "${SSH_KEY_PATH}.pub"
  printf 'PUBLIC_KEY_FINGERPRINT=%s\n' "$pub_fp"
  printf 'PRIVATE_KEY=%s\n' "$SSH_KEY_PATH"
  printf 'SSH_CONFIG_ALIAS=%s\n' "$SSH_ALIAS"
  printf 'STAGING_DIR=%s\n' "$stage"
}

main() {
  parse_args "$@"
  ensure_workdirs
  build_iso
}

main "$@"
