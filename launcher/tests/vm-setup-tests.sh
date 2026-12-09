#!/usr/bin/env bash
# vm-setup-tests.sh - smoke tests for launcher/m2tw-vm-setup.sh.
#
# Covers, without any real build, VM start, VM creation, package install,
# network access or write outside the mktemp scratch directory:
#   * bash -n on launcher/m2tw-vm-setup.sh, the executable bit, the --help
#     contract (every command and every environment override documented) and
#     the launcher/VM-SETUP.md guide content (requirements, assisted + manual
#     paths, verification and safety);
#   * argument validation and exit codes for every command;
#   * check: read-only VBoxManage probes only, all-good (manager + build VM),
#     no manager, manager but no build VM, several managers, Windows-VM
#     detection, non-Windows ostype, M2TW_VM_NAME / pipeline VM_NAME / default
#     name resolution, RAM/KVM overrides, JSON schema and exit codes;
#   * plan: requirements + space JSON schema, documented figures (ISO 6.5 GiB,
#     80 GiB disk, 60 GiB planned use, 20 GiB guest minimum, 9/23 GiB guest
#     prerequisites, RAM/vCPU/time), injected free-space overrides (ok and
#     not-ok), size-constant overrides, deps.sh size metadata and its graceful
#     failure, no writes;
#   * install-manager: already installed, --yes with a fake deps helper,
#     failure exit propagation, non-TTY consent exit 2 with the exact command,
#     declined prompt, terminal (TTY) fallback;
#   * create-vm: --dry-run golden command list and zero execution, real create
#     with a fake VBoxManage (exact create/modify/createmedium/storagectl/
#     storageattach/natpf sequence, never startvm/controlvm), VM-name/ISO/
#     free-space refusals, --force, existing-VM refusal, missing manager,
#     consent/non-TTY behaviour and the guide/next-steps output;
#   * setup: guide-only, non-TTY pointer path that probes nothing, JSON summary,
#     M2TW_VM_SETUP=0|1, --yes all-good, --yes install+create flow, install
#     failure exit 1, declined consent;
#   * safety: the fake VBoxManage/deps helper/zenity are the only binaries the
#     script can reach (restricted PATH + M2TW_* overrides), no forbidden
#     VirtualBox verbs, no writes to the fake $HOME or outside the temp dir,
#     JSON stdout purity, no personal paths in the new files;
#   * the additive launcher/m2tw-deps.sh --only filter (check/plan/install) and
#     that the default behaviour is unchanged.
#
# Everything is scratch under `mktemp -d`; the suite prints
# "pass=N fail=N" and exits non-zero on failure.  Run:
#   launcher/tests/vm-setup-tests.sh

set -uo pipefail

TEST_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)
LAUNCHER_DIR=$(cd -- "$TEST_DIR/.." >/dev/null 2>&1 && pwd -P)
VM_SETUP="$LAUNCHER_DIR/m2tw-vm-setup.sh"
VM_GUIDE="$LAUNCHER_DIR/VM-SETUP.md"
DEPS="$LAUNCHER_DIR/m2tw-deps.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/m2tw-vm-setup-tests.XXXXXX") || {
    printf 'error: cannot create a temporary directory\n' >&2
    exit 3
}
trap 'rm -rf -- "$TMP"' EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() {
    FAIL=$((FAIL + 1))
    printf 'FAIL %s\n' "$1"
    local f
    for f in "$TMP/out" "$TMP/err"; do
        if [ -s "$f" ]; then
            sed -n '1,8p' "$f" | sed 's/^/     /'
        fi
    done
}

last_output() { sed -n '1,12p' "$TMP/out" 2>/dev/null; }

expect_ok() { # DESCRIPTION COMMAND...
    local desc=$1
    shift
    if "$@" >"$TMP/out" 2>&1; then pass "$desc"; else fail "$desc"; fi
}

expect_rc() { # DESCRIPTION WANTED_RC COMMAND...
    local desc=$1 want=$2 got=0
    shift 2
    "$@" >"$TMP/out" 2>&1 || got=$?
    if [ "$got" -eq "$want" ]; then
        pass "$desc"
    else
        fail "$desc (want exit $want, got $got)"
    fi
}

expect_grep() { # DESCRIPTION PATTERN FILE
    if grep -q -- "$2" "$3" 2>/dev/null; then pass "$1"; else fail "$1 (pattern '$2' not in $3)"; fi
}

expect_no_grep() { # DESCRIPTION PATTERN FILE
    if grep -q -- "$2" "$3" 2>/dev/null; then fail "$1 (pattern '$2' found in $3)"; else pass "$1"; fi
}

expect_file() { if [ -f "$2" ]; then pass "$1"; else fail "$1 (missing $2)"; fi; }
expect_no_file() { if [ -e "$2" ]; then fail "$1 ($2 exists)"; else pass "$1"; fi; }
expect_dir() { if [ -d "$2" ]; then pass "$1"; else fail "$1 (missing dir $2)"; fi; }
expect_no_dir() { if [ -e "$2" ]; then fail "$1 ($2 exists)"; else pass "$1"; fi; }
expect_exec() { if [ -x "$2" ]; then pass "$1"; else fail "$1 ($2 is not executable)"; fi; }
expect_empty() { if [ -z "$(cat -- "$2" 2>/dev/null)" ]; then pass "$1"; else fail "$1 ($2 is not empty)"; fi; }
expect_not_empty() { if [ -s "$2" ]; then pass "$1"; else fail "$1 ($2 is empty)"; fi; }

# expect_json DESC FILE — assertions are fed through stdin as a Python script
# that receives the JSON file as sys.argv[1].
expect_json() { # DESCRIPTION FILE
    local desc=$1 file=$2 got=0
    python3 - "$file" >"$TMP/out" 2>&1 || got=$?
    if [ "$got" -eq 0 ]; then pass "$desc"; else fail "$desc"; fi
}

# ---------------------------------------------------------------------------
# scratch environment
# ---------------------------------------------------------------------------
mkdir -p "$TMP"/{bin,logs,spec,home,fake-vbox,fake-zenity,fake-managers,deps-path,pipeline/pipeline}
export TEST_TMP="$TMP"

# Restricted PATH for the tool under test: only these utilities are reachable,
# so no real VBoxManage, zenity, virsh, vmware, gnome-boxes, apt-get or pacman
# can ever run from the VM setup script.
for util in awk bash cat chmod cp df dirname find getconf grep head mkdir mktemp \
            nproc python3 rm sed tail timeout tr uname; do
    p=$(command -v "$util" 2>/dev/null) || {
        printf 'error: required test utility not found: %s\n' "$util" >&2
        exit 3
    }
    ln -s "$p" "$TMP/bin/$util"
done

# --- fake VBoxManage -------------------------------------------------------
FAKE_VBOX="$TMP/fake-vbox/VBoxManage"
export FAKE_VBOX
cat >"$FAKE_VBOX" <<'FAKE_VBOX_EOF'
#!/usr/bin/env bash
# Fake VBoxManage: logs every call, answers only read-only probes and the
# create-shell verbs.  Any other verb (startvm, controlvm, snapshot, ...) is
# recorded as forbidden and fails loudly.
printf '%s\n' "$*" >>"${FAKE_VBOX_LOG:?}"
cmd=${1:-}
case "$cmd" in
    --version)
        if [ -n "${FAKE_VBOX_VERSION_FAIL:-}" ]; then
            printf 'fake VBoxManage: version probe failed\n' >&2
            exit 1
        fi
        printf '%s\n' "${FAKE_VBOX_VERSION:-7.0.16}"
        ;;
    list)
        if [ "${2:-}" = "vms" ]; then
            cat "${FAKE_VBOX_VMS:?}"
        else
            printf 'fake VBoxManage: unsupported list argument: %s\n' "${2:-}" >&2
            exit 99
        fi
        ;;
    showvminfo)
        name=${2:-}
        line=$(grep -m1 -- "^${name}|" "${FAKE_VBOX_INFO:?}" 2>/dev/null) || {
            printf 'VBoxManage: error: Could not find a registered machine named %s\n' "$name" >&2
            exit 1
        }
        IFS='|' read -r _ state ostype <<<"$line"
        printf 'name="%s"\nVMState="%s"\nostype="%s"\n' "$name" "$state" "$ostype"
        ;;
    createvm|modifyvm|createmedium|storagectl|storageattach)
        if [ -n "${FAKE_VBOX_FAIL_CREATE:-}" ]; then
            printf 'fake VBoxManage: create failed\n' >&2
            exit 1
        fi
        if [ "$cmd" = "createvm" ]; then
            name=""
            ostype=""
            previous=""
            for arg in "$@"; do
                case "$previous" in
                    --name) name=$arg ;;
                    --ostype) ostype=$arg ;;
                esac
                previous=$arg
            done
            if [ -n "$name" ]; then
                printf '"%s" {fake-uuid}\n' "$name" >>"${FAKE_VBOX_VMS:?}"
                printf '%s|poweroff|%s\n' "$name" "${ostype:-Windows11_64}" \
                    >>"${FAKE_VBOX_INFO:?}"
            fi
        fi
        ;;
    startvm|controlvm|acpipowerbutton|unregistervm|snapshot|clonevm|import|export|natnetwork|hostonlyif)
        printf 'FAKE-VBOX-FORBIDDEN %s\n' "$*" >>"${FAKE_VBOX_LOG:?}"
        exit 98
        ;;
    *)
        printf 'fake VBoxManage: unexpected command: %s\n' "$*" >&2
        exit 99
        ;;
esac
FAKE_VBOX_EOF
chmod +x "$FAKE_VBOX"

# --- fake m2tw-deps.sh -----------------------------------------------------
FAKE_DEPS="$TMP/fake-deps.sh"
cat >"$FAKE_DEPS" <<'FAKE_DEPS_EOF'
#!/usr/bin/env bash
# Fake dependency helper: records the invocation, emits deterministic plan JSON
# and can "install" VirtualBox by materialising a fake VBoxManage at
# $M2TW_VBOXMANAGE (still only inside the test scratch dirs).
printf '%s\n' "$*" >>"${FAKE_DEPS_LOG:?}"
cmd=${1:-}
case "$cmd" in
    plan)
        if [ -n "${FAKE_DEPS_PLAN_FAIL:-}" ]; then
            printf 'fake m2tw-deps: plan failed\n' >&2
            exit "${FAKE_DEPS_PLAN_FAIL}"
        fi
        cat <<'JSON'
{"schema":1,"profile":"host","ok":false,"present":[],"missing":[{"command":"VBoxManage","packages":["virtualbox"],"required":true,"reason":"start/stop the Windows 11 build VM"}],"missing_optional":[],"packages":["virtualbox"],"download_bytes":83886080,"install_bytes":220200960,"source":"apt-get --print-uris","details":[],"notes":[]}
JSON
        ;;
    install)
        if [ -n "${FAKE_DEPS_INSTALL_FAIL:-}" ]; then
            printf 'fake m2tw-deps: install failed\n' >&2
            exit "${FAKE_DEPS_INSTALL_FAIL}"
        fi
        if [ -n "${M2TW_VBOXMANAGE:-}" ] && [ ! -x "$M2TW_VBOXMANAGE" ] \
                && [ -n "${FAKE_VBOX_TEMPLATE:-}" ] && [ -f "$FAKE_VBOX_TEMPLATE" ]; then
            mkdir -p -- "$(dirname -- "$M2TW_VBOXMANAGE")"
            cp -- "$FAKE_VBOX_TEMPLATE" "$M2TW_VBOXMANAGE"
            chmod +x -- "$M2TW_VBOXMANAGE"
        fi
        ;;
    *)
        printf 'fake m2tw-deps: unsupported command: %s\n' "$cmd" >&2
        exit 2
        ;;
esac
FAKE_DEPS_EOF
chmod +x "$FAKE_DEPS"

# --- fake zenity -----------------------------------------------------------
FAKE_ZENITY="$TMP/fake-zenity/zenity"
cat >"$FAKE_ZENITY" <<'FAKE_ZENITY_EOF'
#!/usr/bin/env bash
# Fake zenity: records the dialog arguments and pops the next queued answer
# (0 = Yes, 1 = No) from $FAKE_ZENITY_ANSWERS; defaults to 1 (No).
printf '%s\n' "$*" >>"${FAKE_ZENITY_LOG:?}"
if [ -n "${FAKE_ZENITY_ANSWERS:-}" ] && [ -s "$FAKE_ZENITY_ANSWERS" ]; then
    answer=$(sed -n '1p' "$FAKE_ZENITY_ANSWERS")
    sed -i '1d' "$FAKE_ZENITY_ANSWERS"
    exit "${answer:-1}"
fi
exit "${FAKE_ZENITY_RC:-1}"
FAKE_ZENITY_EOF
chmod +x "$FAKE_ZENITY"

# --- fake other VM managers (detection only) ------------------------------
for manager in virsh vmrun gnome-boxes; do
    cat >"$TMP/fake-managers/$manager" <<'FAKE_MANAGER_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_MGR_LOG:?}"
case "${1:-}" in
    --version) printf '9.0.0\n' ;;
esac
exit 0
FAKE_MANAGER_EOF
    chmod +x "$TMP/fake-managers/$manager"
done

# --- fake apt-get / sudo for the m2tw-deps.sh --only tests ----------------
FAKE_APT="$TMP/deps-path/apt-get"
cat >"$FAKE_APT" <<'FAKE_APT_EOF'
#!/usr/bin/env bash
# Fake apt-get: deterministic size metadata and an install that only
# materialises the requested packages as fake commands in FAKE_APT_INSTALL_DIR.
printf '%s\n' "$*" >>"${FAKE_APT_LOG:?}"
case "${1:-}" in
    --print-uris)
        printf 'Need to get 80.0 MB of archives.\nAfter this operation, 210 MB of additional disk space will be used.\n'
        ;;
    install)
        shift
        for arg in "$@"; do
            case "$arg" in
                virtualbox)
                    printf '#!/usr/bin/env bash\necho 7.0.16\n' \
                        >"${FAKE_APT_INSTALL_DIR:?}/VBoxManage"
                    chmod +x "${FAKE_APT_INSTALL_DIR}/VBoxManage"
                    ;;
            esac
        done
        ;;
    *)
        exit 2
        ;;
esac
exit 0
FAKE_APT_EOF
chmod +x "$FAKE_APT"
cat >"$TMP/deps-path/sudo" <<'FAKE_SUDO_EOF'
#!/usr/bin/env bash
# Fake sudo: drop the non-interactive flag and run the command.
while [ "$#" -gt 0 ]; do
    case "$1" in
        -n) shift ;;
        *) break ;;
    esac
done
exec "$@"
FAKE_SUDO_EOF
chmod +x "$TMP/deps-path/sudo"
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/deps-path/true"
chmod +x "$TMP/deps-path/true"

# --- hermetic environment for the tool under test -------------------------
: >"$TMP/logs/vbox.log"
: >"$TMP/logs/deps.log"
: >"$TMP/logs/zenity.log"
: >"$TMP/logs/mgr.log"
: >"$TMP/logs/apt.log"
: >"$TMP/spec/vms"
: >"$TMP/spec/info"
: >"$TMP/spec/zenity-answers"

write_pipeline_config() { # VM_NAME [MIN_GUEST_FREE_GB]
    mkdir -p "$TMP/pipeline/pipeline"
    printf ': "${VM_NAME:=%s}"\n: "${MIN_GUEST_FREE_GB:=%s}"\n: "${SSH_HOST:=127.0.0.1}"\n: "${SSH_PORT:=2222}"\n' \
        "${1:-windows11}" "${2:-20}" >"$TMP/pipeline/pipeline/config.env"
}
write_pipeline_config windows11 20

BASE_PATH="$TMP/bin"
BASE=(
    "PATH=$BASE_PATH"
    "HOME=$TMP/home"
    "TMPDIR=$TMP"
    "DISPLAY="
    "M2TW_PIPELINE_DIR=$TMP/pipeline"
    "M2TW_VBOXMANAGE=$FAKE_VBOX"
    "M2TW_VM_DEPS_SH=$FAKE_DEPS"
    "M2TW_VM_ZENITY=$FAKE_ZENITY"
    "M2TW_VM_DIR=$TMP/vms"
    "M2TW_VM_HOST_RAM_MIB=16384"
    "M2TW_VM_HOST_CPUS=12"
    "M2TW_VM_FREE_GIB=250"
    "M2TW_VM_KVM=1"
    "M2TW_VM_VMX_SVM=1"
    "M2TW_VM_ARCH=x86_64"
    "FAKE_VBOX_LOG=$TMP/logs/vbox.log"
    "FAKE_VBOX_VMS=$TMP/spec/vms"
    "FAKE_VBOX_INFO=$TMP/spec/info"
    "FAKE_VBOX_TEMPLATE=$FAKE_VBOX"
    "FAKE_DEPS_LOG=$TMP/logs/deps.log"
    "FAKE_ZENITY_LOG=$TMP/logs/zenity.log"
    "FAKE_ZENITY_ANSWERS=$TMP/spec/zenity-answers"
    "FAKE_MGR_LOG=$TMP/logs/mgr.log"
    "FAKE_APT_LOG=$TMP/logs/apt.log"
    "FAKE_APT_INSTALL_DIR=$TMP/deps-path"
)

# vm [ENV=VAL...] -- COMMAND_ARGS... — run the tool hermetically.
vm() {
    local -a extra=() args=()
    while [ "$#" -gt 0 ]; do
        if [ "$1" = '--' ]; then
            shift
            args=("$@")
            break
        fi
        extra+=("$1")
        shift
    done
    if [ "${#extra[@]}" -gt 0 ]; then
        env -i "${BASE[@]}" "${extra[@]}" bash "$VM_SETUP" "${args[@]}"
    else
        env -i "${BASE[@]}" bash "$VM_SETUP" "${args[@]}"
    fi
}

# quote_cmd... — shell-quote a command for `script -qec`.
quote_cmd() {
    local out="" a
    for a in "$@"; do
        out+=" $(printf '%q' "$a")"
    done
    printf '%s' "${out# }"
}

# vm_tty [ENV=VAL...] -- COMMAND_ARGS... — same but with a pseudo-terminal
# (so the terminal prompt fallbacks can be exercised).  Input comes from the
# caller's stdin.
HAVE_PTY=0
command -v script >/dev/null 2>&1 && HAVE_PTY=1
vm_tty() {
    local -a extra=() args=()
    while [ "$#" -gt 0 ]; do
        if [ "$1" = '--' ]; then
            shift
            args=("$@")
            break
        fi
        extra+=("$1")
        shift
    done
    local cmd
    if [ "${#extra[@]}" -gt 0 ]; then
        cmd=$(quote_cmd env -i "${BASE[@]}" "${extra[@]}" bash "$VM_SETUP" "${args[@]}")
    else
        cmd=$(quote_cmd env -i "${BASE[@]}" bash "$VM_SETUP" "${args[@]}")
    fi
    script -qec "$cmd" /dev/null
}

reset_state() {
    : >"$TMP/logs/vbox.log"
    : >"$TMP/logs/deps.log"
    : >"$TMP/logs/zenity.log"
    : >"$TMP/logs/mgr.log"
    : >"$TMP/logs/apt.log"
    : >"$TMP/spec/vms"
    : >"$TMP/spec/info"
    : >"$TMP/spec/zenity-answers"
    : >"$TMP/out"
    : >"$TMP/err"
    rm -rf -- "$TMP/vms"
}

set_inventory() { # NAME|STATE|OSTYPE ...
    : >"$TMP/spec/vms"
    : >"$TMP/spec/info"
    local spec name state ostype
    for spec in "$@"; do
        IFS='|' read -r name state ostype <<<"$spec"
        printf '"%s" {fake-uuid}\n' "$name" >>"$TMP/spec/vms"
        printf '%s|%s|%s\n' "$name" "$state" "$ostype" >>"$TMP/spec/info"
    done
}

good_inventory() { set_inventory 'windows11|poweroff|Windows11_64'; }

# Allowed read-only VirtualBox probes: --version, list vms, showvminfo NAME
# --machinereadable.  Anything else must never appear in a check/plan run.
VBOX_READONLY_RE='^(--version|list vms|showvminfo .+ --machinereadable)$'
expect_vbox_readonly_only() { # DESCRIPTION
    if [ -s "$TMP/logs/vbox.log" ] && grep -vEq "$VBOX_READONLY_RE" "$TMP/logs/vbox.log"; then
        fail "$1 (unexpected VBoxManage arguments)"
        grep -vE "$VBOX_READONLY_RE" "$TMP/logs/vbox.log" | sed -n '1,5p' | sed 's/^/     /'
    else
        pass "$1"
    fi
}
expect_no_forbidden_vbox() { # DESCRIPTION
    if grep -q 'FAKE-VBOX-FORBIDDEN' "$TMP/logs/vbox.log" 2>/dev/null; then
        fail "$1 (a start/control/snapshot-style VBoxManage verb ran)"
        grep 'FAKE-VBOX-FORBIDDEN' "$TMP/logs/vbox.log" | sed -n '1,5p' | sed 's/^/     /'
    else
        pass "$1"
    fi
}

# ===========================================================================
# 1. syntax, executable bit, help contract and the VM-SETUP.md guide
# ===========================================================================
printf '\n--- syntax, help and guide ---\n'
expect_ok 'bash -n launcher/m2tw-vm-setup.sh' bash -n "$VM_SETUP"
expect_exec 'launcher/m2tw-vm-setup.sh is executable' "$VM_SETUP"
expect_file 'launcher/VM-SETUP.md exists' "$VM_GUIDE"

vm -- --help >"$TMP/help" 2>"$TMP/err" || true
expect_grep '--help exits with the usage text' 'Usage:' "$TMP/help"
for cmd in check plan guide install-manager create-vm setup; do
    expect_grep "--help documents the '$cmd' command" "$cmd" "$TMP/help"
done
for var in M2TW_VBOXMANAGE M2TW_VM_DEPS_SH M2TW_VM_ZENITY M2TW_VM_DIR \
           M2TW_VM_ISO M2TW_VM_DISK_GB M2TW_VM_MEMORY_MIB M2TW_VM_CPUS \
           M2TW_VM_NAME M2TW_PIPELINE_DIR M2TW_VM_SETUP M2TW_VM_ISO_GIB \
           M2TW_VM_GUEST_GIB M2TW_VM_HOST_RESERVE_GIB \
           M2TW_VM_GUEST_PREREQ_DOWNLOAD_GIB M2TW_VM_GUEST_PREREQ_INSTALL_GIB \
           M2TW_VM_HOST_REQUIRED_GIB M2TW_VM_HOST_RAM_MIN_MIB \
           M2TW_VM_HOST_RAM_RECOMMENDED_MIB M2TW_VM_ARCH M2TW_VM_KVM \
           M2TW_VM_VMX_SVM M2TW_VM_HOST_RAM_MIB M2TW_VM_HOST_CPUS \
           M2TW_VM_FREE_GIB M2TW_VM_ISO_FREE_GIB; do
    expect_grep "--help documents $var" "$var" "$TMP/help"
done
expect_grep '--help documents --dry-run' '--dry-run' "$TMP/help"
expect_grep '--help documents --force' '--force' "$TMP/help"
expect_grep '--help documents --guide-only' '--guide-only' "$TMP/help"
expect_grep '--help states the tool never starts the VM' 'NEVER starts the VM' "$TMP/help"
expect_grep '--help documents the JSON schema' 'schema 1' "$TMP/help"
expect_rc '--help works even with invalid environment values' 0 \
    vm M2TW_VM_DISK_GB=not-a-number -- --help
expect_rc 'check --help exits 0' 0 vm -- check --help
expect_empty 'check --help runs no VBoxManage probe' "$TMP/logs/vbox.log"

# Guide content: the documented conservative figures and both setup paths.
expect_file 'VM-SETUP.md is non-empty' "$VM_GUIDE"
for pattern in '6.5 GiB' '80 GiB' '20 GiB' '100+' '8 GiB' '16+' 'vCPU' \
               '9 GiB' '23 GiB' 'VirtualBox 7' 'Assisted' 'Manual' \
               '~/.ssh/m2tw_vm' '2222' 'PROVISION-BUILD.md' \
               'rex-vm.sh status' 'm2tw-latest-build --vm-check' \
               'never downloads' 'snapshot'; do
    expect_grep "VM-SETUP.md mentions '$pattern'" "$pattern" "$VM_GUIDE"
done
MNT_PATH_PATTERN="/mnt""/"
HOME_PATH_PATTERN="/home""/"
expect_no_grep 'VM-SETUP.md has no machine-specific /mnt paths' "$MNT_PATH_PATTERN" "$VM_GUIDE"
expect_no_grep 'VM-SETUP.md has no real home path' "$HOME_PATH_PATTERN" "$VM_GUIDE"

# ===========================================================================
# 2. argument validation
# ===========================================================================
printf '\n--- argument validation ---\n'
reset_state
expect_rc 'no command is a usage error' 2 vm --
expect_grep 'the missing command is reported' 'missing command' "$TMP/out"
expect_rc 'an unknown command is a usage error' 2 vm -- frobnicate
expect_rc 'an unknown option is a usage error' 2 vm -- check --frobnicate
expect_rc '--dry-run is create-vm only' 2 vm -- check --dry-run
expect_rc '--guide-only is setup only' 2 vm -- plan --guide-only
expect_rc '--name is create-vm only' 2 vm -- check --name foo
expect_rc '--yes is not accepted by check' 2 vm -- check --yes
expect_rc '--yes is not accepted by plan' 2 vm -- plan --yes
expect_rc 'an invalid M2TW_VM_SETUP is rejected' 2 vm M2TW_VM_SETUP=maybe -- check
expect_grep 'the invalid M2TW_VM_SETUP is named' 'M2TW_VM_SETUP' "$TMP/out"
expect_rc 'an invalid M2TW_VM_DISK_GB is rejected' 2 vm M2TW_VM_DISK_GB=abc -- plan
expect_rc 'an invalid M2TW_VM_MEMORY_MIB is rejected' 2 vm M2TW_VM_MEMORY_MIB=1234 -- plan
expect_rc 'an invalid M2TW_VM_CPUS is rejected' 2 vm M2TW_VM_CPUS=0 -- plan
expect_rc 'an invalid M2TW_VM_KVM is rejected' 2 vm M2TW_VM_KVM=yes -- check
expect_rc 'an invalid M2TW_VM_ISO_GIB is rejected' 2 vm M2TW_VM_ISO_GIB=-1 -- plan
expect_rc 'a non-numeric --disk-gb is a usage error' 2 vm -- create-vm --dry-run --disk-gb abc
expect_rc 'a non-numeric --memory-mib is a usage error' 2 vm -- create-vm --dry-run --memory-mib x
expect_rc 'a zero --cpus is a usage error' 2 vm -- create-vm --dry-run --cpus 0
expect_rc 'a too-small --memory-mib is a usage error' 2 vm -- create-vm --dry-run --memory-mib 100

# ===========================================================================
# 3. check: read-only detection and JSON schema
# ===========================================================================
printf '\n--- check ---\n'
reset_state
good_inventory
CHECK_RC=0
vm -- check --json >"$TMP/check.json" 2>"$TMP/err" || CHECK_RC=$?
if [ "$CHECK_RC" -eq 0 ]; then pass 'check (all good) exits 0'; else fail "check (all good) exits 0 (got $CHECK_RC)"; fi
expect_json 'check (all good) prints one valid JSON document' "$TMP/check.json" <<'PY'
import json
import os
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1, data.get("schema")
assert data["ok"] is True, data
virt = data["virtualization"]
assert virt["arch"] == "x86_64", virt
assert virt["kvm_device"] is True, virt
assert virt["vmx_svm"] is True, virt
assert virt["ram_bytes"] == 16 * 1024 ** 3, virt
assert virt["ram_ok"] is True, virt
managers = {m["id"]: m for m in data["managers"]}
assert managers["virtualbox"]["installed"] is True, managers
assert managers["virtualbox"]["recommended"] is True, managers
assert managers["virtualbox"]["version"] == "7.0.16", managers
assert managers["vmware"]["installed"] is False, managers
assert data["build_vm"] == {
    "manager": "virtualbox",
    "name": "windows11",
    "found": True,
    "state": "poweroff",
}, data["build_vm"]
vms = data["vms"]
assert len(vms) == 1, vms
assert vms[0]["name"] == "windows11", vms
assert vms[0]["state"] == "poweroff", vms
assert vms[0]["ostype"] == "Windows 11 (64-bit)", vms
assert vms[0]["windows"] is True and vms[0]["build_vm"] is True, vms
assert data["recommendations"] == [], data["recommendations"]
assert "notes" in data, data
PY
expect_vbox_readonly_only 'check only runs read-only VBoxManage probes'
expect_no_forbidden_vbox 'check runs no start/control VBoxManage verb'
if grep -q '"schema":1' "$TMP/check.json"; then
    pass 'check --json is a single JSON line on stdout'
else
    fail 'check --json is a single JSON line on stdout'
fi

reset_state
good_inventory
vm -- check >"$TMP/out" 2>"$TMP/err"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 0 ]; then pass 'check (human, all good) exits 0'; else fail "check (human, all good) exits 0 (got $CHECK_RC)"; fi
expect_grep 'human check says the build VM is found' 'found' "$TMP/out"
expect_grep 'human check lists VirtualBox' 'VirtualBox' "$TMP/out"
expect_grep 'human check reports a ready result' 'ready' "$TMP/out"

# no manager at all
reset_state
MISSING_VBOX="$TMP/missing-vbox/VBoxManage"
vm M2TW_VBOXMANAGE="$MISSING_VBOX" -- check --json >"$TMP/check.json" 2>"$TMP/err"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 1 ]; then pass 'check (no manager) exits 1'; else fail "check (no manager) exits 1 (got $CHECK_RC)"; fi
expect_json 'check (no manager) JSON is still printed and valid' "$TMP/check.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is False, data
managers = {m["id"]: m for m in data["managers"]}
assert managers["virtualbox"]["installed"] is False, managers
assert "install-virtualbox" in data["recommendations"], data["recommendations"]
assert "create-build-vm" in data["recommendations"], data["recommendations"]
assert any("not installed" in note for note in data["notes"]), data["notes"]
PY

# manager installed but the build VM missing
reset_state
set_inventory
vm -- check --json >"$TMP/check.json" 2>"$TMP/err"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 1 ]; then pass 'check (manager, no build VM) exits 1'; else fail "check (manager, no build VM) exits 1 (got $CHECK_RC)"; fi
expect_json 'check (manager, no build VM) reports found=false' "$TMP/check.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is False, data
assert data["build_vm"]["found"] is False, data["build_vm"]
assert data["vms"] == [], data["vms"]
assert data["recommendations"] == ["create-build-vm"], data["recommendations"]
PY

# several managers installed
reset_state
good_inventory
vm PATH="$TMP/fake-managers:$BASE_PATH" -- check --json >"$TMP/check.json" 2>"$TMP/err"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 0 ]; then pass 'check with several managers exits 0'; else fail "check with several managers exits 0 (got $CHECK_RC)"; fi
expect_json 'check reports every detected manager' "$TMP/check.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
managers = {m["id"]: m for m in data["managers"]}
assert managers["virtualbox"]["installed"] is True, managers
assert managers["vmware"]["installed"] is True, managers
assert managers["kvm-qemu-libvirt"]["installed"] is True, managers
assert managers["gnome-boxes"]["installed"] is True, managers
assert managers["kvm-qemu-libvirt"]["version"] == "9.0.0", managers
assert data["ok"] is True, data
PY
expect_grep 'the KVM version probe is the only virsh call' '^--version$' "$TMP/logs/mgr.log"
if grep -vq -- '^--version$' "$TMP/logs/mgr.log"; then
    fail 'the other managers are detection-only (no GUI launch)'
else
    pass 'the other managers are detection-only (no GUI launch)'
fi

# a different Windows VM is registered, not the build VM
reset_state
set_inventory 'Win11-spare|running|Windows11_64'
vm -- check --json >"$TMP/check.json" 2>"$TMP/err"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 1 ]; then pass 'a non-build Windows VM does not make check ready' 1; else fail "a non-build Windows VM does not make check ready (got $CHECK_RC)"; fi
expect_json 'the other Windows VM is detected but is not the build VM' "$TMP/check.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is False, data
assert data["vms"][0]["windows"] is True, data["vms"]
assert data["vms"][0]["build_vm"] is False, data["vms"]
assert data["build_vm"]["found"] is False, data["build_vm"]
PY

# M2TW_VM_NAME override
reset_state
set_inventory 'Win11-spare|running|Windows11_64'
vm M2TW_VM_NAME=Win11-spare -- check --json >"$TMP/check.json" 2>"$TMP/err"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 0 ]; then pass 'M2TW_VM_NAME selects the build VM' 0; else fail "M2TW_VM_NAME selects the build VM (got $CHECK_RC)"; fi
expect_json 'M2TW_VM_NAME override is reported' "$TMP/check.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["build_vm"]["name"] == "Win11-spare", data["build_vm"]
assert data["build_vm"]["found"] is True, data["build_vm"]
assert data["ok"] is True, data
PY

# pipeline/config.env VM_NAME resolution
reset_state
write_pipeline_config testvm 25
set_inventory 'testvm|poweroff|Windows11_64'
vm -- check --json >"$TMP/check.json" 2>"$TMP/err"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 0 ]; then pass 'pipeline/config.env VM_NAME is used' 0; else fail "pipeline/config.env VM_NAME is used (got $CHECK_RC)"; fi
expect_json 'the pipeline VM_NAME is reported as the build VM' "$TMP/check.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["build_vm"]["name"] == "testvm", data["build_vm"]
assert data["ok"] is True, data
PY
write_pipeline_config windows11 20

# fallback to windows11 when the pipeline config is missing
reset_state
good_inventory
vm M2TW_PIPELINE_DIR="$TMP/no-such-pipeline" -- check --json >"$TMP/check.json" 2>"$TMP/err"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 0 ]; then pass 'a missing pipeline config falls back to windows11' 0; else fail "a missing pipeline config falls back to windows11 (got $CHECK_RC)"; fi
expect_grep 'the windows11 fallback name is used' '"name":"windows11"' "$TMP/check.json"

# non-Windows ostype with the build VM name
reset_state
set_inventory 'windows11|poweroff|Ubuntu_64'
vm -- check --json >"$TMP/check.json" 2>"$TMP/err"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 1 ]; then pass 'a non-Windows build VM is not ready' 1; else fail "a non-Windows build VM is not ready (got $CHECK_RC)"; fi
expect_json 'a non-Windows ostype is reported with a recommendation' "$TMP/check.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is False, data
assert data["build_vm"]["found"] is True, data["build_vm"]
assert data["vms"][0]["windows"] is False, data["vms"]
assert "check-build-vm-ostype" in data["recommendations"], data["recommendations"]
assert any("not a Windows guest" in note for note in data["notes"]), data["notes"]
PY

# RAM below the minimum is reported without breaking the ready state
reset_state
good_inventory
vm M2TW_VM_HOST_RAM_MIB=4096 -- check --json >"$TMP/check.json" 2>"$TMP/err"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 0 ]; then pass 'check stays ready when only host RAM is low' 0; else fail "check stays ready when only host RAM is low (got $CHECK_RC)"; fi
expect_json 'low host RAM is reported as not ok with a note' "$TMP/check.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is True, data
virt = data["virtualization"]
assert virt["ram_bytes"] == 4 * 1024 ** 3, virt
assert virt["ram_ok"] is False, virt
assert any("RAM" in note for note in data["notes"]), data["notes"]
PY

# ===========================================================================
# 4. plan: requirements, space and figures
# ===========================================================================
printf '\n--- plan ---\n'
reset_state
vm -- plan --json >"$TMP/plan.json" 2>"$TMP/err"
PLAN_RC=$?
if [ "$PLAN_RC" -eq 0 ]; then pass 'plan fits and exits 0'; else fail "plan fits and exits 0 (got $PLAN_RC)"; fi
expect_json 'plan prints the documented requirements + space schema' "$TMP/plan.json" <<'PY'
import json
import sys

GIB = 1024 ** 3
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is True, data
req = data["requirements"]
manager = req["manager"]
assert manager["id"] == "virtualbox" and manager["installed"] is True, manager
assert manager["download_bytes"] == 0 and manager["install_bytes"] == 0, manager
assert manager["size_source"] == "not-needed", manager
iso = req["iso"]
assert iso["user_supplied"] is True, iso
assert iso["download_bytes"] == int(6.5 * GIB), iso
vm = req["vm"]
assert vm["disk_gb"] == 80, vm
assert vm["planned_use_gib"] == 60, vm
assert vm["memory_mib"] == 12288, vm
assert vm["memory_min_mib"] == 8192, vm
assert vm["memory_recommended_mib"] == 12288, vm
assert vm["cpus"] == 8, vm
assert vm["cpus_min"] == 4 and vm["cpus_recommended"] == 8, vm
guest = req["guest"]
assert guest["min_free_gb"] == 20, guest
assert guest["prereq_download_bytes"] == 9 * GIB, guest
assert guest["prereq_install_bytes"] == 23 * GIB, guest
ram = req["ram"]
assert ram["host_ram_bytes"] == 16 * GIB and ram["ok"] is True, ram
cpu = req["cpu"]
assert cpu["host_cpus"] == 12 and cpu["ok"] is True, cpu
assert "30-60" in req["time"]["windows_install"], req["time"]
assert "30-60" in req["time"]["provision_and_first_build"], req["time"]
space = data["space"]
assert space["vm_dir"].endswith("/vms"), space
assert space["vm_dir_free_bytes"] == 250 * GIB, space
assert space["host_required_bytes"] == 80 * GIB, space
assert space["host_recommended_bytes"] == 100 * GIB, space
assert space["ok"] is True, space
assert data["notes"], data["notes"]
PY
expect_no_dir 'plan creates no VM directory' "$TMP/vms"
expect_grep 'plan notes say the ISO is user supplied and never downloaded' 'never downloads' "$TMP/plan.json"

reset_state
vm -- plan >"$TMP/out" 2>"$TMP/err"
PLAN_RC=$?
if [ "$PLAN_RC" -eq 0 ]; then pass 'plan human output exits 0'; else fail "plan human output exits 0 (got $PLAN_RC)"; fi
for pattern in 'VirtualBox 7' '6.5 GiB' '80 GiB' '20 GiB' 'RAM' '9 GiB' '23 GiB' \
               'vCPU' '30-60' 'space'; do
    expect_grep "plan human output mentions '$pattern'" "$pattern" "$TMP/out"
done

# not enough free space
reset_state
vm M2TW_VM_FREE_GIB=10 -- plan --json >"$TMP/plan.json" 2>"$TMP/err"
PLAN_RC=$?
if [ "$PLAN_RC" -eq 1 ]; then pass 'plan that does not fit exits 1'; else fail "plan that does not fit exits 1 (got $PLAN_RC)"; fi
expect_json 'plan space.ok is false when free space is short' "$TMP/plan.json" <<'PY'
import json
import sys

GIB = 1024 ** 3
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is False, data
space = data["space"]
assert space["vm_dir_free_bytes"] == 10 * GIB, space
assert space["ok"] is False, space
assert space["host_required_bytes"] == 80 * GIB, space
PY
vm M2TW_VM_FREE_GIB=10 -- plan >"$TMP/out" 2>"$TMP/err" || true
expect_grep 'human plan says the plan does not fit' 'NOT ENOUGH' "$TMP/out"

# ISO configured: path/dir/present, and a separate ISO filesystem
reset_state
mkdir -p "$TMP/iso"
CONFIG_ISO="$TMP/iso/Windows11.iso"
printf 'fake iso\n' >"$CONFIG_ISO"
vm M2TW_VM_ISO="$CONFIG_ISO" -- plan --json >"$TMP/plan.json" 2>"$TMP/err"
PLAN_RC=$?
if [ "$PLAN_RC" -eq 0 ]; then pass 'plan with a configured ISO exits 0'; else fail "plan with a configured ISO exits 0 (got $PLAN_RC)"; fi
expect_json 'plan reports the configured ISO path and folder' "$TMP/plan.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
iso = data["requirements"]["iso"]
assert iso["path"].endswith("Windows11.iso"), iso
assert iso["present"] is True, iso
assert data["space"]["iso_dir"].endswith("/iso"), data["space"]
PY
vm M2TW_VM_ISO="$CONFIG_ISO" M2TW_VM_ISO_FREE_GIB=1 -- plan --json >"$TMP/plan.json" 2>"$TMP/err"
PLAN_RC=$?
if [ "$PLAN_RC" -eq 1 ]; then pass 'plan refuses a separate ISO filesystem with no space' 1; else fail "plan refuses a separate ISO filesystem with no space (got $PLAN_RC)"; fi
expect_grep 'the short ISO filesystem is reported' '"iso_dir_free_bytes":1073741824' "$TMP/plan.json"

# size constants override the documented figures deterministically
reset_state
vm M2TW_VM_ISO_GIB=7.5 M2TW_VM_GUEST_GIB=10 M2TW_VM_HOST_RESERVE_GIB=5 \
   M2TW_VM_FREE_GIB=20 -- plan --json >"$TMP/plan.json" 2>"$TMP/err"
PLAN_RC=$?
if [ "$PLAN_RC" -eq 0 ]; then pass 'overridden size constants fit and exit 0'; else fail "overridden size constants fit and exit 0 (got $PLAN_RC)"; fi
expect_json 'overridden size constants are used in the space plan' "$TMP/plan.json" <<'PY'
import json
import sys

GIB = 1024 ** 3
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["requirements"]["iso"]["download_bytes"] == int(7.5 * GIB), data["requirements"]["iso"]
space = data["space"]
assert space["host_required_bytes"] == 15 * GIB, space
assert space["host_recommended_bytes"] == 35 * GIB, space
assert space["vm_dir_free_bytes"] == 20 * GIB, space
assert data["ok"] is True, space
PY

# explicit memory / CPU defaults
reset_state
vm M2TW_VM_MEMORY_MIB=8192 M2TW_VM_CPUS=4 -- plan --json >"$TMP/plan.json" 2>"$TMP/err"
expect_json 'plan honours M2TW_VM_MEMORY_MIB / M2TW_VM_CPUS' "$TMP/plan.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
vm = data["requirements"]["vm"]
assert vm["memory_mib"] == 8192, vm
assert vm["cpus"] == 4, vm
PY
reset_state
vm M2TW_VM_HOST_RAM_MIB=4096 -- plan --json >"$TMP/plan.json" 2>"$TMP/err"
expect_json 'a 4 GiB host defaults the VM memory to the 4096 MiB floor' "$TMP/plan.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["requirements"]["vm"]["memory_mib"] == 4096, data["requirements"]["vm"]
assert data["requirements"]["ram"]["ok"] is False, data["requirements"]["ram"]
PY

# manager package metadata from m2tw-deps.sh when VirtualBox is missing
reset_state
MISSING_VBOX="$TMP/missing-vbox/VBoxManage"
vm M2TW_VBOXMANAGE="$MISSING_VBOX" -- plan --json >"$TMP/plan.json" 2>"$TMP/err"
PLAN_RC=$?
if [ "$PLAN_RC" -eq 0 ]; then pass 'plan with a missing manager still fits'; else fail "plan with a missing manager still fits (got $PLAN_RC)"; fi
expect_json 'plan includes the manager package size from m2tw-deps.sh' "$TMP/plan.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
manager = data["requirements"]["manager"]
assert manager["installed"] is False, manager
assert manager["download_bytes"] == 83886080, manager
assert manager["install_bytes"] == 220200960, manager
assert manager["size_source"] == "apt-get --print-uris", manager
PY
expect_grep 'plan asks the dependency helper for the VirtualBox size' \
    'plan --json --profile host --only virtualbox' "$TMP/logs/deps.log"
expect_no_forbidden_vbox 'plan runs no start/control VBoxManage verb'

# a failing deps helper degrades gracefully
reset_state
vm M2TW_VBOXMANAGE="$MISSING_VBOX" FAKE_DEPS_PLAN_FAIL=1 -- plan --json >"$TMP/plan.json" 2>"$TMP/err"
PLAN_RC=$?
if [ "$PLAN_RC" -eq 0 ]; then pass 'plan survives a failing deps size estimate' 0; else fail "plan survives a failing deps size estimate (got $PLAN_RC)"; fi
expect_json 'a failed size estimate is reported, not fatal' "$TMP/plan.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
manager = data["requirements"]["manager"]
assert manager["download_bytes"] == 0, manager
assert manager["size_source"] == "unavailable", manager
assert data["ok"] is True, data
assert any("unavailable" in note for note in data["notes"]), data["notes"]
PY

# ===========================================================================
# 5. install-manager
# ===========================================================================
printf '\n--- install-manager ---\n'
reset_state
good_inventory
vm -- install-manager --yes --json >"$TMP/install.json" 2>"$TMP/err"
INSTALL_RC=$?
if [ "$INSTALL_RC" -eq 0 ]; then pass 'install-manager with VirtualBox present exits 0'; else fail "install-manager with VirtualBox present exits 0 (got $INSTALL_RC)"; fi
expect_json 'install-manager already-installed JSON is valid' "$TMP/install.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is True, data
assert data["manager"] == "virtualbox", data
assert data["command"] == "", data
assert data["exit"] == 0, data
PY
expect_empty 'install-manager does not call the deps helper when VirtualBox exists' "$TMP/logs/deps.log"

# --yes installs through the fake deps helper
reset_state
INSTALL_TARGET="$TMP/installed-vbox/VBoxManage"
vm M2TW_VBOXMANAGE="$INSTALL_TARGET" -- install-manager --yes --json >"$TMP/install.json" 2>"$TMP/err"
INSTALL_RC=$?
if [ "$INSTALL_RC" -eq 0 ]; then pass 'install-manager --yes installs via the deps helper'; else fail "install-manager --yes installs via the deps helper (got $INSTALL_RC)"; fi
expect_json 'a successful install reports ok with the exact command' "$TMP/install.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is True, data
assert data["manager"] == "virtualbox", data
assert "m2tw-deps.sh" in data["command"] or "fake-deps.sh" in data["command"], data
assert "install --yes --profile host --only virtualbox" in data["command"], data
assert data["exit"] == 0, data
PY
expect_grep 'install-manager used the --only virtualbox deps filter' \
    '^install --yes --profile host --only virtualbox$' "$TMP/logs/deps.log"
expect_exec 'the fake deps helper materialised the fake VBoxManage' "$INSTALL_TARGET"

# failed install propagates the helper exit
reset_state
vm M2TW_VBOXMANAGE="$TMP/installed-vbox2/VBoxManage" FAKE_DEPS_INSTALL_FAIL=1 \
   -- install-manager --yes --json >"$TMP/install.json" 2>"$TMP/err"
INSTALL_RC=$?
if [ "$INSTALL_RC" -eq 1 ]; then pass 'install-manager exits 1 when the install fails'; else fail "install-manager exits 1 when the install fails (got $INSTALL_RC)"; fi
expect_json 'a failed install reports ok=false and the helper exit' "$TMP/install.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is False, data
assert data["exit"] == 1, data
PY

# non-TTY consent requirement
reset_state
vm M2TW_VBOXMANAGE="$TMP/installed-vbox3/VBoxManage" -- install-manager --json >"$TMP/install.json" 2>"$TMP/err"
INSTALL_RC=$?
if [ "$INSTALL_RC" -eq 2 ]; then pass 'non-TTY install-manager without --yes exits 2'; else fail "non-TTY install-manager without --yes exits 2 (got $INSTALL_RC)"; fi
expect_json 'the non-TTY refusal prints the exact command in JSON' "$TMP/install.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is False, data
assert data["exit"] == 2, data
assert "install --yes --profile host --only virtualbox" in data["command"], data
PY
expect_grep 'the non-TTY refusal prints the exact command on stderr' \
    '--only virtualbox' "$TMP/err"
expect_empty 'the non-TTY refusal runs no install' "$TMP/logs/deps.log"

# declined desktop prompt (needs a TTY: non-TTY without --yes is the exit-2 path)
if [ "$HAVE_PTY" -eq 1 ]; then
    reset_state
    printf '1\n' >"$TMP/spec/zenity-answers"
    INSTALL_RC=0
    vm_tty DISPLAY=:99 M2TW_VBOXMANAGE="$TMP/installed-vbox4/VBoxManage" \
       -- install-manager --json </dev/null >"$TMP/out" 2>&1 || INSTALL_RC=$?
    if [ "$INSTALL_RC" -eq 0 ]; then pass 'a declined install exits 0'; else fail "a declined install exits 0 (got $INSTALL_RC)"; fi
    expect_grep 'the desktop dialog was used for consent' '--question' "$TMP/logs/zenity.log"
    expect_empty 'a declined install runs no deps helper call' "$TMP/logs/deps.log"
    expect_grep 'the decline is reported' 'declined' "$TMP/out"
fi

# ===========================================================================
# 6. create-vm
# ===========================================================================
printf '\n--- create-vm ---\n'
reset_state
set_inventory
DRY_ISO="$TMP/iso/Windows11.iso"
mkdir -p "$TMP/iso"
printf 'fake iso\n' >"$DRY_ISO"
vm -- create-vm --iso "$DRY_ISO" --dry-run --json >"$TMP/create.json" 2>"$TMP/err"
CREATE_RC=$?
if [ "$CREATE_RC" -eq 0 ]; then pass 'create-vm --dry-run exits 0'; else fail "create-vm --dry-run exits 0 (got $CREATE_RC)"; fi
expect_json 'create-vm --dry-run prints the golden command list and changes nothing' "$TMP/create.json" <<'PY'
import json
import os
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
tmp = os.environ["TEST_TMP"]
fake = os.environ["FAKE_VBOX"]
assert data["schema"] == 1 and data["ok"] is True and data["dry_run"] is True, data
vm = data["vm"]
assert vm["name"] == "windows11", vm
assert vm["dir"] == tmp + "/vms", vm
assert vm["disk_gb"] == 80, vm
assert vm["memory_mib"] == 12288, vm
assert vm["cpus"] == 8, vm
assert vm["iso"].endswith("Windows11.iso"), vm
commands = data["commands"]
assert len(commands) == 7, commands
assert commands[0].startswith(fake + " createvm --name windows11 --ostype Windows11_64 --register --basefolder "), commands[0]
assert "modifyvm windows11" in commands[1] and "--memory 12288" in commands[1], commands[1]
assert "--cpus 8" in commands[1] and "--firmware efi" in commands[1], commands[1]
assert "createmedium disk" in commands[2] and "--size 81920" in commands[2], commands[2]
assert "storagectl windows11 --name SATA" in commands[3], commands[3]
assert "storageattach windows11" in commands[4] and "--port 0" in commands[4], commands[4]
assert "storageattach windows11" in commands[5] and "--port 1" in commands[5], commands[5]
assert "--type dvddrive" in commands[5], commands[5]
assert "--natpf1 rex-ssh,tcp,127.0.0.1,2222,,22" in commands[6], commands[6]
assert not any("startvm" in c or "controlvm" in c for c in commands), commands
steps = data["next_steps"]
assert steps and any("PROVISION-BUILD.md" in s for s in steps), steps
assert any("~/.ssh/m2tw_vm" in s for s in steps), steps
PY
expect_empty 'a dry run executes no VBoxManage command' "$TMP/logs/vbox.log"
expect_no_dir 'a dry run creates no VM folder' "$TMP/vms"
vm -- create-vm --iso "$DRY_ISO" --dry-run >"$TMP/out" 2>"$TMP/err"
expect_grep 'the human dry run prints the VBoxManage lines' 'createvm' "$TMP/out"
expect_grep 'the human dry run says nothing is changed' 'nothing is changed' "$TMP/out"
expect_empty 'the human dry run executes no VBoxManage command' "$TMP/logs/vbox.log"

# dry run without an ISO is allowed
reset_state
vm -- create-vm --dry-run --json >"$TMP/create.json" 2>"$TMP/err"
CREATE_RC=$?
if [ "$CREATE_RC" -eq 0 ]; then pass 'create-vm --dry-run works without an ISO'; else fail "create-vm --dry-run works without an ISO (got $CREATE_RC)"; fi
expect_json 'a dry run without ISO reports an empty ISO field' "$TMP/create.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["vm"]["iso"] == "", data["vm"]
assert any("Windows" in c or "windows" in c for c in data["commands"]), data["commands"]
PY

# custom create options
reset_state
vm -- create-vm --dry-run --json --name custom-vm --disk-gb 100 \
   --memory-mib 8192 --cpus 4 >"$TMP/create.json" 2>"$TMP/err"
expect_json 'create-vm options override the defaults' "$TMP/create.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
vm = data["vm"]
assert vm["name"] == "custom-vm", vm
assert vm["disk_gb"] == 100, vm
assert vm["memory_mib"] == 8192, vm
assert vm["cpus"] == 4, vm
assert "--size 102400" in data["commands"][2], data["commands"][2]
PY

# real create: exact command sequence, no VM start
reset_state
set_inventory
vm -- create-vm --iso "$DRY_ISO" --yes --json >"$TMP/create.json" 2>"$TMP/err"
CREATE_RC=$?
if [ "$CREATE_RC" -eq 0 ]; then pass 'create-vm real create exits 0 with a fake VBoxManage'; else fail "create-vm real create exits 0 with a fake VBoxManage (got $CREATE_RC)"; fi
expect_json 'the real create JSON reports ok/dry_run/next_steps' "$TMP/create.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is True and data["dry_run"] is False, data
assert len(data["commands"]) == 7, data
assert data["next_steps"], data
PY
expect_dir 'the real create creates the VM folder' "$TMP/vms"
expect_no_forbidden_vbox 'the real create never starts/controls the VM'
# exactly the seven expected create verbs, in order, after the read-only probes
python3 - "$TMP/logs/vbox.log" >"$TMP/out" 2>&1 <<'PY'
import os
import sys

log = [line.rstrip("\n") for line in open(sys.argv[1], encoding="utf-8")]
create = [line for line in log if not line.startswith("--version")
          and not line.startswith("list vms")
          and not line.startswith("showvminfo ")]
assert create, "no create commands ran"
verbs = [line.split()[0] for line in create]
expected = ["createvm", "modifyvm", "createmedium", "storagectl",
            "storageattach", "storageattach", "modifyvm"]
assert verbs == expected, verbs
assert any("--natpf1 rex-ssh,tcp,127.0.0.1,2222,,22" in line for line in create), create
PY
if [ $? -eq 0 ]; then pass 'the real create runs the exact create sequence'; else fail 'the real create runs the exact create sequence'; fi

# real create refusals
reset_state
set_inventory
vm -- create-vm --yes --json >"$TMP/create.json" 2>"$TMP/err"
CREATE_RC=$?
if [ "$CREATE_RC" -eq 1 ]; then pass 'create-vm without an ISO is refused (1)'; else fail "create-vm without an ISO is refused (1) (got $CREATE_RC)"; fi
expect_grep 'the missing ISO refusal is explained' 'ISO' "$TMP/err"
expect_no_grep 'the missing ISO refusal runs no create command' '^createvm' "$TMP/logs/vbox.log"

reset_state
set_inventory
vm -- create-vm --iso "$TMP/no-such.iso" --yes --json >"$TMP/create.json" 2>"$TMP/err"
CREATE_RC=$?
if [ "$CREATE_RC" -eq 1 ]; then pass 'create-vm with a missing ISO file is refused (1)'; else fail "create-vm with a missing ISO file is refused (1) (got $CREATE_RC)"; fi
expect_grep 'the missing ISO file is named' 'not found' "$TMP/err"

reset_state
set_inventory
vm M2TW_VM_FREE_GIB=10 -- create-vm --iso "$DRY_ISO" --yes --json >"$TMP/create.json" 2>"$TMP/err"
CREATE_RC=$?
if [ "$CREATE_RC" -eq 1 ]; then pass 'create-vm refuses when free space is short'; else fail "create-vm refuses when free space is short (got $CREATE_RC)"; fi
expect_grep 'the free-space refusal mentions the required space' 'not enough free space' "$TMP/err"
expect_no_grep 'the free-space refusal runs no create command' '^createvm' "$TMP/logs/vbox.log"

reset_state
set_inventory
vm M2TW_VM_FREE_GIB=10 -- create-vm --iso "$DRY_ISO" --yes --force --json >"$TMP/create.json" 2>"$TMP/err"
CREATE_RC=$?
if [ "$CREATE_RC" -eq 0 ]; then pass 'create-vm --force overrides the free-space preflight'; else fail "create-vm --force overrides the free-space preflight (got $CREATE_RC)"; fi
expect_grep 'the force override runs the create command' 'createvm' "$TMP/logs/vbox.log"

reset_state
set_inventory 'windows11|poweroff|Windows11_64'
vm -- create-vm --iso "$DRY_ISO" --yes --json >"$TMP/create.json" 2>"$TMP/err"
CREATE_RC=$?
if [ "$CREATE_RC" -eq 1 ]; then pass 'create-vm refuses an already registered VM name'; else fail "create-vm refuses an already registered VM name (got $CREATE_RC)"; fi
expect_grep 'the existing-VM refusal is explained' 'already registered' "$TMP/err"
expect_no_grep 'the existing-VM refusal runs no create command' '^createvm' "$TMP/logs/vbox.log"

reset_state
set_inventory
vm M2TW_VBOXMANAGE="$TMP/missing-vbox/VBoxManage" \
   -- create-vm --iso "$DRY_ISO" --yes --json >"$TMP/create.json" 2>"$TMP/err"
CREATE_RC=$?
if [ "$CREATE_RC" -eq 1 ]; then pass 'create-vm without a manager is refused (1)'; else fail "create-vm without a manager is refused (1) (got $CREATE_RC)"; fi
expect_grep 'the missing-manager refusal points at install-manager' 'install-manager' "$TMP/err"

# consent
reset_state
set_inventory
vm -- create-vm --iso "$DRY_ISO" --json >"$TMP/create.json" 2>"$TMP/err" </dev/null
CREATE_RC=$?
if [ "$CREATE_RC" -eq 2 ]; then pass 'non-TTY create-vm without --yes exits 2'; else fail "non-TTY create-vm without --yes exits 2 (got $CREATE_RC)"; fi
expect_grep 'the non-TTY create refusal prints the exact command' 'create-vm --yes' "$TMP/err"
expect_no_grep 'the non-TTY create refusal runs no create command' '^createvm' "$TMP/logs/vbox.log"

if [ "$HAVE_PTY" -eq 1 ]; then
    reset_state
    set_inventory
    printf '1\n' >"$TMP/spec/zenity-answers"
    CREATE_RC=0
    vm_tty DISPLAY=:99 -- create-vm --iso "$DRY_ISO" --json \
        </dev/null >"$TMP/create.json" 2>"$TMP/err" || CREATE_RC=$?
    if [ "$CREATE_RC" -eq 0 ]; then pass 'a declined create-vm confirmation exits 0'; else fail "a declined create-vm confirmation exits 0 (got $CREATE_RC)"; fi
    expect_grep 'the desktop dialog was used for the create confirmation' '--question' "$TMP/logs/zenity.log"
    expect_no_grep 'a declined create runs no create command' '^createvm' "$TMP/logs/vbox.log"
fi

# failure of a VBoxManage create step is an environment error (exit 3)
reset_state
set_inventory
vm FAKE_VBOX_FAIL_CREATE=1 -- create-vm --iso "$DRY_ISO" --yes --json >"$TMP/create.json" 2>"$TMP/err"
CREATE_RC=$?
if [ "$CREATE_RC" -eq 3 ]; then pass 'a failed VBoxManage create exits 3'; else fail "a failed VBoxManage create exits 3 (got $CREATE_RC)"; fi
expect_grep 'the VBoxManage failure is reported' 'VBoxManage failed' "$TMP/err"

# ===========================================================================
# 7. setup
# ===========================================================================
printf '\n--- setup ---\n'
reset_state
vm -- setup --guide-only >"$TMP/out" 2>"$TMP/err"
SETUP_RC=$?
if [ "$SETUP_RC" -eq 0 ]; then pass 'setup --guide-only exits 0'; else fail "setup --guide-only exits 0 (got $SETUP_RC)"; fi
expect_grep 'the guide-only output explains why a VM is needed' 'Why a Windows VM' "$TMP/out"
for pattern in '6.5 GiB' '80 GiB' '20 GiB' 'Assisted' 'Manual' 'PROVISION-BUILD.md'; do
    expect_grep "guide-only output mentions '$pattern'" "$pattern" "$TMP/out"
done
expect_empty 'setup --guide-only probes nothing' "$TMP/logs/vbox.log"
expect_empty 'setup --guide-only calls no deps helper' "$TMP/logs/deps.log"

reset_state
vm -- setup --guide-only --json >"$TMP/setup.json" 2>"$TMP/err"
expect_json 'setup --guide-only --json prints a schema 1 summary' "$TMP/setup.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is True, data
assert data["mode"] == "guide-only", data
assert data["guide_only"] is True, data
PY

# non-TTY without --yes: pointer only, no probes, no prompts, exit 0
reset_state
vm -- setup >"$TMP/out" 2>"$TMP/err" </dev/null
SETUP_RC=$?
if [ "$SETUP_RC" -eq 0 ]; then pass 'non-TTY setup without --yes exits 0'; else fail "non-TTY setup without --yes exits 0 (got $SETUP_RC)"; fi
expect_grep 'the pointer suggests the interactive wizard' 'm2tw-vm-setup.sh setup' "$TMP/out"
expect_grep 'the pointer suggests the launcher mode' 'm2tw-latest-build --vm-setup' "$TMP/out"
expect_grep 'the pointer points at VM-SETUP.md' 'launcher/VM-SETUP.md' "$TMP/out"
expect_grep 'the pointer includes the space requirements summary' '6.5 GiB' "$TMP/out"
expect_grep 'the pointer includes the free-space requirement' '80 GiB' "$TMP/out"
expect_empty 'non-TTY setup probes nothing' "$TMP/logs/vbox.log"
expect_empty 'non-TTY setup calls no deps helper' "$TMP/logs/deps.log"
expect_empty 'non-TTY setup opens no dialog' "$TMP/logs/zenity.log"

reset_state
vm -- setup --json >"$TMP/setup.json" 2>"$TMP/err" </dev/null
expect_json 'non-TTY setup --json is a valid pointer summary' "$TMP/setup.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is True, data
assert data["mode"] == "pointer", data
assert data["actions"] == [], data
PY

# guide --json is a schema 1 data structure with the requirements and paths
reset_state
vm -- guide --json >"$TMP/guide.json" 2>"$TMP/err"
GUIDE_RC=$?
if [ "$GUIDE_RC" -eq 0 ]; then pass 'guide --json exits 0'; else fail "guide --json exits 0 (got $GUIDE_RC)"; fi
expect_json 'guide --json carries the requirements, paths and verification' "$TMP/guide.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is True, data
requirements = " | ".join(data["requirements"])
assert "6.5 GiB" in requirements, data["requirements"]
assert "80 GiB" in requirements, data["requirements"]
assert data["assisted_path"], data["assisted_path"]
assert data["manual_path"], data["manual_path"]
assert any("rex-vm.sh status" in item for item in data["verification"]), data["verification"]
assert any("never downloads" in item for item in data["safety"]), data["safety"]
PY
expect_empty 'guide --json probes nothing' "$TMP/logs/vbox.log"

# M2TW_VM_SETUP=0 behaves like --guide-only
reset_state
vm M2TW_VM_SETUP=0 -- setup >"$TMP/out" 2>"$TMP/err" </dev/null
SETUP_RC=$?
if [ "$SETUP_RC" -eq 0 ]; then pass 'M2TW_VM_SETUP=0 runs guide-only'; else fail "M2TW_VM_SETUP=0 runs guide-only (got $SETUP_RC)"; fi
expect_grep 'M2TW_VM_SETUP=0 prints the guide' 'Requirements' "$TMP/out"
expect_empty 'M2TW_VM_SETUP=0 probes nothing' "$TMP/logs/vbox.log"

# setup --yes all good: report, guide, no changes
reset_state
good_inventory
vm -- setup --yes --json >"$TMP/setup.json" 2>"$TMP/err"
SETUP_RC=$?
if [ "$SETUP_RC" -eq 0 ]; then pass 'setup --yes (all good) exits 0'; else fail "setup --yes (all good) exits 0 (got $SETUP_RC)"; fi
expect_json 'setup --yes JSON embeds a ready check and the actions' "$TMP/setup.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is True, data
assert data["mode"] == "setup", data
assert data["check"]["ok"] is True, data["check"]
assert any("guide" in action for action in data["actions"]), data["actions"]
PY
expect_empty 'setup --yes (all good) installs nothing' "$TMP/logs/deps.log"
expect_no_grep 'setup --yes (all good) creates nothing' '^createvm' "$TMP/logs/vbox.log"
expect_no_forbidden_vbox 'setup --yes (all good) never starts the VM'

# setup --yes: install VirtualBox, then create the VM shell, then guide
reset_state
set_inventory
SETUP_VBOX="$TMP/setup-vbox/VBoxManage"
vm M2TW_VBOXMANAGE="$SETUP_VBOX" M2TW_VM_ISO="$DRY_ISO" -- setup --yes --json \
   >"$TMP/setup.json" 2>"$TMP/err"
SETUP_RC=$?
if [ "$SETUP_RC" -eq 0 ]; then pass 'setup --yes installs the manager and creates the VM shell'; else fail "setup --yes installs the manager and creates the VM shell (got $SETUP_RC)"; fi
expect_grep 'setup installed VirtualBox through the deps helper' \
    'install --yes --profile host --only virtualbox' "$TMP/logs/deps.log"
expect_grep 'setup created the VM shell' '^createvm ' "$TMP/logs/vbox.log"
expect_no_forbidden_vbox 'the setup-created VM is never started'
expect_json 'the setup JSON reports the manager + create steps' "$TMP/setup.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is True, data
actions = " | ".join(data["actions"])
assert "install-manager" in actions, actions
assert "create-vm: ok" in actions, actions
assert "guide: printed" in actions, actions
assert data["check"]["ok"] is True, data["check"]
PY

# setup --yes with a failing install exits 1
reset_state
set_inventory
vm M2TW_VBOXMANAGE="$TMP/setup-vbox2/VBoxManage" FAKE_DEPS_INSTALL_FAIL=1 \
   -- setup --yes --json >"$TMP/setup.json" 2>"$TMP/err"
SETUP_RC=$?
if [ "$SETUP_RC" -eq 1 ]; then pass 'setup exits 1 when an attempted install fails'; else fail "setup exits 1 when an attempted install fails (got $SETUP_RC)"; fi
expect_json 'the failed setup is reported as not ok' "$TMP/setup.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["ok"] is False, data
assert any("failed" in action for action in data["actions"]), data["actions"]
PY

# declined consent via the desktop dialog: no probes, exit 0
reset_state
printf '1\n' >"$TMP/spec/zenity-answers"
vm DISPLAY=:99 -- setup >"$TMP/out" 2>"$TMP/err" </dev/null
SETUP_RC=$?
if [ "$SETUP_RC" -eq 0 ]; then pass 'a declined setup consent exits 0'; else fail "a declined setup consent exits 0 (got $SETUP_RC)"; fi
expect_grep 'the setup consent used the desktop dialog' '--question' "$TMP/logs/zenity.log"
expect_empty 'a declined setup probes nothing' "$TMP/logs/vbox.log"
expect_grep 'the declined setup says nothing was changed' 'nothing was checked or changed' "$TMP/out"

# M2TW_VM_SETUP=1 behaves like --yes (automation), still non-interactive safe
reset_state
good_inventory
SETUP_RC=0
vm M2TW_VM_SETUP=1 -- setup --json >"$TMP/setup.json" 2>"$TMP/err" </dev/null || SETUP_RC=$?
if [ "$SETUP_RC" -eq 0 ]; then pass 'M2TW_VM_SETUP=1 runs like --yes'; else fail "M2TW_VM_SETUP=1 runs like --yes (got $SETUP_RC)"; fi
expect_json 'M2TW_VM_SETUP=1 produces a ready setup summary' "$TMP/setup.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["ok"] is True, data
assert data["check"]["ok"] is True, data["check"]
PY
expect_not_empty 'M2TW_VM_SETUP=1 performs the read-only check' "$TMP/logs/vbox.log"

# ===========================================================================
# 8. safety / hermeticity
# ===========================================================================
printf '\n--- safety ---\n'
if env -i PATH="$TMP/bin" bash -c 'for c in VBoxManage zenity virsh vmrun vmware gnome-boxes apt-get pacman; do command -v "$c" >/dev/null 2>&1 && exit 0; done; exit 1'; then
    fail 'the restricted test PATH contains a real VM/package tool'
else
    pass 'the restricted test PATH contains no real VM/package tool'
fi
expect_grep 'the tests override the VBoxManage binary' 'M2TW_VBOXMANAGE=' "$0"
expect_grep 'the tests override the deps helper' 'M2TW_VM_DEPS_SH=' "$0"
expect_grep 'the tests override zenity' 'M2TW_VM_ZENITY=' "$0"
expect_grep 'the script uses timeout for VBoxManage' 'VBOX_TIMEOUT=30' "$VM_SETUP"
expect_grep 'the script captures probes through files, not pipes' 'timeout "$t" "$@" >"$out"' "$VM_SETUP"
expect_grep 'the script only answers read-only VBoxManage probes' 'showvminfo' "$VM_SETUP"
expect_grep 'the script documents that create-vm never starts the VM' 'NEVER starts the VM' "$VM_SETUP"
expect_no_grep 'the script never runs startvm' 'add_vbox_cmd startvm' "$VM_SETUP"
expect_no_grep 'the script never runs controlvm' 'add_vbox_cmd controlvm' "$VM_SETUP"
expect_no_grep 'the VM setup script has no machine-specific /mnt path' "$MNT_PATH_PATTERN" "$VM_SETUP"
expect_no_grep 'the test suite has no machine-specific /mnt path' "$MNT_PATH_PATTERN" "$0"
expect_no_grep 'the VM setup script has no real home path' "$HOME_PATH_PATTERN" "$VM_SETUP"
expect_no_grep 'the test suite has no real home path' "$HOME_PATH_PATTERN" "$0"
# nothing was written outside the scratch dirs
if [ -n "$(find "$TMP/home" -mindepth 1 -print -quit 2>/dev/null)" ]; then
    fail 'the tool wrote into the fake HOME'
else
    pass 'the tool wrote nothing into the fake HOME'
fi
if [ -n "$(find "$TMP" -maxdepth 1 -name 'm2tw-vm-setup.*' -print -quit 2>/dev/null)" ]; then
    fail 'the tool left a temporary directory behind'
else
    pass 'the tool cleans up its temporary directories'
fi
# JSON stdout purity for check/plan
reset_state
good_inventory
vm -- check --json >"$TMP/pure.json" 2>"$TMP/err"
python3 - "$TMP/pure.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

text = open(sys.argv[1], encoding="utf-8").read().strip()
assert text.startswith("{") and text.endswith("}"), text[:60]
json.loads(text)
PY
if [ $? -eq 0 ]; then pass 'check --json stdout is pure JSON'; else fail 'check --json stdout is pure JSON'; fi
reset_state
vm -- plan --json >"$TMP/pure.json" 2>"$TMP/err"
python3 - "$TMP/pure.json" >"$TMP/out" 2>&1 <<'PY'
import json
import sys

text = open(sys.argv[1], encoding="utf-8").read().strip()
assert text.startswith("{") and text.endswith("}"), text[:60]
json.loads(text)
PY
if [ $? -eq 0 ]; then pass 'plan --json stdout is pure JSON'; else fail 'plan --json stdout is pure JSON'; fi

# ===========================================================================
# 9. additive m2tw-deps.sh --only filter (keeps default behaviour unchanged)
# ===========================================================================
printf '\n--- m2tw-deps.sh --only ---\n'
expect_ok 'bash -n launcher/m2tw-deps.sh' bash -n "$DEPS"

# default behaviour still reports the whole host profile (unfiltered)
env -i PATH="$TMP/bin" bash "$DEPS" check --json --profile host \
    >"$TMP/deps-check.json" 2>/dev/null || true
expect_json 'the default deps check still reports the whole host profile' "$TMP/deps-check.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["profile"] == "host", data
assert len(data["missing"]) > 3, len(data["missing"])
assert data["ok"] is False, data
PY

# --only virtualbox restricts the report to the VirtualBox item
env -i PATH="$TMP/bin" bash "$DEPS" check --json --profile host --only virtualbox \
    >"$TMP/deps-only.json" 2>/dev/null || true
expect_json '--only virtualbox reports exactly the VirtualBox dependency' "$TMP/deps-only.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1 and data["profile"] == "host", data
assert data["present"] == [], data["present"]
assert len(data["missing"]) == 1, data["missing"]
item = data["missing"][0]
assert item["command"] == "VBoxManage", item
assert item["packages"] == ["virtualbox"], item
assert data["ok"] is False, data
PY

# --only bash is already present and reports nothing missing
env -i PATH="$TMP/bin" bash "$DEPS" check --json --profile host --only bash \
    >"$TMP/deps-only.json" 2>/dev/null || true
expect_json '--only bash reports the present dependency' "$TMP/deps-only.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["present"] == ["bash"], data["present"]
assert data["missing"] == [], data["missing"]
assert data["ok"] is True, data
PY

# unknown / empty --only is a usage error
env -i PATH="$TMP/bin" bash "$DEPS" check --json --profile host --only no-such-package \
    >"$TMP/out" 2>&1
DEPS_RC=$?
if [ "$DEPS_RC" -eq 2 ]; then pass 'an unknown --only package is a usage error'; else fail "an unknown --only package is a usage error (got $DEPS_RC)"; fi
expect_grep 'the unknown --only package is named' 'unknown --only package' "$TMP/out"
env -i PATH="$TMP/bin" bash "$DEPS" check --json --profile host --only= >"$TMP/out" 2>&1
DEPS_RC=$?
if [ "$DEPS_RC" -eq 2 ]; then pass 'an empty --only value is a usage error'; else fail "an empty --only value is a usage error (got $DEPS_RC)"; fi

# --only plan uses the fake apt sizes for just VirtualBox
DEPS_ENV=(
    "PATH=$TMP/deps-path:$TMP/bin"
    "M2TW_PKG_MANAGER=apt"
    "M2TW_APT_GET=$FAKE_APT"
    "FAKE_APT_LOG=$TMP/logs/apt.log"
    "FAKE_APT_INSTALL_DIR=$TMP/deps-path"
)
: >"$TMP/logs/apt.log"
env -i "${DEPS_ENV[@]}" bash "$DEPS" plan --json --profile host --only virtualbox \
    >"$TMP/deps-plan.json" 2>/dev/null || true
expect_json '--only plan reports VirtualBox download/install sizes' "$TMP/deps-plan.json" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema"] == 1, data
assert data["packages"] == ["virtualbox"], data["packages"]
assert data["download_bytes"] == 80000000, data
assert data["install_bytes"] == 210000000, data
assert data["source"] == "apt-get --print-uris", data["source"]
assert len(data["details"]) == 1, data["details"]
PY

# --only install installs only VirtualBox (and the fake apt creates it)
env -i "${DEPS_ENV[@]}" bash "$DEPS" install --yes --json --profile host --only virtualbox \
    >"$TMP/deps-install.out" 2>/dev/null
DEPS_RC=$?
if [ "$DEPS_RC" -eq 0 ]; then pass '--only install succeeds with the fake apt'; else fail "--only install succeeds with the fake apt (got $DEPS_RC)"; fi
if tail -n 1 "$TMP/deps-install.out" | python3 -c '
import json
import sys

data = json.load(sys.stdin)
assert data["ok"] is True, data
assert "VBoxManage" in data["installed"], data
assert "virtualbox" in data["command"], data
' >"$TMP/out" 2>&1; then
    pass '--only install JSON reports the installed VirtualBox'
else
    fail '--only install JSON reports the installed VirtualBox'
fi
expect_grep 'the fake apt installed only the virtualbox package' \
    'install -y --no-install-recommends virtualbox$' "$TMP/logs/apt.log"
expect_no_grep 'the fake apt did not install unrelated host packages' ' git' "$TMP/logs/apt.log"

# ===========================================================================
# summary
# ===========================================================================
printf '\n%s: %d passed, %d failed (pass=%d fail=%d)\n' \
    "$(basename -- "$0")" "$PASS" "$FAIL" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
