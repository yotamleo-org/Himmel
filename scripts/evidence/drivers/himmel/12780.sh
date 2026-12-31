#!/usr/bin/env bash
# evidence: A judge recovers from a missing file, reads one pinned line and still refuses traversal.
# verify: fix
# mutate: scripts/api-lane/readonly-tools.mjs::lines.push(offset === 1 && limit === undefined ? blob : blob.split('\n').slice(offset - 1, end).join('\n'));
# not-shown: Live requests to https://ai.google.dev/ or https://api.openai.com/, continuation tokens, billing, vault checks and verdict signing.
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off

work=$(mktemp -d "${TMPDIR:?}/judge.XXXXXX") || exit 2 # prim-ok: isolated recorder scratch repository
trap 'rm -rf "$work"' EXIT
git -C "$work" init -q || exit 2
printf 'first\nsecond\nthird\n' > "$work/code" || exit 2
git -C "$work" add code || exit 2
git -C "$work" -c user.name=test -c user.email=ev -c commit.gpgsign=false commit -qm fixture || exit 2
pin=$(git -C "$work" rev-parse HEAD) || exit 2
printf 'dirty\n' > "$work/code" || exit 2

node --input-type=module - "$work" "$pin" <<'JS'
import { readonlyTools, ToolRefusal } from './scripts/api-lane/readonly-tools.mjs';
import { preReservationPathScan } from './scripts/api-lane/gemini-api.mjs';
const [, , toolRoot, toolRef] = process.argv;
const env = process.env;
const session = readonlyTools({ tools: 'Read,Glob,Grep', toolRoot, toolRef }, input =>
  preReservationPathScan({ ...input, env, stationEnv: env, provider: 'google-gemini-api', corpora: ['himmel-code'], purpose: 'inference' }));
const read = args => session.run([{ name: 'Read', args }])[0];
let missing, line, denied = false;
try {
  missing = read({ path: 'missing' });
  line = read({ path: 'code', offset: 2, limit: 1 });
} catch (e) {
  if (!(e instanceof ToolRefusal)) throw e;
  console.log('Judge stopped on a recoverable read.');
}
try { read({ path: '../code' }); } catch (e) { if (!(e instanceof ToolRefusal)) throw e; denied = true; }
console.log('Missing file:', missing);
console.log('Second line:', line);
console.log('Traversal refused:', denied);
if (!missing?.startsWith('TOOL-ERROR: ') || line !== 'second' || !denied) {
  console.log('EVIDENCE-CLAIM fails: recovery, line selection or traversal refusal failed');
  process.exit(1);
}
console.log('EVIDENCE-CLAIM holds');
JS
