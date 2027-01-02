#!/usr/bin/env bash
# evidence: The jira subdir CLAUDE.md names no relative path to the Jira CLI, the hooks CLAUDE.md records no dated hook entry count, and the himmel-update command has no project mirror beside the plugin copy.
# not-shown: A worktree session reading the subdir files at edit time.
# mutate: scripts/test-himmel-update-no-mirror.sh::PLUGIN_DIR="marketplace/plugins/himmel-ops"
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

jira_dir=scripts/jira
hooks_dir=scripts/hooks
jira_md="$jira_dir"/CLAUDE.md
hooks_md="$hooks_dir"/CLAUDE.md
[ -f "$jira_md" ] && [ -f "$hooks_md" ] || fail "a CLAUDE.md under test is missing"

if grep -nE '(^|[^>/a-z-])node scripts/jira/dist/' "$jira_md"; then
    fail "$jira_md still names a relative scripts/jira/dist path"
fi
if grep -nE 'entries \([0-9]{4}-[0-9]{2}-[0-9]{2}\)' "$hooks_md"; then
    fail "$hooks_md still carries a dated entry count column"
fi
out="$(bash scripts/test-himmel-update-no-mirror.sh 2>&1)"
rc=$?
echo "mirror test exit code: $rc, last line: $(printf '%s\n' "$out" | tail -n 1)"
[ "$rc" -eq 0 ] || fail "the himmel-update mirror test does not pass"

echo "EVIDENCE-CLAIM holds"
