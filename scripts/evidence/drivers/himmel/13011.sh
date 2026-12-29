#!/usr/bin/env bash
# evidence: the command chain's runner leaves a check out when the command lacks that check's word, and keeps it when the word is there
# verify: fix
# mutate: scripts/hooks/run-hook-with-bash.js::return !row.words.some((word) => text.includes(word));
set -u
# not-shown: the switch ships off (https://github.com/yotamleo-org/Himmel); its file is stood in for, so this runs the runner's decision and no chain

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

command -v node >/dev/null 2>&1 || setup "node is absent"
command -v jq >/dev/null 2>&1 || setup "jq is absent"

rc=0
node - "$PWD/scripts/hooks" <<'JS' || rc=$?
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const dir = process.argv[2];
const source = fs.readFileSync(path.join(dir, 'run-hook-with-bash.js'), 'utf8');
const from = source.indexOf('const LEG = [');
if (from < 0) process.exit(3);
const block = source.slice(from, source.indexOf('function runChainMember('));
const switched = { ...fs, readFileSync: () => 'on' };
const api = new Function('fs', 'os', 'path', `${block}; return { subjectCall, subjectAbsent };`)(switched, os, path);
const member = path.join(dir, 'block-fork-sync-pr.sh');
const out = (command) => {
  const call = { tool_name: 'Bash', tool_input: { command } };
  const subject = api.subjectCall(call, JSON.stringify(call));
  return Boolean(subject && subject.on && api.subjectAbsent(member, subject));
};
process.exit(out('ls -la') && !out('gh pr list') && !out('ls | wc') ? 0 : 4);
JS
case "$rc" in
    0) ;;
    3) fail "the runner has no subject table" ;;
    4) fail "the runner's decision differs from the claim" ;;
    *) setup "the decision could not be run (rc $rc)" ;;
esac
echo "without the word: left out; with the word, or a command not read plainly: kept"
echo "EVIDENCE-CLAIM holds"
exit 0
