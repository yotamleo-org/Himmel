#!/usr/bin/env bash
# evidence: the LLM health command sends nothing unless a live billed run is asked for in full, refuses a cap above 0.05 USD, and against local stubs runs the OpenRouter and OpenAI launchers in turn to settled receipts
# not-shown: a paid call to any provider, the anthropic and gemini routes, the installed claude CLI and ingestion into Tool Health
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup error: $1"; exit 2; }

cli="scripts/verify/llm-health.mjs"
[ -f "$cli" ] || fail "no health command in the checkout, so no run is gated, capped or receipted"

w="$(mktemp -d "${TMPDIR:?}/ev-12747.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone under the recorder's private TMPDIR
trap 'rm -rf "$w"' EXIT

[ -e .git ] || { git init -q && git -c user.name=evidence -c user.email=evidence commit -q --allow-empty -m evidence; } >/dev/null 2>&1 || setup "no git head in the archive tree"

cat >"$w/run.mjs" <<'JS'
import { spawn } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const w = process.argv[2];
const B = await import(pathToFileURL(resolve('scripts/verify/llm-health-budget.mjs')));
const now = Date.parse('2026-12-14T00:00:00Z');
const key = ['sk', 'test', 'dummy'].join('-');
const router = 'anthropic/claude-haiku-5.5';
const hits = [];
const event = (type, o) => `event: ${type}\ndata: ${JSON.stringify({ type, ...o })}\n\n`;
const server = createServer((req, res) => {
  let raw = '';
  req.on('data', (c) => { raw += c; });
  req.on('end', () => {
    const json = (o) => { res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(o)); };
    if (req.url.endsWith('/credits')) return json({ data: { total_credits: 21, total_usage: 1 } });
    if (req.url.endsWith('/key')) return json({ data: { limit: null, limit_remaining: null } });
    if (req.url === '/api/v1/messages') {
      hits.push('openrouter');
      res.writeHead(200, { 'content-type': 'text/event-stream' });
      const answered = JSON.parse(raw).messages.some((m) => Array.isArray(m.content) && m.content.some((b) => b.type === 'tool_result'));
      const block = answered
        ? event('content_block_start', { index: 0, content_block: { type: 'text', text: '' } }) + event('content_block_delta', { index: 0, delta: { type: 'text_delta', text: 'ok' } })
        : event('content_block_start', { index: 0, content_block: { type: 'tool_use', id: 'toolu-fixture', name: 'Read', input: {} } })
          + event('content_block_delta', { index: 0, delta: { type: 'input_json_delta', partial_json: JSON.stringify({ file_path: /Read tool once on (\S+) /.exec(raw)[1] }) } });
      return res.end(event('message_start', { message: { id: 'msg-fixture', model: router, usage: { input_tokens: 100, output_tokens: 2 } } }) + block + event('content_block_stop', { index: 0 })
        + event('message_delta', { delta: { stop_reason: answered ? 'end_turn' : 'tool_use' }, usage: { output_tokens: 2 } }) + event('message_stop', {}));
    }
    hits.push('openai');
    const text = /health-[0-9a-f]{12}/.exec(raw)?.[0] ?? 'none';
    return json({ id: 'resp-fixture', model: JSON.parse(raw).model, status: 'completed', service_tier: 'default',
      output: [{ type: 'message', content: [{ type: 'output_text', text }] }], usage: { input_tokens: 20, output_tokens: 5 } });
  });
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const url = `http://127.0.0.1:${server.address().port}`;

const bin = join(w, 'bin');
const home = join(w, 'home');
const roster = join(w, 'openai');
for (const dir of [bin, roster, join(home, '.claude')]) mkdirSync(dir, { recursive: true });
writeFileSync(join(home, '.claude', 'settings.json'), '{}');
writeFileSync(join(roster, 'config.json'), JSON.stringify({ version: 1, ledger_path: join(roster, 'ledger.json'),
  accounts: { A: { organization_id: 'org-a', cycle_id: 'cycle-a', cap_usd: '1.00' } } }));
writeFileSync(join(roster, 'key-A.env'), `${['OPENAI', 'API', 'KEY'].join('_')}=${key}\n`, { mode: 0o600 });
writeFileSync(join(bin, 'claude'), `#!/usr/bin/env node
const prompt = require('node:fs').readFileSync(0, 'utf8');
const canary = /Read tool once on (\\S+) /.exec(prompt)[1];
const turn = (sse) => {
  const t = { id: null, json: '', text: '' };
  for (const line of sse.split('\\n')) {
    if (!line.startsWith('data:')) continue;
    const e = JSON.parse(line.slice(5));
    if (e.type === 'content_block_start' && e.content_block.type === 'tool_use') t.id = e.content_block.id;
    if (e.type === 'content_block_delta') { t.json += e.delta.partial_json ?? ''; t.text += e.delta.text ?? ''; }
  }
  return t;
};
(async () => {
  const seen = process.env;
  const post = async (messages) => {
    const res = await fetch(seen.ANTHROPIC_BASE_URL + '/v1/messages', { method: 'POST', headers: { authorization: 'Bearer ' + seen.ANTHROPIC_AUTH_TOKEN },
      body: JSON.stringify({ model: seen.ANTHROPIC_MODEL, max_tokens: 192, messages, tools: [{ name: 'Read', input_schema: {} }], stream: true }) });
    const text = await res.text();
    if (res.status !== 200) process.exit(1);
    return turn(text);
  };
  const user = { role: 'user', content: prompt };
  const call = await post([user]);
  const last = await post([user, { role: 'assistant', content: [{ type: 'tool_use', id: call.id, name: 'Read', input: JSON.parse(call.json) }] },
    { role: 'user', content: [{ type: 'tool_result', tool_use_id: call.id, is_error: true, content: 'File does not exist.' }] }]);
  const emit = (o) => console.log(JSON.stringify(o));
  emit({ type: 'assistant', message: { content: [{ type: 'tool_use', id: call.id, name: 'Read', input: { file_path: canary } }] } });
  emit({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: call.id, is_error: true, content: 'File does not exist.' }] } });
  emit({ type: 'result', subtype: 'success', is_error: false, result: last.text });
})();
`, { mode: 0o700 });

const books = join(w, 'books');
B.init(books, now);
const env = { PATH: `${bin}:${process.env.PATH}`, HOME: home, TMPDIR: w, HIMMEL_API_LANE: 'on', HIMMEL_PROBE_BUDGET_DIR: books, HIMMEL_PROBE_NOW: String(now),
  OPENROUTER_API_KEY: key, HIMMEL_PROBE_OPENROUTER_UPSTREAM: url, OPENROUTER_API_BASE: `${url}/api/v1`,
  HIMMEL_OPENAI_ACCOUNT: 'A', HIMMEL_OPENAI_CREDIT_CONFIG: join(roster, 'config.json'), HIMMEL_OPENAI_BASE_URL: `${url}/v1` };
const cli = (args) => new Promise((done) => {
  const child = spawn(process.execPath, ['scripts/verify/llm-health.mjs', ...args], { env });
  let out = '', err = '';
  child.stdout.on('data', (c) => { out += c; });
  child.stderr.on('data', (c) => { err += c; });
  child.on('close', (code) => done({ code, out, err }));
});
const reserved = () => Object.keys(JSON.parse(readFileSync(join(books, 'ledger.json'), 'utf8')).runs).length;

let ok = true;
async function expect(label, args, code) {
  const r = await cli(args);
  console.log(`${label}: exit ${r.code}, provider calls ${hits.length}, reserved runs ${reserved()}`);
  const shown = (l) => { const m = /^llm-health-receipt: (.*)$/.exec(l); if (!m) return l; const x = JSON.parse(m[1]); return `receipt ${x.provider} ${x.status} http ${x.http_status}`; };
  console.log(r.err.split('\n').filter((l) => /^(llm-health|openrouter|anthropic|openai|gemini)/.test(l)).map(shown).join('\n'));
  if (r.code !== code) ok = false;
  return r;
}
const quiet = () => { if (hits.length || reserved()) ok = false; };
await expect('default plan', [], 0);
await expect('live without billed', ['--live', '--configured', '--max-run-usd', '0.05'], 2);
await expect('live without configured', ['--live', '--billed', '--max-run-usd', '0.05'], 2);
await expect('cap above 0.05 USD', ['--live', '--billed', '--configured', '--max-run-usd', '0.06'], 2);
quiet();
const run = await expect('local stub run', ['--live', '--billed', '--configured', '--max-run-usd', '0.05'], 0);
if (hits.join() !== 'openrouter,openrouter,openai' || JSON.parse(run.out || '{}').verdict !== 'PASS') ok = false;
server.closeAllConnections();
server.close();
process.exit(ok ? 0 : 1);
JS

node "$w/run.mjs" "$w" || fail "the command did not hold its offline contract"
echo "EVIDENCE-CLAIM holds"
exit 0
