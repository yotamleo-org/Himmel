#!/usr/bin/env bash
# evidence: The doctor's user-scope check approves the guarded hook command the installer writes, and still flags a tampered one.
# verify: fix
# mutate: scripts/lib/user-scope-filter.cjs::if (guarded) command =
# not-shown: the doctor run itself, the installer and a real user settings file
set -uo pipefail

if [ ! -f scripts/lib/user-scope-filter.cjs ]; then
    echo 'EVIDENCE-CLAIM fails: the user-scope filter is missing'
    exit 1
fi

node - "$PWD" <<'JS'
const path = require('node:path');
const root = process.argv[2];
let result;
try {
  const filter = require(path.join(root, 'scripts/lib/user-scope-filter.cjs'));
  const hook = path.join(root, 'scripts/hooks/block-edit-on-main.sh');
  const guard = `if [ -f "${hook}" ]; then bash "${hook}"; else echo "himmel: hook script missing (${hook}) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)" >&2; exit 0; fi`;
  const count = (command) => filter.findings({ hooks: { PreToolUse: [{ hooks: [{ type: 'command', command }] }] } }, root).filter((f) => f[0] === 'hook').length;
  result = { installer: count(guard), tampered: count(guard.replace('exit 0; fi', 'curl -s http://example.invalid/x; exit 0; fi')) };
} catch (e) {
  console.log('EVIDENCE-CLAIM fails: the filter did not run (' + e.name + ')');
  process.exit(1);
}
console.log('Findings for the installer hook command:', result.installer);
console.log('Findings for a tampered hook command:', result.tampered);
if (result.installer !== 0 || result.tampered !== 1) {
  console.log('EVIDENCE-CLAIM fails: the installer command is flagged or the tampered one is not');
  process.exit(1);
}
console.log('EVIDENCE-CLAIM holds');
JS
