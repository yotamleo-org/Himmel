#!/usr/bin/env bash
# vm-mode.sh — the one resolver for "VM proof first".
#
# Several holds and rules say a step needs VM proof before it reaches the

vm_mode_home_ok() {
    case "${HOME:-}" in /*) ;; *) return 1 ;; esac
    [ -d "$HOME" ] || return 1
    ( LC_ALL=C; case "$HOME" in *[[:cntrl:]]*|*$'\xc2'[$'\x80'-$'\x9f']*) exit 1 ;; esac ) || return 1
}

# shellcheck source=vm-ssh-opts.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/vm-ssh-opts.sh"

vm_mode_load() {
    local cfg="${HIMMEL_VM_MODE_CONFIG:-${HOME:-}/.himmel/config.json}" line guest_user
    VM_MODE=local VM_MODE_HOST=localhost VM_MODE_PORT=2222
    if guest_user="$(vm_ssh_guest_user "$(vm_ssh_vm_for_port "$VM_MODE_PORT")")" && [ -n "$guest_user" ]; then
        VM_MODE_HOST="$guest_user@localhost"
    fi
    VM_MODE_IDENT="${HOME:-}/.ssh/id_ed25519" VM_MODE_NOTE="" VM_MODE_ERROR=""
    if ! vm_mode_home_ok; then
        VM_MODE=none VM_MODE_IDENT="" VM_MODE_ERROR=1
        VM_MODE_NOTE="HOME is not an absolute, existing directory free of control characters"
        return 0
    fi
    [ -e "$cfg" ] || [ -L "$cfg" ] || return 0
    if [ ! -f "$cfg" ]; then
        VM_MODE=none VM_MODE_NOTE="$cfg exists but is not a readable file" VM_MODE_ERROR=1
        return 0
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        VM_MODE=none VM_MODE_NOTE="python3 not found, cannot read $cfg" VM_MODE_ERROR=1
        return 0
    fi
    local out
    out="$(python3 -c '
import json, os, re, sys
FORBID = re.compile(r"[\x00-\x20\x7f-\xa0\u1680\u2000-\u200f\u2028-\u202f\u205f-\u2064\u3000\ufeff]")
FORBID_IDENT = re.compile(r"[\x00-\x20\x7f-\xa0\u1680\u2000-\u200f\u2028-\u202f\u205f-\u2064\u3000\ufeff*?\[\x22\x27]")
try:
    j = json.load(open(sys.argv[1]))
except Exception as e:
    print("mode=none"); print("note=cannot parse " + sys.argv[1]); sys.exit(0)
v = j.get("vm", {}) if isinstance(j, dict) else None
if not isinstance(v, dict):
    print("mode=none"); print("note=" + ("vm" if isinstance(j, dict) else "the config") + " is not a JSON object"); sys.exit(0)
m = v.get("mode", "local")
if m not in ("local", "remote", "none"):
    print("mode=none"); print("note=vm.mode=%r is not local|remote|none" % (m,)); sys.exit(0)
print("mode=" + m)
if m == "remote":
    r = v.get("remote") if isinstance(v.get("remote"), dict) else {}
    ssh = r.get("ssh")
    if not isinstance(ssh, str) or not ssh:
        print("mode=none"); print("note=vm.mode=remote but vm.remote.ssh is not set"); sys.exit(0)
    port = r.get("port", 22)
    ident = r.get("identity")
    if ident is None:
        ident = "~/.ssh/id_ed25519"
    if isinstance(ident, str):
        ident = os.path.expanduser(ident)
    bad = (ssh.startswith("-") or FORBID.search(ssh)
           or isinstance(port, bool) or not str(port).isdigit() or not 0 < int(port) < 65536
           or not isinstance(ident, str) or not ident or ident.startswith("-")
           or FORBID_IDENT.search(ident))
    if bad:
        print("mode=none"); print("note=vm.remote has an invalid ssh, port or identity"); sys.exit(0)
    print("host=" + ssh)
    print("port=%d" % int(port))
    print("ident=" + ident)
' "$cfg" 2>/dev/null)" || { VM_MODE=none VM_MODE_NOTE="cannot read $cfg" VM_MODE_ERROR=1; return 0; }
    while IFS= read -r line; do
        case "$line" in
            mode=*)  VM_MODE="${line#mode=}" ;;
            host=*)  VM_MODE_HOST="${line#host=}" ;;
            port=*)  VM_MODE_PORT="${line#port=}" ;;
            ident=*) VM_MODE_IDENT="${line#ident=}" ;;
            note=*)  VM_MODE_NOTE="${line#note=}" ;;
        esac
    done <<EOF
$out
EOF
    [ -n "$VM_MODE_NOTE" ] && VM_MODE=none VM_MODE_ERROR=1
    return 0
}

vm_mode() { vm_mode_load; printf '%s\n' "$VM_MODE"; }

vm_proof_route() {
    vm_mode_load
    case "$VM_MODE" in
        local)  printf 'local-vm %s:%s\n' "${VM_MODE_HOST#*@}" "$VM_MODE_PORT" ;;
        remote) printf 'remote-vm %s:%s\n' "$VM_MODE_HOST" "$VM_MODE_PORT" ;;
        *)
            if [ -n "$VM_MODE_ERROR" ]; then
                printf 'fix-config: %s -- fix ~/.himmel/config.json (docs/setup/vm-mode.md)\n' "$VM_MODE_NOTE"
                return 2
            fi
            printf 'operator-ack+rollback-point\n'; return 1 ;;
    esac
}

vm_mode_e2e_guard() {
    vm_mode_load
    [ "$VM_MODE" != none ] && return 0
    if [ -n "$VM_MODE_ERROR" ]; then
        echo "CONFIG ERROR: vm.mode cannot be resolved ($VM_MODE_NOTE) -- $1 did not run; fix ~/.himmel/config.json (docs/setup/vm-mode.md)" >&2
        return 2
    fi
    echo "SKIP: vm.mode=none -- no VM to run $1 on; set vm.mode in ~/.himmel/config.json (docs/setup/vm-mode.md)" >&2
    return 1
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        mode)  vm_mode; [ -z "$VM_MODE_ERROR" ] || { echo "vm.mode config error ($VM_MODE_NOTE)" >&2; exit 2; } ;;
        route) vm_proof_route ;;
        target)
            vm_mode_load
            [ -n "$VM_MODE_ERROR" ] && { echo "vm.mode config error ($VM_MODE_NOTE)" >&2; exit 2; }
            [ "$VM_MODE" = none ] && { echo "vm.mode=none" >&2; exit 1; }
            printf '%s\t%s\t%s\n' "$VM_MODE_HOST" "$VM_MODE_PORT" "$VM_MODE_IDENT" ;;
        *) echo "usage: vm-mode.sh mode|route|target" >&2; exit 2 ;;
    esac
fi
