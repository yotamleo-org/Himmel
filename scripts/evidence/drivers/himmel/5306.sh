#!/usr/bin/env bash
# evidence: The jira subdir CLAUDE.md names the Jira CLI by the primary-checkout absolute path form, the hooks CLAUDE.md records no dated hook entry count and prints the counts with a live command, and the himmel-update command has no project mirror beside the plugin copy.
# not-shown: A worktree session reading the subdir files at edit time.
# mutate: scripts/test-himmel-update-no-mirror.sh::PLUGIN_DIR="marketplace/plugins/himmel-ops"
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

jira_dir=scripts/jira
hooks_dir=scripts/hooks
jira_md="$jira_dir"/CLAUDE.md
hooks_md="$hooks_dir"/CLAUDE.md
[ -f "$jira_md" ] && [ -f "$hooks_md" ] || fail "a CLAUDE.md under test is missing"

grep -qF 'node <primary-checkout>/scripts/jira/dist/index.js <op>' "$jira_md" \
    || fail "$jira_md does not name the Jira CLI by the primary-checkout path"
if grep -nE '(^|[^>/a-z-])node scripts/jira/dist/' "$jira_md"; then
    fail "$jira_md still names a relative scripts/jira/dist path"
fi
echo "jira CLAUDE.md: $(grep -F -m1 'node <primary-checkout>/scripts/jira/dist/index.js' "$jira_md")"

if grep -nE 'entries \([0-9]{4}-[0-9]{2}-[0-9]{2}\)' "$hooks_md"; then
    fail "$hooks_md still carries a dated entry count column"
fi
count_js="import {EXPECTED_SCRIPT_ORDER as a} from './$hooks_dir/wire-hook-bash.mjs'; import {EXPECTED_HOOKS as b} from './$hooks_dir/wire-plugin-hook-bash.mjs'; console.log('project', a.length, 'plugin', b.length)"
grep -qF -- "node --input-type=module -e \"$count_js\"" "$hooks_md" \
    || fail "$hooks_md names no live command that prints the hook counts"
count_out="$(node --input-type=module -e "$count_js" 2>&1)" || fail "the documented count command fails: $count_out"
printf '%s\n' "$count_out" | grep -qE '^project [0-9]+ plugin [0-9]+$' \
    || fail "the documented count command prints no counts: $count_out"
echo "hooks CLAUDE.md: no dated count; live command prints: $count_out"

out="$(bash scripts/test-himmel-update-no-mirror.sh 2>&1)"
rc=$?
echo "mirror test exit code: $rc, last line: $(printf '%s\n' "$out" | tail -n 1)"
[ "$rc" -eq 0 ] || fail "the himmel-update mirror test does not pass"

echo "EVIDENCE-CLAIM holds"
