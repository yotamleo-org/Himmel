#!/usr/bin/env bash
# evidence: a key without the write permission is refused, a key with it gets "waiting", and the notes folder stays byte for byte the same.
# verify: feature
# mutate: marketplace/plugins/luna-mcp/src/core/dispatch.ts::"this key may not write"
# not-shown: the HTTP and MCP routes and the key tool (https://modelcontextprotocol.io/specification)
# not-shown: the argument schemas and the YAML library, both replaced by small stand-ins here (https://zod.dev, https://eemeli.org/yaml)
# not-shown: the secret scan, replaced by one that finds nothing (https://github.com/gitleaks/gitleaks)
# not-shown: the job that later puts a waiting write into the notes folder
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$PWD"
src="$repo/marketplace/plugins/luna-mcp/src"
[ -f "$src/core/dispatch.ts" ] || fail "no notes service"
w="$(mktemp -d "${TMPDIR:?}/ev-11385.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib (https://github.com/containers/bubblewrap)
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)"
notes="30-Resources"
mkdir -p "$w/vault/$notes" "$w/outbox"
printf '# Plan\n\n## Tasks\n- one\n' > "$w/vault/$notes/plan.md"

cat > "$w/hooks.mjs" <<'EOF'
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { registerHooks } from 'node:module';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
const src = process.env.EV_SRC;
const dir = process.env.EV_WORK;
const names = new Set();
for (const f of readdirSync(src, { recursive: true })) {
  if (!String(f).endsWith('.ts')) continue;
  for (const m of readFileSync(join(src, String(f)), 'utf8').matchAll(/\bz\.([a-zA-Z]+)\b/g)) names.add(m[1]);
}
for (const t of ['infer', 'input', 'output']) names.delete(t);
const zod = [
  "const ok = (data) => ({ success: true, data });",
  "const chain = new Proxy(function () {}, {",
  "  get: (_, p) => p === 'safeParse' ? ok : p === 'parse' ? (d) => d : p === 'then' || typeof p === 'symbol' ? undefined : chain,",
  "  apply: () => chain,",
  "});",
  ...[...names].map((n, i) => `const v${i} = chain; export { v${i} as ${n} };`),
];
const yaml = [
  "const value = (s) => { try { return JSON.parse(s); } catch { return s; } };",
  "export const parseDocument = (s) => ({ errors: [], warnings: [], toJS: () => Object.fromEntries(",
  "  s.split('\\n').filter((l) => l.includes(': ')).map((l) => [l.slice(0, l.indexOf(': ')), value(l.slice(l.indexOf(': ') + 2))])) });",
  "export const stringify = (o) => Object.entries(o).map(([k, v]) => `${k}: ${JSON.stringify(v)}`).join('\\n') + '\\n';",
];
const sdk = ['OAuthError', 'OAuthErrorCode', 'requireBearerAuth', 'validateHostHeader', 'validateOriginHeader', 'createMcpHandler', 'McpServer']
  .map((n) => `export class ${n} {}`);
const stubs = {};
for (const [spec, file, lines] of [['zod', 'zod.mjs', zod], ['yaml', 'yaml.mjs', yaml], ['@modelcontextprotocol/server', 'sdk.mjs', sdk]]) {
  writeFileSync(join(dir, file), lines.join('\n'));
  stubs[spec] = pathToFileURL(join(dir, file)).href;
}
registerHooks({
  resolve(spec, ctx, next) {
    if (stubs[spec]) return { url: stubs[spec], shortCircuit: true };
    try { return next(spec, ctx); } catch (e) {
      if (spec.endsWith('.js')) return next(`${spec.slice(0, -3)}.ts`, ctx);
      throw e;
    }
  },
});
EOF

cat > "$w/run.mjs" <<'EOF'
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
const repo = process.env.EV_REPO;
const dir = process.env.EV_WORK;
const load = (p) => import(pathToFileURL(join(process.env.EV_SRC, p)).href);
const { dispatch } = await load('core/dispatch.ts');
const { createOutbox } = await load('outbox.ts');
const { createAudit } = await load('audit.ts');
const { createEgress } = await load('egress.ts');
const { RateLimiter } = await load('qmd-proxy.ts');
const vault = join(dir, 'vault');
const limiter = () => new RateLimiter(100, 60000, Date.now);
const deps = {
  roots: new Map([['luna', vault]]), egress: createEgress(repo), qmd: {}, isolated: new Map(),
  limiter: limiter(), writeLimiter: limiter(), now: Date.now,
  outbox: createOutbox(join(dir, 'outbox'), join(dir, 'state.json'), Date.now),
  audit: createAudit({ file: join(dir, 'audit.jsonl'), now: Date.now }),
  scan: { newFindings: async () => [] },
};
const reader = { keyId: 'lk_demo', principal: 'demo', provider: 'xai-grokbot', roles: ['reader'], allowedCollections: ['luna'], allowHandoversRead: false };
const writer = { ...reader, writeCollections: ['luna'] };
const plan = createHash('sha256').update(readFileSync(join(vault, '30-Resources/plan.md'))).digest('hex');
const calls = [
  ['create_note', { path: '30-Resources/new.md', content: 'hello\n' }],
  ['append_note', { path: '30-Resources/plan.md', expectedSha256: plan, heading: '## Tasks', content: '- two\n' }],
];
let bad = 0;
for (const [who, principal, wanted] of [['without the permission', reader, '403 write_forbidden'], ['with the permission', writer, '200 waiting']]) {
  console.log(`== a key ${who}`);
  for (const [op, args] of calls) {
    const out = await dispatch(deps, principal, op, args, 'req');
    const got = `${out.status} ${out.body.ok ? out.body.result.state : out.body.error.code}`;
    console.log(`  ${op}: ${got}`);
    if (got !== wanted) bad += 1;
  }
}
const queued = readdirSync(join(dir, 'outbox')).filter((n) => n.endsWith('.json')).length;
console.log(`writes in the outbox: ${queued}`);
process.exit(bad === 0 && queued === 2 ? 0 : 3);
EOF

snapshot() { (cd "$w/vault" && find . | sort && find . -type f -exec sha256sum {} + | sort -k 2); }
before="$(snapshot)"
EV_REPO="$repo" EV_SRC="$src" EV_WORK="$w" node --no-warnings --import "$w/hooks.mjs" "$w/run.mjs" 2> "$w/err"
rc=$?
[ "$rc" -eq 0 ] || { grep -m 1 -o -E '(Error|ERR_[A-Z_]+)[^/]{0,80}' "$w/err"; fail "the write path did not answer as claimed"; }
[ "$before" = "$(snapshot)" ] || fail "the notes folder changed"
echo "the notes folder is unchanged byte for byte"
echo "EVIDENCE-CLAIM holds"
exit 0
