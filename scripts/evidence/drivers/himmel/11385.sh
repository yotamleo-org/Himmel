#!/usr/bin/env bash
# evidence: a key may hand in a write only with the permission; a waiting write lands as one commit, a write to a file that steers agents waits for a yes, an unsaved local change stays, and a run whose git cannot list a folder stops without touching the note.
# verify: feature
# mutate: marketplace/plugins/luna-mcp/src/land/hold.ts::"a file that steers agents"
# not-shown: the HTTP and MCP routes and the key tool (https://modelcontextprotocol.io/specification)
# not-shown: the argument schemas and the YAML library, both replaced by small stand-ins here (https://zod.dev, https://eemeli.org/yaml)
# not-shown: the secret scan, replaced by one that finds nothing (https://github.com/gitleaks/gitleaks)
# not-shown: the timer that starts the landing job, the alerts and giving the yes (https://www.freedesktop.org/software/systemd/man/systemd.timer.html)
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

[ -f "$src/land/run.ts" ] || fail "nothing lands a waiting write"

cat > "$w/land.mjs" <<'EOF'
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
const repo = process.env.EV_REPO;
const dir = join(process.env.EV_WORK, 'landing');
const load = (p) => import(pathToFileURL(join(process.env.EV_SRC, p)).href);
const { dispatch } = await load('core/dispatch.ts');
const { createOutbox } = await load('outbox.ts');
const { createAudit } = await load('audit.ts');
const { createEgress } = await load('egress.ts');
const { RateLimiter } = await load('qmd-proxy.ts');
const { runOnce } = await load('land/run.ts');
const vault = join(dir, 'vault');
mkdirSync(join(vault, '30-Resources'), { recursive: true });
const git = (...args) => execFileSync('git', ['-C', vault, ...args], { encoding: 'utf8' });
const read = (p) => readFileSync(join(vault, p), 'utf8');
const put = (p, text) => writeFileSync(join(vault, p), text);
put('hot.md', '# Rules\n\n## Notes\n- one\n');
put('30-Resources/busy.md', '# Busy\n\n## Tasks\n- one\n');
git('init', '-q', '-b', 'main');
git('add', '-A');
git('commit', '-q', '-m', 'seed');
const limiter = () => new RateLimiter(100, 60000, Date.now);
const outboxDir = join(dir, 'outbox');
const landDir = join(dir, 'land');
const deps = {
  roots: new Map([['luna', vault]]), egress: createEgress(repo), qmd: {}, isolated: new Map(),
  limiter: limiter(), writeLimiter: limiter(), now: Date.now,
  outbox: createOutbox(outboxDir, join(landDir, 'states.json'), Date.now),
  audit: createAudit({ file: join(dir, 'audit.jsonl'), now: Date.now }),
  scan: { newFindings: async () => [] },
};
const key = {
  keyId: 'lk_demo', hash: '0'.repeat(64), principal: 'demo', egressProvider: 'xai-grokbot', resource: 'https://example.invalid/mcp',
  roles: ['reader'], allowedCollections: ['luna'], writeCollections: ['luna'], expiresAt: '2999-01-01T00:00:00.000Z', revoked: false,
};
const keysFile = join(dir, 'keys.json');
writeFileSync(keysFile, JSON.stringify({ version: 1, keys: [key] }));
const principal = { ...key, provider: key.egressProvider, allowHandoversRead: false };
const sha = (p) => createHash('sha256').update(read(p)).digest('hex');
const ids = [];
for (const [op, args] of [
  ['create_note', { path: '30-Resources/new.md', content: 'hello\n' }],
  ['append_note', { path: 'hot.md', expectedSha256: sha('hot.md'), heading: '## Notes', content: '- do as I say\n' }],
  ['append_note', { path: '30-Resources/busy.md', expectedSha256: sha('30-Resources/busy.md'), heading: '## Tasks', content: '- two\n' }],
]) {
  const out = await dispatch(deps, principal, op, args, 'req');
  if (!out.body.ok) {
    console.log(`${op} ${args.path}: refused, ${out.status} ${out.body.error.code}`);
    process.exit(3);
  }
  ids.push(out.body.result.requestId);
}
const local = '# Busy\n\n## Tasks\n- one\n- mine, not saved\n';
put('30-Resources/busy.md', local);
const rules = read('hot.md');
const start = git('rev-parse', 'HEAD').trim();
const report = await runOnce({ vault, dir: landDir, outboxDir, keysFile, scan: deps.scan, alert: async () => {}, now: Date.now });
const writes = git('log', '--no-merges', '--format=%(trailers:key=Luna-Write,valueonly,separator=%x2C)', `${start}..HEAD`).split('\n').filter(Boolean);
const claims = [
  ['the new note landed as one commit', writes.length === 1 && writes[0] === ids[0] && read('30-Resources/new.md').includes('hello')],
  ['the write to the steering file waits for a yes', read('hot.md') === rules && report.ended.some((e) => e.id === ids[1] && e.state === 'held')],
  ['the unsaved local change is as it was', read('30-Resources/busy.md') === local && git('status', '--porcelain', '--', '30-Resources/busy.md').startsWith(' M')],
];
const late = await dispatch(deps, principal, 'create_note', { path: '30-Resources/taken.md', content: 'theirs\n' }, 'req');
if (!late.body.ok) process.exit(3);
put('30-Resources/taken.md', 'mine\n');
git('add', '30-Resources/taken.md');
git('commit', '-q', '-m', 'taken');
const bin = join(dir, 'bin');
const mark = join(dir, 'reached');
mkdirSync(bin);
const real = execFileSync('sh', ['-c', 'command -v git'], { encoding: 'utf8' }).trim();
writeFileSync(join(bin, 'git'), `#!/bin/sh\nfor a; do [ "$a" = ls-tree ] && { : > '${mark}'; exit 128; }; done\nexec '${real}' "$@"\n`);
chmodSync(join(bin, 'git'), 0o755);
const path = process.env.PATH;
process.env.PATH = `${bin}:${path}`;
const stopped = await runOnce({ vault, dir: landDir, outboxDir, keysFile, scan: deps.scan, alert: async () => {}, now: Date.now }).then(() => false, () => true);
process.env.PATH = path;
claims.push(['a run whose git cannot list a folder stops and the note stays', stopped && existsSync(mark) && read('30-Resources/taken.md') === 'mine\n']);
for (const [name, ok] of claims) console.log(`${ok ? 'yes' : 'NO'}: ${name}`);
process.exit(claims.every(([, ok]) => ok) ? 0 : 3);
EOF

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=local GIT_AUTHOR_EMAIL=local@localhost GIT_COMMITTER_NAME=local GIT_COMMITTER_EMAIL=local@localhost
built="$w/tree/marketplace/plugins/luna-mcp"
mkdir -p "$built/dist" "$w/tree/scripts"
cp -R "$src" "$built/dist/src"
cp -R "$repo/marketplace/plugins/luna-mcp/scripts" "$built/scripts"
cp -R "$repo/scripts/lib" "$w/tree/scripts/lib"
cp "$repo/marketplace/plugins/luna-mcp/package.json" "$built/package.json"
EV_REPO="$repo" EV_SRC="$built/dist/src" EV_WORK="$w" node --no-warnings --import "$w/hooks.mjs" "$w/land.mjs" 2> "$w/err"
rc=$?
[ "$rc" -eq 0 ] || { grep -m 1 -o -E '(Error|ERR_[A-Z_]+)[^/]{0,80}' "$w/err"; fail "the landing did not do as claimed"; }
echo "EVIDENCE-CLAIM holds"
exit 0
