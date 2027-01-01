#!/usr/bin/env bash
# evidence: dormant lanes route only on an exact opt-in of 1, the two run ledgers declare writer rotation, and the expired release-age rows are gone
# verify: fix
# mutate: scripts/lanes/resolve.mjs::ctx.env?.[lane.dormant.optInEnv] !== '1'
# not-shown: the ledger writers' rollover, critic text, dependency floors, luna-mcp version and marketplace text (their suites do, https://github.com/yotamleo-org/Himmel)
set -u

work="$(mktemp -d "${TMPDIR:?}/ev-13030.XXXXXX")" || exit 2 # prim-ok: isolated driver scratch in the evidence sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$work/no-lane-policy.json"
probe="$work/probe.mjs"

cat >"$probe" <<'JS' || exit 2
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const at = (p) => pathToFileURL(`${process.cwd()}/${p}`).href;
const { collect } = await import(at('scripts/lanes/route.mjs'));
const json = (p) => JSON.parse(readFileSync(p, 'utf8'));
const registry = json('scripts/lanes/lanes.json');
const dormant = registry.lanes.filter((l) => l.dormant);
let bad = dormant.length ? 0 : 1;

for (const value of ['0', 'false', '1']) {
  const env = { OPENROUTER_API_KEY: 'x' };
  for (const l of dormant) env[l.dormant.optInEnv] = value;
  const ctx = { env, pathHas: () => true, installed: { hermes: true } };
  const { lanes } = collect({ kind: 'thinker', spare_no: true }, {
    deps: { registry, ctx, statuses: new Map(), providerHealth: {}, apiUp: false, env: {} },
  });
  const up = dormant.filter((l) => lanes[l.id].up).length;
  const want = value === '1' ? dormant.length : 0;
  console.log(`opt-in ${value}: ${up} of ${dormant.length} dormant lanes up, want ${want}`);
  if (up !== want) bad += 1;
}

const { ledgers } = json('scripts/observability/ledgers.json');
for (const id of ['session-runs', 'flow-runs']) {
  const declared = Boolean(ledgers.find((l) => l.id === id)?.writer_rotation);
  console.log(`${id} declares writer rotation: ${declared}`);
  if (!declared) bad += 1;
}

const expired = readFileSync('scripts/ci/release-age-allow.txt', 'utf8')
  .split('\n')
  .filter((line) => !line.startsWith('#') && /until=2026-(10-28|11-24)/.test(line)).length;
console.log(`expired release-age rows: ${expired}`);
if (expired) bad += 1;
process.exit(bad ? 1 : 0);
JS

if node --input-type=module <"$probe"; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: a dormant lane, ledger entry or release-age row did not match"
exit 1
