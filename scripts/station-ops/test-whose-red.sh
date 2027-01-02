#!/usr/bin/env bash
# Promise: a red change is called "not yours" only when main or another change failed with the same lines and main has not passed in between; it is joined with main only after the repair, nothing is merged or taken back, and GitHub is asked only after a change came back, little and seldom.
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
    *checkRuns*) cat "$GH_DIR"/logs/*.jobs | jq -s --arg all "$all" '{data: {nodes: [.[] | select(.id as $i | $all | contains("ids[]=\($i)"))]}}' ;;
    *pullRequest\(*) grep -o 'p[0-9]*:pullRequest' <<< "$all" | cut -d: -f1 | jq -R . | jq -s --slurpfile v "$GH_DIR/view" '{data: {repository: (map({key: ., value: {headRefOid: $v[0].headRefOid, commits: {nodes: [{commit: {statusCheckRollup: {contexts: {pageInfo: {hasNextPage: false}, nodes: $v[0].statusCheckRollup}}}}]}}}) | from_entries)}}' ;;
    "pr view "*) cat "$GH_DIR/view" ;;
    *update-branch*) bash "$GH_DIR/update" ;;
    *pulls/*) cat "$GH_DIR/new-head" ;;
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
version() { git -C "$ORIGIN" rev-parse -q --verify "refs/heads/v$1"; }
make() {
    local change="$1" below="${2:-${sha[1]}}" new
    new="$(g commit-tree "${sha[1]}^{tree}" -p "$below" -m "change $change")"
    g push -q origin "$new:refs/heads/v$change" "$new:refs/pull/$change/head"
}
view() { jq -n --arg h "$2" --arg other "$1" '{state: "OPEN", headRefOid: $h, baseRefName: "main", mergeable: "MERGEABLE", statusCheckRollup: [{name: "tests 1_2", conclusion: "FAILURE"}, {name: "tests", conclusion: "FAILURE"}, {name: "docs", conclusion: $other}, {name: "docs", conclusion: "SUCCESS"}]}' > "$GH_DIR/view"; }
run() {
    local id="$1" change="$2" base="${sha[$3]}" conclusion="$4" log="$5" flow=pr.yml head
    if [ "$change" = 0 ]; then flow=ci.yml head="$base"; else version "$change" > "$T/v" || make "$change"; head="$(version "$change")"; fi
    jq -n --argjson i "$id" --arg h "$head" --arg c "$conclusion" '{id: $i, run_attempt: 1, conclusion: $c, head_sha: $h, check_suite_node_id: "S\($i)", event: "x", updated_at: "2027-01-02T00:\(100 + $i)Z"}' >> "$GH_DIR/$flow"
    { echo "From x refs/pull/$change/merge"; echo "HEAD is now at 1234567 Merge $head into $base"; printf '%s\n' "$log"; [ "$conclusion" = success ] || echo "home-canary: FAIL runner exited rc=1"; } | sed 's/^/2027-01-02T00:00:00.0000000Z /' > "$T/log"
    python3 -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z: z.write(sys.argv[2], "0_tests 1_2.txt")' "$GH_DIR/logs/$id.zip" "$T/log"
    jq -n --arg i "S$id" --arg c "$(tr '[:lower:]' '[:upper:]' <<< "$conclusion")" '{id: $i, checkRuns: {nodes: [{name: "tests 1_2", conclusion: $c}, {name: "tests", conclusion: $c}]}}' > "$GH_DIR/logs/$id.jobs"
}
red() { printf '[FAIL] %s (rc=1, 3s)\n----- last 100 lines -----\n    ok 1\n    FAIL row %s\n           in %s\n    1 FAILED\n--------------------------' "$1" "$2" "$3"; }
green() { printf '[PASS] %s (3s)' "$1"; }
look() { out="$(python3 "$W/scripts/station-ops/whose-red.py" look 2>&1)"; rc=$?; }
says() { python3 "$W/scripts/station-ops/whose-red.py" say "$1" 2>&1; }

A=scripts/test-a.sh B=scripts/test-b.sh C=scripts/test-c.sh D=scripts/test-d.sh
make 52
head="$(version 52)"
view SUCCESS "$head"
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
view FAILURE "$head"
look
has "a red check of another workflow, beside a green one of the same name: its own" "$(says 52)" "yours to repair: check docs"
view SUCCESS "$head"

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

make 63
make 64 "$(version 63)"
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

run 38 71 4 failure "[FLAKE] scripts/test-g.sh (first run rc=1, passed on retry, 9s)
    first attempt: FAIL row G1"
look
has "failed once, passed on the second try: said so" "$(says 71)" "red by chance"
has "with its name" "$(says 71)" "failed once and passed on the second try: scripts/test-g.sh"

run 45 77 4 failure "[FLAKE] scripts/n - these passed on the single retry, others failed twice:
    first attempt: FAIL row N1
[FAIL] scripts/n - failed both attempts"
run 46 78 4 failure "== scripts/o
FAIL row O1
[FLAKE] scripts/o - passed on the single retry
red: bun:scripts/o"
run 47 79 4 failure "== scripts/o
FAIL row O1
[FLAKE] scripts/o - passed on the single retry
red: bun:scripts/o"
look
has "one row passed on the second try, another failed twice: its own" "$(says 77)" "yours to repair: scripts/n"
has "two changes with the same lucky test: by chance, not main's" "$(says 79)" "red by chance"

scan() { printf 'FAIL 98 s: bash scans\n%s\nFailed suites:\n  %s (rc=1)\n##[error]%s (rc=1)\nPASS 0 s: other' "$2" "$1" "$1"; }
run 39 72 2 failure "$(scan scripts/test-h.sh "$(red scripts/test-h.sh H1 w)")"
run 40 73 2 failure "$(scan scripts/test-h.sh "$(red scripts/test-h.sh H1 w)")"
run 41 74 4 failure "$(scan scripts/test-i.sh "$(red scripts/test-i.sh I1 w)")"
run 42 75 2 failure "$(scan scripts/test-i.sh "$(red scripts/test-i.sh I1 w)")"
run 43 0 3 success "PASS 90 s: bash scans"
run 44 76 2 failure "$(scan scripts/test-j.sh "")"
look
has "a test inside a group of the lint job is compared by its own lines" "$(says 72)" "main's: scripts/test-h.sh"
has "the group passed on a main between the two: its own" "$(says 74)" "yours to repair: scripts/test-i.sh"
is "a test that only the list names is named, not the group" "$(says 76)" "#76 at $(version 76 | cut -c1-12): yours to repair: scripts/test-j.sh"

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

mkdir -p "$STATE/merge-green/back"
printf '%s\nguard reader the chief: none\njudge m2: none\nreader m1: none\nback: 2 checks are red\n' "$head" > "$STATE/merge-green/back/52"
: > "$STATE/merge-green/back/53"
join() {
    : > "$GH_DIR/added"
    : > "$GH_DIR/asked"
    jq 'del(.left)' "$STATE/whose-red/answers/52.json" > "$T/a" && mv "$T/a" "$STATE/whose-red/answers/52.json"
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
has "and its builder is told why" "$(says 52)" "By itself it was not joined: it has other open or red checks: docs"
view SUCCESS "$head"
look
has "a later look keeps the reason" "$(says 52)" "By itself it was not joined: it has other open or red checks: docs"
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

round() { : > "$GH_DIR/asked"; : > "$GH_DIR/added"; out="$(python3 "$W/scripts/station-ops/whose-red.py" round 2>&1)"; }
later() { python3 -c 'import os, sys, time; os.utime(sys.argv[1], (time.time() - 660,) * 2)' "$STATE/whose-red/last-look"; }
note() { printf '%s\nreader m1: none\njudge m2: none\nback: %s\n' "$(version "$1")" "$2" > "$STATE/merge-green/back/$1"; }
rm "$STATE"/merge-green/back/*
round
is "nothing came back: nothing is asked" "$(cat "$GH_DIR/asked")" ""
make 80
note 80 "clashes with main"
round
is "back for another reason: nothing is asked" "$(cat "$GH_DIR/asked")" ""
run 80 80 6 failure "$(red scripts/test-k.sh K1 v)"
note 80 "1 checks are red"
for n in 81 82 83 84 85 86 87 88 89 90 91 92; do run "$n" "$n" 6 success "$(green $A)"; done
round
has "a red return starts a look, its own run first" "$(says 80)" "yours to repair: scripts/test-k.sh"
has "a look reads at most ten logs" "$out" "10 runs read"
n="${out% programs started*}" n="${n##* }"
if [ "$n" -lt 20 ]; then ok "a look starts fewer than 20 programs"; else bad "a look starts fewer than 20 programs" "$n"; fi
later
round
is "an answered return starts no further look" "$(cat "$GH_DIR/asked")" ""
touch "$STATE/whose-red/last-look"
run 93 93 6 failure "$(red scripts/test-l.sh L1 v)"
run 94 94 6 failure "$(red scripts/test-l.sh L1 v)"
note 93 "1 checks are red"
round
is "no second look within ten minutes" "$(cat "$GH_DIR/asked")" ""
later
round
has "then it is answered" "$(says 93)" "not yours. main is broken"
is "its builder goes on waiting" "$(jq .waits "$STATE/whose-red/answers/93.json")" true
merge 7
run 95 0 7 success "$(green scripts/test-l.sh)"
later
head="$(version 93)"
sed -i.old 's,refs/pull/52/head,refs/pull/93/head,' "$GH_DIR/update"
view SUCCESS "$head"
round
is "main is repaired: the same round joins it and hands it in" "$(cat "$GH_DIR/added")" "add 93 $(cat "$GH_DIR/new-head") m1 m2"

run 96 96 7 failure "$(red scripts/test-m.sh M1 v)"
view SUCCESS "$(version 96)"
note 96 "1 checks are red"
mv "$GH_DIR/logs/96.zip" "$T/kept.zip"
later
round
has "its log could not be read: no answer, so no blame" "$(says 96)" "no red run of it has been read"
mv "$T/kept.zip" "$GH_DIR/logs/96.zip"
later
round
has "the next look reads it" "$(says 96)" "yours to repair: scripts/test-m.sh"
make 97
note 97 "1 checks are red"
view "" "$(version 97)"
later
round
has "its checks still run: no answer yet" "$(says 97)" "no red run of it has been read"
view SUCCESS "$(version 96)"
later
round
has "a newer version came: said so" "$(says 97)" "has a newer version by now"

[ "$fails" = 0 ] || { echo "$fails FAILED"; exit 1; }
echo "all good"
