#!/usr/bin/env bash
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/../lib/fixture-tempdir.sh" || exit 1
repo=$(fixture_mktemp_dir) || exit 1
scratch=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$repo" "$scratch"' EXIT
fixture_enter_git_init_dir "$repo" || exit 1
git init -qb main || exit 1
git config user.email test@example.org || exit 1
git config user.name test || exit 1
git commit -qm base --allow-empty || exit 1
git update-ref refs/remotes/origin/main HEAD || exit 1
git checkout -qb topic || exit 1
export JIRA_PROJECT_KEY=TESTPROJ TRACKER=jira
printf 'feat(ci): [%s-1] check local body\n' "$JIRA_PROJECT_KEY" > title || exit 1
summary=$'## User summary\nWorkers and operators can read what this pull request changes for them.\n\n'
coverage='## Ticket coverage
- Check local body: done'
printf '%s%s\n' "$summary" "$coverage" > body || exit 1
check() { bash "$here/check-pr-body-local.sh" title body "$@"; }
reject() {
    local want=$1 rc=0 out
    shift
    out=$(check "$@" 2>&1) || rc=$?
    [ "$rc" -eq 1 ] || { echo "expected body/title rejection, got $rc: $(cat body)" >&2; exit 1; }
    case "$out" in *"$want"*) ;; *) echo "expected '$want' in: $out" >&2; exit 1 ;; esac
    case "$want" in
        user-summary:*) ;;
        *) case "$out" in *user-summary:*) echo "unexpected user-summary rejection: $out" >&2; exit 1 ;; esac ;;
    esac
}
touch README.md || exit 1
git add README.md || exit 1
git commit -qm docs || exit 1
check || exit 1
touch code.sh || exit 1
git add code.sh || exit 1
git commit -qm code || exit 1
reject 'Code changes need nonempty RED -> GREEN proof'
printf '%s%s\n\n## RED → GREEN\n\n## More\nOther text\n' "$summary" "$coverage" > body || exit 1
reject 'Code changes need nonempty RED -> GREEN proof'
proof='RED -> GREEN: the missing section failed before the patch and passed after it.'
printf '%s%s\n- Review output: deferred -> %s-2\n\n%s\n' "$summary" "$coverage" "$JIRA_PROJECT_KEY" "$proof" > body || exit 1
check || exit 1
cp "$here/fixtures/pr-body-ready.md" body || exit 1
check || exit 1
printf '%s%s\n- Remaining: the live proof\n\n%s\n' "$summary" "$coverage" "$proof" > body || exit 1
reject 'Invalid Ticket coverage line: - Remaining: the live proof'
printf '%s%s\n- Run the live proof: owed → chief by 2099-01-01\n\n%s\n' "$summary" "$coverage" "$proof" > body || exit 1
reject 'Invalid Ticket coverage line: - Run the live proof: owed → chief by 2099-01-01'
printf '%s%s\n- No marker here\n\n%s\n' "$summary" "$coverage" "$proof" > body || exit 1
reject 'Invalid Ticket coverage line: - No marker here'
awk '/^<who /{print "Workers and operators can read what this pull request changes for them."; next}
    /^## Local verification/{print "- Check local body: done\n"} {print}' "$here/../../.github/pull_request_template.md" > body || exit 1
reject 'Code changes need nonempty RED -> GREEN proof'
[ "$(python3 -I "$here/../lib/pr_remainder.py" "$JIRA_PROJECT_KEY-1" < body)" = none ] || { echo "the comment in the PR template reads as a remainder" >&2; exit 1; }
printf '\n%s\n' "$proof" >> body || exit 1
check || exit 1
printf '%s%s\n- Review output: deferred -> %s-2\n\n%s\n' "$summary" "$coverage" "$JIRA_PROJECT_KEY" "$proof" > body || exit 1
printf '## DoD\n- Check local body\n- Review output\n' > ticket || exit 1
check --ticket-file ticket || exit 1
printf '%s\n' '- Cover deleted paths' >> ticket || exit 1
reject 'Ticket coverage is missing the DoD item: Cover deleted paths' --ticket-file ticket
printf '%s%s\n- Broken: deferred -> later\n%s\n' "$summary" "$coverage" "$proof" > body || exit 1
reject 'Invalid Ticket coverage line'
printf '%s%s\n\n%s\n{{SUMMARY}}\n' "$summary" "$coverage" "$proof" > body || exit 1
reject 'Replace the template placeholders in the PR body'
printf '%s%s\n\n<details><summary>Logs</summary>\n\n%s\n</details>\n' "$summary" "$coverage" "$proof" > body || exit 1
check || exit 1
printf '%s%s\n\n<summary of change>\n%s\n' "$summary" "$coverage" "$proof" > body || exit 1
reject 'Replace the template placeholders in the PR body'
printf '%s~~~markdown\n%s\n~~~\n%s\n' "$summary" "$coverage" "$proof" > body || exit 1
reject 'Missing Ticket coverage bullets'
printf '%s    ## Ticket coverage\n    - Verify: done\n    %s\n' "$summary" "$proof" > body || exit 1
reject 'Missing Ticket coverage bullets'
printf '%s%s\n- Check local body: deferred -> %s-2\n\n%s\n' "$summary" "$coverage" "$JIRA_PROJECT_KEY" "$proof" > body || exit 1
reject 'Duplicate Ticket coverage item'
printf '%s%s\n\n## RED → GREEN\n%s\n' "$summary" "$coverage" 'The fixture failed before the fix and passed afterward.' > body || exit 1
check || exit 1
{ printf '%s%s\n\n' "$summary" "$coverage" && cat <<'EOF'; } > body || exit 1
## RED -> GREEN
> ```text
> Example failure and pass output
> ```
EOF
reject 'Code changes need nonempty RED -> GREEN proof'
printf '%s\n' 'The fixture failed before the fix and passed afterward.' >> body || exit 1
check || exit 1
printf '%s\n\n%s\n' "$coverage" "$proof" > body || exit 1
reject "user-summary: no '## User summary' section"
printf '%s\n\n%s\n\n%s' "$coverage" "$proof" "$summary" > body || exit 1
reject "user-summary: '## User summary' must be the first heading of the body"
tick=$'\x60'
fence="$tick$tick$tick"
printf '%s\n%s%s\n%s\n\n%s\n' "$fence" "$summary" "$fence" "$coverage" "$proof" > body || exit 1
reject "user-summary: no '## User summary' section"
printf '## User summary\nTBC\n\n%s\n\n%s\n' "$coverage" "$proof" > body || exit 1
reject 'user-summary: the user summary is still a placeholder'
printf '## User summary\n- %sscripts/a.sh%s d01b28a9a\n- scripts/b/c.py %s-1 #12\n\n%s\n\n%s\n' "$tick" "$tick" "$JIRA_PROJECT_KEY" "$coverage" "$proof" > body || exit 1
reject 'user-summary: the user summary needs at least 5 plain words'
printf '%s%s\n\n%s\n' "$summary" "$coverage" "$proof" > body || exit 1
check || exit 1
mkdir -p "$scratch/scripts/ci" "$scratch/scripts/lib" "$scratch/scripts/hooks" || exit 1
cp "$here/check-pr-body-local.sh" "$scratch/scripts/ci/" || exit 1
cp "$here/../hooks/check-commit-msg.sh" "$scratch/scripts/hooks/" || exit 1
cp -R "$here/../lib/." "$scratch/scripts/lib/" || exit 1
rm -f "$scratch/scripts/lib/pr_user_summary.py" || exit 1
rc=0
out=$(bash "$scratch/scripts/ci/check-pr-body-local.sh" title body 2>&1) || rc=$?
{ [ "$rc" -eq 2 ] && case "$out" in *'cannot run the user-summary check'*) true ;; *) false ;; esac; } || { echo "expected exit 2 without the helper, got $rc: $out" >&2; exit 1; }
cp "$here/../lib/pr_user_summary.py" "$scratch/scripts/lib/" || exit 1
bash "$scratch/scripts/ci/check-pr-body-local.sh" title body || exit 1
printf '\n' >> title || exit 1
reject 'Expected a single nonempty PR title'
printf 'bad title\n' > title || exit 1
reject 'type(scope)'
echo 'offline body checks passed'
