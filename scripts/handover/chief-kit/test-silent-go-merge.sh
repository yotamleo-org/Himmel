#!/usr/bin/env bash
# test-silent-go-merge.sh — Exercises silent-go-merge.sh: a GO'd
# READY PR whose worker went silent past CHIEF_WAIT_WORKER_SILENT_MIN merges
# through merge-on-green.sh --go, once, with one operator alert and one chief-doc
# bullet; every negative path merges nothing.
#
# Sandboxed fleet: a temp HANDOVER_DIR, a fake READY worker doc whose session
# takes no turns (an old mtime, no process carrying its stem), a GO file for its
# PR, and a temp git checkout whose scripts/handover/merge-on-green.sh is a stub
# recording its argv. ready-check, the process table and the page sender are
# seams. bash 3.2-safe; Linux-only kit (touch -d).
#
# SILENT_GO_MERGE overrides the script under test.
# Run: bash scripts/handover/chief-kit/test-silent-go-merge.sh
# shellcheck disable=SC2016  # the stubs' bodies are single-quoted on purpose: they expand when the stub runs
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SGM="${SILENT_GO_MERGE:-$HERE/silent-go-merge.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/silent-go-merge-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

STUB="$WORK/stub"
mkdir -p "$STUB"
export STUB
# The page sender seam (the waiter's): one line per page.
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "$STUB/pages"\n' > "$STUB/page.sh"
# ready-check seam: rc and output from files.
cat > "$STUB/ready-check.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/rc-calls"
cat "$STUB/rc.out" 2>/dev/null
exit "$(cat "$STUB/rc.rc" 2>/dev/null || echo 0)"
EOF
# process-table seam: prints $STUB/ps (pid args lines).
cat > "$STUB/ps.sh" <<'EOF'
#!/usr/bin/env bash
[ -f "$STUB/ps.fail" ] && exit 1
cat "$STUB/ps" 2>/dev/null || printf '1 /sbin/init\n'
EOF
# timeout seam: logs the bound a ready-check call runs under, then runs the real timeout.
REAL_TIMEOUT="$(command -v timeout)"; export REAL_TIMEOUT  # gnu-ok: Linux-only kit
mkdir -p "$STUB/bin"
cat > "$STUB/bin/timeout" <<'EOF'
#!/usr/bin/env bash
case " $* " in *ready-check.sh*) printf '%s\n' "$3" >> "$STUB/timeout-bounds" ;; esac
exec "$REAL_TIMEOUT" "$@"
EOF
chmod +x "$STUB/page.sh" "$STUB/ready-check.sh" "$STUB/ps.sh" "$STUB/bin/timeout"
export PATH="$STUB/bin:$PATH"
export CHIEF_WAIT_PAGE_CMD="$STUB/page.sh" CHIEF_SILENT_GO_READY_CHECK="$STUB/ready-check.sh" CHIEF_SILENT_GO_PS="$STUB/ps.sh"

# The himmel checkout the chief runs from: a git repo whose merge gate is a stub.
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
WD="$HANDOVER_DIR/u/b/HIMMEL-1-N9-thing-2026-11-05.md"
CD="$HANDOVER_DIR/u/b/HIMMEL-nextleg-chief.md"
WM="$WORK/workers.json"
STATE="$WORK/state"
printf '{"workers":[{"label":"N9","doc":"%s"}]}\n' "$WD" > "$WM"

# reset <completes> <tail bullet...>: a fresh fleet, the worker READY at $SHA and silent for 2 h.
reset() {
    rm -f "$STUB/timeout-bounds" "$STUB/merges" "$STUB/pages" "$STUB/rc-calls""$STUB/rc.out" "$STUB/rc.rc" "$STUB/ps" "$STUB/ps.fail" "$STUB/merge.rc" "$STATE" "$HANDOVER_DIR/.locks/go/"*
    printf '# chief\n\n## Results (newest at the bottom)\n- 01:00 LIVE — chief\n' > "$CD"
    {
        printf '# worker N9\n\n> **completes-ticket: %s**\n\n## Results (newest at the bottom)\n' "$1"
        printf -- '- 00:10 LIVE — started\n- 00:40 READY 77 %s GREEN\n' "$SHA"
        shift
        for b in "$@"; do printf -- '%s\n' "$b"; done
    } > "$WD"
    printf 'TRUST-PATH: no\n' > "$STUB/rc.out"
    touch -d '2 hours ago' "$WD"
}
go_file() { # <head> [trust id]: a GO file written 90 minutes ago
    { printf 'pr=77\nhead=%s\n' "$1"; [ -z "${2:-}" ] || printf 'trust-reviewed=%s\n' "$2"; printf 'mac=x\n'; } > "$HANDOVER_DIR/.locks/go/77.$1"
    touch -d '90 minutes ago' "$HANDOVER_DIR/.locks/go/77.$1"
}
run() { (cd "$CO" && CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err"); rc=$?; }
n() { [ -f "$1" ] || { echo 0; return; }; grep -c -- "${2:-.}" "$1" || true; }
GOF="$HANDOVER_DIR/.locks/go/77.$SHA"

# --- (g1) a GO'd READY PR of a silent, dead worker merges once ---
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

# --- (g2) a re-arm neither re-merges nor re-alerts ---
run
check "(g2) still one merge call" "1" "$(n "$STUB/merges")"
check "(g2) still one alert" "1" "$(n "$STUB/pages")"
check "(g2) still one chief-doc bullet" "1" "$(n "$CD" "SILENT-WORKER-MERGE")"
check "(g2) exit 1 when nothing new" "1" "$rc"

# --- (g3) completes-ticket: no merges without --jira-transition ---
reset no; go_file "$SHA"; run
check "(g3) completes-ticket no: no --jira-transition" \
    "scripts/handover/merge-on-green.sh 77 --worker-doc $WD --go $GOF" "$(cat "$STUB/merges" 2>/dev/null)"

# --- (g4) a live worker whose last bullet is a hand-off merges ---
reset yes "- 01:00 LIVE — handoff: context full, RESUME written: HIMMEL-1-N9b-thing-2026-11-05-RESUME.md, stopping"; go_file "$SHA"
printf '4242 claude --name HIMMEL-1-N9-thing-2026-11-05\n' > "$STUB/ps"; run
check "(g4) a hand-off worker still alive merges" "1" "$(n "$STUB/merges")"

# --- (g5) a trust-path PR with a trust-reviewed GO merges ---
reset yes; go_file "$SHA" J1; printf 'TRUST-PATH: yes\n' > "$STUB/rc.out"; run
check "(g5) trust-path PR on a trust-reviewed GO merges" "1" "$(n "$STUB/merges")"

# --- negative rows: nothing merges ---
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

reset yes; go_file "$SHA"; printf '4242 claude --name HIMMEL-1-N9-thing-2026-11-05\n' > "$STUB/ps"; run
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

# --- (n11) an unreadable process table is unknown liveness: no merge ---
reset yes; go_file "$SHA"; touch "$STUB/ps.fail"; run
check "(n11) a failing process table: no merge" "0" "$(n "$STUB/merges")"
check "(n11) it is held as alive" "1" "$(n "$STUB/pages" "reason=alive")"

# --- (n12) a stop marker after the READY voids the hand-off waiver: no merge ---
reset yes "- 03:00 HALTED — chief halt; hand-off RESUME written: HIMMEL-1-N9b-thing-2026-11-05-RESUME.md"; go_file "$SHA"; run
check "(n12) a HALTED last bullet that mentions hand-off: no merge" "0" "$(n "$STUB/merges")"
reset yes "- 03:00 BLOCKED — no hand-off possible"; go_file "$SHA"; run
check "(n12) a BLOCKED last bullet that mentions hand-off: no merge" "0" "$(n "$STUB/merges")"
reset yes "- 02:00 HALTED — chief halt" "- 03:00 LIVE — handoff, RESUME written: HIMMEL-1-N9b-thing-2026-11-05-RESUME.md"; go_file "$SHA"; run
check "(n12) a HALTED between the READY and a hand-off: no merge" "0" "$(n "$STUB/merges")"
reset yes "- 03:00 LIVE — no handoff possible, still working"; go_file "$SHA"
printf '4242 claude --name HIMMEL-1-N9-thing-2026-11-05\n' > "$STUB/ps"; run
check "(n12) a negated hand-off on a live worker: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 02:00 FINDING — the diff misses a case, asking the chief" "- 03:00 LIVE — handoff: context full, RESUME written: HIMMEL-1-N9b-thing-2026-11-05-RESUME.md"; go_file "$SHA"; run
check "(n13) a FINDING between the READY and a hand-off: no merge" "0" "$(n "$STUB/merges")"

for b in "- 03:00 LIVE — no real hand-off, still working" "- 03:00 LIVE — hand-off: none, still working"; do
    reset yes "$b"; go_file "$SHA"
    printf '4242 claude --name HIMMEL-1-N9-thing-2026-11-05\n' > "$STUB/ps"; run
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
reset yes; go_file "$SHA"; printf '4242 claude --name HIMMEL-1-N9-thing-2026-11-05\n' > "$STUB/ps"; rm -f "$STUB/kind-pages"
(cd "$CO" && env -u CHIEF_WAIT_PAGE_CMD MERGE_BLOCK_ALERT_CMD="$STUB/kind-sender.sh" TELEGRAM_ACCESS_PATH="$WORK/access.json" \
    CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err")
check "(k1) the default sender is called exactly once" "1" "$(n "$STUB/kind-pages")"
check "(k1) the default sender gets the kind silent-go-merge as its third argument" "1" "$(n "$STUB/kind-pages" "^3|silent-go-merge|SILENT-WORKER-HELD N9 pr=77 head=$SHA reason=alive")"

# --- (w1) the waiter runs the helper each sample and wakes on its lines ---
# The helper is a seam here (its rows are above); the waiter's tick and bank are stubbed.
WAIT="$HERE/chief-wait.sh"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$STUB/sgm-args"\necho "SILENT-WORKER-MERGE N9 pr=77 head=1111111111111111111111111111111111111111 silent=90m: merged"\n' > "$STUB/sgm.sh"
printf '#!/usr/bin/env bash\nprintf "TICK 03:00 hb=1m workers=N9:FRESH livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#77 bank=5h8/wk15/codex=? fill=40 tails=N9:LIVE inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip fails=none\\n"\n' > "$STUB/tick.sh"
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$STUB/bank.sh"
printf '#!/usr/bin/env bash\nexit 2\n' > "$STUB/budget-off.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/noop.sh"
mkdir -p "$WORK/consoles"
I="$WORK/consoles/chief.md"; : > "$I"
reset yes "- 01:00 LIVE — still going"
( cd "$CO" && CHIEF_WAIT_SILENT_GO="$STUB/sgm.sh" CHIEF_WAIT_TICK="$STUB/tick.sh" CHIEF_WAIT_USAGE="$STUB/bank.sh" \
    CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_DISPATCH="$STUB/noop.sh" CHIEF_WAIT_FAIL_WAKE=1000 \
    CHIEF_WAIT_BUDGET="$STUB/budget-off.sh" WAIT_SWEEP_CMD="$STUB/noop.sh" WAIT_FOCUS_CMD="$STUB/noop.sh" \
    HIMMEL_DENIAL_ACK_DIR="$WORK/acks" timeout 20 bash "$WAIT" "$I" --doc "$CD" --workers-from "$WM" > "$WORK/w1.out" 2>/dev/null )  # gnu-ok: Linux-only kit
check "(w1) the waiter wakes with WAKE silent-go" "WAKE silent-go" "$(head -n 1 "$WORK/w1.out")"
check "(w1) the helper's line follows" "1" "$(n "$WORK/w1.out" "^SILENT-WORKER-MERGE N9 pr=77 head=$SHA ")"
check "(w1) the helper got the chief doc, the manifest and the state file" \
    "--doc $CD --workers-from $WM --state $I.wait.silentgo" "$(head -n 1 "$STUB/sgm-args" 2>/dev/null)"
check "(w1) the exit reason is logged" "1" "$(n "$I.wait" "exit=wake-silent-go")"

WSTEM="$(basename "$WD" .md)"
REAL_QL="$SGM_DIR/../queue-lock.sh"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED — slot released"
touch -d '46 minutes ago' "$WD"
go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
run
check "(p1) free-form park after READY cannot revive stale READY even after 45m" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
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
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
run
check "(p2b) noncanonical park does not take the short bound" "0/1" "$(n "$STUB/merges")/$rc"

reset yes
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
run
check "(p3) exited READY worker without explicit park retains 45m bound" "0/1" "$(n "$STUB/merges")/$rc"
touch -d '46 minutes ago' "$WD" "$GOF"
run
check "(p3) the same unparked READY worker merges after the normal bound" "1/0" "$(n "$STUB/merges")/$rc"

reset yes
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
printf '4242 claude --name %s\n' "$WSTEM" > "$STUB/ps"
run
check "(p4a) live unparked ps worker at 2m (<45m): no merge" "0" "$(n "$STUB/merges")"
check "(p4a) live unparked ps worker at 2m (<45m): no premature alive alert" "0" "$(n "$STUB/pages")"

reset yes
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
REL_TOK="$(bash "$REAL_QL" acquire "$WD" "sess-p4b-$$" | sed -n 's/^release-token: `\([^`]*\)`$/\1/p')"
run
check "(p4b) unparked worker holding fresh queue lock at 2m (<45m): no merge" "0" "$(n "$STUB/merges")"
check "(p4b) unparked worker holding fresh queue lock at 2m (<45m): no alert" "0" "$(n "$STUB/pages")"
bash "$REAL_QL" release "$WD" "$REL_TOK" >/dev/null 2>&1
run
check "(p4b) releasing the lock alone does not fast-merge unparked READY" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:45 WRAPPED — PR-OPEN-PARKED pr=77 head=$SHA — not merged yet"
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
run
check "(p2c) lone WRAPPED cannot establish parking" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:44 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:45 WRAPPED — PR-OPEN-PARKED pr=77 head=$SHA — not merged yet"
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
run
check "(p2c) the parked marker itself mentioning merged does not veto parking" "1/0" "$(n "$STUB/merges")/$rc"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:50 HALTED — chief halt"
touch -d '46 minutes ago' "$WD"
go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
run
check "(p5a) HALTED after PR-OPEN-PARKED: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:50 FINDING — issue spotted"
touch -d '46 minutes ago' "$WD"
go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
run
check "(p5b) FINDING after PR-OPEN-PARKED: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:50 LIVE — resumed working on feedback"
touch -d '46 minutes ago' "$WD"
go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
run
check "(p5c) plain LIVE after PR-OPEN-PARKED: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 00:50 PARKED-REVIEW — needs another review"
touch -d '46 minutes ago' "$WD"
go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
run
check "(p5c) a newer stop marker cannot revive stale READY after 45m" "0" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:50 LIVE — PR-OPEN-PARK-PENDING"
touch -d '46 minutes ago' "$WD"
go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
run
check "(p5c) unfinished park retry supersedes previous park and READY" "0" "$(n "$STUB/merges")"

reset yes "- 00:50 WRAPPED — PR #77 merged and verified"
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
echo 1 > "$STUB/rc.rc"
run
check "(p5d) normal post-merge WRAPPED does not re-trigger merge or false ready-check alert" "0" "$(n "$STUB/pages")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:50 WRAPPED — abandoned, closing the PR"
touch -d '46 minutes ago' "$WD"
go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
run
check "(p5g) plain WRAPPED after PR-OPEN-PARKED: no merge" "0" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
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
touch -d '46 minutes ago' "$WD"
go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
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
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
(cd "$CO" && CHIEF_SILENT_GO_QUEUE_LOCK="$WORK/no-queue-lock.sh" CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err"); rc=$?
check "(p7b) parked worker with no matching process, queue-lock helper unreadable at 2m: no merge" "0/1" "$(n "$STUB/merges")/$rc"

cat > "$STUB/ql-status.sh" <<'EOF'
#!/usr/bin/env bash
cat "$STUB/ql.out"
exit "$(cat "$STUB/ql.rc")"
EOF
for ql_case in stale stale-dead unknown; do
    reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
    touch -d '2 minutes ago' "$WD"
    go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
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
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
(cd "$CO" && CHIEF_WAIT_WORKER_SILENT_MIN=45 CHIEF_WAIT_PARKED_SILENT_MIN=5 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err")
check "(p5f) PR-OPEN-PARKED inside CHIEF_WAIT_PARKED_SILENT_MIN=5 (2m < 5m): no merge" "0" "$(n "$STUB/merges")"

reset yes "- 01:00 LIVE — handoff: context full, RESUME written: HIMMEL-1-N9b-thing-2026-11-05-RESUME.md, stopping"
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
printf '4242 claude --name %s\n' "$WSTEM" > "$STUB/ps"
run
check "(p6) hand-off worker still alive with no queue lock at 2m (<45m): no merge" "0" "$(n "$STUB/merges")"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA"
touch -d '2 minutes ago' "$WD"
go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
printf '4242 claude --name %s\n' "$WSTEM" > "$STUB/ps"
(cd "$CO" && CHIEF_SILENT_GO_QUEUE_LOCK="$WORK/no-queue-lock.sh" CHIEF_WAIT_WORKER_SILENT_MIN=45 bash "$SGM" --doc "$CD" --workers-from "$WM" --state "$STATE" > "$WORK/out" 2>"$WORK/err"); rc=$?
check "(p7) parked worker still alive, queue-lock helper unreadable at 2m: no merge" "0/1" "$(n "$STUB/merges")/$rc"

for p8_line in "- 00:45 LIVE — PR-OPEN-PARKED pr=88" "- 00:45 LIVE — PR-OPEN-PARKED #88" "- 00:45 LIVE — PR-OPEN-PARKED 88"; do
    reset yes "$p8_line"
    touch -d '46 minutes ago' "$WD"
    go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
    run
    check "(p8) '$p8_line' without head does not fall back to earlier READY 77" "0/1" "$(n "$STUB/merges")/$rc"
done

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=88" "- 00:46 WRAPPED — PR-OPEN-PARKED slot released"
touch -d '46 minutes ago' "$WD"
go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
run
check "(p8) PR-OPEN-PARKED pr=88 followed by WRAPPED — PR-OPEN-PARKED does not fall back to READY 77" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77"
touch -d '46 minutes ago' "$WD"
go_file "$SHA"; touch -d '46 minutes ago' "$GOF"
run
check "(p8) PR-OPEN-PARKED pr=77 without head cannot inherit matching READY 77" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:44 LIVE — PR-OPEN-PARKED pr=77 head=0000000000000000000000000000000000000000" "- 00:45 WRAPPED — PR-OPEN-PARKED pr=77 head=$SHA"
touch -d '2 minutes ago' "$WD"; go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
run
check "(p8) WRAPPED with different head cannot qualify for short bound" "0/1" "$(n "$STUB/merges")/$rc"

reset yes "- 00:45 LIVE — PR-OPEN-PARKED pr=77 head=$SHA" "- 00:46 FINDING — still working" "- 00:47 WRAPPED — PR-OPEN-PARKED pr=77 head=$SHA"
touch -d '2 minutes ago' "$WD"; go_file "$SHA"; touch -d '2 minutes ago' "$GOF"
run
check "(p8b) intervening FINDING invalidates matching WRAPPED park" "0/1" "$(n "$STUB/merges")/$rc"

echo
if [ "$fails" -eq 0 ]; then echo "test-silent-go-merge: all passed"; exit 0; fi
echo "test-silent-go-merge: $fails failed"; exit 1
