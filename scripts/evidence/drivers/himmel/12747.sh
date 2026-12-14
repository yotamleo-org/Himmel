#!/usr/bin/env bash
# evidence: the LLM health budget holds a run to 0.05 USD and refuses an over-budget or malformed request before it reaches the provider
# not-shown: a paid call to any provider, the claude-probe network namespace and the openai, gemini and openrouter launchers
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup error: $1"; exit 2; }

mod="scripts/verify/llm-health-budget.mjs"
[ -f "$mod" ] || fail "no budget module in the checkout, so nothing enforces the 0.05 USD ceiling"

w="$(mktemp -d "${TMPDIR:?}/ev-12747.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone under the recorder's private TMPDIR
trap 'rm -rf "$w"' EXIT

export HIMMEL_PROBE_BUDGET_DIR="$w/books"
HIMMEL_PROBE_NOW="$(node -e 'process.stdout.write(String(Date.parse("2026-12-14T00:00:00Z")))')" || setup "no node"
export HIMMEL_PROBE_NOW
head="$(printf 'a%.0s' {1..40})"
all="openrouter,anthropic,openai,gemini"

budget() { node "$mod" "$@" >"$w/out" 2>"$w/err"; }

budget init || fail "the ledger could not be created"

refused() {
    local label="$1" rc
    shift
    budget "$@"
    rc=$?
    [ "$rc" -eq 2 ] || fail "$label was not refused (exit $rc)"
    echo "$label: $(cat "$w/err")"
}

refused "limit above 0.05 USD" reserve --run r0 --head "$head" --providers "$all" --limit-micro 50001
refused "plan above its limit" reserve --run r0 --head "$head" --providers "$all" --limit-micro 40000
budget reserve --run r1 --head "$head" --providers "$all" || fail "a plan inside 0.05 USD was refused"
node -e 'const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log("plan inside the ceiling: reserved " + r.reserved_micro + " micro-USD of 50000");process.exit(r.reserved_micro===50000?0:1)' "$w/out" \
    || fail "the reserved total is not 50000 micro-USD"

cat >"$w/wire.mjs" <<'JS'
import { createServer } from 'node:http';
import { pathToFileURL } from 'node:url';
const { openProbe, createRelay } = await import(pathToFileURL(process.argv[2]).href);

let forwarded = 0;
const model = 'claude-haiku-5-5';
const upstream = createServer((req, res) => {
  req.resume();
  req.on('end', () => {
    forwarded += 1;
    res.writeHead(200, { 'content-type': 'application/json', 'request-id': 'req-fixture' });
    res.end(JSON.stringify({ id: 'msg-fixture', model, stop_reason: 'end_turn', usage: { input_tokens: 10, output_tokens: 5 } }));
  });
});
const listen = (s) => new Promise((done) => s.listen(0, '127.0.0.1', () => done(`http://127.0.0.1:${s.address().port}`)));
const base = await listen(upstream);

const key = ['sk', 'test', 'dummy'].join('-');
const env = { ...process.env, HIMMEL_PROBE_RUN: 'r1', HIMMEL_PROBE_HEAD: process.argv[3] };
const probe = openProbe(env, { provider: 'anthropic', model, upstream: base, key });
const { server } = createRelay({ probe, key, capability: 'relay-fixture', job: 'j1', upstream: base });
const relay = await listen(server);

const good = { model, max_tokens: 64, messages: [{ role: 'user', content: 'ping' }] };
let ok = true;
async function send(label, body, status, sends) {
  const res = await fetch(`${relay}/v1/messages`, { method: 'POST', headers: { 'x-api-key': 'relay-fixture' }, body: JSON.stringify(body) });
  const reply = await res.json();
  console.log(`${label}: HTTP ${res.status}, provider calls ${forwarded}${reply.error ? `, ${reply.error.message}` : ''}`);
  if (res.status !== status || forwarded !== sends) ok = false;
}
await send('over-budget request', { ...good, messages: [{ role: 'user', content: 'x'.repeat(150_000) }] }, 400, 0);
await send('unknown wire field', { ...good, service_tier: 'priority' }, 400, 0);
await send('output above the cap', { ...good, max_tokens: 65 }, 400, 0);
await send('request inside the envelope', good, 200, 1);
await send('second send on a one-send line', good, 400, 1);

server.close();
upstream.close();
process.exit(ok ? 0 : 1);
JS

node "$w/wire.mjs" "$mod" "$head" 2>"$w/err" || fail "the relay did not hold the wire bounds"
echo "EVIDENCE-CLAIM holds"
exit 0
