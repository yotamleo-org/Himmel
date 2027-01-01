#!/usr/bin/env bash
# feature: jira
# Tests: scripts/pr-close.sh
# Promise: a pull request closed through the command says why, and the list shows the ones that do not and the branches left behind
set -u
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pr-close.sh"
tmp="$(mktemp -d -t pr-close.XXXXXX)" || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2] want [$3]"; fails=$((fails + 1)); fi; }
has() { case "$2" in *"$3"*) echo "ok   $1" ;; *) echo "FAIL $1: no [$3]"; fails=$((fails + 1)) ;; esac; }
lacks() { case "$2" in *"$3"*) echo "FAIL $1: has [$3]"; fails=$((fails + 1)) ;; *) echo "ok   $1" ;; esac; }

cat > "$tmp/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/calls"
case "$*" in
    "api graphql"*pullRequests\(states*) [ ! -e "$STUB_DIR/fail" ] || exit 1; cat "$STUB_DIR/closed.json" ;;
    "api graphql"*refPrefix*) cat "$STUB_DIR/refs.json" ;;
    "pr view"*) echo "${STUB_PR_STATE:-OPEN}" ;;
    "pr comment"*) exit 0 ;;
    "pr close"*) exit 0 ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$tmp/gh"
export STUB_DIR="$tmp" PR_CLOSE_GH="$tmp/gh"
calls() { cat "$tmp/calls" 2>/dev/null; }

out="$(bash "$SCRIPT" close 7 2>&1)"; check "close without a reason is refused" "$?" 2
out="$(bash "$SCRIPT" close 7 --reason '   ' 2>&1)"; check "a blank reason is refused" "$?" 2
out="$(bash "$SCRIPT" close 7 --replaced-by 7 2>&1)"; check "a pull request cannot replace itself" "$?" 2
out="$(bash "$SCRIPT" close 007 --replaced-by 7 2>&1)"; check "leading zeros on pr number are refused" "$?" 2
out="$(bash "$SCRIPT" close 7 --replaced-by 007 2>&1)"; check "leading zeros on successor are refused" "$?" 2
check "a refused close calls nothing" "$(calls)" ""
out="$(STUB_PR_STATE=CLOSED bash "$SCRIPT" close 7 --reason 'already closed' 2>&1)"; check "closing an already closed pull request is refused" "$?" 1
lacks "an already closed pull request does not call pr close" "$(calls)" "pr close"
: > "$tmp/calls"
bash "$SCRIPT" close 7 --reason 'made-up reason' >/dev/null 2>&1; check "close with a reason" "$?" 0
has "the reason is posted before closing" "$(calls)" "pr comment 7 --body Closed without a merge: made-up reason
pr close 7"
: > "$tmp/calls"
bash "$SCRIPT" close 7 --replaced-by 9 >/dev/null 2>&1; check "close with a successor" "$?" 0
has "the successor is posted before closing" "$(calls)" "pr comment 7 --body Closed without a merge: replaced by #9
pr close 7"

repo="$tmp/repo:colon"
g() { git -C "$repo" -c user.name=Made -c user.email=made@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
git init -q -b main "$repo"
echo one > "$repo/a"; g add a; g commit -qm one
g switch -qc squashed; echo two > "$repo/b"; g add b; g commit -qm two; squashed="$(g rev-parse HEAD)"
g switch -q main; echo two > "$repo/b"; g add b; g commit -qm squash
g switch -qc moved; echo four > "$repo/d"; g add d; g commit -qm four; moved="$(g rev-parse HEAD)"
g switch -q main; echo five > "$repo/d"; g add d; g commit -qm five
g switch -qc lost; echo three > "$repo/c"; g add c; g commit -qm three; lost="$(g rev-parse HEAD)"
g switch -q main
base="$(g rev-parse HEAD)"
g update-ref refs/remotes/origin/main "$base"

pr() { printf '{"number":%s,"title":"t%s","headRefName":"h%s","closedAt":"2026-03-02T12:00:00Z","timelineItems":{"nodes":[%s]},"comments":{"nodes":[%s]}}' "$1" "$1" "$1" "${3:-}" "$2"; }
reopen() { printf '{"createdAt":"%s"}' "$1"; }
say() { printf '{"body":"%s","createdAt":"%s","author":{"__typename":"%s","login":"%s"}}' "$1" "$2" "$3" "${4:-made}"; }
printf '{"data":{"repository":{"pullRequests":{"nodes":[%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s]}}}}\n' \
    "$(pr 11 '')" \
    "$(pr 12 "$(say 'Closed without a merge: made up' 2026-03-02T12:00:00Z User)")" \
    "$(pr 13 "$(say 'bot words' 2026-03-02T12:00:00Z Bot)")" \
    "$(pr 14 "$(say 'an old review word' 2026-03-01T08:00:00Z User)")" \
    "$(pr 15 "$(say 'Superseded by #9' 2026-03-02T11:59:00Z User)")" \
    "$(pr 16 "$(say 'Closed without a merge: by an app' 2026-03-02T12:00:00Z Bot)")" \
    "$(pr 17 "$(say 'a word much later' 2026-03-09T12:00:00Z User)")" \
    "$(pr 18 "$(say 'Closed without a merge: of an earlier close' 2026-02-20T12:00:00Z Bot)")" \
    "$(pr 19 "$(say 'This is up to date now' 2026-03-02T11:59:00Z Bot dependabot)")" \
    "$(pr 20 "$(say 'Superseded by #9' 2026-03-02T10:30:00Z User)")" \
    "$(pr 21 "$(say 'OK, I will not notify you again' 2026-03-02T12:00:04Z Bot dependabot)")" \
    "$(pr 22 "$(say 'Closed without a merge: first close' 2026-03-02T11:52:00Z User)" "$(reopen 2026-03-02T11:55:00Z)")" \
    "$(pr 23 "$(say 'Superseded by #9' 2026-03-02T10:30:00Z User)" "$(reopen 2026-03-02T11:55:00Z)")" \
    "$(pr 24 "$(say 'Closed without a merge: second close' 2026-03-02T12:00:00Z User)" "$(reopen 2026-03-02T11:55:00Z)")" \
    "$(pr 25 "$(say 'Closed without a merge: same second' 2026-03-02T11:55:00Z User)" "$(reopen 2026-03-02T11:55:00Z)")" > "$tmp/closed.json"
ref() { printf '{"name":"%s","target":{"oid":"%s","committedDate":"2026-03-01T00:00:00Z","author":{"name":"Made"}},"open":{"totalCount":%s},"associatedPullRequests":{"nodes":[%s]}}' "$1" "$2" "${4:-0}" "$3"; }
printf '{"data":{"repository":{"defaultBranchRef":{"name":"main"},"refs":{"nodes":[%s,%s,%s,%s,%s,%s,%s,%s]}}}}\n' \
    "$(ref main "$base" '')" \
    "$(ref squashed "$squashed" '{"number":3,"state":"MERGED"}')" \
    "$(ref lost "$lost" '')" \
    "$(ref moved "$moved" '')" \
    "$(ref in-review "$lost" '{"number":4,"state":"OPEN"}' 1)" \
    "$(ref long-lived "$lost" '{"number":2,"state":"MERGED"}' 1)" \
    "$(ref 'a|b' "$lost" '')" \
    "$(ref away 0000000000000000000000000000000000000001 '{"number":5,"state":"CLOSED"}')" > "$tmp/refs.json"

objs_before="$(find "$repo/.git/objects" -type f | wc -l | tr -d ' ')"
out="$(cd "$repo" && bash "$SCRIPT" list 2>&1)"; check "list" "$?" 0
objs_after="$(find "$repo/.git/objects" -type f | wc -l | tr -d ' ')"
check "list writes no git objects" "$objs_after" "$objs_before"
has "closed with no word is listed" "$out" "| #11 |"
lacks "closed with a reason is not listed" "$out" "| #12 |"
has "a bot's words are no reason" "$out" "| #13 |"
has "a comment from long before the close is no reason" "$out" "| #14 |"
lacks "a word at the close counts" "$out" "| #15 |"
has "squashed work reads as on main" "$out" "| squashed | merged #3 | Made | 2026-03-01 ${squashed:0:10} | yes, merging changes nothing |"
lacks "dependabot's closing words are a reason" "$out" "| #19 |"
has "dependabot's reply after the close is no reason" "$out" "| #21 |"
lacks "a named successor counts whenever it was said" "$out" "| #20 |"
has "a conflict does not say the work is missing" "$out" "| moved | never opened | Made | 2026-03-01 ${moved:0:10} | unknown, conflicts with main |"
has "work that is not on main" "$out" "| lost | never opened | Made | 2026-03-01 ${lost:0:10} | no, 1 file(s) differ |"
has "a commit that is not here is not guessed" "$out" "| away | closed #5 | Made | 2026-03-01 0000000000 | unknown, commit not fetched |"
lacks "a branch with an open pull request is not left over" "$out" "| in-review |"
lacks "an open pull request past the first page still counts" "$out" "| long-lived |"
has "a pipe in a branch name keeps the columns" "$out" "| a/b | never opened |"
lacks "the marker counts from an app too" "$out" "| #16 |"
has "a comment from long after the close is no reason" "$out" "| #17 |"
has "a reason from before a reopening does not count" "$out" "| #18 |"
has "a close within ten minutes after a reopen still counts as silent" "$out" "| #22 |"
has "an old superseded comment from before a reopen does not cover a later silent close" "$out" "| #23 |"
lacks "a reason posted after a reopen counts" "$out" "| #24 |"
has "a reason sharing the reopen timestamp does not hide a later silent close" "$out" "| #25 |"
lacks "main is not left over" "$out" "| main |"

: > "$tmp/fail"
out="$(cd "$repo" && bash "$SCRIPT" list 2>/dev/null)"; check "a failed read is not an empty list" "$?/$out" "1/"

[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
