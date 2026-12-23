#!/usr/bin/env bash
# test-vm-maintain.sh - hermetic coverage for scripts/vm/vm-maintain.sh.
# Stubs stand in for guest-exec.sh, vmsdk.py, VBoxManage and the operator alert sender, so
# no VM, network or ssh is touched. What is real: the pins (read from installer-pins.sh as
# shipped), vm-lock.sh, cadence-alert.sh, and the guest-side login probe
# (the stub runs it locally against a fake guest HOME whose credential files have the field
# names of the real ~/.claude/.credentials.json, ~/.codex/auth.json).
# Each success check is shown to FAIL on a broken run (the RED controls).
#
# Platform guard (linux-only): a bash test harness for the Linux station's VirtualBox flow.
#
# Usage: bash scripts/vm/test-vm-maintain.sh
# shellcheck disable=SC2016  # the bash -c check bodies are single-quoted on purpose: they read their own $1..$3
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/vm/vm-maintain.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-vm-maintain.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
LOG="$WORK/calls.log"
VM=testvm

FAILED=0
CASES=0
check() {
    local label="$1"; shift
    CASES=$((CASES + 1))
    if "$@"; then echo "PASS $label"; else echo "FAIL $label"; FAILED=$((FAILED + 1)); fi
}
control() {
    local label="$1"; shift
    CASES=$((CASES + 1))
    if "$@"; then echo "FAIL $label (the check passed on a broken run)"; FAILED=$((FAILED + 1)); else echo "PASS $label"; fi
}

[ -f "$SCRIPT" ] || { echo "FAIL $SCRIPT not found"; echo "RESULT: 0 passed, 1 failed"; exit 1; }

CLAUDE_VER=$(sed -n 's/^CLAUDE_VERSION="\(.*\)"$/\1/p' "$REPO_ROOT/scripts/machine-setup/installer-pins.sh")
CLAUDE_SHA=$(sed -n 's/^CLAUDE_LINUX_X64_SHA256="\(.*\)"$/\1/p' "$REPO_ROOT/scripts/machine-setup/installer-pins.sh")
[ -n "$CLAUDE_VER" ] && [ -n "$CLAUDE_SHA" ] \
    || { echo "FAIL could not read the shipped pins"; exit 1; }

mkdir -p "$WORK/bin"
cat > "$WORK/bin/guest-exec" <<'STUB'
#!/usr/bin/env bash
# args: <vm> [--sudo] [--timeout N] -- <cmd>
echo "guest $*" >> "$LOG"
# the real guest-exec.sh needs a literal -- argument with a command after it
seen=0; after=0
for a in "$@"; do if [ "$seen" -eq 1 ]; then after=$((after + 1)); elif [ "$a" = "--" ]; then seen=1; fi; done
if [ "$seen" -ne 1 ] || [ "$after" -lt 1 ]; then echo "usage: guest-exec.sh <vm> [--sudo] [--timeout N] -- <cmd> [args...]" >&2; exit 2; fi
all="$*"; cmd="${all#*-- }"
case "$cmd" in
    *PROBE-CREDS*) [ -n "${STUB_PROBE_EMPTY:-}" ] && exit 0; HOME="$FAKE_HOME" bash -c "$cmd"; exit $? ;;
    *OR-CONFIG*) HOME="$FAKE_HOME" bash -c "$cmd"; exit $? ;;
esac
if [ -n "${FAIL_STEP:-}" ] && [[ "$cmd" == *"$FAIL_STEP"* ]]; then echo "E: stub failure at $FAIL_STEP"; exit 100; fi
case "$cmd" in
    *'; claude --version') echo "${STUB_CLAUDE_VERSION:-$CLAUDE_VER} (Claude Code)" ;;
    *'; codex --version') echo "codex-cli ${STUB_CODEX_VERSION:-0.99.0}" ;;
esac
exit 0
STUB
cat > "$WORK/bin/vmsdk" <<'STUB'
#!/usr/bin/env bash
# args: <vm> <verb> ...
echo "sdk $*" >> "$LOG"
if [ -n "${FAIL_SDK:-}" ] && [ "$2" = "$FAIL_SDK" ]; then echo "stub vmsdk failure: $2" >&2; exit 1; fi
# like the real vmsdk: a snapshot without the flag is refused when the guest is powered off
if [ "$2" = snapshot ] && [ -n "${STUB_REFUSE_UNSCANNED:-}" ] && [ "${4:-}" != "--no-secret-scan" ]; then
    echo "refusing to snapshot $1: it is not running, so it cannot be scanned for host secrets" >&2; exit 1
fi
if [ "$2" = scan-down-snapshot ] && [ -n "${STUB_PLANTED_SECRET:-}" ]; then
    echo "REFUSING: secret-bearing files on $1 under ~: /home/osboxes/himmel/.env" >&2; exit 1
fi
{ [ "$2" = snapshot ] || [ "$2" = scan-down-snapshot ]; } && echo "SnapshotName-9=\"$3\"" >> "$SNAPS"
exit 0
STUB
cat > "$WORK/bin/vbox" <<'STUB'
#!/usr/bin/env bash
echo "vbox $*" >> "$LOG"
case "$*" in
    "snapshot $VM list --machinereadable") [ -n "${STUB_LIST_FAIL:-}" ] && exit 1; cat "$SNAPS" ;;
    "snapshot $VM delete "*) grep -vF "\"${*##* }\"" "$SNAPS" > "$SNAPS.new"; mv "$SNAPS.new" "$SNAPS" ;;
esac
exit 0
STUB
cat > "$WORK/bin/sender" <<'STUB'
#!/usr/bin/env bash
echo "$1" >> "$SENT"
exit 0
STUB
cat > "$WORK/bin/secrets" <<'STUB'
#!/usr/bin/env bash
echo "secrets $*" >> "$LOG"
[ "$1" = exec ] || exit 2
shift; name=""
while [ "$1" != "--" ]; do case "$1" in --keys) name="$2"; shift 2 ;; --root) shift 2 ;; *) shift ;; esac; done
shift
[ -n "${STUB_KEY:-}" ] || { echo "himmel-secrets: exec --require: no value for $name; not starting the command" >&2; exit 3; }
export "$name=$STUB_KEY"
exec "$@"
STUB
cat > "$WORK/bin/ssh" <<'STUB'
#!/usr/bin/env bash
echo "ssh $*" >> "$LOG"
[ -n "${FAIL_SSH:-}" ] && { echo "ssh: connect to host 127.0.0.1 port 2222: Connection refused" >&2; exit 255; }
HOME="$FAKE_HOME" PATH="$GUESTBIN:$PATH" bash -c "${!#}"
STUB
mkdir -p "$WORK/guestbin"
cat > "$WORK/guestbin/codex" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "login --with-api-key" ] || exit 2
IFS= read -r k || [ -n "$k" ]
[ -n "$k" ] || { echo "No API key provided via stdin." >&2; exit 1; }
mkdir -p "$HOME/.codex"
printf '{"auth_mode":"apikey","OPENAI_API_KEY":"%s"}' "$k" > "$HOME/.codex/auth.json"
echo "API key saved."
STUB
chmod +x "$WORK"/bin/* "$WORK/guestbin/codex"
KEY="sk-or-v1-TESTKEY-$$-not-a-real-key"

reset_snaps() {
    cat > "$SNAPS" <<'EOF'
SnapshotName="suite-ready-v4"
SnapshotName-1="lane-base"
SnapshotName-1-1="maint-20261101-0000"
SnapshotName-2="maint-20261103-0000"
SnapshotName-3="maint-20261105-0000"
CurrentSnapshotName="maint-20261105-0000"
EOF
}
mkhome() {
    local d="$1" now_ms future past
    now_ms=$(( $(date +%s) * 1000 )); future=$(( now_ms + 30 * 86400000 )); past=$(( now_ms - 86400000 ))
    rm -rf "$d"; mkdir -p "$d/.claude" "$d/.codex"
    case "$2" in
        live) printf '{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":%s,"refreshTokenExpiresAt":%s,"scopes":[],"subscriptionType":"max"}}' "$past" "$future" > "$d/.claude/.credentials.json" ;;
        dead) printf '{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":%s,"refreshTokenExpiresAt":%s,"scopes":[],"subscriptionType":"max"}}' "$past" "$past" > "$d/.claude/.credentials.json" ;;
    esac
    [ "$3" = live ] && printf '{"auth_mode":"chatgpt","OPENAI_API_KEY":null,"tokens":{"id_token":"i","access_token":"a","refresh_token":"r","account_id":"x"},"last_refresh":"2026-11-06T00:55:18Z"}' > "$d/.codex/auth.json"
    case "$3" in or-*)
        printf 'model_provider = "openrouter"\nmodel = "openai/gpt-6.2-sol"\n\n[model_providers.openrouter]\nname = "OpenRouter"\nbase_url = "https://openrouter.ai/api/v1"\nwire_api = "responses"\n%s\n' \
            "$([ "$3" = or-noflag ] || echo 'requires_openai_auth = true')" > "$d/.codex/config.toml" ;;
    esac
    case "$3" in or-key|or-noflag) printf '{"auth_mode":"apikey","OPENAI_API_KEY":"%s"}' "$KEY" > "$d/.codex/auth.json" ;; esac
    return 0
}
fresh() {
    rm -rf "$WORK/state" "$WORK/lock" "$WORK/alerts"; mkdir -p "$WORK/state" "$WORK/lock" "$WORK/alerts"
    : > "$LOG"; : > "$WORK/sent"; reset_snaps
    mkhome "$WORK/home" live live
}
vm_maintain() {
    env LOG="$LOG" SNAPS="$SNAPS" VM="$VM" SENT="$WORK/sent" FAKE_HOME="$WORK/home" \
        CLAUDE_VER="$CLAUDE_VER" \
        VM_MAINTAIN_GUEST_EXEC="$WORK/bin/guest-exec" VM_MAINTAIN_VMSDK="$WORK/bin/vmsdk" \
        VM_MAINTAIN_VBOX="$WORK/bin/vbox" VM_MAINTAIN_STATE_DIR="$WORK/state" \
        VM_MAINTAIN_NOW="20261107-1432" HIMMEL_VM_LOCK_DIR="$WORK/lock" \
        CADENCE_ALERT_FILE="$WORK/alerts/log" CADENCE_ALERT_DEDUPE_DIR="$WORK/alerts/sent" \
        CADENCE_ALERT_SEND_CMD="$WORK/bin/sender" CADENCE_ALERT_SEND_FAILED_MARK="$WORK/alerts/mark" \
        VM_MAINTAIN_SSH="$WORK/bin/ssh" VM_MAINTAIN_SECRETS="$WORK/bin/secrets" GUESTBIN="$WORK/guestbin" STUB_KEY="$KEY" \
        "$@" bash "$SCRIPT" ${ARGS[@]+"${ARGS[@]}"}
}
SNAPS="$WORK/snaps"
ARGS=()

line_of() { grep -n -m1 -F -e "$1" "$LOG" | cut -d: -f1; }
in_order() {
    local prev=0 n f
    for f in "$@"; do
        n=$(line_of "$f"); [ -n "$n" ] && [ "$n" -gt "$prev" ] || { echo "  order: '$f' (line ${n:-none}) not after line $prev" >&2; return 1; }
        prev=$n
    done
}
logged() { grep -qF -e "$1" "$LOG"; }
not_logged() { ! grep -qF -e "$1" "$LOG"; }
run_ok_check() {
    [ "$rc" -eq 0 ] \
      && in_order "sdk $VM up" "apt-get update" "apt-get -y upgrade" "$CLAUDE_VER" "@openai/codex" "sdk $VM down" "sdk $VM snapshot maint-20261107-1432" \
      && grep -q "^$VM	maint-20261107-1432	" "$WORK/state/newest-good.tsv" 2>/dev/null
}
stopped_check() {
    [ "$rc" -ne 0 ] && grep -q "FAILED $1" <<<"$out" && not_logged "sdk $VM snapshot" \
      && [ ! -s "$WORK/state/newest-good.tsv" ] && [ "$(grep '^sdk' "$LOG" | tail -n1)" = "sdk $VM down" ]
}
rc_is() { [ "$rc" -eq "$1" ]; }
out_has() { grep -qF -e "$1" <<<"$out"; }
out_lacks() { ! grep -qF -e "$1" <<<"$out"; }
sent_count() { [ "$(wc -l < "$WORK/sent" | tr -d ' ')" -eq "$1" ]; }

echo "== run =="
ARGS=(run "$VM" --no-secret-scan)
fresh; out=$(vm_maintain 2>&1); rc=$?
check "R1 a run updates apt, claude, codex, powers off, snapshots under a dated name and records it" run_ok_check
check "R2 claude is installed at the shipped pin and its shipped sha256" logged "$CLAUDE_SHA"
check "R4 the snapshot is taken powered off, so it names --no-secret-scan" logged "sdk $VM snapshot maint-20261107-1432 --no-secret-scan"
check "R5 the oldest maint-* snapshot beyond the last 3 is deleted" logged "vbox snapshot $VM delete maint-20261101-0000"
check "R6 snapshots that are not maint-* are never deleted" not_logged "delete suite-ready-v4"
check "R7 only one prune happens when four maint-* exist" test "$(grep -c 'vbox snapshot .* delete' "$LOG")" -eq 1
check "R8 the vm-lock is released after the run" test ! -e "$WORK/lock/himmel-vm-lock-$VM"
fresh; out=$(vm_maintain FAIL_SDK=snapshot 2>&1); rc=$?
control "R1-RED the run check fails when the snapshot step fails" run_ok_check

ARGS=(run "$VM")
fresh; out=$(vm_maintain 2>&1); rc=$?
scanned_run_check() {
    [ "$rc" -eq 0 ] && in_order "sdk $VM up" "apt-get -y upgrade" "sdk $VM scan-down-snapshot maint-20261107-1432" \
      && not_logged "--no-secret-scan" && not_logged "sdk $VM snapshot" \
      && grep -q "^$VM	maint-20261107-1432	" "$WORK/state/newest-good.tsv" 2>/dev/null
}
check "R10 a run without --no-secret-scan scans before power off through one vmsdk verb and never names the flag" scanned_run_check
fresh; out=$(vm_maintain STUB_REFUSE_UNSCANNED=1 2>&1); rc=$?
check "R10b the vmsdk that refuses an unscanned snapshot still takes a normal run" scanned_run_check
planted_check() {
    [ "$rc" -ne 0 ] && grep -q "FAILED secret-scan" <<<"$out" && grep -qF "/home/osboxes/himmel/.env" <<<"$out" \
      && ! grep FAILED <<<"$out" | grep -qF -e "--no-secret-scan" && [ ! -s "$WORK/state/newest-good.tsv" ] \
      && [ "$(grep '^sdk' "$LOG" | tail -n1)" = "sdk $VM down" ]
}
fresh; out=$(vm_maintain STUB_PLANTED_SECRET=1 2>&1); rc=$?
check "R11 a planted secret stops the run with FAILED secret-scan, records nothing and powers the VM off" planted_check
fresh; out=$(vm_maintain 2>&1); rc=$?
control "R11-RED the planted-secret check fails on a clean run" planted_check
fresh; out=$(vm_maintain FAIL_SDK=scan-down-snapshot 2>&1); rc=$?
check "R11b any other scan-down-snapshot failure is FAILED snapshot and records nothing" bash -c '[ "$1" -ne 0 ] && grep -q "FAILED snapshot" <<<"$2" && [ ! -s "$3/newest-good.tsv" ]' _ "$rc" "$out" "$WORK/state"
ARGS=(run "$VM" --no-secret-scan)
fresh; out=$(vm_maintain STUB_REFUSE_UNSCANNED=1 2>&1); rc=$?
check "R12 the same refusing vmsdk accepts a run that names the flag" run_ok_check

echo "== named failure =="
for step in "apt-get update:apt-update" "apt-get -y upgrade:apt-upgrade" "@openai/codex:codex-update"; do
    frag="${step%%:*}"; name="${step##*:}"
    fresh; out=$(vm_maintain FAIL_STEP="$frag" 2>&1); rc=$?
    check "F-$name an update failing stops the run with FAILED $name, no snapshot, VM powered off" stopped_check "$name"
done
fresh; out=$(vm_maintain FAIL_STEP="downloads.claude.ai" 2>&1); rc=$?
check "F-claude-update a failing claude install stops with FAILED claude-update" stopped_check claude-update
fresh; out=$(vm_maintain STUB_CLAUDE_VERSION=0.0.1 2>&1); rc=$?
check "F-claude-version an install that exits 0 but leaves the wrong claude version is FAILED claude-update" stopped_check claude-update
fresh; out=$(vm_maintain FAIL_SDK=up 2>&1); rc=$?
check "F-boot a VM that will not boot stops with FAILED boot and is still powered off" stopped_check boot
fresh; out=$(vm_maintain FAIL_SDK=snapshot 2>&1); rc=$?
check "F-snapshot a failed snapshot is FAILED snapshot and records nothing" bash -c '[ "$1" -ne 0 ] && grep -q "FAILED snapshot" <<<"$2" && [ ! -s "$3/newest-good.tsv" ]' _ "$rc" "$out" "$WORK/state"
fresh; echo "$VM	maint-20261105-0000	2026-11-05T00:00:00Z" > "$WORK/state/newest-good.tsv"; out=$(vm_maintain FAIL_STEP="apt-get -y upgrade" 2>&1); rc=$?
check "F-keeps-old a failed run leaves the previous newest-good record untouched" grep -q "maint-20261105-0000" "$WORK/state/newest-good.tsv"
fresh; out=$(vm_maintain STUB_LIST_FAIL=1 2>&1); rc=$?
check "F-list a failed snapshot listing is reported, not read as an empty set" bash -c '[ "$1" -eq 0 ] && grep -q "could not list" <<<"$2"' _ "$rc" "$out"
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP F-record-read (root reads a mode-000 file, so the case cannot fail here)"
else
    fresh; printf '%s\t%s\t%s\n' "$VM" maint-20261105-0000 2026-11-05T00:00:00Z > "$WORK/state/newest-good.tsv"; chmod 000 "$WORK/state/newest-good.tsv"
    out=$(vm_maintain 2>&1); rc=$?; chmod 600 "$WORK/state/newest-good.tsv"
    check "F-record-read an unreadable record file is FAILED snapshot and the file is left as it was" bash -c '[ "$1" -ne 0 ] && grep -q "FAILED snapshot" <<<"$2" && grep -q "maint-20261105-0000" "$3"' _ "$rc" "$out" "$WORK/state/newest-good.tsv"
fi
fresh; out=$(vm_maintain 2>&1); ARGS=(run othervm --no-secret-scan); out=$(vm_maintain 2>&1); rc=$?; ARGS=(run "$VM" --no-secret-scan)
check "R9 a run for a second VM keeps the first VM's record" bash -c '[ "$(grep -c . "$1")" -eq 2 ] && grep -q "^testvm	" "$1" && grep -q "^othervm	" "$1"' _ "$WORK/state/newest-good.tsv"
fresh; out=$(vm_maintain 2>&1); rc=$?
control "F-RED the stopped check fails on a run that did not stop" stopped_check apt-upgrade

echo "== lock =="
fresh
out=$(bash -c "export HIMMEL_VM_LOCK_DIR='$WORK/lock'; . '$REPO_ROOT/scripts/vm/vm-lock.sh'; vm_lock_acquire '$VM' >/dev/null 2>&1 || exit 9
  env -u HIMMEL_VM_LOCK_HELD LOG='$LOG' SNAPS='$SNAPS' VM='$VM' VM_MAINTAIN_GUEST_EXEC='$WORK/bin/guest-exec' VM_MAINTAIN_VMSDK='$WORK/bin/vmsdk' \
      VM_MAINTAIN_VBOX='$WORK/bin/vbox' VM_MAINTAIN_STATE_DIR='$WORK/state' HIMMEL_VM_LOCK_DIR='$WORK/lock' \
      bash '$SCRIPT' run '$VM' --no-secret-scan" 2>&1); rc=$?
check "L1 a held vm-lock refuses the run with FAILED lock" bash -c '[ "$1" -ne 0 ] && grep -q "FAILED lock" <<<"$2"' _ "$rc" "$out"
check "L2 a refused run touches nothing: no vmsdk or guest call" test ! -s "$LOG"

echo "== probe =="
ARGS=(probe "$VM")
fresh; out=$(vm_maintain 2>&1); rc=$?
check "P1 all logins live: exit 0" rc_is 0
check "P2 all logins live: silent on stdout and stderr" test -z "$out"
check "P3 all logins live: no operator page" sent_count 0
check "P4 the probe makes no model call: only up, probe command, down" bash -c '[ "$(grep -c "^guest" "$1")" -eq 1 ] && ! grep -qE "claude -p|--print" "$1"' _ "$LOG"

fresh; mkhome "$WORK/home" dead live; out=$(vm_maintain 2>&1); rc=$?
check "P5 an expired claude login exits 1" rc_is 1
check "P6 the report names the CLI and the exact claude login command" bash -c 'grep -q "claude.*EXPIRED" <<<"$1" && grep -qF "claude auth login" <<<"$1"' _ "$out"
check "P8 a live codex login is not reported" out_lacks "codex EXPIRED"
check "P9 the operator is paged once per expired CLI (claude)" sent_count 1
out=$(vm_maintain 2>&1); rc=$?
check "P10 a repeat probe of the same dead logins pages nobody again" sent_count 1
check "P11 a repeat probe still reports on stdout (the page is deduped, the report is not)" out_has "claude auth login"
mkhome "$WORK/home" live live; out=$(vm_maintain 2>&1); rc=$?
check "P12 once the login is live again the probe is silent and re-arms the page" bash -c '[ "$1" -eq 0 ] && [ -z "$2" ]' _ "$rc" "$out"
mkhome "$WORK/home" dead live; out=$(vm_maintain 2>&1); rc=$?
check "P13 a login that dies again pages again" sent_count 2
mkhome "$WORK/home" live live; out=$(vm_maintain 2>&1); rc=$?
control "P-RED the expired-report check fails when every login is live" bash -c 'grep -q "claude.*EXPIRED" <<<"$1" && grep -qF "claude auth login" <<<"$1"' _ "$out"

fresh; out=$(vm_maintain STUB_PROBE_EMPTY=1 2>&1); rc=$?
check "P15 a probe command that prints no result is FAILED probe, never read as healthy" bash -c '[ "$1" -ne 0 ] && grep -q "FAILED probe" <<<"$2"' _ "$rc" "$out"
fresh; mkhome "$WORK/home" none none; out=$(vm_maintain 2>&1); rc=$?
check "P14 a guest with no login files reports both CLIs" bash -c 'grep -q "claude.*EXPIRED" <<<"$1" && grep -q "codex.*EXPIRED" <<<"$1"' _ "$out"

fresh; mkhome "$WORK/home" live or-key; out=$(vm_maintain 2>&1); rc=$?
check "P16 codex on an OpenRouter provider with a stored API key is live: exit 0, silent, no page" bash -c '[ "$1" -eq 0 ] && [ -z "$2" ] && [ ! -s "$3" ]' _ "$rc" "$out" "$WORK/sent"
mkhome "$WORK/home" live or-none; out=$(vm_maintain 2>&1); rc=$?
or_dead_check() { [ "$rc" -eq 1 ] && grep -q "codex.*EXPIRED" <<<"$out" && grep -qF "vm-maintain.sh openrouter $VM" <<<"$out"; }
check "P17 an OpenRouter provider with no stored key is expired and names the station command" or_dead_check
mkhome "$WORK/home" live or-key; out=$(vm_maintain 2>&1); rc=$?
control "P17-RED the no-key check fails when the key is stored" or_dead_check
fresh; mkhome "$WORK/home" live or-noflag; out=$(vm_maintain 2>&1); rc=$?
check "P18 an OpenRouter provider that does not send the stored key (no requires_openai_auth) is expired" bash -c '[ "$1" -eq 1 ] && grep -q "codex.*EXPIRED.*requires_openai_auth" <<<"$2"' _ "$rc" "$out"
fresh; mkhome "$WORK/home" live none; out=$(vm_maintain 2>&1); rc=$?
check "P19 a missing codex login points at the OpenRouter switch on the station, not the device sign-in" bash -c 'grep -qF "on the station run: bash scripts/vm/vm-maintain.sh openrouter $2" <<<"$1" && ! grep -qF "device-auth" <<<"$1"' _ "$out" "$VM"
check "P20 the page for a missing codex login carries the same station command" grep -qF "Do: on the station run: bash scripts/vm/vm-maintain.sh openrouter $VM." "$WORK/sent"

echo "== openrouter =="
ARGS=(openrouter "$VM")
toml_get() { python3 -I -c 'import sys, tomllib; d = tomllib.load(open(sys.argv[1], "rb"))
for k in sys.argv[2].split("."): d = d.get(k) if isinstance(d, dict) else None
print(d)' "$WORK/home/.codex/config.toml" "$1" 2>/dev/null; }
or_ok_check() {
    [ "$rc" -eq 0 ] && [ "$(toml_get model_provider)" = openrouter ] \
      && [ "$(toml_get model_providers.openrouter.base_url)" = "https://openrouter.ai/api/v1" ] \
      && [ "$(toml_get model_providers.openrouter.requires_openai_auth)" = True ] \
      && [ "$(toml_get model_providers.openrouter.wire_api)" = responses ] \
      && [ "$(toml_get model)" = "${1:-openai/gpt-6.2-sol}" ] \
      && grep -qF "\"OPENAI_API_KEY\":\"$KEY\"" "$WORK/home/.codex/auth.json" \
      && [ "$(grep '^sdk' "$LOG" | tail -n1)" = "sdk $VM down" ]
}
key_hidden_check() { ! grep -qF -e "$KEY" "$LOG" && ! grep -qF -e "$KEY" <<<"$out" && ! grep -rqF -e "$KEY" "$WORK/alerts" "$WORK/state"; }
fresh; mkhome "$WORK/home" live none; out=$(vm_maintain 2>&1); rc=$?
check "O1 openrouter wires the provider, stores the key for codex, and powers the VM off" or_ok_check
check "O2 the key is on no argv, log, output, alert or state file" key_hidden_check
check "O3 the key reaches the guest only over ssh stdin into codex login --with-api-key, resolved by name" \
    bash -c 'grep -q "^secrets exec --require --keys OPENROUTER_API_KEY " "$1" && grep -q "^ssh .*codex login --with-api-key" "$1"' _ "$LOG"
check "O4 openrouter ends with a live probe and says so" bash -c '[ "$1" -eq 0 ] && grep -q "OK testvm codex runs on OpenRouter" <<<"$2"' _ "$rc" "$out"
echo "$KEY" >> "$LOG"
control "O2-RED the key check fails when the key reaches the log" key_hidden_check
fresh; mkhome "$WORK/home" live none; out=$(vm_maintain STUB_KEY= 2>&1); rc=$?
control "O1-RED the wiring check fails when no key resolves" or_ok_check

fresh; mkhome "$WORK/home" live live
printf 'model = "gpt-6.2-sol"\napproval_policy = "never"\n\n[projects."/srv/x"]\ntrust_level = "trusted"\n' > "$WORK/home/.codex/config.toml"
out=$(vm_maintain 2>&1); rc=$?; cp "$WORK/home/.codex/config.toml" "$WORK/cfg.first"
or_kept_check() { or_ok_check && [ "$(toml_get approval_policy)" = never ] && [ "$(toml_get projects./srv/x.trust_level)" = trusted ]; }
check "O5 the user's own settings survive and their old model gives way to the OpenRouter one" or_kept_check
out=$(vm_maintain 2>&1); rc=$?
check "O6 a second openrouter run leaves the config byte-identical" cmp -s "$WORK/cfg.first" "$WORK/home/.codex/config.toml"
ARGS=(openrouter "$VM" --model openai/gpt-6.3-astra); fresh; mkhome "$WORK/home" live none; out=$(vm_maintain 2>&1); rc=$?
check "O7 --model picks the OpenRouter model" or_ok_check openai/gpt-6.3-astra
ARGS=(openrouter "$VM" --key-name OPENROUTER_TEST_API_KEY); fresh; mkhome "$WORK/home" live none; out=$(vm_maintain 2>&1); rc=$?
check "O8 --key-name resolves a different key by name" bash -c '[ "$1" -eq 0 ] && grep -q "^secrets exec --require --keys OPENROUTER_TEST_API_KEY " "$2"' _ "$rc" "$LOG"
ARGS=(openrouter "$VM")

fresh; mkhome "$WORK/home" live none; out=$(vm_maintain STUB_KEY= 2>&1); rc=$?
check "O9 no key resolves: FAILED openrouter-key, VM powered off, codex not signed in" \
    bash -c '[ "$1" -eq 1 ] && grep -q "FAILED openrouter-key" <<<"$2" && [ ! -e "$3/.codex/auth.json" ] && [ "$(grep "^sdk" "$4" | tail -n1)" = "sdk testvm down" ]' _ "$rc" "$out" "$WORK/home" "$LOG"
fresh; mkhome "$WORK/home" live none; out=$(vm_maintain FAIL_SSH=1 2>&1); rc=$?
check "O10 ssh failing is FAILED openrouter-key" bash -c '[ "$1" -eq 1 ] && grep -q "FAILED openrouter-key" <<<"$2"' _ "$rc" "$out"
fresh; mkhome "$WORK/home" live live
printf '[model_providers.openrouter]\nname = "mine"\nbase_url = "https://example.invalid/v1"\n' > "$WORK/home/.codex/config.toml"; cp "$WORK/home/.codex/config.toml" "$WORK/cfg.own"
out=$(vm_maintain 2>&1); rc=$?
check "O11 a user-owned openrouter provider is refused untouched: FAILED openrouter-config, no key sent" \
    bash -c '[ "$1" -eq 1 ] && grep -q "FAILED openrouter-config" <<<"$2" && cmp -s "$3" "$4" && ! grep -q "^ssh " "$5"' _ "$rc" "$out" "$WORK/cfg.own" "$WORK/home/.codex/config.toml" "$LOG"
fresh; mkhome "$WORK/home" live live; printf 'model = \n' > "$WORK/home/.codex/config.toml"
out=$(vm_maintain 2>&1); rc=$?
check "O12 a config.toml that does not parse is refused: FAILED openrouter-config" bash -c '[ "$1" -eq 1 ] && grep -q "FAILED openrouter-config" <<<"$2"' _ "$rc" "$out"
ARGS=(openrouter "$VM" --model "x;touch $WORK/pwn"); fresh; out=$(vm_maintain 2>&1); rc=$?
check "O13 a model id with shell metacharacters exits 2 before any call" bash -c '[ "$1" -eq 2 ] && [ ! -s "$2" ]' _ "$rc" "$LOG"
ARGS=(openrouter "$VM" --key-name 'A B'); fresh; out=$(vm_maintain 2>&1); rc=$?
check "O14 a bad key name exits 2 before any call" bash -c '[ "$1" -eq 2 ] && [ ! -s "$2" ]' _ "$rc" "$LOG"
ARGS=(openrouter not_in_registry); fresh; out=$(vm_maintain VM_MAINTAIN_SSH= 2>&1); rc=$?
check "O15 a VM with no registry ssh port exits 2 before any call" bash -c '[ "$1" -eq 2 ] && grep -q "no ssh port" <<<"$2" && [ ! -s "$3" ]' _ "$rc" "$out" "$LOG"

ARGS=(openrouter ubuntu_new); fresh; mkhome "$WORK/home" live none
out=$(vm_maintain VM_MAINTAIN_SSH= HIMMEL_VMS_JSON= HOME="$WORK/hosthome" PATH="$WORK/bin:$PATH" 2>&1); rc=$?
pinned_ssh_check() {
    local line; line=$(grep '^ssh ' "$LOG") && [ "$rc" -eq 0 ] \
      && grep -qF -e "-o UserKnownHostsFile=$WORK/hosthome/.himmel/vm/known_hosts/ubuntu_new -o StrictHostKeyChecking=accept-new " <<<"$line" \
      && ! grep -qF -e "StrictHostKeyChecking=no" <<<"$line" && ! grep -qF -e "/dev/null -o" <<<"$line"
}
check "O16 the ssh that carries the key pins the VM's own known_hosts (accept-new), never StrictHostKeyChecking=no or /dev/null" pinned_ssh_check

echo "== usage =="
ARGS=(); fresh; out=$(vm_maintain 2>&1); rc=$?
check "U1 no verb exits 2 with the usage line" bash -c '[ "$1" -eq 2 ] && grep -q "usage: vm-maintain.sh" <<<"$2"' _ "$rc" "$out"
ARGS=(run 'bad;vm'); out=$(vm_maintain 2>&1); rc=$?
check "U2 a vm name with shell metacharacters exits 2 before any call" bash -c '[ "$1" -eq 2 ] && [ ! -s "$2" ]' _ "$rc" "$LOG"

echo "RESULT: $((CASES - FAILED)) passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
