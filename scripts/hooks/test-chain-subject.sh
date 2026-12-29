#!/usr/bin/env bash
# test-chain-subject.sh: which chain members the runner starts, switch off and on.
# platform-independent: drives the node runner with fake members in a temp tree.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
RUNNER="$ROOT/scripts/hooks/run-hook-with-bash.js"
FAILED=0
fail() { echo "FAIL: $*"; FAILED=1; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/chain-subject.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
HOOKS="$TMP/repo/scripts/hooks"
mkdir -p "$HOOKS/lib" "$TMP/repo/scripts/lib" "$TMP/home/.himmel" "$TMP/nojq"
: >"$HOOKS/lib/hook-jq.sh"
: >"$HOOKS/lib/guard-unwrap.sh"
: >"$TMP/repo/scripts/lib/workflow-guards.sh"
for n in block-fork-sync-pr block-git-stash read-clamp guard-judge-writes block-read-secrets; do
    # shellcheck disable=SC2016 # expands in the fake member, not here
    printf '#!/usr/bin/env bash\ncat >/dev/null\necho %s >>"$STARTED"\n[ -z "${ANSWER:-}" ] || echo said >&2\n' "$n" >"$HOOKS/$n.sh"
done
cp "$RUNNER" "$HOOKS/"
export STARTED="$TMP/started"
unset HIMMEL_CONSOLE_LEG HIMMEL_WORKER HIMMEL_CONSOLE_JUDGE ANSWER

switch() { printf '%s\n' "$1" >"$TMP/home/.himmel/chain-subject.conf"; }
payload() { printf '{"tool_name":"%s","tool_input":{"command":"%s"},"session_id":"s1"}' "$1" "$2"; }
started() {
    local member=$1 tool=$2 command=$3
    shift 3
    : >"$STARTED"
    payload "$tool" "$command" | HOME="$TMP/home" node "$RUNNER" --chain "$@" "$HOOKS/$member.sh" >/dev/null 2>&1
    STATUS=$?
    grep -qx "$member" "$STARTED"
}
runs() { started "$@" || fail "not started: $1 $2 '$3' ${*:4}"; }
skips() {
    ! started "$@" || fail "started: $1 $2 '$3' ${*:4}"
    [ "$STATUS" = 0 ] || fail "not started, but the chain ended $STATUS: $1 $2 '$3' ${*:4}"
}

LOG="$TMP/home/.himmel/log/subject"
runs block-fork-sync-pr Bash 'ls -la'
grep -qx 'block-fork-sync-pr.sh' "$LOG/would-skip.log" || fail "off: would-skip not counted"
[ ! -e "$LOG/answered.log" ] || fail "off: a silent member counted as answering"
ANSWER=1 runs block-fork-sync-pr Bash 'ls -la'
grep -qx 'block-fork-sync-pr.sh 0' "$LOG/answered.log" || fail "off: an answer not counted"
grep -rq 'ls -la' "$LOG"
[ $? = 1 ] || fail "off: command text written, or the logs could not be read"

head -c 9437184 /dev/zero >"$LOG/would-skip.log" || fail "off: no full log to test with"
before=$(wc -c <"$LOG/would-skip.log")
runs block-fork-sync-pr Bash 'ls -la'
[ "$(wc -c <"$LOG/would-skip.log")" = "$before" ] || fail "off: a full count log still grows"

switch nonsense
runs block-fork-sync-pr Bash 'ls -la'

switch on
skips block-fork-sync-pr Bash 'ls -la'
runs block-fork-sync-pr Bash 'gh pr list'
runs block-fork-sync-pr Bash 'GH pr list'
runs block-fork-sync-pr Bash 'ls | wc'
# shellcheck disable=SC2016 # the variable reference is the command under test
runs block-fork-sync-pr Bash 'ls $HOME'
runs block-fork-sync-pr Bash "ls 'a'"
runs block-fork-sync-pr Bash 'ls; ls'
runs block-fork-sync-pr Bash 'ls\nls'
runs block-fork-sync-pr Bash 'eval ls'
runs block-fork-sync-pr PowerShell 'ls'
skips block-git-stash Bash 'ls -la'
runs block-git-stash Bash 'git stash list'
skips read-clamp Bash 'cat a.txt'
HIMMEL_CONSOLE_LEG=1 runs read-clamp Bash 'cat a.txt'
skips guard-judge-writes Bash 'ls'
runs guard-judge-writes Bash 'ls judge'
HIMMEL_CONSOLE_JUDGE=1 runs guard-judge-writes Bash 'ls'
runs block-read-secrets Bash 'ls'
runs block-fork-sync-pr Bash 'gh pr list' --entry-timeout-s=400 --each --optional
skips block-fork-sync-pr Bash 'ls' --entry-timeout-s=400 --each --optional

runs guard-judge-writes Bash 'ls \u006audge'

printf '\n' >>"$HOOKS/run-hook-with-bash.js"
runs block-fork-sync-pr Bash 'ls -la'
cp "$RUNNER" "$HOOKS/"

mv "$HOOKS/lib/hook-jq.sh" "$TMP/kept"
runs block-fork-sync-pr Bash 'ls -la'
mv "$TMP/kept" "$HOOKS/lib/hook-jq.sh"

NODE=$(command -v node) BASH_BIN=$(command -v bash)
ln -s "$BASH_BIN" "$TMP/nojq/bash"
for tool in cat grep; do ln -s "$(command -v "$tool")" "$TMP/nojq/$tool"; done
: >"$STARTED"
payload Bash 'ls -la' | HOME="$TMP/home" PATH="$TMP/nojq" "$NODE" "$RUNNER" --chain "$HOOKS/block-fork-sync-pr.sh" >/dev/null 2>&1
grep -qx block-fork-sync-pr "$STARTED" || fail "no jq on PATH: not started"

cmp -s "$RUNNER" "$ROOT/marketplace/plugins/himmel-ops/hooks/run-hook-with-bash.js" || fail "plugin copy of the runner differs"
names=$(sed -n "/^const SUBJECT_ROWS = /,/^}));/s/^  '\([^']*\.sh\)':.*/\1/p" "$RUNNER")
[ "$(printf '%s\n' "$names" | grep -c .)" -ge 29 ] || fail "table rows not read"
for n in $names; do
    [ -f "$ROOT/scripts/hooks/$n" ] || [ -f "$ROOT/marketplace/plugins/himmel-ops/hooks/$n" ] || fail "row without a check: $n"
done

[ "$FAILED" = 0 ] && echo "PASS: test-chain-subject"
exit "$FAILED"
