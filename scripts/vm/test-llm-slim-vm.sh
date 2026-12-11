#!/usr/bin/env bash
# test-llm-slim-vm.sh - hermetic coverage for scripts/vm/llm-slim-vm.sh.
# Promise: the guest gets only a run token, and a run whose VM disk holds the key or token, or whose disk scan sees nothing, fails.
# shellcheck disable=SC2016
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/vm/llm-slim-vm.sh"
# shellcheck source=../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh" || exit 1
WORK="$(tmpdir)" || exit 1
STUB_PID=""
trap '[ -z "$STUB_PID" ] || kill "$STUB_PID" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/home" "$WORK/locks"

FAKE="sk-or-v1-VMTESTVMTESTVMTEST0123456789"
FAILED=0
CASES=0
check() {
    local label="$1"; shift
    CASES=$((CASES + 1))
    if "$@"; then echo "PASS $label"; else echo "FAIL $label"; FAILED=$((FAILED + 1)); fi
}
rc_is() { [ "$rc" -eq "$1" ]; }

[ -f "$SCRIPT" ] || { echo "FAIL $SCRIPT not found"; exit 1; }
command -v flock >/dev/null 2>&1 || { echo "SKIP: no flock; the VirtualBox entrypoint is linux-only"; exit 0; }

cat > "$WORK/stub.js" <<'JS'
const http = require("http"), fs = require("fs");
http.createServer((req, res) => {
  const send = (obj) => { res.writeHead(200, { "Content-Type": "application/json" }); res.end(JSON.stringify(obj)); };
  req.resume();
  req.on("end", () => {
    if (req.url === "/credits") return send({ data: { total_credits: 50, total_usage: 0 } });
    if (req.url === "/key") return send({ data: { limit_remaining: 40 } });
    send({ choices: [{ message: { content: '{"status":"ok","count":3}' } }], usage: { prompt_tokens: 40, completion_tokens: 12, cost: 0.0001 } });
  });
}).listen(0, "127.0.0.1", function () { fs.writeFileSync(process.argv[2], String(this.address().port)); });
JS
node "$WORK/stub.js" "$WORK/port" &
STUB_PID=$!
i=0; while [ ! -s "$WORK/port" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done

cat > "$WORK/secrets-stub" <<'STUB'
#!/usr/bin/env bash
while [ "$1" != "--" ]; do shift; done
shift
export OPENROUTER_TEST_API_KEY="$STUB_KEY"
exec "$@"
STUB

cat > "$WORK/bin/VBoxManage" <<'STUB'
#!/usr/bin/env bash
echo "vbox $*" >> "$T/calls"
case "$1 ${2:-}" in
    "list runningvms") [ -z "${STUB_RUNNING:-}" ] || echo "\"$STUB_RUNNING\" {0}" ;;
    showvminfo*) echo "CfgFile=\"$T/vm/guest.vbox\"" ;;
esac
STUB

cat > "$WORK/bin/vmpython" <<'STUB'
#!/usr/bin/env bash
case "$2" in
    *restore_snapshot*) echo "restore ${*: -2}" >> "$T/calls" ;;
    *power_off*)
        [ -n "${STUB_NOFLUSH:-}" ] || find "$T/guest" -type f -exec cat {} + > "$T/vm/disk.vdi" ;;
    *get_forwards*) echo 2231 ;;
esac
exit 0
STUB

cat > "$WORK/bin/ssh" <<'STUB'
#!/usr/bin/env bash
echo "ssh $*" >> "$T/ssh.log"
cmd="${*: -1}"
guest() { env -i PATH="$PATH" HOME="$T/guest" bash -c "cd \"\$HOME\" && $cmd"; }
case "$cmd" in
    *"command -v rsync"*) exit 1 ;;
    *HIMMEL_SLIM_PROXY_TOKEN*)
        tok="$(cat)"
        printf '%s\n' "$tok" > "$T/token"
        printf '%s\n' "$tok" | guest
        rc=$?
        [ -z "${STUB_CRASH:-}" ] || { rm -f "$T"/guest/himmel-llm-slim/llm-slim.json; exit 1; }
        [ -z "${STUB_LEAK_TOKEN:-}" ] || printf '%s\n' "$tok" > "$T/guest/leak"
        [ -z "${STUB_LEAK_KEY:-}" ] || printf '%s\n' "$STUB_KEY" > "$T/guest/leak"
        exit "$rc" ;;
    *) guest ;;
esac
STUB

cat > "$WORK/lease" <<'STUB'
#!/usr/bin/env bash
echo "lease $*" >> "$T/calls"
STUB
chmod +x "$WORK/secrets-stub" "$WORK/bin/"* "$WORK/lease"

run() {
    rm -rf "$WORK/guest" "$WORK/vm" "$WORK/verify"
    mkdir -p "$WORK/guest" "$WORK/vm"
    : > "$WORK/calls"; : > "$WORK/ssh.log"; : > "$WORK/token"
    env -u HIMMEL_BILLED_OK -u OPENROUTER_TEST_API_KEY T="$WORK" PATH="$WORK/bin:$PATH" HOME="$WORK/home" \
        STUB_KEY="$FAKE" VBOXMANAGE_PATH="$WORK/bin/VBoxManage" HIMMEL_VM_PYTHON="$WORK/bin/vmpython" \
        HIMMEL_VM_AR_LOCK_DIR="$WORK/locks" HIMMEL_VM_LOCK_DIR="$WORK/locks" HIMMEL_LLM_SLIM_LEASE="$WORK/lease" HIMMEL_VM_AR_RAM_MB=1 \
        HIMMEL_SLIM_SECRETS_BIN="$WORK/secrets-stub" HIMMEL_VERIFY_DIR="$WORK/verify" \
        HIMMEL_SLIM_UPSTREAM="http://127.0.0.1:$(cat "$WORK/port")" \
        "$@" >"$WORK/out" 2>"$WORK/err"
    rc=$?
}
vm_run() { run "$@" bash "$SCRIPT" --billed --family claude --limit 1; }
art() { find "$WORK/verify" -name llm-slim-vm.json | head -n 1; }
residue() { jq -e "$1" "$(art)" >/dev/null; }
calls() { grep -c -- "$1" "$WORK/calls"; }

SCAN="$REPO_ROOT/scripts/vm/llm-slim-residue.mjs"
TOK="CANARY-OR-RUN-0123456789abcdef"
CTL="SLIM-CONTROL-0123456789abcdef"
mkdir -p "$WORK/disk"
{ head -c $((8 * 1024 * 1024 + 20)) /dev/zero; printf %s "$TOK"; head -c 100 /dev/zero; printf %s "$CTL"; } > "$WORK/disk/big.vdi"
run env OPENROUTER_TEST_API_KEY="$FAKE" SLIM_SCAN_TOKEN="$TOK" SLIM_SCAN_CONTROL="$CTL" node "$SCAN" "$WORK/disk"
check "the scanner finds a needle that straddles a read boundary, once" jq -e '.token_hits == 1 and .control_hits == 1 and .key_hits == 0' "$WORK/out"
check "a hit makes the scanner exit 1" rc_is 1
run env OPENROUTER_TEST_API_KEY="$FAKE" node "$SCAN" "$WORK/disk"
check "the scanner refuses to run with a needle missing" rc_is 2

run bash "$SCRIPT" --family claude
check "a run without --billed exits 2" rc_is 2
check "the refused run never touched a VM" [ ! -s "$WORK/calls" ]

vm_run env STUB_RUNNING=himmel-ar-1
check "a running slot VM is refused with exit 3" rc_is 3
check "a running VM is never restored or powered off" [ "$(calls restore)" -eq 0 ]

vm_run env
check "a clean run passes" rc_is 0
[ "$rc" -eq 0 ] || cat "$WORK/err"
check "artifact reports the model pass" residue '.cases_passed == 1 and .cases_failed == 0 and .cost_usd > 0'
check "artifact reports zero key and token hits and a seen control" residue '.residue.key_hits == 0 and .residue.token_hits == 0 and .residue.control_hits > 0'
check "the guest got a run token" grep -q '^CANARY-OR-RUN-' "$WORK/token"
check "the token never appears on an ssh command line" bash -c '! grep -qF CANARY-OR-RUN- "$0"' "$WORK/ssh.log"
check "the key never reaches ssh or the guest" bash -c '! grep -rqF "$0" "$1" "$2"' "$FAKE" "$WORK/ssh.log" "$WORK/guest"
check "the guest reaches the host proxy through ssh -R" grep -qE -- '-R [0-9]+:127\.0\.0\.1:[0-9]+' "$WORK/ssh.log"
check "no key or token in the host artifact or output" bash -c '! grep -qF -e "$0" -e CANARY-OR-RUN- "$1" "$2" "$3"' "$FAKE" "$(art)" "$WORK/out" "$WORK/err"
check "the VM is restored before and after the run" [ "$(calls restore)" -eq 2 ]
check "the temporary snapshot is deleted" [ "$(calls 'snapshot himmel-ar-1 delete llm-slim-')" -eq 1 ]
check "the lease is taken and dropped" [ "$(calls '^lease take himmel-ar-1')$(calls '^lease drop himmel-ar-1')" = 11 ]

vm_run env STUB_LEAK_TOKEN=1
check "a token left on the guest disk fails the run" rc_is 1
check "artifact counts the token hit" residue '.residue.token_hits > 0'
check "a failed scan keeps guest content out of the artifact" residue '(has("cases") | not) and .secret_residue_check == "fail"'
check "a failed scan keeps guest output off the logs" bash -c '! grep -q "openrouter-slim-runner:" "$0"' "$WORK/err"
check "a failed run still deletes the temporary snapshot" [ "$(calls 'snapshot himmel-ar-1 delete llm-slim-')" -eq 1 ]

vm_run env STUB_LEAK_KEY=1
check "a key left on the guest disk fails the run" rc_is 1
check "artifact counts the key hit" residue '.residue.key_hits > 0'

vm_run env STUB_CRASH=1
check "a guest that wrote no artifact still gets its disk scanned and exits non-zero" rc_is 1
check "that run records the scan and no cases" residue '.residue.control_hits > 0 and .secret_residue_check == "pass" and (has("cases") | not)'

run bash "$SCRIPT" --billed --limit ''
check "an empty --limit exits 2 before any VM work" rc_is 2
check "the empty --limit run never touched a VM" [ ! -s "$WORK/calls" ]

vm_run env STUB_NOFLUSH=1
check "a disk scan that cannot see the control marker fails the run" rc_is 4

echo "$((CASES - FAILED))/$CASES passed"
[ "$FAILED" -eq 0 ]
