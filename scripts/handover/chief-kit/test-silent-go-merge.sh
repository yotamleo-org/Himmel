#!/usr/bin/env bash
# test-silent-go-merge.sh — Exercises silent-go-merge.sh: a GO'd
# READY PR whose worker went silent past CHIEF_WAIT_WORKER_SILENT_MIN merges
# through merge-on-green.sh --go, once, with one operator alert and one chief-doc
# bullet; every negative path merges nothing.
#
# SILENT_GO_MERGE overrides the script under test.
# Run: bash scripts/handover/chief-kit/test-silent-go-merge.sh
# shellcheck disable=SC2016  # the stubs' bodies are single-quoted on purpose: they expand when the stub runs
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SGM="${SILENT_GO_MERGE:-$HERE/silent-go-merge.sh}"
# shellcheck source=../../lib/portable-timeout.sh
. "$HERE/../../lib/portable-timeout.sh"
# shellcheck source=../../lib/portable-time.sh
. "$HERE/../../lib/portable-time.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/silent-go-merge-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT
WORK="$(cd "$WORK" && pwd)" || exit 1

STUB="$WORK/stub"
mkdir -p "$STUB"
export STUB
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "$STUB/pages"\n' > "$STUB/page.sh"
cat > "$STUB/ready-check.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/rc-calls"
cat "$STUB/rc.out" 2>/dev/null
exit "$(cat "$STUB/rc.rc" 2>/dev/null || echo 0)"
EOF
cat > "$STUB/ps.sh" <<'EOF'
#!/usr/bin/env bash
[ -f "$STUB/ps.fail" ] && exit 1
cat "$STUB/ps" 2>/dev/null || printf '1 /sbin/init\n'
EOF
REAL_TIMEOUT="$(command -v timeout)"; export REAL_TIMEOUT
mkdir -p "$STUB/bin"
cat > "$STUB/bin/timeout" <<'EOF'
#!/usr/bin/env bash
case " $* " in *ready-check.sh*) printf '%s\n' "$3" >> "$STUB/timeout-bounds" ;; esac
exec "$REAL_TIMEOUT" "$@"
EOF
chmod +x "$STUB/page.sh" "$STUB/ready-check.sh" "$STUB/ps.sh" "$STUB/bin/timeout"
export PATH="$STUB/bin:$PATH"
export CHIEF_WAIT_PAGE_CMD="$STUB/page.sh" CHIEF_SILENT_GO_READY_CHECK="$STUB/ready-check.sh" CHIEF_SILENT_GO_PS="$STUB/ps.sh"

CO="$WORK/checkout"
mkdir -p "$CO/scripts/handover"
git -C "$CO" init -q
SGM_DIR="$(cd "$(dirname "$SGM")" && pwd)"
ln -s "$SGM_DIR" "$CO/scripts/handover/chief-kit"
ln -s "$(cd "$SGM_DIR/../../lib" && pwd)" "$CO/scripts/lib"
SGM="$CO/scripts/handover/chief-kit/${SGM##*/}"
cat > "$CO/scripts/handover/merge-on-green.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "$0" "$*" >> "$STUB/merges"
exit "$(cat "$STUB/merge.rc" 2>/dev/null || echo 0)"
EOF
OCO="$WORK/other-checkout"
mkdir -p "$OCO/scripts/handover"
git -C "$OCO" init -q
cp "$CO/scripts/handover/merge-on-green.sh" "$OCO/scripts/handover/merge-on-green.sh"

export HANDOVER_DIR="$WORK/root"
mkdir -p "$HANDOVER_DIR/.locks/go" "$HANDOVER_DIR/u/b"
SHA=1111111111111111111111111111111111111111
OTHER=2222222222222222222222222222222222222222
WD="$HANDOVER_DIR/u/b/ACME-1-N9-thing-2026-11-05.md"
CD="$HANDOVER_DIR/u/b/HIMMEL-nextleg-chief.md"
WM="$WORK/workers.json"
STATE="$WORK/state"
printf '{"workers":[{"label":"N9","doc":"%s"}]}\n' "$WD" > "$WM"

reset() {
    rm -f "$STUB/timeout-bounds" "$STUB/merges" "$STUB/pages" "$STUB/rc-calls" "$STUB/rc.out" "$STUB/rc.rc" "$STUB/ps" "$STUB/ps.fail" "$STUB/merge.rc" "$STATE" "$HANDOVER_DIR/.locks/go/"*
    printf '# chief\n\n## Results (newest at the bottom)\n- 01:00 LIVE — chief\n' > "$CD"
    {
        printf '# worker N9\n\n> **completes-ticket: %s**\n\n## Results (newest at the bottom)\n' "$1"
        printf -- '- 00:10 LIVE — started\n- 00:40 READY 77 %s GREEN\n' "$SHA"
        shift
        for b in "$@"; do printf -- '%s\n' "$b"; done
    } > "$WD"
    printf 'TRUST-PATH: no\n' > "$STUB/rc.out"
    portable_touch_ago 120 "$WD"
}
go_file() {
    { printf 'pr=77\nhead=%s\n' "$1"; [ -z "${2:-}" ] || printf 'trust-reviewed=%s\n' "$2"; printf 'mac=x\n'; } > "$HANDOVER_DIR/.locks/go/77.$1"
    portable_touch_ago 90 "$HANDOVER_DIR/.locks/go/77.$1"
}
run() { (cd "$CO" && CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err"); rc=$?; }
n() { [ -f "$1" ] || { echo 0; return; }; grep -c -- "${2:-.}" "$1" || true; }
GOF="$HANDOVER_DIR/.locks/go/77.$SHA"

reset yes; go_file "$SHA"; run
check "(g1) exactly one merge call" "1" "$(n "$STUB/merges")"
check "(g1) the merge is the bare relative form with --jira-transition and the GO file" \
    "scripts/handover/merge-on-green.sh 77 --jira-transition --worker-doc $WD --go $GOF" "$(cat "$STUB/merges" 2>/dev/null)"
check "(g1) ready-check ran at the GO head first, as a warn-only read (--observe)" "--observe 77 $SHA" "$(cat "$STUB/rc-calls" 2>/dev/null)"
check "(g1) ready-check runs under a bound past item 19's 105 s" "above" "$(awk '{ print ($1 > 105) ? "above" : "at-or-below" }' "$STUB/timeout-bounds" 2>/dev/null | head -n 1)"
check "(g1) one operator alert" "1" "$(n "$STUB/pages")"
check "(g1) the alert names the worker, the PR and the head" "1" "$(n "$STUB/pages" "^SILENT-WORKER-MERGE N9 pr=77 head=$SHA ")"
check "(g1) one chief-doc bullet naming the silent worker" "1" "$(n "$CD" "^- [0-9:]* SILENT-WORKER-MERGE N9 pr=77 head=$SHA ")"
check "(g1) the helper prints the act" "1" "$(n "$WORK/out" "^SILENT-WORKER-MERGE N9 pr=77 head=$SHA ")"
check "(g1) exit 0 when it acted" "0" "$rc"

run
check "(g2) still one merge call" "1" "$(n "$STUB/merges")"
check "(g2) still one alert" "1" "$(n "$STUB/pages")"
check "(g2) still one chief-doc bullet" "1" "$(n "$CD" "SILENT-WORKER-MERGE")"
check "(g2) exit 1 when nothing new" "1" "$rc"

reset no; go_file "$SHA"; run
check "(g3) completes-ticket no: no --jira-transition" \
    "scripts/handover/merge-on-green.sh 77 --worker-doc $WD --go $GOF" "$(cat "$STUB/merges" 2>/dev/null)"

reset yes "- 01:00 LIVE — handoff: context full, RESUME written: ACME-1-N9b-thing-2026-11-05-RESUME.md, stopping"; go_file "$SHA"
printf '4242 claude --name ACME-1-N9-thing-2026-11-05\n' > "$STUB/ps"; run
check "(g4) a hand-off worker still alive merges" "1" "$(n "$STUB/merges")"

reset yes; go_file "$SHA" J1; printf 'TRUST-PATH: yes\n' > "$STUB/rc.out"; run
check "(g5) trust-path PR on a trust-reviewed GO merges" "1" "$(n "$STUB/merges")"

reset yes; run
check "(n1) no GO file: no merge" "0" "$(n "$STUB/merges")"
check "(n1) no GO file: no alert" "0" "$(n "$STUB/pages")"
check "(n1) no GO file: no chief-doc bullet" "0" "$(n "$CD" "SILENT-WORKER")"

reset yes; go_file "$OTHER"; run
check "(n2) a GO file for a different head: no merge" "0" "$(n "$STUB/merges")"
check "(n2) and no alert" "0" "$(n "$STUB/pages")"

reset yes; go_file "$SHA"; printf 'TRUST-PATH: yes\n' > "$STUB/rc.out"; run
check "(n3) trust-path diff with an ordinary GO: no merge" "0" "$(n "$STUB/merges")"
check "(n3) the operator is alerted instead" "1" "$(n "$STUB/pages" "^SILENT-WORKER-HELD N9 pr=77 head=$SHA reason=trust-path")"
run
check "(n3) a re-arm does not re-alert" "1" "$(n "$STUB/pages")"

reset yes; go_file "$SHA"; printf '4242 claude --name ACME-1-N9-thing-2026-11-05\n' > "$STUB/ps"; run
check "(n4) a silent worker still alive: no merge" "0" "$(n "$STUB/merges")"
check "(n4) one alert says it is alive" "1" "$(n "$STUB/pages" "reason=alive")"

reset yes; go_file "$SHA"; echo 1 > "$STUB/rc.rc"; run
check "(n5) ready-check FAIL at the GO head: no merge" "0" "$(n "$STUB/merges")"
check "(n5) the operator is alerted" "1" "$(n "$STUB/pages" "reason=ready-check")"

reset yes; go_file "$SHA"; touch "$WD"; run
check "(n6) a doc written inside the bound: no merge" "0" "$(n "$STUB/merges")"
check "(n6) and no alert" "0" "$(n "$STUB/pages")"

reset yes; go_file "$SHA"; touch "$GOF"; run
check "(n7) a GO written inside the bound: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 01:00 LIVE — merging now"; go_file "$SHA"; run
check "(n8) a later marker bullet than READY: no merge" "0" "$(n "$STUB/merges")"

reset yes; go_file "$SHA"
(cd "$WORK" && CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err")
check "(n9) not run from a checkout root carrying the merge gate: no merge" "0" "$(n "$STUB/merges")"
check "(n9) the operator is alerted" "1" "$(n "$STUB/pages" "reason=not-checkout-root")"

reset yes; go_file "$SHA"; echo 17 > "$STUB/merge.rc"; run
check "(n10) a refused merge alerts with its rc" "1" "$(n "$STUB/pages" "^SILENT-WORKER-MERGE-FAILED N9 pr=77 head=$SHA rc=17")"
check "(n10) and the chief doc says so" "1" "$(n "$CD" "SILENT-WORKER-MERGE-FAILED N9")"

reset yes; go_file "$SHA"; echo 29 > "$STUB/merge.rc"; run
check "(n10b) exit 29 says merged with owed lines unrecorded, never merge by hand" "1/0" "$(n "$STUB/pages" "^SILENT-WORKER-MERGE-OWED N9 pr=77 head=$SHA rc=29")/$(n "$STUB/pages" "merge it by hand")"

reset yes; go_file "$SHA"; touch "$STUB/ps.fail"; run
check "(n11) a failing process table: no merge" "0" "$(n "$STUB/merges")"
check "(n11) it is held as alive" "1" "$(n "$STUB/pages" "reason=alive")"

reset yes "- 03:00 HALTED — chief halt; hand-off RESUME written: ACME-1-N9b-thing-2026-11-05-RESUME.md"; go_file "$SHA"; run
check "(n12) a HALTED last bullet that mentions hand-off: no merge" "0" "$(n "$STUB/merges")"
reset yes "- 03:00 BLOCKED — no hand-off possible"; go_file "$SHA"; run
check "(n12) a BLOCKED last bullet that mentions hand-off: no merge" "0" "$(n "$STUB/merges")"
reset yes "- 02:00 HALTED — chief halt" "- 03:00 LIVE — handoff, RESUME written: ACME-1-N9b-thing-2026-11-05-RESUME.md"; go_file "$SHA"; run
check "(n12) a HALTED between the READY and a hand-off: no merge" "0" "$(n "$STUB/merges")"
reset yes "- 03:00 LIVE — no handoff possible, still working"; go_file "$SHA"
printf '4242 claude --name ACME-1-N9-thing-2026-11-05\n' > "$STUB/ps"; run
check "(n12) a negated hand-off on a live worker: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 02:00 FINDING — the diff misses a case, asking the chief" "- 03:00 LIVE — handoff: context full, RESUME written: ACME-1-N9b-thing-2026-11-05-RESUME.md"; go_file "$SHA"; run
check "(n13) a FINDING between the READY and a hand-off: no merge" "0" "$(n "$STUB/merges")"

for b in "- 03:00 LIVE — no real hand-off, still working" "- 03:00 LIVE — hand-off: none, still working"; do
    reset yes "$b"; go_file "$SHA"
    printf '4242 claude --name ACME-1-N9-thing-2026-11-05\n' > "$STUB/ps"; run
    check "(n14) '${b#- 03:00 LIVE — }' on a live worker: no merge" "0" "$(n "$STUB/merges")"
    check "(n14) '${b#- 03:00 LIVE — }' is a LIVE newer than the READY: no page" "0" "$(n "$STUB/pages")"
done

reset yes; go_file "$SHA"
(cd "$OCO" && CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err")
check "(n15) another checkout's merge gate is never called" "0" "$(n "$STUB/merges")"
check "(n15) the operator is alerted" "1" "$(n "$STUB/pages" "reason=not-checkout-root")"

printf '#!/usr/bin/env bash\nprintf "%%s|%%s|%%s\\n" "$#" "${3-}" "$2" >> "$STUB/kind-pages"\n' > "$STUB/kind-sender.sh"
chmod +x "$STUB/kind-sender.sh"
printf '{"allowFrom":["4242"]}\n' > "$WORK/access.json"
reset yes; go_file "$SHA"; printf '4242 claude --name ACME-1-N9-thing-2026-11-05\n' > "$STUB/ps"; rm -f "$STUB/kind-pages"
(cd "$CO" && env -u CHIEF_WAIT_PAGE_CMD MERGE_BLOCK_ALERT_CMD="$STUB/kind-sender.sh" TELEGRAM_ACCESS_PATH="$WORK/access.json" \
    CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err")
check "(k1) the default sender is called exactly once" "1" "$(n "$STUB/kind-pages")"
check "(k1) the default sender gets the kind silent-go-merge as its third argument" "1" "$(n "$STUB/kind-pages" "^3|silent-go-merge|SILENT-WORKER-HELD N9 pr=77 head=$SHA reason=alive")"

WAIT="$HERE/chief-wait.sh"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$STUB/sgm-args"\necho "SILENT-WORKER-MERGE N9 pr=77 head=1111111111111111111111111111111111111111 silent=90m: merged"\n' > "$STUB/sgm.sh"
printf '#!/usr/bin/env bash\nprintf "TICK 03:00 hb=1m workers=N9:FRESH livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#77 bank=5h8/wk15/codex=? fill=40 tails=N9:LIVE inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip fails=none\\n"\n' > "$STUB/tick.sh"
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$STUB/bank.sh"
printf '#!/usr/bin/env bash\nexit 2\n' > "$STUB/budget-off.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/noop.sh"
mkdir -p "$WORK/consoles"
I="$WORK/consoles/chief.md"; : > "$I"
reset yes "- 01:00 LIVE — still going"
if [ "$(uname -s)" = Linux ]; then
( cd "$CO" && CHIEF_WAIT_SILENT_GO="$STUB/sgm.sh" CHIEF_WAIT_TICK="$STUB/tick.sh" CHIEF_WAIT_USAGE="$STUB/bank.sh" \
    CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_DISPATCH="$STUB/noop.sh" CHIEF_WAIT_FAIL_WAKE=1000 \
    CHIEF_WAIT_BUDGET="$STUB/budget-off.sh" WAIT_SWEEP_CMD="$STUB/noop.sh" WAIT_FOCUS_CMD="$STUB/noop.sh" \
    HIMMEL_DENIAL_ACK_DIR="$WORK/acks" timeout 20 bash "$WAIT" "$I" --doc "$CD" --workers-from "$WM" > "$WORK/w1.out" 2>/dev/null )
check "(w1) the waiter wakes with WAKE silent-go" "WAKE silent-go" "$(head -n 1 "$WORK/w1.out")"
check "(w1) the helper's line follows" "1" "$(n "$WORK/w1.out" "^SILENT-WORKER-MERGE N9 pr=77 head=$SHA ")"
check "(w1) the helper got the chief doc, the manifest and the state file" \
    "--doc $CD --workers-from $WM --state $I.wait.silentgo" "$(head -n 1 "$STUB/sgm-args" 2>/dev/null)"
check "(w1) the exit reason is logged" "1" "$(n "$I.wait" "exit=wake-silent-go")"
else
    printf 'SKIP: (w1) waiter wake rows: chief-wait.sh is not yet ported off the GNU userland (slice 2)\n'
fi

WSTEM="$(basename "$WD" .md)"
REAL_QL="$SGM_DIR/../queue-lock.sh"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED — slot released"
portable_touch_ago 46 "$WD"
go_file "$SHA"; portable_touch_ago 46 "$GOF"
run
check "(p1) free-form park after READY cannot revive stale READY even after 45m" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
run
check "(p1) exact LIVE park after READY merges inside 45m" "1" "$(n "$STUB/merges")"
check "(p1) parked merge uses merge-on-green --jira-transition --go" \
    "scripts/handover/merge-on-green.sh 77 --jira-transition --worker-doc $WD --go $GOF" "$(cat "$STUB/merges" 2>/dev/null)"
check "(p1) parked merge emits SILENT-WORKER-MERGE alert" "1" "$(n "$STUB/pages" "^SILENT-WORKER-MERGE N9 pr=77 head=$SHA ")"
check "(p1) parked merge exits 0" "0" "$rc"

reset no
{
    printf '# worker N9\n\n> **completes-ticket: no**\n\n## Results (newest at the bottom)\n'
    printf -- '- 00:10 LIVE — started\n- 00:20 LIVE — PR-OPEN-PARKED pr=77 head=%s\n- 00:21 WRAPPED — PR-OPEN-PARKED pr=77 head=%s\n' "$SHA" "$SHA"
} > "$WD"
touch "$WD"
go_file "$SHA"; touch "$GOF"
(cd "$CO" && CHIEF_WAIT_WORKER_SILENT_MIN=45 CHIEF_WAIT_PARKED_SILENT_MIN=0 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err"); rc=$?
check "(p2) PR-OPEN-PARKED pr=head= + WRAPPED merges at CHIEF_WAIT_PARKED_SILENT_MIN=0 without prior READY" "1" "$(n "$STUB/merges")"
check "(p2) completes-ticket no omits --jira-transition on parked merge" \
    "scripts/handover/merge-on-green.sh 77 --worker-doc $WD --go $GOF" "$(cat "$STUB/merges" 2>/dev/null)"

reset yes
{
    printf '# worker N9\n\n> **completes-ticket: yes**\n\n## Results (newest at the bottom)\n'
    printf -- '- 00:10 LIVE — started\n- 00:20 LIVE — PR-OPEN-PARKED #77 %s\n' "$SHA"
} > "$WD"
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
run
check "(p2b) noncanonical park does not take the short bound" "0/1" "$(n "$STUB/merges")/$rc"

reset yes
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
run
check "(p3) exited READY worker without explicit park retains 45m bound" "0/1" "$(n "$STUB/merges")/$rc"
portable_touch_ago 46 "$WD" "$GOF"
run
check "(p3) the same unparked READY worker merges after the normal bound" "1/0" "$(n "$STUB/merges")/$rc"

reset yes
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
printf '4242 claude --name %s\n' "$WSTEM" > "$STUB/ps"
run
check "(p4a) live unparked ps worker at 2m (<45m): no merge" "0" "$(n "$STUB/merges")"
check "(p4a) live unparked ps worker at 2m (<45m): no premature alive alert" "0" "$(n "$STUB/pages")"

reset yes
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
REL_TOK="$(bash "$REAL_QL" acquire "$WD" "sess-p4b-$$" | sed -n 's/^release-token: `\([^`]*\)`$/\1/p')"
run
check "(p4b) unparked worker holding fresh queue lock at 2m (<45m): no merge" "0" "$(n "$STUB/merges")"
check "(p4b) unparked worker holding fresh queue lock at 2m (<45m): no alert" "0" "$(n "$STUB/pages")"
bash "$REAL_QL" release "$WD" "$REL_TOK" >/dev/null 2>&1
run
check "(p4b) releasing the lock alone does not fast-merge unparked READY" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:45 WRAPPED — PR-OPEN-PARKED pr=77 head=$SHA — not merged yet"
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
run
check "(p2c) lone WRAPPED cannot establish parking" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:44 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:45 WRAPPED — PR-OPEN-PARKED pr=77 head=$SHA — not merged yet"
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
run
check "(p2c) the parked marker itself mentioning merged does not veto parking" "1/0" "$(n "$STUB/merges")/$rc"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:50 HALTED — chief halt"
portable_touch_ago 46 "$WD"
go_file "$SHA"; portable_touch_ago 46 "$GOF"
run
check "(p5a) HALTED after PR-OPEN-PARKED: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:50 FINDING — issue spotted"
portable_touch_ago 46 "$WD"
go_file "$SHA"; portable_touch_ago 46 "$GOF"
run
check "(p5b) FINDING after PR-OPEN-PARKED: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:50 LIVE — resumed working on feedback"
portable_touch_ago 46 "$WD"
go_file "$SHA"; portable_touch_ago 46 "$GOF"
run
check "(p5c) plain LIVE after PR-OPEN-PARKED: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 00:50 PARKED-REVIEW — needs another review"
portable_touch_ago 46 "$WD"
go_file "$SHA"; portable_touch_ago 46 "$GOF"
run
check "(p5c) a newer stop marker cannot revive stale READY after 45m" "0" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:50 LIVE — PR-OPEN-PARK-PENDING"
portable_touch_ago 46 "$WD"
go_file "$SHA"; portable_touch_ago 46 "$GOF"
run
check "(p5c) unfinished park retry supersedes previous park and READY" "0" "$(n "$STUB/merges")"

reset yes "- 00:50 WRAPPED — PR #77 merged and verified"
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
echo 1 > "$STUB/rc.rc"
run
check "(p5d) normal post-merge WRAPPED does not re-trigger merge or false ready-check alert" "0" "$(n "$STUB/pages")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:50 WRAPPED — abandoned, closing the PR"
portable_touch_ago 46 "$WD"
go_file "$SHA"; portable_touch_ago 46 "$GOF"
run
check "(p5g) plain WRAPPED after PR-OPEN-PARKED: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
printf '4242 claude --name %s\n' "$WSTEM" > "$STUB/ps"
REL_TOK2="$(bash "$REAL_QL" acquire "$WD" "sess-p5e-$$" | sed -n 's/^release-token: `\([^`]*\)`$/\1/p')"
run
check "(p5e) PR-OPEN-PARKED while still alive AND holding queue lock at 2m: no race merge" "0" "$(n "$STUB/merges")"
rm -f "$STUB/ps"
run
check "(p5e) PR-OPEN-PARKED with no matching process while queue lock remains held at 2m: no merge" "0" "$(n "$STUB/merges")"
printf '4242 claude --name %s\n' "$WSTEM" > "$STUB/ps"
bash "$REAL_QL" release "$WD" "$REL_TOK2" >/dev/null 2>&1
run
check "(p5e) PR-OPEN-PARKED with queue lock released while process still alive at 2m: no merge" "0" "$(n "$STUB/merges")"
rm -f "$STUB/ps"
run
check "(p5e) PR-OPEN-PARKED once both process exited and queue lock released at 2m: merges" "1" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
portable_touch_ago 46 "$WD"
go_file "$SHA"; portable_touch_ago 46 "$GOF"
printf '4242 claude --name %s\n' "$WSTEM" > "$STUB/ps"
run
check "(p5e) explicit park cannot waive a live process even after the normal bound" "0" "$(n "$STUB/merges")"
rm -f "$STUB/ps"
REL_TOK3="$(bash "$REAL_QL" acquire "$WD" "sess-p5e-long-$$" | sed -n 's/^release-token: `\([^`]*\)`$/\1/p')"
run
check "(p5e) explicit park with held queue lock cannot merge even after the normal bound" "0" "$(n "$STUB/merges")"
bash "$REAL_QL" release "$WD" "$REL_TOK3" >/dev/null 2>&1
run
check "(p5e) after both liveness checks clear, the parked worker merges" "1" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
(cd "$CO" && CHIEF_SILENT_GO_QUEUE_LOCK="$WORK/no-queue-lock.sh" CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err"); rc=$?
check "(p7b) parked worker with no matching process, queue-lock helper unreadable at 2m: no merge" "0/1" "$(n "$STUB/merges")/$rc"

cat > "$STUB/ql-status.sh" <<'EOF'
#!/usr/bin/env bash
cat "$STUB/ql.out"
exit "$(cat "$STUB/ql.rc")"
EOF
for ql_case in stale stale-dead unknown; do
    reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
    portable_touch_ago 2 "$WD"
    go_file "$SHA"; portable_touch_ago 2 "$GOF"
    case "$ql_case" in
        stale) printf '%s\n' '{"session":"STALE-DEAD"}' 'status: STALE (age 90000s >= ttl 21600s)' > "$STUB/ql.out"; echo 12 > "$STUB/ql.rc" ;;
        stale-dead) printf '%s\n' '{"session":"old"}' 'status: STALE-DEAD (age 90000s >= ttl 21600s; owner pid gone, no live claude session names this doc)' > "$STUB/ql.out"; echo 12 > "$STUB/ql.rc" ;;
        unknown) printf '%s\n' 'unexpected status' > "$STUB/ql.out"; echo 0 > "$STUB/ql.rc" ;;
    esac
    (cd "$CO" && CHIEF_SILENT_GO_QUEUE_LOCK="$STUB/ql-status.sh" CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err")
    if [ "$ql_case" = stale-dead ]; then want=1; else want=0; fi
    check "(p7b) lock status $ql_case: only authoritative free/dead permits merge" "$want" "$(n "$STUB/merges")"
done

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
(cd "$CO" && CHIEF_WAIT_WORKER_SILENT_MIN=45 CHIEF_WAIT_PARKED_SILENT_MIN=5 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err")
check "(p5f) PR-OPEN-PARKED inside CHIEF_WAIT_PARKED_SILENT_MIN=5 (2m < 5m): no merge" "0" "$(n "$STUB/merges")"

reset yes "- 01:00 LIVE — handoff: context full, RESUME written: HIMMEL-1-N9b-thing-2026-11-05-RESUME.md, stopping"
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
printf '4242 claude --name %s\n' "$WSTEM" > "$STUB/ps"
run
check "(p6) hand-off worker still alive with no queue lock at 2m (<45m): no merge" "0" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
portable_touch_ago 2 "$WD"
go_file "$SHA"; portable_touch_ago 2 "$GOF"
printf '4242 claude --name %s\n' "$WSTEM" > "$STUB/ps"
(cd "$CO" && CHIEF_SILENT_GO_QUEUE_LOCK="$WORK/no-queue-lock.sh" CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err"); rc=$?
check "(p7) parked worker still alive, queue-lock helper unreadable at 2m: no merge" "0/1" "$(n "$STUB/merges")/$rc"

for p8_line in "- 00:45 LIVE — PR-OPEN-PARKED pr=88" "- 00:45 LIVE — PR-OPEN-PARKED #88" "- 00:45 LIVE — PR-OPEN-PARKED 88"; do
    reset yes "$p8_line"
    portable_touch_ago 46 "$WD"
    go_file "$SHA"; portable_touch_ago 46 "$GOF"
    run
    check "(p8) '$p8_line' without head does not fall back to earlier READY 77" "0/1" "$(n "$STUB/merges")/$rc"
done

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=88" "- 00:46 WRAPPED — PR-OPEN-PARKED slot released"
portable_touch_ago 46 "$WD"
go_file "$SHA"; portable_touch_ago 46 "$GOF"
run
check "(p8) PR-OPEN-PARKED pr=88 followed by WRAPPED — PR-OPEN-PARKED does not fall back to READY 77" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77"
portable_touch_ago 46 "$WD"
go_file "$SHA"; portable_touch_ago 46 "$GOF"
run
check "(p8) PR-OPEN-PARKED pr=77 without head cannot inherit matching READY 77" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:44 LIVE — PR-OPEN-PARKED pr=77 head=0000000000000000000000000000000000000000" "- 00:45 WRAPPED — PR-OPEN-PARKED pr=77 head=$SHA"
portable_touch_ago 2 "$WD"; go_file "$SHA"; portable_touch_ago 2 "$GOF"
run
check "(p8) WRAPPED with different head cannot qualify for short bound" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:46 FINDING — still working" "- 00:47 WRAPPED — PR-OPEN-PARKED pr=77 head=$SHA"
portable_touch_ago 2 "$WD"; go_file "$SHA"; portable_touch_ago 2 "$GOF"
run
check "(p8b) intervening FINDING invalidates matching WRAPPED park" "0/1" "$(n "$STUB/merges")/$rc"

if [ "$(uname -s)" = Linux ]; then

cp "$CO/scripts/handover/merge-on-green.sh" "$STUB/doc-merge.sh"
reset yes; go_file "$SHA"; echo 28 > "$STUB/merge.rc"; run
check "(gs19) document path: an exit 28 is not an attempt: no alert" "1/0/1" "$(n "$STUB/merges")/$(n "$STUB/pages")/$rc"
echo 0 > "$STUB/merge.rc"; run
check "(gs19) and the next run merges, with one alert" "2/1" "$(n "$STUB/merges")/$(n "$STUB/pages" "^SILENT-WORKER-MERGE N9 ")"
reset yes; go_file "$SHA"; echo 31 > "$STUB/merge.rc"; run
check "(gs31) document path: an exit 31 is not an attempt: no merge-by-hand alert" "1/0/1" "$(n "$STUB/merges")/$(n "$STUB/pages")/$rc"
echo 0 > "$STUB/merge.rc"; run
check "(gs31) document path: and the next run merges" "2/1" "$(n "$STUB/merges")/$(n "$STUB/pages" "^SILENT-WORKER-MERGE N9 ")"
printf '#!/usr/bin/env bash\ntimeout 60 sleep 60 &\necho $! > "$STUB/child"\nwait\n' > "$CO/scripts/handover/merge-on-green.sh"
reset yes; go_file "$SHA"
(cd "$CO" && CHIEF_SILENT_GO_TIMEOUT=1 CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err")
check "(gs19) a press past the bound alerts once" "1" "$(n "$STUB/pages" "^SILENT-WORKER-MERGE-FAILED N9 pr=77 head=$SHA rc=124")"
check "(gs19) and its child is gone" "gone" "$(if kill -0 "$(cat "$STUB/child")" 2>/dev/null; then echo alive; else echo gone; fi)"
cp "$STUB/doc-merge.sh" "$CO/scripts/handover/merge-on-green.sh"

LIB="$SGM_DIR/../../lib"
SH="$WORK/scan-home"
SROOT="$WORK/scan-root"
SST="$SH/.himmel/state/cp/merge-runner.log"
CHD="$WORK/scan-chief.md"
DB="$SH/.t3/userdata/statev2.sqlite"
BASE=1800000000
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m base
git clone -q --bare "$CO" "$WORK/bare.git"
git -C "$CO" remote add origin https://github.com/owner/repo
git -C "$CO" config "url.$WORK/bare.git.insteadOf" https://github.com/owner/repo
mkdir -p "$CO/scripts/t3"
ln -s "$(cd "$SGM_DIR/../../t3" && pwd)/thread-list.sh" "$CO/scripts/t3/thread-list.sh"

cat > "$CO/scripts/t3/t3-send.sh" <<'EOF'
#!/usr/bin/env bash
msg="$(cat)"
if [ -f "$STUB/send.fail" ] && [[ $msg == *"$(cat "$STUB/send.fail")"* ]]; then exit 1; fi
printf '%s %s\n' "$1" "$msg" >> "$STUB/sends"
EOF
cat > "$STUB/scan-page.sh" <<'EOF'
#!/usr/bin/env bash
if [ -f "$STUB/page.fail" ] && [[ $1 == *"$(cat "$STUB/page.fail")"* ]]; then exit 1; fi
printf '%s\n' "$1" >> "$STUB/pages"
EOF
cat > "$STUB/scan-ready.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/rc-calls"
[ ! -f "$STUB/ready.hook" ] || bash "$STUB/ready.hook" "$2"
exit "$(cat "$STUB/rc.rc" 2>/dev/null || echo 0)"
EOF
cat > "$STUB/scan-merge.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/presses"
printf '%s|%s\n' "${MERGE_ON_GREEN_FULL_OUTPUT:-}" "${HIMMEL_CONSOLE_DOC:-}" >> "$STUB/press-env"
[ ! -f "$STUB/press.hook" ] || bash "$STUB/press.hook" "$1"
cat "$STUB/press.out" 2>/dev/null
f="$STUB/press.rc.$1"; [ -f "$f" ] || f="$STUB/press.rc"
exit "$(cat "$f" 2>/dev/null || echo 0)" # read-sink-ok: the stub reads the rc file the suite wrote under $STUB
EOF
cat > "$STUB/t3-cli.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/t3-calls"
if [ -f "$STUB/t3-list.json" ]; then cat "$STUB/t3-list.json"; exit 0; fi
echo "Unrecognized flag: --unsettled"
exit 1
EOF
cat > "$STUB/jira.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\tOpen\tx\n' "$2"
[ ! -f "$STUB/labels-$2" ] || printf 'Labels: %s\n' "$(cat "$STUB/labels-$2")"
[ ! -f "$STUB/jira.hook" ] || bash "$STUB/jira.hook"
EOF
cat > "$STUB/bin/gh" <<'EOF'
#!/usr/bin/env bash
G="$STUB/gh"
[ ! -f "$STUB/gh-down" ] || exit 1
case "$1 ${2:-}" in
    "repo view") echo "Owner/Repo main" ;;
    "pr list")
        [ ! -f "$STUB/list-down" ] || exit 1
        case " $* " in *" --limit 500 "*) ;; *) exit 1 ;; esac
        cat "$G/list" 2>/dev/null; true ;;
    "pr view") cat "$G/pr-$3/title" ;;
    "api repos/Owner/Repo/contents/scripts/ci/ci-trust-paths.txt?ref=main")
        [ ! -f "$STUB/trust-404" ] || { echo "HTTP 404"; exit 1; }
        [ ! -f "$STUB/trust-down" ] || exit 1
        cat "$G/trust" ;;
    "api repos/Owner/Repo/contents/.claude/settings.json?ref=main") echo "HTTP 404"; exit 1 ;;
    api\ repos/Owner/Repo/pulls/*/files) x=${2%/files}; cat "$G/pr-${x##*/}/files" ;;
    api\ repos/Owner/Repo/pulls/*)
        x="$G/pr-${2##*/}"
        if [ -f "$x/count" ]; then c=$(cat "$x/count"); else c=$(grep -c . "$x/files"); fi
        printf '%s|%s\n' "$(cat "$x/head")" "$c" ;;
    *) exit 1 ;;
esac
EOF
cat > "$STUB/db.py" <<'EOF'
import json, sqlite3, sys
db, op, a = sys.argv[1], sys.argv[2], sys.argv[3:]
con = sqlite3.connect(db)
if op == "init":
    con.execute("CREATE TABLE projection_projects (project_id, workspace_root, deleted_at)")
    con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id, title, created_at, updated_at, payload_json, project_id, deleted_at, archived_at)")
    con.execute("CREATE TABLE orchestration_v2_projection_runs (thread_id, run_id, ordinal, status, payload_json)")
    con.execute("CREATE TABLE orchestration_v2_projection_provider_threads (thread_id, provider_thread_id, payload_json)")
    con.execute("CREATE TABLE orchestration_v2_projection_turn_items (thread_id, turn_item_id, run_id, type, status, payload_json)")
    con.execute("INSERT INTO projection_projects VALUES ('p1', ?, NULL)", (a[0],))
elif op == "thread":
    tid, branch, prs, flag = a[0], a[1], a[2], a[3] if len(a) > 3 else ""
    links = [{"host": "github.com", "repository": "owner/repo", "number": int(x), "source": "agent"} for x in prs.split(",") if x]
    if flag == "watch":
        for x in links:
            x["watch"] = {}
    p = {"branch": branch or None, "pullRequests": links, "settledOverride": "settled" if flag == "settled" else None}
    con.execute("DELETE FROM orchestration_v2_projection_threads WHERE thread_id = ?", (tid,))
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', ?, 'p1', NULL, ?)",
                (tid, tid, json.dumps(p), "2026-01-01T00:00:00Z" if flag == "archived" else None))
elif op == "run":
    con.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?, ?, 1, ?, ?)",
                (a[0], a[0] + "-r", a[1], json.dumps({"queueHeld": len(a) > 2, "startedAt": "2026-01-01T00:00:00Z"})))
elif op == "item":
    con.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?, ?, ?, ?, 'running', ?)",
                (a[0], a[0] + "-i", a[0] + "-r", a[1], a[2]))
con.commit()
EOF
chmod +x "$CO/scripts/t3/t3-send.sh" "$STUB/scan-page.sh" "$STUB/scan-ready.sh" "$STUB/t3-cli.sh" "$STUB/jira.sh" "$STUB/bin/gh"
cp "$STUB/scan-merge.sh" "$CO/scripts/handover/merge-on-green.sh"

db() { python3 "$STUB/db.py" "$DB" "$@"; }
H() { printf '%040d' "$1"; }
gof() { printf '%s/.locks/go/%s.%s' "$SROOT" "$1" "${2:-$(H "$1")}"; }
entry() { printf '"%s":{"nwo":"%s","mode":"%s","threadId":"%s","doc":"%s","registered_epoch":%s}' "$1" "$2" "${6:-t3}" "$3" "$4" "$5"; }
registry() { local IFS=,; printf '{"v":1,"chiefs":{%s}}\n' "$*" > "$SH/.himmel/state/cp/chief-target.json"; }
chief_doc() {
    local f="$1"; shift
    { printf '# chief\n\n## Live state\n\n'; for b in "$@"; do printf '%s\n' "$b"; done
      printf '\n## Results (newest at the bottom)\n- 01:00 LIVE — chief\n- 01:05 LIVE — worker N1 WRAPPED — parked\n'; } > "$f"
}
sreset() {
    chmod -R u+rwx "$SROOT" 2>/dev/null
    rm -rf "$SH" "$SROOT" "$STUB/gh" "$STUB"/presses "$STUB"/press-env "$STUB"/press.* "$STUB"/pages "$STUB"/page.fail "$STUB"/sends "$STUB"/send.fail \
        "$STUB"/rc-calls "$STUB"/rc.rc "$STUB"/ready.hook "$STUB"/t3-calls "$STUB"/t3-list.json "$STUB"/labels-* "$STUB"/gh-down "$STUB"/list-down "$STUB"/trust-404 "$STUB"/trust-down "$STUB"/child "$STUB"/jira.hook
    mkdir -p "$SH/.himmel/state/cp" "$SH/.config/himmel" "$SH/.t3/userdata" "$SROOT/.locks/go" "$STUB/gh"
    printf '%064d\n' 0 | tr 0 a > "$SH/.config/himmel/go-hmac.key"
    printf '%s\n' '^scripts/x/test-y\.sh$' '^scripts/hooks/' > "$STUB/gh/trust"
    git -C "$CO" remote set-url origin https://github.com/owner/repo
    db init "$CO"
    db thread chief-1 "" ""
    chief_doc "$CHD"
    registry "$(entry c1 owner/repo chief-1 "$CHD" 100)"
    at 0
}
at() { echo $((BASE + $1 * 60 + ${2:-0})) > "$STUB/clock"; }
mkpr() {
    local d="$STUB/gh/pr-$1" num="$1"; shift
    mkdir -p "$d"; H "$num" > "$d/head"; printf '%b\n' "$@" > "$d/files"; printf 'ACME-%s change\n' "$num" > "$d/title"
}
listed() { printf '%s\t%s\tb%s\t%s\t%s\n' "$1" "$(H "$1")" "$1" "${2:-false}" "${3:-CLEAN}" >> "$STUB/gh/list"; }
sgo() {
    local num="$1" contract="${2-yes}" head="${3:-$(H "$1")}" trust="${4:-}" mac
    mac="$(HOME="$SH" bash -c '. "$1/go-gate.sh" && go_mac "$2" "$3" Owner/Repo "$4" "$5"' _ "$LIB" "$num" "$head" "$trust" "$contract")"
    { printf 'pr=%s\nhead=%s\n' "$num" "$head"; [ -z "$trust" ] || printf 'trust-reviewed=%s\n' "$trust"
      [ -z "$contract" ] || printf 'contract=%s\n' "$contract"; printf 'mac=%s\n' "$mac"; } > "$(gof "$num" "$head")"
}
good() { mkpr "$1" scripts/a/test-a.sh; listed "$1"; sgo "$1" "${2-yes}"; db thread "w$1" "b$1" "$1"; }
srun() {
    (cd "$CO" && unset CP_STATE_DIR && export HOME="$SH" HANDOVER_DIR="$SROOT" USER_SLUG=u HIMMEL_TEST_FIXTURE=1 JIRA_CMD="$STUB/jira.sh" \
        T3_SEND_BIN="$STUB/t3-cli.sh" T3_USERDATA="$SH/.t3/userdata" CHIEF_SILENT_GO_READY_CHECK="$STUB/scan-ready.sh" \
        CHIEF_WAIT_PAGE_CMD="$STUB/scan-page.sh" CHIEF_SILENT_GO_CLOCK="$STUB/clock" GH_READ_ENV_ROOT="$WORK/no-env" GH_READ_QUIET=1 \
        && bash "$SGM" --go-scan "$@" --state "$SST" > "$WORK/out" 2>"$WORK/err"); rc=$?
}
tick() { at "$1"; srun; }
presses() { n "$STUB/presses"; }
msgs() { cat "$STUB/sends" "$STUB/pages" 2>/dev/null | grep -c -- "${1:-.}" || true; }
out() { n "$WORK/out" "$1"; }
heldas() { check "$1" "1/0" "$(out "^HELD pr=$2 head=$(H "$2") class=[a-z-]* reason=$3$")/$(presses)"; }
rows() { n "$SST" "$1"; }

sreset; good 77; srun
check "(gs1) one press with exactly the documented arguments" "77 --jira-transition --go $(gof 77)" "$(cat "$STUB/presses" 2>/dev/null)"
check "(gs1) it prints MERGED and exits 0" "1/0" "$(out "^MERGED pr=77 head=$(H 77) class=tests$")/$rc"
check "(gs1) ready-check ran at the head as a warn-only read" "--observe 77 $(H 77)" "$(cat "$STUB/rc-calls" 2>/dev/null)"
check "(gs1) the press had full output and the chief doc" "1|$CHD" "$(cat "$STUB/press-env" 2>/dev/null)"
check "(gs1) one chief-doc line" "1" "$(n "$CHD" "MERGE-RUNNER MERGED pr=77 ")"
check "(gs1) start and end rows" "1/1" "$(rows " start 77 ")/$(rows " end 77 $(H 77) 0$")"
check "(gs1) no message for a merge with contract yes" "0" "$(msgs)"

sreset; mkpr 77 scripts/a/test-a.sh; listed 77; sgo 77 yes "$(H 9)"; db thread w77 b77 77; srun
heldas "(gs2) a GO for an older head is held as go-stale" 77 go-stale
sreset; mkpr 77 scripts/a/test-a.sh; listed 77; db thread w77 b77 77; srun
check "(gs2) no GO: no line, no press" "0/0/1" "$(n "$WORK/out")/$(presses)/$rc"

sreset; good 77; { grep -v '^mac=' "$(gof 77)"; echo mac=0000; } > "$WORK/go.bad"; mv "$WORK/go.bad" "$(gof 77)"; srun
heldas "(gs3) a GO with a wrong signature" 77 go-signature
sreset; good 77 ""; srun
heldas "(gs3) a GO with no contract line" 77 no-contract

sreset; good 77; printf 'scripts/x/test-y.sh\n' > "$STUB/gh/pr-77/files"; sgo 77 yes "$(H 77)" J1; srun
check "(gs4) a tests path on the trust list is never pressed" "0/1" "$(presses)/$rc"
srun --dry-run
check "(gs4) and the dry run says SKIPPED" "1" "$(out "^SKIPPED pr=77 head=$(H 77) class=trust ")"
git -C "$CO" remote set-url origin https://github.com/other/repo; touch "$STUB/trust-404"; srun --dry-run
check "(gs4) not-adopted is SKIPPED" "1/0" "$(out "^SKIPPED pr=77 .* class=trust ")/$(presses)"
rm -f "$STUB/trust-404"; git -C "$CO" remote set-url origin https://github.com/owner/repo; touch "$STUB/trust-down"; srun --dry-run
heldas "(gs4) a failing trust check is held" 77 class-unknown

for files in 'scripts/a/run.sh' 'docs/a/test_a.sh\nscripts/a/test-a.sh' 'docs/guide.md' 'notes.md' 'scripts/a/test-a.sh\tscripts/a/a.sh'; do
    sreset; good 77; printf '%b\n' "$files" > "$STUB/gh/pr-77/files"; srun
    check "(gs5) one code press for: $files" "1/1/0" "$(out "^MERGED pr=77 head=$(H 77) class=code$")/$(presses)/$rc"
done
sreset; good 77; echo 2 > "$STUB/gh/pr-77/count"; srun
heldas "(gs5) a short listing" 77 class-unknown

sreset; good 77; good 78; echo docs/guide.md > "$STUB/gh/pr-77/files"
: > "$SH/.himmel/state/cp/off.code"; srun
check "(gs17) off.code holds docs and lets the tests PR through" "1/1/1" \
    "$(out "^HELD pr=77 .* class=code reason=off.code$")/$(n "$STUB/presses" "^78 ")/$(presses)"
rm -f "$SH/.himmel/state/cp/off.code"; : > "$SH/.himmel/state/cp/off.tests"; srun
check "(gs17) lifting off.code lets docs through even under off.tests" "1/2" "$(n "$STUB/presses" "^77 ")/$(presses)"

for stop in off.merge off.tests off.pr-77; do
    sreset; good 77; : > "$SH/.himmel/state/cp/$stop"; srun
    heldas "(gs6) $stop" 77 "$stop"
    check "(gs6) $stop: ready-check not called" "0" "$(n "$STUB/rc-calls")"
    srun --dry-run
    heldas "(gs6) $stop in the dry run" 77 "$stop"
    rm -f "$SH/.himmel/state/cp/$stop"; ln -s "$WORK/nowhere" "$SH/.himmel/state/cp/$stop"; srun
    heldas "(gs6) a dangling link at $stop" 77 "$stop"
done
rm -f "$SH/.himmel/state/cp/off.pr-77"; srun
check "(gs6) off.pr-77 removed: pressed in the next pass" "1" "$(presses)"
sreset; good 77; : > "$SH/.himmel/state/cp/off.merge"; tick 0; tick 14
check "(gs6) off.merge standing 14 minutes: no message" "0" "$(msgs)"
tick 16; tick 17
check "(gs6) at 16 minutes: one message" "1" "$(msgs "reason=off.merge")"
sreset; good 77; printf 'scripts/x/test-y.sh\n' > "$STUB/gh/pr-77/files"; : > "$SH/.himmel/state/cp/off.merge"; srun --dry-run
check "(gs6) under off.merge a trust-path PR is SKIPPED in the dry run" "1" "$(out "^SKIPPED pr=77 ")"

for kind in off.merge off.tests off.pr-77 label merge-hold; do
    sreset; good 77
    case "$kind" in
        off.*) printf ': > "%s/.himmel/state/cp/%s"\n' "$SH" "$kind" > "$STUB/ready.hook"; want="$kind" ;;
        label) printf 'echo held > "%s/labels-ACME-77"\n' "$STUB" > "$STUB/ready.hook"; want=pr-hold ;;
        merge-hold) chief_doc "$CHD.held" 'merge-hold: 77'; printf 'cp "%s" "%s"\n' "$CHD.held" "$CHD" > "$STUB/ready.hook"; want=pr-hold ;;
    esac
    srun
    heldas "(gs6) $kind appearing during ready-check" 77 "$want"
done
sreset; good 77; echo held > "$STUB/labels-ACME-77"; srun
heldas "(gs6) a held label set before the pass" 77 pr-hold
check "(gs6) and ready-check not called" "0" "$(n "$STUB/rc-calls")"

SCOPE="$(cd "$CO" && USER_SLUG=u bash -c '. "$1/go-gate.sh" && go_verdict_scope "$2"' _ "$LIB" "$CO")"
for how in standing unreadable; do
    sreset; good 77; good 78
    pend="$SROOT/$SCOPE/judge-pending"
    mkdir -p "$pend"
    if [ "$how" = standing ]; then
        printf 'qid: q1\npr: 77\nhead: %s\ndispatched-at: 2026-01-01T00:00:00Z\ndispatched-epoch: 1\nspec: x.md\n' "$(H 77)" > "$pend/77.$(H 77).q1"
    else
        mkdir "$pend/77.$(H 77).q1"
    fi
    srun
    check "(gs6) a $how judge-pending marker holds, and the PR behind it is pressed" "1/1" \
        "$(out "^HELD pr=77 .* reason=judge-pending$")/$(n "$STUB/presses" "^78 ")"
done
sreset; good 77; printf 'mkdir -p "%s/%s/judge-pending/77.%s.q1"\n' "$SROOT" "$SCOPE" "$(H 77)" > "$STUB/ready.hook"; srun
heldas "(gs6) a marker appearing during ready-check" 77 judge-pending

gs7() {
    sreset; good 77
}
gs7; db thread w77 "" 77; db run w77 running; db thread i77 b77 ""; srun
heldas "(gs7) running by link, with an idle branch thread" 77 worker-busy
gs7; db run w77 running; srun
heldas "(gs7) running by branch" 77 worker-busy
gs7; db run w77 queued; srun
heldas "(gs7) a queued run that is not held" 77 worker-busy
gs7; db run w77 completed; db item w77 command_execution '{"monitor": true}'; srun
heldas "(gs7) waiting with a command monitor" 77 worker-busy
gs7; db run w77 completed; db item w77 dynamic_tool '{}'; srun
heldas "(gs7) waiting with a background task" 77 worker-busy
gs7; db run w77 running; db item w77 dynamic_tool '{"toolName": "t3_thread_wait"}'; srun
heldas "(gs7) waiting on a thread" 77 worker-busy
gs7; printf '[{"threadId":"chief-1","status":"idle"}]\n' > "$STUB/t3-list.json"; srun
heldas "(gs7) an owner missing from the list" 77 worker-unknown
gs7; db thread w77 "" ""; srun
heldas "(gs7) no owner" 77 worker-unknown
gs7; db thread w77 b77 77 archived; srun
heldas "(gs7) an archived owner alone" 77 worker-unknown
gs7; db thread w77 "" 77; srun
heldas "(gs7) an idle owner by link only" 77 worker-unknown
gs7; echo nonsense > "$DB"; srun
check "(gs7) an unreadable database holds" "1/0" "$(out "^HELD pr=77 ")/$(presses)"
gs7; printf 'python3 "%s" "%s" run w77 running\n' "$STUB/db.py" "$DB" > "$STUB/ready.hook"; srun
heldas "(gs7) an owner that starts running during ready-check" 77 worker-busy

sreset; good 77; db thread chief-1 "" 77; db run chief-1 running; db thread old b77 77 archived; db thread w77 b77 77 watch; db run w77 completed; srun
check "(gs8) a busy chief and an archived thread do not hold; a PR watch is idle" "1" "$(presses)"
check "(gs8) the T3 CLI got --also" "yes" "$(grep -q -- '--also' "$STUB/t3-calls" && echo yes || echo no)"
sreset; good 77; db run w77 queued held; srun
check "(gs8) a held queued run is idle" "1" "$(presses)"
sreset; good 77; : > "$SH/.himmel/state/cp/off.pr-77"; db thread chief-2 "" ""; db thread chief-1 "" "" settled
registry "$(entry c1 owner/repo chief-1 "$CHD" 100)" "$(entry c2 owner/repo chief-2 "$CHD" 200)"; srun
heldas "(gs8) a stop file outlives the chief that made it" 77 off.pr-77

sreset; good 77; : > "$STUB/gh/list"; listed 77 true; srun
heldas "(gs9) a draft" 77 draft
sreset; good 77; : > "$STUB/gh/list"; listed 77 false DIRTY; srun
heldas "(gs9) merge state DIRTY" 77 merge-state-DIRTY
check "(gs9) ready-check not called" "0" "$(n "$STUB/rc-calls")"
sreset; good 77; : > "$STUB/gh/list"; listed 77 false UNSTABLE; srun
check "(gs9) UNSTABLE with a passing ready-check is pressed" "1" "$(presses)"

sreset; good 77; echo 1 > "$STUB/rc.rc"
calls=""
for m in 0 1 11 12 22; do tick "$m"; calls="$calls$(n "$STUB/rc-calls") "; done
check "(gs10) a refusing ready-check is run at 0, 11 and 22 only" "1 1 2 2 3 " "$calls"
heldas "(gs10) and it is held" 77 ready-check

sreset; good 77 no; srun
check "(gs11) contract no: no --jira-transition" "77 --go $(gof 77)" "$(cat "$STUB/presses")"
check "(gs11) one message" "1" "$(msgs "contract=no")"
check "(gs11) to the live chief" "1" "$(n "$STUB/sends" "^chief-1 ")"
sreset; good 77; printf 'merge-on-green: LEAK one\nMAIN-RED advisory: red\n' > "$STUB/press.out"; srun
check "(gs11) one message for the LEAK line and one for MAIN-RED" "1/1" "$(msgs "LEAK one")/$(msgs "MAIN-RED advisory: red")"
for case_ in leak contract retired; do
    sreset; good 77
    case "$case_" in
        leak) printf 'merge-on-green: LEAK one\nmerge-on-green: LEAK two\n' > "$STUB/press.out"; frag="LEAK two" ;;
        contract) sgo 77 no; frag="contract=no" ;;
        retired) echo 15 > "$STUB/press.rc"; frag="rc=15" ;;
    esac
    printf '%s' "$frag" > "$STUB/send.fail"; printf '%s' "$frag" > "$STUB/page.fail"; tick 0
    check "(gs11) $case_: both senders failed: an owed row and no told" "0" "$(msgs "$frag")"
    rm -f "$STUB/send.fail" "$STUB/page.fail"; : > "$STUB/gh/list"; tick 1; tick 2
    check "(gs11) $case_: sent once in the next pass though the PR is closed" "1" "$(msgs "$frag")"
done

for code in 15 17 18 27; do
    sreset; good 77; echo "$code" > "$STUB/press.rc"; tick 0; tick 1; tick 30
    check "(gs12) rc=$code retires the head: one press, one message" "1/1" "$(presses)/$(msgs "rc=$code")"
done

sreset; good 77; echo 17 > "$STUB/press.rc"; tick 0; tick 1; tick 20
once="$(presses)"; sgo 77; tick 31
check "(gs32) exit 17: the same GO is not pressed again, a newly signed one is" "1/2" "$once/$(presses)"

for contract in no yes; do
    case "$contract" in no) jt="" want_no=1 ;; yes) jt=" --jira-transition" want_no=0 ;; esac
    sreset; good 77 "$contract"; echo 29 > "$STUB/press.rc"; tick 0; tick 30
    check "(gs29) contract=$contract: exit 29 gives the chief one message with the command to run again" "1" \
        "$(msgs "PR #77 merged, but owed lines are missing from the owe spool or could not be checked .*bash scripts/handover/merge-on-green.sh 77$jt --go \".*/.locks/go/77.$(H 77)\"")"
    check "(gs29) contract=$contract: the chief doc says it merged with owed lines not all recorded" "1" \
        "$(n "$CHD" "MERGE-RUNNER MERGED pr=77 head=$(H 77) class=tests rc=29, owed lines not all recorded")"
    check "(gs29) contract=$contract: the contract-no message as for exit 0" "$want_no" "$(msgs "merged with contract=no")"
    check "(gs29) contract=$contract: the timer does not press again" "1" "$(presses)"
done
sreset; good 77
printf 'timeout 60 sleep 60 &\necho $! > "%s/child"\nwait\n' "$STUB" > "$STUB/press.hook"
at 0; CHIEF_SILENT_GO_TIMEOUT=1 srun; CHIEF_SILENT_GO_TIMEOUT=1 srun; CHIEF_SILENT_GO_TIMEOUT=1 srun
check "(gs12) a press past the bound: one press, one message" "1/1" "$(presses)/$(msgs "rc=124")"
check "(gs12) and its child is gone" "gone" "$(if kill -0 "$(cat "$STUB/child")" 2>/dev/null; then echo alive; else echo gone; fi)"
for code in 13 22 24; do
    sreset; good 77; echo "$code" > "$STUB/press.rc"
    seen=""
    for m in 0 5 11 16 22 33; do tick "$m"; seen="$seen$(presses) "; done
    check "(gs12) rc=$code is pressed at 0, 11 and 22 only" "1 1 2 2 3 3 " "$seen"
    check "(gs12) rc=$code: one message" "1" "$(msgs "rc=$code")"
done

sreset; good 77; good 78; echo 28 > "$STUB/press.rc"
tick 0; tick 1; tick 2
check "(gs13) the second PR is pressed in the second pass, the first again in the third" "77 78 77 " "$(awk '{printf "%s ", $1}' "$STUB/presses")"
tick 15; tick 16; tick 17; tick 18
check "(gs13) never retired or crashed" "0/7" "$(rows crashed)/$(rows " end .* 28$")"
check "(gs13) one message for each at 15 minutes" "1/1" "$(msgs "HELD pr=77 .*reason=not-pressed")/$(msgs "HELD pr=78 .*reason=not-pressed")"

sreset; good 77; echo 31 > "$STUB/press.rc"; tick 0; tick 1; tick 2; tick 3
check "(gs31) exit 31 is pressed again each pass and never retired" "4/0" "$(presses)/$(msgs "does not press this head again")"

sreset; good 77; printf '%s start 77 %s\n' "$BASE" "$(H 77)" > "$SST"; tick 1; tick 2
check "(gs14) a start with no end is reported once as crashed and not pressed" "1/0/1" "$(msgs "left no result")/$(presses)/$(rows " end 77 .* crashed$")"

STOPF="$SH/.himmel/state/cp/off.merge"
on() { : > "$STOPF"; tick "$1"; }
gone() { rm -f "$STOPF"; : > "$STUB/gh/list"; tick "$1"; listed 77; }
held_case() { sreset; good 77; echo 1 > "$STUB/rc.rc"; }
held_case; on 0; on 14
check "(gs15) 14 minutes: nothing" "0" "$(msgs)"
on 16; on 30
check "(gs15) one message, at 16 minutes" "1" "$(msgs)"
held_case; on 0; gone 5; on 10; on 16
check "(gs15) a clear between voids the first 15 minutes" "0" "$(msgs "reason=off.merge")"
held_case; on 0; on 16; gone 20; on 25; on 39
check "(gs15) still one message before 15 new minutes" "1" "$(msgs "reason=off.merge")"
on 41
check "(gs15) a second message at 41 minutes" "2" "$(msgs "reason=off.merge")"
held_case; on 0; : > "$SH/.himmel/state/cp/off.tests"; rm -f "$STOPF"; tick 10; tick 16
check "(gs15) 15 minutes count from the first hold even when the reason changes" "1" "$(msgs "reason=off.tests")"
held_case; on 0; : > "$STUB/gh/list"; tick 10; tick 20
check "(gs15) a held head whose PR closes: a clear and no message" "1/0" "$(rows " clear 77 ")/$(msgs)"
held_case; registry; on 0; on 16
check "(gs15) no registered chief: the page sender" "1/0" "$(n "$STUB/pages" "HELD pr=77 ")/$(n "$STUB/sends")"
held_case; printf 'HELD' > "$STUB/send.fail"; on 0; on 16
check "(gs15) a failed send goes to the page sender" "1" "$(n "$STUB/pages" "HELD pr=77 ")"
held_case; printf 'HELD' > "$STUB/send.fail"; printf 'HELD' > "$STUB/page.fail"; on 0; on 16
check "(gs15) both failing: no told row" "0" "$(rows " told 77 ")"
rm -f "$STUB/page.fail"; on 17; on 18
check "(gs15) then one told row and one page" "1/1" "$(rows " told 77 ")/$(n "$STUB/pages" "HELD pr=77 ")"

sreset; good 77; good 78; good 79; good 80; good 81
echo held > "$STUB/labels-ACME-78"
printf '%s end 79 %s 15\n' "$BASE" "$(H 79)" > "$SST"
printf 'scripts/x/test-y.sh\n' > "$STUB/gh/pr-80/files"
: > "$SH/.himmel/state/cp/off.pr-81"
cp "$SST" "$WORK/state.before"
srun --dry-run
check "(gs16) the dry run prints one line each" \
    "WOULD-MERGE:77 HELD:78:pr-hold HELD:79:retired SKIPPED:80:class-trust HELD:81:off.pr-81 " \
    "$(sed -E 's/^([A-Z-]+) pr=([0-9]+) .*class=[a-z-]+( reason=([^ ]+))?$/\1:\2:\4/; s/:$//' "$WORK/out" | sort -t: -k2 -n | tr '\n' ' ')"
check "(gs16) and changes no state, presses nothing" "same/0/0" "$(cmp -s "$SST" "$WORK/state.before" && echo same || echo changed)/$(presses)/$(msgs)"
srun --dry-run --pr 78
check "(gs16) --pr limits it to one PR" "1/1" "$(n "$WORK/out")/$(out "^HELD pr=78 ")"
sreset; good 77; good 78; srun
check "(gs16) one press per pass" "1" "$(presses)"

sreset; good 77
( . "$LIB/flock.sh"; exec 8>>"$SST.lock"; himmel_flock -n 8; : > "$WORK/lock.up"; while [ ! -f "$WORK/lock.done" ]; do sleep 0.2; done ) &
holder=$!
while [ ! -f "$WORK/lock.up" ]; do sleep 0.1; done
srun
check "(gs18) the state lock is held: exit 1, no state file" "1/0/absent" "$rc/$(presses)/$([ -e "$SST" ] && echo present || echo absent)"
srun --dry-run
check "(gs18) the dry run still answers" "1" "$(out "^WOULD-MERGE pr=77 ")"
: > "$WORK/lock.done"; wait "$holder"
printf 'sleep 20 >/dev/null 2>&1 &\necho $! > "%s/child"\n' "$STUB" > "$STUB/press.hook"
srun; : > "$STUB/gh/list"; srun
check "(gs18) a child the press leaves running does not keep the lock" "1/yes" "$rc/$(kill -0 "$(cat "$STUB/child")" 2>/dev/null && echo yes || echo no)"
kill "$(cat "$STUB/child")" 2>/dev/null
sreset; good 77; printf 'sleep 20 >/dev/null 2>&1 &\necho $! >> "%s/child"\n' "$STUB" > "$STUB/jira.hook"
srun; touch "$STUB/list-down"; srun
check "(gs18) a child a hung read leaves running does not keep the lock" "2/ran" "$rc/$([ -s "$STUB/child" ] && echo ran)"
while read -r kid; do kill "$kid" 2>/dev/null; done < "$STUB/child"
sreset; good 77; : > "$SST"; chmod 200 "$SST"; srun
check "(gs18) an unreadable state file exits 2 and presses nothing" "2/0" "$rc/$(presses)"
srun --dry-run
check "(gs18) and the dry run says so too, with no answer" "2/0" "$rc/$(n "$WORK/out")"
chmod 600 "$SST"; rm -f "$SST"; mkdir "$SST"; srun --dry-run
check "(gs18) a directory at the state path: the dry run exits 2 too" "2/0" "$rc/$(n "$WORK/out")"
rmdir "$SST"
sreset; good 77; printf '%s start 77 %s\n' "$BASE" "$(H 77)" > "$SST"; srun --dry-run
heldas "(gs18) the dry run reads a start with no end as retired" 77 retired
sreset; good 77; chmod 000 "$SH/.himmel/state"; srun --dry-run
chmod 700 "$SH/.himmel/state"
heldas "(gs6) a stop directory under an unsearchable parent holds" 77 stop-unreadable
sreset; touch "$STUB/list-down"; tick 0
check "(gs18) an unreadable PR list exits 2" "2" "$rc"
tick 16; tick 17; rm -f "$STUB/list-down"; tick 20; touch "$STUB/list-down"; tick 30; tick 46; tick 47
check "(gs18) one message for each outage" "2" "$(msgs "reason=pr-list")"
sreset; touch "$STUB/gh-down"; tick 0; tick 16
check "(gs18) every gh call failing writes the hold row and is reported" "2/1/1" "$rc/$(rows " hold - - repo-name$")/$(msgs "reason=repo-name")"

sreset; good 77; registry; tick 0
heldas "(gs20) no entry" 77 no-chief
tick 16; tick 17
check "(gs20) no entry: one page" "1" "$(n "$STUB/pages" "reason=no-chief")"
for bad in settled gone wrapped-results wrapped-rulings nodoc; do
    sreset; good 77; db thread chief-0 "" ""; db thread chief-1 "" ""
    doc2="$CHD"
    case "$bad" in
        settled) db thread chief-1 "" "" settled ;;
        gone) db thread chief-1 "" "" archived ;;
        wrapped-results) printf -- '- 02:00 WRAPPED — handed over\n' >> "$CHD" ;;
        wrapped-rulings) printf '\n## Chief Rulings\n- 02:00 WRAPPED — handed over\n' >> "$CHD" ;;
        nodoc) doc2="$WORK/absent.md" ;;
    esac
    registry "$(entry c0 owner/repo chief-0 "$CHD.old" 100)" "$(entry c1 owner/repo chief-1 "$doc2" 200)"
    chief_doc "$CHD.old"
    tick 0
    heldas "(gs20) the newest entry is $bad" 77 no-chief
    tick 16
    check "(gs20) $bad: nothing sent to an older chief" "0/1" "$(n "$STUB/sends")/$(n "$STUB/pages" "reason=no-chief")"
done
sreset; good 77; good 78; db thread chief-0 "" ""; chief_doc "$CHD.old" 'merge-hold: all'; chief_doc "$CHD" 'merge-hold: 78'
registry "$(entry c0 owner/repo chief-0 "$CHD.old" 100)" "$(entry c1 owner/repo chief-1 "$CHD" 200)" \
    "$(entry n1 owner/repo x "$CHD.old" 300 native-waiter)" "$(entry o1 other/repo y "$CHD.old" 400)"
tick 0; tick 1; tick 17
check "(gs20) the right chief's doc: one press, the other PR held" "1/77" "$(presses)/$(awk '{print $1}' "$STUB/presses")"
check "(gs20) messages go to the right chief" "1" "$(n "$STUB/sends" "^chief-1 HELD pr=78 ")"

sreset; good 77; good 78
printf 'echo %s > "%s/clock"\n' "$((BASE + 601))" "$STUB" > "$STUB/ready.hook"
srun
check "(gs21) 601 s after the start: no start row, no press, no second ready-check" "0/0/1" "$(rows " start ")/$(presses)/$(n "$STUB/rc-calls")"
rm -f "$STUB/ready.hook"; tick 11
check "(gs21) pressed in the next pass" "1" "$(presses)"

else
    printf 'SKIP: the --go-scan rows are Linux only\n'
fi

echo
if [ "$fails" -eq 0 ]; then echo "test-silent-go-merge: all passed"; exit 0; fi
echo "test-silent-go-merge: $fails failed"; exit 1
