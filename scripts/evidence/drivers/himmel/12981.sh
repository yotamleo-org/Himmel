#!/usr/bin/env bash
# evidence: the two API lane JSON price files are gone and the OpenAI and Gemini lane budgets price every lane model from model-prices.tsv, the table the statusline and cost screen read
# mutate: scripts/verify/llm-health-budget.mjs::try { row = apiPriceFor(provider, model, loadPrices()); } catch { refuse('price table is unreadable'); }
# not-shown: a launcher settling a live call (it needs a provider key and network) and the statusline and cost screen rendering
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

for f in scripts/api-lane/openai-prices.json scripts/api-lane/gemini-prices.json; do
    [ ! -e "$f" ] || fail "$f is still a price store beside scripts/lanes/lib/model-prices.tsv"
done

out="$(node --input-type=module - <<'JS' 2>&1
import { readdirSync, readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const mp = await import(pathToFileURL(resolve('scripts/lanes/model-price.mjs')));
const B = await import(pathToFileURL(resolve('scripts/verify/llm-health-budget.mjs')));
const rows = mp.loadPrices();
if (typeof mp.apiPriceFor !== 'function') { console.log('FAIL model-price.mjs has no API lane lookup'); process.exit(0); }
let n = 0;
for (const lane of ['openai', 'gemini']) {
  const lanes = rows.filter((r) => r.api?.lane === lane);
  if (lanes.length === 0) { console.log(`FAIL no ${lane} lane row in model-prices.tsv`); process.exit(0); }
  for (const r of lanes) {
    const now = Date.parse(`${r.api.asOf}T12:00:00Z`);
    let p;
    try { p = B.priceFor(lane, r.prefix, now); } catch (e) { console.log(`FAIL ${lane} ${r.prefix}: ${e.message}`); process.exit(0); }
    const want = [BigInt(Math.round(r.input * 1000)), BigInt(Math.round(r.output * 1000))];
    if (p.input !== want[0] || p.output !== want[1]) { console.log(`FAIL ${lane} ${r.prefix} budget ${p.input}/${p.output} != table ${want[0]}/${want[1]}`); process.exit(0); }
    if (mp.priceFor(r.prefix, rows) !== r) { console.log(`FAIL ${r.prefix} prefix-matches another row first`); process.exit(0); }
    n += 1;
  }
  const s = lanes[0];
  console.log(`${lane}: ${lanes.length} models; ${s.prefix} budget=table input ${s.input} output ${s.output} USD/1M as of ${s.api.asOf}`);
}
const files = ['scripts/lanes/model-price.mjs', 'scripts/verify/llm-health-budget.mjs', 'scripts/config-ui/cost.ts',
  ...readdirSync('scripts/api-lane').filter((f) => f.endsWith('.mjs')).map((f) => join('scripts/api-lane', f))];
const readers = files.filter((p) => /(openai|gemini)-prices\.json|\$\{provider\}-prices\.json/.test(readFileSync(p, 'utf8')));
if (readers.length) { console.log(`FAIL still reading a JSON price file: ${readers.join(', ')}`); process.exit(0); }
console.log(`OK ${n} lane models priced from the one table; no reader opens a JSON price file`);
JS
)"
rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || fail "the pricing probe exited $rc"
case "$out" in *FAIL*) fail "$(grep -m1 FAIL <<<"$out")" ;; esac
grep -q '^OK ' <<<"$out" || fail "the pricing probe printed no verdict"
echo "EVIDENCE-CLAIM holds"
exit 0
