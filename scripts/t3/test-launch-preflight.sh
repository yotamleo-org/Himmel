#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check(), as in test-relay-bind.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PF="$HERE/launch-preflight.sh"
command -v jq >/dev/null 2>&1 || { echo "skip - test-launch-preflight.sh: needs jq"; exit 0; }
command -v node >/dev/null 2>&1 || { echo "skip - test-launch-preflight.sh: needs node"; exit 0; }

# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
T="$(tmpdir)" || { echo "FAIL: tmpdir failed" >&2; exit 1; }
T="$(cd "$T" && pwd)"
trap 'rm -rf "$T"' EXIT
export HOME="$T/home"
mkdir -p "$HOME"
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
has() { case "$3" in *"$2"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$3] lacks [$2]"; fails=$((fails+1)) ;; esac; }

git init -q --bare "$T/origin.git"
git init -q "$T/repo"
git -C "$T/repo" remote add origin "$T/origin.git"
mkdir -p "$T/repo/scripts/lib"
echo x > "$T/repo/scripts/lib/present.sh"
git -C "$T/repo" add -A
git -C "$T/repo" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m base
git -C "$T/repo" push -q origin HEAD:main
SHA="$(git -C "$T/repo" rev-parse --short HEAD)"

cat > "$T/lint.sh" <<'STUB'
#!/usr/bin/env bash
[ -z "${LINT_ENV_LOG:-}" ] || printf '%s\n' "${JIRA_PROJECTS-unset}" > "$LINT_ENV_LOG"
case "${LINT_MODE:-pass}" in
    pass) exit 0 ;;
    guard) [ "${HIMMEL_HOOK_INTEGRITY_BYPASS_OK:-}" = 1 ] && exit 0
           echo "brief-lint: b.md: launch with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 only if the ticket edits these files: scripts/lib/redact.sh" >&2; exit 3 ;;
    core) echo "brief-lint: b.md: core gate: ABC-1 NO-SPEC" >&2; exit 3 ;;
esac
STUB
cat > "$T/gh.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "${GH_MODE:-merged}" in
    merged) echo '[{"number":7,"title":"feat(x): [ABC-2] done","body":"Ticket coverage\ncompletes-ticket: yes"}]' ;;
    partial) echo '[{"number":7,"title":"feat(x): [ABC-2] part","body":"completes-ticket: no\nRemaining: more"}]' ;;
    yesterday) echo '[{"number":7,"title":"feat(x): [ABC-2] x","body":"completes-ticket: yesterday\n> completes-ticket: yes"}]' ;;
    substring) echo '[{"number":7,"title":"feat(x): [ABC-22] other","body":"completes-ticket: yes"}]' ;;
    none) echo '[]' ;;
    fail) exit 1 ;;
esac
STUB
cat > "$T/jira-done.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = ABC-2 ]
STUB
chmod +x "$T/gh.sh" "$T/jira-done.sh"
unset LAUNCH_PREFLIGHT_JIRA_DONE
export GH_LOG="$T/gh.log"
must() { "$@" || { echo "FAIL - setup: $*"; fails=$((fails+1)); }; }
export LAUNCH_PREFLIGHT_LINT="$T/lint.sh" LAUNCH_PREFLIGHT_GH="$T/gh.sh" LAUNCH_PREFLIGHT_NO_FETCH=1

brief() {
    local f="$T/$1.md"; shift
    { printf 'ROUTE: build\n\n# ABC-1 a ticket\n\n'; printf '%s\n' "$@"; } > "$f"
    echo "$f"
}
run() { out="$("$@" 2>&1)"; rc=$?; }

b="$(brief clean '> **Writes:** scripts/t3/x.sh')"
run bash "$PF" check "$b" --repo "$T/repo"
check "clean brief passes" "$rc" 0
has "clean brief says OK" "PREFLIGHT OK" "$out"

unset JIRA_PROJECTS
LINT_ENV_LOG="$T/lint-env" run bash "$PF" check "$b" --repo "$T/repo"
check "a brief with a ticket heading scopes the lint to its project" "$(cat "$T/lint-env")" ABC
printf 'ROUTE: build\n\n# no ticket here\n' > "$T/nokey.md"
LINT_ENV_LOG="$T/lint-env" run bash "$PF" check "$T/nokey.md" --repo "$T/repo"
check "a brief with no ticket heading leaves JIRA_PROJECTS unset" "$(cat "$T/lint-env")" unset

LINT_MODE=guard run bash "$PF" check "$b" --repo "$T/repo"
check "guard-lib refuses" "$rc" 1
has "guard-lib named" "PREFLIGHT GUARD-LIB" "$out"
LINT_MODE=guard run bash "$PF" check "$b" --repo "$T/repo" --profile maintainer-hooks
check "guard-lib passes on maintainer-hooks" "$rc" 0

LINT_MODE=core run bash "$PF" check "$b" --repo "$T/repo"
check "no-spec refuses" "$rc" 1
has "no-spec named" "PREFLIGHT CORE-SPEC" "$out"
has "no-spec reason carried" "NO-SPEC" "$out"

b="$(brief reqok "> **Requires:** \`scripts/lib/present.sh\` $SHA")"
run bash "$PF" check "$b" --repo "$T/repo"
check "present prerequisites pass" "$rc" 0
b="$(brief reqpath '> **Requires:** scripts/lib/missing.sh')"
run bash "$PF" check "$b" --repo "$T/repo"
check "missing path refuses" "$rc" 1
has "missing path named" "PREREQ path scripts/lib/missing.sh" "$out"
b="$(brief reqsha '> **Requires:** deadbeefdeadbeef')"
run bash "$PF" check "$b" --repo "$T/repo"
check "unknown commit refuses" "$rc" 1
has "unknown commit named" "PREREQ commit deadbeefdeadbeef" "$out"
b="$(brief dep '> **Depends on:** ABC-2')"
GH_MODE=none run bash "$PF" check "$b" --repo "$T/repo"
check "unmerged dependency refuses" "$rc" 1
has "unmerged dependency named" "Depends on ABC-2 has no merged PR" "$out"
GH_MODE=merged run bash "$PF" check "$b" --repo "$T/repo"
check "completing merged dependency passes" "$rc" 0
has "the dependency search asks for merged PRs" "--state merged" "$(cat "$GH_LOG")"
has "the dependency search is limited to main" "--base main" "$(cat "$GH_LOG")"
GH_MODE=partial run bash "$PF" check "$b" --repo "$T/repo"
check "partial merge does not satisfy a dependency" "$rc" 1
GH_MODE=yesterday run bash "$PF" check "$b" --repo "$T/repo"
check "a marker that is not a bare yes does not satisfy a dependency" "$rc" 1
GH_MODE=substring run bash "$PF" check "$b" --repo "$T/repo"
check "a key that is a substring of another key does not match" "$rc" 1
GH_MODE=partial LAUNCH_PREFLIGHT_JIRA_DONE="$T/jira-done.sh" run bash "$PF" check "$b" --repo "$T/repo"
check "a Done Jira ticket satisfies a dependency" "$rc" 0
unset LAUNCH_PREFLIGHT_NO_FETCH
run bash "$PF" check "$b" --repo "$T/repo"
check "fetching origin main passes" "$rc" 0
check "a successful fetch leaves its stamp" "$([ -f "$T/repo/.git/launch-preflight.fetched" ] && echo yes)" yes
rm -f "$T/repo/.git/launch-preflight.fetched"
must git -C "$T/repo" remote set-url origin "$T/absent.git"
run bash "$PF" check "$b" --repo "$T/repo"
has "a failed fetch warns" "could not fetch origin main" "$out"
check "a failed fetch leaves no stamp" "$([ -f "$T/repo/.git/launch-preflight.fetched" ] && echo yes || echo no)" no
must git -C "$T/repo" remote set-url origin "$T/origin.git"
must git -C "$T/repo" worktree add -q -b wt "$T/wt" >/dev/null 2>&1
run bash "$PF" check "$b" --repo "$T/wt"
check "a linked worktree fetches" "$rc" 0
check "the stamp lives in the common git dir" "$([ -f "$T/repo/.git/launch-preflight.fetched" ] && echo yes)" yes
check "no stamp lands in the worktree git dir" "$([ -e "$T/repo/.git/worktrees/wt/launch-preflight.fetched" ] && echo yes || echo no)" no
must git -C "$T/repo" remote set-url origin "$T/absent.git"
run bash "$PF" check "$b" --repo "$T/repo"
case "$out" in *"could not fetch"*) echo "FAIL - the main checkout reuses the worktree's fresh stamp"; fails=$((fails+1)) ;; *) echo "ok - the main checkout reuses the worktree's fresh stamp" ;; esac
must git -C "$T/repo" remote set-url origin "$T/origin.git"
export LAUNCH_PREFLIGHT_NO_FETCH=1
GH_MODE=fail run bash "$PF" check "$b" --repo "$T/repo"
check "unreadable gh warns, does not refuse" "$rc" 0
has "unreadable gh warned" "WARN PREREQ" "$out"

b="$(brief route '> **Writes:** scripts/t3/x.sh')"
run bash "$PF" check "$b" --repo "$T/repo" --model sonnet --effort high
check "matching route passes" "$rc" 0
run bash "$PF" check "$b" --repo "$T/repo" --model opus --effort low
check "mismatched route refuses" "$rc" 1
has "route named" "PREFLIGHT ROUTE build" "$out"
b="$(brief noroute)"
sed -i.bak '1d' "$b" && rm -f "$b.bak"
run bash "$PF" check "$b" --repo "$T/repo" --model sonnet --effort high
check "route without kind refuses" "$rc" 1
run bash "$PF" check "$b" --repo "$T/repo" --model sonnet --effort high --kind build
check "route with --kind passes" "$rc" 0

b="$(brief align '> **Writes:** scripts/hooks/guard-x.sh')"
run bash "$PF" check "$b" --repo "$T/repo" --model opus --effort low
has "a misaligned route prints the table's configured route" "table route" "$out"
case "$out" in *REFUSAL-PRONE*) echo "FAIL - no refusal-prone routing remains"; fails=$((fails+1)) ;; *) echo "ok - no refusal-prone routing remains" ;; esac
run bash "$PF" check "$b" --repo "$T/repo" --model gpt-6.2-sol
case "$out" in *REFUSAL-PRONE*) echo "FAIL - gpt-6.2-sol on a guard brief is not warned about"; fails=$((fails+1)) ;; *) echo "ok - gpt-6.2-sol on a guard brief is not warned about" ;; esac

run bash "$PF" check "$T/absent.md"
check "unreadable brief is a usage error" "$rc" 2
run bash "$PF" bogus
check "unknown verb is a usage error" "$rc" 2

cat > "$T/threads.json" <<'JSON'
[
 {"threadId":"dead","title":"safety refusal","status":"completed","itemCount":4,"commitCount":0,"pullRequests":[],"ticket":"ABC-9","runId":"run:dead:1","triggerSource":"launch"},
 {"threadId":"nudged","title":"answered a nudge","status":"completed","itemCount":3,"commitCount":0,"pullRequests":[],"triggerSource":"chief-nudge"},
 {"threadId":"built","title":"real work","status":"completed","itemCount":4,"commitCount":2,"pullRequests":[]},
 {"threadId":"pr","title":"opened pr","status":"completed","itemCount":3,"commitCount":0,"pullRequests":[7]},
 {"threadId":"long","title":"long run","status":"completed","itemCount":40,"commitCount":0,"pullRequests":[]},
 {"threadId":"live","title":"still running","status":"running","itemCount":2,"commitCount":0,"pullRequests":[]}
]
JSON
run bash "$PF" early-exit "$T/threads.json"
check "early-exit flags" "$rc" 1
check "early-exit names only the dead thread" "$out" "EARLY-EXIT dead items=4 safety refusal"
run bash "$PF" early-exit --rows "$T/threads.json"
check "early-exit --rows prints the chief-wait failure row" "$out" "$(printf 'ABC-9\tdead\trun:dead:1\tearly_exit\t4\t-')"
cat > "$T/prose.json" <<'JSON'
[
 {"threadId":"ok1","runId":"run:ok1:1","ticket":"ABC-1","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]},
 {"threadId":"prose id here","runId":"run:x:1","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]},
 {"threadId":"t3","runId":"run:t3:1","ticket":"see the notes","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]},
 {"threadId":"t4","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]},
 {"status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]}
]
JSON
run bash "$PF" early-exit --rows "$T/prose.json"
check "rows with prose or missing ids exit 2" "$rc" 2
has "the valid row is still printed" "$(printf 'ABC-1\tok1\trun:ok1:1\tearly_exit\t2\t-')" "$out"
has "the bad records are counted" "4 flagged record(s)" "$out"
case "$out" in *prose*|*notes*) echo "FAIL - prose reached the rows output"; fails=$((fails+1)) ;; *) echo "ok - prose never reaches the rows output" ;; esac
printf '%s\n' '[{"threadId":"ok\nrm","runId":"run:ml:1","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]},' \
    ' {"threadId":"ml2","runId":"run:ml2:1","ticket":"ABC-1\nprose","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]}]' > "$T/multiline.json"
run bash "$PF" early-exit --rows "$T/multiline.json"
check "multi-line ids and tickets are rejected" "$rc" 2
has "multi-line records are counted as bad" "2 flagged record(s)" "$out"
echo '[{"threadId":"nt","runId":"run:nt:1","status":"completed","itemCount":2,"commitCount":0,"pullRequests":[]}]' > "$T/noticket.json"
run bash "$PF" early-exit --rows "$T/noticket.json"
check "a record with valid ids and no ticket prints a dash" "$out" "$(printf -- '-\tnt\trun:nt:1\tearly_exit\t2\t-')"
run bash -c "bash '$PF' early-exit < '$T/threads.json'"
check "early-exit reads stdin" "$rc" 1
echo '[{"threadId":"ok","status":"completed","itemCount":9,"commitCount":0}]' > "$T/clean.json"
run bash "$PF" early-exit "$T/clean.json"
check "early-exit passes a clean list" "$rc" 0
echo '[null]' > "$T/rows.json"
run bash "$PF" early-exit "$T/rows.json"
check "early-exit rejects rows that are not thread objects" "$rc" 2
echo '{}' > "$T/bad.json"
run bash "$PF" early-exit "$T/bad.json"
check "early-exit rejects a non-array" "$rc" 2

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
