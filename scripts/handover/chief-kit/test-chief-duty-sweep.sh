#!/usr/bin/env bash
# shellcheck disable=SC2059
# test-chief-duty-sweep.sh — chief-duty-sweep.sh prints one DUTY line per owed chief
# action and nothing for a clean fleet: a fixture row per class, a control per class,
# and the two auto-run acts (the masked-CI rerun, the finding-delta judge spec).
#
# Linux-only kit (touch -d).
#
# CHIEF_DUTY_SWEEP overrides the script under test.
# Run: bash scripts/handover/chief-kit/test-chief-duty-sweep.sh
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -u
touch_at() { local e=$1; shift; touch -d "@$e" "$@" 2>/dev/null || touch -t "$(date -r "$e" +%Y%m%d%H%M.%S)" "$@"; }
HERE="$(cd "$(dirname "$0")" && pwd)"
SWEEP="${CHIEF_DUTY_SWEEP:-$HERE/chief-duty-sweep.sh}"
OWE="$HERE/owe.sh"
JUDGE="$HERE/gen-judge-brief.py"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
has() {
    case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (no '$2' in: $3)" ;; esac
}
hasnt() {
    case "$3" in *"$2"*) fail "$1 (found '$2' in: $3)" ;; *) pass "$1" ;; esac
}
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

WORK="$(mktemp -d "$(cd "${TMPDIR:-$HOME/himmel_tmp}" && pwd -P)/chief-duty-sweep-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/home"
export HOME="$WORK/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$WORK/policy.json"

NOW=1800000000
HREPO="$WORK/hrepo"
if ! { git init -q "$HREPO" && git -C "$HREPO" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m head \
    && H1="$(git -C "$HREPO" rev-parse HEAD)"; }; then echo "head fixture repo failed" >&2; exit 1; fi
H2=2222222222222222222222222222222222222222
H7_1=${H1:0:7}

STUB="$WORK/stub"; mkdir -p "$STUB/bin"
export STUB
# shellcheck disable=SC2016  # the stub body expands when the stub runs
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$STUB/path-gh-calls"\nexit 99\n' > "$STUB/bin/gh"
: > "$STUB/path-gh-calls"
cat > "$STUB/seam-gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/gh-calls"
exit "$(cat "$STUB/gh.rc" 2>/dev/null || echo 0)"
EOF
cat > "$STUB/delta" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/delta-calls"
cat "$STUB/delta.out" 2>/dev/null || echo trust
EOF
cat > "$STUB/t3-list" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/t3-list-calls"
cat "$STUB/t3-list.out" 2>/dev/null || echo '{"threads":[],"owned":[]}'
[ ! -f "$STUB/t3-list.rc" ] || exit "$(cat "$STUB/t3-list.rc")"
[ ! -f "$STUB/t3-list.sleep" ] || sleep 5
EOF
chmod +x "$STUB/bin/gh" "$STUB/seam-gh" "$STUB/delta" "$STUB/t3-list"
export PATH="$STUB/bin:$PATH"
unset T3_ACP_MCP_NODE T3_ACP_MCP_ENTRYPOINT
cat > "$STUB/t3-canary" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/t3-canary-calls"
exit 1
EOF
chmod +x "$STUB/t3-canary"
: > "$STUB/t3-canary-calls"
export T3_SEND_BIN="$STUB/t3-canary" CHIEF_DUTY_SWEEP_T3_LIST="$STUB/t3-list"

world() {
    rm -rf "$WORK/w"; mkdir -p "$WORK/w/bucket/verdicts" "$WORK/w/go/.locks/go" "$WORK/w/state" "$WORK/w/mirror"
    : > "$STUB/gh-calls"; : > "$STUB/delta-calls"; rm -f "$STUB/gh.rc" "$STUB/delta.out" "$STUB/t3-list.rc" "$STUB/t3-list.sleep" "$STUB/t3-list.out" "$STUB/t3-list-calls"
    B="$WORK/w/bucket"
    CHIEF="$B/2026-11-25XX-chief.md"
    printf '# chief\n' > "$CHIEF"
    DOC1="$B/$KP-9100-N1-thing-2026-11-25.md"
    set_tail "- 10:00 LIVE — working"
    set_lane t3
    printf '[{"number":101,"headRefName":"feat/'"$kp"'-9100-thing","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$H1" > "$WORK/w/prs.json"
    printf '[{"id":11,"name":"CI","event":"pull_request","status":"completed","conclusion":"success","created_at":"2026-11-25T09:00:00Z","head_sha":"%s","run_attempt":1}]\n' "$H1" > "$WORK/w/runs.json"
    printf '# source mirror_age_min=1\n' > "$WORK/w/dispositions.txt"
    notes_rows
}
notes_rows() {
    { [ "$#" -eq 0 ] || printf '%s\n' "$@"; printf '# open-notes: complete n=%s unverified=0 merge_hidden=0 mirror_cursor_age_min=0\n' "$#"; } > "$WORK/w/notes.txt"
}
set_tail() { printf '# '"$KP"'-9100 — worker N1\n\n## Results (newest at the bottom)\n%s\n' "$1" > "$DOC1"; }
set_lane() { printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"%s"}]}\n' "$DOC1" "$1" > "$WORK/w/fleet.json"; }

sweep_env() {
    local rlog="${REFUSALS_AT:-$WORK/w/refusals.jsonl}"
    [ "$rlog" != default ] || rlog=""
    USER_SLUG=u HIMMEL_GUARD_REFUSALS_LOG="$rlog" CHIEF_DUTY_STALL_SECS="${STALL_SECS:-3600}" CHIEF_DUTY_SWEEP_NOW="${SWEEP_AT:-$NOW}" CHIEF_DUTY_SWEEP_PRS="$WORK/w/prs.json" CHIEF_DUTY_SWEEP_RUNS="$WORK/w/runs.json" \
        CHIEF_DUTY_SWEEP_GO_ROOT="$WORK/w/go" CHIEF_DUTY_SWEEP_MIRROR="$WORK/w/mirror" \
        CHIEF_DUTY_SWEEP_DISPOSITIONS="$WORK/w/dispositions.txt" CHIEF_DUTY_SWEEP_RESUME_NOTES="$WORK/w/notes.txt" CHIEF_DUTY_SWEEP_GH="$STUB/seam-gh" \
        CHIEF_DUTY_SWEEP_DELTA="$STUB/delta" CHIEF_DUTY_SWEEP_T3_LIST="$STUB/t3-list" TICK_STATE_DIR="$WORK/w/state" CANCEL_RUNS_PACE_STATE="$WORK/w/pace" \
        bash "$SWEEP" --doc "$CHIEF" --workers-from "$WORK/w/fleet.json" --bucket "$B"
}
sweep() {
    OUT=$(sweep_env 2>"$WORK/w/err")
    RC=$?
}

world
sweep
check "clean: exit 0" 0 "$RC"
check "clean: prints nothing" "" "$OUT"
check "clean: no gh call at all" "" "$(cat "$STUB/gh-calls" "$STUB/path-gh-calls")"

world; set_tail "- 10:05 READY 101 $H1 GREEN"
sweep
has "go-owed: listed" "DUTY go-owed 101@$H7_1 :: " "$OUT"
has "go-owed: carries a next command" " :: next: " "$OUT"
touch "$WORK/w/go/.locks/go/101.$H1"
sweep
hasnt "go-owed: a GO file clears it" "go-owed" "$OUT"
set_answer() {
    awk -v a="$1" '/^## Results/ && !d { printf "> **Completes ticket:** %s\n\n", a; d = 1 } { print }' "$DOC1" > "$DOC1.new" && mv "$DOC1.new" "$DOC1"
}
go_owed() { printf '%s\n' "$OUT" | grep '^DUTY go-owed '; }
merge_owed() { printf '%s\n' "$OUT" | grep '^DUTY merge-owed '; }
COMPARE=" :: next: first compare with the PR text (gh pr view 101 --json body --jq .body) and take no when it says completes-ticket: no or leaves a remainder; then bash "
for ans in yes no; do
    world; set_tail "- 10:05 READY 101 $H1 GREEN"; set_answer "$ans"
    sweep
    has "go-owed: the readiness command carries the answer $ans" "/ready-check.sh --contract $ans 101 $H1, then" "$(go_owed)"
    has "go-owed: the go-ahead command carries the answer $ans" "/go.sh --contract $ans 101 $H1 (" "$(go_owed)"
    if [ "$ans" = yes ]; then
        has "go-owed: a yes is compared with the PR text first" "$COMPARE" "$(go_owed)"
    else
        hasnt "go-owed: a no asks for no comparison" "first compare" "$(go_owed)"
    fi
done
world; set_tail "- 10:05 READY 101 $H1 GREEN"; set_answer yes; set_answer no
sweep
has "go-owed: with both answers in the doc, no wins as at the merge" "/go.sh --contract no 101 $H1 (" "$(go_owed)"
world; set_tail "- 09:00 LIVE — quoting
> **Completes ticket:** yes
- 10:05 READY 101 $H1 GREEN"
sweep
has "go-owed: with no answer above Results, finding it is the next step" " :: next: find the answer: does PR 101 finish its ticket?" "$(go_owed)"
has "go-owed: and the PR text is the claim of the worker" "the claim of the worker, which you confirm" "$(go_owed)"
hasnt "go-owed: and no command without the answer is printed" "ready-check.sh 101" "$(go_owed)"
hasnt "go-owed: and none with a guessed one" "--contract yes 101" "$(go_owed)"
world; set_tail "- 10:05 READY 101 $H1 GREEN"; set_answer yes; set_lane native
sweep
has "go-owed: a native worker's line is unchanged" "/auto-go.sh --dry-run --doc " "$(go_owed)"
hasnt "go-owed: and carries no contract, auto-go reads the brief itself" "--contract" "$(go_owed)"
world; set_tail "- 10:05 READY 101 $H1 GREEN
- 10:20 BLOCKED — needs a ruling"
sweep
hasnt "go-owed: a later BLOCKED supersedes the READY" "go-owed" "$OUT"
world; set_tail "- 10:05 READY 101 $H2 GREEN"
sweep
hasnt "go-owed: a READY at a head the PR no longer has is not listed" "go-owed" "$OUT"

world; set_tail "- 10:05 READY 101 $H1 GREEN"
touch_at "$((NOW - 660))" "$WORK/w/go/.locks/go/101.$H1"
sweep
has "merge-owed: t3 lane, GO file 11 min old" "DUTY merge-owed 101@$H7_1 :: " "$OUT"
hasnt "merge-owed: and no go-owed beside it" "go-owed" "$OUT"
for pair in "yes yes 1" "yes no 0" "no yes 1" "no no 0"; do
    read -r ans signed want <<< "$pair"
    world; set_tail "- 10:05 READY 101 $H1 GREEN"; set_answer "$ans"
    printf 'contract=%s\n' "$signed" > "$WORK/w/go/.locks/go/101.$H1"
    touch_at "$((NOW - 660))" "$WORK/w/go/.locks/go/101.$H1"
    sweep
    check "merge-owed: doc $ans, GO $signed: the closing flag is printed $want time(s)" "$want" "$(merge_owed | grep -c -- ' 101 --jira-transition ')"
done
for ans in yes no none; do
    world; set_tail "- 10:05 READY 101 $H1 GREEN"; [ "$ans" = none ] || set_answer "$ans"
    touch_at "$((NOW - 660))" "$WORK/w/go/.locks/go/101.$H1"
    sweep
    hasnt "merge-owed: doc $ans, GO without a contract: no merge is printed" "merge-on-green.sh 101" "$(merge_owed)"
    case "$ans" in
        yes) has "merge-owed: doc yes, GO without a contract: the comparison comes first" "$COMPARE" "$(merge_owed)" ;;
        none) has "merge-owed: neither has an answer: finding it is the next step" " :: next: find the answer: does PR 101 finish its ticket?" "$(merge_owed)" ;;
    esac
    [ "$ans" = none ] || has "merge-owed: doc $ans, GO without a contract: go.sh is the next step" "/go.sh --contract $ans 101 $H1 (" "$(merge_owed)"
done
world; set_tail "- 10:05 READY 101 $H1 GREEN"
touch_at "$((NOW - 540))" "$WORK/w/go/.locks/go/101.$H1"
sweep
hasnt "merge-owed: GO file 9 min old waits" "merge-owed" "$OUT"
touch_at "$((NOW - 660))" "$WORK/w/go/.locks/go/101.$H1"; set_lane native
sweep
hasnt "merge-owed: a native worker merges itself" "merge-owed" "$OUT"

world; set_tail "- 10:05 FINDING — which path do you want?"
sweep
has "answer-owed: an open FINDING" "DUTY answer-owed N1 :: " "$OUT"
world; set_tail "- 10:05 FINDING — which path?
- 10:20 RESOLVED — ruling received"
sweep
hasnt "answer-owed: RESOLVED retires it" "answer-owed" "$OUT"
world; set_tail "- 10:05 BLOCKED — a permission prompt
- 10:30 LIVE — still waiting"
sweep
has "answer-owed: a BLOCKED stays owed under later LIVE bullets" "DUTY answer-owed N1 :: " "$OUT"

masked_runs() {
    printf '[{"id":11,"name":"CI","event":"pull_request","status":"completed","conclusion":"%s","created_at":"2026-11-25T09:00:00Z","head_sha":"%s","run_attempt":1},{"id":12,"name":"CI","event":"%s","status":"completed","conclusion":"%s","created_at":"2026-11-25T09:30:00Z","head_sha":"%s","run_attempt":%s}]\n' \
        "$1" "$H1" "${4:-pull_request}" "$2" "$H1" "$3" > "$WORK/w/runs.json"
}
world; masked_runs success cancelled 1
sweep
has "ci-masked: listed" "DUTY ci-masked 101@$H7_1 :: " "$OUT"
has "ci-masked: rerun reported" "DUTY-RAN ci-masked 101@$H7_1 rerun 12 rc=0" "$OUT"
want_slug=$(git -C "$HERE" remote get-url origin 2>/dev/null | sed -E 's#^(git@[^:]+:|https?://[^/]+/)##; s#\.git$##')
check "ci-masked: one rerun, --failed, against this repo" "run rerun 12 --failed -R $want_slug" "$(sed -n 1p "$STUB/gh-calls")"
sweep
check "ci-masked: a second sweep reruns nothing" "1" "$(grep -c . "$STUB/gh-calls")"
has "ci-masked: stays listed as sent" "rerun sent" "$OUT"
hasnt "ci-masked: no second DUTY-RAN" "DUTY-RAN" "$OUT"
world; masked_runs success cancelled 1
CHIEF_DUTY_AUTORUN=0 sweep
has "ci-masked: AUTORUN=0 still lists" "DUTY ci-masked 101@$H7_1" "$OUT"
check "ci-masked: AUTORUN=0 makes no gh call" "" "$(cat "$STUB/gh-calls")"
world; masked_runs success cancelled 2
sweep
has "ci-masked: attempt 2 lists cancelled x2" "cancelled x2" "$OUT"
check "ci-masked: attempt 2 is never rerun" "" "$(cat "$STUB/gh-calls")"
world; masked_runs success cancelled 1 push
sweep
check "ci-masked: a push-event run is ignored" "" "$OUT"
world; masked_runs success failure 1
sweep
has "ci-masked: a failure after green is listed" "DUTY ci-masked 101@$H7_1" "$OUT"
check "ci-masked: a failure is never rerun" "" "$(cat "$STUB/gh-calls")"
world; masked_runs success cancelled 1
printf '[{"number":101,"headRefName":"feat/x","headRefOid":"%s","isDraft":false,"isCrossRepository":true,"baseRefName":"main"}]\n' "$H1" > "$WORK/w/prs.json"
sweep
check "ci-masked: a fork PR is skipped" "" "$OUT"
world; masked_runs success cancelled 1
for n in 1 2 3 4 5 6 7 8 9 10; do printf 'reserve %s 90%s %s 9%s\n' "$((NOW - 600))" "$n" "$H2" "$n"; done > "$WORK/w/state/chief-duty-sweep-reruns"
sweep
has "ci-masked: ten reruns in the hour hold the eleventh" "held: hourly cap" "$OUT"
check "ci-masked: hourly cap means no gh call" "" "$(cat "$STUB/gh-calls")"
world; masked_runs success cancelled 1
printf '%s\n' "$((NOW - 600))" > "$WORK/w/pace"
sweep
has "ci-masked: a drain 10 min ago holds the rerun" "held: drain" "$OUT"
check "ci-masked: held means no gh call" "" "$(cat "$STUB/gh-calls")"
world; masked_runs success cancelled 1
printf '%s\n' "$((NOW - 300))" > "$WORK/w/pace"
CHIEF_DUTY_AUTORUN=0 sweep
has "ci-masked: drain beats autorun off" "held: drain 5m ago" "$OUT"
world; masked_runs success cancelled 1
mkdir "$WORK/w/pace"
sweep
has "ci-masked: an unreadable pace file holds the rerun" "held: pace file unread" "$OUT"
check "ci-masked: an unreadable pace file makes no gh call" "" "$(cat "$STUB/gh-calls")"
world; masked_runs success cancelled 1
sweep_env >"$WORK/w/p1" 2>&1 &
sweep_env >"$WORK/w/p2" 2>&1 &
wait
check "ci-masked: two parallel sweeps make one rerun call" "1" "$(grep -c . "$STUB/gh-calls")"
H3=3333333333333333333333333333333333333333
world
printf '[{"number":101,"headRefName":"a","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"},{"number":102,"headRefName":"b","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"},{"number":103,"headRefName":"c","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$H1" "$H2" "$H3" > "$WORK/w/prs.json"
: > "$WORK/w/runs.json"
{
    printf '['
    sep=""
    for pair in "1 $H1" "2 $H2" "3 $H3"; do
        n=${pair%% *}; h=${pair#* }
        printf '%s{"id":%s1,"name":"CI","event":"pull_request","status":"completed","conclusion":"success","created_at":"2026-11-25T09:00:00Z","head_sha":"%s","run_attempt":1},{"id":%s2,"name":"CI","event":"pull_request","status":"completed","conclusion":"cancelled","created_at":"2026-11-25T09:30:00Z","head_sha":"%s","run_attempt":1}' "$sep" "$n" "$h" "$n" "$h"
        sep=","
    done
    printf ']\n'
} > "$WORK/w/runs.json"
sweep
check "ci-masked: two reruns per sweep" "2" "$(grep -c . "$STUB/gh-calls")"
has "ci-masked: the third is held, not reserved" "held: two reruns this sweep" "$OUT"
sweep
check "ci-masked: the held one is rerun by the next sweep" "3" "$(grep -c . "$STUB/gh-calls")"
world; masked_runs success cancelled 1
printf '1\n' > "$STUB/gh.rc"
sweep
has "ci-masked: a failed rerun is reported" "DUTY-RAN ci-masked 101@$H7_1 rerun 12 rc=1" "$OUT"
has "ci-masked: a failed rerun is not called sent" "the rerun failed rc=1" "$OUT"
hasnt "ci-masked: a failed rerun never says sent" "rerun sent" "$OUT"
world
printf '[{"id":11,"name":"CI","event":"pull_request","status":"completed","conclusion":"success","created_at":"2026-11-25T09:00:00Z","head_sha":"%s","run_attempt":1},{"id":12,"name":"CI","event":"pull_request","status":"completed","conclusion":"cancelled","created_at":"2026-11-25T09:30:00Z","head_sha":"%s","run_attempt":1},{"id":13,"name":"CI","event":"pull_request","status":"in_progress","conclusion":null,"created_at":"2026-11-25T10:00:00Z","head_sha":"%s","run_attempt":1}]\n' "$H1" "$H1" "$H1" > "$WORK/w/runs.json"
sweep
check "ci-masked: a newer run still in progress means nothing is masked" "" "$OUT"
check "ci-masked: and no rerun" "" "$(cat "$STUB/gh-calls")"
world; rm -f "$DOC1"
sweep
has "a missing worker doc is named" "DUTY? worker N1 unread" "$OUT"
world; chmod 000 "$DOC1"
sweep
chmod 644 "$DOC1"
if [ "$(id -u)" = 0 ]; then pass "an unreadable worker doc is named (skipped as root)"; else has "an unreadable worker doc is named" "DUTY? worker N1 unread" "$OUT"; fi
world; printf '{"schema":1,"workers":[42]}\n' > "$WORK/w/fleet.json"
sweep
has "a leg that is not an object is named" "DUTY? fleet unread" "$OUT"
world; printf '{"schema":1,"workers":[]}\n' > "$WORK/w/fleet.json"; printf '[]\n' > "$WORK/w/prs.json"
sweep
check "an empty legs array is a clean fleet" "" "$OUT"
world; : > "$WORK/w/prs.json"
sweep
has "a zero-byte PR list is named" "DUTY? prs unread" "$OUT"
world
printf '# '"$KP"'-9100 — worker N1\n\n## Notes\n- BLOCKED — an example quoted from the brief\n\n## Results (newest at the bottom)\n- 10:00 LIVE — working\n' > "$DOC1"
sweep
hasnt "a marker above the Results section is not read" "answer-owed" "$OUT"
world; mkdir -p "$B/a b"; DOC1="$B/a b/doc.md"; set_tail "- 10:05 READY 101 $H1 GREEN"; set_lane t3
printf 'contract=no\n' > "$WORK/w/go/.locks/go/101.$H1"
touch_at "$((NOW - 660))" "$WORK/w/go/.locks/go/101.$H1"
sweep
has "a path with a space is quoted in the printed merge command" "--worker-doc $B/a\\ b/doc.md " "$OUT"
world; masked_runs success cancelled 1
printf 'reserve %s 101 %s 12\n' "$NOW" "$H1" > "$WORK/w/state/chief-duty-sweep-reruns"
sweep
has "ci-masked: a reservation with no result row is an unknown outcome" "outcome unknown" "$OUT"
hasnt "ci-masked: and is not called sent" "rerun sent" "$OUT"
check "ci-masked: and makes no gh call" "" "$(cat "$STUB/gh-calls")"

verdict() {
    mkdir -p "$B/verdicts/$1"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    printf '# VERDICT %s - judge\n\n## Verdict\n\n**%s** for head `%s`\n\npr: %s\n' "$1" "$4" "$3" "$2" > "$B/verdicts/$1/judge.md"
}
world; set_tail "- 10:05 READY 101 $H1 GREEN"
printf '[{"number":101,"headRefName":"feat/'"$kp"'-9100-thing","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$H1" > "$WORK/w/prs.json"
verdict j101a 101 "$H2" GO
printf 'finding\n' > "$STUB/delta.out"
sweep
has "judge-owed: a verdict at an older head, delta finding" "DUTY judge-owed 101@$H7_1 :: " "$OUT"
SPEC="$WORK/w/state/chief-duty-judge/101-$H7_1.json"
if [ -s "$SPEC" ]; then pass "judge-owed: spec written"; else fail "judge-owed: spec written ($SPEC)"; fi
has "judge-owed: the next names gen-judge-brief" "gen-judge-brief.py" "$OUT"
GEN_HD="$WORK/w/handovers"; mkdir -p "$GEN_HD"
case "$GEN_HD" in "$WORK"/*) pass "sandbox: the handover root the generator gets lies under this suite's work dir" ;;
    *) fail "sandbox: $GEN_HD escapes $WORK; a dispatch would mark the real bucket"; exit 1 ;; esac
(cd "$HREPO" && GEN_JUDGE_BRIEF_GH=/bin/false HANDOVER_DIR="$GEN_HD" USER_SLUG=u python3 -I "$JUDGE" "$SPEC" --chief test-chief --dispatch-json >"$WORK/w/spec.out" 2>"$WORK/w/spec.err")
check "judge-owed: gen-judge-brief accepts the spec" 0 "$?"
touch_at "$(( $(date +%s) - 7200 ))" "$SPEC"
sum1=$(sha256sum "$SPEC" | cut -d' ' -f1)
mt1=$(stat -c %Y "$SPEC" 2>/dev/null || stat -f %m "$SPEC")
sweep
check "judge-owed: spec content never rewritten" "$sum1" "$(sha256sum "$SPEC" | cut -d' ' -f1)"
check "judge-owed: spec file never replaced" "$mt1" "$(stat -c %Y "$SPEC" 2>/dev/null || stat -f %m "$SPEC")"
has "judge-owed: the classifier reads the selected verdict file" "--verdict-file $B/verdicts/j101a/judge.md $H2 $H1" "$(cat "$STUB/delta-calls")"
has "judge-owed: the finding item carries the router's J2 answer and its ROUTE line" "(router: J2 sonnet high, ROUTE: judge re-judge finding $H1)" "$OUT"
printf 'trust\n' > "$STUB/delta.out"; rm -rf "$WORK/w/state/chief-duty-judge"
sweep
has "judge-owed: the trust item carries the router's J0 answer and its ROUTE line" "(router: J0 opus high, ROUTE: judge re-judge trust $H1)" "$OUT"
RROOT="$(cd "$HERE/../../.." && pwd)"
FK="$WORK/fk-router"
mkdir -p "$FK/scripts/handover/chief-kit" "$FK/scripts/lanes"
for f in "$RROOT"/scripts/*; do b="$(basename "$f")"; case "$b" in lanes | handover) ;; *) ln -s "$f" "$FK/scripts/$b" ;; esac; done
for f in "$RROOT"/scripts/handover/*; do b="$(basename "$f")"; [ "$b" = chief-kit ] || ln -s "$f" "$FK/scripts/handover/$b"; done
for f in "$RROOT"/scripts/handover/chief-kit/*; do ln -s "$f" "$FK/scripts/handover/chief-kit/$(basename "$f")"; done
for f in "$RROOT"/scripts/lanes/*; do b="$(basename "$f")"; [ "$b" = route.mjs ] || ln -s "$f" "$FK/scripts/lanes/$b"; done
for f in "$RROOT"/* "$RROOT"/.claude; do b="$(basename "$f")"; [ "$b" = scripts ] || [ -e "$FK/$b" ] || ln -s "$f" "$FK/$b"; done
printf 'process.stderr.write("router down\\n"); process.exit(3);\n' > "$FK/scripts/lanes/route.mjs"
rm -rf "$WORK/w/state/chief-duty-judge"
SWEEP_REAL="$SWEEP"; SWEEP="$FK/scripts/handover/chief-kit/chief-duty-sweep.sh"
sweep
SWEEP="$SWEEP_REAL"
has "judge-owed: a failing router leaves a judge-owed item that says the router refused" "the router refused the judge ask" "$OUT"
hasnt "judge-owed: a failing router names no dispatch command" "gen-judge-brief.py" "$OUT"
check "judge-owed: a failing router writes no spec" "" "$(ls "$WORK/w/state/chief-duty-judge" 2>/dev/null)"
printf 'none\n' > "$STUB/delta.out"; rm -rf "$WORK/w/state/chief-duty-judge"
sweep
hasnt "judge-owed: delta none needs no judge" "judge-owed" "$OUT"
printf 'trust\n' > "$STUB/delta.out"
verdict j101b 101 "$H1" GO
sweep
hasnt "judge-owed: a verdict at the READY head clears it" "judge-owed" "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"
sweep
has "judge-owed: no verdict on the PR is a first judge, go-owed only" "DUTY go-owed 101@$H7_1" "$OUT"
hasnt "judge-owed: no prior verdict means no judge-owed" "judge-owed" "$OUT"
H3=3333333333333333333333333333333333333333
noop_record() {
    mkdir -p "$B/verdicts/$1"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    printf '# VERDICT %s - judge\n\n## Verdict\n\n**GO** for head `%s`\n\npr: 101\ndelta: no-op\ndelta-judged: %s\ndelta-class: none\n' "$1" "$H3" "$2" > "$B/verdicts/$1/judge.md"
}
world; set_tail "- 10:05 READY 101 $H1 GREEN"
verdict j101a 101 "$H2" GO
touch_at "$(( $(date +%s) - 7200 ))" "$B/verdicts/j101a/judge.md"
noop_record j101n "$H2"
printf 'finding\n' > "$STUB/delta.out"
sweep
has "judge-owed: a newest no-op record is followed to the real judged head" "--verdict-file $B/verdicts/j101a/judge.md $H2 $H1" "$(cat "$STUB/delta-calls")"
hasnt "judge-owed: the no-op record is never the classifier's input" "j101n" "$(cat "$STUB/delta-calls")"
has "judge-owed: listed after a no-op record" "DUTY judge-owed 101@$H7_1 :: " "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"
noop_record j101n "$H2"
sweep
check "judge-owed: a no-op record whose judged head has no record asks the classifier nothing" "" "$(cat "$STUB/delta-calls")"
has "judge-owed: and fails closed to a trust delta" "is a trust delta" "$OUT"

ticket() {
    printf -- '---\nkey: "%s"\nstatus: "%s"\nlabels: %s\nfixVersions: ["v1.1.3"]\n---\n# %s\n' "$1" "$3" "$2" "$1" > "$WORK/w/mirror/$1.md"
}
world
ticket $KP-9201 '["operator-directed","phase:sliced"]' "To Do"
ticket $KP-9202 '["operator-directed"]' "To Do"
ticket $KP-9203 '["phase:sliced"]' "To Do"
ticket $KP-9204 '["operator-directed"]' "In Progress"
printf '# disposition '"$KP"'-9201 listed LOCAL tier 2\n# disposition '"$KP"'-9202 owned by N3\n# disposition '"$KP"'-9203 listed LOCAL tier 3\n# disposition '"$KP"'-9204 listed LOCAL tier 2\n' > "$WORK/w/dispositions.txt"
sweep
has "dispatch-owed: operator-directed To Do, listed" "DUTY dispatch-owed $KP-9201 :: " "$OUT"
hasnt "dispatch-owed: an owned ticket is not owed" "$KP-9202" "$OUT"
hasnt "dispatch-owed: no operator-directed label" "$KP-9203" "$OUT"
hasnt "dispatch-owed: not To Do" "$KP-9204" "$OUT"
hasnt "dispatch-owed: a healthy read prints no pool-unread line" "pool unread" "$OUT"
printf '# open PRs unknown (the PR list failed)\n# disposition '"$KP"'-9201 listed LOCAL tier 2\n' > "$WORK/w/dispositions.txt"
sweep
has "dispatch-owed: open PRs unknown reads as pool unread" "DUTY? pool unread" "$OUT"
hasnt "dispatch-owed: open PRs unknown lists no ticket" "dispatch-owed" "$OUT"
printf '# core-check failed: the classifier could not run\n# disposition '"$KP"'-9201 listed LOCAL tier 2\n' > "$WORK/w/dispositions.txt"
sweep
has "dispatch-owed: core-check failed reads as pool unread" "DUTY? pool unread" "$OUT"
hasnt "dispatch-owed: core-check failed lists no ticket" "dispatch-owed" "$OUT"
printf '# disposition '"$KP"'-9201 listed LOCAL tier 2\n' > "$WORK/w/dispositions.txt"
touch_at "$(( $(date +%s) - 1860 ))" "$WORK/w/dispositions.txt"
sweep
has "dispatch-owed: a copy older than 1800 s reads as pool unread" "DUTY? pool unread" "$OUT"
hasnt "dispatch-owed: a stale copy lists no ticket" "dispatch-owed" "$OUT"
touch_at "$(( $(date +%s) - 1740 ))" "$WORK/w/dispositions.txt"
sweep
has "dispatch-owed: a copy under 1800 s is judged" "DUTY dispatch-owed $KP-9201 :: " "$OUT"

t3_world() {
    world
    ticket $KP-9211 '["operator-directed"]' "To Do"
    ticket $KP-9212 '["operator-directed"]' "To Do"
    ticket $KP-9213 '["operator-directed"]' "To Do"
    printf '# disposition '"$KP"'-9211 listed LOCAL tier 2\n# disposition '"$KP"'-9212 listed LOCAL tier 2\n# disposition '"$KP"'-9213 listed LOCAL tier 2\n' > "$WORK/w/dispositions.txt"
    printf '{"schema":1,"workers":[{"doc":"%s/%s-9211-N5-t3-a-2026-11-25.md","label":"N5","lane":"t3","t3_thread":"live1"},{"doc":"%s/%s-9212-N6-t3-b-2026-11-25.md","label":"N6","lane":"t3","t3_thread":"dead1"}]}\n' "$B" "$KP" "$B" "$KP" > "$WORK/w/fleet.json"
    printf '{"threads":[{"threadId":"live1","state":"waiting"},{"threadId":"dead1","state":"settled"}],"owned":[]}\n' > "$STUB/t3-list.out"
}
t3_world
sweep
hasnt "dispatch-owed: a key owned by a live T3 thread is not listed" "dispatch-owed $KP-9211" "$OUT"
has "dispatch-owed: a key whose T3 owner settled is still listed" "DUTY dispatch-owed $KP-9212 :: " "$OUT"
has "dispatch-owed: a key with no T3 row is still listed" "DUTY dispatch-owed $KP-9213 :: " "$OUT"
check "dispatch-owed: the thread list is read without the process walk" "--no-procs" "$(cat "$STUB/t3-list-calls")"
printf '{"threads":[{"threadId":"live1","state":"running"}],"owned":[]}\n' > "$STUB/t3-list.out"
sweep
has "dispatch-owed: a key whose T3 thread left the list is still listed" "DUTY dispatch-owed $KP-9212 :: " "$OUT"
hasnt "dispatch-owed: a running T3 thread owns its key" "dispatch-owed $KP-9211" "$OUT"
printf '{"threads":[{"threadId":"live1"}],"owned":[]}\n' > "$STUB/t3-list.out"
sweep
has "dispatch-owed: a thread with no state proves no owner, so the key is listed" "DUTY dispatch-owed $KP-9211 :: " "$OUT"
printf '{"threads":[{"threadId":"live1","state":"waiting"}],"owned":[]}\n{bad\n' > "$STUB/t3-list.out"
sweep
has "dispatch-owed: a thread list that is partly unparseable proves no owner, so the key is listed" "DUTY dispatch-owed $KP-9211 :: " "$OUT"
printf '{"threads":{"x":{"threadId":"live1","state":"waiting"}},"owned":[]}\n' > "$STUB/t3-list.out"
sweep
has "dispatch-owed: a thread list whose threads is not an array proves no owner, so the key is listed" "DUTY dispatch-owed $KP-9211 :: " "$OUT"
printf '{"threads":[{"threadId":"live1","state":"waiting"}],"owned":[]}\n' > "$STUB/t3-list.out"
printf '2\n' > "$STUB/t3-list.rc"
sweep
has "dispatch-owed: a failed thread list command proves no owner even when it printed a live owner, so the key is listed" "DUTY dispatch-owed $KP-9211 :: " "$OUT"
t3_world
printf '{"schema":1,"workers":[{"doc":"%s/%s-9211-N5-t3-a-2026-11-25.md","label":"N5","lane":"t3","t3_thread":"pending"}]}\n' "$B" "$KP" > "$WORK/w/fleet.json"
sweep
has "dispatch-owed: a pending T3 row owns nothing yet" "DUTY dispatch-owed $KP-9211 :: " "$OUT"
check "dispatch-owed: no bound t3 row, no thread list call" "" "$(cat "$STUB/t3-list-calls" 2>/dev/null)"

ru_world() {
    world
    RN="$B/${KP}-9301-N9-thing-RESUME.md"; printf '# resume\n' > "$RN"
    notes_rows "NOTE	${KP}-9301	$RN	2027-01-12T08:00:00Z	status=To Do	orig=-"
}
ru_live() { printf '# chief\n\n## Live state\n\n%s\n\n## Results\n' "$1" > "$CHIEF"; }
ru_world
sweep
has "resume-unowned: a RESUME doc with no wake raises the duty, naming key, doc and age" "DUTY resume-unowned ${KP}-9301 $RN 3d :: " "$OUT"
has "resume-unowned: the row says no pool-disposition line carries a wake" "no pool-disposition line with a wake" "$OUT"
ru_live "queue: ${KP}-9301 HELD wake=pr:555 resume=$RN"
sweep
has "resume-unowned: a wake only in the free-text queue line is not read" "DUTY resume-unowned ${KP}-9301 " "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold waits on PR 555 wake=pr:555"
sweep
hasnt "resume-unowned: a pool-disposition line with wake=pr:<n> clears it" "resume-unowned" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold after ${KP}-9400 wake=done:${KP}-9400"
sweep
has "resume-unowned: wake=done:<KEY> on a key with no live owner holds nothing" "wake=done:${KP}-9400 has no live owner" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold after ${KP}-9100 wake=done:${KP}-9100"
printf '[]\n' > "$WORK/w/prs.json"
sweep
hasnt "resume-unowned: wake=done:<KEY> on a key a live worker holds clears it" "resume-unowned" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold after ${KP}-9302 wake=done:${KP}-9302"
printf '[{"number":102,"headRefName":"fix/'"$kp"'-9302-x","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$H2" > "$WORK/w/prs.json"
sweep
hasnt "resume-unowned: wake=done:<KEY> on a key an open PR holds clears it" "resume-unowned" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold until itself is done wake=done:${KP}-9301"
sweep
has "resume-unowned: a wake on the ticket's own key still raises the duty" "DUTY resume-unowned $KP-9301 " "$OUT"
has "resume-unowned: a self-wait is named stale with its fix" "wake=done:$KP-9301 is stale: it waits on its own ticket; name what it waits on, or use wake=chief:<what> when only the chief can act" "$OUT"
hasnt "resume-unowned: a self-wait is not read as no live owner" "has no live owner" "$OUT"
ru_live "pool-disposition: $KP-9301 wake=pr:555"
sweep
has "resume-unowned: a line with no disposition verb is not a wake" "has no slice|close|question|hold|park verb" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold until the worker ends wake=done:N92002"
sweep
has "resume-unowned: a wake on a worker in no manifest is reported stale" "DUTY resume-unowned ${KP}-9301 " "$OUT"
has "resume-unowned: the stale wake is named" "wake=done:N92002 is stale: no worker N92002 in the fleet manifest" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold until N1 ends wake=done:N1"
sweep
has "resume-unowned: done: on a live worker label is not the grammar" "wake=done:N1 is not a wake: done: takes a ticket key" "$OUT"
ru_live "pool-disposition: ${KP}-9301 park until february wake=date:2027-02-01"
sweep
has "resume-unowned: a date wake holds nothing" "wake=date:2027-02-01 holds nothing" "$OUT"
ru_live "pool-disposition: ${KP}-9301 park waits on a file wake=file:/x/y"
sweep
has "resume-unowned: a file wake still raises the duty" "DUTY resume-unowned ${KP}-9301 " "$OUT"
has "resume-unowned: a file wake still holds nothing" "wake=file:/x/y holds nothing" "$OUT"
hasnt "resume-unowned: a file wake prints no waits row" "NOTE resume-waits" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold finished, proof owed wake=proof:${KP}-9301"
sweep
hasnt "resume-unowned: wake=proof:<KEY> owns the note" "DUTY resume-unowned" "$OUT"
has "resume-unowned: wake=proof:<KEY> prints its own non-blocking row" "NOTE resume-waits ${KP}-9301 $RN 3d :: " "$OUT"
has "resume-unowned: the proof row names the event" "waits on proof:${KP}-9301" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold finished, proof owed on another ticket wake=proof:${KP}-9500"
sweep
hasnt "resume-unowned: wake=proof:<KEY> on another key owns the note" "DUTY resume-unowned" "$OUT"
has "resume-unowned: the proof row names the other key" "waits on proof:${KP}-9500" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold waits on the operator wake=operator"
sweep
hasnt "resume-unowned: wake=operator owns the note" "DUTY resume-unowned" "$OUT"
has "resume-unowned: wake=operator prints its own non-blocking row" "NOTE resume-waits ${KP}-9301 $RN 3d :: " "$OUT"
has "resume-unowned: the operator row names the event" "waits on operator" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold waits on a release wake=upstream:skillspector-release"
sweep
hasnt "resume-unowned: wake=upstream:<what> owns the note" "DUTY resume-unowned" "$OUT"
has "resume-unowned: wake=upstream:<what> prints its own non-blocking row" "NOTE resume-waits ${KP}-9301 $RN 3d :: " "$OUT"
has "resume-unowned: the upstream row names the event" "waits on upstream:skillspector-release" "$OUT"
ru_live "pool-disposition: $KP-9301 hold the chief must rule wake=chief:rule-the-slice"
sweep
hasnt "resume-unowned: wake=chief:<what> owns the note" "DUTY resume-unowned" "$OUT"
has "resume-unowned: wake=chief:<what> prints its own non-blocking row" "NOTE resume-waits $KP-9301 $RN 3d :: " "$OUT"
has "resume-unowned: the chief row names the chief action" "waits on chief:rule-the-slice" "$OUT"
has "resume-unowned: the chief row says the chief acts" "the chief does it" "$OUT"
check "resume-unowned: a chief wake prints one row" "1" "$(printf '%s\n' "$OUT" | grep -c '^NOTE resume-waits ')"
ru_live "pool-disposition: $KP-9301 hold the chief must rule wake=chief:rule-the-slice"
notes_rows "NOTE	$KP-9301	$RN	2027-01-12T08:00:00Z	status=To Do	orig=-"
RO_OUT="$(CHIEF_DUTY_SWEEP_NOW="$NOW" CHIEF_DUTY_SWEEP_PRS="$WORK/w/prs.json" TICK_STATE_DIR="$WORK/w/state" bash "$SWEEP" --resume-only --doc "$CHIEF" --workers-from "$WORK/w/fleet.json" --notes "$WORK/w/notes.txt" 2>&1)"; RO_RC=$?
check "resume-unowned: --resume-only with a chief wake exits 0" 0 "$RO_RC"
check "resume-unowned: --resume-only with a chief wake leaves chief.sh's filter no row" "0" "$(printf '%s\n' "$RO_OUT" | awk '/^DUTY resume-unowned /' | grep -c .)"
check "resume-unowned: --resume-only with a chief wake still prints the waits row" "1" "$(printf '%s\n' "$RO_OUT" | grep -c '^NOTE resume-waits .*waits on chief:rule-the-slice')"
ru_live "pool-disposition: $KP-9301 hold waits on a release wake=upstream:chief:release"
sweep
hasnt "resume-unowned: an upstream word that contains chief: is not a chief action" "the chief does it" "$OUT"
has "resume-unowned: and its row still names the upstream event" "waits on upstream:chief:release" "$OUT"
ru_live "pool-disposition: $KP-9301 hold waits wake=chief:"
sweep
has "resume-unowned: an empty chief event still raises the duty" "DUTY resume-unowned $KP-9301 " "$OUT"
ru_live "pool-disposition: $KP-9301 hold waits wake=chief"
sweep
has "resume-unowned: a bare chief event still raises the duty" "DUTY resume-unowned $KP-9301 " "$OUT"
ru_live "pool-disposition: $KP-9301 hold waits wake=date:2027-02-01,proof:$KP-9301"
sweep
hasnt "resume-unowned: a proof event beside a date event owns the note" "DUTY resume-unowned" "$OUT"
has "resume-unowned: the row names only the event that owns" "waits on proof:${KP}-9301 ::" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold waits wake=operator wake=upstream:x"
sweep
has "resume-unowned: two wake tokens print one row naming both events" "waits on operator, upstream:x ::" "$OUT"
check "resume-unowned: two events print one row" "1" "$(printf '%s\n' "$OUT" | grep -c '^NOTE resume-waits ')"
ru_live "pool-disposition: ${KP}-9301 hold waits wake=proof:${kp}-9301"
sweep
has "resume-unowned: a proof event with a malformed key still raises the duty" "DUTY resume-unowned ${KP}-9301 " "$OUT"
has "resume-unowned: the malformed proof event is named" "wake=proof:${kp}-9301 is not pr:<n>" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold waits wake=upstream:"
sweep
has "resume-unowned: an empty upstream event still raises the duty" "DUTY resume-unowned ${KP}-9301 " "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold waits wake=operator:now"
sweep
has "resume-unowned: operator with a suffix still raises the duty" "DUTY resume-unowned ${KP}-9301 " "$OUT"
ru_live "pool-disposition: ${KP}-9301 wake=operator"
sweep
has "resume-unowned: an owning event on a line with no verb still raises the duty" "has no slice|close|question|hold|park verb" "$OUT"
hasnt "resume-unowned: and prints no waits row" "NOTE resume-waits" "$OUT"
ru_live "pool-disposition: ${KP}-9301 hold waits wake=operator"
printf '[{"number":103,"headRefName":"fix/'"$kp"'-9301-x","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$H2" > "$WORK/w/prs.json"
sweep
hasnt "resume-unowned: a note owned by an open PR prints no waits row" "NOTE resume-waits" "$OUT"
printf '[]\n' > "$WORK/w/prs.json"
ru_live "pool-disposition: ${KP}-9301 hold waits wake=operator"
RO_OUT="$(CHIEF_DUTY_SWEEP_NOW="$NOW" CHIEF_DUTY_SWEEP_PRS="$WORK/w/prs.json" TICK_STATE_DIR="$WORK/w/state" bash "$SWEEP" --resume-only --doc "$CHIEF" --workers-from "$WORK/w/fleet.json" --notes "$WORK/w/notes.txt" 2>&1)"; RO_RC=$?
check "resume-unowned: --resume-only with an operator wake exits 0" 0 "$RO_RC"
check "resume-unowned: --resume-only with an operator wake leaves chief.sh's filter no row" "0" "$(printf '%s\n' "$RO_OUT" | awk '/^DUTY resume-unowned /' | grep -c .)"
check "resume-unowned: --resume-only with an operator wake still prints the waits row" "1" "$(printf '%s\n' "$RO_OUT" | grep -c '^NOTE resume-waits ')"
ru_live "queue: ${KP}-9301 HELD wake=operator resume=$RN"
RO_OUT="$(CHIEF_DUTY_SWEEP_NOW="$NOW" CHIEF_DUTY_SWEEP_PRS="$WORK/w/prs.json" TICK_STATE_DIR="$WORK/w/state" bash "$SWEEP" --resume-only --doc "$CHIEF" --workers-from "$WORK/w/fleet.json" --notes "$WORK/w/notes.txt" 2>&1)"
check "resume-unowned: --resume-only with no pool-disposition line still raises the row chief.sh refuses on" "1" "$(printf '%s\n' "$RO_OUT" | awk '/^DUTY resume-unowned /' | grep -c .)"
printf '# chief\n\n## Results\npool-disposition: '"$KP"'-9301 hold waits on PR 555 wake=pr:555\n' > "$CHIEF"
sweep
has "resume-unowned: a pool-disposition line outside the Live state is not read" "DUTY resume-unowned ${KP}-9301 " "$OUT"
ru_world
notes_rows "NOTE	${KP}-9100	$RN	2027-01-15T06:00:00Z	status=To Do	orig=-"
printf '[]\n' > "$WORK/w/prs.json"
sweep
hasnt "resume-unowned: a ticket with a live worker is not owed" "resume-unowned" "$OUT"
ru_world
printf '# worker\n\n## Results\n- 10:00 LIVE — working\n' > "$B/worker-with-no-key.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"'"$KP"'-9301","lane":"t3"}]}\n' "$B/worker-with-no-key.md" > "$WORK/w/fleet.json"
sweep
has "resume-unowned: a worker whose doc names no key owns nothing, whatever its label" "DUTY resume-unowned ${KP}-9301 " "$OUT"
ru_world
notes_rows "NOTE	${KP}-9302	$RN	2027-01-15T06:00:00Z	status=To Do	orig=-"
printf '[{"number":102,"headRefName":"fix/'"$kp"'-9302-x","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$H2" > "$WORK/w/prs.json"
sweep
hasnt "resume-unowned: a ticket with an open PR is not owed" "resume-unowned" "$OUT"
ru_world
notes_rows "NOTE	${KP}-9303	$RN	2027-01-15T06:00:00Z	status=To Do	orig=-"
sweep
has "resume-unowned: an age under two days reads in hours" "DUTY resume-unowned ${KP}-9303 $RN 2h :: " "$OUT"
ru_world
printf 'NOTE\t'"$KP"'-9301\t%s\t2027-01-12T08:00:00Z\tstatus=To Do\torig=-\n# open-notes: incomplete locks-unknown n=1 unverified=0 merge_hidden=0 mirror_cursor_age_min=0\n' "$RN" > "$WORK/w/notes.txt"
sweep
has "resume-unowned: an incomplete notes read is unread" "DUTY? resume-notes unread" "$OUT"
hasnt "resume-unowned: and lists no ticket" "resume-unowned" "$OUT"
ru_world
touch_at "$(( $(date +%s) - 1860 ))" "$WORK/w/notes.txt"
sweep
has "resume-unowned: a notes copy older than 1800 s is unread" "DUTY? resume-notes unread" "$OUT"
ru_world
CHIEF="$B/no-such-chief.md"
sweep
has "resume-unowned: an unreadable chief doc is unread" "DUTY? chief-doc unread" "$OUT"
hasnt "resume-unowned: and lists no ticket" "resume-unowned" "$OUT"
ru_world
RO_OUT="$(CHIEF_DUTY_SWEEP_NOW="$NOW" CHIEF_DUTY_SWEEP_PRS="$WORK/w/prs.json" TICK_STATE_DIR="$WORK/w/state" bash "$SWEEP" --resume-only --doc "$CHIEF" --workers-from "$WORK/w/fleet.json" --notes "$WORK/w/notes.txt" 2>&1)"; RO_RC=$?
check "resume-unowned: --resume-only exits 0" 0 "$RO_RC"
check "resume-unowned: --resume-only prints the row and nothing else" "1/1" "$(printf '%s\n' "$RO_OUT" | grep -c '^DUTY resume-unowned '"$KP"'-9301 ')/$(printf '%s\n' "$RO_OUT" | grep -c .)"

world
id_old=$(OWE_NOW_EPOCH=$((NOW - 20000)) bash "$OWE" add --bucket "$B" --chief c --kind proof --text "quote the live wake" --key $KP-9100)
id_new=$(OWE_NOW_EPOCH=$((NOW - 600)) bash "$OWE" add --bucket "$B" --chief c --kind ticket --text "file the follow-up" --key $KP-9100)
check "owed-stale: setup made the old row" "o1" "$id_old"
check "owed-stale: setup made the fresh row" "o2" "$id_new"
sweep
has "owed-stale: an old row" "DUTY owed-stale o1 :: " "$OUT"
hasnt "owed-stale: a fresh row is not stale" "owed-stale o2" "$OUT"
has "11532-owed-stale-proof-hint: a stale proof row's hint names the PROOF close" "--proof-result PASS|FAIL --proof-artifact" "$OUT"
has "11532-owed-stale-proof-hint: and the rewake" "owe.sh rewake --bucket" "$OUT"
hasnt "11532-owed-stale-proof-hint: and no bare-key close" "o1 --key <the ticket, sha or decision" "$OUT"
id_tk=$(OWE_NOW_EPOCH=$((NOW - 20000)) bash "$OWE" add --bucket "$B" --chief c --kind ticket --text "file the old bug" --key ACME-9100)
OWE_NOW_EPOCH=$((NOW - 20000)) bash "$OWE" add --bucket "$B" --chief c --kind proof --text "a proof with a hostile key" --key 'ACME-9;touch-x' >/dev/null
sweep
has "11532-owed-stale-proof-hint: a key with a shell metacharacter is quoted in the printed command" "--key ACME-9\\;touch-x" "$OUT"
has "11532-owed-stale-proof-hint: a stale ticket row keeps the generic close hint" "$id_tk --key <the ticket, sha or decision" "$OUT"
has "11532-owed-stale-proof-hint: the rewake hint names the five wake kinds" "merged:<KEY>|merges:<n>|run:<workflow file>|load:<n>" "$OUT"
for pw_id in o1 o4; do
    OWE_NOW_EPOCH=$((NOW - 600)) bash "$OWE" rewake --bucket "$B" --id "$pw_id" --wake merged:${KP}-9990 --reason "waits on an unmerged ticket" --since-sha dddddddddddddddddddddddddddddddddddddddd --since-ts 2026-12-01T10:00:00Z >/dev/null; pw_rc=$?
    check "11532-proof-wake-duty-print-only: setup rewoke $pw_id on an unmerged ticket" "0" "$pw_rc"
done
sweep
hasnt "11532-proof-wake-duty-print-only: nothing fired yet, so no proof-wake line" "DUTY proof-wake" "$OUT"
id_pw=$(OWE_NOW_EPOCH=$((NOW - 600)) bash "$OWE" add --bucket "$B" --chief c --kind proof --text "run the woken check" --key $KP-9101)
OWE_NOW_EPOCH=$((NOW - 600)) bash "$OWE" add --bucket "$B" --chief c --kind proof --text "run it on a fresh test VM" --key $KP-9102 >/dev/null; vm_rc=$?
check "11532-proof-wake-duty-print-only: setup wrote the staged VM row" "0" "$vm_rc"
sweep
has "11532-proof-wake-duty-print-only: a woken row prints one DUTY proof-wake line naming the key and the id" "DUTY proof-wake $KP-9101 $id_pw :: " "$OUT"
hasnt "11532-proof-wake-duty-print-only: a staged row is left out" "$KP-9102" "$OUT"
has "11532-proof-wake-duty-print-only: the line says who runs the proof" "start a read-only proof worker in T3" "$OUT"

. "$HERE/testlib-kp-fixtures.sh"
FIX="$WORK/duty-fixtures"
kp_materialize "$HERE/fixtures/chief-duty-sweep" "$FIX" "$KP"
stall_pair() {
    SWEEP_AT=$((NOW - $1 * 60)) sweep
    SWEEP_AT="" sweep
}
world
stall_pair 61
has "stalled-pr: unchanged head and tail for 61 min is listed" "DUTY stalled-pr 101@$H7_1 :: " "$OUT"
has "stalled-pr: names the owner" "owner N1" "$OUT"
has "stalled-pr: names the last marker" "last LIVE" "$OUT"
has "stalled-pr: names the age" "61m" "$OUT"
has "stalled-pr: names the blocker" "waiting on worker idle" "$OUT"
world
stall_pair 59
hasnt "stalled-pr: 59 min is not listed" "stalled-pr" "$OUT"
world
SWEEP_AT=$((NOW - 3660)) sweep
set_tail "- 10:00 LIVE — working
- 11:00 LIVE — a new bullet"
SWEEP_AT="" sweep
hasnt "stalled-pr: a new owner bullet restarts the clock" "stalled-pr" "$OUT"
world
SWEEP_AT=$((NOW - 3660)) sweep
printf '[{"number":101,"headRefName":"feat/'"$kp"'-9100-thing","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$H2" > "$WORK/w/prs.json"
SWEEP_AT="" sweep
hasnt "stalled-pr: a new head restarts the clock" "stalled-pr" "$OUT"
world
SWEEP_AT=$((NOW - 3660)) sweep
STALL_SECS=7200 SWEEP_AT="" sweep
hasnt "stalled-pr: the threshold is configurable" "stalled-pr" "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"
verdict j101b 101 "$H1" GO
stall_pair 61
has "stalled-pr: a judged READY with no GO file waits on a GO" "waiting on a GO owed" "$OUT"
touch "$WORK/w/go/.locks/go/101.$H1"
stall_pair 61
has "stalled-pr: a GO file at the head names the merge" "waiting on the merge (GO given" "$OUT"
hasnt "stalled-pr: and no longer a GO owed" "a GO owed" "$OUT"
world; set_tail "- 10:05 BLOCKED — a permission prompt"
stall_pair 61
has "stalled-pr: an open BLOCKED names a ruling owed" "waiting on a ruling owed" "$OUT"
world; printf '{"schema":1,"workers":[]}\n' > "$WORK/w/fleet.json"
stall_pair 61
has "stalled-pr: no leg for the ticket reads as no owner" "owner none" "$OUT"
has "stalled-pr: no owner is the blocker" "waiting on no owner" "$OUT"
world
printf '[{"id":13,"name":"CI","event":"pull_request","status":"in_progress","conclusion":null,"created_at":"2026-11-25T10:00:00Z","head_sha":"%s","run_attempt":1}]\n' "$H1" > "$WORK/w/runs.json"
stall_pair 61
has "stalled-pr: a CI run in progress names CI" "waiting on CI running" "$OUT"
world
printf '[{"number":101,"headRefName":"feat/'"$kp"'-9100-thing","headRefOid":"%s","isDraft":true,"isCrossRepository":false,"baseRefName":"main"}]\n' "$H1" > "$WORK/w/prs.json"
stall_pair 61
hasnt "stalled-pr: a draft is not listed" "stalled-pr" "$OUT"
world; printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"t3"}]}\n' "$DOC1" > "$WORK/w/fleet.json"
stall_pair 61
has "workers shape: the manifest's own owner is read" "owner N1" "$OUT"
hasnt "workers shape: an owned PR is not a dead wake" "dead-wake" "$OUT"
world; printf '{"schema":1,"workers":[42]}\n' > "$WORK/w/fleet.json"
stall_pair 61
has "unread fleet: named" "DUTY? fleet unread" "$OUT"
hasnt "unread fleet: no PR is called ownerless" "dead-wake" "$OUT"
hasnt "unread fleet: no PR is called stalled" "stalled-pr" "$OUT"
world; printf '{"schema":1}\n' > "$WORK/w/fleet.json"
stall_pair 61
has "a manifest with neither workers nor legs is unread" "DUTY? fleet unread" "$OUT"
hasnt "a manifest with neither adds no ownerless PR" "dead-wake" "$OUT"

world; CHIEF="$FIX/chief-dead-wake.md"
sweep
has "dead-wake: a hold with wake=done:KEY where KEY has no owner is listed" "DUTY dead-wake #5929 :: " "$OUT"
has "dead-wake: names the key" "done:$KP-11114" "$OUT"
has "dead-wake: says to re-rule" "re-rule" "$OUT"
world; CHIEF="$FIX/chief-dead-wake.md"; rm -rf "$WORK/w/mirror"
sweep
has "dead-wake: a missing mirror is named" "DUTY? mirror unread" "$OUT"
hasnt "dead-wake: a missing mirror lists no hold as dead" "dead-wake #5929" "$OUT"
world; CHIEF="$FIX/chief-dead-wake.md"
printf -- '---\nkey: "'"$KP"'-11114"\nstatus: "Done"\nstatusCategory: "Done"\n---\n' > "$WORK/w/mirror/$KP-11114.md"
sweep
hasnt "dead-wake: a Done key's wake fires, so it is not dead" "dead-wake #5929" "$OUT"
chmod 000 "$WORK/w/mirror/$KP-11114.md"
sweep
chmod 644 "$WORK/w/mirror/$KP-11114.md"
if [ "$(id -u)" = 0 ]; then pass "dead-wake: an unreadable mirror record is not called dead (skipped as root)"; else hasnt "dead-wake: an unreadable mirror record is not called dead" "dead-wake #5929" "$OUT"; fi
world; printf '{"schema":1,"workers":[{"doc":{"path":"x"},"label":"N1","lane":"t3"}]}\n' > "$WORK/w/fleet.json"
stall_pair 61
has "a worker whose doc is not a string is an unread fleet" "DUTY? fleet unread" "$OUT"
hasnt "a worker whose doc is not a string adds no ownerless PR" "dead-wake" "$OUT"
world; CHIEF="$FIX/chief-live-wake.md"
sweep
hasnt "dead-wake: a key with a live worker is not dead" "dead-wake" "$OUT"
world; CHIEF="$FIX/chief-dispatchable-wake.md"
printf '# disposition '"$KP"'-9300 listed LOCAL tier 2\n' > "$WORK/w/dispositions.txt"
sweep
hasnt "dead-wake: a key with a dispatchable row is not dead" "dead-wake" "$OUT"
world; CHIEF="$FIX/chief-live-wake.md"; set_tail "- 10:50 WRAPPED — done"
sweep
has "dead-wake: a wrapped worker no longer owns the key" "DUTY dead-wake #5929 :: " "$OUT"
world
printf '[{"number":101,"headRefName":"feat/'"$kp"'-9100-thing","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"},{"number":102,"headRefName":"feat/'"$kp"'-9999-other","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$H1" "$H2" > "$WORK/w/prs.json"
sweep
has "dead-wake: an open PR with no owner is listed" "DUTY dead-wake #102 :: " "$OUT"
hasnt "dead-wake: an owned PR is not listed" "dead-wake #101" "$OUT"
CHIEF="$FIX/chief-held-pr.md"
sweep
hasnt "dead-wake: a PR named by a hold is held, not unowned" "dead-wake #102" "$OUT"

world; set_tail "- 10:05 READY 101 $H1 GREEN"; printf 'not json' > "$WORK/w/prs.json"
sweep
has "unread PR list: named" "DUTY? prs unread" "$OUT"
hasnt "unread PR list: no go-owed on a guess" "go-owed" "$OUT"

refusal() {
    jq -cn --arg ts "$1" --arg rule "$2" --arg instance "$3" --arg title "${4:-}" \
        '{v:1, ts:$ts, host:"h", source:"guard-t3-thread-tools", kind:"refusal", guard:"guard-t3-thread-tools", rule:$rule, instance:$instance, title:$title}' >> "$WORK/w/refusals.jsonl"
}
at() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
rworld() { world; printf '[]\n' > "$WORK/w/prs.json"; }
replay() {
    refusal "$(at $((NOW - 600)))" off-narrow antigravity "Orchestrator (Neon) sk-SETTINGSVALUE"
    refusal "$(at $((NOW - 300)))" off-narrow antigravity "Orchestrator (Carbon)"
}
WAKE_AG="DUTY guard-refusal guard=guard-t3-thread-tools rule=off-narrow instance=antigravity :: a new guard refusal class :: next: find the open ticket that owns this guard and rule, or file one"

rworld; replay
mkdir -p "$WORK/w/nohash"
# shellcheck disable=SC2016  # the stub body expands when the stub runs
printf '#!/usr/bin/env bash\n[ "$1" != hash-object ] || exit 1\nexec %q "$@"\n' "$(command -v git)" > "$WORK/w/nohash/git"
chmod +x "$WORK/w/nohash/git"
PATH="$WORK/w/nohash:$PATH" sweep
PATH="$WORK/w/nohash:$PATH" sweep
check "refusal: a failed digest never folds a class, it wakes again" "$WAKE_AG" "$OUT"

rworld; replay
sweep
check "refusal: the 11-25 Antigravity replay wakes once, naming only the three key fields" "$WAKE_AG" "$OUT"
hasnt "refusal: no thread title in the wake" "Orchestrator" "$OUT"
hasnt "refusal: no title text in the wake" "SETTINGSVALUE" "$OUT"
sweep
check "refusal: a second sweep says nothing" "" "$OUT"
refusal "$(at $((NOW + 3600)))" off-narrow antigravity "again"
SWEEP_AT=$((NOW + 3700)) sweep
check "refusal: a repeat inside 24 h folds" "" "$OUT"
SWEEP_AT=$((NOW + 90000)) sweep
check "refusal: a folded repeat does not wake later" "" "$OUT"
refusal "$(at $((NOW + 90100)))" off-narrow antigravity
SWEEP_AT=$((NOW + 90200)) sweep
check "refusal: a repeat past 24 h wakes again" "$WAKE_AG" "$OUT"
SWEEP_AT=$((NOW + 90300)) sweep
check "refusal: the re-wake replaces the old stamp, so the next sweep says nothing" "" "$OUT"

rworld; replay
OUT=$(REFUSALS_AT=default HIMMEL_LEDGERS_JSON="$WORK/w/no-ledgers.json" sweep_env 2>"$WORK/w/err")
check "refusal: an unreadable ledger registry is named unread" "DUTY? guard-refusals unread" "$OUT"

rworld; replay; sweep
refusal "$(at $((NOW + 10)))" bypass-instance antigravity
SWEEP_AT=$((NOW + 20)) sweep
has "refusal: another rule wakes again" "rule=bypass-instance instance=antigravity " "$OUT"
hasnt "refusal: and the woken class stays folded" "rule=off-narrow" "$OUT"
refusal "$(at $((NOW + 30)))" off-narrow gemini
SWEEP_AT=$((NOW + 40)) sweep
has "refusal: another instance wakes again" "rule=off-narrow instance=gemini " "$OUT"
check "refusal: and only that one" "1" "$(printf '%s\n' "$OUT" | grep -c .)"

rworld; refusal "$(at "$NOW")" chief-title ""
sweep
has "refusal: an empty instance is the class '-'" "rule=chief-title instance=- " "$OUT"

rworld; refusal "$(at "$NOW")" non-string-instance '{"apiKey": "hunter2 value"}'
printf 'not json\n{"kind":"refusal"}\n' >> "$WORK/w/refusals.jsonl"
sweep
has "refusal: a field that is not a plain token is named non-token" "instance=non-token " "$OUT"
hasnt "refusal: and its text stays out of the wake" "hunter2" "$OUT"
check "refusal: a bad line and a keyless row add nothing" "1" "$(printf '%s\n' "$OUT" | grep -c .)"
refusal "$(at $((NOW + 10)))" non-string-instance '{"another": "value here"}'
SWEEP_AT=$((NOW + 20)) sweep
has "refusal: another instance printed as non-token still wakes" "instance=non-token " "$OUT"
check "refusal: the stamp file keeps a digest and an epoch per class, no row text" "2" \
    "$(grep -cE "^[0-9a-f]{40}$(printf '\t')[0-9]+\$" "$WORK/w/state/chief-duty-sweep-refusals.tsv")"

rworld
sweep
check "refusal: a missing row file is silent" "" "$OUT"
: > "$WORK/w/refusals.jsonl"
sweep
check "refusal: an empty row file is silent" "" "$OUT"
mkdir "$WORK/w/refusals.dir"
OUT=$(REFUSALS_AT="$WORK/w/refusals.dir" sweep_env 2>"$WORK/w/err")
check "refusal: a path that is no readable file is named unread" "DUTY? guard-refusals unread" "$OUT"

rworld; mkdir -p "$WORK/w/home/.himmel/state"; replay
mv "$WORK/w/refusals.jsonl" "$WORK/w/home/.himmel/state/guard-refusals.jsonl"
OUT=$(REFUSALS_AT=default HOME="$WORK/w/home" sweep_env 2>"$WORK/w/err")
check "refusal: with no override the path comes from the ledger registry" "$WAKE_AG" "$OUT"

world; set_tail "- 10:05 READY #101 $H1 GREEN"
sweep
has "ds-r1: a #-prefixed READY is go-owed" "DUTY go-owed 101@$H7_1" "$OUT"
world; set_tail "- 10:05 READY br-x abc1234"
sweep
hasnt "ds-r2: a br- READY has no PR row" "go-owed" "$OUT"
world; set_tail "- 10:05 READY 101 ${H1:0:12}"
sweep
hasnt "ds-r3: a short sha at a full head is a mismatch" "go-owed" "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN
- 10:10 LIVE — no longer holding at READY 101 $H1"
sweep
hasnt "ds-r4: a negated hold line clears the READY" "go-owed" "$OUT"
world; set_tail "- **READY 101 $H1 GREEN**"
sweep
has "ds-r5: a bold READY is read" "DUTY go-owed 101@$H7_1" "$OUT"
world; printf '[{"number":7,"headRefName":"feat/'"$kp"'-9100-thing","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$H1" > "$WORK/w/prs.json"
set_tail "- 10:05 READY 7 $H1"
sweep
hasnt "ds-r5: a one-digit READY id is dropped" "go-owed" "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"; mkdir -p "$WORK/w/hd/.locks/go"
touch_at "$((NOW - 660))" "$WORK/w/hd/.locks/go/101.$H1"
OUT=$(USER_SLUG=u HANDOVER_DIR="$WORK/w/hd" CHIEF_DUTY_SWEEP_NOW="$NOW" CHIEF_DUTY_SWEEP_PRS="$WORK/w/prs.json" CHIEF_DUTY_SWEEP_RUNS="$WORK/w/runs.json" \
    CHIEF_DUTY_SWEEP_MIRROR="$WORK/w/mirror" CHIEF_DUTY_SWEEP_DISPOSITIONS="$WORK/w/dispositions.txt" CHIEF_DUTY_SWEEP_GH="$STUB/seam-gh" \
    CHIEF_DUTY_SWEEP_DELTA="$STUB/delta" TICK_STATE_DIR="$WORK/w/state" CANCEL_RUNS_PACE_STATE="$WORK/w/pace" HIMMEL_GUARD_REFUSALS_LOG="$WORK/w/refusals.jsonl" \
    bash "$SWEEP" --doc "$CHIEF" --workers-from "$WORK/w/fleet.json" --bucket "$B" 2>"$WORK/w/err")
has "ds-r6: the GO root resolves through the library" "DUTY merge-owed 101@$H7_1" "$OUT"

world; set_tail "- 10:05 READY 101 $H1 GREEN"
verdict j101a 101 "$H2" GO
verdict dsk6139a 101 "$H1" GO
printf 'finding\n' > "$STUB/delta.out"
sweep
has "dsk: a dsk verdict at the READY head leaves the duty judge-owed" "DUTY judge-owed 101@$H7_1 :: " "$OUT"
has "dsk: the older verdict still reaches the classifier" "--verdict-file $B/verdicts/j101a/judge.md $H2 $H1" "$(cat "$STUB/delta-calls")"
hasnt "dsk: the classifier never reads the dsk record" "dsk6139a" "$(cat "$STUB/delta-calls")"

cat > "$STUB/proj-gh" <<'EOF'
#!/usr/bin/env bash
printf '%s %s %s\n' "$1" "$2" "${GH_HOST:-}" >> "$STUB/gh-hosts"
if [ "$1 $2" = "pr list" ]; then
    printf '%s\n' "$PWD" >> "$STUB/pr-cwds"
    printf '%s\n' "${GH_REPO:-}" >> "$STUB/pr-repos"
    cat "$PWD/prs.json" 2>/dev/null || cat "$STUB/default-prs.json" 2>/dev/null || echo '[]'
else
    printf '%s\n' "$*" >> "$STUB/gh-calls"
fi
EOF
chmod +x "$STUB/proj-gh"
pr_json() { printf '[{"number":101,"headRefName":"feat/x","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$1"; }
pworld() {
    world
    : > "$STUB/pr-cwds"; : > "$STUB/pr-repos"; : > "$STUB/gh-hosts"; rm -f "$STUB/default-prs.json"
    for r in repoA:repo-a repoB:repo-b; do
        mkdir -p "$WORK/w/${r%%:*}"; git -C "$WORK/w/${r%%:*}" init -q
        git -C "$WORK/w/${r%%:*}" remote add origin "https://github.com/acme/${r##*:}.git"
    done
    pr_json "$H2" > "$WORK/w/repoA/prs.json"
    pr_json "$H1" > "$WORK/w/repoB/prs.json"
    set_tail "- 10:05 READY 101 $H1 GREEN"
}
# shellcheck disable=SC2016
for_project() { printf '# chief\n\nThe project this console is FOR is **`%s`**.\n' "$1" > "$CHIEF"; }
set_origin() { git -C "$WORK/w/repoB" remote set-url origin "$1" || fail "origin setup failed for $1"; }
psweep() {
    OUT=$(USER_SLUG=u GH_REPO=ambient/other GH_HOST=ambient.example.com HIMMEL_GUARD_REFUSALS_LOG="$WORK/w/refusals.jsonl" CHIEF_DUTY_SWEEP_NOW="$NOW" CHIEF_DUTY_SWEEP_RUNS="${RUNS_SEAM-$WORK/w/runs.json}" \
        CHIEF_DUTY_SWEEP_GO_ROOT="$WORK/w/go" CHIEF_DUTY_SWEEP_MIRROR="$WORK/w/mirror" \
        CHIEF_DUTY_SWEEP_DISPOSITIONS="$WORK/w/dispositions.txt" CHIEF_DUTY_SWEEP_GH="$STUB/proj-gh" \
        CHIEF_DUTY_SWEEP_DELTA="$STUB/delta" TICK_STATE_DIR="$WORK/w/state" CANCEL_RUNS_PACE_STATE="${PACE_SEAM-$WORK/w/pace}" \
        bash "$SWEEP" --doc "$CHIEF" --workers-from "$WORK/w/fleet.json" --bucket "$B" 2>"$WORK/w/err")
}

pworld; for_project "$WORK/w/repoB"
psweep
has "project: the named repository's READY worker is go-owed" "DUTY go-owed 101@$H7_1 :: " "$OUT"
check "project: the PR list is read from the named repository" "$WORK/w/repoB" "$(cat "$STUB/pr-cwds")"
check "project: and pinned to its origin whatever GH_REPO the session carries" "acme/repo-b" "$(cat "$STUB/pr-repos")"
check "project: and to github.com whatever GH_HOST the session carries" "pr list github.com" "$(cat "$STUB/gh-hosts")"
for_project "$WORK/w/repoA"
psweep
hasnt "project: another repository's cache is never read for this one" "go-owed" "$OUT"
check "project: and its own list is read live" "$WORK/w/repoB
$WORK/w/repoA" "$(cat "$STUB/pr-cwds")"
for_project "$WORK/w/repoB"
psweep
has "project: the first repository's cache still answers for it" "DUTY go-owed 101@$H7_1 :: " "$OUT"
check "project: without another live read" "2" "$(grep -c . "$STUB/pr-cwds")"

pworld; for_project "$WORK/w/repoB"; masked_runs success cancelled 1
psweep
check "project: a masked-CI rerun names the named repository" "run rerun 12 --failed -R acme/repo-b" "$(sed -n 1p "$STUB/gh-calls")"
check "project: and runs against github.com whatever GH_HOST the session carries" "run rerun github.com" "$(sed -n 2p "$STUB/gh-hosts")"

pworld; for_project "$WORK/w/repoB"; set_origin acme/repo-b.git
psweep
has "project: a relative origin leaves the PR list unread" "DUTY? prs unread" "$OUT"
check "project: and makes no PR list call for it" "" "$(cat "$STUB/pr-cwds")"

pworld; for_project "$WORK/w/repoB"; set_origin ssh://git@github.com/acme/repo-b.git
psweep
has "project: an ssh:// origin still lists the READY worker" "DUTY go-owed 101@$H7_1 :: " "$OUT"
check "project: and pins its owner/repo" "acme/repo-b" "$(cat "$STUB/pr-repos")"

pworld; for_project "$WORK/w/repoB"; set_origin ssh://git@github.com/acme/repo-b.git; masked_runs success cancelled 1
psweep
check "project: a masked-CI rerun for an ssh:// origin names its owner/repo" "run rerun 12 --failed -R acme/repo-b" "$(sed -n 1p "$STUB/gh-calls")"

pworld; for_project "$WORK/w/repoB"; set_origin file:///srv/git/repo-b.git
psweep
has "project: an origin that names no owner/repo leaves the PR list unread" "DUTY? prs unread" "$OUT"
hasnt "project: and lists no READY worker" "go-owed" "$OUT"
check "project: and makes no PR list call" "" "$(cat "$STUB/pr-cwds")"

for ghe in https://ghe.example.com/acme/repo-b.git ssh://git@ghe.example.com/acme/repo-b.git git@ghe.example.com:acme/repo-b.git; do
    pworld; for_project "$WORK/w/repoB"; set_origin "$ghe"
    psweep
    has "project: a host other than github.com ($ghe) leaves the PR list unread" "DUTY? prs unread" "$OUT"
    check "project: and makes no PR list call for $ghe" "" "$(cat "$STUB/pr-cwds")"
done

pworld; for_project "$WORK/w/repoB"
psweep
set_origin https://github.com/acme/repo-c.git
psweep
check "project: a changed origin reads its own PR list, never the old origin's cache" "2" "$(grep -c . "$STUB/pr-cwds")"

pworld; for_project "$WORK/w/repoB"; masked_runs success cancelled 1
printf '%s\n' "$((NOW - 60))" > "$WORK/w/repoB/.git/cancel-runs-pace"
PACE_SEAM='' psweep
has "project: the rerun pace is read from the named repository's checkout" "held: drain" "$OUT"

pworld; for_project "$WORK/w/repoB"; masked_runs success cancelled 1
cp "$WORK/w/runs.json" "$WORK/w/state/tick-ciguard-runs.json"
RUNS_SEAM='' psweep
has "project: the kit's own CI-run cache is never read for another repository" "DUTY? ciguard unread" "$OUT"
hasnt "project: and reports no masked CI from it" "ci-masked" "$OUT"
check "project: and makes no rerun call" "" "$(cat "$STUB/gh-calls")"

pworld; printf '# chief\n' > "$CHIEF"; masked_runs success cancelled 1; pr_json "$H1" > "$STUB/default-prs.json"
cp "$WORK/w/runs.json" "$WORK/w/state/tick-ciguard-runs.json"
RUNS_SEAM='' psweep
check "project: with no project line the kit's own CI-run cache is read" "run rerun 12 --failed -R $want_slug" "$(sed -n 1p "$STUB/gh-calls")"

pworld; printf '# chief\n' > "$CHIEF"; masked_runs success cancelled 1; pr_json "$H1" > "$STUB/default-prs.json"
psweep
has "project: a chief document with no project line leaves this checkout in charge" "DUTY go-owed 101@$H7_1 :: " "$OUT"
check "project: and its list is read from this checkout" "$(cd "$HERE/../../.." && pwd)" "$(cat "$STUB/pr-cwds")"
check "project: and its rerun names this checkout's remote" "run rerun 12 --failed -R $want_slug" "$(sed -n 1p "$STUB/gh-calls")"

sx_chief() { printf '# chief\n\n## Results (newest at the bottom)\n%s\n' "$1" > "$CHIEF"; }
SX_LIVE='- 10:10 SILENT-ACT N1 live-silent (pid 4, never ended) owed=o3 last="the hook table is stale; run bash fix.sh" silent=95m signal=capped-waker'
world; sx_chief "$SX_LIVE"
sweep
has "silent-owed: a live-silent worker with no act recorded is listed" "DUTY silent-owed N1 :: " "$OUT"
has "silent-owed: the row quotes its last words" "the hook table is stale; run bash fix.sh" "$OUT"
has "silent-owed: the row names the bullet that records the act" "SILENT-ACTED N1 unblocked|relaunched|closed" "$OUT"
has "silent-owed: and carries a next command" " :: next: " "$OUT"
has "silent-owed: the next command says to check the blocked step against the worker's brief" "check its blocked step against its brief, do it from this session" "$OUT"
check "silent-owed: the row is one line" "1" "$(printf '%s\n' "$OUT" | grep -c '^DUTY silent-owed')"
sx_chief "$SX_LIVE
- 10:30 SILENT-ACTED N1 unblocked: ran fix.sh from the chief session"
sweep
hasnt "silent-owed: a SILENT-ACTED bullet after it clears the row" "silent-owed" "$OUT"
sx_chief "$SX_LIVE
- 10:30 SILENT-ACTED N1 relaunched: from the RESUME doc"
sweep
hasnt "silent-owed: relaunched clears the row" "silent-owed" "$OUT"
sx_chief "$SX_LIVE
- 10:30 SILENT-ACTED N1 closed: it recovered on its own"
sweep
hasnt "silent-owed: closed clears the row" "silent-owed" "$OUT"
sx_chief "$SX_LIVE
- 10:30 SILENT-ACTED N1 thought-about-it"
sweep
has "silent-owed: an act word that is not unblocked, relaunched or closed leaves it listed" "DUTY silent-owed N1 :: " "$OUT"
sx_chief "$SX_LIVE
- 10:30 SILENT-ACTED N2 unblocked: another worker"
sweep
has "silent-owed: another worker's act leaves it listed" "DUTY silent-owed N1 :: " "$OUT"
sx_chief "- 10:30 SILENT-ACTED N1 unblocked: an act before the sighting
$SX_LIVE"
sweep
has "silent-owed: an act recorded BEFORE the live-silent sighting does not clear it" "DUTY silent-owed N1 :: " "$OUT"
sx_chief "$SX_LIVE
- 10:30 SILENT-ACTED N1 unblocked: first time
- 11:40 SILENT-ACT N1 live-silent (pid 4, never ended) owed=o4 last=\"stuck again\" silent=95m signal=capped-waker"
sweep
has "silent-owed: a second live-silent sighting after the act lists it again" "stuck again" "$OUT"
sx_chief "- 10:10 SILENT-ACT N1 nudged owed=o3 silent=50m signal=capped-waker
- 10:11 SILENT-ACT N1 relaunched silent=95m signal=capped-waker
- 10:12 SILENT-ACT N1 relaunch=failed owed=o5 silent=95m signal=capped-waker"
sweep
hasnt "silent-owed: a nudge, a relaunch or a failed relaunch is not a live-silent duty" "silent-owed" "$OUT"
sx_chief "- 10:10 SILENT-ACT N1 nudge=failed (bus send: the worker was live-silent last hour) owed=o3 silent=50m signal=capped-waker"
sweep
hasnt "silent-owed: a failure detail that says live-silent in prose is not a live-silent duty" "silent-owed" "$OUT"
sx_chief "$SX_LIVE
- 10:30 SILENT-ACTED N1 unblocked|relaunched|closed: <what you did>"
sweep
has "silent-owed: the displayed template pasted verbatim does not clear the row" "DUTY silent-owed N1 :: " "$OUT"
sx_chief "$SX_LIVE"
SX_OUT="$(bash "$SWEEP" --silent-only --doc "$CHIEF" 2>&1)"; SX_RC=$?
check "silent-owed: --silent-only exits 0 with only a chief doc" 0 "$SX_RC"
check "silent-owed: --silent-only prints the row and nothing else" "1/1" "$(printf '%s\n' "$SX_OUT" | grep -c '^DUTY silent-owed N1 :: ')/$(printf '%s\n' "$SX_OUT" | grep -c .)"
check "silent-owed: --silent-only makes no gh call" "" "$(cat "$STUB/path-gh-calls")"
mkdir -p "$WORK/silent-home"
HOME="$WORK/silent-home" TICK_STATE_DIR="" bash "$SWEEP" --silent-only --doc "$CHIEF" >/dev/null 2>&1
check "silent-owed: --silent-only creates no state directory under HOME" "no" "$([ -e "$WORK/silent-home/.himmel" ] && echo yes || echo no)"
sx_chief "$SX_LIVE
- 10:30 SILENT-ACTED N1 closed: done"
SX_OUT="$(bash "$SWEEP" --silent-only --doc "$CHIEF" 2>&1)"; SX_RC=$?
check "silent-owed: --silent-only prints nothing once the act is recorded" "0/" "$SX_RC/$SX_OUT"
SX_OUT="$(bash "$SWEEP" --silent-only --doc "$WORK/w/no-such-chief.md" 2>&1)"; SX_RC=$?
check "silent-owed: --silent-only on an unreadable doc says unread and exits 0" "0/DUTY? chief-doc unread" "$SX_RC/$SX_OUT"

SW_SCOPE="$(USER_SLUG=u bash -c '. "$1/scripts/lib/go-gate.sh" && go_verdict_scope "$1" ""' _ "$(cd "$HERE/../../.." && pwd)")"
sweep_pending() {
    local d="$WORK/w/go/$SW_SCOPE/judge-pending"
    mkdir -p "$d"
    printf 'qid: %s\npr: %s\nhead: %s\ndispatched-at: %s\ndispatched-epoch: %s\nspec: %s\n' \
        "$1" "$2" "$3" "$(at "$4")" "$4" "$WORK/w/spec-$1.json" > "$d/$2.$3.$1"
}
sweep_vat() {
    mkdir -p "$WORK/w/go/$SW_SCOPE/verdicts/$1"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    printf '# VERDICT %s - judge\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\n\nreason\n' "$1" "$5" "$4" "$3" "$2" > "$WORK/w/go/$SW_SCOPE/verdicts/$1/judge.md"
}
world; set_tail "- 10:05 READY 101 $H1 GREEN"; sweep_pending jp1 101 "$H1" "$((NOW - 3601))"
sweep
has "S1: an open marker 3601 s old is judge-stale" "DUTY judge-stale 101@$H7_1 :: judge jp1 was dispatched 60m ago and has no verdict at $H7_1; auto-go refuses this head until it has one :: next: " "$OUT"
SWL="$(grep 'DUTY judge-stale 101@' <<< "$OUT")"
has "S1: the printed send-out command runs as it stands, up to its spec" "cannot read $WORK/w/spec-jp1.json" "$(bash -c "python3 ${SWL##*: python3 }" 2>&1)"
SWV="${SWL#*(bash }"
has "S1: the printed verdict command prints its arguments" "usage: verdict-go.sh" "$(bash -c "bash ${SWV%% prints the arguments*}" 2>&1)"
hasnt "S1: no go-owed beside judge-stale" "go-owed" "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"; sweep_pending jp1 101 "$H1" "$((NOW - 3600))"
sweep
has "S1: exactly 3600 s old is judge-stale" "DUTY judge-stale 101@$H7_1 :: " "$OUT"
hasnt "S1: and not judge-running" "judge-running" "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"; sweep_pending jp1 101 "$H1" "$((NOW - 3599))"
sweep
has "S2: 3599 s old is judge-running" "DUTY judge-running 101@$H7_1 :: judge jp1 was dispatched 59m ago :: next: wait for its verdict at this head" "$OUT"
hasnt "S2: no go-owed beside judge-running" "go-owed" "$OUT"
hasnt "S2: no judge-stale beside judge-running" "judge-stale" "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"; sweep_pending ja 101 "$H1" "$((NOW - 60))"; sweep_pending jz 101 "$H1" "$((NOW - 3601))"
sweep
has "S2: with two open markers the oldest one speaks" "DUTY judge-stale 101@$H7_1 :: judge jz was dispatched 60m ago" "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"; sweep_pending jp1 101 "$H1" "$((NOW - 120))"
sweep_vat jp1 101 "$H1" GO "$(at "$((NOW - 60))")"
sweep
hasnt "S3: an answered marker prints no judge-running" "judge-running" "$OUT"
hasnt "S3: nor judge-stale" "judge-stale" "$OUT"
has "S3: and go-owed returns" "DUTY go-owed 101@$H7_1 :: " "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"; sweep_pending jp1 101 "$H2" "$((NOW - 3601))"; sweep_pending jp1 202 "$H1" "$((NOW - 3601))"
sweep
hasnt "S4: a marker at an old head or of a PR not open prints no judge-stale" "judge-stale" "$OUT"
hasnt "S4: nor judge-running" "judge-running" "$OUT"
has "S4: the READY head's go-owed stands" "DUTY go-owed 101@$H7_1 :: " "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"; sweep_pending jp1 101 "$H1" "$((NOW - 60))"
grep -v '^spec: ' "$WORK/w/go/$SW_SCOPE/judge-pending/101.$H1.jp1" > "$WORK/w/cut"; mv "$WORK/w/cut" "$WORK/w/go/$SW_SCOPE/judge-pending/101.$H1.jp1"
sweep
check "S5: a malformed marker prints judge-pending unread once" "1" "$(printf '%s\n' "$OUT" | grep -c '^DUTY? judge-pending unread$')"
has "S5: and still prints the PR's go-owed" "DUTY go-owed 101@$H7_1 :: " "$OUT"
world; set_tail "- 10:05 READY 101 $H1 GREEN"; verdict j101a 101 "$H2" GO; printf 'finding\n' > "$STUB/delta.out"
sweep_pending jp1 101 "$H1" "$((NOW - 60))"
sweep
has "S6: a judge-owed shape with an open marker prints judge-running" "DUTY judge-running 101@$H7_1 :: judge jp1 was dispatched 1m ago" "$OUT"
hasnt "S6: and no judge-owed" "judge-owed" "$OUT"
sweep_pending jp1 101 "$H1" "$((NOW - 3601))"
sweep
has "S6: at 3601 s it prints judge-stale" "DUTY judge-stale 101@$H7_1 :: " "$OUT"
hasnt "S6: still no judge-owed" "judge-owed" "$OUT"
rm -rf "$WORK/w/go/$SW_SCOPE/judge-pending"; mkdir -p "$WORK/w/state/chief-duty-judge"; : > "$WORK/w/state/chief-duty-judge/101-$H7_1.json.dispatched"
sweep
hasnt "S6: a receipt with no marker no longer prints judge-running" "judge-running" "$OUT"
has "S6: it prints judge-owed" "DUTY judge-owed 101@$H7_1 :: " "$OUT"
hasnt "S6: judge-owed's next no longer touches a receipt" ".dispatched" "$OUT"

D1="$WORK/d1"; rm -rf "$D1"; mkdir -p "$D1/home/.config/himmel" "$D1/repo"
printf '%064d\n' 1 > "$D1/home/.config/himmel/go-hmac.key"
git -c init.defaultBranch=main init -q "$D1/repo"
git -C "$D1/repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m base
git -C "$D1/repo" worktree add -q -b feat/aaa "$D1/wt-a"
git -C "$D1/repo" worktree add -q -b feat/bbb "$D1/wt-b"
d1_ledger="$D1/repo/.git/cr-critic-scores.jsonl"
d1_stamp() { HOME="$D1/home" bash "$HERE/../../handover/set-impl-family.sh" --model claude-opus-5-5 --source "t3:$1" --actor sweep --worktree "$2" >/dev/null 2>&1; }
d1_stamp tb "$D1/wt-b"
world
printf '{"threads":[{"threadId":"ta","state":"waiting","worktreePath":"%s"},{"threadId":"tb","state":"running","worktreePath":"%s"},{"threadId":"ts","state":"settled"}],"owned":[]}\n' "$D1/wt-a" "$D1/wt-b" > "$STUB/t3-list.out"
d1_before="$(cksum < "$d1_ledger")"
OUT=$(HOME="$D1/home" sweep_env 2>/dev/null); RC=$?
check "D1: exit 0" 0 "$RC"
has "D1: an unstamped unsettled thread prints one DUTY unstamped line" "DUTY unstamped ta :: feat/aaa has no lineage :: next: bash scripts/t3/impl-family-sweep.sh" "$OUT"
check "D1: exactly one unstamped line" 1 "$(printf '%s\n' "$OUT" | grep -c '^DUTY unstamped ')"
hasnt "D1: a stamped thread prints none" "unstamped tb" "$OUT"
hasnt "D1: a settled thread prints none" "unstamped ts" "$OUT"
check "D1: the sweep wrote no ledger row" "$d1_before" "$(cksum < "$d1_ledger")"
check "D1: the thread list is read without --no-procs" 0 "$(grep -c -e '--no-procs' "$STUB/t3-list-calls")"
d1_stamp ta "$D1/wt-a"
OUT=$(HOME="$D1/home" sweep_env 2>/dev/null); RC=$?
check "D1: a fully stamped fleet exits 0" 0 "$RC"
hasnt "D1: a fully stamped fleet prints no unstamped line" "DUTY unstamped" "$OUT"
git -C "$D1/repo" worktree add -q --detach "$D1/wt-c"
check "D1: the detached worktree was created" 0 "$?"
printf '{"threads":[{"threadId":"tc","state":"waiting","worktreePath":"%s"},{"threadId":"td","state":"waiting","worktreePath":"%s"},{"threadId":"te","state":"waiting","worktreePath":"%s"}],"owned":[]}\n' "$D1/wt-c" "$D1/repo" "$D1/gone" > "$STUB/t3-list.out"
OUT=$(HOME="$D1/home" sweep_env 2>/dev/null); RC=$?
check "D1: the excluded worktrees exit 0" 0 "$RC"
hasnt "D1: a detached, default-branch or missing worktree cannot be stamped and prints no unstamped line" "DUTY unstamped" "$OUT"
: > "$STUB/t3-list.sleep"
OUT=$(CHIEF_DUTY_SWEEP_T3_TIMEOUT=1 HOME="$D1/home" sweep_env 2>/dev/null); RC=$?
rm -f "$STUB/t3-list.sleep"
check "D1: a thread list that times out exits 0" 0 "$RC"
has "D1: a thread list that times out prints one visible unstamped line" "DUTY unstamped ? :: the thread list timed out or was killed, so no thread was checked :: next: bash scripts/t3/impl-family-sweep.sh" "$OUT"
world
rm -f "$d1_ledger"; mkdir "$d1_ledger"
printf '{"threads":[{"threadId":"ta","state":"waiting","worktreePath":"%s"}],"owned":[]}\n' "$D1/wt-a" > "$STUB/t3-list.out"
OUT=$(HOME="$D1/home" sweep_env 2>/dev/null); RC=$?
rmdir "$d1_ledger"
check "D1: an unreadable ledger marks cr-ledger unread" "0/DUTY? cr-ledger unread" "$RC/$OUT"

SC_HANDOFF="$WORK/sc-handoff.md"; printf 'handoff\n' > "$SC_HANDOFF"; touch_at "$((NOW - 600))" "$SC_HANDOFF"
SC_RETIRE="- 10:30 SUBCHIEF-RETIRING handoff=$SC_HANDOFF"
sc_chief() { printf '# chief\n\n## Results (newest at the bottom)\n%s\n' "$1" > "$CHIEF"; }
sc_thread() { printf '{"threads":[{"threadId":"%s","title":"%s","state":"%s","createdAt":"%s"}],"owned":[]}\n' "$1" "$2" "$3" "$4" > "$STUB/t3-list.out"; }
world; sc_chief "$SC_RETIRE"
sweep
has "successor-owed: a retire line with no running successor raises the duty" "DUTY subchief-successor-owed " "$OUT"
has "successor-owed: the row names the handoff and a next command" "handoff=$SC_HANDOFF" "$OUT"
check "successor-owed: the row is one line" 1 "$(printf '%s\n' "$OUT" | grep -c '^DUTY subchief-successor-owed ')"
world; sc_chief "$SC_RETIRE"; sc_thread s1 "chief-neon-subchief-v113-opus" running "2027-01-15T07:55:00.000Z"
sweep
hasnt "successor-owed: a running successor created after the handoff clears it" "subchief-successor-owed" "$OUT"
world; sc_chief "$SC_RETIRE"; sc_thread s1 "chief-neon-subchief-v113-opus" waiting "2027-01-15T07:55:00.000Z"
sweep
hasnt "successor-owed: an idle successor (waiting on a reply) clears it" "subchief-successor-owed" "$OUT"
world; sc_chief "$SC_RETIRE"; sc_thread s1 "chief-neon-subchief-v113-opus" settled "2027-01-15T07:55:00.000Z"
sweep
has "successor-owed: a settled thread is no successor" "DUTY subchief-successor-owed " "$OUT"
world; sc_chief "$SC_RETIRE"; sc_thread s0 "chief-neon-subchief-v113-opus" running "2027-01-15T07:00:00.000Z"
sweep
has "successor-owed: the retiring thread itself, created before the handoff, is no successor" "DUTY subchief-successor-owed " "$OUT"
world; sc_chief "$SC_RETIRE"; sc_thread w1 "fix-something-worker" running "2027-01-15T07:55:00.000Z"
sweep
has "successor-owed: a running thread without a sub-chief title is no successor" "DUTY subchief-successor-owed " "$OUT"
world; sc_chief "$SC_RETIRE
- 10:50 SUBCHIEF-STARTED s1"
sweep
hasnt "successor-owed: a later SUBCHIEF-STARTED bullet closes it" "subchief-successor-owed" "$OUT"
world; sc_chief "- 10:30 SUBCHIEF-RETIRING handoff=$WORK/no-such-handoff.md"; sc_thread s0 "chief-neon-subchief-v113-opus" running "2027-01-15T07:55:00.000Z"
sweep
has "successor-owed: a missing handoff file keeps the duty raised, a running thread cannot clear it" "DUTY subchief-successor-owed " "$OUT"
world; sc_chief "- 10:30 SUBCHIEF-RETIRING handoff=$WORK/no-such-handoff.md
- 10:50 SUBCHIEF-STARTED s1"
sweep
hasnt "successor-owed: with a missing handoff file the STARTED bullet still clears it" "subchief-successor-owed" "$OUT"
world; sc_chief "- 10:00 LIVE — working"
sweep
hasnt "successor-owed: no retire line raises nothing" "subchief-successor-owed" "$OUT"
world; sc_chief "$SC_RETIRE"; : > "$STUB/t3-list.rc"; printf '2\n' > "$STUB/t3-list.rc"
sweep
hasnt "successor-owed: an unreadable thread list never raises the duty" "DUTY subchief-successor-owed" "$OUT"
has "successor-owed: and says so" "DUTY? subchief-threads unread" "$OUT"

SH_A="$WORK/sh-a-handoff.md"; SH_B="$WORK/sh-b-handoff.md"; printf 'h\n' > "$SH_A"; printf 'h\n' > "$SH_B"
touch_at "$((NOW - 600))" "$SH_A"; touch_at "$((NOW - 600))" "$SH_B"
sh_ret() { printf -- '- 10:30 SUBCHIEF-RETIRING shard=%s handoff=%s\n' "$1" "$2"; }
sh_threads() { printf '{"threads":[%s],"owned":[]}\n' "$1" > "$STUB/t3-list.out"; }
sh_thr() { printf '{"threadId":"%s","title":"%s","state":"running","createdAt":"2027-01-15T07:55:00.000Z"}' "$1" "$2"; }
sh_rows() { printf '%s\n' "$OUT" | grep -c "^DUTY shard-succession-owed $1 "; }
world; sc_chief "$(sh_ret a "$SH_A"; sh_ret b "$SH_B")"
sweep
check "shard: two retiring shards raise one succession row each" "1 1" "$(sh_rows a) $(sh_rows b)"
has "shard: the row names the handoff" "handoff=$SH_A" "$OUT"
world; sc_chief "$(sh_ret a "$SH_A"; sh_ret b "$SH_B")
- 10:50 SUBCHIEF-STARTED s1 shard=a
- 10:51 SHARD-APPROVAL shard=a pr=11"
sh_threads "$(sh_thr s1 chief-a-subchief)"
sweep
check "shard: restarting shard a clears only a's succession duty" "0 1" "$(sh_rows a) $(sh_rows b)"
has "shard: a's pending approval survives its restart" "DUTY shard-approvals-owed a " "$OUT"
has "shard: the approval row counts it" "1 untransferred" "$OUT"
world; sc_chief "$(sh_ret a "$SH_A"; sh_ret b "$SH_B")"
sh_threads "$(sh_thr s1 chief-a-subchief),$(sh_thr s2 chief-b-subchief)"
sweep
hasnt "shard: healthy shards (a running successor each) raise nothing" "shard-succession-owed" "$OUT"
world; sc_chief "$(sh_ret a "$SH_A"; sh_ret b "$SH_B")"
sh_threads "$(sh_thr s2 chief-b-subchief)"
sweep
check "shard: a successor titled for shard b does not clear shard a" "1 0" "$(sh_rows a) $(sh_rows b)"
world; sc_chief "$(sh_ret sc1 "$SH_A")"; sh_threads "$(sh_thr s9 chief-sc10-subchief)"; sweep
check "shard: shard sc1 is not cleared by a thread titled for sc10" "1" "$(sh_rows sc1)"
world; sc_chief "$(sh_ret sc1 "$SH_A"; sh_ret sc1-east "$SH_B")"; sh_threads "$(sh_thr s9 chief-sc1-east-subchief)"; sweep
check "shard: a thread titled for sc1-east does not clear shard sc1" "1 0" "$(sh_rows sc1) $(sh_rows sc1-east)"
world; sc_chief "$(sh_ret sc1 "$SH_A"; sh_ret sc1-east "$SH_B")"; sh_threads "$(sh_thr s8 chief-sc1-subchief),$(sh_thr s9 chief-sc1-east-subchief)"; sweep
check "shard: a running successor for sc1 clears it beside sc1-east" "0 0" "$(sh_rows sc1) $(sh_rows sc1-east)"
sc_reg() { printf '# chief\n\n## Live state\n\n%s\n\n## Results (newest at the bottom)\n%s\n' "$1" "$2" > "$CHIEF"; }
SC_EAST="subchief: sc1-east slots=3 doc=$WORK/sc1-east.md"
world; sc_reg "$SC_EAST" "$(sh_ret sc1 "$SH_A")"; sh_threads "$(sh_thr s9 chief-sc1-east-subchief)"; sweep
check "shard: a thread for a registered sc1-east with no shard bullet yet does not clear shard sc1" "1" "$(sh_rows sc1)"
world; sc_reg "$SC_EAST" "$(sh_ret sc1-east "$SH_B")"; sh_threads "$(sh_thr s9 chief-sc1-east-subchief)"; sweep
check "shard: a registered sc1-east is still cleared by its own thread" "0" "$(sh_rows sc1-east)"
world; sc_reg "$SC_EAST" "$(sh_ret sc1 "$SH_A")"; sh_threads "$(sh_thr s8 chief-sc1-subchief),$(sh_thr s9 chief-sc1-east-subchief)"; sweep
check "shard: a running successor for sc1 clears it beside a registered sc1-east" "0" "$(sh_rows sc1)"
SH_U="$WORK/frühdienst.md"; printf 'h\n' > "$SH_U"; touch_at "$((NOW - 600))" "$SH_U"
world; sc_chief "$(sh_ret a "$SH_U")"; sweep
check "shard: a handoff path with non-ASCII letters still raises the row" "1" "$(sh_rows a)"
world; sc_chief "$(sh_ret a "$SH_A")
## Notes
- 10:50 SUBCHIEF-STARTED s1 shard=a"; sweep
check "shard: a bullet under a later heading never closes the duty" "1" "$(sh_rows a)"
world; sc_chief "$(sh_ret a "$WORK/no-such-handoff.md")"; printf '0\n' > "$STUB/t3-list.rc"; printf 'not json\n' > "$STUB/t3-list.out"; sweep
has "shard: a missing checkpoint escalates when the thread list is malformed" ":: next: escalate" "$OUT"
world; sc_chief "$(sh_ret a "$WORK/no-such-handoff.md")"; printf '2\n' > "$STUB/t3-list.rc"; sweep
has "shard: a missing checkpoint still escalates when the thread list is unreadable" ":: next: escalate" "$OUT"
world; sc_chief "$(sh_ret a "/x;touch\$IFS/y")"; sweep
hasnt "shard: a handoff path with shell syntax raises no row" "shard-succession-owed" "$OUT"
world; sc_chief "$(sh_ret a "$SH_A")"; sweep
has "shard: first stall says retry" ":: next: retry" "$OUT"
has "shard: retry says how to record a failed launch as another attempt" "run instead: bash" "$OUT"
world; sc_chief "$(sh_ret a "$SH_A"; sh_ret a "$SH_A")"; sweep
has "shard: second stall says replace" ":: next: replace" "$OUT"
world; sc_chief "$(sh_ret a "$SH_A"; sh_ret a "$SH_A"; sh_ret a "$SH_A")"; sweep
has "shard: third stall says escalate" ":: next: escalate" "$OUT"
has "shard: escalate names a BLOCKED Results line" 'BLOCKED shard=a' "$OUT"
world; sc_chief "$(sh_ret a "$WORK/no-such-handoff.md")"; sweep
has "shard: a missing checkpoint escalates, never retries" ":: next: escalate" "$OUT"
world; sc_chief "$(sh_ret a "$SH_A")
- 10:51 SUBCHIEF-STARTED s1 shard=a
$(sh_ret a "$SH_A")"; sweep
has "shard: a STARTED bullet resets the attempt count" ":: next: retry" "$OUT"
world; sc_chief "- 10:51 SHARD-APPROVAL shard=a pr=1
- 10:52 SHARD-APPROVAL shard=a pr=2"; sweep
hasnt "shard: 2 untransferred approvals do not pause" "PAUSED" "$OUT"
world; sc_chief "- 10:51 SHARD-APPROVAL shard=a pr=1
- 10:52 SHARD-APPROVAL shard=a pr=2
- 10:53 SHARD-APPROVAL shard=a pr=3"; sweep
has "shard: 3 untransferred approvals pause the shard" "PAUSED" "$OUT"
has "shard: and name the operator ask" "OPERATOR-ASK untransferred-approvals" "$OUT"
world; sc_chief "- 10:51 SHARD-APPROVAL shard=a pr=1
- 10:52 SHARD-APPROVAL shard=a pr=2
- 10:53 SHARD-APPROVAL shard=a pr=3
- 10:54 SHARD-APPROVAL-TAKEN shard=a pr=2"; sweep
hasnt "shard: a taken approval no longer counts toward the pause" "PAUSED" "$OUT"
world; sc_chief "- 10:51 SHARD-APPROVAL shard=a pr=1
- 10:52 SHARD-APPROVAL shard=b pr=2
- 10:53 SHARD-APPROVAL shard=b pr=3"; sweep
hasnt "shard: approvals are counted per shard, never summed across shards" "PAUSED" "$OUT"
world; sc_chief "$SC_RETIRE
- 10:50 SUBCHIEF-STARTED s1 shard=a"; sweep
has "shard: a shard-tagged STARTED never closes the unsharded retire duty" "DUTY subchief-successor-owed " "$OUT"
world; CHIEF="$B/no-such-chief.md"; sweep
has "shard: an unreadable chief doc marks shard-state unread" "DUTY? shard-state unread" "$OUT"
FK_SH="$WORK/fk-shard"
mkdir -p "$FK_SH/scripts/handover/chief-kit"
for f in "$RROOT"/scripts/*; do b="$(basename "$f")"; [ "$b" = handover ] || ln -s "$f" "$FK_SH/scripts/$b"; done
for f in "$RROOT"/scripts/handover/*; do b="$(basename "$f")"; [ "$b" = chief-kit ] || ln -s "$f" "$FK_SH/scripts/handover/$b"; done
for f in "$RROOT"/scripts/handover/chief-kit/*; do b="$(basename "$f")"; case "$b" in chief-duty-sweep.sh | shard_state.py) ;; *) ln -s "$f" "$FK_SH/scripts/handover/chief-kit/$b" ;; esac; done
for f in "$RROOT"/* "$RROOT"/.claude; do b="$(basename "$f")"; [ "$b" = scripts ] || [ -e "$FK_SH/$b" ] || ln -s "$f" "$FK_SH/$b"; done
cp "$SWEEP" "$FK_SH/scripts/handover/chief-kit/chief-duty-sweep.sh"
printf 'import sys\nsys.exit(1)\n' > "$FK_SH/scripts/handover/chief-kit/shard_state.py"
world; sc_chief "$(sh_ret a "$SH_A")"
SWEEP_REAL="$SWEEP"; SWEEP="$FK_SH/scripts/handover/chief-kit/chief-duty-sweep.sh"
sweep
SWEEP="$SWEEP_REAL"
check "shard: a failing shard_state.py marks shard-state unread" "DUTY? shard-state unread" "$OUT"

check "no gh call outside the seam" "" "$(cat "$STUB/path-gh-calls")"

bash "$SWEEP" >/dev/null 2>&1; check "usage: no args exits 2" 2 "$?"
check "no call reaches the live T3 CLI" "" "$(cat "$STUB/t3-canary-calls")"

echo
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
