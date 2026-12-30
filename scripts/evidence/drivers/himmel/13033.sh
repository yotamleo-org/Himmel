#!/usr/bin/env bash
# verify: feature
# evidence: the optional-tools lint refuses a copy id with two owners and a retired copy id that returns, and accepts the committed registry.
# mutate: scripts/install/optional-tools-lint.mjs::if (retired.has(id)) errors.push(`retired-resurrected: ${id} is in retiredCopies and may never return`);
set -u
# not-shown: a live installer run, the station cache, a live control or telemetry database, and the installer's use of fs.rename (https://nodejs.org/api/fs.html#fspromisesrenameoldpath-newpath) during a real activation

repo="$PWD"
[ -f "$repo/scripts/install/optional-tools-lint.mjs" ] || { echo "setup: no lint"; echo "EVIDENCE-CLAIM fails: no-lint"; exit 1; }
command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT

cat >"$w/probe.mjs" <<'JS'
import { pathToFileURL } from 'node:url';
import { join } from 'node:path';
import { readFileSync } from 'node:fs';

const repo = process.argv[2];
const lint = await import(pathToFileURL(join(repo, 'scripts/install/optional-tools-lint.mjs')));
const load = (path) => JSON.parse(readFileSync(join(repo, path), 'utf8'));
const real = load(lint.REGISTRY);
const committed = lint.lintRegistry({
  registry: real,
  named: lint.namedByRegistries({
    claude: load('scripts/lanes/plugin-profiles.json'),
    codex: load('scripts/codex/codex-profiles.json'),
    agy: load('scripts/t3/antigravity-profiles.json'),
  }),
});
const named = { plugins: new Set(), skills: new Set(['a']), mcp: new Set() };
const registry = (core, retiredCopies) => ({ schema: 1, core: { plugins: [], skills: core, mcp: [] }, tools: [], retiredCopies });
const twice = registry(['a'], []);
twice.tools = [{ ...real.tools[0], provides: { plugins: [], skills: ['a'], mcp: [] } }];
const codes = (r) => lint.lintRegistry({ registry: r, named }).map((e) => e.split(':')[0]).join(',') || 'accepted';
const got = [committed.length ? 'committed-refused' : 'committed-accepted', `two owners: ${codes(twice)}`, `returning id: ${codes(registry(['a'], ['skills:a']))}`];
console.log(got.join('\n'));
process.exit(got.join(' ') === 'committed-accepted two owners: duplicate-owner returning id: retired-resurrected' ? 0 : 1);
JS

echo "== the registry lint"
if node "$w/probe.mjs" "$repo" 2>&1; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: verdicts"
exit 1
