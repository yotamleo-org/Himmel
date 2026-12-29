#!/usr/bin/env bash
# evidence: the guard registry reproduces the six hand-kept hook wiring tables: for every table, event and sampled tool, effective() lists the same guards in the same chain order under the same group timeout, and the registry passes its committed schema.
# verify: feature
# mutate: scripts/himmel/registry-effective.mjs::.sort((a, b) => a.order[group.id] - b.order[group.id])
set -u
# not-shown: hand-table entries for dropped platforms (the extractor filters them from both sides), hooks firing in a live harness session (https://code.claude.com/docs/en/hooks), and wiring generated from the registry (slice A2; the hand tables stay live here)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/himmel/registry-effective.mjs ] || fail "no registry-effective.mjs"
[ -f scripts/guardrails/hand-table-extract.mjs ] || fail "no hand-table-extract.mjs"

node --input-type=module <<'JS' || fail "the registry's effective lists do not match the hand tables"
import { basename, join } from 'node:path';
const load = (p) => import(join(process.cwd(), p));
const { extract, TABLES } = await load('scripts/guardrails/hand-table-extract.mjs');
const { effective, loadRegistry, matcherMatches } = await load('scripts/himmel/registry-effective.mjs');

const { validate } = await load('scripts/himmel/testlib-schema-lite.mjs');
const { readFileSync } = await import('node:fs');

const reg = loadRegistry();
const hand = extract();
const idOf = (member) => {
  const hit = reg.guards.find((g) => g.id === member) ?? reg.guards.find((g) => basename(g.script) === member);
  return hit ? hit.id : `unregistered:${member}`;
};
const schema = JSON.parse(readFileSync('scripts/guardrails/guards.schema.json', 'utf8'));
const errors = validate(schema, reg);
console.log(`schema: ${errors.length} errors`);
let bad = errors.length > 0 ? 1 : 0;
for (const t of TABLES) {
  const rows = hand.filter((g) => g.table === t.id);
  let lists = 0;
  let wrong = 0;
  for (const event of new Set(rows.map((g) => g.event))) {
    for (const tool of [null, 'Bash', 'Edit', 'Read', 'Agent', 'UnknownTool']) {
      const want = rows.filter((g) => g.event === event && matcherMatches(g.matcher, tool))
        .flatMap((g) => g.members.map((m) => [g.id, idOf(m), g.timeoutS]));
      const got = effective(reg, { harness: t.harness, event, tool, table: t.id })
        .map((e) => [e.group, e.guard, e.timeoutS]);
      lists += 1;
      if (JSON.stringify(want) !== JSON.stringify(got)) wrong += 1;
    }
  }
  console.log(`${t.id}: ${rows.length} entries, ${lists} lists compared, ${wrong} differ`);
  if (rows.length === 0 || wrong > 0) bad += 1;
}
process.exit(TABLES.length === 6 && bad === 0 ? 0 : 1);
JS

echo "EVIDENCE-CLAIM holds"
