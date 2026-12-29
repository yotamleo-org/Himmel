#!/usr/bin/env bash
# verify: feature
# evidence: the optional-tools lint refuses a copy id with two owners and a retired copy id that returns, and accepts the committed registry; a symlinked scan root is refused and a locked pointer switch keeps the occupant.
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
import { lstatSync, mkdirSync, readFileSync, readdirSync, realpathSync, symlinkSync } from 'node:fs';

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
const scan = await import(pathToFileURL(join(repo, 'scripts/install/scan-root.mjs')));
const lock = await import(pathToFileURL(join(repo, 'scripts/install/installer-lock.mjs')));
const scratch = realpathSync(process.argv[3]);
mkdirSync(join(scratch, 'root'));
symlinkSync(join(scratch, 'root'), join(scratch, 'alias'));
got.push(`plain root: ${scan.checkScanRoot(join(scratch, 'root')).ok}`, `linked root: ${scan.checkScanRoot(join(scratch, 'alias')).ok}`);
mkdirSync(join(scratch, 'installed'));
await lock.createInstallerLock({ path: join(scratch, 'installer.lock') }).run(() => lock.switchPointer(join(scratch, 'installed'), join(scratch, 'root'), scratch));
got.push(`occupant kept: ${readdirSync(join(scratch, 'bad')).length === 1}`, `pointer linked: ${lstatSync(join(scratch, 'installed')).isSymbolicLink()}`);
console.log(got.join('\n'));
process.exit(got.join(' ') === 'committed-accepted two owners: duplicate-owner returning id: retired-resurrected plain root: true linked root: false occupant kept: true pointer linked: true' ? 0 : 1);
JS

echo "== the registry lint, the scan-root check and a locked pointer switch"
if node "$w/probe.mjs" "$repo" "$w" 2>&1; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: verdicts"
exit 1
