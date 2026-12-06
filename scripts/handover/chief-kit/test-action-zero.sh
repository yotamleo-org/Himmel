#!/usr/bin/env bash
# test-action-zero.sh — Exercises action-zero.sh: the incoming
# chief's mechanical probes in one command. bank-preflight and himmel-doctor
# are stubbed (ACTION_ZERO_BANK / ACTION_ZERO_DOCTOR). bash 3.2-safe.
#
# ACTION_ZERO overrides the script under test (the RED control).
#
# Run: bash scripts/handover/chief-kit/test-action-zero.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
. "$HERE/../../lib/portable-timeout.sh"
AZ="${ACTION_ZERO:-$HERE/action-zero.sh}"

fails=0
check() {
    if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (want '$2' got '$3')"; fails=$((fails + 1)); fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/action-zero-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT
ROOT="$WORK/root"; mkdir -p "$ROOT"
DOC="$ROOT/DEMO-next-2026-10-08A-chief.md"
echo "# chief" > "$DOC"
printf '#!/usr/bin/env bash\necho "bank ok 12%%"\n' > "$WORK/bank.sh"
printf '#!/usr/bin/env bash\necho "C28 fine"\necho "C29 WARN CHILD_SESSION inherited"\n' > "$WORK/doctor.sh"
export ACTION_ZERO_BANK="$WORK/bank.sh" ACTION_ZERO_DOCTOR="$WORK/doctor.sh"

out="$(bash "$AZ" --doc "$DOC" --root "$ROOT" --prefix NOSUCHPREFIX 2>&1)"
for sec in LOCKS HEAD BANK PROCS C29 LOAD LOCK; do
    check "section $sec present" "1" "$(printf '%s\n' "$out" | grep -cE "^== $sec( |\$)")"
done
check "head sha printed" "1" "$(printf '%s\n' "$out" | grep -cE '^[0-9a-f]{40}$')"
check "bank output shown" "1" "$(printf '%s\n' "$out" | grep -c 'bank ok 12%')"
check "only the C29 line is kept" "0" "$(printf '%s\n' "$out" | grep -c 'C28 fine')"
check "C29 line is shown" "1" "$(printf '%s\n' "$out" | grep -c 'C29 WARN')"
check "no matching procs reads none" "1" "$(printf '%s\n' "$out" | sed -n '/^== PROCS/,/^== C29/p' | grep -c '^none')"
check "without --acquire no lock is taken" "0" "$(printf '%s\n' "$out" | grep -c 'release-token')"
check "no --acquire leaves the lock free" "1" "$(env HANDOVER_DIR="$ROOT" bash "$HERE/../queue-lock.sh" status "$DOC" 2>&1 | grep -ci 'free')"

out2="$(bash "$AZ" --doc "$DOC" --root "$ROOT" --acquire 2>&1)"
check "--acquire on a free lock prints the release token" "1" "$(printf '%s\n' "$out2" | grep -c 'release-token')"
out3="$(bash "$AZ" --doc "$DOC" --root "$ROOT" --acquire 2>&1)"
check "--acquire on a held lock does not take it over" "1" "$(printf '%s\n' "$out3" | grep -c 'NOT ACQUIRED')"
DOCF="$WORK/DEMO-freedom-chief.md"; : > "$DOCF"
env HANDOVER_DIR="$ROOT" bash "$HERE/../queue-lock.sh" acquire "$DOCF" >/dev/null 2>&1
out5="$(bash "$AZ" --doc "$DOCF" --root "$ROOT" --acquire 2>&1)"
check "a held lock with 'free' in its text is not treated as free" "1" "$(printf '%s\n' "$out5" | grep -c 'NOT ACQUIRED')"
printf '#!/usr/bin/env bash\necho "doctor crashed"\nexit 4\n' > "$WORK/doctor-bad.sh"
out4="$(ACTION_ZERO_DOCTOR="$WORK/doctor-bad.sh" bash "$AZ" --doc "$DOC" --root "$ROOT" 2>&1)"
check "a failed doctor reads unavailable, not none" "1" "$(printf '%s\n' "$out4" | sed -n '/^== C29/,/^== LOAD/p' | grep -c '^unavailable')"
# shellcheck disable=SC2016 # the stub script body must keep its $ literal
printf '#!/usr/bin/env bash\necho "$*" > "%s"\nif [ "$1" = "--only" ] && [ "$2" = "C29" ]; then echo "OK   C29-child-session: no claude child-session launchers missing persistence"; fi\n' "$WORK/doctor-args.txt" > "$WORK/doctor-argv.sh"
out7="$(ACTION_ZERO_DOCTOR="$WORK/doctor-argv.sh" bash "$AZ" --doc "$DOC" --root "$ROOT" 2>&1)"
check "the C29 step runs the doctor with --only C29" "--only C29" "$(cat "$WORK/doctor-args.txt" 2>/dev/null)"
check "the C29 row reaches the summary" "1" "$(printf '%s\n' "$out7" | sed -n '/^== C29/,/^== LOAD/p' | grep -c 'OK   C29-child-session')"
check "usage without --root exits 2" "2" "$(bash "$AZ" --doc "$DOC" >/dev/null 2>&1; echo $?)"

_TIMEOUT_BIN="$(bash -c '. "$1" >/dev/null 2>&1; printf %s "$_TIMEOUT_BIN"' _ "$HERE/../../lib/timeout-bin.sh" 2>/dev/null)"
if [ -n "${_TIMEOUT_BIN:-}" ]; then
    printf '#!/usr/bin/env bash\nsleep 30\necho late\n' > "$WORK/hang.sh"
    t0=$SECONDS
    out6="$(ACTION_ZERO_BANK="$WORK/hang.sh" ACTION_ZERO_DOCTOR="$WORK/hang.sh" ACTION_ZERO_BANK_TIMEOUT=1 ACTION_ZERO_DOCTOR_TIMEOUT=1 "$_TIMEOUT_BIN" -k 2 25 bash "$AZ" --doc "$DOC" --root "$ROOT" 2>&1)"
    el=$((SECONDS - t0))
    check "hung probes finish inside the bound" "1" "$([ "$el" -lt 15 ] && echo 1 || echo 0)"
    check "bank hang prints TIMEOUT bank after 1s" "1" "$(printf '%s\n' "$out6" | sed -n '/^== BANK/,/^== PROCS/p' | grep -c '^TIMEOUT bank after 1s$')"
    check "doctor hang prints TIMEOUT doctor after 1s" "1" "$(printf '%s\n' "$out6" | sed -n '/^== C29/,/^== LOAD/p' | grep -c '^TIMEOUT doctor after 1s$')"
    check "sections after a hang still run" "1" "$(printf '%s\n' "$out6" | grep -c '^== LOCK (this document)')"
else
    echo "SKIP: hang rows (no timeout binary)"
fi

LDOC="$ROOT/DEMO-1-N61-a-2026-10-16.md"; : > "$LDOC"
LCON="$ROOT/DEMO-next-2026-10-16A-chief.md"
# shellcheck disable=SC2016  # the backticks are literal span markers
printf '# chief\n\n## Live state\nworkers: `N61:Z-N61-aa:stale-token:7`queue: none\nlast GO: none\n\n## Results\n' > "$LCON"
printf '{"schema": 1, "workers": [{"doc": "%s", "label": "N61", "lane": "native"}]}\n' "$LDOC" > "${LCON%.md}.fleet.json"
env HANDOVER_DIR="$ROOT" bash "$HERE/../queue-lock.sh" acquire "$LDOC" >/dev/null 2>&1
tok="$(env HANDOVER_DIR="$ROOT" bash "$HERE/../queue-lock.sh" status "$LDOC" 2>/dev/null | head -1 | jq -r '.session // empty')"
out8="$(bash "$AZ" --doc "$LCON" --root "$ROOT" 2>&1)"
check "without --render-workers the workers: line is not touched" "1" "$(grep -c 'stale-token' "$LCON")"
check "without --render-workers there is no WORKERS section" "0" "$(printf '%s\n' "$out8" | grep -c '^== WORKERS')"
out9="$(bash "$AZ" --doc "$LCON" --root "$ROOT" --render-workers 2>&1)"
check "--render-workers prints a WORKERS section" "1" "$(printf '%s\n' "$out9" | grep -c '^== WORKERS')"
check "the workers: line now carries the held lock token" "1" "$(grep -c "^workers: \`N61:Z-N61-aa:$tok:7\`" "$LCON")"
check "the nonce was kept, not rewritten" "0" "$(grep -c 'stale-token' "$LCON")"
check "the next field line is intact" "1" "$(grep -c '^last GO: none$' "$LCON")"
rm -f "${LCON%.md}.fleet.json"
out10="$(bash "$AZ" --doc "$LCON" --root "$ROOT" --render-workers 2>&1)"; rc10=$?
check "no fleet manifest: WORKERS says unavailable and the run carries on" "1" "$(printf '%s\n' "$out10" | sed -n '/^== WORKERS/,/^== LOCK/p' | grep -c '^unavailable')"
check "no fleet manifest: the run exits nonzero" "1" "$rc10"
printf 'not json\n' > "${LCON%.md}.fleet.json"
bash "$AZ" --doc "$LCON" --root "$ROOT" --render-workers >/dev/null 2>&1; rc11=$?
check "a render that fails exits nonzero" "1" "$rc11"
rm -f "${LCON%.md}.fleet.json"
printf '{"schema": 1, "workers": [{"doc": "%s", "label": "N61", "lane": "native"}]}\n' "$LDOC" > "${LCON%.md}.fleet.json"
# shellcheck disable=SC2016  # the backticks are literal span markers
printf '# chief\n\n## Live state\nworkers: `N61:Z-N61-aa:stale-token:7`queue: none\n\n## Results\n' > "$LCON"
workers_before="$(grep '^workers: ' "$LCON")"
check "lock held: the fixture has a workers: line" "1" "$([ -n "$workers_before" ] && echo 1 || echo 0)"
env HANDOVER_DIR="$ROOT" bash "$HERE/../queue-lock.sh" acquire "$LCON" >/dev/null 2>&1; acq12=$?
check "lock held: the fixture lock was acquired" "0" "$acq12"
out12="$(bash "$AZ" --doc "$LCON" --root "$ROOT" --render-workers 2>&1)"; rc12=$?
check "lock held: the workers: line is left unchanged" "$workers_before" "$(grep '^workers: ' "$LCON")"
check "lock held: WORKERS says unavailable" "1" "$(printf '%s\n' "$out12" | sed -n '/^== WORKERS/,/^== DOC/p' | grep -c '^unavailable')"
check "lock held: the run exits nonzero" "1" "$rc12"
check "lock held: the wording does not claim another session" "0" "$(printf '%s\n' "$out12" | grep -c 'another session holds')"
rm -f "${LCON%.md}.fleet.json"

DDOC="$ROOT/digest-chief.md"
cat > "$DDOC" <<'DOC'
# chief
**Status:** LIVE

## Live state
head: abc123
workers: `N61:nonce:lock:7`
  `N62:nonce-two:lock-two:8`
queue: held-doc.md
lock: chief-lock

## Open rulings
- [ ] Approve the next slice
  PRIVATE ruling body
- [x] Closed decision
### Choose a lane
PRIVATE heading body
- PRIVATE ruling body list

## Results
PRIVATE result history
DOC
before_digest="$(cat "$DDOC")"
dout="$(bash "$AZ" --doc "$DDOC" --root "$ROOT" 2>&1)"
digest="$(printf '%s\n' "$dout" | awk '/^== DOC$/ {s=1; next} /^== / {s=0} s')"
# shellcheck disable=SC2016  # backticks are literal worker span markers
expected_digest='**Status:** LIVE
head: abc123
workers: `N61:nonce:lock:7` `N62:nonce-two:lock-two:8`
queue: held-doc.md
lock: chief-lock
open rulings: 2
- Approve the next slice
- Choose a lane'
check "DOC digest contains state and open ruling titles only" "$expected_digest" "$digest"
check "DOC digest leaves the supplied document untouched" "$before_digest" "$(cat "$DDOC")"
awk '/^## Results$/ {for (i=1;i<=200;i++) print "- [ ] Decision " i} {print} END {for (i=1;i<=1000;i++) print "PRIVATE history " i}' "$DDOC" > "$ROOT/long-chief.md"
long_out="$(bash "$AZ" --doc "$ROOT/long-chief.md" --root "$ROOT" 2>&1)"
long_digest="$(printf '%s\n' "$long_out" | awk '/^== DOC$/ {s=1; next} /^== / {s=0} s')"
long_lines="$(printf '%s\n' "$long_digest" | wc -l | tr -d ' ')"
case "$long_digest" in *'open rulings: 202'*'additional ruling titles omitted'*) present=1 ;; *) present=0 ;; esac
check "DOC digest remains present and under 60 lines for a long document" 1 "$([ "$present" -eq 1 ] && [ "$long_lines" -lt 60 ] && echo 1 || echo 0)"
missing_out="$(bash "$AZ" --doc "$DOC" --root "$ROOT" 2>&1)"
check "missing Live state prints DOC unavailable and later sections still run" 2 "$(printf '%s\n' "$missing_out" | grep -cE '^DOC unavailable$|^== LOCK \(this document\)$')"

CDOC="$ROOT/plain-chief.md"
# shellcheck disable=SC2016 # literal backticks
printf '# chief\n\n## Live state\nworkers: `N61:nonce:lock:7`\nqueue: none\n\n## Results\n' > "$CDOC"
cdigest="$(bash "$AZ" --doc "$CDOC" --root "$ROOT" 2>&1 | awk '/^== DOC$/ {s=1; next} /^== / {s=0} s')"
check "DOC digest of a chief doc prints no unavailable field" "0" "$(printf '%s\n' "$cdigest" | grep -c 'unavailable')"
check "DOC digest still prints the workers: and queue: lines" "2" "$(printf '%s\n' "$cdigest" | grep -cE '^(workers|queue): ')"

SROOT="$WORK/sweeproot"; mkdir -p "$SROOT/.locks/queue/stale.lock"
touch -t 202001010000 "$SROOT/.locks/queue/stale.lock"
sout="$(bash "$AZ" --doc "$DOC" --root "$SROOT" 2>&1 | sed -n '/^== LOCKS/,/^== HEAD/p')"
check "a flagged sweep lists the lock" "1" "$(printf '%s\n' "$sout" | grep -c 'status=CORRUPT')"
check "a flagged sweep prints no unavailable line" "0" "$(printf '%s\n' "$sout" | grep -c '^unavailable$')"

if [ "$(uname -s)" = Linux ]; then
exec -a "claude --settings /very/long/settings.json --append-system-prompt-file /very/long/brief.md -n DEMOAZ-N1-worker-2026-10-21 --model x" sleep 30 &
fake=$!
pout="$(bash "$AZ" --doc "$DOC" --root "$ROOT" --prefix DEMOAZ 2>&1 | sed -n '/^== PROCS/,/^== C29/p')"
kill "$fake" 2>/dev/null; wait "$fake" 2>/dev/null
check "PROCS prints pid, command and session name" "1" "$(printf '%s\n' "$pout" | grep -cx "$fake claude DEMOAZ-N1-worker-2026-10-21")"
check "PROCS drops the argv" "0" "$(printf '%s\n' "$pout" | grep -c 'settings.json')"
fi

TDOC="$ROOT/token-chief.md"
# shellcheck disable=SC2016 # literal backticks
printf '# chief\n\n   ```text\n   none yet — acquire your own at ACTION ZERO and record it here\n   ```\n\n## Live state\nworkers: none\n' > "$TDOC"
tout="$(bash "$AZ" --doc "$TDOC" --root "$ROOT" --acquire --lock-only 2>&1)"
# shellcheck disable=SC2016 # literal backticks
ttok="$(printf '%s\n' "$tout" | sed -n 's/^release-token: `\(.*\)`$/\1/p')"
check "--lock-only prints the LOCK section alone" "== LOCK (this document)" "$(printf '%s\n' "$tout" | grep '^== ')"
check "--acquire writes the token into the doc" "1" "$(grep -cx "   $ttok" "$TDOC")"
check "--acquire leaves no none-yet placeholder" "0" "$(grep -c 'none yet — acquire your own' "$TDOC")"
check "--acquire says the token was recorded" "1" "$(printf '%s\n' "$tout" | grep -c '^token recorded in the doc$')"

mkdir -p "$WORK/xdg"; chmod 700 "$WORK/xdg"
xdg_prev="${XDG_RUNTIME_DIR-}"; xdg_was_set="${XDG_RUNTIME_DIR+1}"; export XDG_RUNTIME_DIR="$WORK/xdg"
LDOC="$ROOT/DEMO-live-chief.md"
# shellcheck disable=SC2016 # literal backticks
ltok="$(env HANDOVER_DIR="$ROOT" QUEUE_LOCK_SESSION_SCOPE=az-live bash "$HERE/../queue-lock.sh" acquire "$LDOC" 2>/dev/null | sed -n 's/^release-token: `\(.*\)`$/\1/p')"
check "the live session acquired its lock and printed a token" "1" "$([ -n "$ltok" ] && echo 1 || echo 0)"
# shellcheck disable=SC2016 # literal backticks
printf '# chief\n\n8. **The queue lock on THIS document.** Its release token is:\n\n   ```text\n   %s\n   ```\n' "$ltok" > "$LDOC"
lout="$(QUEUE_LOCK_SESSION_SCOPE=az-other bash "$AZ" --doc "$LDOC" --root "$ROOT" --acquire --lock-only 2>&1)"
check "a live session's lock is not adopted by a second session, whatever the doc says" "1:0" "$(printf '%s\n' "$lout" | grep -c 'NOT ACQUIRED'):$(printf '%s\n' "$lout" | grep -c 'lock adopted')"
ADOC="$ROOT/DEMO-adopt-chief.md"
# shellcheck disable=SC2016 # literal backticks
printf '# chief\n\n8. **The queue lock on THIS document.** Its release token is:\n\n   ```text\n   none yet — acquire your own at ACTION ZERO and record it here\n   ```\n' > "$ADOC"
# shellcheck disable=SC2016 # literal backticks
atok="$(env HANDOVER_DIR="$ROOT" QUEUE_LOCK_ON_BEHALF=1 bash "$HERE/../queue-lock.sh" acquire "$ADOC" 2>/dev/null | sed -n 's/^release-token: `\(.*\)`$/\1/p')"
aout0="$(QUEUE_LOCK_SESSION_SCOPE=az-adopt bash "$AZ" --doc "$ADOC" --root "$ROOT" --acquire --lock-only 2>&1)"
check "a held lock whose doc has no token is not adopted" "1" "$(printf '%s\n' "$aout0" | grep -c 'NOT ACQUIRED')"
# shellcheck disable=SC2016 # literal backticks
printf '# chief\n\n8. **The queue lock on THIS document.** Its release token is:\n\n   ```text\n   wrong-token-value\n   ```\n' > "$ADOC"
aout1="$(QUEUE_LOCK_SESSION_SCOPE=az-adopt bash "$AZ" --doc "$ADOC" --root "$ROOT" --acquire --lock-only 2>&1)"
check "a wrong token in the doc is not adopted" "1" "$(printf '%s\n' "$aout1" | grep -c 'NOT ACQUIRED')"
check "a wrong token adopts nothing" "0" "$(printf '%s\n' "$aout1" | grep -c 'lock adopted')"
# shellcheck disable=SC2016 # literal backticks
printf '# chief\n\n8. **The queue lock on THIS document.** Its release token is:\n\n   ```text\n   %s\n   ```\n' "$atok" > "$ADOC"
aout3="$(env -u CLAUDE_CODE_SESSION_ID -u QUEUE_LOCK_SESSION_SCOPE bash "$AZ" --doc "$ADOC" --root "$ROOT" --acquire --lock-only 2>&1)"
check "the right token without a session scope is not adopted" "1" "$(printf '%s\n' "$aout3" | grep -c 'NOT ACQUIRED')"
aout2="$(QUEUE_LOCK_SESSION_SCOPE=az-adopt bash "$AZ" --doc "$ADOC" --root "$ROOT" --acquire --lock-only 2>&1)"
check "the token in the doc adopts an on-behalf lock" "1" "$(printf '%s\n' "$aout2" | grep -c '^lock adopted with the token in the doc$')"
check "adopt reports its registration" "1" "$(printf '%s\n' "$aout2" | grep -c 'queue-lock: adopted')"
check "an adopted lock is not reported NOT ACQUIRED" "0" "$(printf '%s\n' "$aout2" | grep -c 'NOT ACQUIRED')"

if [ -n "$xdg_was_set" ]; then export XDG_RUNTIME_DIR="$xdg_prev"; else unset XDG_RUNTIME_DIR; fi
CPRED="$ROOT/DEMO-nextleg-2026-11-25A-chief.md"; CSUCC="$ROOT/DEMO-nextleg-2026-11-25B-chief.md"
printf '# chief\n\n## Live state\nworkers: none\n' > "$CSUCC"
for n in 31 32 33; do : > "$ROOT/DEMO-$n-N$n-worker.md"; done
printf '{"schema":1,"workers":[{"doc":"%s","label":"N31","lane":"native","added":"2026-11-25T04:20:00Z"},{"doc":"%s","label":"N32","lane":"claudex","lockless":true,"added":"2026-11-25T04:27:00Z"},{"doc":"%s","label":"N33","lane":"native","added":"2026-11-25T04:21:00Z"}]}\n' \
    "$ROOT/DEMO-31-N31-worker.md" "$ROOT/DEMO-32-N32-worker.md" "$ROOT/DEMO-33-N33-worker.md" > "${CPRED%.md}.fleet.json"
printf '{"schema":1,"carried_from":"%s","carried_at":"2026-11-25T04:26:00Z","workers":[{"doc":"%s","label":"N31","lane":"native","added":"2026-11-25T04:20:00Z"}]}\n' \
    "${CPRED%.md}.fleet.json" "$ROOT/DEMO-31-N31-worker.md" > "${CSUCC%.md}.fleet.json"
# shellcheck disable=SC2016 # literal backticks
htok="$(env HANDOVER_DIR="$ROOT" bash "$HERE/../queue-lock.sh" acquire "$CSUCC" 2>/dev/null | sed -n 's/^release-token: `\(.*\)`$/\1/p')"
hout="$(bash "$AZ" --doc "$CSUCC" --root "$ROOT" --acquire --lock-only 2>&1)"
check "a held lock prints no CARRY section" "0" "$(printf '%s\n' "$hout" | grep -c '^== CARRY')"
check "a held lock carries no row" "0" "$(jq -r --arg d "$ROOT/DEMO-32-N32-worker.md" '[.workers[] | select(.doc == $d)] | length' "${CSUCC%.md}.fleet.json" 2>/dev/null)"
env HANDOVER_DIR="$ROOT" bash "$HERE/../queue-lock.sh" release "$CSUCC" "$htok" >/dev/null 2>&1
cout="$(bash "$AZ" --doc "$CSUCC" --root "$ROOT" --acquire --lock-only 2>&1)"
check "a row the predecessor's manifest gained after the copy joins the successor's" "1" "$(jq -r --arg d "$ROOT/DEMO-32-N32-worker.md" '[.workers[] | select(.doc == $d)] | length' "${CSUCC%.md}.fleet.json" 2>/dev/null)"
check "the carried row keeps its lane and lockless flag" "claudex true" "$(jq -r --arg d "$ROOT/DEMO-32-N32-worker.md" '.workers[] | select(.doc == $d) | "\(.lane) \(.lockless)"' "${CSUCC%.md}.fleet.json" 2>/dev/null)"
check "a carried late row leaves the predecessor's manifest" "0" "$(jq -r --arg d "$ROOT/DEMO-32-N32-worker.md" '[.workers[] | select(.doc == $d)] | length' "${CPRED%.md}.fleet.json" 2>/dev/null)"
check "a carried late row is saved with the predecessor's moved rows" "1" "$(jq -r --arg d "$ROOT/DEMO-32-N32-worker.md" '[.workers[] | select(.doc == $d)] | length' "${CPRED%.md}.fleet.moved.json" 2>/dev/null)"
check "a row older than the copy stays in the predecessor's manifest" "1" "$(jq -r --arg d "$ROOT/DEMO-33-N33-worker.md" '[.workers[] | select(.doc == $d)] | length' "${CPRED%.md}.fleet.json" 2>/dev/null)"
check "each carried row is printed" "1" "$(printf '%s\n' "$cout" | grep -c "^carried N32 $ROOT/DEMO-32-N32-worker.md")"
check "a row older than the copy is not carried again" "0" "$(jq -r --arg d "$ROOT/DEMO-33-N33-worker.md" '[.workers[] | select(.doc == $d)] | length' "${CSUCC%.md}.fleet.json" 2>/dev/null)"
# shellcheck disable=SC2016 # literal backticks
ctok="$(printf '%s\n' "$cout" | sed -n 's/^release-token: `\(.*\)`$/\1/p')"
env HANDOVER_DIR="$ROOT" bash "$HERE/../queue-lock.sh" release "$CSUCC" "$ctok" >/dev/null 2>&1
bash "$HERE/fleet-manifest.sh" remove "${CSUCC%.md}.fleet.json" "$ROOT/DEMO-32-N32-worker.md" >/dev/null 2>&1
cout2="$(bash "$AZ" --doc "$CSUCC" --root "$ROOT" --acquire --lock-only 2>&1)"
check "a second acquire runs no CARRY" "0" "$(printf '%s\n' "$cout2" | grep -c '^== CARRY')"
FPRED="$ROOT/DEMO-nextleg-2026-11-25C-chief.md"; FSUCC="$ROOT/DEMO-nextleg-2026-11-25D-chief.md"
printf '# chief\n\n## Live state\nworkers: none\n' > "$FSUCC"
: > "$ROOT/DEMO-34-N34-worker.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N34","lane":"native","arm":"999k","added":"2026-11-25T04:27:00Z"}]}\n' "$ROOT/DEMO-34-N34-worker.md" > "${FPRED%.md}.fleet.json"
printf '{"schema":1,"carried_from":"%s","carried_at":"2026-11-25T04:26:00Z","workers":[]}\n' "${FPRED%.md}.fleet.json" > "${FSUCC%.md}.fleet.json"
fout="$(bash "$AZ" --doc "$FSUCC" --root "$ROOT" --acquire --lock-only 2>&1)"
check "a row whose add fails is printed as not carried" "1" "$(printf '%s\n' "$fout" | grep -c '^NOT carried N34 ')"
check "a row whose add fails is put back in the predecessor's manifest" "1" "$(jq -r --arg d "$ROOT/DEMO-34-N34-worker.md" '[.workers[] | select(.doc == $d)] | length' "${FPRED%.md}.fleet.json" 2>/dev/null)"
check "a row put back leaves the moved rows, so a later removal stays removed" "0" "$(jq -r '.workers | length' "${FPRED%.md}.fleet.moved.json" 2>/dev/null)"
IPRED="$ROOT/DEMO-nextleg-2026-11-25E-chief.md"; ISUCC="$ROOT/DEMO-nextleg-2026-11-25F-chief.md"
printf '# chief\n\n## Live state\nworkers: none\n' > "$ISUCC"
: > "$ROOT/DEMO-35-N35-worker.md"
printf '{"schema":1,"workers":[]}\n' > "${IPRED%.md}.fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N35","lane":"native","added":"2026-11-25T04:27:00Z"}]}\n' "$ROOT/DEMO-35-N35-worker.md" > "${IPRED%.md}.fleet.moved.json"
cp "${IPRED%.md}.fleet.moved.json" "${IPRED%.md}.fleet.moved.json.pending"
printf '{"schema":1,"carried_from":"%s","carried_at":"2026-11-25T04:26:00Z","workers":[]}\n' "${IPRED%.md}.fleet.json" > "${ISUCC%.md}.fleet.json"
irc=0
bash "$AZ" --doc "$ISUCC" --root "$ROOT" --acquire --lock-only >/dev/null 2>&1 || irc=$?
check "the retrying acquire exits 0" "0" "$irc"
check "a late row an interrupted carry left only in the moved rows is carried by the next acquire" "1" "$(jq -r --arg d "$ROOT/DEMO-35-N35-worker.md" '[.workers[] | select(.doc == $d)] | length' "${ISUCC%.md}.fleet.json" 2>/dev/null)"
check "the retried row stays in the moved rows" "1" "$(jq -r '.workers | length' "${IPRED%.md}.fleet.moved.json" 2>/dev/null)"
check "a published row is no longer pending" "0" "$(jq -r '.workers | length' "${IPRED%.md}.fleet.moved.json.pending" 2>/dev/null)"
MPRED="$ROOT/DEMO-nextleg-2026-11-25G-chief.md"; MSUCC="$ROOT/DEMO-nextleg-2026-11-25H-chief.md"
printf '# chief\n\n## Live state\nworkers: none\n' > "$MSUCC"
: > "$ROOT/DEMO-36-N36-worker.md"; : > "$ROOT/DEMO-37-N37-worker.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N36","lane":"native","added":"2026-11-25T04:27:00Z"},{"doc":"%s","label":"N37","lane":"native","arm":"999k","added":"2026-11-25T04:27:00Z"}]}\n' "$ROOT/DEMO-36-N36-worker.md" "$ROOT/DEMO-37-N37-worker.md" > "${MPRED%.md}.fleet.json"
printf '{"schema":1,"carried_from":"%s","carried_at":"2026-11-25T04:26:00Z","workers":[]}\n' "${MPRED%.md}.fleet.json" > "${MSUCC%.md}.fleet.json"
# shellcheck disable=SC2016 # literal backticks
mtok="$(bash "$AZ" --doc "$MSUCC" --root "$ROOT" --acquire --lock-only 2>&1 | sed -n 's/^release-token: `\(.*\)`$/\1/p')"
env HANDOVER_DIR="$ROOT" bash "$HERE/../queue-lock.sh" release "$MSUCC" "$mtok" >/dev/null 2>&1
check "the first acquire carried one late row and not the other" "1 0" "$(jq -r --arg a "$ROOT/DEMO-36-N36-worker.md" --arg b "$ROOT/DEMO-37-N37-worker.md" '"\([.workers[] | select(.doc == $a)] | length) \([.workers[] | select(.doc == $b)] | length)"' "${MSUCC%.md}.fleet.json" 2>/dev/null)"
bash "$HERE/fleet-manifest.sh" remove "${MSUCC%.md}.fleet.json" "$ROOT/DEMO-36-N36-worker.md" >/dev/null 2>&1
mout="$(bash "$AZ" --doc "$MSUCC" --root "$ROOT" --acquire --lock-only 2>&1)"
check "the second acquire reaches CARRY again" "1" "$(printf '%s\n' "$mout" | grep -c '^== CARRY')"
check "the second acquire retries the row that failed" "1" "$(printf '%s\n' "$mout" | grep -c '^NOT carried N37 .*: add it with fleet-manifest.sh add')"
check "after a partly failed carry, a carried row removed since is not carried back" "0" "$(jq -r --arg d "$ROOT/DEMO-36-N36-worker.md" '[.workers[] | select(.doc == $d)] | length' "${MSUCC%.md}.fleet.json" 2>/dev/null)"
check "a failed add leaves no carried record, so the next acquire retries" "no" "$([ -e "${FSUCC%.md}.fleet.json.carried" ] && echo yes || echo no)"
check "a carried row removed later is not carried back" "0" "$(jq -r --arg d "$ROOT/DEMO-32-N32-worker.md" '[.workers[] | select(.doc == $d)] | length' "${CSUCC%.md}.fleet.json" 2>/dev/null)"
NPRED="$ROOT/DEMO-nextleg-2026-11-25I-chief.md"; NSUCC="$ROOT/DEMO-nextleg-2026-11-25J-chief.md"
printf '# chief\n\n## Live state\nworkers: none\n' > "$NSUCC"
printf '{"schema":1,"workers":[]}\n' > "${NPRED%.md}.fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N38","lane":"native","added":"2026-11-25T04:27:00Z"}]}\n' "$ROOT/DEMO-38-N38-worker.md" > "${NPRED%.md}.fleet.moved.json.pending"
printf '{"schema":1,"carried_from":"%s","carried_at":"2026-11-25T04:26:00Z","workers":[{"doc":"%s","label":"N38","lane":"native"}]}\n' "${NPRED%.md}.fleet.json" "$ROOT/DEMO-38-N38-worker.md" > "${NSUCC%.md}.fleet.json"
bash "$AZ" --doc "$NSUCC" --root "$ROOT" --acquire --lock-only >/dev/null 2>&1
check "a pending row the successor already lists stops being pending" "0" "$(jq -r '.workers | length' "${NPRED%.md}.fleet.moved.json.pending" 2>/dev/null)"

az_norm() {
    sed -E -e "s#$WORK#<WORK>#g" -e 's/age=[0-9]+s/age=<N>s/g' -e 's/host=[^ ]+/host=<H>/g' \
        | awk '/^== / { sec = $2 } sec == "HEAD" && /^[0-9a-f]{40}$/ { print "<SHA>"; next } sec == "HEAD" && !/^==/ { next } sec == "LOAD" && !/^==/ { print "<LOAD>"; next } { print }'
}
GROOT="$WORK/goldenroot"; mkdir -p "$GROOT"; GDOC="$GROOT/DEMO-next-2026-10-08A-chief.md"; echo "# chief" > "$GDOC"
gplain="$(bash "$AZ" --doc "$GDOC" --root "$GROOT" --prefix NOSUCHPREFIX 2>&1 | az_norm)"
GOLDEN="$HERE/fixtures/action-zero/plain.golden"
if [ -n "${AZ_WRITE_GOLDEN:-}" ]; then mkdir -p "$(dirname "$GOLDEN")"; printf '%s\n' "$gplain" > "$GOLDEN"; fi
check "plain output (no --summary) is byte for byte the golden captured before --summary existed" "$(printf '%s\n' "$gplain" | cmp -s - "$GOLDEN" && echo same || echo differs)" "same"

SUMROOT="$WORK/sumroot"; mkdir -p "$SUMROOT/.locks/queue/stale.lock"; touch -t 202001010000 "$SUMROOT/.locks/queue/stale.lock"
SDOC="$SUMROOT/DEMOAZ-nextleg-2026-11-30B-chief.md"; echo "# chief" > "$SDOC"
printf '{"schema":1,"workers":[{"doc":"%s/DEMOAZ-N1-worker-2026-10-21.md","label":"N1","lane":"native"},{"doc":"%s/DEMOAZ-N9-gone-2026-10-21.md","label":"N9","lane":"native"}]}\n' "$SUMROOT" "$SUMROOT" > "${SDOC%.md}.fleet.json"
if [ "$(uname -s)" = Linux ]; then
exec -a "claude --settings /s.json -n DEMOAZ-N1-worker-2026-10-21 --model x" sleep 30 &
p1=$!
exec -a "claude --settings /s.json -n DEMOAZ-N2-other-2026-10-21 --model x" sleep 30 &
p2=$!
sum_plain="$(bash "$AZ" --doc "$SDOC" --root "$SUMROOT" --prefix DEMOAZ 2>&1 | az_norm)"
sum_out="$(bash "$AZ" --doc "$SDOC" --root "$SUMROOT" --prefix DEMOAZ --summary "$WORK/sum.txt" 2>&1)"
kill "$p1" "$p2" 2>/dev/null; wait "$p1" "$p2" 2>/dev/null
sum_plain="$(printf '%s\n' "$sum_plain" | sed -E 's/^[0-9]+ claude /<PID> claude /')"
check "--summary: the file is byte for byte what a plain run prints, on the same fixtures" "$(az_norm < "$WORK/sum.txt" | sed -E 's/^[0-9]+ claude /<PID> claude /' | cmp -s - <(printf '%s\n' "$sum_plain") && echo same || echo differs)" "same"
check "--summary: stdout names the flagged lock" "1" "$(printf '%s\n' "$sum_out" | grep -c '^locks: 3 not ok | 1 held at the root | CORRUPT stale')"
check "--summary: stdout names the manifest row with no lock" "1" "$(printf '%s\n' "$sum_out" | grep -c 'manifest rows with no lock: DEMOAZ-N1-worker-2026-10-21')"
check "--summary: stdout names the process with no manifest row" "1" "$(printf '%s\n' "$sum_out" | grep -c '^procs: 2 not ok | 2 sessions match DEMOAZ- | no manifest row: DEMOAZ-N2-other-2026-10-21')"
check "--summary: stdout names the manifest row with no process" "1" "$(printf '%s\n' "$sum_out" | grep -c 'manifest row with no process: DEMOAZ-N9-gone-2026-10-21')"
check "--summary: stdout has the head, bank, c29, load and lock lines" "5" "$(printf '%s\n' "$sum_out" | grep -cE '^(head: [0-9a-f]{40} |bank: bank ok 12%|c29: not ok|load: |lock: free)')"
check "--summary: stdout holds no raw sweep row" "0" "$(printf '%s\n' "$sum_out" | grep -c '^slug=')"
fi
sum_ok="$(bash "$AZ" --doc "$GDOC" --root "$GROOT" --prefix NOSUCHPREFIX --summary "$WORK/sum-ok.txt" 2>&1)"
check "--summary: a clean run reads ok on locks and procs" "2" "$(printf '%s\n' "$sum_ok" | grep -cE '^(locks: ok \| 0 held at the root|procs: ok \| 0 sessions match NOSUCHPREFIX- \| manifest: none)$')"
sum_acq="$(bash "$AZ" --doc "$TDOC" --root "$SUMROOT" --acquire --lock-only --summary "$WORK/sum-acq.txt" 2>&1)"
check "--summary: the release token is still printed on stdout" "1" "$(printf '%s\n' "$sum_acq" | grep -c '^release-token: ')"
check "--summary: --lock-only prints the lock line and no other section" "1/0" "$(printf '%s\n' "$sum_acq" | grep -cE '^lock: ')/$(printf '%s\n' "$sum_acq" | grep -cE '^(locks|head|bank|procs|load): ')"
: > "$WORK/sum-mode.txt"; chmod 644 "$WORK/sum-mode.txt"
(umask 022; bash "$AZ" --doc "$TDOC" --root "$SUMROOT" --acquire --lock-only --summary "$WORK/sum-mode.txt" >/dev/null 2>&1)
check "--summary: the summary file is private (mode 600) even when it existed at mode 644, under a 022 umask" "1" "$(find "$WORK/sum-mode.txt" -perm 600 2>/dev/null | grep -c .)"
check "--summary: an unwritable file prints the whole run and warns" "1/1" "$(bash "$AZ" --doc "$GDOC" --root "$GROOT" --summary "$WORK/no-such-dir/x.txt" 2>&1 | grep -c '^== LOCKS')/$(bash "$AZ" --doc "$GDOC" --root "$GROOT" --summary "$WORK/no-such-dir/x.txt" 2>&1 | grep -c '^warning: could not write ')"
printf '{"workers":42}' > "${GDOC%.md}.fleet.json"
check "--summary: a manifest that cannot be read is not an empty roster" "1" "$(bash "$AZ" --doc "$GDOC" --root "$GROOT" --summary "$WORK/sum-bad.txt" 2>&1 | grep -c 'manifest unreadable')"
printf 'null' > "${GDOC%.md}.fleet.json"
check "--summary: a manifest that is not an object is not an empty roster" "1" "$(bash "$AZ" --doc "$GDOC" --root "$GROOT" --summary "$WORK/sum-null.txt" 2>&1 | grep -c 'manifest unreadable')"
printf 'not json' > "${GDOC%.md}.fleet.json"
check "--summary: a manifest that does not parse is not an empty roster" "1" "$(bash "$AZ" --doc "$GDOC" --root "$GROOT" --summary "$WORK/sum-bad.txt" 2>&1 | grep -c 'manifest unreadable')"
rm -f "${GDOC%.md}.fleet.json"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
