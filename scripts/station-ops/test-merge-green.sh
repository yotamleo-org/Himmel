#!/usr/bin/env bash
# Promise: the merge service merges a handed-in change only at the noted version, with every check green and the lines its files need; else it hands it back once, and it says once when it stands still.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
T="$(mktemp -d "${TMPDIR:?}/merge-green.XXXXXX")" && T="$(cd "$T" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1: $2"; fails=$((fails + 1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "[$2] is not [$3]"; fi; }
there() { if [ -e "$2" ]; then ok "$1"; else bad "$1" "no $2"; fi; }
gone() { if [ ! -e "$2" ]; then ok "$1"; else bad "$1" "$2 is there"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "[$2] lacks [$3]" ;; esac; }

export HOME="$T/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
ORIGIN="$T/github.com/o/r.git" W="$T/main" Q="$HOME/.himmel/state/merge-green" INBOX="$HOME/.himmel/state/chief-inbox.tsv"
mkdir -p "$HOME/.himmel/state/cp" "$T/bin" "$T/gh" "$W/scripts/station-ops/units" "$W/scripts/ci" "$W/core/internal/guards" "$W/hooks"
S="$W/scripts/station-ops/merge-green.sh"
cp "$HERE/merge-green.sh" "$S" && cp "$HERE"/units/himmel-merge-green.* "$W/scripts/station-ops/units/" || exit 1

cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
# Answers from $GH_DIR with the real jq expression of the caller; a missing file is a GitHub that does not answer.
all="$*" jq=. n="$3"
while [ $# -gt 0 ]; do [ "$1" != --jq ] || jq="$2"; shift; done
[ ! -f "$GH_DIR/during" ] || [[ $all != "$(cat "$GH_DIR/during-what") "* ]] || bash "$GH_DIR/during"
give() { [ -f "$GH_DIR/$1" ] && jq -r "$jq" "$GH_DIR/$1"; }
case "$all" in
    "pr view "*) give "view.$n" ;;
    *enqueuePullRequest*) echo "$all" >> "$GH_DIR/line"; [ ! -f "$GH_DIR/line-no" ] || { cat "$GH_DIR/line-no" >&2; exit 1; }
        echo '{"data":{"enqueuePullRequest":{"mergeQueueEntry":{"enqueuedAt":"2027-01-02T10:00:00Z"}}}}' | jq -r "$jq" ;;
    *dequeuePullRequest*) [ ! -f "$GH_DIR/stuck" ] || exit 1; echo out >> "$GH_DIR/line" ;;
    *isInMergeQueue*) give look ;;
    *"mergeQueue(branch:"*) give queue ;;
    *"runs?event=merge_group"*) give runs ;;
    *runs/55/jobs*) give jobs ;;
    *statusCheckRollup*) echo "$all" > "$GH_DIR/asked"
        [ -f "$GH_DIR/checks.7" ] && jq '{data: {repository: {object: {statusCheckRollup: {contexts: {nodes: [.[] | if .bucket then {name, status: (if .bucket == "pending" then "IN_PROGRESS" else "COMPLETED" end), conclusion: {pass: "SUCCESS", fail: "FAILURE", cancel: "CANCELLED", skipping: "SKIPPED"}[.bucket]} else . end]}}}}}}' "$GH_DIR/checks.7" | jq -r "$jq" ;;
    "pr merge "*) echo "$all" >> "$GH_DIR/merged"; [ ! -f "$GH_DIR/no.$n" ] || { cat "$GH_DIR/no.$n" >&2; exit 1; } ;;
    *merge-async*) echo "$all" >> "$GH_DIR/merged" ;;
    *ci-trust-paths.txt*) cat "$GH_DIR/trust" ;;
    *compare/main...*) echo "$all" > "$GH_DIR/asked-files"; [ -f "$GH_DIR/files.7" ] && jq '{files: .}' "$GH_DIR/files.7" | jq -r "$jq" ;;
    *) echo "unexpected: $all" >&2; exit 91 ;;
esac
GH
cat > "$W/scripts/station-ops/whose-red.py" <<'PY'
import os, sys
print("whose", *sys.argv[1:])
open(os.environ["GH_DIR"] + "/whose", "a").write(" ".join(sys.argv[1:]) + "\n")
PY
cat > "$T/bin/systemctl" <<'CTL'
#!/usr/bin/env bash
echo "systemctl $*" >> "$GH_DIR/calls"
CTL
cat > "$T/bin/node" <<'NODE'
#!/usr/bin/env bash
echo "$*" > "$GH_DIR/asked-points"
cat "$GH_DIR/points" 2>/dev/null
exit "$(cat "$GH_DIR/points-rc" 2>/dev/null || echo 0)"
NODE
cat > "$T/bin/loginctl" <<'CTL'
#!/usr/bin/env bash
cat "$GH_DIR/linger"
CTL
printf '#!/usr/bin/env bash\necho Linux\n' > "$T/bin/uname"
chmod +x "$T/bin/"*
export GH_DIR="$T/gh" PATH="$T/bin:$PATH"

git init -q --bare -b main "$ORIGIN" && git init -q -b main "$W" || exit 1
g() { git -C "$W" "$@"; }
g remote add origin "$ORIGIN"
printf '# protected\n\n^hooks/\n' > "$W/scripts/ci/ci-trust-paths.txt"
echo one > "$W/hooks/a.sh"; echo one > "$W/app.txt"
g add hooks app.txt
sums() { printf '%s %s hooks/a.sh\n' "$(sha256sum < "$W/hooks/a.sh" | cut -d' ' -f1)" "$(g hash-object "$W/hooks/a.sh")" > "$W/core/internal/guards/ported.sha256"; }
sums; g add -A && g commit -qm base && g push -q origin main
cp "$W/scripts/ci/ci-trust-paths.txt" "$T/gh/trust"

H=1111111111111111111111111111111111111111
N=2222222222222222222222222222222222222222
LINES=$'reader m1: none\njudge m2: none'
GREEN='[{"name":"tests","bucket":"pass"},{"name":"lint","bucket":"pass"},{"name":"docs","bucket":"skipping"}]'
view() { printf '{"state":"%s","headRefOid":"%s","mergeable":"%s","baseRefName":"%s","reviewDecision":"%s"}\n' "${1:-OPEN}" "${2:-$H}" "${3:-MERGEABLE}" "${4:-main}" "${5:-}" > "$T/gh/view.7"; }
fresh() {
    rm -rf "$Q" "$INBOX" "$T/gh/merged" "$T/gh/no.7" "$T/gh/during" "$T/gh/line" "$T/gh/line-no" "$T/gh/stuck" "$T/gh/runs" "$HOME/.himmel/state/cp/off.pr-7"
    rm -f "$T/gh/points" "$T/gh/points-rc"
    mkdir -p "$Q"; : > "$Q/holds"; : > "$T/gh/merged"
    printf '%s\n%s\n' "$H" "$LINES" > "$Q/7"
    echo '{"data":{"repository":{"mergeQueue":null}}}' > "$T/gh/queue"
    view; echo "$GREEN" > "$T/gh/checks.7"; echo '[{"filename":"app.txt"}]' > "$T/gh/files.7"
}
stays() { there "$1: stays handed in" "$Q/7"; gone "$1: nothing said" "$INBOX"; }
round() { out="$(bash "$S" run 2>&1)"; rc=$?; }
merges() { round; is "$1: merges at the noted version" "$(cat "$T/gh/merged")" "pr merge 7 --repo o/r --squash --match-head-commit $H"; }
comes_back() {
    round; round
    is "$1: nothing merged" "$(cat "$T/gh/merged")" ""
    is "$1: told once" "$(grep -c . "$INBOX" 2>/dev/null)" 1
    has "$1: the reason" "$(cat "$INBOX" 2>/dev/null)" "$2"
    is "$1: a note, the chief is not woken" "$(grep -c CHIEF "$INBOX")" 0
    there "$1: lies in back" "$Q/back/7"
    gone "$1: no longer handed in" "$Q/7"
}
waits() {
    round
    is "$1: nothing merged" "$(cat "$T/gh/merged")" ""
    stays "$1"
    is "$1: the round's code" "$rc" "${2:-0}"
}

fresh; merges "green"
stays "green, until GitHub says merged"
has "the checks are read by the noted version itself, all pages" "$(cat "$T/gh/asked")" "--paginate -f o=o -f r=r -f h=$H "
has "the changed files too" "$(cat "$T/gh/asked-files")" "compare/main...$H "
is "CodeRabbit's points are asked for at the noted version" "$(cat "$T/gh/asked-points")" "$W/scripts/station-ops/../cr/coderabbit-green.mjs open 7 $H"
fresh; echo 1 > "$T/gh/points-rc"; printf 'point 2 (minor)\tread p.md\ncomment https://x/1\n' > "$T/gh/points"; comes_back "an open point of CodeRabbit" "neither repaired nor answered: point 2 (minor) read p.md; comment https://x/1"
fresh; echo 1 > "$T/gh/points-rc"; waits "CodeRabbit's program broke" 75
fresh; echo 2 > "$T/gh/points-rc"; waits "CodeRabbit's points cannot be read" 75
run_of() { printf '{"name":"tests","status":"COMPLETED","conclusion":"%s","startedAt":"2027-01-02T10:0%s:00Z","checkSuite":{"workflowRun":{"event":"%s","workflow":{"name":"CI"}}}}' "$1" "$2" "${3:-push}"; }
LINT='{"name":"lint","bucket":"pass"}'
fresh; echo "[$(run_of SUCCESS 5),$(run_of FAILURE 1),$LINT]" > "$T/gh/checks.7"; merges "red once, green when it ran again"
fresh; echo "[$(run_of FAILURE 5),$(run_of SUCCESS 1),$LINT]" > "$T/gh/checks.7"; comes_back "green once, red when it ran again" "1 checks are red"
fresh; echo "[$(run_of FAILURE 5),$(run_of SUCCESS 5),$LINT]" > "$T/gh/checks.7"; comes_back "green and red in the same second" "1 checks are red"
fresh; echo "[$(run_of SUCCESS 5),$(run_of FAILURE 1 merge_group),$LINT]" > "$T/gh/checks.7"; comes_back "two checks of one name from two starts" "1 checks are red"
fresh; echo "[$(run_of SUCCESS 5),$LINT,{\"context\":\"x\",\"state\":\"ERROR\",\"createdAt\":\"2027-01-02T10:00:00Z\"}]" > "$T/gh/checks.7"; comes_back "a red word of another service" "1 checks are red"
fresh; echo "[$(run_of SUCCESS 1),$(run_of "" 1 | jq -c '.status = "QUEUED" | .startedAt = null'),$LINT]" > "$T/gh/checks.7"; waits "asked to run again, not started yet"
fresh; rm "$T/gh/checks.7"; waits "the checks cannot be read" 75
view MERGED; round; there "merged: lies in done" "$Q/done/7"
fresh; echo 'guard reader m3: none' >> "$Q/7"; echo '[{"filename":"hooks/a.sh"}]' > "$T/gh/files.7"; merges "protected file with a guard reader"
fresh; echo 7 > "$Q/only"; merges "on the only list"

fresh; printf '%s\njudge m2: none\n' "$H" > "$Q/7"; comes_back "no reader" "'reader <model>: none'"
fresh; printf '%s\nreader m1: none\n' "$H" > "$Q/7"; comes_back "no judge" "'judge <model>: none'"
fresh; printf '%s\nreader m1: 2 findings\njudge m2: none\n' "$H" > "$Q/7"; comes_back "a reader with findings" "'reader <model>: none'"
fresh; printf '%s\n%s\n' "${H%1}" "$LINES" > "$Q/7"; comes_back "a short version" "full version"
fresh; echo 7 > "$Q/holds"; comes_back "on the hold list" "hold list"
fresh; : > "$HOME/.himmel/state/cp/off.pr-7"; comes_back "switched off by number" "hold list"
fresh; view OPEN "$N"; comes_back "a new version" "new version $N"
fresh; view OPEN "$H" MERGEABLE other; comes_back "another base" "not to main"
fresh; view OPEN "$H" MERGEABLE main CHANGES_REQUESTED; comes_back "a review asks for changes" "asks for changes"
fresh; view OPEN "$H" CONFLICTING; comes_back "a clash" "clashes with main"
fresh; view CLOSED; comes_back "closed" "is closed"
fresh; echo '[{"name":"tests","bucket":"pass"},{"name":"lint","bucket":"pass"},{"name":"x","bucket":"fail"},{"name":"y","bucket":"cancel"}]' > "$T/gh/checks.7"; comes_back "red checks" "2 checks are red"
fresh; echo '[{"name":"tests","bucket":"pass"}]' > "$T/gh/checks.7"; comes_back "no lint job" "older than the lint job"
fresh; echo '[{"filename":"hooks/a.sh"}]' > "$T/gh/files.7"; comes_back "protected file" "protected file hooks/a.sh"
fresh; echo '[{"filename":"b.sh","previous_filename":"hooks/a.sh"}]' > "$T/gh/files.7"; comes_back "protected file moved away" "protected file hooks/a.sh"
fresh; jq -n '[range(300) | {filename: "f\(.)"}]' > "$T/gh/files.7"; comes_back "as many files as GitHub lists at most" "more files than GitHub lists"
fresh; echo 'GraphQL: no rights' > "$T/gh/no.7"; round; has "refused by GitHub: told" "$(cat "$INBOX")" "GitHub refused: GraphQL: no rights"

during() { echo "$1" > "$T/gh/during-what"; cat > "$T/gh/during"; }
fresh; view OPEN "$N"; during "pr view" <<< "printf '%s\n%s\n' $N '$LINES' > '$Q/7'"; round
stays "handed in again during the round"; is "handed in again during the round: the new version lies there" "$(head -n 1 "$Q/7")" "$N"
rm "$T/gh/during"; round; has "and the next round merges it" "$(cat "$T/gh/merged")" "--match-head-commit $N"
fresh; view MERGED; during "pr view" <<< "printf '%s\n%s\n' $N '$LINES' > '$Q/7'"; round; stays "handed in again, the old version is merged"
fresh; during "api graphql" <<< "echo 7 > '$Q/holds'"; comes_back "a hold set during the round" "hold list"

fresh; echo '[{"name":"tests","bucket":"pass"},{"name":"lint","bucket":"pending"},{"name":"x","bucket":"fail"}]' > "$T/gh/checks.7"; waits "a check still runs"
fresh; echo '[{"name":"lint","bucket":"pass"}]' > "$T/gh/checks.7"; waits "no test result yet"
fresh; echo 8 > "$Q/only"; waits "another one is on the only list"
fresh; rm "$T/gh/view.7"; waits "GitHub does not answer" 75
fresh; rm "$T/gh/files.7"; waits "the files cannot be read" 75
fresh; echo '[]' > "$T/gh/files.7"; waits "an empty list of files" 75
fresh; echo '# empty' > "$T/gh/trust"; waits "an empty list of protected paths" 75
cp "$W/scripts/ci/ci-trust-paths.txt" "$T/gh/trust"
fresh; rm "$Q/holds"; waits "no hold list" 1
fresh; echo 'X is not mergeable: the base branch policy' > "$T/gh/no.7"; round; stays "not mergeable yet"
fresh; echo 'GraphQL: API rate limit exceeded' > "$T/gh/no.7"; round; stays "GitHub's rate limit"
fresh; echo 'this is part of a stack' > "$T/gh/no.7"; round
has "a stack: asked the other way at the noted version" "$(cat "$T/gh/merged")" "merge-async -f merge_method=squash -f sha=$H"

look() { printf '{"data":{"repository":{"pullRequest":{"id":"PR_7","isInMergeQueue":%s,"timelineItems":{"nodes":[%s]}}}}}\n' "$1" "${2:+{\"createdAt\":\"$2\",\"reason\":\"$3\"\}}" > "$T/gh/look"; }
line() { cat "$T/gh/line" 2>/dev/null; }
waited() { [ ! -e "$Q/7" ] && bash "$S" wait 7; }
inline() { fresh; : > "$Q/github-queue"; look false; round; look "${1:-true}" "${2:-}" "${3:-}"; : > "$T/gh/line"; }
fresh; : > "$Q/github-queue"; look false; round
has "GitHub's queue on: put in at the noted version" "$(line)" "-f i=PR_7 -f h=$H "
is "GitHub's queue on: not merged by this program" "$(cat "$T/gh/merged")" ""
stays "in the queue"
look true; : > "$T/gh/line"; round; is "in the queue: not put in again" "$(line)" ""
inline false; round; is "out of the queue without a word yet: not put in again" "$(line)" ""; stays "out of the queue without a word yet"
inline; view MERGED; round; there "merged by the queue: lies in done" "$Q/done/7"; gone "merged by the queue: the mark is gone" "$Q/queued/7"
inline false 2027-01-02T10:05:00Z failed_checks
echo '{"workflow_runs":[{"id":54,"html_url":"u54","head_branch":"gh-readonly-queue/main/pr-70-abc","created_at":"2027-01-02T10:02:00Z"},{"id":55,"html_url":"u55","head_branch":"gh-readonly-queue/main/pr-7-abc","created_at":"2027-01-02T10:01:00Z"}]}' > "$T/gh/runs"
echo '{"jobs":[{"name":"lint","conclusion":"success"},{"name":"tests 3/5","conclusion":"failure"}]}' > "$T/gh/jobs"
comes_back "put out by red checks" "failed together with main in GitHub's queue: tests 3/5, see u55"
has "put out by red checks: the builder's wait says why" "$(waited)" "7 came back: failed together with main in GitHub's queue: tests 3/5, see u55"
inline false 2027-01-02T10:05:00Z failed_checks; comes_back "put out, the run cannot be found" "failed together with main in GitHub's queue"
inline false 2027-01-02T10:05:00Z failed_checks
echo '{"workflow_runs":[{"id":55,"html_url":"u55","head_branch":"gh-readonly-queue/main/pr-7-old","created_at":"2027-01-01T10:00:00Z"}]}' > "$T/gh/runs"
round; is "put out, only the run of an earlier time in the queue is there: no wrong names" "$(tail -n 1 "$Q/back/7")" "back: failed together with main in GitHub's queue"
inline false 2027-01-02T10:05:00Z merged; round; stays "merged by the queue during the round"
inline false 2027-01-02T10:05:00Z merge_conflict; comes_back "put out by a clash" "join main"
inline false 2027-01-02T10:05:00Z manual; comes_back "put out by hand" "put it out: manual"
inline false 2027-01-02T09:00:00Z failed_checks; round; stays "an older word about the queue"
fresh; : > "$Q/github-queue"; look false 2027-01-02T09:00:00Z failed_checks; round; has "put out before and handed in again: goes in" "$(line)" "-f i=PR_7"
inline; echo 7 > "$Q/holds"; comes_back "a hold in the queue" "hold list"; is "a hold in the queue: taken out" "$(line)" "out"
inline; echo 7 > "$Q/holds"; : > "$T/gh/stuck"; round; stays "a hold that could not take it out"; is "a hold that could not take it out: the round's code" "$rc" 75
fresh; : > "$Q/github-queue"; look false; echo '[{"name":"tests","bucket":"pass"}]' > "$T/gh/checks.7"; round; has "no lint job: the queue runs it, no join" "$(line)" "-f i=PR_7"
fresh; : > "$Q/github-queue"; look false; echo 'GraphQL: no rights' > "$T/gh/line-no"; comes_back "refused by the queue" "queue refused: GraphQL: no rights"
fresh; : > "$Q/github-queue"; look true; mv "$T/gh/look" "$T/gh/later"; look false; echo 'connection reset' > "$T/gh/line-no"; during "api graphql -f i=PR_7 -f h=$H" <<< "mv '$T/gh/later' '$T/gh/look'"
comes_back "put in, but the answer was lost" "queue refused: connection reset"; is "put in, but the answer was lost: taken out" "$(tail -n 1 "$T/gh/line")" "out"
fresh; : > "$Q/github-queue"; look true; round; is "in the queue by another hand: not put in again" "$(line)" ""; stays "in the queue by another hand"
echo 7 > "$Q/holds"; comes_back "a hold, in the queue by another hand" "hold list"; is "a hold, in the queue by another hand: taken out" "$(line)" "out"
fresh; : > "$Q/github-queue"; look false; echo 'Pull request is not mergeable' > "$T/gh/line-no"; round; stays "not mergeable yet, with the queue"
fresh; : > "$Q/github-queue"; look false; echo 'API rate limit exceeded' > "$T/gh/line-no"; round; stays "GitHub's rate limit, with the queue"
fresh; : > "$Q/github-queue"; rm "$T/gh/look"; waits "the queue does not answer" 75
inline; mv "$T/gh/look" "$T/gh/later"; during "api -H" <<< "mv '$T/gh/later' '$T/gh/look'"; round
is "the queue is silent for a moment: not put in again" "$(line)" ""; is "the queue is silent for a moment: the round's code" "$rc" 75
inline; echo '[{"name":"tests","bucket":"pass"},{"name":"lint","bucket":"pass"},{"name":"x","bucket":"fail"}]' > "$T/gh/checks.7"; comes_back "a check turns red in the queue" "1 checks are red"; is "a check turns red in the queue: taken out" "$(line)" "out"
inline; echo '[{"name":"tests","bucket":"pass"},{"name":"y","bucket":"pending"},{"name":"x","bucket":"fail"}]' > "$T/gh/checks.7"; comes_back "red in the queue while another check still runs" "1 checks are red"
fresh; echo '{"data":{"repository":{"mergeQueue":{"id":"MQ_1"}}}}' > "$T/gh/queue"; comes_back "main has a queue and the switch is off" "switch for it is off"
fresh; rm "$T/gh/queue"; waits "nobody says whether main has a queue" 75
fresh; : > "$T/gh/queue"; waits "an empty answer whether main has a queue" 75
fresh; look false; merges "without the switch"; is "without the switch: the queue is not asked" "$(line)" ""
fresh; view MERGED; round; has "the builder's wait: on main" "$(waited)" "7 is on main"
A="$HOME/.himmel/state/whose-red/answers/7.json"
mkdir -p "${A%/*}"
fresh; : > "$T/gh/whose"; echo "[$(run_of FAILURE 5),$LINT]" > "$T/gh/checks.7"; round
is "each round ends with the question whose red it is" "$(cat "$T/gh/whose")" round
echo "{\"head\": \"$H\", \"waits\": false}" > "$A"
has "red and its own: the builder's wait says whose" "$(waited)" "whose say 7"
echo "{\"head\": \"$H\", \"waits\": true}" > "$A"
mkdir -p "$T/slow"
cat > "$T/slow/sleep" <<'NAP'
#!/usr/bin/env bash
echo x >> "$GH_DIR/slept"
exec /bin/sleep 0.05
NAP
chmod +x "$T/slow/sleep"
waiting() { : > "$T/waited"; : > "$T/gh/slept"; PATH="$T/slow:$PATH" bash "$S" wait 7 > "$T/waited" & }
looked() { local upto=$(($(grep -c . "$T/gh/slept") + $1)); until [ "$(grep -c . "$T/gh/slept")" -ge "$upto" ] || [ -s "$T/waited" ]; do sleep 0.1; done; }
waiting
looked 2
is "red only through main: the builder goes on waiting" "$(cat "$T/waited")" ""
mv "$Q/back/7" "$Q/done/7"; wait
has "until it is on main" "$(cat "$T/waited")" "7 is on main"
rm "$A"
back7() { printf '%s\n%s\nback: 1 checks are red\n' "$H" "$LINES" > "$Q/back/7"; }
fresh; mkdir -p "$Q/back"; mv "$Q/7" "$Q/note"; back7
waiting
looked 40
mv "$Q/note" "$Q/7"; rm "$Q/back/7"; looked 2
back7; rm "$Q/7"; looked 40
is "back a second time: the wait for an answer starts anew" "$(cat "$T/waited")" ""
echo "{\"head\": \"$H\", \"waits\": false}" > "$A"; wait
has "and it gives the answer" "$(cat "$T/waited")" "whose say 7"
rm "$A"
fresh; (MERGE_GREEN_LOOK=1 bash "$S" wait 7 > "$T/waited") & view CLOSED; round; rm -f "$Q/7"; wait; has "the builder's wait ends when it comes back" "$(cat "$T/waited")" "7 came back: is closed"

ended() { SERVICE_RESULT="$1" EXIT_STATUS="$2" bash "$S" ended; }
said() { grep -c . "$INBOX" 2>/dev/null; }
fresh; ended timeout TERM; ended timeout TERM
is "a failed round is told once" "$(said)" 1
is "a failed round wakes the chief" "$(cut -f4 "$INBOX" | cut -d' ' -f1,2)" "CHIEF: merge-green:"
ended success 0; ended exit-code 1; is "and again after a good round between" "$(said)" 2
fresh; ended success 0; ended exit-code 75; is "GitHub silent for a moment: nothing said" "$(said)" ""
touch -t 202001010000 "$Q/last-round"; ended exit-code 75; ended exit-code 75; is "GitHub silent for over 15 minutes: told once" "$(said)" 1

change() { g checkout -qB "pr$1" main && echo "$3" > "$W/$2" && { [ -z "${4:-}" ] || sums; } && g add -A && g commit -qm "$1" && g push -qf origin "HEAD:refs/pull/$1/head" && V="$(g rev-parse HEAD)" && g checkout -q main; }
add() { out="$(bash "$S" add "$@" 2>&1)"; rc=$?; }
refused() { is "add, $1: refused" "$rc" 1; has "add, $1: the reason" "$out" "$2"; gone "add, $1: no note" "$Q/$3"; }
fresh; mkdir -p "$Q/back"; : > "$Q/back/21"
change 21 app.txt two; add 21 "$V" m1 m2
is "add: the note" "$(cat "$Q/21")" "$V"$'\n'"$LINES"
gone "add: no longer in back" "$Q/back/21"
mkdir -p "$Q/queued"; echo "$V 2027-01-02T10:00:00Z" > "$Q/queued/21"; add 21 "$V" m1 m2
there "add, a change that is in GitHub's queue: the mark stays, so a hold can take it out" "$Q/queued/21"
REV="$HOME/.himmel/state/reviews"; mkdir -p "$REV"
fresh; add 21 "$V"; refused "no names and no record" "no record of its reviewers" 21
printf 'reader\tm0\tnone\nreader\tm1\tnone; round 2\n' > "$REV/$V"; add 21 "$V"; refused "no judge in the record" "reader or judge is missing" 21
printf 'judge\tm2\tnone\n' >> "$REV/$V"; add 21 "$V"
is "add: the names come from the record, the newest of each" "$(cat "$Q/21")" "$V"$'\n'"$LINES"
add 21 "$H" m1 m2; has "add, another version: the reason" "$out" "its version is $V"
change 22 hooks/a.sh two sums; add 22 "$V" m1 m2; refused "protected file" "hooks/a.sh needs a guard reader" 22
add 22 "$V" m1 m2 m3; has "add, with a guard reader: the line" "$(cat "$Q/22")" "guard reader m3: none"
change 23 hooks/a.sh three; add 23 "$V" m1 m2 m3; refused "worse sums" "worse than main's: hooks/a.sh" 23
g checkout -q main; echo old > "$W/hooks/b.sh"; echo new > "$W/hooks/c.sh"
sum_of() { printf '%s %s %s\n' "$(sha256sum < "$W/$1" | cut -d' ' -f1)" "$(g hash-object "$W/$1")" "$1"; }
{ sum_of hooks/a.sh; sum_of hooks/b.sh; sum_of hooks/c.sh; } > "$W/core/internal/guards/ported.sha256"
echo older > "$W/hooks/b.sh"; g add -A; g commit -qm "b.sh is wrong on main"; g push -q origin main
change 25 app.txt five; add 25 "$V" m1 m2 m3; is "add, a file that is wrong on main too: taken" "$rc" 0
g checkout -qB pr26 main; echo old > "$W/hooks/b.sh"; echo newer > "$W/hooks/c.sh"; g commit -qam pr26; g push -qf origin "HEAD:refs/pull/26/head"; V="$(g rev-parse HEAD)"; g checkout -q main
add 26 "$V" m1 m2 m3; refused "one sum repaired and another one broken" "worse than main's: hooks/c.sh" 26
g checkout -qB pr27 main; g rm -q core/internal/guards/ported.sha256; g commit -qm pr27; g push -qf origin "HEAD:refs/pull/27/head"; V="$(g rev-parse HEAD)"; g checkout -q main
add 27 "$V" m1 m2 m3; refused "no list of sums" "ported.sha256 cannot be read" 27
g checkout -q main; sum_of hooks/b.sh >> "$W/core/internal/guards/ported.sha256"; g commit -qam "b.sh: one sum is right, the other one wrong"; g push -q origin main
change 28 hooks/b.sh broken; add 28 "$V" m1 m2 m3; refused "a file with one wrong sum on main, now both" "worse than main's: hooks/b.sh" 28
change 24 app.txt four; echo five > "$W/app.txt"; g commit -qam later; g push -q origin main
add 24 "$V" m1 m2; refused "a clash" "clashes with main" 24

U="$HOME/.config/systemd/user"
g worktree add -q --detach "$T/side" main
echo no > "$T/gh/linger"; rm -rf "$Q"
out="$(bash "$T/side/scripts/station-ops/merge-green.sh" arm 2>&1)"; rc=$?
is "arm: done" "$rc" 0
has "arm: runs the main checkout's program, also from a worktree" "$(cat "$U/himmel-merge-green.service")" "ExecStart=/usr/bin/env bash $W/scripts/station-ops/merge-green.sh run"
has "arm: each round is followed by its report" "$(cat "$U/himmel-merge-green.service")" "ExecStopPost=/usr/bin/env bash $W/scripts/station-ops/merge-green.sh ended"
has "arm: the timer starts with the computer" "$(cat "$U/himmel-merge-green.timer")" "WantedBy=timers.target"
has "arm: the timer is on for good" "$(cat "$T/gh/calls")" "systemctl --user enable --now himmel-merge-green.timer"
has "arm: says that it waits for a sign-in" "$out" "loginctl enable-linger"
has "arm: says that the hold list is missing" "$out" "write the hold list"
out="$(bash "$S" disarm 2>&1)"
gone "disarm: the service file is gone" "$U/himmel-merge-green.service"
gone "disarm: the timer file is gone" "$U/himmel-merge-green.timer"

[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
