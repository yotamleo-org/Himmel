#!/usr/bin/env bash
# evidence: guard-pr-check-literal lets a command through when no command word runs a guarded script (an echo or pgrep that only names one, even with a $ or a > inside its quotes), while a real run of a guarded script with a redirect, a glob or a pipe into a shell is still denied.
# not-shown: the 14-day live refusal count on the station (the replayed rows are the shapes the refusal log held, not the log)
# mutate: scripts/hooks/guard-pr-check-literal.sh::PR_RO_EXTRA=' echo pgrep '::+3
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook=scripts/hooks/guard-pr-check-literal.sh
[ -f "$hook" ] || fail "no hook"

cwd="$(pwd)"
rc_of() {
    jq -nc --arg c "$1" --arg d "$cwd" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}' | bash "$hook" >/dev/null 2>&1
    echo $?
}

n=1
while IFS= read -r row; do
    [ -n "$row" ] || continue
    rc="$(rc_of "$row")"
    echo "$n. allow row: $row -> rc $rc"
    [ "$rc" = 0 ] || fail "a command that runs no guarded script was refused: $row"
    n=$((n + 1))
done <<'ROWS'
echo "see scripts/cr/impacted-suites.sh for $HOME > x"
echo "scripts/cr/ledger-append.sh -> done"
pgrep -f 'cr/impacted-suites.sh'
ROWS

while IFS= read -r row; do
    [ -n "$row" ] || continue
    rc="$(rc_of "$row")"
    echo "$n. control: $row -> rc $rc"
    [ "$rc" = 2 ] || fail "a real guarded run or write was not refused: $row"
    n=$((n + 1))
done <<'ROWS'
bash scripts/cr/impacted-suites.sh > out.txt
echo "scripts/cr/impacted-suites.sh" > out.txt
bash scripts/cr/impacted-*.sh
for f in scripts/cr/*.sh; do bash $f; done
git log --word-diff-regex=$x scripts/cr/impacted-suites.sh
echo "scripts/cr/impacted-suites.sh" | bash
ROWS

echo "EVIDENCE-CLAIM holds"
