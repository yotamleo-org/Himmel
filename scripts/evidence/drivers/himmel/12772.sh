#!/usr/bin/env bash
# evidence: The API judge reads committed code despite a dirty checkout and refuses a tracked symlink.
# verify: fix
# mutate: scripts/api-lane/readonly-tools.mjs::for (const link of links) if (path === link || path.startsWith(link + '/')) deny('symlink denied');
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off
# not-shown: Live requests to https://ai.google.dev/ or https://api.openai.com/, billing and signed verdicts.

if [ ! -f scripts/api-lane/readonly-tools.mjs ]; then
    echo 'EVIDENCE-CLAIM fails: the API judge has no pinned reader'
    exit 1
fi

work=$(mktemp -d "${TMPDIR:?}/judge.XXXXXX") || exit 2 # prim-ok: isolated recorder scratch repository
trap 'rm -rf "$work"' EXIT
git -C "$work" init -q || exit 2
printf 'committed\n' > "$work/code" || exit 2
ln -s code "$work/link" || exit 2
git -C "$work" add -f code link || exit 2
git -C "$work" -c user.name=test -c user.email=ev -c commit.gpgsign=false commit -qm fixture || exit 2
pin=$(git -C "$work" rev-parse HEAD) || exit 2
printf 'dirty\n' > "$work/code" || exit 2

node --input-type=module - "$work" "$pin" <<'JS'
import { readonlyTools, ToolRefusal } from './scripts/api-lane/readonly-tools.mjs';
import { preReservationPathScan } from './scripts/api-lane/gemini-api.mjs';
const [, , toolRoot, toolRef] = process.argv;
const env = process.env;
const session = readonlyTools({ tools: 'Read,Glob,Grep', toolRoot, toolRef }, input =>
  preReservationPathScan({ ...input, env, stationEnv: env, provider: 'openai-api', corpora: ['himmel-code'], purpose: 'inference' }));
const read = path => session.run([{ name: 'Read', args: { path } }])[0];
const code = read('code').trim();
console.log('Working copy: dirty. Pinned read:', code);
let denied = false;
try { read('link'); } catch (e) { if (!(e instanceof ToolRefusal)) throw e; denied = true; }
console.log('Tracked symlink refused:', denied);
if (code !== 'committed' || !denied) {
  console.log('EVIDENCE-CLAIM fails: pinned read or symlink denial failed');
  process.exit(1);
}
console.log('EVIDENCE-CLAIM holds');
JS
