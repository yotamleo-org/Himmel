#!/usr/bin/env bash
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/../lib/fixture-tempdir.sh" || exit 1
repo=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$repo"' EXIT
fixture_enter_git_init_dir "$repo" || exit 1
git init -qb main || exit 1
git config user.email test@example.org || exit 1
git config user.name test || exit 1
git commit -qm base --allow-empty || exit 1
git update-ref refs/remotes/origin/main HEAD || exit 1
git checkout -qb topic || exit 1
export JIRA_PROJECT_KEY=TESTPROJ TRACKER=jira
printf 'feat(ci): [%s-1] check local body\n' "$JIRA_PROJECT_KEY" > title || exit 1
coverage='## Ticket coverage
- Check local body: done'
printf '%s\n' "$coverage" > body || exit 1
check() { bash "$here/check-pr-body-local.sh" title body "$@"; }
reject() {
    local rc=0
    check "$@" || rc=$?
    [ "$rc" -eq 1 ] || { echo "expected body/title rejection, got $rc: $(cat body)" >&2; exit 1; }
}
touch README.md || exit 1
git add README.md || exit 1
git commit -qm docs || exit 1
check || exit 1
touch code.sh || exit 1
git add code.sh || exit 1
git commit -qm code || exit 1
reject
printf '%s\n\n## RED → GREEN\n\n## More\nOther text\n' "$coverage" > body || exit 1
reject
proof='RED -> GREEN: the missing section failed before the patch and passed after it.'
printf '%s\n- Review output: deferred -> %s-2\n\n%s\n' "$coverage" "$JIRA_PROJECT_KEY" "$proof" > body || exit 1
check || exit 1
printf '## DoD\n- Check local body\n- Review output\n' > ticket || exit 1
check --ticket-file ticket || exit 1
printf '%s\n' '- Cover deleted paths' >> ticket || exit 1
reject --ticket-file ticket
printf '%s\n- Broken: deferred -> later\n%s\n' "$coverage" "$proof" > body || exit 1
reject
printf '%s\n\n%s\n{{SUMMARY}}\n' "$coverage" "$proof" > body || exit 1
reject
printf '%s\n\n<details><summary>Logs</summary>\n\n%s\n</details>\n' "$coverage" "$proof" > body || exit 1
check || exit 1
printf '%s\n\n<summary of change>\n%s\n' "$coverage" "$proof" > body || exit 1
reject
printf '~~~markdown\n%s\n~~~\n%s\n' "$coverage" "$proof" > body || exit 1
reject
printf '    ## Ticket coverage\n    - Verify: done\n    %s\n' "$proof" > body || exit 1
reject
printf '%s\n- Check local body: deferred -> %s-2\n\n%s\n' "$coverage" "$JIRA_PROJECT_KEY" "$proof" > body || exit 1
reject
printf '%s\n\n## RED → GREEN\n%s\n' "$coverage" 'The fixture failed before the fix and passed afterward.' > body || exit 1
check || exit 1
{ printf '%s\n\n' "$coverage" && cat <<'EOF'; } > body || exit 1
## RED -> GREEN
> ```text
> Example failure and pass output
> ```
EOF
reject
printf '%s\n' 'The fixture failed before the fix and passed afterward.' >> body || exit 1
check || exit 1
printf '\n' >> title || exit 1
reject
printf 'bad title\n' > title || exit 1
reject
echo 'offline body checks passed'
