#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$DIR/retrigger-ci.sh"
# shellcheck source=scripts/lib/prim.sh
. "$DIR/../lib/prim.sh" || exit 1
ROOT=$(tmpdir) || exit 1
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/bin" || exit 1

cat > "$ROOT/bin/gh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CASE/calls"
case "$1 $2" in
    'pr view')
        [ "${PR_STATE:-OPEN}" != gone ] || { echo 'no pull requests found' >&2; exit 1; }
        printf 'https://github.com/octo/demo/pull/42\t%s\tabc1234def\tfeat/x&y#z\n' "${PR_STATE:-OPEN}"
        exit 0 ;;
    'pr close') exit 0 ;;
    'pr reopen') [ "${REOPEN_FAIL:-0}" = 0 ] || { echo 'reopen refused' >&2; exit 1; }; exit 0 ;;
    'api repos/octo/demo/actions/runs')
        case " $* " in
            *" -X GET -f branch=feat/x&y#z -f event=pull_request "*) : ;;
            *) echo 'runs lookup missing its method or filter fields' >&2; exit 1 ;;
        esac
        [ "${RUNS_FAIL:-0}" = 0 ] || { echo 'runs boom' >&2; exit 1; }
        while [ "$1" != --jq ]; do shift; done
        printf '%s' "${RUNS:-}" | jq -r "$2" ;;
esac
SH
chmod +x "$ROOT/bin/gh" || exit 1

pass=0
fail=0
RUNS_NONE='{"workflow_runs":[{"id":1,"head_sha":"0ld0000000","status":"completed","conclusion":"success","created_at":"2026-12-02T15:00:00Z","path":".github/workflows/ci.yml"}]}'
RUNS_HEAD='{"workflow_runs":[{"id":2,"head_sha":"abc1234def","status":"completed","conclusion":"success","created_at":"2026-12-02T16:00:00Z","path":".github/workflows/ci.yml"}]}'
RUNS_CANCELLED='{"workflow_runs":[{"id":3,"head_sha":"abc1234def","status":"completed","conclusion":"cancelled","created_at":"2026-12-02T16:00:00Z","path":".github/workflows/ci.yml"}]}'
RUNS_OTHERWF='{"workflow_runs":[{"id":4,"head_sha":"abc1234def","status":"completed","conclusion":"success","created_at":"2026-12-02T16:00:00Z","path":".github/workflows/other.yml"}]}'

run() {
    CASE=$(mktemp -d "$ROOT/case.XXXXXX") || exit 1; export CASE
    : > "$CASE/calls"
    OUT=$(PATH="$ROOT/bin:$PATH" "$@" 2>&1); RC=$?
    unset PR_STATE RUNS_FAIL REOPEN_FAIL RUNS
}
check() {
    if [ "$1" = "$2" ]; then pass=$((pass + 1)); echo "PASS: $3"
    else fail=$((fail + 1)); echo "FAIL: $3 -- got '$1' want '$2'"; printf '%s\n' "$OUT"; fi
}
called() { grep -c -- "$1" "$CASE/calls" || true; }
closed_then_reopened() { grep -n -e '^pr close 42' -e '^pr reopen 42' "$CASE/calls" | cut -d: -f2- | tr '\n' ',' ; }

RUNS=$RUNS_NONE run bash "$SCRIPT" 42
check "$RC" 0 "1 head with no run: rc 0"
check "$(called 'pr close 42')/$(called 'pr reopen 42')" 1/1 "1 head with no run: PR closed then reopened"
check "$(closed_then_reopened)" "pr close 42,pr reopen 42," "1 head with no run: close comes before reopen"

RUNS=$RUNS_HEAD run bash "$SCRIPT" 42
check "$RC" 0 "2 head with a green run: rc 0"
check "$(called 'pr close')" 0 "2 head with a run is left alone"

RUNS=$RUNS_CANCELLED run bash "$SCRIPT" 42
check "$(called 'pr close 42')/$(called 'pr reopen 42')" 1/1 "3 head whose only run was cancelled is re-triggered"
check "$(closed_then_reopened)" "pr close 42,pr reopen 42," "3 cancelled head: close comes before reopen"

RUNS=$RUNS_OTHERWF run bash "$SCRIPT" 42
check "$(called 'pr reopen 42')" 1 "4 a run of another workflow does not count as ci.yml"

PR_STATE=MERGED RUNS=$RUNS_NONE run bash "$SCRIPT" 42
check "$RC" 2 "5 a merged PR: rc 2"
check "$(called 'pr close')" 0 "5 a merged PR is never closed"

REOPEN_FAIL=1 RUNS=$RUNS_NONE run bash "$SCRIPT" 42
check "$RC" 1 "6 failed reopen: rc 1"
case "$OUT" in *"gh pr reopen 42"*) check ok ok "6 failed reopen names the manual reopen" ;; *) check bad ok "6 failed reopen names the manual reopen" ;; esac

RUNS_FAIL=1 run bash "$SCRIPT" 42
check "$RC" 2 "7 unreadable runs: rc 2"
check "$(called 'pr close')" 0 "7 unreadable runs never close the PR"

PR_STATE=gone run bash "$SCRIPT" 42
check "$RC" 2 "8 unreadable PR: rc 2"

run bash "$SCRIPT" abc
check "$RC" 64 "9 non-numeric PR: rc 64"

echo
echo "retrigger-ci: PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
