#!/usr/bin/env bash
# evidence: the programs that approved or merged by themselves, their timer and their switch are gone and no live program or page names them; a worker's READY goes to the chief, and no program answers it with an approval of its own; the chief's duty list names the ready check as the next step; a pull request on one of our forks merges only when the chief's file says that its reader and its judge both answered none at exactly that head; the merge program takes no approval file any more; a copy of Himmel that lost one program of its chief folder is still known as Himmel: the merge program refuses when the check against the present main cannot be loaded, and that check still applies to the copy; a folder without the chief folder is no Himmel, and its merge goes on as before
# verify: fix
# mutate: scripts/handover/merge-fork-pr.sh::NR == 3 { j = ($0 ~ /^judge
# mutate-with:     NR == 3 { j = 1; next }
# not-shown: the waiter that hands the line on, which its own tests drive; GitHub, the review gate and the checks gate, which stubs answer; the other four programs that ask the same question, which their own tests drive
set -Euo pipefail
KP=HIMMEL
trap 'echo "fixture error at $LINENO"; exit 2' ERR
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR HIMMEL_INTERACTION_ANCHOR GH_ADMIN_MERGE_OK HIMMEL_CONSOLE_LEG
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
fail() { tail -8 "$w/out" | sed -E 's#[^ ]*/##g'; echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

kit='scripts/handover/chief-kit'
gone=""
for p in auto-go.sh verdict-go.sh ready-go.sh go-batch.sh silent-go-merge.sh ../silent-go-merge.sh ../merge-list.sh \
    ../../station-ops/units/himmel-merge-runner.service ../../station-ops/units/himmel-merge-runner.timer; do
    [ ! -e "$kit/$p" ] || gone="$gone ${p##*/}"
done
echo "approval programs still there:${gone:- none}"
hits=$(grep -rlE --exclude-dir=fixtures --exclude-dir=node_modules '(auto|ready|verdict)-go\.sh|go-batch\.sh|silent-go-merge|merge-list\.sh|himmel-merge-runner|auto_go|AUTO_GO' \
    scripts/handover scripts/lib scripts/station-ops scripts/lanes docs/handover docs/internals .claude/settings.json) || [ "$?" = 1 ]
echo "live files that name them: $(printf '%s\n' "${hits:-none}" | sed 's#.*/##' | sort | paste -sd' ' -)"

a="$w/copy"
mkdir -p "$a/scripts/handover" "$w/home" "$w/bin"
cp -R scripts/lib "$a/scripts/lib"
cp scripts/handover/pr-merge.sh "$a/scripts/handover/"
cp -R scripts/handover/chief-kit "$a/scripts/handover/chief-kit"
rm -f "$a/scripts/handover/chief-kit/go.sh"
printf 'cr_merge_gate() { return 0; }\n' > "$a/scripts/lib/review-merge-gate.sh"
printf 'ci_green_gate() { return 0; }\n' > "$a/scripts/lib/ci-green-gate.sh"
cat > "$w/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
    "pr list"*) echo 7 ;;
    "pr merge"*) echo merged >> "$MERGES" ;;
    *headRefOid*) echo 1111111111111111111111111111111111111111 ;;
    *mergeable*) echo MERGEABLE ;;
    *baseRefName*) echo main ;;
esac
GH
chmod +x "$w/bin/gh"
git init -q "$a"
git -C "$a" remote add origin https://github.com/acme/repo.git
git -C "$a" -c user.name=t -c user.email=t -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m init
git -C "$a" checkout -q -b handover/x

merge() {
    : > "$w/merges"
    rc=0
    (cd "$a" && PATH="$w/bin:$PATH" GH_CMD="$w/bin/gh" HOME="$w/home" HANDOVER_DIR="$w/home" MERGES="$w/merges" \
        bash scripts/handover/pr-merge.sh) > "$w/out" 2>&1 || rc=$?
}
target() {
    HIMMEL_INTERACTION_ANCHOR="$a" bash -c '. "$1"; interaction_target_state acme/repo 7 main; echo "$IC_TARGET"' _ "$PWD/scripts/lib/interaction-call.sh" > "$w/out" 2>&1
    cat "$w/out"
}

got=$(target)
[ "$got" = yes ] || fail "the check against the present main does not apply to a copy of Himmel without one of its programs ($got)"
echo "copy without one program: the check against main applies"
rm -f "$a/scripts/lib/interaction-call.sh"
merge
[ ! -s "$w/merges" ] || fail "a copy of Himmel merges without the check against the present main"
[ "$rc" = 10 ] || fail "the merge program did not refuse for the missing check (exit $rc)"
echo "copy without one program, check not loadable: no merge"

mv "$a/scripts/handover/chief-kit" "$w/kit"
got=$(target)
[ "$got" = no ] || fail "a folder without the chief folder counts as Himmel ($got)"
merge
[ -s "$w/merges" ] || fail "another project no longer merges (exit $rc)"
echo "another project: merges as before"

k="$w/ready"
mkdir -p "$k"
head=1111111111111111111111111111111111111111
printf '# worker\n- READY 77 %s GREEN\n' "$head" > "$k/$KP-1-N1-work-2027-01-01.md"
printf '# chief\n' > "$k/chief.md"
printf '{}\n' > "$k/fleet.json"
printf 'READY 77 %s GREEN N1\n' "$head" > "$k/msg"
printf '#!/bin/sh\necho "%s"\n' "$k/$KP-1-N1-work-2027-01-01.md" > "$w/bin/list"
cat > "$w/bin/approve" <<'APPROVE'
#!/bin/sh
echo asked >> "$APPROVED"
echo "GO-SENT 77 1111111111111111111111111111111111111111 to N1 bus=#1 qid=go-pr-77"
APPROVE
chmod +x "$w/bin/list" "$w/bin/approve"
: > "$w/approved"
rc=0
APPROVED="$w/approved" HOME="$w/home" LE_LIST="$w/bin/list" LE_AUTOGO="$w/bin/approve" LE_STATION_LOG="$w/station.log" \
    bash scripts/handover/chief-kit/worker-event.sh --doc "$k/chief.md" --fleet "$k/fleet.json" "$k/msg" > "$w/out" 2>&1 || rc=$?
[ ! -s "$w/approved" ] || fail "a program approves a pull request by itself when a worker says READY"
[ "$rc" = 10 ] && [ "$(cat "$w/out")" = "ESCALATE marker-READY" ] || fail "a READY does not reach the chief (exit $rc)"
[ "$(cat "$k/chief.md")" = "# chief" ] || fail "a READY wrote an approval line into the chief's page"
echo "a worker's READY: the chief gets it, nothing approves it by itself"

h=$(git -C "$a" rev-parse HEAD)
d="$w/duty"
mkdir -p "$d/bucket/verdicts" "$d/go/.locks/go" "$d/state" "$d/mirror"
doc="$d/bucket/$KP-1-N1-work-2027-01-01.md"
printf '# %s-1 worker N1\n\n> **Completes ticket:** no\n\n## Results (newest at the bottom)\n- 10:05 READY 77 %s GREEN\n' "$KP" "$h" > "$doc"
printf '# chief\n' > "$d/bucket/chief.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"native"}]}\n' "$doc" > "$d/fleet.json"
printf '[{"number":77,"headRefName":"feat/work","headRefOid":"%s","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' "$h" > "$d/prs.json"
printf '[]\n' > "$d/runs.json"
printf '# source mirror_age_min=1\n' > "$d/dispositions.txt"
printf '# open-notes: complete n=0 unverified=0 merge_hidden=0 mirror_cursor_age_min=0\n' > "$d/notes.txt"
printf '#!/bin/sh\necho "{\\"threads\\":[],\\"owned\\":[]}"\n' > "$w/bin/t3-list"
printf '#!/bin/sh\nexit 1\n' > "$w/bin/none"
chmod +x "$w/bin/t3-list" "$w/bin/none"
rc=0
HOME="$w/home" USER_SLUG=u HIMMEL_GUARD_REFUSALS_LOG="$d/refusals.jsonl" CHIEF_DUTY_SWEEP_PRS="$d/prs.json" CHIEF_DUTY_SWEEP_RUNS="$d/runs.json" \
    CHIEF_DUTY_SWEEP_GO_ROOT="$d/go" CHIEF_DUTY_SWEEP_MIRROR="$d/mirror" CHIEF_DUTY_SWEEP_DISPOSITIONS="$d/dispositions.txt" \
    CHIEF_DUTY_SWEEP_RESUME_NOTES="$d/notes.txt" CHIEF_DUTY_SWEEP_GH="$w/bin/none" CHIEF_DUTY_SWEEP_DELTA="$w/bin/none" \
    CHIEF_DUTY_SWEEP_T3_LIST="$w/bin/t3-list" T3_SEND_BIN="$w/bin/none" TICK_STATE_DIR="$d/state" CANCEL_RUNS_PACE_STATE="$d/pace" \
    bash scripts/handover/chief-kit/chief-duty-sweep.sh --doc "$d/bucket/chief.md" --workers-from "$d/fleet.json" --bucket "$d/bucket" > "$w/out" 2>&1 || rc=$?
owed=$(awk '/^DUTY go-owed 77@/' "$w/out")
case "$owed" in
    *"/ready-check.sh --contract no 77 $h, then the judge"*) ;;
    *) fail "the duty list does not send the chief to the ready check with the answer of the worker's page (exit $rc)" ;;
esac
echo "the chief's duty list: the ready check and the judge come next"

f="$w/fork"
mkdir -p "$f/scripts/handover" "$f/scripts/cr" "$w/forkbin" "$w/none"
cp -R scripts/lib "$f/scripts/lib"
cp scripts/chokepoints.json "$f/scripts/"
cp scripts/cr/anchor-handoff.sh "$f/scripts/cr/"
cp scripts/handover/merge-fork-pr.sh "$f/scripts/handover/"
git init -q "$f"
git -C "$f" remote add origin https://github.com/acme/repo.git
export HIMMEL_SECRETS_KEYRING=off
cat > "$w/forkbin/gh" <<'GH'
#!/usr/bin/env bash
state=OPEN
[ ! -s "$MERGES" ] || state=MERGED
case "$*" in
    "repo view"*) echo main ;;
    *himmel-adapters.json*) echo '[{"nwo":"acme/fork","himmel_branch":"main","merge_allowed":true}]' ;;
    "api graphql"*) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}}' ;;
    "pr merge"*) echo merged >> "$MERGES" ;;
    "pr view"*) printf '{"state":"%s","headRefOid":"%s","baseRefName":"main","mergeStateStatus":"CLEAN","statusCheckRollup":[{"status":"COMPLETED","conclusion":"SUCCESS"}]}\n' "$state" 1111111111111111111111111111111111111111 ;;
esac
GH
chmod +x "$w/forkbin/gh"
fork_merge() {
    printf '%s\n' "$@" > "$w/lines"
    : > "$w/merges"
    rc=0
    (cd "$f" && PATH="$w/forkbin:$PATH" HOME="$w/home" HIMMEL_CONFIG_DIR="$w/none" GH_READ_ENV_ROOT="$w/none" MERGES="$w/merges" HANDOVER_DIR="$w/none" USER_SLUG=u \
        bash "$f/scripts/handover/merge-fork-pr.sh" --lines "$w/lines" acme/fork 7 "$head") > "$w/out" 2>&1 || rc=$?
}
fork_refused() {
    [ "$rc" = 8 ] && [ ! -s "$w/merges" ] || fail "a fork pull request merges although $1 (exit $rc)"
}
fork_merge "acme/fork 7 $head" "reader model-a: none" "judge model-b: none"
[ "$rc" = 0 ] && [ -s "$w/merges" ] || fail "a fork pull request with both answers at its head does not merge (exit $rc)"
fork_merge "acme/fork 7 $head" "reader model-a: none"
fork_refused "no judge answered"
fork_merge "acme/fork 7 $head" "reader model-a: none" "judge model-b: 1 finding"
fork_refused "the judge found something"
fork_merge "acme/fork 7 2222222222222222222222222222222222222222" "reader model-a: none" "judge model-b: none"
fork_refused "the answers are for another head"
echo "a fork's pull request: merges with both answers at its head, and with nothing less"

(
    export MOG_LIB_ONLY=1
    # shellcheck source=scripts/handover/test-merge-on-green.sh
    . scripts/handover/test-merge-on-green.sh || exit 2
    export ARMAUTOMERGE=1 USER_SLUG=u
    run_mog 10 "an approval file" -- 77 --go "$w/lines"
    [ "$FAIL" -eq 0 ]
) > "$w/out" 2>&1 || fail "the merge program still takes an approval file"
echo "the merge program: takes no approval file"

[ -z "$gone" ] || fail "a program that approves or merges by itself is still there"
[ -z "$hits" ] || fail "a live program or page still names a removed approval program"
echo "EVIDENCE-CLAIM holds"
