#!/usr/bin/env bash
# vm-maintain.sh - keep one himmel test VM current, snapshot it, report a dead login, put its codex on an OpenRouter key (run <vm> [--no-secret-scan] | probe <vm> | openrouter <vm> [--model ID] [--key-name NAME]).
# Exit: 0 ok / all live; 1 FAILED step or an expired login; 2 usage or lock refused. HIMMEL_VM_LOCK_WAIT=<seconds> waits behind other workers.
# Platform guard (linux-only): VirtualBox on the Linux station.
# shellcheck disable=SC2016  # the guest commands are single-quoted on purpose: $HOME expands in the guest
set -uo pipefail

KEEP_DATED=3
SNAP_PREFIX="maint-"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
GUEST_EXEC="${VM_MAINTAIN_GUEST_EXEC:-$HERE/guest-exec.sh}"
VBOX="${VM_MAINTAIN_VBOX:-${VBOXMANAGE_PATH:-VBoxManage}}"
ALERT="${VM_MAINTAIN_ALERT:-$ROOT/scripts/luna/cadence-alert.sh}"
STATE_DIR="${VM_MAINTAIN_STATE_DIR:-${HOME:-}/.himmel/state/vm-maintain}"
NEWEST="$STATE_DIR/newest-good.tsv"
GUEST_PATH='export PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"'

usage() { echo "usage: vm-maintain.sh run <vm> [--no-secret-scan] | probe <vm> | openrouter <vm> [--model ID] [--key-name NAME]" >&2; exit 2; }
say() { echo "vm-maintain: $*"; }

sdk() {
    if [ -n "${VM_MAINTAIN_VMSDK:-}" ]; then "$VM_MAINTAIN_VMSDK" "$@"
    elif command -v uv >/dev/null 2>&1; then uv run "$ROOT/scripts/lib/vmsdk.py" "$@"
    else python3 "$ROOT/scripts/lib/vmsdk.py" "$@"; fi
}
guest() { bash "$GUEST_EXEC" "$VM" "$@"; }

[ "$#" -ge 2 ] || usage
MODE="$1"; VM="$2"; shift 2
case "$VM" in *[!A-Za-z0-9_-]*|'') echo "vm-maintain.sh: invalid vm name '$VM'" >&2; usage ;; esac
NO_SCAN=0
OR_MODEL=openai/gpt-6.2-sol
OR_KEY_NAME=OPENROUTER_API_KEY
case "$MODE" in
    run) while [ $# -gt 0 ]; do
            case "$1" in --no-secret-scan) NO_SCAN=1 ;; *) usage ;; esac
            shift
         done ;;
    probe) [ $# -eq 0 ] || usage ;;
    openrouter) while [ $# -gt 0 ]; do
            case "$1" in
                --model) [ $# -ge 2 ] || usage; OR_MODEL="$2"; shift ;;
                --key-name) [ $# -ge 2 ] || usage; OR_KEY_NAME="$2"; shift ;;
                *) usage ;;
            esac
            shift
         done
         case "$OR_MODEL" in -*|*[!A-Za-z0-9._:/-]*|'') echo "vm-maintain.sh: invalid model id '$OR_MODEL'" >&2; usage ;; esac
         case "$OR_KEY_NAME" in [0-9]*|*[!A-Za-z0-9_]*|'') echo "vm-maintain.sh: invalid key name '$OR_KEY_NAME'" >&2; usage ;; esac ;;
    *) usage ;;
esac

pin() { sed -n "s/^$2=\"\\(.*\\)\"\$/\\1/p" "$1" | head -n1; }
CLAUDE_VER="$(pin "$ROOT/scripts/machine-setup/installer-pins.sh" CLAUDE_VERSION)"
CLAUDE_SHA="$(pin "$ROOT/scripts/machine-setup/installer-pins.sh" CLAUDE_LINUX_X64_SHA256)"

# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || { echo "vm-maintain.sh: cannot source prim.sh" >&2; exit 2; }

# shellcheck source=../lib/vm-ssh-opts.sh
. "$ROOT/scripts/lib/vm-ssh-opts.sh" || { echo "vm-maintain.sh: cannot source vm-ssh-opts.sh" >&2; exit 2; }

# shellcheck source=vm-lock.sh
. "$HERE/vm-lock.sh" || { echo "vm-maintain.sh: cannot source vm-lock.sh" >&2; exit 2; }
HAVE_LOCK=0
BOOTED=0
OUT=
cleanup() {
    if [ "$BOOTED" -eq 1 ]; then sdk "$VM" down >/dev/null 2>&1 || say "WARNING: could not power $VM off in cleanup"; fi
    if [ "$HAVE_LOCK" -eq 1 ]; then vm_lock_release "$VM"; fi
}
trap cleanup EXIT

fail() {
    say "FAILED $1 ($VM) - $2"
    exit 1
}
acquire() {
    vm_lock_acquire_waiting "$VM"
    case $? in
        0) HAVE_LOCK=1 ;;
        5) say "FAILED lock ($VM) - timed out waiting for the vm-lock (HIMMEL_VM_LOCK_WAIT=${HIMMEL_VM_LOCK_WAIT:-0}s)"; exit 2 ;;
        *) say "FAILED lock ($VM) - the vm-lock was refused, see the line above"; exit 2 ;;
    esac
}
boot() {
    BOOTED=1
    sdk "$VM" up >/dev/null || fail boot "vmsdk up failed"
}
guest_step() {
    local step="$1" out rc; shift
    out="$(guest "$@" 2>&1)"; rc=$?
    [ "$rc" -eq 0 ] || fail "$step" "guest command rc=$rc: $(printf '%s' "$out" | tail -n 3 | tr '\n' ' ')"
}
guest_out() {
    local step="$1" rc; shift
    OUT="$(guest -- "$@" 2>&1)"; rc=$?
    [ "$rc" -eq 0 ] || fail "$step" "guest command rc=$rc: $(printf '%s' "$OUT" | tail -n 3 | tr '\n' ' ')"
}

cmd_run() {
    local snap ver now
    [ -n "$CLAUDE_VER" ] && [ -n "$CLAUDE_SHA" ] \
        || fail pins "could not read the claude pin from the repo"
    now="${VM_MAINTAIN_NOW:-$(date -u +%Y%m%d-%H%M)}"
    snap="${SNAP_PREFIX}${now}"
    acquire
    boot
    guest_step apt-update --sudo --timeout 900 -- 'DEBIAN_FRONTEND=noninteractive apt-get update'
    guest_step apt-upgrade --sudo --timeout 1800 -- 'DEBIAN_FRONTEND=noninteractive apt-get -y upgrade'

    guest_step claude-update --timeout 600 -- "$GUEST_PATH; cur=\$(claude --version 2>/dev/null | cut -d' ' -f1); if [ \"\$cur\" = '$CLAUDE_VER' ]; then echo current; exit 0; fi; set -e; t=\"\$HOME/.cache/vm-maintain.\$\$\"; mkdir -p \"\$t\"; curl -fsSL --proto '=https' --tlsv1.2 -o \"\$t/claude\" 'https://downloads.claude.ai/claude-code-releases/$CLAUDE_VER/linux-x64/claude'; echo '$CLAUDE_SHA  '\"\$t/claude\" | sha256sum -c -; chmod +x \"\$t/claude\"; \"\$t/claude\" install '$CLAUDE_VER'; rm -rf \"\$t\""
    guest_out claude-update "$GUEST_PATH; claude --version"; ver="$(printf '%s\n' "$OUT" | head -n1 | cut -d' ' -f1)"
    [ "$ver" = "$CLAUDE_VER" ] || fail claude-update "claude reports '${ver:-nothing}', the pin is $CLAUDE_VER"

    guest_step codex-update --timeout 600 -- "$GUEST_PATH; npm install -g --prefix \"\$HOME/.local\" @openai/codex@latest"
    guest_out codex-update "$GUEST_PATH; codex --version"
    [ -n "$OUT" ] || fail codex-update "codex --version printed nothing"

    if [ "$NO_SCAN" -eq 1 ]; then
        sdk "$VM" down >/dev/null || fail power-off "vmsdk down failed"
        BOOTED=0
        sdk "$VM" snapshot "$snap" --no-secret-scan >/dev/null || fail snapshot "vmsdk snapshot $snap failed"
    else
        OUT="$(sdk "$VM" scan-down-snapshot "$snap" 2>&1)" \
            || case "$OUT" in
                *REFUSING*) fail secret-scan "$(printf '%s' "$OUT" | grep REFUSING | head -n 3 | tr '\n' ' ')" ;;
                *) fail snapshot "vmsdk scan-down-snapshot $snap failed: $(printf '%s' "$OUT" | tail -n 3 | tr '\n' ' ')" ;;
            esac
        BOOTED=0
    fi
    record "$snap"
    prune
    say "OK $VM updated (claude $CLAUDE_VER) and snapshotted as $snap; newest good recorded in $NEWEST"
}

record_locked() {
    local keep="" rc
    if [ -e "$NEWEST" ]; then
        keep="$(grep -v "^$VM	" "$NEWEST")"; rc=$?
        [ "$rc" -le 1 ] || { say "FAILED snapshot ($VM) - cannot read $NEWEST"; return 1; }
    fi
    { [ -z "$keep" ] || printf '%s\n' "$keep"; printf '%s\t%s\t%s\n' "$VM" "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"; } | atomic_write "$NEWEST" \
        || { say "FAILED snapshot ($VM) - cannot write $NEWEST"; return 1; }
}
record() {
    mkdir -p "$STATE_DIR" || fail snapshot "cannot create $STATE_DIR"
    with_lock "$NEWEST.lock" record_locked "$1" || exit 1
}

prune() {
    local listing names n drop
    listing="$("$VBOX" snapshot "$VM" list --machinereadable 2>/dev/null)" \
        || { say "WARNING: could not list the snapshots of $VM, nothing pruned"; return 0; }
    names="$(printf '%s\n' "$listing" | sed -n 's/^SnapshotName[-0-9]*="\(.*\)"$/\1/p' \
        | grep -E "^${SNAP_PREFIX}[0-9]{8}-[0-9]{4}\$" | sort -u)"
    n="$(printf '%s\n' "$names" | grep -c .)"
    [ "$n" -gt "$KEEP_DATED" ] || return 0
    for drop in $(printf '%s\n' "$names" | head -n "$((n - KEEP_DATED))"); do
        "$VBOX" snapshot "$VM" delete "$drop" >/dev/null 2>&1 || say "WARNING: could not delete old snapshot $drop (kept)"
    done
}

PROBE_PY='
import glob, json, os, time, tomllib
now = time.time()
def load(p):
    try:
        with open(os.path.expanduser(p)) as f:
            return json.load(f)
    except Exception:
        return None
def claude():
    o = (load("~/.claude/.credentials.json") or {}).get("claudeAiOauth")
    if not o:
        return "expired", "no Claude login file"
    rexp = o.get("refreshTokenExpiresAt")
    if rexp and rexp / 1000 < now:
        return "expired", "refresh token past its expiry"
    if not o.get("refreshToken") and o.get("expiresAt", 0) / 1000 < now:
        return "expired", "access token expired and no refresh token"
    return "live", ""
def codex():
    auth = load("~/.codex/auth.json") or {}
    try:
        with open(os.path.expanduser("~/.codex/config.toml"), "rb") as f:
            cfg = tomllib.load(f)
    except Exception:
        cfg = {}
    if cfg.get("model_provider") == "openrouter":
        p = (cfg.get("model_providers") or {}).get("openrouter") or {}
        if p.get("base_url") != "https://openrouter.ai/api/v1":
            return "expired", "the openrouter provider does not point at https://openrouter.ai/api/v1"
        if p.get("requires_openai_auth") is not True:
            return "expired", "the openrouter provider lacks requires_openai_auth, so codex sends no key"
        if auth.get("auth_mode") == "apikey" and auth.get("OPENAI_API_KEY"):
            return "live", ""
        return "expired", "codex is set to OpenRouter but holds no API key"
    t = auth.get("tokens") or {}
    return ("live", "") if t.get("refresh_token") else ("expired", "no Codex login")
for name, fn in (("claude", claude), ("codex", codex)):
    s, why = fn()
    print("PROBE", name, s, why)
'

remedy() {
    case "$1" in
        claude) echo "on $VM run: claude auth login" ;;
        codex) echo "on the station run: bash scripts/vm/vm-maintain.sh openrouter $VM" ;;
    esac
}

probe_guest() {
    local b64 out rc n line cli state why bad=0 worker logf
    b64="$(printf '%s' "$PROBE_PY" | base64 -w0)"
    out="$(guest --timeout 60 -- "echo $b64 | base64 -d | python3 -I - # PROBE-CREDS" 2>&1)"; rc=$?
    [ "$rc" -eq 0 ] || fail probe "guest command rc=$rc: $(printf '%s' "$out" | tail -n 3 | tr '\n' ' ')"
    mkdir -p "$STATE_DIR"; logf="$STATE_DIR/probe-$VM.log"
    printf '%s\n' "$out" > "$logf"
    n="$(printf '%s\n' "$out" | grep -cE '^PROBE (claude|codex) (live|expired)')"
    [ "$n" -eq 2 ] || fail probe "expected one result for each of claude and codex, got $n: $(printf '%s' "$out" | tail -n 3 | tr '\n' ' ')"
    while read -r line; do
        case "$line" in "PROBE "*) ;; *) continue ;; esac
        read -r _ cli state why <<<"$line"
        worker="vm-maintain-login-$VM-$cli"
        if [ "$state" = live ]; then bash "$ALERT" clear "$worker"; continue; fi
        bad=1
        say "$VM $cli login EXPIRED ($why) - operator: $(remedy "$cli")  (then re-run vm-maintain.sh run $VM)"
        bash "$ALERT" fail "$worker" "$cli login on $VM expired" "$logf" "$why" "$(remedy "$cli")"
    done <<<"$out"
    PROBE_OUT="$out"
    [ "$bad" -eq 0 ]
}

cmd_probe() {
    acquire
    boot
    probe_guest
}

OR_CONFIG_PY='
import os, re, sys, tomllib
model = sys.argv[1]
path = os.path.expanduser("~/.codex/config.toml")
begin, end = "# >>> himmel-openrouter (vm-maintain.sh openrouter)", "# <<< himmel-openrouter"
try:
    with open(path) as f:
        old = f.read()
except FileNotFoundError:
    old = ""
kept, inside = [], False
for line in old.splitlines():
    if line == begin:
        inside = True
    elif line == end:
        inside = False
    elif not inside:
        kept.append(line)
try:
    own = tomllib.loads("\n".join(kept))
except tomllib.TOMLDecodeError as e:
    sys.exit(f"OR-CONFIG {path} does not parse: {e}")
if "openrouter" in (own.get("model_providers") or {}):
    sys.exit(f"OR-CONFIG {path} already has its own [model_providers.openrouter]: remove it, then re-run")
first_table = next((i for i, l in enumerate(kept) if l.lstrip().startswith("[")), len(kept))
ours = re.compile(r"\s*(model|model_provider)\s*=")
rest = [l for l in kept[:first_table] if not ours.match(l)] + kept[first_table:]
while rest and not rest[-1].strip():
    rest.pop()
new = "\n".join([begin, "model_provider = \"openrouter\"", f"model = \"{model}\"", end, *rest, "",
    begin, "[model_providers.openrouter]", "name = \"OpenRouter\"", "base_url = \"https://openrouter.ai/api/v1\"",
    "wire_api = \"responses\"", "requires_openai_auth = true", end]) + "\n"
cfg = tomllib.loads(new)
if cfg.get("model_provider") != "openrouter" or cfg.get("model") != model:
    sys.exit(f"OR-CONFIG {path} still sets model or model_provider after the rewrite: fix it by hand")
if new != old:
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    tmp = path + ".vm-maintain.tmp"
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        f.write(new)
    os.replace(tmp, path)
print("OR-CONFIG ok")
'

ssh_target() {
    local reg="$ROOT/scripts/lib/vms.json" port user
    if [ -n "${VM_MAINTAIN_SSH:-}" ]; then SSH=("$VM_MAINTAIN_SSH"); return 0; fi
    port="$(jq -r --arg v "$VM" '.[$v].ssh_port // empty' "$reg" 2>/dev/null)"
    user="$(jq -r --arg v "$VM" '.[$v].user // empty' "$reg" 2>/dev/null)"
    [ -n "$port" ] && [ -n "$user" ] \
        || { echo "vm-maintain.sh: no ssh port and user for '$VM' in scripts/lib/vms.json" >&2; exit 2; }
    local -a hostkey
    read -ra hostkey <<<"$(vm_ssh_opts "$port" "$user@127.0.0.1")"
    SSH=(ssh -i "${HIMMEL_VM_AR_SSH_KEY:-$HOME/.ssh/id_ed25519}" -p "$port" -o BatchMode=yes "${hostkey[@]}"
        -o LogLevel=ERROR -o ConnectTimeout=15 "$user@127.0.0.1")
}

cmd_openrouter() {
    local b64 out rc
    ssh_target
    acquire
    boot
    b64="$(printf '%s' "$OR_CONFIG_PY" | base64 -w0)"
    guest_out openrouter-config "echo $b64 | base64 -d | python3 -I - '$OR_MODEL' # OR-CONFIG"
    out="$("${VM_MAINTAIN_SECRETS:-$ROOT/scripts/lib/himmel-secrets}" exec --require --keys "$OR_KEY_NAME" --root "$ROOT" -- \
        bash -c 'set -o pipefail; printenv "$1" | "${@:2}"' _ "$OR_KEY_NAME" "${SSH[@]}" "$GUEST_PATH; codex login --with-api-key" 2>&1)"; rc=$?
    [ "$rc" -eq 0 ] || fail openrouter-key "codex login --with-api-key over ssh rc=$rc: $(printf '%s' "$out" | tail -n 3 | tr '\n' ' ')"
    probe_guest
    grep -q '^PROBE codex live' <<<"$PROBE_OUT" || fail openrouter-probe "codex still reads as signed out after the switch"
    say "OK $VM codex runs on OpenRouter ($OR_MODEL, key $OR_KEY_NAME); the next vm-maintain.sh run $VM snapshots it"
}

case "$MODE" in
    run) cmd_run ;;
    probe) cmd_probe ;;
    openrouter) cmd_openrouter ;;
esac
