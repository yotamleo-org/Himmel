#!/usr/bin/env bash
# himmel-bus CLI (T10): `bus send` (stamped from process ancestry), `--doc`
# mirror, `bus gc`, `bus status --unacked` with computed expiry.
#
# A bound identity needs a real `claude`-named ancestor, so the driver below runs
# under a symlink to bash called `claude`, points the registered peer at itself,
# and spawns the CLI as its child. State lives in a throwaway XDG_STATE_HOME.
#
# Usage: bash marketplace/plugins/himmel-bus/tests/test-cli.sh
set -uo pipefail
unset HIMMEL_CONSOLE_LEG HIMMEL_RELEASE_MANAGER HIMMEL_CONSOLE_JUDGE MILESTONE_MESSAGE_OK

HERE="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
BUS="$HERE/bin/bus"
INBOX_SEND="$REPO/scripts/handover/chief-kit/inbox-send.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }
check() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then pass "$label"; else fail "$label"; fi
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/bus-cli.XXXXXX") || exit 1
tmp=$(cd -P "$tmp" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT
export XDG_STATE_HOME="$tmp/state"
mkdir -m 700 "$XDG_STATE_HOME"
export HANDOVER_DIR="$tmp/handovers"
mkdir "$HANDOVER_DIR"
ln -s "$(command -v bash)" "$tmp/claude"

lib() {
  node --input-type=module -e "
    import * as store from '$HERE/lib/store.mjs';
    import * as identity from '$HERE/lib/identity.mjs';
    const root = await store.busRoot();
    $1
  "
}

cat > "$tmp/repoint.mjs" <<EOF
import { readFile, writeFile } from 'node:fs/promises';
import * as store from '$HERE/lib/store.mjs';
const [name, pid, start] = process.argv.slice(2);
const file = (await store.busRoot()) + '/peers/' + name + '.json';
const peer = JSON.parse(await readFile(file, 'utf8'));
await writeFile(file, JSON.stringify({ ...peer, pid: Number(pid), start }) + '\n');
EOF
cat > "$tmp/as.sh" <<'EOF'
name="$1"; shift
start=$(cut -d' ' -f22 "/proc/$$/stat")
node "$REPOINT" "$name" "$$" "$start" || exit 1
"$BUS_CLI" "$@"
EOF
as() { REPOINT="$tmp/repoint.mjs" BUS_CLI="$BUS" "$tmp/claude" "$tmp/as.sh" "$@"; }

HAVE_PROC=1; [ -r /proc/self/stat ] || HAVE_PROC=0
HAVE_FLOCK=1; command -v flock >/dev/null 2>&1 || HAVE_FLOCK=0
NOPROC_WHY='no /proc on this host, identity binding is Linux-only'
NOFLOCK_WHY='no flock binary on this host, the chain lock is Linux-only'
skip_section() { printf '  SKIP  %s: %s\n' "$1" "$2"; }
ago() { local s=$(( $(date +%s) - $1 * 86400 )); date -d "@$s" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$s" +%Y%m%d%H%M.%S; }

"$BUS" register con --role chief
"$BUS" register legA --role worker --chief con
"$BUS" register legB --role worker --chief con
"$BUS" register other --role chief
"$BUS" register otherLeg --role worker --chief other
printf 'rule one\n' > "$tmp/body"

echo "== send: identity and stamping =="
out=$("$BUS" send legA "$tmp/body" 2>&1); rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'identity unbound'; then pass "send from an unbound process is refused"; else fail "send from an unbound process (rc=$rc: $out)"; fi
check "unbound send wrote nothing" test ! -e "$XDG_STATE_HOME/himmel/bus/log/legA.jsonl"

if [ "$HAVE_PROC" = 1 ]; then
out=$(as con send legA "$tmp/body" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "sent #1 to legA" ]; then pass "console sends to its worker"; else fail "console send (rc=$rc: $out)"; fi
rec=$(lib "console.log(JSON.stringify((await store.scan(root, 'legA'))[0]))")
case "$rec" in *'"f":"con"'*'"c":1'*|*'"c":1'*'"f":"con"'*) pass "record is stamped f=con with c=1" ;; *) fail "record stamping: $rec" ;; esac
out=$(as con send otherLeg "$tmp/body" 2>&1); rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'no edge to otherLeg'; then pass "send to another console's worker is refused"; else fail "edge refusal (rc=$rc: $out)"; fi
out=$(as legA send legB "$tmp/body" 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then pass "worker to sibling is refused"; else fail "worker to sibling allowed: $out"; fi
printf 'x%.0s' $(seq 1 1600) > "$tmp/big"
out=$(as con send legA "$tmp/big" 2>&1); rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'needs --summary'; then pass "body over 1500 bytes needs a summary"; else fail "summary rule (rc=$rc: $out)"; fi
out=$(as con send legA "$tmp/big" --summary "big one" 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "body over 1500 bytes with --summary is sent"; else fail "summary send (rc=$rc: $out)"; fi

echo "== send: --re acks =="
as legA send con "$tmp/body" --re 1 >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 0 ] && grep -q '"re"' "$XDG_STATE_HOME/himmel/bus/ack/legA.jsonl" 2>/dev/null; then pass "--re writes an ack row under the acker"; else fail "--re ack (rc=$rc)"; fi
out=$(as legA send con "$tmp/body" --re 9 2>&1); rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'no message #9'; then pass "--re of an unknown message is refused"; else fail "--re unknown (rc=$rc: $out)"; fi

echo "== send --doc: byte-identical to inbox-send.sh --doc =="
mkdir "$tmp/inbox-ref"
for _ in 1 2 3; do
  printf '# worker doc\n\n## Chief Rulings (newest at the bottom)\n- 00:00 old\n\n## Results\n' > "$tmp/doc-bus.md"
  cp "$tmp/doc-bus.md" "$tmp/doc-ref.md"
  printf '%s\0%s\0%s\0' claude -n con > "$tmp/cmdline"
  before=$(date +%H:%M)
  as con send legA "$tmp/body" --doc "$tmp/doc-bus.md" >/dev/null 2>&1; bus_rc=$?
  HANDOVER_DIR="$tmp/inbox-ref" CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$tmp/cmdline" bash "$INBOX_SEND" legA --file "$tmp/body" --doc "$tmp/doc-ref.md" >/dev/null 2>&1
  after=$(date +%H:%M)
  [ "$before" = "$after" ] && break
done
if [ "$bus_rc" -eq 0 ] && cmp -s "$tmp/doc-bus.md" "$tmp/doc-ref.md" && grep -q 'from=con rule one' "$tmp/doc-bus.md"; then pass "--doc mirror is byte-identical to inbox-send.sh --doc"; else fail "--doc mirror differs (rc=$bus_rc)"; diff "$tmp/doc-bus.md" "$tmp/doc-ref.md"; fi
check "--doc adds the ruling once under the existing Chief Rulings section" awk '
  /^## / { in_rulings = 0 }
  /^## Chief Rulings \(newest at the bottom\)$/ { in_rulings = 1; headings++ }
  /^- 00:00 old$/ && in_rulings { old_rows++ }
  / from=con rule one$/ { rows++; if (in_rulings && old_rows == 1) placed++ }
  END { exit !(headings == 1 && old_rows == 1 && rows == 1 && placed == 1) }
' "$tmp/doc-bus.md"
check "--doc leaves no inbox file in the real handover root" test -z "$(ls -A "$HANDOVER_DIR")"
n0=$(lib "console.log((await store.scan(root, 'legA')).length)")
out=$(as con send legA "$tmp/body" --doc "$tmp/no-such-doc.md" 2>&1); rc=$?
n=$(lib "console.log((await store.scan(root, 'legA')).length)")
if [ "$rc" -ne 0 ] && [ "$n" = "$n0" ]; then pass "a missing --doc refuses before anything is sent"; else fail "missing --doc (rc=$rc, legA log=$n): $out"; fi
else skip_section "send as a bound peer, --re acks, --doc mirror" "$NOPROC_WHY"; fi

if [ "$HAVE_FLOCK" = 1 ]; then
echo "== gc =="
lib "
  const b = 'y'.repeat(1400);
  for (let i = 0; i < 400; i++) await store.append(root, 'legB', { i: 'r' + i, t: Date.now(), f: 'con', r: 'legB', b, c: 1 });
"
seg0=$(find "$XDG_STATE_HOME/himmel/bus/log" -name 'legB.0.jsonl.*' | head -1)
if [ -n "$seg0" ]; then pass "setup: legB log rotated into a closed segment"; else fail "setup: no closed segment"; fi
touch -t "$(ago 31)" "$XDG_STATE_HOME"/himmel/bus/log/legB.*.jsonl.*
out=$("$BUS" gc 2>&1)
if [ -e "$seg0" ] && printf '%s' "$out" | grep -q 'kept legB.0 (undelivered)'; then pass "gc keeps an aged segment the cursor has not passed"; else fail "gc undelivered: $out"; fi
lib "const r = await store.read(root, 'legB'); await store.commit(root, 'legB', r.next);"
touch -t "$(ago 29)" "$seg0"
out=$("$BUS" gc 2>&1)
if [ -e "$seg0" ] && ! printf '%s' "$out" | grep -q 'would remove legB.0'; then pass "gc keeps a delivered segment younger than 30 days"; else fail "gc removed a 29-day segment: $out"; fi
touch -t "$(ago 31)" "$seg0"
out=$("$BUS" gc 2>&1)
if [ -e "$seg0" ] && printf '%s' "$out" | grep -q 'would remove legB.0' && printf '%s' "$out" | grep -q 'scan must survive a removed segment' && ! printf '%s' "$out" | grep -qE 'HIMMEL-[0-9]+'; then pass "gc is report-only: names a delivered 31-day segment and the reason without internal ticket ids, deletes nothing"; else fail "gc delivered: $out"; fi
lib "
  for (let i = 0; i < 400; i++) await store.append(root, 'otherLeg', { i: 'h' + i, t: Date.now(), f: 'other', r: 'otherLeg', b: 'z'.repeat(1400) });
"
touch -t "$(ago 31)" "$XDG_STATE_HOME"/himmel/bus/log/otherLeg.*.jsonl.*
printf '{"k":1,"off":0,"n":99,"h":"%064d","halted":5}\n' 0 > "$XDG_STATE_HOME/himmel/bus/cur/otherLeg"
out=$("$BUS" gc 2>&1)
if printf '%s' "$out" | grep -q 'kept otherLeg.0 (halted)' && ls "$XDG_STATE_HOME"/himmel/bus/log/otherLeg.0.jsonl.* >/dev/null 2>&1; then pass "gc keeps and reports a halted log"; else fail "gc halted: $out"; fi

before=$(lib "console.log((await store.scan(root, 'legB')).length)")
rm -f "$seg0"
after=$(lib "console.log((await store.scan(root, 'legB')).length)")
if [ "$before" -gt 0 ] && [ "$after" = 0 ]; then pass "known break: scan of a log with a removed segment is empty ($before to $after), so gc stays report-only"; else fail "scan break not reproduced (before=$before after=$after)"; fi
else skip_section "gc and the removed-segment scan break" "$NOFLOCK_WHY"; fi

if [ "$HAVE_PROC" = 1 ]; then
echo "== status --unacked =="
lib "
  const t = Date.now();
  const mk = (i, age, extra = {}) => ({ i, t: t - age, f: 'con', r: 'legA', b: 'ruling', ...extra });
  await store.append(root, 'legA', mk('old-unacked', 5 * 3600e3, { c: 1 }));
  await store.append(root, 'legA', mk('old-acked', 5 * 3600e3, { c: 1 }));
  await store.append(root, 'legA', mk('fresh-unacked', 60e3, { c: 1 }));
  await store.append(root, 'legA', mk('old-plain', 5 * 3600e3));
"
printf '{"i":"old-acked","re":"x","t":1}\n' >> "$XDG_STATE_HOME/himmel/bus/ack/legA.jsonl"
out=$(as con status --unacked 2>&1)
state_of() { printf '%s\n' "$out" | grep -F "$1" | awk '{print $NF}'; }
[ "$(state_of old-unacked)" = expired ] && ok=1 || ok=0
if [ "$ok" = 1 ]; then pass "an aged unacked ruling prints expired"; else fail "expired: $out"; fi
if [ "$(state_of fresh-unacked)" = unacked ]; then pass "a fresh unacked ruling prints unacked"; else fail "unacked: $out"; fi
if [ -z "$(state_of old-acked)" ]; then pass "--unacked omits an acked ruling"; else fail "--unacked listed an acked ruling: $out"; fi
if [ -z "$(state_of old-plain)" ]; then pass "expiry applies to c=1 rulings only"; else fail "a c=0 record was listed: $out"; fi
out=$(as con status 2>&1)
if [ "$(state_of old-acked)" = acked ]; then pass "status without --unacked lists acked rulings"; else fail "status all: $out"; fi
out=$(as legA status --unacked --for other 2>&1)
if [ -z "$(state_of old-unacked)" ]; then pass "--for <console> filters to that sender"; else fail "--for filtered nothing: $out"; fi
out=$("$BUS" status --unacked 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then pass "status --unacked from an unbound process is refused"; else fail "unbound status listed: $out"; fi
out=$("$BUS" status legA 2>&1)
case "$out" in live|gone) pass "bus status <name> keeps its live/gone meaning" ;; *) fail "status name: $out" ;; esac

echo "== wait =="
"$BUS" register waiter --role worker --chief con >/dev/null 2>&1
t0=$(date +%s)
out=$(as waiter wait --timeout 1 2>&1); rc=$?
t1=$(date +%s)
if [ "$rc" -eq 3 ] && [ $((t1 - t0)) -le 5 ]; then pass "wait on an empty inbox times out with exit 3"; else fail "wait timeout (rc=$rc, $((t1 - t0))s): $out"; fi
printf 'wake up rule\n' > "$tmp/wbody"
as con send waiter "$tmp/wbody" >/dev/null 2>&1
out=$(as waiter wait --timeout 5 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = '{"event":"bus-wake"}' ] && [ ! -e "$XDG_STATE_HOME/himmel/bus/cur/waiter" ]; then pass "wait prints only the wake line and leaves the cursor"; else fail "wait wake line (rc=$rc): $out"; fi
out=$(as waiter wait --timeout 5 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = '{"event":"bus-wake"}' ]; then pass "a second wake while unmarked"; else fail "second wake (rc=$rc): $out"; fi
lib "await store.markRead(root, 'waiter', 1);" >/dev/null 2>&1 && marked=1 || marked=0
out=$(as waiter wait --timeout 1 2>&1); rc=$?
if [ "$marked" = 1 ] && [ "$rc" -eq 3 ]; then pass "wait times out after a mark"; else fail "wait after a mark (rc=$rc): $out"; fi
( sleep 1; as con send waiter "$tmp/wbody" >/dev/null 2>&1 ) &
t0=$(date +%s)
out=$(as waiter wait --timeout 20 2>&1); rc=$?
t1=$(date +%s)
wait
if [ "$rc" -eq 0 ] && [ $((t1 - t0)) -le 10 ] && [ "$out" = '{"event":"bus-wake"}' ]; then pass "wait blocks, then wakes on a later send"; else fail "wait wake (rc=$rc, $((t1 - t0))s): $out"; fi
out=$("$BUS" wait --timeout 1 2>&1); rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ] && grep -q 'identity unbound' <<< "$out"; then pass "wait from an unbound process is refused, not a timeout"; else fail "unbound wait (rc=$rc): $out"; fi
out=$(as waiter wait --timeout abc 2>&1); rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ] && grep -q 'positive number of seconds' <<< "$out"; then pass "wait refuses a non-numeric --timeout"; else fail "bad timeout (rc=$rc): $out"; fi
out=$(as waiter wait --timeout 99999999999999999999999999 2>&1); rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ] && grep -q 'at most 86400 seconds' <<< "$out"; then pass "wait refuses a --timeout beyond the cap"; else fail "huge timeout (rc=$rc): $out"; fi

echo "== succession adopt + unread =="
"$BUS" register con2 --role chief --predecessor con >/dev/null 2>&1
printf 'your console is now con2\n' > "$tmp/relay"
as con send legA "$tmp/relay" >/dev/null 2>&1
out=$(as con2 send legA "$tmp/body" 2>&1); rc=$?
if [ "$rc" -ne 0 ] && grep -q 'no edge to legA' <<< "$out"; then pass "without adopt the successor has no edge to the worker"; else fail "pre-adopt send (rc=$rc): $out"; fi
out=$(as legA adopt con2 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "adopted: legA chief con -> con2" ]; then pass "adopt after a relay prints what it did"; else fail "adopt (rc=$rc): $out"; fi
out=$(as con2 send legA "$tmp/body" 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "after adopt the successor can send to the worker"; else fail "post-adopt send (rc=$rc): $out"; fi
"$BUS" register con3 --role chief --predecessor con2 >/dev/null 2>&1
out=$(as legA succeed con3 2>&1); rc=$?
if [ "$rc" -ne 0 ] && grep -q 'legA is not a chief' <<< "$out"; then pass "succeed from a worker is refused"; else fail "worker succeed (rc=$rc): $out"; fi
out=$(as con succeed con3 2>&1); rc=$?
if [ "$rc" -ne 0 ] && grep -q 'con3 does not succeed con' <<< "$out"; then pass "succeed names only the caller's own successor"; else fail "wrong-predecessor succeed (rc=$rc): $out"; fi
out=$(as con2 succeed con3 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "stamped: con2 successor con3" ]; then pass "a console stamps its registered successor"; else fail "succeed (rc=$rc): $out"; fi
out=$(as legA peers 2>&1)
if grep -q '^con2\b' <<< "$out" && ! grep -q '^con\b' <<< "$out"; then pass "the worker's peers lists the successor, not the predecessor"; else fail "peers: $out"; fi
if grep -qx 'con2 (gone)' <<< "$out"; then pass "peers marks a peer whose process is gone"; else fail "gone peer not marked: $out"; fi
"$BUS" register legL --role worker --chief con2 >/dev/null 2>&1
sleep 60 & live_pid=$!
node "$tmp/repoint.mjs" legL "$live_pid" "$(cut -d' ' -f22 "/proc/$live_pid/stat")"
out=$(as con2 peers 2>&1)
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
if grep -qx 'legA (gone)' <<< "$out"; then pass "the successor's peers lists the worker"; else fail "successor peers: $out"; fi
if grep -qx legL <<< "$out"; then pass "peers prints a live peer bare"; else fail "live peer: $out"; fi
"$BUS" register legU --role worker --chief con2 >/dev/null 2>&1
if grep -qx 'legU (unbound)' <<< "$(as con2 peers 2>&1)"; then pass "peers marks a registered, never-bound peer"; else fail "unbound peer not marked"; fi
else skip_section "status --unacked, wait, succession adopt" "$NOPROC_WHY"; fi
"$BUS" register idler --role worker --chief con >/dev/null 2>&1
if [ "$HAVE_PROC" = 1 ]; then
as con send idler "$tmp/wbody" >/dev/null 2>&1; as con send idler "$tmp/wbody" >/dev/null 2>&1
if [ "$("$BUS" unread idler 2>&1)" = 1 ]; then pass "unread flags undelivered records without consuming them"; else fail "unread: $("$BUS" unread idler 2>&1)"; fi
if [ "$("$BUS" unread idler 2>&1)" = 1 ]; then pass "unread is read-only"; else fail "unread consumed"; fi
if [ "$("$BUS" tip idler 2>&1)" = 2 ]; then pass "tip prints the newest record number"; else fail "tip: $("$BUS" tip idler 2>&1)"; fi
as con send idler "$tmp/wbody" >/dev/null 2>&1
if [ "$("$BUS" tip idler 2>&1)" = 3 ] && [ "$("$BUS" unread idler 2>&1)" = 1 ]; then pass "a third message moves tip while unread stays the flag 1"; else fail "tip after a third message: $("$BUS" tip idler 2>&1) / unread $("$BUS" unread idler 2>&1)"; fi
if [ "$("$BUS" tip nobody-here 2>&1)" = 0 ]; then pass "tip of a log with no records is 0"; else fail "tip of an empty log: $("$BUS" tip nobody-here 2>&1)"; fi
before=$("$BUS" unread idler 2>&1)
lib "for (const n of [1, 2, 3]) await store.markRead(root, 'idler', n);"
after=$("$BUS" unread idler 2>&1)
if [ "$before" = 1 ] && [ "$after" = 0 ]; then pass "unread 1 then 0 across a mark"; else fail "unread across a mark: $before then $after"; fi
else skip_section "unread of undelivered records" "$NOPROC_WHY"; fi
if [ "$HAVE_FLOCK" = 1 ]; then
curdir=$(find "$XDG_STATE_HOME" -type d -name cur | head -1)
printf 'not json' > "$curdir/idler"; chmod 600 "$curdir/idler"
out=$("$BUS" unread idler 2>&1)
if [ "$out" = 1 ] && [ "$(cat "$curdir/idler")" = 'not json' ]; then pass "unread leaves a corrupt cursor for the hook to halt with its notice"; else fail "unread on a corrupt cursor: $out / $(cat "$curdir/idler")"; fi
else skip_section "unread on a corrupt cursor" "$NOFLOCK_WHY"; fi

echo "== a log broken at #1 =="
if [ "$HAVE_PROC" = 1 ] && [ "$HAVE_FLOCK" = 1 ]; then
for brk in brkU brkW; do
  "$BUS" register "$brk" --role worker --chief con >/dev/null 2>&1
  lib "await store.append(root, '$brk', { i: 'b1', t: Date.now(), f: 'con', r: '$brk', b: 'hello', c: 1 });"
  lib "const fs = await import('node:fs/promises'); const file = root + '/log/$brk.jsonl'; await fs.writeFile(file, (await fs.readFile(file, 'utf8')).replace('hello', 'jello'));"
done
out=$("$BUS" unread brkU 2>&1)
if [ "$out" = 1 ] && [ ! -e "$XDG_STATE_HOME/himmel/bus/cur/brkU" ]; then pass "unread on a log broken at #1"; else fail "unread on a log broken at #1: $out"; fi
out=$(as brkW wait --timeout 3 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = '{"event":"bus-wake"}' ] && [ ! -e "$XDG_STATE_HOME/himmel/bus/cur/brkW" ]; then pass "wait on a log broken at #1"; else fail "wait on a log broken at #1 (rc=$rc): $out"; fi
else skip_section "a log broken at #1" "$NOPROC_WHY $NOFLOCK_WHY"; fi

echo "== send to a chief that stamped its successor =="
if [ "$HAVE_PROC" = 1 ] && [ "$HAVE_FLOCK" = 1 ]; then
"$BUS" register cR --role chief >/dev/null 2>&1
"$BUS" register legR --role worker --chief cR >/dev/null 2>&1
"$BUS" register cR2 --role chief --predecessor cR >/dev/null 2>&1
as cR succeed cR2 >/dev/null 2>&1
printf "FINDING late, token \`FU-N1-0000aaaa\` as sent\n" > "$tmp/late"
out=$(as legR send cR "$tmp/late" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "sent #1 to cR" ]; then pass "a successor not yet live leaves the record with the predecessor"; else fail "unbound successor (rc=$rc): $out"; fi
sleep 60 & live_pid=$!
node "$tmp/repoint.mjs" cR2 "$live_pid" "$(cut -d' ' -f22 "/proc/$live_pid/stat")"
out=$(as legR send cR "$tmp/late" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "sent #1 to cR2 (for cR)" ]; then pass "a late record for the predecessor reaches its live successor"; else fail "redirect (rc=$rc): $out"; fi
if [ "$("$BUS" tip cR 2>&1)" = 1 ]; then pass "the predecessor's log gains nothing, so it takes no turn"; else fail "predecessor tip: $("$BUS" tip cR 2>&1)"; fi
got=$(GOT_FILE="$tmp/got" lib "const r = (await store.scan(root, 'cR2')).at(-1); if (r) await (await import('node:fs/promises')).writeFile(process.env.GOT_FILE, r.b); process.stdout.write(r ? r.f + ' ' + r.r : '(no record)');")
if [ "$got" = "legR cR2" ] && cmp -s "$tmp/late" "$tmp/got"; then pass "the redirected record keeps its sender and its body byte for byte, token included"; else fail "redirected record: $got"; fi
out=$(as cR2 send cR "$tmp/late" 2>&1); rc=$?
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
if [ "$rc" -eq 0 ] && [ "$out" = "sent #2 to cR" ]; then pass "a chief's record to its predecessor is never redirected"; else fail "chief to predecessor (rc=$rc): $out"; fi
elif [ "$HAVE_PROC" = 1 ]; then skip_section "send redirect along a successor stamp" "$NOFLOCK_WHY"
else skip_section "send redirect along a successor stamp" "$NOPROC_WHY"; fi

echo "== a worker's milestone is a bullet, never a message =="
if [ "$HAVE_PROC" = 1 ] && [ "$HAVE_FLOCK" = 1 ]; then
"$BUS" register mC --role chief >/dev/null 2>&1
"$BUS" register mW --role worker --chief mC >/dev/null 2>&1
"$BUS" register mW2 --role worker --chief mC >/dev/null 2>&1
APPEND_SH='scripts/handover/chief-kit/append-results.sh'
msend() { local from="$1" to="$2" file="$3" kv; shift 3; ( for kv in "$@"; do export "${kv?}"; done; as "$from" send "$to" "$file" 2>&1 ); }
refused() {
  local label="$1" file="$2" t0 t1 out rc; shift 2
  t0=$("$BUS" tip mC 2>&1); out=$(msend mW mC "$file" "$@"); rc=$?; t1=$("$BUS" tip mC 2>&1)
  if [ "$rc" -eq 1 ] && grep -qF "$APPEND_SH" <<< "$out" && ! grep -q MILESTONE_MESSAGE_OK <<< "$out" &&[ "$t0" = "$t1" ]; then pass "$label"; else fail "$label (rc=$rc, tip $t0 -> $t1): $out"; fi
}
sent() {
  local label="$1" file="$2" t0 t1 out rc; shift 2
  t0=$("$BUS" tip mC 2>&1); out=$(msend mW mC "$file" "$@"); rc=$?; t1=$("$BUS" tip mC 2>&1)
  if [ "$rc" -eq 0 ] && [ "$t1" = $((t0 + 1)) ]; then pass "$label"; else fail "$label (rc=$rc, tip $t0 -> $t1): $out"; fi
}
printf 'READY 5929 abc GREEN\n' > "$tmp/m-quoted"
m=READY; printf '%s 5929 abc GREEN\n' "$m" > "$tmp/m-expanded"
printf 'FINDING a question\n' > "$tmp/m-finding"
printf 'READY-TO-SIGN spec=x\n' > "$tmp/m-sign"
printf 'READY v1.1.3 abc TAG-READY /p/doc.md\n' > "$tmp/m-rm"
printf 'LIVE — started\n' > "$tmp/m-live"
refused "C1 a worker's quoted READY body is refused" "$tmp/m-quoted" HIMMEL_CONSOLE_LEG=1
refused "C2 a worker's expanded READY body is refused" "$tmp/m-expanded" HIMMEL_CONSOLE_LEG=1
refused "C3 control: worker READY refused" "$tmp/m-quoted" HIMMEL_CONSOLE_LEG=1
out=$(msend mC mW "$tmp/m-quoted"); rc=$?
if [ "$rc" -eq 0 ]; then pass "C3 a chief (marker unset) sends the same body"; else fail "C3 (rc=$rc): $out"; fi
refused "C4 control: worker READY refused" "$tmp/m-quoted" HIMMEL_CONSOLE_LEG=1
sent "C4 a worker's FINDING is sent" "$tmp/m-finding" HIMMEL_CONSOLE_LEG=1
refused "C5 control: worker READY refused" "$tmp/m-quoted" HIMMEL_CONSOLE_LEG=1
sent "C5 the off switch lets a worker's READY through" "$tmp/m-quoted" HIMMEL_CONSOLE_LEG=1 MILESTONE_MESSAGE_OK=1
refused "C6 control: worker READY refused" "$tmp/m-quoted" HIMMEL_CONSOLE_LEG=1
sent "C6 READY-TO-SIGN is sent" "$tmp/m-sign" HIMMEL_CONSOLE_LEG=1
refused "C7 control: worker READY refused" "$tmp/m-quoted" HIMMEL_CONSOLE_LEG=1
sent "C7 a release manager's READY is sent" "$tmp/m-rm" HIMMEL_CONSOLE_LEG=1 HIMMEL_RELEASE_MANAGER=1
sent "C7 a judge's LIVE is sent" "$tmp/m-live" HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_JUDGE=1
refused "C7 a judge's READY is refused" "$tmp/m-quoted" HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_JUDGE=1
printf 'rule\n' > "$tmp/m-rule"
out=$(as mC send mW2 "$tmp/m-rule" 2>&1); seed_rc=$?
[ "$seed_rc" -eq 0 ] || fail "C8 setup: the seed send failed (rc=$seed_rc): $out"
ackfile="$XDG_STATE_HOME/himmel/bus/ack/mW2.jsonl"
ackhash() { cat "$ackfile" 2>/dev/null | cksum; }
a0=$(ackhash); t0=$("$BUS" tip mC 2>&1)
out=$( export HIMMEL_CONSOLE_LEG=1; as mW2 send mC "$tmp/m-quoted" --re 1 2>&1 ); rc=$?
a1=$(ackhash); t1=$("$BUS" tip mC 2>&1)
if [ "$rc" -eq 1 ] && grep -qF "$APPEND_SH" <<< "$out" && [ "$t0" = "$t1" ] && [ "$a0" = "$a1" ] && ! grep -q '"re"' "$ackfile" 2>/dev/null; then pass "C8 a refused --re reply writes neither a record nor an ack"; else fail "C8 (rc=$rc, tip $t0 -> $t1, ack $a0 -> $a1): $out"; fi
else skip_section "the milestone refusal" "$NOPROC_WHY $NOFLOCK_WHY"; fi

echo "== agy-chief: the chief-only verb =="
if [ "$HAVE_PROC" = 1 ] && command -v setsid >/dev/null 2>&1; then
AGYT="$tmp/agy-chain"
CHIEF_HEX=1a5045050284d6c5bb3f3e1d80827a0b8b7183357b6a28544549bb59804fdbae
mkdir -p "$AGYT/bin" "$AGYT/home/$CHIEF_HEX"
cp "$(command -v bash)" "$AGYT/bin/agy"
cp "$(command -v bash)" "$AGYT/bin/t3code"
chief_chain() {
  local n=0
  rm -f "$AGYT/rc" "$AGYT/out"
  # shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
  setsid -f "$AGYT/bin/t3code" -c 'HIMMEL_CONSOLE=1 "$1" -c "$2; echo \$? > \"$3\"" agy --gemini-dir "$4"; :' \
    t3code "$AGYT/bin/agy" "{ $1; } > \"$AGYT/out\" 2>&1" "$AGYT/rc" "$AGYT/home/$CHIEF_HEX" </dev/null >/dev/null 2>&1
  while [ ! -s "$AGYT/rc" ] && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n + 1)); done
  cat "$AGYT/out" 2>/dev/null
}
chief_hold() {
  local n=0
  rm -f "$AGYT/rc" "$AGYT/out" "$AGYT/ready" "$AGYT/pid"
  # shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
  setsid -f "$AGYT/bin/t3code" -c 'HIMMEL_CONSOLE=1 "$1" -c "$2; echo \$? > \"$3\"" agy --gemini-dir "$4"; :' \
    t3code "$AGYT/bin/agy" "{ $1; echo \$\$ > \"$AGYT/pid\"; echo done > \"$AGYT/ready\"; sleep 25; } > \"$AGYT/out\" 2>&1" "$AGYT/rc" "$AGYT/home/$CHIEF_HEX" </dev/null >/dev/null 2>&1
  while [ ! -s "$AGYT/ready" ] && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n + 1)); done
}
peer_file() { printf '%s' "$XDG_STATE_HOME/himmel/bus/peers/$1.json"; }
mkpeer() {
  lib "await identity.register(root, '$1', { role: 'chief' }); const fs = await import('node:fs/promises'); const f = root + '/peers/$1.json'; const p = JSON.parse(await fs.readFile(f, 'utf8')); await fs.writeFile(f, JSON.stringify({ ...p, ...$2 }) + '\n');"
}
[ "$(chief_chain ". '$REPO/scripts/lib/go-gate.sh'; agy_lane_role; :")" = chief ] || { echo "FAIL: calibration: the detached chief chain does not print chief"; exit 1; }

out=$("$BUS" agy-chief neon-x 2>&1); rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$(peer_file neon-x)" ]; then pass "agy-chief outside a chief tree is refused and registers nothing"; else fail "agy-chief outside a chief tree (rc=$rc: $out)"; fi

for bad in neon-register NEON-Bind; do
  out=$(chief_chain "\"$BUS\" agy-chief $bad; echo rc=\$?")
  if grep -q 'rc=[1-9]' <<<"$out" && grep -qF 'cannot hold register or bind' <<<"$out" && [ ! -e "$(peer_file "$bad")" ]; then pass "agy-chief refuses the name $bad"; else fail "agy-chief name $bad (out: $out)"; fi
done

out=$(chief_chain "\"$BUS\" agy-chief neon-2; echo rc1=\$?; \"$BUS\" agy-chief neon-2b; echo rc2=\$?")
if grep -q 'rc1=0' <<<"$out" && grep -q 'rc2=[1-9]' <<<"$out" && [ ! -e "$(peer_file neon-2b)" ]; then pass "agy-chief registers once; a second one from the same tree is refused"; else fail "agy-chief once per tree (out: $out)"; fi
rec=$(lib "console.log(JSON.stringify((await identity.loadPeers(root))['neon-2']))")
case "$rec" in *'"harness":"agy"'*) pass "agy-chief records harness agy on the peer" ;; *) fail "harness stamp: $rec" ;; esac
case "$rec" in *'"role":"chief"'*'"pid":'*|*'"pid":'*'"role":"chief"'*) pass "agy-chief registers role chief and binds the agy pid" ;; *) fail "chief role and pid: $rec" ;; esac

PAST_ST="$(cut -d' ' -f22 "/proc/$$/stat")"
mkpeer predDead '{"harness":"agy","pid":999999991,"start":"1"}'
mkpeer predLive "{\"harness\":\"agy\",\"pid\":$$,\"start\":\"$PAST_ST\"}"
mkpeer predClaude '{"pid":999999992,"start":"1"}'
mkpeer predDone '{"harness":"agy","pid":999999993,"start":"1","successor":"someone"}'
"$BUS" register wkOld --role worker --chief predDead
"$BUS" register wkNotChief --role worker --chief con
i=0
for pair in 'predLive:is still live' 'wkNotChief:is not a chief' 'predClaude:was not registered by agy-chief' 'predDone:already stamped'; do
  i=$((i + 1))
  pred=${pair%%:*}
  out=$(chief_chain "\"$BUS\" agy-chief neon-p$i --predecessor $pred 2>&1; echo rc=\$?")
  if grep -q 'rc=[1-9]' <<<"$out" && grep -qF -- "$pred ${pair#*:}" <<<"$out" && [ ! -e "$(peer_file "neon-p$i")" ]; then pass "agy-chief --predecessor $pred is refused"; else fail "agy-chief --predecessor $pred (out: $out)"; fi
done

chief_hold "\"$BUS\" agy-chief neon-3 --predecessor predDead; echo rc=\$? > \"$AGYT/pred-rc\""
if [ "$(cat "$AGYT/pred-rc" 2>/dev/null)" = "rc=0" ]; then pass "agy-chief --predecessor accepts a dead agy chief with no successor"; else fail "agy-chief --predecessor predDead (rc: $(cat "$AGYT/pred-rc" 2>/dev/null); out: $(cat "$AGYT/out" 2>/dev/null))"; fi
rec=$(lib "console.log(JSON.stringify((await identity.loadPeers(root))['predDead']))")
case "$rec" in *'"successor":"neon-3"'*) pass "--predecessor stamps the old chief's successor" ;; *) fail "successor stamp: $rec" ;; esac
tgt=$(lib "console.log(await identity.deliveryTarget(root, await identity.loadPeers(root), 'wkOld', 'predDead'))")
if [ "$tgt" = neon-3 ]; then pass "a send to the old agy chief is delivered to the new name"; else fail "delivery target: $tgt"; fi
[ ! -s "$AGYT/pid" ] || kill "$(cat "$AGYT/pid")" 2>/dev/null
else skip_section "agy-chief" "$NOPROC_WHY or no setsid"; fi

[ "$failures" -eq 0 ] || { echo "FAILED: $failures"; exit 1; }
echo "all passed"
