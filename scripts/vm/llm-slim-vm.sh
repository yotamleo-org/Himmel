#!/usr/bin/env bash
# llm-slim-vm.sh — run the slim OpenRouter dataset from a test VM through the host proxy, then scan the VM's disk for the key and run token.
# standalone-cli: operator — pre-release or on demand; --help prints the usage
# billed-opt-in: --billed|HIMMEL_BILLED_OK
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
RUNNER="$REPO_ROOT/scripts/verify/openrouter-slim-runner.sh"
SECRETS_BIN="${HIMMEL_SLIM_SECRETS_BIN:-$REPO_ROOT/scripts/lib/himmel-secrets}"
VERIFY_DIR="${HIMMEL_VERIFY_DIR:-$HOME/.himmel/verify}"
LEASE="${HIMMEL_LLM_SLIM_LEASE:-$HERE/vm-lease.sh}"
. "$REPO_ROOT/scripts/lib/vm-mode.sh"
vm_pool_load
if [ -n "$VM_POOL_ERROR" ]; then echo "llm-slim-vm: vm.pool config error: $VM_POOL_NOTE (see docs/setup/vms.md)" >&2; exit 2; fi
SNAPSHOT="$VM_POOL_SNAPSHOT"

say() { printf 'llm-slim-vm: %s\n' "$*" >&2; }
die() { say "$2"; exit "$1"; }
FAIL_RC=4
# shellcheck disable=SC2329
fail() { die "$FAIL_RC" "$1"; }

usage() {
    cat <<'USAGE'
llm-slim-vm.sh [--family claude|openai|gemini|all] [--limit N] --billed

Restores a free himmel-ar clone to HIMMEL_VM_AR_SNAPSHOT (suite-ready-v4), starts the host proxy,
runs the slim runner inside the guest with a one-run token over ssh -R, powers the guest off,
snapshots it and scans every file of the VM for the key and the token, then reverts and releases it.
The OpenRouter key never enters the guest. Needs --billed or HIMMEL_BILLED_OK=1.
Artifact: ~/.himmel/verify/<head-sha>/llm-slim-vm.json.
Exit: 0 pass, 1 case failed or residue, 2 usage or no key, 3 no free VM, 4 setup failed or the
scan could not see the guest's writes, 5 budget or credit refusal.
USAGE
}

FAMILY=all
LIMIT=""
LIMIT_SET=0
BILLED=0
while [ $# -gt 0 ]; do
    case "$1" in
        --family) [ $# -ge 2 ] || die 2 "--family needs a value"; FAMILY="$2"; shift 2 ;;
        --limit) [ $# -ge 2 ] || die 2 "--limit needs a number"; LIMIT="$2"; LIMIT_SET=1; shift 2 ;;
        --billed) BILLED=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die 2 "unknown argument: $1" ;;
    esac
done
case "$FAMILY" in claude|openai|gemini|all) ;; *) die 2 "--family must be claude, openai, gemini or all" ;; esac
[ "$LIMIT_SET" -eq 0 ] || case "$LIMIT" in ''|*[!0-9]*|0*) die 2 "--limit must be a positive integer" ;; esac
[ "$BILLED" -eq 1 ] || [ "${HIMMEL_BILLED_OK:-}" = 1 ] || die 2 "this run bills OpenRouter: pass --billed or set HIMMEL_BILLED_OK=1"
case "$SNAPSHOT" in *auth*) die 4 "refusing snapshot '$SNAPSHOT': an -auth- image is never a clean room" ;; esac

# shellcheck source=port-alloc.sh
. "$HERE/port-alloc.sh"
# shellcheck source=lib/vm-clone.sh
. "$HERE/lib/vm-clone.sh"
# shellcheck source=../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh"
HIMMEL_VM_AR_LIVE=1 vm_env_init
# shellcheck source=vm-lock.sh
. "$HERE/vm-lock.sh"
GUEST_USER="${HIMMEL_VM_AR_GUEST_USER:-$(jq -r '.ubuntu_new.user // "himmel"' "$REPO_ROOT/scripts/lib/vms.json")}"

WORK="" PROXY_PID="" TOUCHED=0 LEASED=0 TAKEN="" LOCKED=0 CLONE_NAME=""

stop_proxy() {
    [ -n "$PROXY_PID" ] || return 0
    kill "$PROXY_PID" 2>/dev/null
    wait "$PROXY_PID" 2>/dev/null
    PROXY_PID=""
}

power_off() {
    local graceful="$1"
    vbox_py 'vbox.power_off(sys.argv[1], graceful=sys.argv[2] == "1")' "$CLONE_NAME" "$graceful"
}

# shellcheck disable=SC2329
cleanup() {
    local rc=$? bad=0
    stop_proxy
    if [ "$TOUCHED" -eq 1 ]; then
        power_off 0 >&2 || bad=1
        (vm_restore "$SNAPSHOT") || bad=1
        if [ -n "$TAKEN" ]; then
            "$VBOXMANAGE" snapshot "$CLONE_NAME" delete "$TAKEN" >/dev/null || { say "could not delete snapshot $TAKEN on $CLONE_NAME"; bad=1; }
        fi
    fi
    [ "$LEASED" -eq 0 ] || bash "$LEASE" drop "$CLONE_NAME" || bad=1
    [ "$LOCKED" -eq 0 ] || vm_lock_release "$CLONE_NAME"
    vm_slot_release
    [ -z "$WORK" ] || rm -rf "$WORK"
    if [ "$bad" -ne 0 ]; then
        say "cleanup of $CLONE_NAME did not complete"
        [ "$rc" -ne 0 ] || rc=4
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' TERM HUP
trap 'exit 130' INT

FAIL_RC=3
HIMMEL_VM_AR_SLOT_WAIT=0 vm_slot_acquire
vm_lock_acquire_waiting "$CLONE_NAME" || die 3 "$CLONE_NAME is locked by another job"
LOCKED=1
running="$("$VBOXMANAGE" list runningvms)" || die 3 "cannot list running VMs: refusing to guess that $CLONE_NAME is free"
! grep -q "^\"$CLONE_NAME\" " <<<"$running" || die 3 "$CLONE_NAME is already running: another job holds it"
FAIL_RC=4

WORK="$(tmpdir)" || die 4 "cannot create a work dir"
umask 077
HEAD_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD)" || die 4 "cannot resolve HEAD"
BASE_SHA="$(git -C "$REPO_ROOT" merge-base origin/main HEAD 2>/dev/null || echo unknown)"
dirty="$(git -C "$REPO_ROOT" status --porcelain -- scripts/verify scripts/vm scripts/lib scripts/guardrails)"
HEAD_DIRTY=false
[ -z "$dirty" ] || HEAD_DIRTY=true

TOUCHED=1
vm_restore "$SNAPSHOT"
vm_boot
bash "$LEASE" take "$CLONE_NAME" || die 3 "cannot lease $CLONE_NAME"
LEASED=1

# shellcheck disable=SC2016
guest_home="$(vm_ssh 'printf %s "$HOME"')" || die 4 "ssh to $CLONE_NAME failed"
case "$guest_home" in /*) ;; *) die 4 "guest HOME is not absolute" ;; esac
GUEST_TREE="$guest_home/himmel-llm-slim"
SSH_OPTS=(-i "${HIMMEL_VM_AR_SSH_KEY:-$HOME/.ssh/id_ed25519}" -p "$PORT" -o StrictHostKeyChecking=no
    -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=15
    -o ServerAliveInterval=30 -o ServerAliveCountMax=20)
vm_stage_tree "$REPO_ROOT" "$GUEST_TREE" vm_ssh "ssh ${SSH_OPTS[*]}" "$GUEST_USER@127.0.0.1" \
    scripts/verify scripts/guardrails/egress-matrix.json scripts/lib/prim.sh scripts/lib/canon-path.sh >&2 \
    || die 4 "could not stage the runner into $CLONE_NAME"

bash "$RUNNER" --billed --family "$FAMILY" --host-proxy --port-file "$WORK/proxy.json" 2>"$WORK/proxy.err" 201>&- 202>&- &
PROXY_PID=$!
i=0
while [ ! -s "$WORK/proxy.json" ]; do
    if ! kill -0 "$PROXY_PID" 2>/dev/null; then
        wait "$PROXY_PID"; prc=$?
        PROXY_PID=""
        cat "$WORK/proxy.err" >&2
        [ "$prc" -ne 1 ] || prc=2
        exit "$prc"
    fi
    i=$((i + 1))
    [ "$i" -lt 600 ] || die 2 "the host proxy did not start within 30s"
    sleep 0.05
done
proxy_port="$(jq -er '.port' "$WORK/proxy.json")" || die 4 "no proxy port"
token="$(jq -er '.token' "$WORK/proxy.json")" || die 4 "no run token"
rm -f "$WORK/proxy.json"
control="SLIM-CONTROL-$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"

guest_cmd="read -r HIMMEL_SLIM_PROXY_TOKEN && export HIMMEL_SLIM_PROXY_TOKEN && cd '$GUEST_TREE' && echo $control > control"
guest_cmd="$guest_cmd && bash scripts/verify/openrouter-slim-runner.sh --family $FAMILY ${LIMIT:+--limit $LIMIT} --billed"
guest_cmd="$guest_cmd --proxy http://127.0.0.1:$proxy_port --out '$GUEST_TREE/llm-slim.json'"
# shellcheck disable=SC2029
printf '%s\n' "$token" | ssh "${SSH_OPTS[@]}" -o ExitOnForwardFailure=yes -R "$proxy_port:127.0.0.1:$proxy_port" \
    "$GUEST_USER@127.0.0.1" "$guest_cmd" >"$WORK/guest.out" 2>&1
guest_rc=$?
stop_proxy
art_in=(-n)
if vm_ssh "cat '$GUEST_TREE/llm-slim.json'" >"$WORK/guest.raw" && jq -s -e 'length == 1 and (.[0] | type == "object")' "$WORK/guest.raw" >/dev/null 2>&1; then
    art_in=("$WORK/guest.raw")
else
    say "the guest wrote no usable artifact (runner rc $guest_rc)"
    [ "$guest_rc" -ne 0 ] || guest_rc=4
fi

vm_ssh sync || die 4 "cannot flush the guest disk"
power_off 1 >&2 || die 4 "cannot power off $CLONE_NAME"
name="llm-slim-$(date +%s)-$$"
"$VBOXMANAGE" snapshot "$CLONE_NAME" take "$name" >/dev/null || die 4 "cannot snapshot $CLONE_NAME"
TAKEN="$name"
cfg="$("$VBOXMANAGE" showvminfo "$CLONE_NAME" --machinereadable | sed -n 's/^CfgFile="\(.*\)"$/\1/p')"
[ -n "$cfg" ] && [ -d "$(dirname "$cfg")" ] || die 4 "cannot locate the files of $CLONE_NAME"

SLIM_SCAN_TOKEN="$token" SLIM_SCAN_CONTROL="$control" "$SECRETS_BIN" exec --require --keys OPENROUTER_TEST_API_KEY --root "$REPO_ROOT" -- \
    node "$HERE/llm-slim-residue.mjs" "$(dirname "$cfg")" "$WORK/guest.raw" "$WORK/guest.out" "$WORK/proxy.err" >"$WORK/residue.json"
scan_rc=$?
[ -s "$WORK/residue.json" ] || die 4 "the residue scan did not run (rc $scan_rc)"
verdict=pass
if [ "$scan_rc" -eq 0 ]; then
    cat "$WORK/guest.out" >&2
else
    verdict=fail
    art_in=(-n)
    say "guest output withheld: the residue scan did not pass"
fi

out="$VERIFY_DIR/$HEAD_SHA/llm-slim-vm.json"
mkdir -p "$(dirname "$out")" || die 4 "cannot create the artifact dir"
jq --arg head "$HEAD_SHA" --arg base "$BASE_SHA" --argjson dirty "$HEAD_DIRTY" --arg vm "$CLONE_NAME" --arg snap "$SNAPSHOT" \
    --arg verdict "$verdict" --slurpfile residue "$WORK/residue.json" \
    '(. // {}) + {head: $head, base: $base, head_dirty: $dirty, net: "host-proxy-over-ssh-R", vm: $vm, vm_snapshot: $snap, residue: $residue[0], secret_residue_check: $verdict}' \
    "${art_in[@]}" >"$out.$$" || die 4 "cannot write $out"
mv "$out.$$" "$out" || die 4 "cannot publish $out"
say "residue $(cat "$WORK/residue.json")"
say "artifact $out"

case "$scan_rc" in
    0) exit "$guest_rc" ;;
    1) die 1 "the key or the run token is on the VM's disk or in a host log" ;;
    *) die 4 "the residue scan proves nothing (rc $scan_rc)" ;;
esac
