#!/usr/bin/env bash
# Promise: a red change is called "not yours" only when main or another change failed with the same lines and main has not passed in between; it is joined with main only after the repair, and nothing is merged or taken back.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
T="$(mktemp -d "${TMPDIR:?}/whose-red.XXXXXX")" && T="$(cd "$T" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1: $2"; fails=$((fails + 1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "[$2] is not [$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "[$2] lacks [$3]" ;; esac; }

export HOME="$T/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
W="$T/main" ORIGIN="$T/o/r.git" GH_DIR="$T/gh" STATE="$HOME/.himmel/state"
export W ORIGIN GH_DIR PATH="$T/bin:$PATH"
mkdir -p "$HOME" "$T/bin" "$GH_DIR/logs" "$W/scripts/station-ops"
cp "$HERE/whose-red.py" "$W/scripts/station-ops/" || exit 1
cat > "$W/scripts/station-ops/merge-green.sh" <<'ADD'
#!/usr/bin/env bash
echo "$*" >> "$GH_DIR/added"
ADD

cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
all="$*" filter=.
while [ $# -gt 0 ]; do [ "$1" != --jq ] || filter="$2"; shift; done
echo "$all" >> "$GH_DIR/asked"
case "$all" in
    *workflows/pr.yml/runs*) jq -s '{workflow_runs: .}' "$GH_DIR/pr.yml" | jq -r "$filter" ;;
    *workflows/ci.yml/runs*) jq -s '{workflow_runs: .}' "$GH_DIR/ci.yml" | jq -r "$filter" ;;
    */logs) id="${all#*runs/}"; cat "$GH_DIR/logs/${id%%/*}.zip" ;;
    */jobs*) id="${all#*runs/}"; jq -r "$filter" "$GH_DIR/logs/${id%%/*}.jobs" ;;
    "pr view "*) cat "$GH_DIR/view" ;;
    *update-branch*) bash "$GH_DIR/update" ;;
    *pulls/*) cat "$GH_DIR/new-head" ;;
    *compare/*) grep -qF "${all#*compare/}" "$GH_DIR/stacked" && echo beef || cat "$GH_DIR/on-main" ;;
    *) echo "unexpected: $all" >&2; exit 91 ;;
esac
GH
chmod +x "$T/bin/gh"

git init -q --bare -b main "$ORIGIN" && git init -q -b main "$W" || exit 1
g() { git -C "$W" "$@"; }
g remote add origin "$ORIGIN"
sha=()
merge() { echo "$1" > "$W/f$1"; g add -A; g commit -qm "feat: change (#$1)"; sha[$1]="$(g rev-parse HEAD)"; g push -q origin main; }
for n in 1 2 3 4 5; do merge "$n"; done

: > "$GH_DIR/pr.yml"
: > "$GH_DIR/ci.yml"
echo "${sha[1]}" > "$GH_DIR/on-main"
printf '%040d...%040d --jq .merge_base_commit.sha\n' 63 64 64 63 > "$GH_DIR/stacked"
view() { jq -n --arg h "$2" --arg other "$1" '{state: "OPEN", headRefOid: $h, baseRefName: "main", mergeable: "MERGEABLE", statusCheckRollup: [{name: "tests 1_2", conclusion: "FAILURE"}, {name: "tests", conclusion: "FAILURE"}, {name: "docs", conclusion: $other}, {name: "docs", conclusion: "SUCCESS"}]}' > "$GH_DIR/view"; }
run() {
    local id="$1" change="$2" base="${sha[$3]}" conclusion="$4" log="$5" flow=pr.yml head
    head="$(printf '%040d' "$change")"
    [ "$change" != 0 ] || { flow=ci.yml; head="$base"; }
    jq -n --argjson i "$id" --arg h "$head" --arg c "$conclusion" '{id: $i, run_attempt: 1, conclusion: $c, head_sha: $h, event: "x", updated_at: "2027-01-02T00:00:\($i)Z"}' >> "$GH_DIR/$flow"
    { echo "From x refs/pull/$change/merge"; echo "HEAD is now at 1234567 Merge $head into $base"; printf '%s\n' "$log"; [ "$conclusion" = success ] || echo "home-canary: FAIL runner exited rc=1"; } | sed 's/^/2027-01-02T00:00:00.0000000Z /' > "$T/log"
    python3 -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z: z.write(sys.argv[2], "0_tests 1_2.txt")' "$GH_DIR/logs/$id.zip" "$T/log"
    jq -n --arg c "$conclusion" '{jobs: [{name: "tests 1_2", conclusion: $c}, {name: "tests", conclusion: $c}]}' > "$GH_DIR/logs/$id.jobs"
}
red() { printf '[FAIL] %s (rc=1, 3s)\n----- last 100 lines -----\n    ok 1\n    FAIL row %s\n           in %s\n    1 FAILED\n--------------------------' "$1" "$2" "$3"; }
green() { printf '[PASS] %s (3s)' "$1"; }
look() { out="$(python3 "$W/scripts/station-ops/whose-red.py" look 2>&1)"; rc=$?; }
says() { python3 "$W/scripts/station-ops/whose-red.py" say "$1" 2>&1; }

A=scripts/test-a.sh B=scripts/test-b.sh C=scripts/test-c.sh D=scripts/test-d.sh
made_up="$(printf '%040d' 52)"
view SUCCESS "$made_up"
run 10 50 2 success "$(green $A)"
run 11 51 4 failure "$(red $A L3 x.sh:62)"
look
is "the first look works" "$rc" 0
has "one change alone: its own" "$(says 51)" "yours to repair: $A"
has "no open break" "$out" " 0 open breaks"

run 12 52 5 failure "$(red $A L3 x.sh:62)"
run 13 53 5 failure "$(red $A L3 mine.sh:7)"
run 14 54 5 failure "$(red $A L3 x.sh:62)
$(red $B L9 own.sh:1)"
run 15 55 5 failure "$(red $A L3 x.sh:62)
[FAIL] $B (rc=1, 3s)"
run 28 65 5 failure "$(red $A L3 x.sh:62)
[NEVER-RAN] scripts/test-z.sh"
look
has "a run that was cut short beside main's failure: its own" "$(says 65)" "yours to repair: job tests 1_2"
has "a second change with the same lines: not yours" "$(says 52)" "not yours. main is broken"
has "the first one learns it too" "$(says 51)" "not yours. main is broken"
has "the merges since the last pass are named" "$(says 51)" "broken by one of: #3, #4"
has "other lines in the same test: its own" "$(says 53)" "yours to repair: $A"
has "one more red test of its own: its own" "$(says 54)" "yours to repair: $B"
has "a failure without lines: its own" "$(says 55)" "yours to repair: $B"
has "the open break is named" "$out" "main is broken: $A"
has "each suspect that Git can take out is named" "$out" "can be taken back without a conflict: #3, #4,"
view FAILURE "$made_up"
look
has "a red check of another workflow, beside a green one of the same name: its own" "$(says 52)" "yours to repair: check docs"
view SUCCESS "$made_up"

run 16 56 5 success "$(green $A)"
look
has "one pass alone, perhaps the repair itself, ends nothing" "$(says 52)" "not yours. main is broken"

run 33 67 5 success "$(green $A)"
run 34 68 5 success "$(green $A)"
look
has "two changes that carry the repair on the same main: still main's" "$(says 52)" "not yours. main is broken"

run 17 57 2 failure "$(red $C R1 same)"
run 18 0 3 success "$(green $C)"
run 19 58 4 failure "$(red $C R1 same)"
run 24 61 4 failure "[FAIL] $C (rc=1, 3s)
    FAIL - test-c.sh (25 failure(s))"
run 25 62 4 failure "[FAIL] $C (rc=1, 3s)
    FAIL - test-c.sh (25 failure(s))"
look
has "main passed between two equal failures: each its own" "$(says 58)" "yours to repair: $C"
has "a line that only counts makes no two failures equal" "$(says 62)" "yours to repair: $C"

run 26 63 2 failure "$(red scripts/test-e.sh S1 z)"
run 27 64 2 failure "$(red scripts/test-e.sh S1 z)"
look
has "two changes that stand on each other share the fault: their own" "$(says 63)" "yours to repair: scripts/test-e.sh"

F=scripts/test-f.sh
run 35 69 4 failure "$(red $F F1 q)"
run 36 70 4 failure "$(red $F F1 q)"
run 37 0 4 success "$(green $F)"
look
has "main itself passed on the very same main: each its own" "$(says 70)" "yours to repair: $F"

U=scripts/u.test.ts
run 30 0 3 failure "== $U
✗ u1 z
red: $U"
run 31 66 3 failure "== $U
✗ u1 z
red: $U"
run 32 0 4 failure "== $U"
look
has "a test that a cut run only started has not passed" "$(says 66)" "not yours. main is broken"

run 20 59 1 success "$(green $D)"
run 21 0 2 failure "$(red $D M1 y)"
run 22 60 2 failure "$(red $D M1 y)"
look
has "main's own full run is enough" "$(says 60)" "not yours"
has "a single suspect too" "$out" "can be taken back without a conflict: #2,"

g checkout -q -b change "${sha[4]}"
echo c > "$W/c"
g add -A
g commit -qm c
head="$(g rev-parse HEAD)"
g checkout -q main
g push -q origin "$head:refs/pull/52/head"
mkdir -p "$STATE/merge-green/back"
printf '%s\nguard reader the chief: none\njudge m2: none\nreader m1: none\nback: 2 checks are red\n' "$head" > "$STATE/merge-green/back/52"
: > "$STATE/merge-green/back/53"
join() {
    : > "$GH_DIR/added"
    : > "$GH_DIR/asked"
    jq --arg h "$head" '.head = $h' "$STATE/whose-red/answers/52.json" > "$T/a" && mv "$T/a" "$STATE/whose-red/answers/52.json"
    out="$(python3 "$W/scripts/station-ops/whose-red.py" join 2>&1)"
}
export head
cat > "$GH_DIR/update" <<'UP'
cd "$W" && git checkout -q --detach "$head" && git merge -q --no-edit origin/main || exit 1
[ ! -e "$GH_DIR/more" ] || { echo x > more; git add -A; git commit -q --amend --no-edit; }
new="$(git rev-parse HEAD)"
echo "$new" > "$GH_DIR/new-head"
git push -q origin "HEAD:refs/heads/joined-$$" && git -C "$ORIGIN" update-ref refs/pull/52/head "$new"
git checkout -q main
UP
view SUCCESS "$head"
join
is "main still broken: nothing is asked of GitHub" "$(cat "$GH_DIR/added" "$GH_DIR/asked")" ""

echo later >> "$W/f2"
merge 6
run 23 0 6 success "$(green $A)"
look
has "a suspect that later work stands on cannot be taken back" "$out" "cannot be taken back without a conflict: #2"
has "main passes again: repaired" "$(says 52)" "main is repaired"
view FAILURE "$head"
join
has "another red check: not joined" "$out" "has other open or red checks: docs"
is "and not handed in" "$(cat "$GH_DIR/added")" ""
view SUCCESS "$head"
touch "$STATE/merge-green/github-queue"
join
rm "$STATE/merge-green/github-queue"
is "with GitHub's own queue nothing is joined" "$(cat "$GH_DIR/asked")" ""
touch "$GH_DIR/more"
join
rm "$GH_DIR/more"
has "a join that holds something else is named" "$out" "no plain join with main"
is "and not handed in" "$(cat "$GH_DIR/added")" ""
join
is "a plain join is handed in with the same reviewers" "$(cat "$GH_DIR/added")" "add 52 $(cat "$GH_DIR/new-head") m1 m2 the chief"
case "$(cat "$GH_DIR/asked")" in *"pr merge"* | *"/merge "*) bad "nothing is merged" "$(cat "$GH_DIR/asked")" ;; *) ok "nothing is merged" ;; esac

[ "$fails" = 0 ] || { echo "$fails FAILED"; exit 1; }
echo "all good"
