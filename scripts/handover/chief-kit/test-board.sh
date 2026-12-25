#!/usr/bin/env bash
# shellcheck disable=SC2059  # the key prefix is spliced into printf format strings on purpose
# test-board.sh — Hermetic tests for board.mjs, the generator of the
# chief's progress board (<doc stem>.board.json). tick.sh and gh are stubbed (a
# BOARD_TICK override and a PATH stub), so the suite reads no queue, process,
# scheduler or GitHub state.
#
# PLATFORM GUARD: The chief kit is Linux-only (tick.sh
# reads pgrep, atq and the konsole launch logs); this suite exercises a kit script.
set -uo pipefail
KP=HIMMEL

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/board.mjs"
if ! command -v node >/dev/null 2>&1; then
    printf 'SKIP - test-board.sh (node not installed)\n'
    exit 0
fi
W="$(mktemp -d "${TMPDIR:-/tmp}/board-test.XXXXXX")" || exit 1
W="$(cd "$W" && pwd)" || exit 1
trap 'rm -rf "$W"' EXIT
# shellcheck disable=SC1091
{ . "$HERE/../../lib/testlib-config-isolation.sh" && isolate_himmel_config "$W"; } || { echo "FAIL - config isolation unavailable" >&2; exit 1; }
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
contains() {
    case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3')" ;; esac
}
lacks() {
    case "$2" in *"$3"*) fail "$1 (found '$3')" ;; *) pass "$1" ;; esac
}
same() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi
}

B="$W/bucket"
mkdir -p "$B" "$W/bin" "$W/repo"
unset HIMMEL_WORKER_SESSION_FAILURES_LEDGER
export TRACKER=none FORGE=none
export HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$W/leg-failures.jsonl"
export HIMMEL_FAILURE_ROUTES_LOG="$W/failure-routes.log.jsonl" HIMMEL_EVAL_RUNS_LEDGER="$W/eval-runs.jsonl"
mkdir -p "$W/tx-none"
export BOARD_TRANSCRIPTS="$W/tx-none"
export CR_LEDGER="$W/no-cr-ledger.jsonl" BOARD_MIRROR="$W/no-mirror"
export BOARD_KNOWN_FINDINGS="$W/bin/no-known-findings"

cat > "$W/bin/tick-stub" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$TICK_ARGV_LOG"
[ "${TICK_STUB_FAIL:-0}" -eq 0 ] || exit 1
printf '%s\n' 'TICK 12:34 hb=skip workers=N1:FRESH,N2:FRESH,N3:FRESH,N4:FRESH,N5:WRAPPED,N6:FRESH,N7:FRESH,N12:STALE livestate=ok procs=6 models=sonnet:6 ceiling=ok atq=0 suites=0alive/0dead prs=#2001,#2002 usage=5h8/wk42/codex=? fill=28 tails=N1:LIVE,N2:LIVE,N3:READY,N4:LIVE,N5:WRAPPED,N6:READY,N7:BLOCKED,N12:FINDING inbox=none tick=UNKNOWN fleet='"${TICK_STUB_FLEET:-9/15}"' capacity=UNDERFILLED:6 gql=4321/13:00 orphans=none nonces=ok workerset=ok board=MISSING'
printf '%s\n' 'board-fp=deadbeefdeadbeef'
STUB
chmod +x "$W/bin/tick-stub"

cat > "$W/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ -z "${GH_CWD_LOG:-}" ] || pwd -P >> "$GH_CWD_LOG"
[ "${GH_FAIL:-}" != 1 ] || exit 1
case "$*" in
    "pr view "*) [ -f "$GH_VIEW/$3.json" ] && cat "$GH_VIEW/$3.json" || exit 1 ;;
    *"--state open"*) [ "${GH_FAIL_OPEN:-}" != 1 ] || exit 1; cat "$GH_OPEN" ;;
    *"--state merged"*"in:title"*) cat "$GH_EPIC" ;;
    *"--state merged"*)
        lim="$(printf '%s' "$*" | sed -n 's/.*--limit \([0-9]*\).*/\1/p')"
        node -e 'process.stdout.write(JSON.stringify(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).slice(0, Number(process.argv[2]))))' "$GH_MERGED" "${lim:-1000}" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$W/bin/gh"

cat > "$W/bin/sessions-empty.sh" <<'STUB'
claude_sessions() { :; }
STUB

cat > "$W/open.json" <<JSON
[
 {"number":2001,"title":"feat(x): [$KP-3332] slice S3","headRefName":"feat/acme-3332-s3","isDraft":false,
  "statusCheckRollup":[{"conclusion":"SUCCESS","status":"COMPLETED"},{"conclusion":"SUCCESS","status":"COMPLETED"},{"state":"SUCCESS"}]},
 {"number":2002,"title":"feat(y): [$KP-3340] verdict bar","headRefName":"feat/acme-3340-bar","isDraft":false,
  "statusCheckRollup":[{"conclusion":"FAILURE","status":"COMPLETED"},{"conclusion":"","status":"IN_PROGRESS"}]},
 {"number":2003,"title":"feat(v): [$KP-3380] no checks yet","headRefName":"feat/acme-3380","isDraft":false,"statusCheckRollup":[]}
]
JSON
cat > "$W/merged.json" <<JSON
[
 {"number":1990,"title":"feat(z): [$KP-3332] S1","mergedAt":"2026-09-21T09:00:00Z","headRefName":"feat/acme-3332-s1"},
 {"number":1995,"title":"fix(w): [$KP-3348] harden","mergedAt":"2026-09-21T10:00:00Z","headRefName":"fix/acme-3348"}
]
JSON
cat > "$W/epic.json" <<JSON
[
 {"number":1990,"title":"feat(z): [$KP-3332] S1"},
 {"number":1985,"title":"feat(z): [$KP-3332] S2"},
 {"number":1500,"title":"docs: mentions $KP-3332 in passing, not the cited key"}
]
JSON

mkdir -p "$W/view"
printf '%s\n' '{"state":"MERGED"}' > "$W/view/1700.json"
printf '%s\n' '{"state":"CLOSED"}' > "$W/view/1701.json"

mkleg() {
    local name="$1"; shift
    printf '%s\n' '# leg' '## Results' "$@" > "$B/$name-2026-09-21-RESUME.md"
}
pad190="$(printf '%190s' '' | tr ' ' x)"
mkleg $KP-3340-N1-alpha "- 12:00 LIVE — working ${pad190:0:93} lock cachyos-x8664-pid424242 after"
{ printf -- '---\ndescription: Add a login form\n---\n'; cat "$B/$KP-3340-N1-alpha-2026-09-21-RESUME.md"; } > "$W/n1.tmp" && mv "$W/n1.tmp" "$B/$KP-3340-N1-alpha-2026-09-21-RESUME.md"
printf '%s\n' '# leg' '## Results' '- 12:00 LIVE — PR 2002 open, watching CI' '' '## Notes' \
    '- 13:00 unrelated later-section bullet: see PR 1990 merged' \
    > "$B/$KP-3340-N2-beta-2026-09-21-RESUME.md"
mkleg $KP-3332-N3-gamma '- 12:00 LIVE — building' '- 12:10 READY 2001 0123456789abcdef GREEN'
mkleg $KP-3348-N4-delta '- 12:00 MERGED #1995 → 0123abc'
mkleg $KP-3300-N5-eps '- 12:00 WRAPPED — released'
mkleg $KP-3350-N6-zeta '- 12:00 READY-TO-OPEN — /pr-check clean, not opened'
mkleg $KP-3351-N7-eta '- 12:00 BLOCKED — the push was refused <script>alert(1)</script>'
mkleg $KP-3370-N8-theta '- 12:00 LIVE — PR 1700 open, watching CI'
mkleg $KP-3371-N9-iota '- 12:00 LIVE — PR 1701 open, watching CI'
mkleg $KP-3377-N10-lambda '- 12:00 LIVE — working' '- 12:20 FINDING scope-shrunk — #1995 ('"$KP"'-3348, in the base) already shipped; see PR #1995 merged, PR 1995 merged, https://github.com/o/r/pull/1995'
mkleg $KP-3378-N11-mu '- 12:00 LIVE — building; PR 1995 merged upstream, so #1995 is in the base'
pad180="$(printf '%180s' '' | tr ' ' q)"
mkleg $KP-3379-N12-xi '- 12:00 LIVE — working' "- 12:30 FINDING ${pad180} needs a ruling"
mkleg $KP-3375-N18-iota '- 12:00 LIVE — the right doc'
mkleg $KP-9998-N18-other '- 12:00 LIVE — a previous shift reused this label'
# shellcheck disable=SC2016  # backtick token, literal fixture text
printf '%s\n' '# leg' '> RETASK token `V-N19-cafe1919`' '## Results' '- 12:00 LIVE — the right doc' \
    > "$B/$KP-3376-N19-kappa-2026-09-21-RESUME.md"
# shellcheck disable=SC2016  # backtick token, literal fixture text
mkleg $KP-9997-N19-old '- 12:00 LIVE — a previous shift reused this label, token `V-N19-cafe1919zz`'
touch -d '2 hours ago' "$B/$KP-3375-N18-iota-2026-09-21-RESUME.md" "$B/$KP-3376-N19-kappa-2026-09-21-RESUME.md"  # gnu-ok: console kit is Linux-only

DOC="$B/HIMMEL-nextleg-2026-09-21V-chief.md"
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# console' '' '## Live state' '' \
    'workers: `N1:V-N1-aaaa1111:cachyos-x8664-pid111111:111`' \
    '  `N2:V-N2-bbbb2222:cachyos-x8664-pid222222:222`' \
    '  `N3:V-N3-cccc3333:cachyos-x8664-pid333333:333`' \
    '  `N4:V-N4-dddd4444:cachyos-x8664-pid444444:444`' \
    '  `N5:V-N5-9999aaaa:cachyos-x8664-pid555555:555`' \
    '  `N6:V-N6-eeee5555:cachyos-x8664-pid666666:666`' \
    '  `N7:V-N7-ffff6666:cachyos-x8664-pid777777:777`' \
    '  `N8:V-N8-aaaa0808:cachyos-x8664-pid808080:808`' \
    '  `N9:V-N9-bbbb0909:cachyos-x8664-pid909090:909`' \
    '  `N10:V-N10-aaaa1010:cachyos-x8664-pid101010:1010`' \
    '  `N11:V-N11-bbbb1111:cachyos-x8664-pid111011:1011`' \
    '  `N12:V-N12-aaaa1212:cachyos-x8664-pid121212:1212`' \
    '  `N16_x.y-z:V-N16-aaaa1616:cachyos-x8664-pid161616:1616`' \
    '  `N15:V-N15-aaaa1515:cachyos-x8664-pid151515`' \
    '  `N17:V-N17-aaaa1717::1717`' \
    '  `'"$KP"'-3375-N18-iota-2026-09-21-RESUME:V-N18-aaaa1818:cachyos-x8664-pid181818:1818`' \
    '  `N19:V-N19-cafe1919:cachyos-x8664-pid191919:1919`' \
    '- detail `N13:V-N13-aaaa1313:cachyos-x8664-pid131313:1313` is under the block, not in it' \
    'queue: N1 (3340), N2 (3340)' \
    'last GO: `1022:a87f5d946d8b4002ae9641864f82cffb1ac8a4b7`' \
    'acked: none' \
    'epics: '"$KP"'-3332=4' \
    'decisions: ship the Telegram bridge restart?; widen the fleet cap to 20?' \
    '' '## Results (newest at the bottom)' \
    '- DISPATCH N1 — token `V-N1-aaaa1111`, lock `cachyos-x8664-pid111111`, window 5' \
    '- lock cachyos-x8664-pid830420 was released at wrap; the console doc alone keeps it' \
    '- DISPATCH AA-N1 — nonce AA-N1-abcdef12, stem form AB-'"$KP"'-3340-N1-alpha-cafe0123 (two-letter consoles)' \
    '- RULING <b>bold</b> & ampersand' \
    > "$DOC"

run() {
    PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv.log" \
        BOARD_SESSIONS="${BOARD_SESSIONS:-$W/bin/sessions-empty.sh}" \
        GH_OPEN="${BOARD_TEST_GH_OPEN:-$W/open.json}" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$DOC" --repo "$W/repo" "$@" 2>"$W/stderr.log"
}

out="$(run)"; rc=$?
boardjson="${DOC%.md}.board.json"
if [ "$rc" -eq 0 ] && [ "$out" = "$boardjson" ] && [ -f "$boardjson" ]; then
    pass 'prints the path of the board json it wrote'
else
    fail "board path (rc=$rc out='$out' stderr=$(cat "$W/stderr.log" 2>/dev/null))"
fi
lacks 'a healthy label lookup prints no stderr warning' "$(cat "$W/stderr.log")" 'worker labels unavailable'

NH="$W/nohtml"
mkdir -p "$NH"
cp "$DOC" "$NH/chief-nh.md"
run_nh() {
    PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv-nh.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
        GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$NH/chief-nh.md" --repo "$W/repo" "$@" 2>"$W/stderr.log"
}
same 'no --out: the first --changed render reports CHANGED and names board.json' "$(run_nh --changed)" "CHANGED $NH/chief-nh.board.json"
same 'no --out: no chief-board.html is written into the bucket' "$([ -e "$NH/chief-board.html" ] && echo present || echo absent)" 'absent'
same 'no --out: --changed with no board page on disk reads UNCHANGED on an identical re-render' "$(run_nh --changed)" "UNCHANGED $NH/chief-nh.board.json"
contains 'board.json carries the tick fingerprint tick.sh compares against' "$(cat "$NH/chief-nh.board.json")" '"board_fp": "deadbeefdeadbeef"'
same 'no --out: the tick fingerprint going unavailable flips --changed with no board page' "$(TICK_STUB_FAIL=1 run_nh --changed)" "CHANGED $NH/chief-nh.board.json"
same 'no --out: still no chief-board.html after the re-renders' "$([ -e "$NH/chief-board.html" ] && echo present || echo absent)" 'absent'
contains 'a failing tick stores no fingerprint that would read ok' "$(cat "$NH/chief-nh.board.json")" '"board_fp": null'

run_nh --out "$NH/retired.html" >/dev/null; rc=$?
same 'retired: --out exits 2' "rc=$rc" 'rc=2'
contains 'retired: --out names the config UI Fleet page' "$(cat "$W/stderr.log")" 'Fleet page'
same 'retired: --out writes no page' "$([ -e "$NH/retired.html" ] && echo present || echo absent)" 'absent'
run_nh --view user >/dev/null; rc=$?
same 'retired: --view user exits 2' "rc=$rc" 'rc=2'
contains 'retired: --view user names the config UI Fleet page' "$(cat "$W/stderr.log")" 'Fleet page'
same 'retired: --view user writes no shift page' "$([ -e "$NH/chief-shift-board.html" ] && echo present || echo absent)" 'absent'
same 'retired: a plain run prints the board json path' "$(run_nh)" "$NH/chief-nh.board.json"
same 'retired: a plain run leaves only the chief doc and its board json in the bucket' "$(find "$NH" -type f -exec basename {} \; | sort | tr '\n' ' ')" 'chief-nh.board.json chief-nh.md '
node "$HERE/board-section.mjs" --doc "$NH/chief-nh.md" set note --title 'Worker note' --body 'kept for the Fleet page' >/dev/null; rc=$?
same 'sections: board-section.mjs writes the sidecar beside the chief doc' "$rc:$([ -f "$NH/chief-nh.sections.json" ] && echo present || echo absent)" '0:present'
nh_sections_before="$(cksum < "$NH/chief-nh.sections.json")"
run_nh >/dev/null; rc=$?
same 'sections: a board.mjs run leaves the sidecar byte-identical' "$rc:$(cksum < "$NH/chief-nh.sections.json")" "0:$nh_sections_before"
contains 'sections: the note still lists after a board.mjs run' "$(node "$HERE/board-section.mjs" --doc "$NH/chief-nh.md" list)" 'Worker note'

cat > "$W/bin/tick-stub-pool" <<'STUB'
#!/usr/bin/env bash
"$(dirname "$0")/tick-stub" "$@" | sed "s|^TICK .*|& pool=$TICK_STUB_POOL|"
STUB
chmod +x "$W/bin/tick-stub-pool"
run_pool() {
    PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub-pool" TICK_STUB_POOL="$1" TICK_ARGV_LOG="$W/argv-pool.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
        GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$DOC" --repo "$W/repo" --json "$W/pool-board.json" --changed 2>"$W/stderr.log"
}
run_pool 56/4/21/35 >/dev/null
contains 'pool counts are also in the board model' "$(node -p "JSON.stringify(JSON.parse(require('fs').readFileSync('$W/pool-board.json')).pool)")" '{"open":56,"in_flight":4,"dispositioned":21,"undispositioned":35}'
same 'pool-only changes make --changed report CHANGED' "$(run_pool 56/4/22/34)" "CHANGED $W/pool-board.json"
same 'unchanged pool counts stay quiet' "$(run_pool 56/4/22/34)" "UNCHANGED $W/pool-board.json"
run_pool '?' >/dev/null

cat > "$W/bin/tick-stub-pool-inv" <<'STUB'
#!/usr/bin/env bash
"$(dirname "$0")/tick-stub" "$@" | sed "s|^TICK .*|& pool=$TICK_STUB_POOL${TICK_STUB_POOL_INV:+ pool-invalid=$TICK_STUB_POOL_INV}|"
STUB
chmod +x "$W/bin/tick-stub-pool-inv"
run_pool_inv() {
    PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub-pool-inv" TICK_STUB_POOL="$1" TICK_STUB_POOL_INV="${2:-}" TICK_ARGV_LOG="$W/argv-pool-inv.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
        GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$DOC" --repo "$W/repo" --json "$W/pool-inv-board.json" --changed 2>"$W/stderr.log"
}
run_pool_inv 2/0/2/0 1 >/dev/null
same 'invalid pool annotations are counted separately while undispositioned stays 0' \
    "$(node -p "const p = JSON.parse(require('fs').readFileSync('$W/pool-inv-board.json')).pool; [p.open, p.in_flight, p.dispositioned, p.undispositioned, p.invalid_annotations].join('/')")" \
    '2/0/2/0/1'
contains 'invalid pool annotation carries a board warning' \
    "$(node -p "JSON.parse(require('fs').readFileSync('$W/pool-inv-board.json')).pool.warning || ''")" \
    '1 invalid pool annotation'
same 'clearing the invalid pool annotation flips --changed even when the four ticket counts stay 2/0/2/0' \
    "$(run_pool_inv 2/0/2/0 '')" "CHANGED $W/pool-inv-board.json"
same 'cleared invalid pool annotation removes the warning without changing actual counts' \
    "$(node -p "const p = JSON.parse(require('fs').readFileSync('$W/pool-inv-board.json')).pool; [p.open, p.in_flight, p.dispositioned, p.undispositioned, p.invalid_annotations ?? 0, p.warning || 'none'].join('/')")" \
    '2/0/2/0/0/none'

QF="$W/queue-lines"
mkdir -p "$QF"
sed "s/@@KP@@/$KP/g" "$HERE/fixtures/queue-lines/expected.txt" > "$QF/expected.txt"
TAB=$'\t'
cat > "$W/bin/tick-stub-queue" <<'STUB'
#!/usr/bin/env bash
"$(dirname "$0")/tick-stub" "$@" || exit 1
[ -z "${TICK_STUB_QUEUE:-}" ] || cat "$TICK_STUB_QUEUE"
STUB
chmod +x "$W/bin/tick-stub-queue"
run_queue() {
    PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub-queue" TICK_STUB_QUEUE="$1" TICK_ARGV_LOG="$W/argv-queue.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
        GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$DOC" --repo "$W/repo" --json "$2" ${3:+"$3"} 2>"$W/stderr.log"
    local rc=$?
    [ "$rc" -eq 0 ] || { fail "board.mjs exited $rc rendering $1 into $2"; echo "RENDER-FAILED rc=$rc"; }
    return "$rc"
}
qjs() {
    node -e 'const Q = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).queue; console.log(eval(process.argv[2]))' "$1" "$2" 2>&1
}
qvariant() { sed "$2" "$QF/expected.txt" > "$W/$1.queue"; }
run_queue "$QF/expected.txt" "$W/q1.json" >/dev/null
same 'B1 RED: queue.state is ok' "$(qjs "$W/q1.json" 'Q && Q.state')" 'ok'
same 'B1: the incoming rows run in the lines'"'"' order, which is not key order' "$(qjs "$W/q1.json" 'Q.incoming.map((r) => r.n + ":" + r.key).join(",")')" '2:'"${KP}"'-104,4:'"${KP}"'-101,5:'"${KP}"'-102,6:'"${KP}"'-106,7:'"${KP}"'-108,9:'"${KP}"'-109,10:'"${KP}"'-110'
same 'B1: no in-flight key is incoming' "$(qjs "$W/q1.json" 'Q.incoming.filter((r) => ["'"${KP}"'-103", "'"${KP}"'-105", "'"${KP}"'-107"].includes(r.key)).length')" '0'
same 'B1: each incoming row carries its priority and title' "$(qjs "$W/q1.json" 'JSON.stringify(Q.incoming[0])')" '{"n":2,"key":"'"${KP}"'-104","priority":"Highest","title":"q highest"}'
same 'B1: the head gives the version, total, incoming count, doc and pline' "$(qjs "$W/q1.json" '[Q.version, Q.total, Q.incoming_total, Q.doc, Q.pline].join(" ")')" 'v9 10 7 chief-doc 59e73a8a'
qvariant other 's/doc=chief-doc/doc=other-chief/'
run_queue "$W/other.queue" "$W/q1o.json" >/dev/null
same 'B1: the order names the doc the head names' "$(qjs "$W/q1o.json" 'Q.doc')" 'other-chief'
qvariant none 's/doc=chief-doc/doc=none/'
run_queue "$W/none.queue" "$W/q1n.json" >/dev/null
same 'B1: a head with no doc reads none' "$(qjs "$W/q1n.json" 'Q.doc')" 'none'
same 'B2: a ticket with no Jira priority reads no priority' "$(qjs "$W/q1.json" 'Q.incoming.find((r) => r.key === "'"${KP}"'-109").priority')" 'no priority'
qvariant unknown 's/owners=known/owners=unknown/'
run_queue "$W/unknown.queue" "$W/q3.json" >/dev/null
same 'B3: owners=unknown lists no incoming row' "$(qjs "$W/q3.json" 'Q.state + " " + Q.incoming.length')" 'unknown 0'
printf '# queue-head\tunavailable\tsnapshot-stale\n' > "$W/stale.queue"
run_queue "$W/stale.queue" "$W/q4s.json" >/dev/null
same 'B4: an unavailable head names its reason' "$(qjs "$W/q4s.json" 'Q.state + " " + Q.reason + " " + Q.incoming.length')" 'unavailable snapshot-stale 0'
run_queue '' "$W/q4t.json" >/dev/null
same 'B4: no head at all reads unavailable tick' "$(qjs "$W/q4t.json" 'Q.state + " " + Q.reason')" 'unavailable tick'
qvariant short "\$d"
run_queue "$W/short.queue" "$W/q4a.json" >/dev/null
same 'B4: nine lines under a head of 10 read incomplete' "$(qjs "$W/q4a.json" 'Q.state + " " + Q.reason + " " + Q.incoming.length')" 'unavailable incomplete 0'
qvariant dup "s/${TAB}${KP}-110${TAB}/${TAB}${KP}-109${TAB}/"
run_queue "$W/dup.queue" "$W/q4b.json" >/dev/null
same 'B4: a duplicate key reads incomplete' "$(qjs "$W/q4b.json" 'Q.reason')" 'incomplete'
qvariant gap "s/^# queue${TAB}10${TAB}/# queue${TAB}11${TAB}/"
run_queue "$W/gap.queue" "$W/q4c.json" >/dev/null
same 'B4: an n gap reads incomplete' "$(qjs "$W/q4c.json" 'Q.reason')" 'incomplete'
printf '# queue-head\tv9\t0\tdoc=chief-doc\tpline=none\towners=known\n' > "$W/zero.queue"
run_queue "$W/zero.queue" "$W/q4z.json" >/dev/null
same 'B4: a head with N 0 is an ok queue with no row' "$(qjs "$W/q4z.json" 'Q.state + " " + Q.total + " " + Q.incoming.length')" 'ok 0 0'
{ printf '# queue-head\tv9\t60\tdoc=chief-doc\tpline=none\towners=known\n'
  for n in $(seq 1 60); do printf '# queue\t%d\t%s-%d\tMedium\tincoming\tt%d\n' "$n" "$KP" $((5000 + n)) "$n"; done; } > "$W/sixty.queue"
run_queue "$W/sixty.queue" "$W/q5.json" >/dev/null
same 'B5: sixty incoming lines keep fifty rows and count all sixty' "$(qjs "$W/q5.json" 'Q.incoming.length + " " + Q.incoming_total + " " + Q.incoming[49].n')" '50 60 50'
run_queue "$QF/expected.txt" "$W/q6.json" >/dev/null
same 'B6: an unchanged queue re-render reads UNCHANGED' "$(run_queue "$QF/expected.txt" "$W/q6.json" --changed)" "UNCHANGED $W/q6.json"
qvariant title "s/${TAB}q highest\$/${TAB}q highest renamed/"
same 'B6: a render whose only change is an incoming title reads CHANGED' "$(run_queue "$W/title.queue" "$W/q6.json" --changed)" "CHANGED $W/q6.json"




cat > "$W/bin/tick-stub-new" <<'STUB'
#!/usr/bin/env bash
"$(dirname "$0")/tick-stub" "$@" | sed -e 's/ bank=/ usage=/' -e 's/ legs=/ workers=/'
STUB
chmod +x "$W/bin/tick-stub-new"
PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub-new" TICK_ARGV_LOG="$W/argv-new.log" \
    BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
    GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
    node "$SUT" --doc "$DOC" --repo "$W/repo" >/dev/null 2>"$W/stderr.log"
cat > "$W/bin/tick-stub-ow" <<'STUB'
#!/usr/bin/env bash
"$(dirname "$0")/tick-stub" "$@" | sed "s/^TICK .*/& orphans-wip=$TICK_STUB_OW/"
STUB
chmod +x "$W/bin/tick-stub-ow"
cat > "$W/bin/tick-stub-park" <<'STUB'
#!/usr/bin/env bash
"$(dirname "$0")/tick-stub" "$@" | sed "s/N7:BLOCKED/N7:$TICK_STUB_PARK/"
STUB
chmod +x "$W/bin/tick-stub-park"
DOCD="$B/HIMMEL-nextleg-2026-09-21V-chief-d.md"
sed 's/^decisions: .*/decisions: A (x; y); B?/' "$DOC" > "$DOCD"  # gnu-ok: console kit is Linux-only
PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv-d.log" \
    BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
    GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
    node "$SUT" --doc "$DOCD" --repo "$W/repo" >/dev/null 2>"$W/stderr.log"
DOCF="$B/HIMMEL-nextleg-2026-09-21V-chief-f.md"
mkdir -p "$B/specs/decisions"
printf '%s\n' '# Console decisions' '' '## Results' \
    '- 10:00 (1) keep the fleet at 15 legs' '- 10:05 (2) ship the board first (then the tracker)' \
    > "$B/specs/decisions/chief-decisions-2026-09-21.md"
sed 's|^decisions: .*|decisions: specs/decisions/chief-decisions-2026-09-21.md (latest #2)|' "$DOC" > "$DOCF"  # gnu-ok: console kit is Linux-only
PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv-f.log" \
    BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
    GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
    node "$SUT" --doc "$DOCF" --repo "$W/repo" >/dev/null 2>"$W/stderr.log"
sed 's|^decisions: .*|decisions: specs/decisions/chief-decisions-2026-09-21.md; specs/decisions/chief-decisions-2026-09-20.md|' "$DOC" > "$DOCF"  # gnu-ok: console kit is Linux-only
PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv-g.log" \
    BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
    GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
    node "$SUT" --doc "$DOCF" --repo "$W/repo" >/dev/null 2>"$W/stderr.log"



run --json "$W/fp-board.json" >/dev/null
contains 'the tick fingerprint is stored in the board JSON for tick.sh board=' "$(cat "$W/fp-board.json")" '"board_fp": "deadbeefdeadbeef"'

argv="$(cat "$W/argv.log" 2>/dev/null)"
contains 'tick is asked for the fingerprint' "$argv" '--emit-fp'
contains 'tick reads the console doc' "$argv" "--doc $DOC"
contains 'worker docs are discovered by label from the bucket' "$argv" "$B/$KP-3332-N3-gamma-2026-09-21-RESUME.md"
lacks 'a board render never passes the console token (no heartbeat)' "$argv" '--token'
run --workers "$B/$KP-3340-N1-alpha-2026-09-21-RESUME.md" >/dev/null
contains 'an explicit --workers is passed through, not re-discovered' "$(cat "$W/argv.log")" "--workers $B/$KP-3340-N1-alpha-2026-09-21-RESUME.md"
lacks 'an explicit --workers is not widened by discovery' "$(cat "$W/argv.log")" 'N3-gamma'

out="$(TICK_STUB_FAIL=1 run --json "$W/fail-board.json")"; rc=$?
contains 'a failing tick still renders a board (rc 0)' "rc=$rc" 'rc=0'
contains 'and stores no fingerprint that would read ok' "$(cat "$W/fail-board.json")" '"board_fp": null'

cat > "$W/bin/tick-stub-stall" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${TICK_DEADLINE_SEC:-unset}" > "$TICK_ARGV_LOG"
exec sleep 30
STUB
chmod +x "$W/bin/tick-stub-stall"
rm -f "$W/stall-board.json"
stall_t0=$SECONDS
PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub-stall" BOARD_TICK_TIMEOUT_MS=1500 TICK_ARGV_LOG="$W/argv-stall.log" \
    BOARD_SESSIONS="$W/bin/sessions-empty.sh" GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
    node "$SUT" --doc "$DOC" --repo "$W/repo" --json "$W/stall-board.json" --changed >"$W/stall.out" 2>"$W/stall.err"
stall_rc=$?
stall_secs=$((SECONDS - stall_t0))
same 'a stalled tick exits 3, not 0 and not a hang' "$stall_rc" 3
if [ "$stall_secs" -lt 15 ]; then pass 'a stalled tick fails inside the bound'; else fail "a stalled tick took ${stall_secs}s"; fi
contains 'the failure line names the blocking read' "$(cat "$W/stall.err")" 'board: tick.sh did not finish within'
contains 'the failure line names the cause' "$(cat "$W/stall.err")" 'stalled'
same 'a stalled tick prints no CHANGED/UNCHANGED line' "$(cat "$W/stall.out")" ''
if [ ! -e "$W/stall-board.json" ]; then pass 'a stalled tick leaves the previous board alone (it reads STALE)'; else fail 'a stalled tick wrote a board'; fi
same 'the tick is told its own deadline, inside the board bound' "$(cat "$W/argv-stall.log")" '30'

cat > "$W/bin/tick-stub-slow-full" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${TICK_FAST:-unset}" > "$TICK_ARGV_LOG"
[ "${TICK_FAST:-0}" = 1 ] || exec sleep 30
exec "$TICK_STUB_FAST_BIN" "$@"
STUB
chmod +x "$W/bin/tick-stub-slow-full"
fast_t0=$SECONDS
PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub-slow-full" TICK_STUB_FAST_BIN="$W/bin/tick-stub" BOARD_TICK_TIMEOUT_MS=3000 TICK_ARGV_LOG="$W/argv-fast.log" \
    BOARD_SESSIONS="$W/bin/sessions-empty.sh" GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
    node "$SUT" --doc "$DOC" --repo "$W/repo" --json "$W/fast-board.json" --changed >"$W/fast.out" 2>"$W/fast.err"
fast_rc=$?
same 'a tick slow only in the sections the board never reads lets --changed exit 0' "$fast_rc" 0
if [ $((SECONDS - fast_t0)) -lt 15 ]; then pass 'the fast tick finishes inside the board bound'; else fail 'the fast tick overran the board bound'; fi


printf '%s\n' 'return 3' > "$W/legid-fail.sh"
BOARD_LEGID="$W/legid-fail.sh" run >/dev/null; rc=$?
failerr="$(cat "$W/stderr.log")"
contains 'a failing label lookup still renders the board (rc 0)' "rc=$rc" 'rc=0'
contains 'a failing label lookup warns on stderr' "$failerr" 'worker labels unavailable'
contains 'a failing label lookup names why' "$failerr" 'the lookup failed'
TICK_STUB_FAIL=1 BOARD_LEGID="$W/legid-fail.sh" run >/dev/null

# shellcheck disable=SC2016  # the helper body is literal, evaluated by the board's bash
printf '%s\n' 'worker_label() { [ "$1" = N1 ] && printf N1; }' > "$W/legid-short.sh"
BOARD_LEGID="$W/legid-short.sh" run >/dev/null; rc=$?
shorterr="$(cat "$W/stderr.log")"
contains 'a short label lookup still renders the board (rc 0)' "rc=$rc" 'rc=0'
contains 'a short label lookup warns with the shortfall' "$shorterr" 'returned 1 of'

cat > "$W/bin/sessions-n5-alive.sh" <<STUB
claude_sessions() { printf '999\t${KP}-3300-N5-eps\tsonnet\ton\n'; }
STUB
out="$(BOARD_SESSIONS="$W/bin/sessions-n5-alive.sh" run)"; rc=$?

cat > "$W/bin/close-check-safe.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = --check ] || exit 2
echo "SAFE-TO-CLOSE: pid 999 (N5) has no live subtree or subagent; nothing was signalled"
STUB
cat > "$W/bin/close-check-busy.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = --check ] || exit 2
echo "WITHHELD: 1 process(es) still alive under claude pid 999"
echo "close-wrapped-worker: refusing to signal pid 999 - wrap-subtree-check.sh did not report CLOSABLE (see above); retry shortly" >&2
exit 6
STUB
chmod +x "$W/bin/close-check-safe.sh" "$W/bin/close-check-busy.sh"
BOARD_CLOSE_CHECK="$W/bin/close-check-safe.sh" BOARD_SESSIONS="$W/bin/sessions-n5-alive.sh" run >/dev/null
BOARD_CLOSE_CHECK="$W/bin/close-check-busy.sh" BOARD_SESSIONS="$W/bin/sessions-n5-alive.sh" run >/dev/null
BOARD_CLOSE_CHECK="$W/bin/no-such-close-check.sh" BOARD_SESSIONS="$W/bin/sessions-n5-alive.sh" run >/dev/null


cat > "$W/bin/sessions-fail.sh" <<'STUB'
claude_sessions() { return 1; }
STUB
out="$(BOARD_SESSIONS="$W/bin/sessions-fail.sh" run)"; rc=$?
contains 'an unavailable census still renders the board (rc 0)' "rc=$rc" 'rc=0'

out1="$(run --json "$W/changed-board.json" --changed)"; rc1=$?
same '--changed on the first render (nothing to compare against) reports CHANGED' "$out1" "CHANGED $W/changed-board.json"
contains '--changed rc is still 0' "rc=$rc1" 'rc=0'
out2="$(run --json "$W/changed-board.json" --changed)"
same '--changed on an identical re-render reports UNCHANGED' "$out2" "UNCHANGED $W/changed-board.json"
out3="$(TICK_STUB_FAIL=1 run --json "$W/changed-board.json" --changed)"
same '--changed after tick goes unavailable (fp now empty, prior fp was real) reports CHANGED' "$out3" "CHANGED $W/changed-board.json"

out4="$(run --json "$W/changed-census-board.json" --changed)"; rc4=$?
same 'census --changed: first render reports CHANGED' "$out4" "CHANGED $W/changed-census-board.json"
contains 'census --changed: rc is still 0' "rc=$rc4" 'rc=0'
out5="$(BOARD_SESSIONS="$W/bin/sessions-n5-alive.sh" run --json "$W/changed-census-board.json" --changed)"
same 'a WRAPPED worker gaining a live window flips CHANGED although tick-fp is unchanged' "$out5" "CHANGED $W/changed-census-board.json"
out6="$(BOARD_SESSIONS="$W/bin/sessions-n5-alive.sh" run --json "$W/changed-census-board.json" --changed)"
same 'the same still-open worker on a re-render reports UNCHANGED' "$out6" "UNCHANGED $W/changed-census-board.json"

run --json "$W/changed-cf.json" --changed >/dev/null
same 'ci/fleet --changed: an identical re-render reports UNCHANGED' "$(run --json "$W/changed-cf.json" --changed)" "UNCHANGED $W/changed-cf.json"
sed 's/"conclusion":"FAILURE"/"conclusion":"SUCCESS"/' "$W/open.json" > "$W/open-ci-moved.json"
same 'only a PR CI colour moving (failing to pending) flips --changed' "$(BOARD_TEST_GH_OPEN="$W/open-ci-moved.json" run --json "$W/changed-cf.json" --changed)" "CHANGED $W/changed-cf.json"
same 'and the moved CI colour, re-rendered again, reads UNCHANGED' "$(BOARD_TEST_GH_OPEN="$W/open-ci-moved.json" run --json "$W/changed-cf.json" --changed)" "UNCHANGED $W/changed-cf.json"
same 'only fleet capacity moving flips --changed' "$(BOARD_TEST_GH_OPEN="$W/open-ci-moved.json" TICK_STUB_FLEET=10/15 run --json "$W/changed-cf.json" --changed)" "CHANGED $W/changed-cf.json"
contains 'the stored tick fingerprint is still exactly tick'"'"'s' "$(cat "$W/changed-cf.json")" '"board_fp": "deadbeefdeadbeef"'

JD="$W/jira"
mkdir -p "$JD"
cat > "$W/bin/jira-stub" <<'STUB'
#!/usr/bin/env bash
printf 'project=%s args=%s\n' "${JIRA_PROJECT_KEY:-}" "$*" >> "$JIRA_ARGV_LOG"
[ "${JIRA_STUB_FAIL:-0}" -eq 0 ] || exit 1
v="$(printf '%s' "$*" | sed -n 's/.*fixVersion = "\([^"]*\)".*/\1/p')"  # gnu-ok: console kit is Linux-only
[ -f "$JIRA_DIR/$v.tsv" ] && cat "$JIRA_DIR/$v.tsv" || exit 1
STUB
chmod +x "$W/bin/jira-stub"
T="$(printf '\t')"
write_v100() {
    {
        printf ''"$KP"'-9001%sBug%sIn Progress%sfix the blocker cachyos-x8664-pid777777 now%sci,v1-blocker\n' "$T" "$T" "$T" "$T"
        printf ''"$KP"'-9002%sTask%sIN CI%snot a blocker%sci\n' "$T" "$T" "$T" "$T"
        printf ''"$KP"'-9003%sTask%sIn Review%sblocker two%sv1-blocker\n' "$T" "$T" "$T" "$T"
        printf ''"$KP"'-9004%sTask%sDone%sshipped a%sv1-blocker\n' "$T" "$T" "$T" "$T"
        printf ''"$KP"'-9005%sTask%sDone%sshipped b%s\n' "$T" "$T" "$T" "$T"
        printf ''"$KP"'-9006%sTask%sDone%sshipped c%sv1-blocker\n' "$T" "$T" "$T" "$T"
        [ "$1" -lt 4 ] || printf ''"$KP"'-9007%sTask%sDone%sshipped d%s\n' "$T" "$T" "$T" "$T"
    } > "$JD/v1.0.0.tsv"
}
write_v100 3
{
    printf ''"$KP"'-9101%sTask%sDone%sfirst%s\n' "$T" "$T" "$T" "$T"
    printf ''"$KP"'-9102%sTask%sTo Do%ssecond%sv1-blocker,residual\n' "$T" "$T" "$T" "$T"
    printf ''"$KP"'-9103%sTask%sClosed%sclosed one%s\n' "$T" "$T" "$T" "$T"
    printf ''"$KP"'-9104%sTask%swont do%swont one%s\n' "$T" "$T" "$T" "$T"
    printf ''"$KP"'-9105%sTask%sTo Do%sresidual open%scr-residual\n' "$T" "$T" "$T" "$T"
    printf ''"$KP"'-9106%sTask%sDone%sresidual done%sresidual\n' "$T" "$T" "$T" "$T"
    printf ''"$KP"'-9107%sTask%sWon'"'"'t Do%sresidual out%sresidual\n' "$T" "$T" "$T" "$T"
    printf ''"$KP"'-9108%sTask%sTo Do%sopen plain%s\n' "$T" "$T" "$T" "$T"
} > "$JD/v1.0.1.tsv"
DOCV="$B/HIMMEL-nextleg-2026-09-21V-chief-v.md"
sed 's/^epics: .*/&\nversions: v1.0.0, v1.0.1/' "$DOC" > "$DOCV"  # gnu-ok: console kit is Linux-only
runv() {
    PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" BOARD_JIRA="${BOARD_JIRA:-$W/bin/jira-stub}" \
        JIRA_ARGV_LOG="$W/jira-argv.log" JIRA_DIR="$JD" JIRA_PROJECT_KEY=HIMMEL \
        GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$DOCV" --repo "$W/repo" "$@" 2>"$W/stderr.log"
}
rm -f "$W/jira-argv.log"
runv --json "$W/v-board.json" >/dev/null; rc=$?
jargv="$(cat "$W/jira-argv.log" 2>/dev/null)"
contains 'a versions: line still renders a board (rc 0)' "rc=$rc" 'rc=0'
contains 'the versions fingerprint is stored in the board JSON' "$(cat "$W/v-board.json")" '"versions": "v1.0.0'
same 'one Jira call per version' "$(printf '%s\n' "$jargv" | grep -c .)" '2'
contains 'the CLI is asked by fixVersion JQL' "$jargv" 'fixVersion = "v1.0.0"'
contains 'the CLI is asked for labels' "$jargv" '--labels'
contains 'the CLI is asked for a high limit' "$jargv" '--limit 5000'
contains 'JIRA_PROJECT_KEY comes from the environment' "$jargv" 'project=HIMMEL'

JIRA_STUB_FAIL=1 runv >/dev/null; rc=$?
contains 'a failing Jira CLI still renders the board (rc 0)' "rc=$rc" 'rc=0'
for n in $(seq 9201 14200); do printf 'HIMMEL-%s%sTask%sTo Do%sbulk%s\n' "$n" "$T" "$T" "$T" "$T"; done > "$JD/v1.0.0.tsv"
runv >/dev/null; rc=$?
contains 'the capped render still exits 0' "rc=$rc" 'rc=0'
write_v100 3
BOARD_JIRA="$W/bin/no-such-jira" runv >/dev/null; rc=$?
contains 'a missing Jira CLI still renders the board (rc 0)' "rc=$rc" 'rc=0'

rm -f "$W/jira-argv.log"
JIRA_ARGV_LOG="$W/jira-argv.log" BOARD_JIRA="$W/bin/jira-stub" run --json "$W/nov-board.json" >/dev/null
contains 'no versions: line stores no release fingerprint' "$(cat "$W/nov-board.json")" '"versions": ""'
if [ ! -e "$W/jira-argv.log" ]; then pass 'no versions: line makes no Jira call'; else fail 'no versions: line made a Jira call'; fi

vc1="$(runv --json "$W/v-changed.json" --changed)"
same 'versions --changed: first render reports CHANGED' "$vc1" "CHANGED $W/v-changed.json"
vc2="$(runv --json "$W/v-changed.json" --changed)"
same 'versions --changed: an identical re-render reports UNCHANGED' "$vc2" "UNCHANGED $W/v-changed.json"
write_v100 4
vc3="$(runv --json "$W/v-changed.json" --changed)"
same 'a done count moving flips --changed although tick-fp is unchanged' "$vc3" "CHANGED $W/v-changed.json"
contains 'the stored tick fingerprint is left as tick computed it' "$(cat "$W/v-changed.json")" '"board_fp": "deadbeefdeadbeef"'
vc4="$(JIRA_STUB_FAIL=1 runv --json "$W/v-changed.json" --changed)"
same 'the CLI going unavailable flips --changed' "$vc4" "CHANGED $W/v-changed.json"
runv --json "$W/v-changed.json" --changed >/dev/null
sed -i 's/fix the blocker/renamed blocker/' "$JD/v1.0.0.tsv"  # gnu-ok: console kit is Linux-only
vc5="$(runv --json "$W/v-changed.json" --changed)"
same 'a retitled blocker flips --changed' "$vc5" "CHANGED $W/v-changed.json"
write_v100 3
printf 'garbled line without tabs\n' >> "$JD/v1.0.0.tsv"
runv >/dev/null; rc=$?
contains 'a partial Jira answer still renders the board (rc 0)' "rc=$rc" 'rc=0'
write_v100 3
printf ''"${KP}"'-9008%sTask%sTo Do%sno labels column\n' "$T" "$T" "$T" >> "$JD/v1.0.0.tsv"
runv >/dev/null

cat > "$W/bin/jira-rm-stub" <<'STUB'
#!/usr/bin/env bash
printf 'args=%s\n' "$*" >> "$JIRA_ARGV_LOG"
[ -f "${RM_STATE:-}" ] && cat "$RM_STATE"
exit "${RM_RC:-0}"
STUB
chmod +x "$W/bin/jira-rm-stub"
cat > "$W/rm-state.json" <<EOF
{"release":"R1","status":"OK","mode":"observe","versions":["v1","v2"],
 "leaks":{"unauthorized":["$KP-9201@v1"],"ruled_in_non_member":[]},"integrity":[],
 "burndown":{"v1":{"baseline":5,"baseline_open":3,"admitted_open":2,"emergency_open":1,"deferred_out":1},
             "v2":{"baseline":0,"baseline_open":0,"admitted_open":0,"emergency_open":0,"deferred_out":0}},
 "trend":{"2026-10-20":{"ruled":2},"2026-10-21":{"ruled":1,"out-of-band":1}}}
EOF
DOCR="$B/HIMMEL-nextleg-2026-09-21V-chief-r.md"
sed 's/^epics: .*/&\nrelease: R1/' "$DOC" > "$DOCR"  # gnu-ok: console kit is Linux-only
runr() {
    PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" BOARD_JIRA="$W/bin/jira-rm-stub" \
        JIRA_ARGV_LOG="$W/jira-argv.log" JIRA_PROJECT_KEY=HIMMEL \
        GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$DOCR" --repo "$W/repo" "$@" 2>"$W/stderr.log"
}
rm -f "$W/jira-argv.log"
RM_STATE="$W/rm-state.json" runr --json "$W/r-board.json" >/dev/null; rc=$?
contains 'a release: line still renders a board (rc 0)' "rc=$rc" 'rc=0'
same 'one release state call' "$(cat "$W/jira-argv.log" 2>/dev/null)" 'args=release state R1 --json'
lacks 'the release fingerprint is stored in the board JSON' "$(cat "$W/r-board.json")" '"versions": ""'
RM_STATE="$W/rm-state.json" runr --json "$W/r-chg.json" --changed >/dev/null
same 'an unchanged release state: --changed reports UNCHANGED' "$(RM_STATE="$W/rm-state.json" runr --json "$W/r-chg.json" --changed)" "UNCHANGED $W/r-chg.json"
sed 's/"out-of-band":1/"out-of-band":2/' "$W/rm-state.json" > "$W/rm-state-trend.json"
same 'a trend-only change: --changed reports CHANGED' "$(RM_STATE="$W/rm-state-trend.json" runr --json "$W/r-chg.json" --changed)" "CHANGED $W/r-chg.json"
RM_STATE="$W/rm-state.json" RM_RC=3 runr >/dev/null; rc=$?
contains 'a not-OK state (exit 3) still renders the board (rc 0)' "rc=$rc" 'rc=0'
RM_RC=1 runr >/dev/null; rc=$?
contains 'a failing release state call still renders the board (rc 0)' "rc=$rc" 'rc=0'

mkdir -p "$B/release/R1"
cat > "$B/release/R1/repair-held.json" <<EOF
{"release":"R1","held":3,"unfiled":0,"held_signature":"abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
 "classes":[{"class":"hand","question":"Who owns these hand edits?","keys":["$KP-9301","$KP-9302"],"commands":[]},
            {"class":"unbound","question":"Keep, add or move?","keys":["$KP-9303"],"commands":[]}]}
EOF
RM_STATE="$W/rm-state.json" runr >/dev/null; rc=$?
contains 'one row per class (rc 0)' "rc=$rc" 'rc=0'
RM_STATE="$W/rm-state.json" runr --json "$W/rp-chg.json" --changed >/dev/null
printf '%s\n' '{"release":"R1","held":2,"unfiled":0,"held_signature":"abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789","classes":[{"class":"unbound","question":"Keep, add or move?","keys":["'"${KP}"'-9303"],"commands":[]},{"class":"hand","question":"Who owns these hand edits?","keys":["'"${KP}"'-9399"],"commands":[]}]}' > "$B/release/R1/repair-held.json"
same 'the panel is display only: a held-file change leaves --changed UNCHANGED' "$(RM_STATE="$W/rm-state.json" runr --json "$W/rp-chg.json" --changed)" "UNCHANGED $W/rp-chg.json"
printf '%s\n' '{"release":"R1","held":1,"unfiled":0,"held_signature":"abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789","classes":[{"class":"unbound","question":"Keep, add or move?","keys":["'"${KP}"'-9303"],"commands":[]}]}' > "$B/release/R1/repair-held.json"
RM_STATE="$W/rm-state.json" runr >/dev/null
printf '%s\n' '{"release":"R1","held":0,"unfiled":0,"held_signature":"abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789","classes":[]}' > "$B/release/R1/repair-held.json"
RM_STATE="$W/rm-state.json" runr >/dev/null; rc=$?
contains 'zero classes hide the panel (the board still renders, rc 0)' "rc=$rc" 'rc=0'
printf 'not json\n' > "$B/release/R1/repair-held.json"
RM_STATE="$W/rm-state.json" runr >/dev/null; rc=$?
contains 'an unreadable held file is never fatal (rc 0)' "rc=$rc" 'rc=0'
rm -rf "$B/release"

M="$W/mf"
mkdir -p "$M"
printf '%s\n' '# console' '## Live state' 'epics: none' '' '## Results' > "$M/chief-m.md"
for n in 901 902; do printf '%s\n' "# worker N$n" '## Results' '- 10:00 LIVE — working' > "$M/$KP-9$n-N$n-x-RESUME.md"; done
MDOC="$M/chief-m.md"
MFLEET="$M/chief-m.fleet.json"
mrun() {
    PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
        GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$MDOC" --repo "$W/repo" "$@" 2>"$W/stderr.log"
}
mrun >/dev/null
lacks 'no manifest: tick gets no --workers (the RESUME-doc scan stays the fallback)' "$(cat "$W/argv.log")" "$M/$KP-9901"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N901","added":"2026-10-01T00:00:00Z"}]}\n' "$M/$KP-9901-N901-x-RESUME.md" > "$MFLEET"
mrun --changed >/dev/null
contains 'manifest present: tick is armed with the manifest workers' "$(cat "$W/argv.log")" "--workers $M/${KP}-9901-N901-x-RESUME.md"
lacks 'manifest present: a RESUME doc it does not list is not armed' "$(cat "$W/argv.log")" ''"${KP}"'-9902'
same 'manifest unchanged: --changed reports UNCHANGED' "$(mrun --changed)" "UNCHANGED $M/chief-m.board.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N901"},{"doc":"%s","label":"N902"}]}\n' "$M/${KP}-9901-N901-x-RESUME.md" "$M/${KP}-9902-N902-x-RESUME.md" > "$MFLEET"
same 'manifest gained a worker: --changed reports CHANGED' "$(mrun --changed)" "CHANGED $M/chief-m.board.json"
mrun --workers "$M/${KP}-9902-N902-x-RESUME.md" >/dev/null
contains 'an explicit --workers wins over the manifest' "$(cat "$W/argv.log")" "--workers $M/${KP}-9902-N902-x-RESUME.md"
lacks 'an explicit --workers wins over the manifest (manifest worker not armed)' "$(cat "$W/argv.log")" ''"${KP}"'-9901'
printf '%s\n' 'not json' > "$MFLEET"
mrun >/dev/null; rc=$?
contains 'an invalid manifest falls back to the scan, rc 0' "rc=$rc" 'rc=0'
contains 'an invalid manifest is reported on stderr, not silently ignored' "$(cat "$W/stderr.log")" 'fleet manifest'

LC="$W/leg-cost.jsonl"
lcrow() { printf '{"date":"%s","leg":"N1","ticket":"'"$KP"'-1","class":"%s","cost_eq":%s}\n' "$1" "$2" "$3"; }
TODAY="$(date +%F)"
{
    lcrow "$TODAY" shepherd 100000
    lcrow "$TODAY" shepherd 300000
    lcrow "$TODAY" impl 2000000
    lcrow 2020-01-01 shepherd 99999999
    printf 'not json\n'
} > "$LC"
WORKER_SESSION_COST_LEDGER="$LC" mrun >/dev/null; rc=$?
same 'cost line: render still succeeds, rc 0' "$rc" "0"
WORKER_SESSION_COST_LEDGER="$W/no-such-ledger.jsonl" mrun >/dev/null; rc=$?
same 'cost line: absent ledger, rc 0' "$rc" "0"
mkdir -p "$W/ledger-is-a-dir.jsonl"
WORKER_SESSION_COST_LEDGER="$W/ledger-is-a-dir.jsonl" mrun >/dev/null; rc=$?
same 'cost line: unreadable ledger, rc 0' "$rc" "0"
{ lcrow "$TODAY" constructor 5000; lcrow "$TODAY" __proto__ 7000; } > "$LC"
WORKER_SESSION_COST_LEDGER="$LC" mrun >/dev/null; rc=$?
printf 'not json\n' > "$LC"
WORKER_SESSION_COST_LEDGER="$LC" mrun >/dev/null; rc=$?

XD="$W/worker-digest"
mkdir -p "$XD"
NOWMS="$(( $(date +%s) * 1000 ))"
xrow() {
    printf '{"session":"%s-0000","model":"claude-sonnet-5-5","started_ts":%s,"status":"ok","exploration":{"tokens":%s,"sub_tokens":0,"reads":3,"searches":2,"cut":"%s"}}\n' "$1" "$4" "$2" "$3" > "$XD/$1-0000.json"
}
xrow aaaaaaa1 20000 edit "$NOWMS"
xrow aaaaaaa2 30000 edit "$NOWMS"
xrow aaaaaaa3 50000 commit "$NOWMS"
xrow aaaaaaa4 60000 edit "$NOWMS"
xrow aaaaaaa5 70000 edit "$NOWMS"
xrow aaaaaaa6 150000 edit "$NOWMS"
xrow bbbbbbb1 900000 none "$NOWMS"
xrow ccccccc1 800000 edit 1000
WORKER_SESSION_DIGEST_STATE_DIR="$XD" mrun >/dev/null; rc=$?
same 'exploration: render still succeeds, rc 0' "$rc" "0"
WORKER_SESSION_EXPLORATION_FLAG_TOKENS=55000 WORKER_SESSION_DIGEST_STATE_DIR="$XD" mrun >/dev/null; rc=$?
WORKER_SESSION_DIGEST_STATE_DIR="$W/no-such-dir" mrun >/dev/null; rc=$?
same 'exploration: absent state dir, rc 0' "$rc" "0"

mkdir -p "$W/repo/scripts/handover"
cat > "$W/repo/scripts/handover/queue-lock.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = status ] || exit 2
[ -n "${QL_STUB_STARTED:-}" ] || { echo free; exit 0; }
printf '{"session":"s","host":"h","handover":"x","started":"%s","heartbeat":"%s"}\n' "$QL_STUB_STARTED" "$QL_STUB_STARTED"
echo 'status: FRESH'; exit 11
STUB
FL="$W/leg-failures.jsonl"
frow() { printf '{"ts":"%s","leg":"%s","class":"%s","failure":"x","count":%s,"recovered":%s}\n' "$1" "$2" "$3" "$4" "$5"; }
{
    frow 2026-10-07T02:00:00Z N0 old/before-shift 9 false
    frow 2026-10-07T03:01:00Z N1 denied/guard-a 3 true
    frow 2026-10-07T03:02:00Z N2 denied/guard-a 2 false
    frow 2026-10-07T03:03:00Z N2 'suite/test-<b>x</b>.sh' 3 null
    echo 'not json'
} > "$FL"
{
    printf '{"ts":"2026-10-07T02:30:00Z","class":"denied/guard-a","legs":1,"decision":"commented","ticket":"'"$KP"'-1"}\n'
    printf '{"ts":"2026-10-07T03:04:00Z","class":"denied/guard-a","legs":2,"decision":"filed","ticket":"'"$KP"'-4799"}\n'
} > "$W/failure-routes.log.jsonl"
mkdir -p "$M/failure-loop"
printf '%s\n' '# memory inbox' '- one' '- two' > "$M/failure-loop/memory-inbox.md"
QL_STUB_STARTED=2026-10-07T03:00:00Z mrun >/dev/null; rc=$?
same 'failures panel: render succeeds, rc 0' "$rc" "0"
cat > "$HIMMEL_EVAL_RUNS_LEDGER" <<'RATES'
{"eval":"leg-trajectory","run_id":"s1","status":"ok","ts":"2026-10-07T03:01:00Z","lane":"claudex","model":"gpt-6.1-sol","meta":{"leg":"N1","tool_health":[{"agent":{"id":"main","model":"gpt-6.1-sol"},"tool":"Bash","calls":50,"failures":5,"errors":0,"denials":5,"classes":{"denied/guard-a":5}}]}}
RATES
printf '%s\n' '{"ts":"2026-10-07T03:01:00Z","session":"s1","agent":{"id":"main"},"leg":"N1","class":"denied/guard-a","failure":"denied","count":5,"recovered":true}' > "$FL"
QL_STUB_STARTED=2026-10-07T03:00:00Z mrun >/dev/null
QL_STUB_STARTED=2026-10-07T00:00:00Z mrun >/dev/null
: > "$HIMMEL_EVAL_RUNS_LEDGER"
: > "$FL"
QL_STUB_STARTED=2026-10-07T03:00:00Z mrun >/dev/null
mrun >/dev/null; rc=$?
same 'failures panel: no lock start, rc 0' "$rc" "0"
mkdir -p "$W/fl-dir"
QL_STUB_STARTED=2026-10-07T03:00:00Z HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$W/fl-dir" mrun >/dev/null; rc=$?
same 'failures panel: unreadable ledger, rc 0' "$rc" "0"
QL_STUB_STARTED=2026-10-07T03:00:00Z HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$W/fl-dir" mrun >/dev/null; rc=$?
same 'failures panel: worker-session unreadable ledger, rc 0' "$rc" "0"
for i in $(seq 1 12); do frow 2026-10-07T03:10:00Z "N$i" "c/k$(printf '%02d' "$i")" 1 false; done > "$FL"
QL_STUB_STARTED=2026-10-07T03:00:00Z mrun >/dev/null
: > "$FL"

mkdir -p "$W/repo/scripts/observability"
cp "$HERE/../../observability/suite-flake-summary.sh" "$W/repo/scripts/observability/suite-flake-summary.sh"
export SUITE_FLAKE_LEDGER="$W/suite-flake.jsonl" SUITE_FLAKE_REPO_ID=board-test-repo
fknow=$(date +%s)
fk() { printf '{"v":1,"ts":%s,"host":"h","source":"run-shell-tests","kind":"flake","suite":"%s","repo":"%s","case":"c","rc":1,"sha":"s","run":"1"}\n' "$1" "$2" "$3"; }
rm -f "$SUITE_FLAKE_LEDGER"
mrun >/dev/null
{
    fk $((fknow - 100)) test-x.sh board-test-repo
    fk $((fknow - 200)) test-x.sh board-test-repo
    fk $((fknow - 300)) 'test-<b>.sh' board-test-repo
    fk $((fknow - 400)) test-other.sh other-repo
    fk $((fknow - 20 * 86400)) test-old.sh board-test-repo
} > "$SUITE_FLAKE_LEDGER"
mrun >/dev/null; rc=$?
same 'flakes panel: render succeeds, rc 0' "$rc" "0"
rm -f "$SUITE_FLAKE_LEDGER"; mkdir -p "$SUITE_FLAKE_LEDGER"
mrun >/dev/null; rc=$?
same 'flakes panel: unreadable ledger, rc 0' "$rc" "0"
rmdir "$SUITE_FLAKE_LEDGER"
rm -f "$W/repo/scripts/observability/suite-flake-summary.sh"
mrun >/dev/null

mkdir -p "$W/repo/scripts/insights"
cat > "$W/repo/scripts/insights/self-review.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$RED_STUB_ARGS"
printf 'merges: 9\nfix-share: fix=5 feat=2 share=55%%\nguard-churn: 1\ncompaction-share: compacted=0 runs=0 share=0%%\nsprawl: none\nred-main: 3\n'
exit "${RED_STUB_RC:-0}"
STUB
export RED_STUB_ARGS="$W/red-stub.args"
mrun --json "$W/red.json" >/dev/null; rc=$?
same 'red-main panel: render succeeds, rc 0' "$rc" "0"
same 'red-main panel: self-review.sh runs over the last 30 days of this checkout' "$(cat "$RED_STUB_ARGS" 2>/dev/null)" "--repo $W/repo --since 30.days.ago"
same 'red-main panel: the JSON model carries the count' "$(node -e 'console.log(JSON.stringify(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).red_main))' "$W/red.json")" '{"days":30,"merges":3}'
RED_STUB_RC=1 mrun --json "$W/red.json" >/dev/null; rc=$?
same 'red-main panel: a failing self-review.sh, rc 0' "$rc" "0"
same 'red-main panel: a failing self-review.sh gives a null count in the JSON' "$(node -e 'console.log(JSON.stringify(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).red_main))' "$W/red.json")" '{"days":30,"merges":null}'
rm -f "$W/repo/scripts/insights/self-review.sh"
mrun >/dev/null

mkdir -p "$W/project"
proj_real="$(cd "$W/project" && pwd -P)"
repo_real="$(cd "$W/repo" && pwd -P)"
DOCP="$B/HIMMEL-nextleg-2026-09-21V-chief-p.md"
# shellcheck disable=SC2016  # backtick spans, literal fixture text
{ printf '%s\n' '> The project this console is FOR is **`'"$W/project"'`** — you'; cat "$DOC"; } > "$DOCP"
: > "$W/gh-cwd.log"
GH_CWD_LOG="$W/gh-cwd.log" run --doc "$DOCP" >/dev/null
same 'a foreign console runs every gh call in its project' "$(sort -u "$W/gh-cwd.log")" "$proj_real"
contains 'tick still gets --repo (himmel), not the project' "$(cat "$W/argv.log")" "--repo $W/repo "
# shellcheck disable=SC2016  # backtick spans, literal fixture text
{ printf '%s\n' '> The project this console is FOR is **`none — this console runs in the himmel checkout itself`** — you'; cat "$DOC"; } > "$DOCP"
: > "$W/gh-cwd.log"
GH_CWD_LOG="$W/gh-cwd.log" run --doc "$DOCP" >/dev/null
same 'a himmel console (project line reads none) runs gh in --repo' "$(sort -u "$W/gh-cwd.log")" "$repo_real"
# shellcheck disable=SC2016  # backtick spans, literal fixture text
{ printf '%s\n' '> The project this console is FOR is **`'"$W/gone"'`** — you'; cat "$DOC"; } > "$DOCP"
: > "$W/gh-cwd.log"
GH_CWD_LOG="$W/gh-cwd.log" run --doc "$DOCP" >/dev/null
same 'a recorded project that is gone never falls back to --repo' "$(cat "$W/gh-cwd.log")" ''

BL="$W/bank-lift-show.txt"
same 'bank lift: no lift renders, rc 0' "$rc" "0"
printf '{\n  "window": "seven_day",\n  "until": 1791000000,\n  "standing": false,\n  "account": "0123456789abcdef"\n}\nusage-lift: VALID\n' > "$BL"
printf '{"window":"seven_day","until":1791000000,"standing":true}\nusage-lift: VALID\n' > "$BL"
printf 'usage-lift: INVALID: <b>x</b>\n' > "$BL"
printf 'garbage\n' > "$BL"
# shellcheck disable=SC1091
. "$HERE/../../lib/usage-cache-identity.sh"
FL="$W/follow"; mkdir -p "$FL/home"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-lift-follow-a"}}' > "$FL/a.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-lift-follow-b"}}' > "$FL/b.json"
FHA="$(current_account_hash "$FL/a.json")"; FHB="$(current_account_hash "$FL/b.json")"
FRESET=$(( $(date +%s) + 86400 ))
printf '{"account":"%s","five_hour":{"utilization":10},"seven_day":{"utilization":90,"resets_at":%s}}' "$FHB" "$FRESET" > "$FL/cache.json"
printf '{"window":"seven_day","until":%s,"standing":true,"account":"%s","set_by":"%s","set_at":"x"}' "$FRESET" "$FHA" "$(id -un)" > "$FL/lift.json"
chmod 600 "$FL/lift.json"

CLOUD_PRS="$W/cloud-liveness-prs.json"
sed -e "s/@@KP@@/$KP/g" -e "s/@@kp@@/$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')/g" "$HERE/fixtures/cloud-liveness-prs.json" > "$CLOUD_PRS"
printf '%s\n' '#!/bin/sh' "cat '$CLOUD_PRS'" > "$W/bin/cloud-gh"
printf '%s\n' '#!/bin/sh' "printf '%s\n' 'aaaa	refs/heads/main'" > "$W/bin/cloud-git"
printf '%s\n' '#!/bin/sh' 'exit 1' > "$W/bin/cloud-gh-down"
chmod +x "$W/bin/cloud-gh" "$W/bin/cloud-git" "$W/bin/cloud-gh-down"
printf '%s\t%s\t%s\t%s\n' \
    '2026-10-10T15:56:20' $KP-5077 session_012yMgxSaSskpLb4qrfXBhk1 'claude --teleport session_012yMgxSaSskpLb4qrfXBhk1' \
    '2026-10-10T15:56:43' $KP-4657 session_01BCqPMDHjUE9Z52yEy3J3Uf 'claude --teleport session_01BCqPMDHjUE9Z52yEy3J3Uf' \
    '2026-10-10T15:56:54' $KP-4686 session_0173H75dC4x9nZ7JdeLqYoMc 'claude --teleport session_0173H75dC4x9nZ7JdeLqYoMc' \
    > "$M/cloud-sessions.tsv"
rm -f "$M/cloud-sessions.tsv"
cstate="$(node --input-type=module -e "import { evaluate } from '$HERE/cloud-liveness.mjs'; const now = Date.parse('2026-10-10T16:30:00Z'); console.log(evaluate({ sessions: [{ ticket: 'HIMMEL.1', session: 's', launched: now - 600 * 60000 }], prs: [], heads: ['himmelx1-foo'], now })[0].state);")"
contains 'cloud: a ticket is matched literally, never as a pattern' "$cstate" 'no-branch'

out="$(run --json "$W/live-only-board.json")"; rc=$?
contains 'live page: the tick fingerprint stays in the board JSON' "$(cat "$W/live-only-board.json")" '"board_fp": "deadbeefdeadbeef"'

usage_txt="$(node "$SUT" --help 2>&1)"; rc=$?
same 'the usage line exits 2 (a usage error)' "rc=$rc" 'rc=2'
contains 'usage line names the <worker doc> placeholder' "$usage_txt" '--workers "<worker doc> ..."'
lacks 'usage line carries the old word nowhere' "$usage_txt" 'leg'

S="$W/size"
mkdir -p "$S"
printf '%s\n' '# console' '## Live state' 'epics: none' '' '## Results' '- 10:10 S LIVE sent to prev: 2 of 25 quoted back' > "$S/chief-s.md"
pad300="$(printf '%300s' '' | tr ' ' w)"
mf=''
for n in $(seq 701 725); do
    f="$S/$KP-6$n-N$n-work-2026-10-16-RESUME.md"
    succb=''
    [ "$n" -le 702 ] && succb='- 10:04 LIVE — SUCCESSION accepted: chief-s replaces chief-prev'
    printf '%s\n' "# worker N$n" '## Results' "- 10:00 LIVE — building ${pad300}" ${succb:+"$succb"} "- 11:00 FINDING — question ${pad300}" > "$f"
    mf="$mf{\"doc\":\"$f\",\"label\":\"N$n\"},"
done
for n in $(seq 801 815); do
    f="$S/$KP-7$n-judge-j$n-2026-10-16-RESUME.md"
    if [ $((n % 2)) -eq 0 ]; then tailb="- 12:00 WRAPPED — verdict sent ${pad300}"; else tailb="- 12:00 VERDICT /x/verdicts/j$n.md — GO for 2$n ${pad300}"; fi
    printf '%s\n' "# judge j$n" '## Results' '- 11:00 LIVE — reading the diff' "$tailb" > "$f"
    mf="$mf{\"doc\":\"$f\",\"label\":\"j$n\"},"
done
printf '{"schema":1,"workers":[%s]}\n' "${mf%,}" > "$S/chief-s.fleet.json"
slocks=''; stails=''
for n in $(seq 701 725); do slocks="${slocks}N$n:FRESH,"; stails="${stails}N$n:FINDING,"; done
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "TICK 12:34 hb=skip workers=%s usage=5h8/wk42/codex=? tails=%s fleet=25/25 gql=4321/13:00"\nprintf "%%s\\n" board-fp=feedfacefeedface\n' "${slocks%,}" "${stails%,}" > "$W/bin/tick-stub-size"
chmod +x "$W/bin/tick-stub-size"
PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub-size" TICK_ARGV_LOG="$W/argv.log" \
    BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
    GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
    node "$SUT" --doc "$S/chief-s.md" --repo "$W/repo" >/dev/null 2>"$W/stderr.log"

write_v100 3
rm -f "${DOCV%.md}.board.json"
runv --json "$W/board.json" >/dev/null; rc=$?
contains '--json: rc 0' "rc=$rc" 'rc=0'
jtxt="$(cat "$W/board.json" 2>/dev/null)"
contains '--json <path> leaves no board.json beside the console doc (only the named path is written)' "$([ -e "${DOCV%.md}.board.json" ] && echo present || echo absent)" 'absent'
jcheck() {
    if printf '%s' "$jtxt" | node -e 'let s="";process.stdin.on("data",(d)=>s+=d).on("end",()=>{let M;try{M=JSON.parse(s)}catch{process.exit(1)}process.exit(eval(process.argv[1])?0:1)})' "$2"; then pass "$1"; else fail "$1"; fi
}
jcheck '--json: schema himmel.board/1' 'M.schema === "himmel.board/1"'
jcheck '--json: legend keys for stage, state, verb, ci, budget and failure' '["stage","state","verb","ci","budget","failure"].every((k) => M.legend[k] && Object.values(M.legend[k]).every((v) => v.color && v.label))'
jcheck '--json: one recommendation per report card' '["velocity","health","tools","roadmap"].every((k) => typeof M.cards[k].recommendation === "string" && M.cards[k].recommendation.length > 0)'
jcheck '--json: milestones keep done/total and add open and residual per fixVersion' 'M.milestones.length === 2 && M.milestones[0].version === "v1.0.0" && M.milestones[0].done === 3 && M.milestones[0].total === 6 && M.milestones[1].done === 2 && M.milestones[1].total === 5 && M.milestones[0].open === 3 && M.milestones[0].residual === 0 && M.milestones[1].open === 3 && M.milestones[1].residual === 2'
jcheck '--json: roadmap recommendation names the open blockers' 'M.cards.roadmap.recommendation.includes("HIMMEL" + "-9001")'
jcheck '--json: every live worker is a row with a state and stage' 'M.workers.some((l) => l.worker === "N3" && l.state === "ready-for-go" && l.stage === "ready") && M.workers.every((l) => l.state && l.stage)'
jcheck '--json: a READY worker is a go need' 'M.needs_you.some((n) => n.worker === "N3" && n.verb === "go")'
jcheck '--json: the go need command carries the merge contract as one shell word, so a paste is refused by go.sh instead of parsed as a pipeline' 'M.needs_you.some((n) => n.worker === "N3" && n.command === "bash scripts/handover/chief-kit/go.sh --contract yes-or-no 2001 0123456789abcdef")'
jcheck '--json: finished workers are counted, not listed' 'M.console.archive_legs >= 2 && !M.workers.some((l) => l.worker === "N4" || l.worker === "N5")'
for secret in aaaa1111 pid111111 pid777777 cafe1919 x8664; do
    lacks "--json: no nonce/lock-token text: $secret" "$jtxt" "$secret"
done

BOARD_SESSIONS="$W/bin/sessions-n5-alive.sh" BOARD_CLOSE_CHECK="$W/bin/no-such-close-check.sh" run --json "$W/n5-board.json" >/dev/null; rc=$?
same '--json: the worker-wording render exits 0' "rc=$rc" 'rc=0'
jtxt="$(cat "$W/n5-board.json" 2>/dev/null)"
jcheck '--json: a BLOCKED worker need reads clear the BLOCKED worker' 'M.needs_you.some((n) => n.worker === "N7" && n.action === "clear the BLOCKED worker")'
jcheck '--json: a still-open WRAPPED worker need reads close the worker window' 'M.needs_you.some((n) => n.worker === "N5" && n.action === "close the worker window")'
jcheck '--json: the health line counts workers, never the pre-rename word' '/workers? need you/.test(M.cards.health.recommendation) && !/\bleg/.test(M.cards.health.recommendation)'

TX="$W/tx"
mkdir -p "$TX"
txmsg() {
    printf '{"type":"assistant","timestamp":"2026-10-16T%s.000Z","message":{"id":"%s","usage":{"input_tokens":1000,"cache_read_input_tokens":100000,"cache_creation_input_tokens":10000,"output_tokens":1000}}}\n' "$2" "$1"
}
{
    printf '%s\n' '{"type":"custom-title","customTitle":"chief-s","sessionId":"s1"}'
    txmsg m1 10:00:00; txmsg m1 10:00:01; txmsg m2 10:05:00; txmsg m3 11:30:00
} > "$TX/succ.jsonl"
{
    printf '%s\n' '{"type":"custom-title","customTitle":"chief-prev","sessionId":"s0"}'
    txmsg m9 09:50:00; txmsg m10 10:03:00; txmsg m11 10:30:00
} > "$TX/pred.jsonl"
printf '%s\n' '{"type":"custom-title","customTitle":"someone-else","sessionId":"s9"}' "$(txmsg m50 10:01:00)" > "$TX/other.jsonl"
TZ=UTC BOARD_TRANSCRIPTS="$TX" PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub-size" TICK_ARGV_LOG="$W/argv.log" \
    BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
    GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
    node "$SUT" --doc "$S/chief-s.md" --repo "$W/repo" --json "$S/board.json" >/dev/null 2>"$W/stderr.log"
jtxt="$(cat "$S/board.json" 2>/dev/null)"
jcheck '--json: console cost sums its own messages once each' 'M.trends.console_cost.eq === 108000 && M.trends.console_cost.messages === 3'
jcheck '--json: console cost has an hourly trend' 'M.trends.console_cost.hourly.length === 2 && M.trends.console_cost.hourly[0].eq === 72000 && M.trends.console_cost.hourly[1].eq === 36000'
jcheck '--json: console cost sits next to fleet spend' '"fleet_eq" in M.trends.console_cost'
jcheck '--json: succession is a tool-eval row' 'M.trends.tools.length === 1 && M.trends.tools[0].tool === "chief-succession" && M.trends.tools[0].from === "chief-prev" && M.trends.tools[0].to === "chief-s"'
jcheck '--json: succession counts both sessions from successor start to LIVE' 'M.trends.tools[0].turns === 3 && M.trends.tools[0].eq === 108000 && M.trends.tools[0].wall_min === 10'
jcheck '--json: succession counts workers quoted back vs silent' 'M.trends.tools[0].legs_quoted === 2 && M.trends.tools[0].legs_silent === 23'
jcheck '--json: succession passes against the target with a recommendation' 'M.trends.tools[0].pass === true && M.trends.tools[0].target.eq === 457000 && M.trends.tools[0].target.turns === 20 && M.trends.tools[0].recommendation.length > 0'

CL="$W/crloop"
mkdir -p "$CL/mirror/HIMMEL"
ago() { date -u -d "$1 days ago" +%Y-%m-%dT%H:%M:%SZ; }
printf '%s\n' '# console' '## Live state' 'epics: none' '' '## Results' > "$CL/chief-c.md"
printf '[{"number":3001,"title":"a","mergedAt":"%s","headRefName":"feat/a"},{"number":3002,"title":"b","mergedAt":"%s","headRefName":"feat/b"},{"number":3003,"title":"c","mergedAt":"%s","headRefName":"feat/c"}]\n' \
    "$(ago 1)" "$(ago 2)" "$(ago 10)" > "$CL/merged.json"
{
    for h in h1 h1 h2 h3; do printf '{"kind":"score","ts":"%s","branch":"feat/a","head":"%s","model":"m","critical":0,"important":0,"suggestions":0}\n' "$(ago 1)" "$h"; done
    printf '{"kind":"score","ts":"%s","branch":"feat/b","head":"h4","model":"m","critical":0,"important":0,"suggestions":0}\n' "$(ago 2)"
    for h in o1 o2 o3 o4 o5; do printf '{"kind":"score","ts":"%s","branch":"feat/c","head":"%s","model":"m","critical":0,"important":0,"suggestions":0}\n' "$(ago 10)" "$h"; done
    printf '{"kind":"preflight","ts":"%s","branch":"feat/a","head":"h1","hits":[{"class":"x","state":"fixed"},{"class":"y","state":"waived"}],"hit_n":2,"fixed":1,"waived":1,"checked":0}\n' "$(ago 1)"
    printf '{"kind":"preflight","ts":"%s","branch":"feat/b","head":"h4","hits":[],"hit_n":0,"fixed":0,"waived":0,"checked":0}\n' "$(ago 2)"
} > "$CL/ledger.jsonl"
mirror_issue() {
    {
        printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "%s"\nlabels: %s\nfixVersions: %s\n' "$1" "$4" "${7:-$4}" "$2" "$3"
        printf 'created: "%s"\nupdated: "%s"\nresolution: null\n' "$(ago "$5")" "$(ago 0)"
        [ -z "${6:-}" ] || printf 'resolved: "%s"\n' "$(ago "$6")"
        printf -- '---\n\n# %s: t\n' "$1"
    } > "$CL/mirror/HIMMEL/$1.md"
}
mirror_issue $KP-9101 '["residual"]' '["v1.1.3"]' 'To Do' 2
mirror_issue $KP-9102 '["residual-depth-1"]' '["v1.1.3"]' 'To Do' 3
mirror_issue $KP-9103 '["residual"]' '["v1.1.3"]' 'Done' 20
mirror_issue $KP-9104 '["restructure-class-x"]' '[]' 'To Do' 20
mirror_issue $KP-9106 '["residual"]' '["v1.1.3"]' 'Closed' 20 1 Done
mirror_issue $KP-9105 '["theme"]' '["v1.1.3"]' 'To Do' 1
for n in $(seq 9110 9125); do mirror_issue "HIMMEL-$n" '["residual"]' '["v1.1.4"]' 'To Do' 30; done
crrun() {
    PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" CR_LEDGER="${CL_LEDGER:-$CL/ledger.jsonl}" BOARD_MIRROR="${CL_MIRROR:-$CL/mirror/HIMMEL}" \
        GH_OPEN="$W/open.json" GH_MERGED="${CL_MERGED:-$CL/merged.json}" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$CL/chief-c.md" --repo "$W/repo" --json "$CL/board.json" 2>"$W/stderr.log"
}
crrun >/dev/null; rc=$?
contains 'cr-loop: rc 0' "rc=$rc" 'rc=0'
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
jcheck 'cr-loop --json: rounds per merged PR are distinct score heads per branch, in the window (mean 2, p90 3)' 'M.trends.cr_loop.rounds.prs === 2 && M.trends.cr_loop.rounds.mean === 2 && M.trends.cr_loop.rounds.p90 === 3'
jcheck 'cr-loop --json: preflight hits per PR (2 hits over 2 PRs)' 'M.trends.cr_loop.preflight.hits === 2 && M.trends.cr_loop.preflight.per_pr === 1'
jcheck 'cr-loop --json: residual inflow counts residual-labelled tickets created in the window, not other labels' 'M.trends.cr_loop.residual.inflow === 2'
jcheck 'cr-loop --json: a Done residual with no resolved date makes outflow and net n/a (null), never the updated proxy' 'M.trends.cr_loop.residual.outflow === null && M.trends.cr_loop.residual.net === null && M.trends.cr_loop.residual.outflow_note.includes("resolved date")'
jcheck 'cr-loop --json: residual slots per version against the 15 soft cap' 'M.trends.cr_loop.versions.find((v) => v.version === "v1.1.3").slots === 2 && M.trends.cr_loop.versions.find((v) => v.version === "v1.1.4").slots === 16 && M.trends.cr_loop.soft_cap === 15'
jcheck 'cr-loop --json: over the soft cap is flagged, under it is not' 'M.trends.cr_loop.versions.find((v) => v.version === "v1.1.4").over === true && M.trends.cr_loop.versions.find((v) => v.version === "v1.1.3").over === false'
jcheck 'cr-loop --json: open restructure tickets' 'M.trends.cr_loop.restructure_open === 1'
jcheck 'cr-loop --json: the plan section 1 numbers are the before row' 'M.trends.cr_loop.before.rounds_mean === 2.71 && M.trends.cr_loop.before.rounds_p90 === 5 && M.trends.cr_loop.before.residuals_per_merged_pr === 0.41'
mirror_issue ${KP}-9103 '["residual"]' '["v1.1.3"]' 'Done' 20 1
crrun >/dev/null
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
jcheck 'cr-loop --json: with a resolved date in the window, outflow is counted and net is inflow minus outflow' 'M.trends.cr_loop.residual.outflow === 1 && M.trends.cr_loop.residual.net === 1'
CL_LEDGER="$W/none.jsonl" CL_MIRROR="$W/none" crrun >/dev/null; rc=$?
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
contains 'cr-loop: an absent ledger and mirror never fail the render (rc 0)' "rc=$rc" 'rc=0'
jcheck 'cr-loop --json: absent ledger and mirror read n/a (null), the before row stays' 'M.trends.cr_loop.rounds.mean === null && M.trends.cr_loop.residual.inflow === null && M.trends.cr_loop.before.rounds_mean === 2.71'
jcheck 'cr-loop --json: no preflight rows yet (S1 not landed) is n/a, not zero' 'M.trends.cr_loop.preflight.per_pr === null'

crrun >/dev/null; rc=$?
contains 'cr-loop adoption run: rc 0' "rc=$rc" 'rc=0'
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
jcheck 'cr-loop --json: preflight adoption is PRs with a pass over merged PRs' 'M.trends.cr_loop.preflight.prs === 2 && M.trends.cr_loop.preflight.merged === 2'
printf '{"kind":"score","ts":"%s","branch":"feat/a","head":"h1","model":"m","critical":0,"important":0,"suggestions":0}\n' "$(ago 1)" > "$CL/ledger-nopre.jsonl"
CL_LEDGER="$CL/ledger-nopre.jsonl" crrun >/dev/null; rc=$?
contains 'cr-loop no-preflight run: rc 0' "rc=$rc" 'rc=0'
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
jcheck 'cr-loop --json: a readable ledger with no preflight pass reads adoption 0 of the merged PRs, hits per PR stays n/a' 'M.trends.cr_loop.preflight.prs === 0 && M.trends.cr_loop.preflight.merged === 2 && M.trends.cr_loop.preflight.per_pr === null'
CL_DEF="$CL/ledger-deferred.jsonl"
{
    printf '{"kind":"finding","ts":"%s","branch":"feat/a","head":"h1","finding_id":"f1","verdict":"deferred","deferred_to":"'"$KP"'-9101"}\n' "$(ago 1)"
    printf '{"kind":"finding","ts":"%s","branch":"feat/a","head":"h2","finding_id":"f2","verdict":"deferred","deferred_to":"'"$KP"'-9105"}\n' "$(ago 1)"
    printf '{"kind":"amend","ts":"%s","branch":"feat/a","head":"h3","finding_id":"f1","set":{"deferred_to":"'"$KP"'-9101"}}\n' "$(ago 1)"
    printf '{"kind":"finding","ts":"%s","branch":"feat/a","head":"h3","finding_id":"f3","verdict":"deferred","deferred_to":"'"$KP"'-9110"}\n' "$(ago 1)"
    printf '{"kind":"finding","ts":"%s","branch":"feat/b","head":"h4","finding_id":"f5","verdict":"deferred","deferred_to":"'"$KP"'-9107"}\n' "$(ago 1)"
    printf '{"kind":"finding","ts":"%s","branch":"feat/b","head":"h4","finding_id":"f6","verdict":"deferred","deferred_to":"'"$KP"'-9108"}\n' "$(ago 1)"
    printf '{"kind":"finding","ts":"%s","branch":"feat/x","head":"hx","finding_id":"f4","verdict":"deferred","deferred_to":"'"$KP"'-9102"}\n' "$(ago 1)"
    printf '{"kind":"amend","ts":"%s","branch":"","target_head":"h5","finding_id":"f7","set":{"verdict":"deferred","deferred_to":"'"$KP"'-9301"}}\n' "$(ago 1)"
    printf '{"kind":"finding","ts":"%s","branch":"feat/a","head":"h5","finding_id":"f7","verdict":"open"}\n' "$(ago 1)"
} > "$CL_DEF"
mirror_issue $KP-9107 '["theme"]' '["v1.1.3"]' 'To Do' 2
mirror_issue $KP-9108 '["theme"]' '["v1.1.3"]' 'To Do' 2
mirror_issue $KP-9301 '["theme"]' '["v1.1.3"]' 'To Do' 2
CL_LEDGER="$CL_DEF" crrun >/dev/null; rc=$?
contains 'cr-loop deferred-keys run: rc 0' "rc=$rc" 'rc=0'
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
jcheck 'cr-loop --json: residuals per merged PR count distinct deferred_to keys created in the window (5 keys, 2 PRs; one recorded only by an amend row with an empty branch), labelled or not' 'M.trends.cr_loop.residual.per_merged_pr === 2.5'
jcheck 'cr-loop --json: labelled share is the residual-labelled part of those keys (1 of 5)' 'M.trends.cr_loop.residual.labelled_share === 0.2'

mkdir -p "$CL/tune"
: > "$CL/tune/proposals-$(ago 20 | cut -c1-10).md"
: > "$CL/tune/proposals-$(ago 30 | cut -c1-10).md"
sed -i "s/^updated: .*/updated: \"$(ago 3)\"/" "$CL/mirror/HIMMEL/$KP-9104.md"  # gnu-ok: console kit is Linux-only
CR_TUNE_DIR="$CL/tune" crrun >/dev/null
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
jcheck 'cr-loop cadence --json: proposals 20 days old is stale (newest file wins)' 'M.trends.cr_loop.cadence.proposals_days === 20 && M.trends.cr_loop.cadence.proposals_stale === true'
jcheck 'cr-loop cadence --json: a restructure ticket updated 3 days ago is fresh' 'M.trends.cr_loop.cadence.restructure_days === 3 && M.trends.cr_loop.cadence.restructure_stale === false'
: > "$CL/tune/proposals-$(ago 0 | cut -c1-10).md"
CR_TUNE_DIR="$CL/tune" crrun >/dev/null
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
jcheck 'cr-loop cadence --json: a proposals file from today is fresh' 'M.trends.cr_loop.cadence.proposals_days === 0 && M.trends.cr_loop.cadence.proposals_stale === false'
sed -i "s/^updated: .*/updated: \"$(ago 12)\"/; s/^created: .*/created: \"$(ago 20)\"/" "$CL/mirror/HIMMEL/${KP}-9104.md"  # gnu-ok: console kit is Linux-only
CR_TUNE_DIR="$CL/tune" crrun >/dev/null
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
jcheck 'cr-loop cadence --json: a restructure ticket untouched 12 days is stale' 'M.trends.cr_loop.cadence.restructure_days === 12 && M.trends.cr_loop.cadence.restructure_stale === true'
CR_TUNE_DIR="$W/none" CL_MIRROR="$W/none" crrun >/dev/null; rc=$?
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
contains 'cr-loop cadence: no proposals dir and no mirror never fail the render (rc 0)' "rc=$rc" 'rc=0'
jcheck 'cr-loop cadence --json: nothing ever run is null days and stale' 'M.trends.cr_loop.cadence.proposals_days === null && M.trends.cr_loop.cadence.proposals_stale === true && M.trends.cr_loop.cadence.restructure_days === null && M.trends.cr_loop.cadence.restructure_stale === true'

HB="$W/handover-conf"
mkdir -p "$HB/conf" "$HB/empty-conf" "$HB/conf-root/.ledger" "$HB/conf-root/cr-tune" "$HB/env-root/.ledger" "$HB/env-root/cr-tune" "$HB/override-tune"
printf 'HANDOVER_DIR=%s   # note\n' "$HB/conf-root" > "$HB/conf/himmel.conf"
{ lcrow "$TODAY" shepherd 100000; lcrow "$TODAY" impl 200000; } > "$HB/conf-root/.ledger/leg-cost.jsonl"
lcrow "$TODAY" shepherd 100000 > "$HB/env-root/.ledger/leg-cost.jsonl"
{ lcrow "$TODAY" shepherd 1; lcrow "$TODAY" shepherd 2; lcrow "$TODAY" shepherd 3; } > "$HB/override-ledger.jsonl"
: > "$HB/conf-root/cr-tune/proposals-$(ago 3 | cut -c1-10).md"
: > "$HB/env-root/cr-tune/proposals-$(ago 4 | cut -c1-10).md"
: > "$HB/override-tune/proposals-$(ago 5 | cut -c1-10).md"
hrun() {
    local cfg="$1"; shift
    rm -f "$HB/board.json"
    env -u HANDOVER_DIR -u CR_TUNE_DIR -u WORKER_SESSION_COST_LEDGER HIMMEL_CONFIG_DIR="$cfg" "$@" \
        PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" CR_LEDGER="$CL/ledger.jsonl" BOARD_MIRROR="$CL/mirror/HIMMEL" \
        GH_OPEN="$W/open.json" GH_MERGED="$CL/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$CL/chief-c.md" --repo "$W/repo" --json "$HB/board.json" 2>"$W/stderr.log"
}
hrun "$HB/conf" >/dev/null; rc=$?
jtxt="$(cat "$HB/board.json" 2>/dev/null)"
contains 'conf root: rc 0' "rc=$rc" 'rc=0'
jcheck 'conf root: HANDOVER_DIR only in himmel.conf, the cost ledger is read under it' 'M.trends.cost !== null && M.trends.cost.sessions === 2'
jcheck 'conf root: HANDOVER_DIR only in himmel.conf, cr-tune proposals are read under it' 'M.trends.cr_loop.cadence.proposals_days === 3'
hrun "$HB/conf" HANDOVER_DIR="$HB/env-root" >/dev/null; rc=$?
jtxt="$(cat "$HB/board.json" 2>/dev/null)"
contains 'conf root: env root, rc 0' "rc=$rc" 'rc=0'
jcheck 'conf root: an env HANDOVER_DIR wins over himmel.conf for the cost ledger' 'M.trends.cost.sessions === 1'
jcheck 'conf root: an env HANDOVER_DIR wins over himmel.conf for cr-tune' 'M.trends.cr_loop.cadence.proposals_days === 4'
hrun "$HB/conf" HANDOVER_DIR="$HB/env-root" WORKER_SESSION_COST_LEDGER="$HB/override-ledger.jsonl" >/dev/null; rc=$?
jtxt="$(cat "$HB/board.json" 2>/dev/null)"
contains 'conf root: ledger override, rc 0' "rc=$rc" 'rc=0'
jcheck 'conf root: WORKER_SESSION_COST_LEDGER wins over the env root and the conf' 'M.trends.cost.sessions === 3'
hrun "$HB/conf" HANDOVER_DIR="$HB/env-root" CR_TUNE_DIR="$HB/override-tune" >/dev/null; rc=$?
jtxt="$(cat "$HB/board.json" 2>/dev/null)"
contains 'conf root: cr-tune override, rc 0' "rc=$rc" 'rc=0'
jcheck 'conf root: CR_TUNE_DIR wins over the env root and the conf' 'M.trends.cr_loop.cadence.proposals_days === 5'
hrun "$HB/empty-conf" >/dev/null; rc=$?
jtxt="$(cat "$HB/board.json" 2>/dev/null)"
contains 'conf root: neither set, rc 0' "rc=$rc" 'rc=0'
jcheck 'conf root: neither set, the cost trend stays null' 'M.trends.cost === null'
jcheck 'conf root: neither set, cr-tune proposals read as never run' 'M.trends.cr_loop.cadence.proposals_days === null'

crchanged() {
    PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" CR_LEDGER="$CL/ledger.jsonl" BOARD_MIRROR="$CL/mirror/HIMMEL" \
        GH_OPEN="$W/open.json" GH_MERGED="$CL/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$CL/chief-c.md" --repo "$W/repo" --json "$CL/cap-board.json" --changed 2>"$W/stderr.log"
}
out="$(crchanged)"; rc=$?
contains 'cap: an over-cap version is stored as a board signature' "$(cat "$CL/cap-board.json")" '"cap": "v1.1.4=16"'
out="$(crchanged)"; rc=$?
same 'cap --changed: a re-render with the same over-run reports UNCHANGED' "$out rc=$rc" "UNCHANGED $CL/cap-board.json rc=0"
rm -f "$CL/mirror/HIMMEL/${KP}-9124.md" "$CL/mirror/HIMMEL/${KP}-9125.md"
out="$(crchanged)"; rc=$?
for n in 9124 9125; do mirror_issue "HIMMEL-$n" '["residual"]' '["v1.1.4"]' 'To Do' 30; done
out="$(crchanged)"; rc=$?

ice_issue() {
    { printf -- '---\nkey: "%s"\nstatus: "Done"\nstatusCategory: "Done"\nlabels: []\nfixVersions: []\ncreated: "%s"\nupdated: "%s"\n---\n\n# %s: t\n\n## Description\n\nd\n\n## Comments\n%s\n' "$1" "$(ago 30)" "$(ago 1)" "$1" "$2"; } > "$CL/mirror/HIMMEL/$1.md"
}
ice_issue $KP-9201 "$(printf '\n### Op — %s\n\nMoved to ICE-77. Closing.\n' "$(ago 5)")"
ice_issue $KP-9202 "$(printf '\n### Op — %s\n\nFollow-up: '"$KP"'-9201 parked.\n\n### Op — %s\n\nFollow-up '"$KP"'-9105 stays open.\n' "$(ago 1)" "$(ago 1)")"
crrun >/dev/null; rc=$?
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
contains 'ice-followups: rc 0' "rc=$rc" 'rc=0'
jcheck 'ice-followups --json: count and keys are the ICE-moved keys cited as follow-ups in the window' 'M.trends.ice_followups.count === 1 && M.trends.ice_followups.keys.join() === "'"${KP}"'-9201"'
CL_MIRROR="$W/none" crrun >/dev/null; rc=$?
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
contains 'ice-followups: an absent mirror never fails the render (rc 0)' "rc=$rc" 'rc=0'
jcheck 'ice-followups --json: an absent mirror reads n/a (null count)' 'M.trends.ice_followups.count === null && M.trends.ice_followups.keys.length === 0'

cat > "$W/bin/kf-two" <<'STUB'
#!/usr/bin/env bash
[ "$1" = --ladder ] || exit 2
printf '%s\n' 'known-findings ladder: 27 class(es)' 'promotion proposals (printed only):' \
    '  PROPOSE [mktemp-no-template] advisory -> gate recurrences=57 branches=39 host=scripts/lint/shell-lint.sh' \
    '  PROPOSE [hook-fail-direction] advisory -> gate recurrences=19 branches=15 host=a scripts/hooks/ PreToolUse hook' \
    '  PROPOSE [errexit-false-positive] retire disproved=9/10 real_in_30d=0' \
    '  [not-a-proposal] rung=advisory kind=fix agreed=3'
STUB
cat > "$W/bin/kf-none" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' 'known-findings ladder: 27 class(es)' 'promotion proposals (printed only):' '  none'
STUB
chmod +x "$W/bin/kf-two" "$W/bin/kf-none"
BOARD_KNOWN_FINDINGS="$W/bin/kf-two" crrun >/dev/null; rc=$?
jtxt="$(cat "$CL/board.json" 2>/dev/null)"
contains 'overdue-classes: rc 0' "rc=$rc" 'rc=0'
jcheck 'overdue-classes --json: the proposed class ids and proposal text, retire excluded' 'M.trends.overdue_classes.length === 2 && M.trends.overdue_classes[0].id === "mktemp-no-template" && M.trends.overdue_classes[0].proposal.startsWith("advisory -> gate recurrences=57")'
BOARD_KNOWN_FINDINGS="$W/bin/kf-none" crrun >/dev/null; rc=$?
contains 'overdue-classes: no proposals is rc 0' "rc=$rc" 'rc=0'
BOARD_KNOWN_FINDINGS="$W/bin/absent" crrun >/dev/null; rc=$?
contains 'overdue-classes: an unreadable ladder never fails the render (rc 0)' "rc=$rc" 'rc=0'

PATH="$W/bin:$PATH" node "$SUT" >/dev/null 2>&1; rc=$?
contains 'no --doc is a usage error (rc 2)' "rc=$rc" 'rc=2'
PATH="$W/bin:$PATH" node "$SUT" --doc "$B/nope.md" >/dev/null 2>&1; rc=$?
contains 'a missing console doc is an error (rc 1)' "rc=$rc" 'rc=1'

DOCS="$HERE/../../../docs/handover"
BT="$(tr '\n' ' ' < "$DOCS/chief-sections/board-tracker.md" | tr -s ' ')"
CT="$(tr '\n' ' ' < "$DOCS/chief-template.md" | tr -s ' ')"
lacks 'board-tracker.md: no board render text' "$BT" 'the board stays LOCAL'
contains 'board-tracker.md: the tracker stays local' "$BT" 'The tracker stays local'
lacks 'chief-template.md: no render-the-board step' "$CT" 'Render the chief board'
lacks 'chief-template.md: no Keep board and tracker current rule' "$CT" 'Keep board and tracker current'

AB="$W/adopted/bucket"; AP="$W/adopted/project"
mkdir -p "$AB" "$AP"
sed -e "s|@ROOT@|$W/adopted|" -e "s|@PROJECT@|$AP|" "$HERE/fixtures/adopted-repo-chief.md" > "$AB/ADOPT-nextleg-2026-01-01A-chief.md"
: > "$W/adopted-gh-cwd.log"
printf '%s\n' '{"schema":"himmel.board-sections/1","rev":3,"sections":[{"id":"n","title":"N","body":"b","tone":"info","order":10}]}' > "$AB/ADOPT-nextleg-2026-01-01A-chief.sections.json"
sections_before="$(cksum < "$AB/ADOPT-nextleg-2026-01-01A-chief.sections.json")"
PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv-adopted.log" \
    BOARD_SESSIONS="$W/bin/sessions-empty.sh" GH_CWD_LOG="$W/adopted-gh-cwd.log" \
    GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
    node "$SUT" --doc "$AB/ADOPT-nextleg-2026-01-01A-chief.md" --repo "$W/repo" 2>"$W/stderr-adopted.log" >/dev/null
contains 'adopted-repo chief: PR lookups run in the adopted project, not the himmel checkout' "$(cat "$W/adopted-gh-cwd.log")" "$(cd "$AP" && pwd -P)"
same 'board.mjs leaves a pre-seeded sidecar byte-identical' "$(cksum < "$AB/ADOPT-nextleg-2026-01-01A-chief.sections.json" 2>/dev/null)" "$sections_before"
adopted_json="$(cat "$AB/ADOPT-nextleg-2026-01-01A-chief.board.json" 2>/dev/null)"
contains 'adopted-repo chief: the board json is written next to its own doc' "$adopted_json" '"schema": "himmel.board/1"'
contains 'adopted-repo chief: the current fleet reads 9/15' "$adopted_json" '9/15'
lacks 'adopted-repo chief: no unfilled @token@ in the board json' "$adopted_json" '@PROJECT@'

MG="$W/mrg"
mkdir -p "$MG"
printf '%s\n' '# leg' '## Results' '- 12:00 LIVE — PR 3101 open, watching CI' > "$MG/$KP-9701-N31-mrg-2026-09-21-RESUME.md"
printf '%s\n' '# console' '' '## Live state' '' 'epics: none' '' '## Results' > "$MG/chief-m.md"
mg_now="$(date -u +%s)"
mg_sec=$((mg_now - 300))
[ "$mg_sec" -ge $((mg_now / 86400 * 86400)) ] || mg_sec=$((mg_now / 86400 * 86400))
mg_at="$(date -u -d "@$mg_sec" +%Y-%m-%dT%H:%M:%SZ)"
mg_old="$(date -u -d 'yesterday 23:59:59' +%Y-%m-%dT%H:%M:%SZ)"
node -e "const at = process.argv[1], old = process.argv[2]; console.log(JSON.stringify(Array.from({ length: 62 }, (_, i) => ({ number: 3101 + i, title: 't' + i, mergedAt: i < 61 ? at : old, headRefName: 'feat/m' + i }))))" "$mg_at" "$mg_old" > "$MG/merged.json"
mgrun() {
    TZ=UTC PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" GH_FAIL="${MG_GH_FAIL:-}" GH_FAIL_OPEN="${MG_FAIL_OPEN:-}" \
        GH_OPEN="$W/open.json" GH_MERGED="$MG/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$MG/chief-m.md" --workers "$MG/${KP}-9701-N31-mrg-2026-09-21-RESUME.md" --repo "$W/repo" --json "$MG/board.json" 2>"$W/stderr.log"
}
mgrun >/dev/null; rc=$?
contains 'merged-today: rc 0' "rc=$rc" 'rc=0'
jtxt="$(cat "$MG/board.json" 2>/dev/null)"
jcheck 'merged-today: a worker with a merged PR and no MERGED bullet takes merged_at from the PR mergedAt' 'M.trends.worker_time.today.some((l) => l.worker === "N31" && l.merged_at !== null && Math.floor(Date.parse(l.merged_at) / 60000) === Math.floor(Date.parse("'"$mg_at"'") / 60000) && l.live_to_merged_min === Math.round((Date.parse(l.merged_at) - Date.parse(l.live_at)) / 60000))'
jcheck 'merged-today: 62 merged PRs, one merged yesterday inside the last 24 hours, count 61 today (not the 60 cap, not 62)' 'M.headline.merged_today === 61'
jcheck 'merged-today: the legend names the kinds trajectory, suite, blocked and other beside denial and error' '["denial","error","traj","suite","blocked","other"].every((k) => M.legend.failure[k] && M.legend.failure[k].color && M.legend.failure[k].label)'
MG_GH_FAIL=1 mgrun >/dev/null; rc=$?
contains 'failed gh read: rc 0' "rc=$rc" 'rc=0'
jtxt="$(cat "$MG/board.json" 2>/dev/null)"
jcheck 'failed gh read: ci and merged_today are null, not zero' 'M.ci === null && M.headline.merged_today === null'
jcheck 'failed gh read: the velocity card does not claim nothing merged' '!M.cards.velocity.recommendation.startsWith("none merged today")'
MG_FAIL_OPEN=1 mgrun >/dev/null; rc=$?
contains 'failed open-PR read: rc 0' "rc=$rc" 'rc=0'
jtxt="$(cat "$MG/board.json" 2>/dev/null)"
jcheck 'failed open-PR read: ci is null and merged_today is still 61' 'M.ci === null && M.headline.merged_today === 61'

READTOK=ghp_READTOKEN0123456789
mkdir -p "$W/ttroot" "$W/tt"
printf 'himmel_github_token_vm2=%s\n' "$READTOK" > "$W/ttroot/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$W/tt/gh"
TTLOG="$W/tt.log"
ENVLOG="$W/s8a-env.log"
CENVLOG="$W/s8a-cloud-env.log"
ttlog() { grep -c -E -- "$1" "$TTLOG" || true; }
cat > "$W/bin/gh-s8a" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *"--state all"*) cat "$CLOUD_FIXTURE" ;;
    *) exec "$S8A_DELEGATE" "$@" ;;
esac
STUB
cat > "$W/bin/gh-s8a-rec" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s\n' "${GH_READ_QUIET:-unset}" "${GH_READ_NO_MAIN_FALLBACK:-unset}" >> "$S8A_ENVLOG"
exec "$S8A_DELEGATE" "$@"
STUB
cat > "$W/bin/cloud-gh-rec" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s\n' "${GH_READ_QUIET:-unset}" "${GH_READ_NO_MAIN_FALLBACK:-unset}" >> "$S8A_CLOUD_ENVLOG"
case "$*" in
    "pr list --state all --limit "*" --json number,title,body,state,headRefName,createdAt,mergedAt,closedAt,comments,commits") cat "$CLOUD_FIXTURE" ;;
    *) echo "cloud-gh-rec: unexpected argv: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$W/bin/gh-s8a" "$W/bin/gh-s8a-rec" "$W/bin/cloud-gh-rec"
ttboard() {
    env -u BOARD_GH -u CLOUD_LIVENESS_GH_CMD -u GH_TOKEN -u GITHUB_TOKEN -u himmel_github_token_vm2 -u CREDENTIALS_DIRECTORY -u GH_READ_NO_MAIN_FALLBACK \
        PATH="$W/tt:$PATH" GH_READ_ENV_ROOT="$W/ttroot" GH_STUB_READ_TOKEN="$READTOK" GHLOG="$TTLOG" HIMMEL_SECRETS_KEYRING=off \
        GH_STUB_DELEGATE="$W/bin/gh-s8a" S8A_DELEGATE="$W/bin/gh" CLOUD_FIXTURE="$CLOUD_PRS" \
        S8A_ENVLOG="$ENVLOG" S8A_CLOUD_ENVLOG="$CENVLOG" \
        TZ=Europe/Berlin CLOUD_LIVENESS_NOW='2026-10-10T16:30:00Z' CLOUD_LIVENESS_GIT_CMD="$W/bin/cloud-git" \
        BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv.log" BOARD_SESSIONS="$W/bin/sessions-empty.sh" \
        GH_OPEN="$W/open.json" GH_MERGED="$W/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        "$@" node "$SUT" --doc "$MDOC" --repo "$W/repo" --json "$M/tt-board.json" 2>"$W/stderr.log"
}
rm -f "$M/cloud-sessions.tsv"
: > "$TTLOG"
ttboard GH_STUB_MAINFAIL=rate >/dev/null; rc=$?
contains 'S8a main spent: the board renders, rc 0' "rc=$rc" 'rc=0'
same 'S8a main spent: the open-PR read logs tok=read' "$(ttlog '^tok=read argv=pr list --state open')" 1
same 'S8a main spent: the merged-PR read logs tok=read' "$(($(ttlog '^tok=read argv=pr list --state merged --limit 1000') >= 1))" 1
same 'S8a main spent: no board read logs tok=main' "$(ttlog '^tok=main ')" 0
jtxt="$(cat "$M/tt-board.json" 2>/dev/null)"
jcheck 'S8a main spent: the CI read is not null (the board is not blank)' 'M.ci !== null'
: > "$TTLOG"
ttboard GH_STUB_READFAIL=rate >/dev/null
same 'S8a read token limited: the board'"'"'s own open-PR read still falls back to main' "$(ttlog '^tok=main argv=pr list --state open')" 1
: > "$TTLOG"; : > "$ENVLOG"; : > "$CENVLOG"
ttboard GH_STUB_MAINFAIL=rate BOARD_GH="$W/bin/gh-s8a-rec" CLOUD_LIVENESS_GH_CMD="$W/bin/cloud-gh-rec" >/dev/null; rc=$?
same 'S8a control: the board exits 0 with both seams set' "$rc" 0
same 'S8a control: BOARD_GH and CLOUD_LIVENESS_GH_CMD set, the helper is never used' "$(ttlog '^tok=')" 0
same 'S8a control: the board'"'"'s PR child has GH_READ_QUIET=1 and no no-fallback knob' "$(sort -u "$ENVLOG")" '1|unset'
rm -f "$M/cloud-sessions.tsv"

RK="$W/rk"
mkdir -p "$RK/conf" "$RK/cache" "$RK/home/.himmel/state/jira-mirror/CONFKEY"
printf 'JIRA_PROJECT_KEY=CONFKEY\n' > "$RK/conf/himmel.conf"
: > "$RK/cache/.env"
printf 'v9.9.9\ttrue\t2026-01-01\n' > "$RK/home/.himmel/state/jira-mirror/CONFKEY.versions.tsv"
{
    printf -- '---\nkey: "CONFKEY-1"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "To Do"\nlabels: ["residual"]\nfixVersions: ["v9.9.9"]\n'
    printf 'created: "%s"\nupdated: "%s"\nresolution: null\n---\n\n# CONFKEY-1: t\n' "$(ago 1)" "$(ago 0)"
} > "$RK/home/.himmel/state/jira-mirror/CONFKEY/CONFKEY-1.md"
rkrun() {
    env -u BOARD_MIRROR HOME="$RK/home" JIRA_PROJECT_KEY= HIMMEL_JIRA_MIRROR= HIMMEL_CONFIG_DIR="$RK/conf" HIMMELCTL_CACHE_DIR="$RK/cache" "$@" \
        PATH="$W/bin:$PATH" BOARD_TICK="$W/bin/tick-stub" TICK_ARGV_LOG="$W/argv.log" \
        BOARD_SESSIONS="$W/bin/sessions-empty.sh" CR_LEDGER="$CL/ledger.jsonl" \
        GH_OPEN="$W/open.json" GH_MERGED="$CL/merged.json" GH_EPIC="$W/epic.json" GH_VIEW="$W/view" \
        node "$SUT" --doc "$CL/chief-c.md" --repo "$W/repo" --json "$RK/board.json" 2>"$W/stderr.log"
}
rkrun >/dev/null; rc=$?
jtxt="$(cat "$RK/board.json" 2>/dev/null)"
contains 'project mirror: rc 0' "rc=$rc" 'rc=0'
jcheck 'project mirror: a himmel.conf key and no BOARD_MIRROR reads jira-mirror/<that key>' 'M.trends.cr_loop.residual.inflow === 1'
jcheck 'project mirror: a version released in <KEY>.versions.tsv is left out of the slots' 'M.trends.cr_loop.versions.length === 0'
jcheck 'project mirror: the ICE follow-up read uses the same mirror' 'M.trends.ice_followups.count === 0'
rkrun BOARD_MIRROR="$CL/mirror/HIMMEL" >/dev/null
jtxt="$(cat "$RK/board.json" 2>/dev/null)"
jcheck 'project mirror: BOARD_MIRROR still wins over the resolver' 'M.trends.cr_loop.residual.inflow !== 1'

python3 - "$HERE/fixtures/t1-views.json" "$CL/parity/HIMMEL" <<'PYTEST'
import json, pathlib, sys
f, mirror = sys.argv[1:]; d = pathlib.Path(mirror); d.mkdir(parents=True)
for i, r in enumerate(json.loads(pathlib.Path(f).read_text())['statuses'], 1):
    fields = {'key': 'HIMMEL-%d' % i, 'status': r['status'], 'statusCategory': r['category'], 'labels': ['residual'], 'fixVersions': ['v1.1.3'], 'created': '2020-01-01T00:00:00Z', 'resolved': '2020-01-02T00:00:00Z'}
    (d / (fields['key'] + '.md')).write_text('---\n' + ''.join(k + ': ' + json.dumps(v) + '\n' for k, v in fields.items()) + '---\n')
PYTEST
CL_MIRROR="$CL/parity/HIMMEL" crrun >/dev/null
jtxt="$(cat "$CL/board.json")"
jcheck 'T1 shared status parity: only four nonterminal residuals occupy slots' 'M.trends.cr_loop.versions.find((v) => v.version === "v1.1.3").slots === 4'

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-board.sh'
    exit 0
fi
printf 'FAIL - test-board.sh (%s failure(s))\n' "$fails"
exit 1
