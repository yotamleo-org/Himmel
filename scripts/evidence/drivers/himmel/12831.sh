#!/usr/bin/env bash
# evidence: A default GPT critic on a spent Codex bank gets the funded OpenAI API lane, and is refused naming both banks without credit or without egress.
# not-shown: A billed OpenAI call and macOS.
# mutate: scripts/lanes/route.mjs::const fell = openaiApiFallback(
set -u
umask 077
work=$(mktemp -d "${TMPDIR:?}/api-fallback.XXXXXX") || exit 2 # prim-ok: private recorder sandbox
export HOME="$work" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$work/no-lane-policy.json"
trap 'rm -rf "$work"' EXIT
cat >"$work/probe.mjs" <<'JS'
import { writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
const [work, model] = process.argv.slice(2);
const { collect, decide, loadTable } = await import(pathToFileURL(resolve('scripts/lanes/route.mjs')).href);
const table = loadTable();
const ask = { kind: 'critic-plan', provider: 'openai-codex' };
const run = (cap, cls) => {
  const config = join(work, `roster-${cap}.json`);
  writeFileSync(config, JSON.stringify({ version: 1, ledger_path: join(work, `ledger-${cap}.json`), accounts: { A: { organization_id: 'org-a', cycle_id: 'c1', cap_usd: cap } } }));
  const full = { ...ask, class: cls };
  const snapshot = collect(full, { table, deps: {
    env: { HIMMEL_API_LANE: 'on', HIMMEL_OPENAI_ACCOUNT: 'A', HIMMEL_OPENAI_CREDIT_CONFIG: config, ROUTE_SPARE_READING_FILE: join(work, 'none') },
    ctx: { env: {}, pathHas: (c) => c === 'codex', installed: {} },
    statuses: new Map([['codex-t3', { guardState: 'spent' }]]),
    providerHealth: {},
  } });
  const r = decide(table, snapshot, full);
  console.log(`cap=${cap} class=${cls}: ${r.refusal ? `refused: ${r.next}` : `lane=${r.lane} model=${r.model}`}`);
  return r;
};
const funded = run('5.000000', 'himmel-code');
const empty = run('0.000000', 'himmel-code');
const denied = run('5.000000', 'handover-state');
const holds = funded.lane === 'openai-api' && funded.model === model
  && empty.refusal === 'bank-spent' && /openai-codex/.test(empty.next) && /OpenAI API/.test(empty.next)
  && denied.refusal === 'bank-spent' && /egress/.test(denied.next);
process.exit(holds ? 0 : 1);
JS
model=$(HIMMEL_CONFIG_DIR="$work" node scripts/lib/supported-models.cjs nearest --model gpt)
[ -n "$model" ] || { echo "EVIDENCE-CLAIM fails: setup: the model list names no default GPT model"; exit 1; }
if HIMMEL_CONFIG_DIR="$work" HIMMEL_PROVIDER_HEALTH="$work/health" node "$work/probe.mjs" "$work" "$model"; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: no OpenAI API fallback, or a refusal that does not hold"
exit 1
