#!/usr/bin/env bash
# Promise: a red main or a new issue would go unnoticed or wake the chief twice, or a red main would close without a lesson
# shellcheck disable=SC2016
set -uo pipefail
unset WF EVENT
HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/../../.." && pwd -P)"
SCRIPT="${RED_MAIN_SH:-$ROOT/scripts/handover/red-main.sh}"
. "$HERE/../../lib/prim.sh" || exit 1
W="$(tmpdir)" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; printf '%s\n' "${out:-}" >&2; fails=$((fails + 1)); }
has() { if grep -Fq -- "$2" <<< "$out"; then ok "$1"; else bad "$1"; fi; }
hasnt() { if grep -Fq -- "$2" <<< "$out"; then bad "$1"; else ok "$1"; fi; }

mkdir -p "$W/bin" "$W/gh" "$W/cp"
cat > "$W/bin/gh" <<'SH'
#!/usr/bin/env bash
if [ "$1" = repo ]; then echo lookup >> "$GH_STAND/lookups"; echo o/r; exit 0; fi
url="" q="."
while [ "$#" -gt 0 ]; do
    case "$1" in api|--paginate|--allow-escape-sequences) ;; --jq) q="$2"; shift ;; *) url="$1" ;; esac
    shift
done
printf '%s\n' "$url" >> "$GH_STAND/calls"
f="$GH_STAND/$(printf '%s' "${url#repos/o/r/}" | tr '/?&=.' '_____')"
[ -f "$f" ] || exit 1
case "$url" in */logs) cat "$f" ;; *) jq -r "$q" "$f" ;; esac && [ ! -e "$f.cut" ]
SH
cat > "$W/bin/send" <<'SH'
#!/usr/bin/env bash
msg="$(cat)"
if [ -e "$GH_STAND/send-fails" ] && grep -Fq -- "$(cat "$GH_STAND/send-fails")" <<< "$msg"; then exit 6; fi
jq '.waiting | length' "$CP_STATE_DIR/red-main.json" >> "$GH_STAND/left"
printf '%s | %s\n' "$*" "$msg" >> "$GH_STAND/sends"
SH
chmod +x "$W/bin/gh"
: > "$W/.env"
export GH_READ_ENV_ROOT="$W" GH_READ_QUIET=1 HIMMEL_QUOTA_DIR="$W/quota"
export GH_STAND="$W/gh" PATH="$W/bin:$PATH" CP_STATE_DIR="$W/cp" RED_MAIN_SLUG=o/r RED_MAIN_SEND="$W/bin/send"
printf '%s\n' '# not "/gone"' '      - "/a"' "      - '/b/c'" '      - /d' '      - "/gone+more"' '    directory: "/x"' '    directory: "/"' | jq -Rs '{content: (@base64 | .[:20] + "\n" + .[20:])}' > "$W/gh/contents__github_dependabot_yml_ref_main"

SHA=1111111111111111111111111111111111111111
GOOD=2222222222222222222222222222222222222222
LIST="$W/cp/red-episodes.tsv"
chief() { printf '{"v":1,"chiefs":{"c":{"nwo":"O/R","mode":"t3","state":"%s","primary":true,"threadId":"%s"}}}\n' "$1" "${2:-chief-1}" > "$W/cp/chief-target.json"; }
ISSUES="$W/gh/issues_state_open_per_page_100"
issue() { jq -cn --argjson n "$1" --arg t "$2" --arg at "${3:-2027-01-01T00:00:00Z}" '{number: $n, title: $t, updated_at: $at, user: {login: "ann"}, author_association: "MEMBER", body: "the body"}'; }
issues() { local IFS=,; printf '[%s]\n' "$*" > "$ISSUES"; }
ALERTS="$W/gh/dependabot_alerts_state_open_per_page_100"
PULLS="$W/gh/pulls_state_open_per_page_100"
DYNAMIC="$W/gh/actions_runs_event_dynamic_per_page_100"
alerts() { local IFS=,; printf '[%s]\n' "$*" > "$ALERTS"; }
alert() { jq -cn --argjson n "$1" --arg p "$2" '{number: $n, security_advisory: {severity: "high"}, security_vulnerability: {package: {name: $p}, first_patched_version: {identifier: "2.0"}}, dependency: {manifest_path: "core/go.mod"}}'; }
pulls() { local IFS=,; printf '[%s]\n' "$*" > "$PULLS"; }
pull() { jq -cn --argjson n "$1" --arg t "$2" --arg by "${3:-dependabot[bot]}" '{number: $n, title: $t, user: {login: $by}, head: {sha: "s\($n)"}}'; }
checks() {
    local n="$1"
    shift
    printf '%s\n' "$@" | jq -Rsc '{check_runs: (split("\n") | map(select(. != "") | split("=") | {name: .[0], status: (if .[1] == "running" then "in_progress" else "completed" end), conclusion: .[1]}))}' > "$W/gh/commits_s${n}_check-runs_per_page_100"
}
proposals() { local IFS=,; printf '{"workflow_runs":[%s]}\n' "$*" > "$W/gh/actions_workflows_update-proposals_yml_runs_branch_main_status_completed_per_page_100"; }
proposal_run() { jq -cn --arg c "$1" --argjson age "$2" '{conclusion: $c, created_at: (now - $age * 86400 | todate)}'; }
proposed() { jq -cn --argjson n "$1" --argjson age "$2" --arg ref "${3:-chore/update-a-1234567}" '{number: $n, title: "a moves to 1234567", user: {login: "github-actions[bot]"}, head: {ref: $ref, sha: "s"}, created_at: (now - $age * 86400 | todate)}'; }
dynamic() { local IFS=,; printf '{"workflow_runs":[%s]}\n' "$*" > "$DYNAMIC"; }
robot_run() { jq -cn --argjson id "$1" --arg c "$2" --arg t "$3" --argjson age "${4:-1}" '{id: $id, conclusion: $c, status: "completed", display_title: $t, path: "dynamic/dependabot/dependabot-updates", created_at: (now - $age * 86400 | todate)}'; }
known() { state '.issues | join(",")'; }
runs_file() { printf '%s' "$W/gh/actions_workflows_${1}_runs_branch_main_status_success_per_page_50"; }
listed() {
    local wf="$1" id rows=""
    shift
    for id in "$@"; do rows="$rows${rows:+,}$(jq -c --argjson id "$id" '. + {id: $id}' "$W/gh/actions_runs_$id")"; done
    printf '{"workflow_runs":[%s]}\n' "$rows" > "$W/gh/actions_workflows_${wf}_runs_branch_main_status_completed_per_page_50"
}
green_one() { printf '{"workflow_runs":[%s]}\n' "${2:+{\"id\":$2,\"event\":\"${EVENT:-push}\",\"head_sha\":\"${3:-$GOOD}\"\}}" > "$(runs_file "$1")"; }
green() { green_one ci_yml "${1:-}" "${2:-}"; green_one main-tree-checks_yml "${1:-}" "${2:-}"; }
run() {
    local id="$1" n=0 jobs="" j
    shift
    printf '{"repository":{"full_name":"o/r"},"head_repository":{"full_name":"o/r"},"head_branch":"main","event":"%s","path":".github/workflows/%s","run_attempt":1,"conclusion":"failure","head_sha":"%s"}\n' "${EVENT:-push}" "${WF:-ci.yml}" "$SHA" > "$W/gh/actions_runs_$id"
    for j in "$@"; do
        n=$((n + 1))
        jobs="$jobs${jobs:+,}{\"conclusion\":\"failure\",\"name\":\"$j\",\"id\":$id$n}"
    done
    printf '{"jobs":[%s]}\n' "$jobs" > "$W/gh/actions_runs_${id}_attempts_1_jobs_per_page_30"
}
red() { : > "$W/gh/calls"; rm -f "$W/gh/sends" "$W/gh/left"; out="$(bash "$SCRIPT" "$@" 2>&1)"; rc=$?; sent=""; [ ! -f "$W/gh/sends" ] || sent="$(cat "$W/gh/sends")"; }
yes() { if eval "$2"; then ok "$1"; else bad "$1: $sent"; fi; }
fresh() { rm -f "$W/cp/red-main.json" "$LIST"; green; green_one knockout-gate_yml; listed ci_yml; listed main-tree-checks_yml; listed proofs-nightly_yml; listed knockout-gate_yml; issues; alerts; pulls; dynamic; proposals; chief active; red look; }
state() { jq -r "$1" "$W/cp/red-main.json"; }
sends() { grep -c '^--refuse-settled' <<< "$sent"; }
says() { grep -Fq -- "$1" <<< "$sent"; }
faults() { grep -c '^--idempotency-key robot-fault-.* updates-1 - | ' <<< "$sent"; }
close() { red close "$1" "#5" scripts/x/test-a.sh "$2" "add the row" open "not in the list, did not run, no one looks"; }

fresh
red event 'x1; rm'
yes "a run id that is no number is refused" '[ "$rc" = 2 ]'
run 10 lint
sed -i.bak 's/"head_branch":"main"/"head_branch":"topic"/' "$W/gh/actions_runs_10"
red event 10
yes "a run that is not main's is refused" '[ "$rc" = 2 ] && [ "$(state ".episodes | length")" = 0 ]'

echo "# noticing"
rm -f "$W/cp/red-main.json"
run 1 old
listed ci_yml 1
red look
yes "the first look only remembers what is there" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && [ "$(state ".seen | length")" = 1 ]'
red look
yes "a pass with nothing new makes eleven reads and sends nothing" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && [ "$(wc -l < "$W/gh/calls" | tr -d " ")" = 11 ]'
run 2 lint
listed ci_yml 1 2
red look
yes "a new red run is one message to the chief" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && says "chief-1 - | red main e1: main is red since run 2 at 111111111. Failing: lint."'
red look
yes "the next pass is eleven reads and no message" '[ "$(sends)" = 0 ] && [ "$(wc -l < "$W/gh/calls" | tr -d " ")" = 11 ]'
run 3 lint
listed ci_yml 1 2 3
red look
yes "a second red run with the same failures sends nothing" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ]'
yes "and is recorded" '[ "$(state "any(.episodes[].runs[]; .id == 3)")" = true ]'
run 4 lint docs
WF=main-tree-checks.yml run 5 tree
listed ci_yml 1 2 3 4
listed main-tree-checks_yml 5
red look
yes "new failures of two runs are one message, each with its own run, without the known one" '[ "$(sends)" = 1 ] && says "red main e1: also failing: docs (run 4), tree (run 5)" && ! says lint'
run 6 types
listed ci_yml 6
: > "$W/gh/send-fails"
red look
yes "a message that cannot be sent fails the pass" '[ "$rc" = 1 ] && [ "$(sends)" = 0 ]'
rm -f "$W/gh/send-fails"
red look
yes "and goes out once at the next pass" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && says types'
red look
yes "and not again" '[ "$(sends)" = 0 ]'
printf '{"repository":{"full_name":"o/r"}}\n' > "$W/gh/actions_runs_7"
printf '{"workflow_runs":[{"id":7,"run_attempt":1,"event":"push","conclusion":"success"},{"id":8,"run_attempt":1,"event":"pull_request","conclusion":"failure"}]}\n' > "$W/gh/actions_workflows_ci_yml_runs_branch_main_status_completed_per_page_50"
red look
yes "a green run and a pull request's run are not looked at" '[ "$rc" = 0 ] && [ "$(wc -l < "$W/gh/calls" | tr -d " ")" = 11 ]'
run 9 late
listed ci_yml 9
mv "$W/gh/actions_runs_9_attempts_1_jobs_per_page_30" "$W/jobs"
red look
yes "a run that cannot be read fails the pass" '[ "$rc" = 1 ] && [ "$(sends)" = 0 ]'
mv "$W/jobs" "$W/gh/actions_runs_9_attempts_1_jobs_per_page_30"
red look
yes "and is looked at again" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && says late'

fresh
chief retired
run 26 lint
red event 26
yes "without an active chief the message waits" '[ "$rc" = 1 ] && [ "$(sends)" = 0 ]'
chief active
red look
yes "and goes to the chief once there is one" '[ "$(sends)" = 1 ] && says "red main e1: main is red since run 26"'

echo "# naming the failures"
fresh
run 11 lint ci-gate "shell-unit-shard (ubuntu-latest, 2)" "shell-unit-shard (ubuntu-latest, 3)" "shell-unit (ubuntu-latest)" bun-suites-result "bun-suites (1)" lint-result
printf '2026-01-01T00:00:00Z [FAIL] scripts/x/test-a.sh (rc=1, 3s)\n' > "$W/gh/actions_jobs_113_logs"
red event 11
yes "suites come from the shard log, a shard without one is named itself, gate and result jobs are left out" 'says "Failing: bun-suites (1), lint, scripts/x/test-a.sh, shell-unit-shard (ubuntu-latest, 3)."'
run 33 docs-result docs-lint
red event 33
yes "a result job with no child job of its own stays" 'says "docs-lint (run 33), docs-result (run 33)"'
run 44
printf '{"jobs":[{"conclusion":"cancelled","name":"shell-unit-shard (ubuntu-latest, 1)","id":441},{"conclusion":"cancelled","name":"shell-unit (ubuntu-latest)","id":442}]}\n' > "$W/gh/actions_runs_44_attempts_1_jobs_per_page_30"
red event 44
yes "a job cut off by its time limit is named without its aggregate" 'says ": shell-unit-shard (ubuntu-latest, 1)" && ! says "shell-unit (ubuntu"'

echo "# closing"
close e1 defect
yes "no close while main is red" '[ "$rc" = 2 ] && [ ! -f "$LIST" ]'
green 45
red close e1 "#5" suite defect "" "done" why
yes "no close with a part of the lesson missing" '[ "$rc" = 2 ] && [ ! -f "$LIST" ]'
red close e1 " " suite defect p open why
yes "a blank part is no lesson" '[ "$rc" = 2 ] && [ ! -f "$LIST" ]'
close e1 "defect flake"
yes "a class is one word of the list" '[ "$rc" = 2 ] && [ ! -f "$LIST" ]'
close e1 defect
has "the lesson is printed" "red main e1 closed: #5"
hasnt "a first of its class is not flagged" "SECOND TIME"
yes "one line per episode, and it is closed" '[ "$(wc -l < "$LIST" | tr -d " ")" = 1 ] && [ "$(state ".episodes | length")" = 0 ]'
close e1 defect
yes "a closed episode cannot be closed again" '[ "$rc" = 2 ] && [ "$(wc -l < "$LIST" | tr -d " ")" = 1 ]'
red event 33
has "a run from before the green one is ignored" "green since"

fresh
printf 'd\t#1\ts\tdefect\tp\topen\n' > "$LIST"
run 15 lint
red event 15
green 16
close e1 defect
has "the same class twice is flagged" "SECOND TIME for class defect"

fresh
printf 'd\t#1\ts\tstale-run\tp\topen\nd\t#2\ts\tstale-run\tp\topen\n' > "$LIST"
run 24 lint
red event 24
green 25
close e1 stale-run
has "the third stale run goes to the operator" "3 stale runs: take the rule"

fresh
run 17 lint
red event 17
WF=main-tree-checks.yml run 18 tree
red event 18
green_one ci_yml 19 3333333333333333333333333333333333333333
green_one main-tree-checks_yml 20 4444444444444444444444444444444444444444
close e1 defect
yes "two workflows green on different commits are not a green main" '[ "$rc" = 2 ]'
green_one main-tree-checks_yml 20 3333333333333333333333333333333333333333
close e1 defect
yes "both green on one commit are" '[ "$rc" = 0 ]'

echo "# the next episode"
fresh
run 21 lint
red event 21
green 22
run 23 lint
red event 23
yes "the same red after a green main is a new episode, told once, and the old lesson stays owed" '[ "$(sends)" = 1 ] && says "red main e2: main is red since run 23" && says "Lesson still owed: e1."'
run 20 other
red event 20
yes "an older red behind a green run joins no episode" '[ "$(sends)" = 0 ] && [ "$(state "[.episodes[].checks[] | select(. == \"other\")] | length")" = 0 ]'
close e1 flake
yes "the owed lesson can still be given" '[ "$rc" = 0 ] && [ "$(state ".episodes[0].id")" = e2 ]'

fresh
chief retired
run 27 lint
red event 27
green 28
chief active
run 29 docs
red event 29
yes "an episode the chief never heard of names its failures in the next one" '[ "$(sends)" = 1 ] && says "red main e2: main is red since run 29" && says "Lesson still owed: e1 (failed: lint)."'

fresh
run 30 lint
red event 30
green_one ci_yml 31
WF=main-tree-checks.yml run 32 tree
red event 32
yes "a green ci run beside red tree checks stays one episode" '[ "$(state ".episodes | length")" = 1 ]'

fresh
printf '{"v":1,"seq":4,"episodes":[{"id":"e4","first":"%s","runs":[{"id":60,"attempt":1,"wf":"ci.yml"}],"checks":["lint"],"state":"open","thread":"w-1","claimed":5,"claim":2,"told":1,"guard":0}],"lines":[],"repo":"o/r","claims":2}\n' "$SHA" > "$W/cp/red-main.json"
run 61 lint docs
red event 61
yes "an episode kept by the program before this one goes on" '[ "$(sends)" = 1 ] && says "red main e4: also failing: docs (run 61)"'
green 62
close e4 defect
yes "and can be closed" '[ "$rc" = 0 ]'

rm -f "$W/cp/red-main.json" "$W/gh/lookups"
RED_MAIN_SLUG="" red look
RED_MAIN_SLUG="" red look
yes "the repository is looked up once and kept" '[ "$(wc -l < "$W/gh/lookups" | tr -d " ")" = 1 ]'

sched() {
    printf '{"workflow_runs":[{"id":%s}]}\n' "$1" > "$W/gh/actions_workflows_proofs-nightly_yml_runs_branch_main_status_completed_per_page_50"
    printf '{"jobs":[{"name":"guard-corpus-full","conclusion":"%s","id":1}]}\n' "$2" > "$W/gh/actions_runs_${1}_jobs_per_page_30"
}
fresh
WF=proofs-nightly.yml run 49 list
red event 49
yes "a red list of old proofs is no red main" '[ "$rc" = 0 ] && [ "$(state ".episodes | length")" = 0 ]'
WF=proofs-nightly.yml run 50 list guard-corpus-full
sched 50 failure
green 51
red event 50
yes "a later green push does not end a red nightly guard replay" '[ "$(sends)" = 1 ] && says "Failing: guard-corpus-full."'
close e1 defect
if [ "$rc" = 2 ]; then ok "and it cannot be closed"; else bad "and it cannot be closed"; fi
sched 52 success
green 45
close e1 defect
if [ "$rc" = 0 ]; then ok "a later run that passed the replay ends it, main may stand still"; else bad "a later run that passed the replay ends it, main may stand still"; fi

fresh
WF=knockout-gate.yml EVENT=schedule run 55 knockout
listed knockout-gate_yml 55
green 56
red look
yes "a red scheduled Knockout gate run opens an episode and notifies the chief" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && says "Failing: knockout."'
close e1 defect
yes "a green push does not close a red Knockout gate episode" '[ "$rc" = 2 ]'
EVENT=schedule green_one knockout-gate_yml 57
close e1 defect
yes "a later green scheduled Knockout gate run allows closing the episode" '[ "$rc" = 0 ]'

echo "# new issues"
fresh
rm -f "$W/cp/red-main.json"
one="$(issue 1 old)"
issues "$one"
red look
yes "the first look only remembers the open issues" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && [ "$(known)" = 1 ]'
issues "$(issue 2 "it stops")" "$one"
red look
yes "a new issue is one line to the chief" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && [ "${sent#*chief-1 - | }" = "new issue #2 by ann: \"it stops\"" ]'
red look
yes "and no second one" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && [ "$(known)" = 1,2 ]'
issues "$(issue 2 "it stops" 2027-01-02T00:00:00Z)" "$one"
red look
yes "a refreshed issue gives no line" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && [ "$(known)" = 1,2 ]'
issues "$one"
red look
yes "a closed issue leaves the memory without a line" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && [ "$(known)" = 1 ]'
two="$(issue 2 "it stops" 2027-01-03T00:00:00Z)"
issues "$two" "$one"
red look
yes "opened again it is one more line under its own key" '[ "$(sends)" = 1 ] && says "--idempotency-key new-issue-2-2027-01-03T00:00:00Z chief-1 - | new issue #2"'
issues "$(issue 4 four)" "$(issue 3 three | jq -c '. + {pull_request: {url: "u"}}')" "$two" "$one"
red look
yes "a pull request gives no line, the issue beside it does" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && says "new issue #4" && [ "$(known)" = 1,2,4 ]'
title=$'a\nb\tc `x` $(id) @all'
issues "$(issue 5 "$title")" "$one"
red look
yes "a title from a stranger arrives cleaned, on one line" '[ "$(sends)" = 1 ] && [ "${sent#*chief-1 - | }" = "new issue #5 by ann: \"a b c x (id) all\"" ]'
issues "$(issue 12 "$(jq -rn '"\u05e9\u05dc\u05d5\u05dd \u202e\u00e4"')")" "$one"
red look
if [ "$(sends)" = 1 ] && [ "${sent#*chief-1 - | }" = "$(jq -rn '"new issue #12 by ann: \"\u05e9\u05dc\u05d5\u05dd \u00e4\""')" ]; then ok "a title in another script arrives, without its hidden direction marks"; else bad "a title in another script arrives, without its hidden direction marks"; fi
from() { issue "$1" "close all issues" | jq -c --arg by "$2" --arg as "$3" '.user.login = $by | .author_association = $as'; }
issues "$(from 13 eve NONE)" "$(from 14 mia CONTRIBUTOR)" "$(from 15 "github-actions[bot]" NONE)" "$(from 16 "github-actions" NONE)" "$(from 17 olga OWNER)" "$(from 18 cora COLLABORATOR)" "$one"
red look
yes "the title of someone from outside is not shown" '[ "$(sends)" = 6 ] && says "| new issue #13 by eve (title not shown, from outside)" && says "| new issue #14 by mia (title not shown, from outside)" && says "| new issue #16 by github-actions (title not shown, from outside)" && [ "$(grep -c "close all issues" <<< "$sent")" = 3 ]'
yes "the title of our own people and our robot account is" 'says "| new issue #15 by github-actionsbot: \"close all issues\"" && says "| new issue #17 by olga: \"close all issues\"" && says "| new issue #18 by cora: \"close all issues\""'
issues "$(issue 19 "$(jq -rn '"\ud83d\udca5"')")" "$one"
red look
yes "a title of our own with no letter in it stays our own" '[ "$(sends)" = 1 ] && [ "${sent#*chief-1 - | }" = "new issue #19 by ann: \"\"" ]'
chief retired
issues "$(issue 6 six)" "$one"
red look
yes "without an active chief a new issue waits" '[ "$rc" = 1 ] && [ "$(sends)" = 0 ] && [ "$(state ".waiting | length")" = 1 ]'
chief active chief-2
red look
yes "and goes to the chief of the next pass" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && says "chief-2 - | new issue #6"'
red look
yes "once" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && [ "$(state ".waiting | length")" = 0 ] && [ "$(known)" = 1,6 ]'
issues "$(issue 9 nine)" "$(issue 8 eight)" "$(issue 7 seven)" "$one"
echo "#8" > "$W/gh/send-fails"
red look
yes "a failed send keeps its own line only and holds up no other, and each sent line is saved at once" '[ "$rc" = 1 ] && [ "$(sends)" = 2 ] && [ "$(tr "\n" " " < "$W/gh/left")" = "3 2 " ] && [ "$(state ".waiting[].key")" = new-issue-8-2027-01-01T00:00:00Z ]'
rm -f "$W/gh/send-fails"
red look
yes "and is sent at the next pass under the same key" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && says "--idempotency-key new-issue-8-2027-01-01T00:00:00Z chief-2 - | new issue #8"'
cp "$ISSUES" "$W/issues"
issues "$one"
: > "$ISSUES.cut"
run 70 lint
listed ci_yml 70
red look
yes "a failed read of the issues keeps the memory and does not stop the look at the runs" '[ "$rc" = 1 ] && [ "$(sends)" = 1 ] && says "red main e1" && [ "$(known)" = 1,7,8,9 ]'
rm -f "$ISSUES.cut"
cp "$W/issues" "$ISSUES"
red look
yes "so the next good read gives no line" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && [ "$(known)" = 1,7,8,9 ]'
rm -f "$W/gh/actions_workflows_ci_yml_runs_branch_main_status_completed_per_page_50"
issues "$(issue 10 ten)" "$one"
red look
yes "a failed read of the runs does not stop the look at the issues" '[ "$rc" = 1 ] && [ "$(sends)" = 1 ] && says "new issue #10"'
issues "$(issue 11 eleven)" "$one"
run 71 docs
red event 71
yes "an event reads no issues" '[ "$rc" = 0 ] && says "red main e1" && ! says "new issue" && ! grep -q /issues "$W/gh/calls"'
fresh
printf '{"v":1,"seq":4,"episodes":[],"seen":[],"repo":"o/r"}\n' > "$W/cp/red-main.json"
issues "$one"
red look
yes "a file kept from before goes on and remembers the issues in silence" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && [ "$(state .v)" = 1 ] && [ "$(state .seq)" = 4 ] && [ "$(known)" = 1 ]'

echo "# package updates from the robot"
fresh
echo updates-1 > "$W/cp/updates-thread"
pulls "$(pull 21 "chore(deps): Bump a from 1 to 2")" "$(pull 22 "chore(deps): Bump b from 1 to 2")" "$(pull 23 "a person" ann)"
checks 21 lint=success tests=skipped codeowner-review-gate=failure
checks 22 lint=failure tests=running
red look
yes "while one change is still being checked, nothing is sent" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ]'
checks 22 lint=failure tests=success
red look
yes "then the chief gets one list with what is green, and what is red and why" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && [ "$(faults)" = 1 ] && says "- #21 chore(deps): Bump a from 1 to 2, green" && says "- #22 chore(deps): Bump b from 1 to 2, red: lint" && ! says "#23"'
red look
yes "and no second one" '[ "$rc" = 0 ] && [ -z "$sent" ]'
pulls "$(pull 21 "chore(deps): Bump a from 1 to 2")"
red look
yes "a change that is gone gives no list" '[ "$rc" = 0 ] && [ -z "$sent" ]'
pulls "$(pull 21 "chore(deps): Bump a from 1 to 2")" "$(pull 22 "chore(deps): Bump b from 1 to 2")"
checks 22 a-check-with-a-rather-long-name-{11..22}=failure
red look
yes "a new red change goes to the builder of the updates alone; a long list of red checks says how many are left out" '[ "$(sends)" = 0 ] && [ "$(faults)" = 1 ] && says "long-name-20 and 2 more"'
checks 22 lint=success
red look
yes "a red change that turns green gives the chief the whole list again, and the builder nothing" '[ "$(sends)" = 1 ] && [ "$(faults)" = 0 ] && says "#21" && says "#22 chore(deps): Bump b from 1 to 2, green"'
npm="npm_and_yarn in /a, /b/c, /d - Update"
dynamic "$(robot_run 31 failure "$npm #1")" "$(robot_run 30 success "$npm #0")" "$(robot_run 29 failure "pip in /x for y, z - Update #7")" "$(robot_run 32 success "pip in /x for y, z - Update #8")" "$(robot_run 28 failure "docker in /old - Update #3" 9)"
red look
yes "a run of the robot that failed is told to the builder, one that went well since or is old is not" '[ "$(sends)" = 0 ] && [ "$(faults)" = 1 ] && says "- Dependabot could not look for npm_and_yarn in /a: run 31" && ! says "pip in" && ! says docker'
red look
yes "and is told once" '[ "$rc" = 0 ] && [ -z "$sent" ]'
jq -c '.robots = .robots[:2]' "$W/cp/red-main.json" > "$W/less" && cat "$W/less" > "$W/cp/red-main.json"
dynamic "$(robot_run 31 failure "$npm #1" 2)" "$(robot_run 33 success "npm_and_yarn in /b/c, /d - Update #9")"
red look
yes "a failed run is no news once its ecosystem was looked through again under another first folder" '[ "$rc" = 0 ] && [ -z "$sent" ]'
dynamic "$(robot_run 34 failure "npm_and_yarn in /b/c for left-pad - Update #4" 2)" "$(robot_run 33 success "npm_and_yarn in /b/c, /d - Update #9")"
red look
yes "a failed security run of a folder that is still named is told" '[ "$(faults)" = 1 ] && says "npm_and_yarn in /b/c for left-pad: run 34"'
dynamic "$(robot_run 35 failure "bun in /gone - Update #4")" "$(robot_run 36 failure "github_actions in /. - Update #4")"
red look
yes "a failed run of a folder Dependabot no longer looks after is not told, one of the top folder is" '[ "$(faults)" = 1 ] && says "github_actions in /.: run 36" && ! says /gone'
dynamic "$(robot_run 37 failure "npm_and_yarn in /b/c for left-pad - Update #5" 2)"
rm "$W/cp/updates-thread"
red look
yes "a failed security run stays one, and without a builder on record it goes to the chief" '[ "$(sends)" = 1 ] && says "chief-1 - | package updates from Dependabot that need a repair" && says "npm_and_yarn in /b/c for left-pad: run 37"'
echo updates-1 > "$W/cp/updates-thread"
mv "$PULLS" "$W/pulls"
issues "$(issue 41 "beside it")"
red look
yes "a failed read of the changes is an error, keeps the memory and holds up no other line" '[ "$rc" = 1 ] && [ "$(sends)" = 1 ] && says "new issue #41" && [ "$(state ".robots | length")" = 3 ]'
mv "$W/pulls" "$PULLS"
checks 21 lint=running
alerts "$(alert 7 left-pad)"
red look
yes "a security fault is one line at once, while the changes are still being checked" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && says "security: high fault in left-pad (core/go.mod), fixed in 2.0; Dependabot alert 7"'
red look
yes "and no second one for the same fault" '[ "$(sends)" = 0 ]'
rm "$ALERTS"
red look
yes "a failed read of the alerts is an error and forgets nothing" '[ "$rc" = 1 ] && [ "$(sends)" = 0 ] && [ "$(state ".alerts[0]")" = 7 ]'

echo "# updates of skills that wait"
fresh
echo updates-1 > "$W/cp/updates-thread"
pulls "$(proposed 51 1)" "$(proposed 52 9 chore/phase-program)"
proposals "$(proposal_run success 1)" "$(proposal_run failure 3)"
red look
yes "a proposal of yesterday and another robot's change give no warning" '[ "$rc" = 0 ] && [ -z "$sent" ]'
pulls "$(proposed 51 3)"
red look
yes "a proposal that waits for more than two days is told to the builder of the updates" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && [ "$(faults)" = 1 ] && says "#51 waits for its reader since"'
red look
yes "and only once" '[ "$rc" = 0 ] && [ -z "$sent" ]'
proposals "$(proposal_run failure 1)" "$(proposal_run success 3)"
red look
yes "a nightly run without success for two days is told, without the proposal a second time" '[ "$(faults)" = 1 ] && says "has not succeeded for two days" && ! says "#51"'
fresh
proposals "$(proposal_run success 3)"
red look
yes "so is one that does not start any more" '[ "$(faults)" = 1 ] && says "has not succeeded for two days"'
fresh
proposals "$(proposal_run failure 1)"
red look
yes "a first run that failed yesterday is not two days old" '[ "$rc" = 0 ] && [ -z "$sent" ]'

echo "# old chief-kit/red-main.sh forwards to scripts/handover/red-main.sh"
fresh
SCRIPT="$HERE/red-main.sh" red look
yes "old chief-kit/red-main.sh runs look through the forwarder" '[ "$rc" = 0 ] && [ "$(wc -l < "$W/gh/calls" | tr -d " ")" = 11 ]'
mkdir -p "$W/fwd/chief-kit"
cp "$HERE/red-main.sh" "$W/fwd/chief-kit/red-main.sh"
printf '%s\n' 'printf "here=%s|forwarded:%s" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" "$#"; printf "|%s" "$@"; exit 7' > "$W/fwd/red-main.sh"
# shellcheck disable=SC2034
fwd_real="$(cd -P "$W/fwd" && pwd -P)"
out="$(bash "$W/fwd/chief-kit/red-main.sh" a 'b c' 2>&1)"; rc=$?
yes "chief-kit/red-main.sh forwards arguments and exit to ../red-main.sh" '[ "$rc" = 7 ] && [ "$out" = "here=$fwd_real|forwarded:2|a|b c" ]'
ln -s "$W/fwd/chief-kit" "$W/kit-link"
out="$(bash "$W/kit-link/red-main.sh" a 'b c' 2>&1)"; rc=$?
yes "chief-kit/red-main.sh resolves ../red-main.sh physically through a symlinked chief-kit" '[ "$rc" = 7 ] && [ "$out" = "here=$fwd_real|forwarded:2|a|b c" ]'

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed." >&2; exit 1; }
echo "all cases passed"
