//
// Everything here is fixture-only: a scratch HOME, FAKE credentials, and a loopback issue service
// the REAL built primary Jira CLI is pointed at. No real Jira, provider, user config or secret
// file is read, and the fake token is a sentinel the assertions hunt for in every model-facing
// channel (results, errors, argv, enumerable port state).
//
// Run: node --test --test-name-pattern 'C0 credentials and port' scripts/handover/chief-kit/readiness-tools.test.mjs
import { describe, test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import {
  chmodSync, existsSync, linkSync, mkdirSync, mkdtempSync, readdirSync, realpathSync, renameSync, rmSync,
  statSync, symlinkSync, writeFileSync, appendFileSync, copyFileSync, readFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, relative } from 'node:path';
import { execFile, execFileSync, spawn, spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { inspect } from 'node:util';

const HERE = dirname(fileURLToPath(import.meta.url));
const load = () => import(pathToFileURL(join(HERE, 'readiness-tools.mjs')).href);
const PROJECT_ROOT = join(HERE, '..', '..', '..');

const primaryCheckout = () => {
  const env = { ...process.env };
  for (const k of ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE']) delete env[k];
  const common = execFileSync('git', ['-C', HERE, 'rev-parse', '--path-format=absolute', '--git-common-dir'], { encoding: 'utf8', env }).trim();
  return dirname(common);
};
const ORIGINAL_CLI = process.env.READINESS_PRIMARY_CLI || join(primaryCheckout(), 'scripts', 'jira', 'dist', 'index.js');
let PRIMARY_CLI;

const TOKEN = 'fake-c0s-token-7f3a91c2d4e85b60';
const EMAIL = 'c0s-fake-user@example.invalid';
const PROJECT = 'ACME';
const LABEL = 'needs-readiness';
const forms = (s) => [
  s, Buffer.from(s).toString('base64'), Buffer.from(s).toString('base64url'),
  encodeURIComponent(s), Buffer.from(s).toString('hex'),
];
const credForms = () => [
  ...forms(TOKEN), ...forms(EMAIL), ...forms(`${EMAIL}:${TOKEN}`),
  Buffer.from(`${EMAIL}:${TOKEN}`).toString('base64').replace(/=+$/, ''),
];
const leaks = (value) => {
  const text = typeof value === 'string' ? value : JSON.stringify(value);
  return credForms().filter((f) => f.length > 6 && text.includes(f));
};

class JiraFixture {
  constructor() {
    this.labels = ['a'];
    this.mode = 'ok';
    this.requests = [];
    this.reflected = false;
    this.expectedAuth = `Basic ${Buffer.from(`${EMAIL}:${TOKEN}`).toString('base64')}`;
    this.server = http.createServer((req, res) => this.#handle(req, res));
    this.held = new Set();
  }

  async listen() {
    await new Promise((ok) => this.server.listen(0, '127.0.0.1', ok));
    this.baseUrl = `http://127.0.0.1:${this.server.address().port}`;
  }

  async close() {
    for (const res of this.held) res.destroy();
    await new Promise((ok) => this.server.close(ok));
  }

  #issue() {
    return { key: 'ACME-1', fields: { summary: this.summary ?? 'a fixture ticket', status: { name: 'Open' }, issuetype: { name: 'Task' }, labels: [...this.labels], fixVersions: [], description: null, ...this.extraFields } };
  }

  #handle(req, res) {
    let body = '';
    req.on('data', (d) => { body += d; });
    req.on('end', () => {
      const authOk = req.headers.authorization === this.expectedAuth;
      this.requests.push({ method: req.method, url: req.url, authOk });
      const json = (code, obj) => { res.writeHead(code, { 'content-type': 'application/json' }); res.end(JSON.stringify(obj)); };
      if (!authOk) return json(401, { errorMessages: ['unauthorized'] });
      if (this.mode === 'reflect') {
        this.reflected = true;
        return json(500, { errorMessages: [`echo ${req.headers.authorization} user=${EMAIL} token=${TOKEN} tokenb64=${Buffer.from(TOKEN).toString('base64')} tokenurl=${encodeURIComponent(TOKEN)}`] });
      }
      if (!req.url.startsWith('/rest/api/3/issue/ACME-1')) return json(404, { errorMessages: ['not found'] });
      if (req.method === 'PUT') {
        const apply = () => {
          for (const u of JSON.parse(body).update?.labels ?? []) {
            if (u.add && !this.labels.includes(u.add)) this.labels.push(u.add);
            if (u.remove) this.labels = this.labels.filter((l) => l !== u.remove);
          }
        };
        if (this.mode === 'put-500-no-apply') return json(500, { errorMessages: ['refused'] });
        apply();
        if (this.mode === 'hold-put') { this.held.add(res); return undefined; }
        if (this.mode === 'put-500-after-apply') return json(500, { errorMessages: ['late failure'] });
        res.writeHead(204); return res.end();
      }
      return json(200, this.#issue());
    });
  }
}

const roots = [];
function scratch() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'c0s-port-')));
  roots.push(root);
  const attempt = join(root, 'attempt');
  mkdirSync(attempt, { mode: 0o700 });
  chmodSync(attempt, 0o700);
  return { root, attempt, cred: join(attempt, 'jira-credentials.json') };
}
function writeCred(path, obj, mode = 0o600) {
  writeFileSync(path, typeof obj === 'string' ? obj : JSON.stringify(obj), { mode });
  chmodSync(path, mode);
}
const goodCreds = (baseUrl) => ({ base_url: baseUrl, project: PROJECT, email: EMAIL, api_token: TOKEN });
after(() => { for (const r of roots) rmSync(r, { recursive: true, force: true }); });

let realRepo;
let cliRepo;
const copied = new Set();
function copyModule(source) {
  if (copied.has(source)) return;
  copied.add(source);
  const rel = relative(realRepo, source);
  assert.ok(!rel.startsWith('..'), `CLI dependency escaped its repository: ${rel}`);
  const target = join(cliRepo, rel);
  mkdirSync(dirname(target), { recursive: true });
  copyFileSync(source, target);
  if (!/\.[cm]?js$/.test(source)) return;
  const text = readFileSync(source, 'utf8');
  for (const match of text.matchAll(/(?:from\s*|import\s*\(?\s*)['"](\.{1,2}\/[^'"]+)['"]/g)) {
    copyModule(fileURLToPath(new URL(match[1], pathToFileURL(source))));
  }
}
function ensureCliCopy() {
  if (PRIMARY_CLI) return;
  if (!existsSync(ORIGINAL_CLI)) {
    throw new Error(`PREREQUISITE-ABSENT: the built primary Jira CLI is required at ${ORIGINAL_CLI} (owner: the primary checkout's scripts/jira build, npm ci && npm run build; READINESS_PRIMARY_CLI names another build). This suite has no stand-in CLI and no skip.`);
  }
  const cliHome = scratch();
  realRepo = primaryCheckout();
  cliRepo = join(cliHome.root, 'cli-repo');
  mkdirSync(cliRepo);
  writeFileSync(join(cliRepo, 'package.json'), '{"type":"module"}\n');
  execFileSync('git', ['init', '-q', cliRepo], { env: { PATH: process.env.PATH, HOME: cliHome.root, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_SYSTEM: '/dev/null' } });
  copyModule(ORIGINAL_CLI);
  for (const rel of ['node_modules', 'scripts/jira/node_modules']) {
    if (!existsSync(join(realRepo, rel))) continue;
    const target = join(cliRepo, rel);
    mkdirSync(dirname(target), { recursive: true });
    symlinkSync(join(realRepo, rel), target, 'dir');
  }
  writeFileSync(join(cliRepo, '.env'), 'JIRA_PROJECT_KEY=FIXTURE\n');
  PRIMARY_CLI = join(cliRepo, relative(realRepo, ORIGINAL_CLI));
}

describe('C0 credentials and port', () => {
  let fx;
  before(async () => { ensureCliCopy(); fx = new JiraFixture(); await fx.listen(); });
  after(async () => { await fx.close(); });

  const baseEnv = (root) => ({
    PATH: process.env.PATH, HOME: root, TMPDIR: root, NODE_ENV: 'test', HIMMEL_CONFIG_DIR: '/not-a-real-config',
    JIRA_BASE_URL: 'http://127.0.0.1:9', JIRA_API_TOKEN: 'ambient-decoy-token', JIRA_EMAIL: 'decoy@example.invalid', JIRA_PROJECT_KEY: 'DECOY',
    JIRA_ALLOW_HOST: new URL(fx.baseUrl).host,
  });
  async function mkPort(extra = {}) {
    const { createJiraPort } = await load();
    const s = scratch();
    writeCred(s.cred, goodCreds(fx.baseUrl));
    const port = await createJiraPort({ credentials_path: s.cred, primary_cli: PRIMARY_CLI }, { env: baseEnv(s.root), cwd: cliRepo, ...extra });
    return { port, ...s };
  }
  const soon = (ms = 20000) => Date.now() + ms;
  const reset = () => { fx.labels = ['a']; fx.mode = 'ok'; fx.requests.length = 0; fx.reflected = false; fx.summary = undefined; fx.extraFields = {}; fx.expectedAuth = `Basic ${Buffer.from(`${EMAIL}:${TOKEN}`).toString('base64')}`; };

  describe('private channel', () => {
    test('a mode 0600 file in a mode 0700 directory yields exactly the four fields', async () => {
      const { readCredentials } = await load();
      const s = scratch();
      writeCred(s.cred, goodCreds('http://127.0.0.1:4242/'));
      const got = await readCredentials(s.cred);
      assert.deepEqual({ ...got }, { base_url: 'http://127.0.0.1:4242', project: PROJECT, email: EMAIL, api_token: TOKEN });
    });

    const cases = [
      ['a missing file', 'missing', (s) => rmSync(s.cred, { force: true })],
      ['a directory that is not mode 0700 (0755)', 'dir-mode', (s) => { writeCred(s.cred, goodCreds('http://127.0.0.1:1')); chmodSync(s.attempt, 0o755); }],
      ['a directory that is not mode 0700 (0750)', 'dir-mode', (s) => { writeCred(s.cred, goodCreds('http://127.0.0.1:1')); chmodSync(s.attempt, 0o750); }],
      ['a file that is mode 0644', 'file-mode', (s) => writeCred(s.cred, goodCreds('http://127.0.0.1:1'), 0o644)],
      ['a file that is mode 0640', 'file-mode', (s) => writeCred(s.cred, goodCreds('http://127.0.0.1:1'), 0o640)],
      ['a file that is mode 0400 (not exactly 0600)', 'file-mode', (s) => writeCred(s.cred, goodCreds('http://127.0.0.1:1'), 0o400)],
      ['a symlinked credential file', 'file-symlink', (s) => {
        const real = join(s.root, 'real.json'); writeCred(real, goodCreds('http://127.0.0.1:1')); symlinkSync(real, s.cred);
      }],
      ['a hard-linked credential file', 'file-links', (s) => {
        writeCred(s.cred, goodCreds('http://127.0.0.1:1')); linkSync(s.cred, join(s.root, 'second-name.json'));
      }],
      ['a directory in the file position', 'file-type', (s) => mkdirSync(s.cred, { mode: 0o700 })],
      ['an empty file', 'file-size', (s) => writeCred(s.cred, '')],
      ['an oversize file', 'file-size', (s) => writeCred(s.cred, `{"pad":"${'x'.repeat(8192)}"}`)],
      ['invalid JSON that carries the sentinel', 'malformed', (s) => writeCred(s.cred, `{"api_token":"${TOKEN}", oops`)],
      ['a JSON array', 'malformed', (s) => writeCred(s.cred, '[]')],
      ['an unknown extra key', 'malformed', (s) => writeCred(s.cred, { ...goodCreds('http://127.0.0.1:1'), extra: TOKEN })],
      ['a missing field', 'malformed', (s) => { const g = goodCreds('http://127.0.0.1:1'); delete g.api_token; writeCred(s.cred, g); }],
      ['a non-string field', 'malformed', (s) => writeCred(s.cred, { ...goodCreds('http://127.0.0.1:1'), api_token: 7 })],
      ['a base_url with userinfo', 'malformed', (s) => writeCred(s.cred, goodCreds(`http://${EMAIL}:${TOKEN}@127.0.0.1:1`))],
      ['a base_url with a query', 'malformed', (s) => writeCred(s.cred, goodCreds('http://127.0.0.1:1/?x=1'))],
      ['a non-http base_url', 'malformed', (s) => writeCred(s.cred, goodCreds('ftp://127.0.0.1:1'))],
      ['a lower-case project', 'malformed', (s) => writeCred(s.cred, { ...goodCreds('http://127.0.0.1:1'), project: 'himmel' })],
      ['a token holding a newline (header injection)', 'malformed', (s) => writeCred(s.cred, { ...goodCreds('http://127.0.0.1:1'), api_token: `${TOKEN}\nX-Evil: 1` })],
    ];
    for (const [name, code, setup] of cases) {
      test(`refuses ${name} with code ${code} and never echoes a credential`, async () => {
        const { readCredentials } = await load();
        const s = scratch();
        setup(s);
        await assert.rejects(readCredentials(s.cred), (e) => {
          assert.equal(e.code, code, `got ${e.code}: ${e.message}`);
          assert.deepEqual(leaks(String(e.message)), [], 'the refusal text must not carry a credential form');
          assert.deepEqual(leaks(inspect(e, { depth: 5 })), [], 'nor may the error object');
          return true;
        });
      });
    }

    test('a symlinked attempt directory is refused', async () => {
      const { readCredentials } = await load();
      const s = scratch();
      writeCred(s.cred, goodCreds('http://127.0.0.1:1'));
      const link = join(s.root, 'attempt-link');
      symlinkSync(s.attempt, link);
      await assert.rejects(readCredentials(join(link, 'jira-credentials.json')), (e) => e.code === 'dir-symlink');
    });

    test('a path that reaches the attempt directory through a symlinked ANCESTOR is refused', async () => {
      const { readCredentials } = await load();
      const s = scratch();
      const real = join(s.root, 'real-parent');
      mkdirSync(join(real, 'attempt'), { recursive: true, mode: 0o700 });
      chmodSync(join(real, 'attempt'), 0o700);
      writeCred(join(real, 'attempt', 'jira-credentials.json'), goodCreds('http://127.0.0.1:1'));
      symlinkSync(real, join(s.root, 'linked-parent'));
      const viaLink = join(s.root, 'linked-parent', 'attempt', 'jira-credentials.json');
      await assert.rejects(readCredentials(viaLink), (e) => e.code === 'dir-symlink');
      const direct = await readCredentials(join(real, 'attempt', 'jira-credentials.json'));
      assert.equal(direct.api_token, TOKEN, 'positive control: the same file by its real path is accepted');
    });

    test('a relative or traversing path is refused before any filesystem access', async () => {
      const { readCredentials } = await load();
      for (const p of ['jira-credentials.json', '/tmp/../etc/x', '', undefined, 7]) {
        await assert.rejects(readCredentials(p), (e) => e.code === 'bad-path', `path ${String(p)}`);
      }
    });

    test('a file owned by someone else is refused', async () => {
      const { readCredentials } = await load();
      const s = scratch();
      writeCred(s.cred, goodCreds('http://127.0.0.1:1'));
      await assert.rejects(readCredentials(s.cred, { uid: process.getuid() + 1 }), (e) => e.code === 'owner' && /directory/.test(e.message), 'with the folder foreign too, it is the folder rule that fires');
    });

    test('X14-7: a file owned by someone else in a folder that is ours is refused by the FILE owner rule alone', async () => {
      const { readCredentials } = await load();
      const s = scratch();
      writeCred(s.cred, goodCreds('http://127.0.0.1:1'));
      const me = process.getuid();
      await assert.rejects(readCredentials(s.cred, { uid: me, fileUid: me + 1 }), (e) => e.code === 'owner' && /credential file/.test(e.message) && !/directory/.test(e.message));
      assert.equal((await readCredentials(s.cred, { uid: me, fileUid: me })).api_token, TOKEN, 'control: the same file with the matching file owner is accepted');
    });

    test('a file replaced between the read and the identity check is refused (race)', async () => {
      const { readCredentials } = await load();
      const s = scratch();
      writeCred(s.cred, goodCreds('http://127.0.0.1:1'));
      const swapped = join(s.attempt, 'swapped.json');
      await assert.rejects(readCredentials(s.cred, {
        hooks: { afterRead: () => { writeCred(swapped, { ...goodCreds('http://127.0.0.1:2') }); renameSync(swapped, s.cred); } },
      }), (e) => e.code === 'identity-changed');
    });

    test('a file rewritten in place between the read and the identity check is refused (race)', async () => {
      const { readCredentials } = await load();
      const s = scratch();
      writeCred(s.cred, goodCreds('http://127.0.0.1:1'));
      await assert.rejects(readCredentials(s.cred, { hooks: { afterRead: () => appendFileSync(s.cred, ' ') } }), (e) => e.code === 'identity-changed');
    });

    test('positive control: the same file without the race is accepted (the refusals are not blanket)', async () => {
      const { readCredentials } = await load();
      const s = scratch();
      writeCred(s.cred, goodCreds('http://127.0.0.1:1'));
      const got = await readCredentials(s.cred, { hooks: { afterRead: () => {} } });
      assert.equal(got.api_token, TOKEN);
    });
  });

  describe('child process construction', () => {
    test('argv is fixed finite verbs, carries no credential and no model-chosen option', async () => {
      const { jiraArgv } = await load();
      assert.deepEqual(jiraArgv.get('ACME-1'), ['get', 'ACME-1', '--json']);
      assert.deepEqual(jiraArgv.label('ACME-1', true), ['edit', 'ACME-1', '--add-labels', LABEL]);
      assert.deepEqual(jiraArgv.label('ACME-1', false), ['edit', 'ACME-1', '--remove-labels', LABEL]);
      for (const argv of [jiraArgv.get('ACME-1'), jiraArgv.label('ACME-1', true)]) assert.deepEqual(leaks(argv), []);
    });

    test('a key that is not a bare ticket key never becomes argv', async () => {
      const { jiraArgv } = await load();
      for (const bad of ['', '-h', '--json', 'acme-1', 'ACME-1 --json', 'ACME-1;id', '../../x', 'http://x/y', 'HIMMEL-', 'ACME-1\n', null, 7, {}]) {
        assert.throws(() => jiraArgv.get(bad), (e) => e.code === 'bad-key', `key ${JSON.stringify(bad)}`);
      }
    });

    test('the child environment is the credentials plus a finite allowlist; ambient JIRA_* (except the timeout and JIRA_ALLOW_HOST settings) and secrets never pass', async () => {
      const { buildChildEnv } = await load();
      const env = buildChildEnv(goodCreds('http://127.0.0.1:5'), {
        PATH: '/usr/bin', HOME: '/h', NODE_ENV: 'test', HIMMEL_CONFIG_DIR: '/decoy', JIRA_BASE_URL: 'http://evil', JIRA_API_TOKEN: 'decoy', JIRA_ALLOW_HOST: '127.0.0.1:5', ANTHROPIC_API_KEY: 'x', GITHUB_TOKEN: 'y', CLAUDE_CODE_OAUTH_TOKEN: 'z', AWS_SECRET_ACCESS_KEY: 'w',
      });
      assert.equal(env.JIRA_BASE_URL, 'http://127.0.0.1:5');
      assert.equal(env.JIRA_ALLOW_HOST, '127.0.0.1:5', 'the operator opt-in names the one host the child may reach');
      assert.equal(env.JIRA_API_TOKEN, TOKEN);
      assert.equal(env.JIRA_EMAIL, EMAIL);
      assert.equal(env.JIRA_PROJECT_KEY, PROJECT);
      assert.equal(env.PATH, '/usr/bin');
      for (const k of ['ANTHROPIC_API_KEY', 'GITHUB_TOKEN', 'CLAUDE_CODE_OAUTH_TOKEN', 'AWS_SECRET_ACCESS_KEY', 'NODE_ENV', 'HIMMEL_CONFIG_DIR']) assert.equal(env[k], undefined, k);
    });

    test('redact removes the raw, base64, url-encoded and hex forms of the credential and the Basic header', async () => {
      const { redact } = await load();
      const text = `HTTP 500: ${forms(TOKEN).join(' | ')} | Basic ${Buffer.from(`${EMAIL}:${TOKEN}`).toString('base64')} | ${EMAIL}`;
      const out = redact(text, goodCreds('http://127.0.0.1:5'));
      assert.deepEqual(leaks(out), []);
      assert.match(out, /\[redacted\]/);
      assert.equal(redact('nothing secret here', goodCreds('http://127.0.0.1:5')), 'nothing secret here');
    });

    test('accepted short tokens are redacted too', async () => {
      const { redact } = await load();
      assert.equal(redact('token=abc', { ...goodCreds('http://127.0.0.1:5'), api_token: 'abc' }), 'token=[redacted]');
    });
  });

  describe('real Jira port over loopback', () => {
    test('createJiraPort refuses a relative, missing or non-file primary_cli', async () => {
      const { createJiraPort } = await load();
      const s = scratch();
      writeCred(s.cred, goodCreds(fx.baseUrl));
      for (const bad of [relative(process.cwd(), PRIMARY_CLI), join(s.root, 'no-such-cli.js'), s.attempt, s.cred, '', undefined]) {
        await assert.rejects(createJiraPort({ credentials_path: s.cred, primary_cli: bad }, { env: baseEnv(s.root), cwd: s.attempt }), (e) => e.code === 'bad-cli', `cli ${String(bad)}`);
      }
    });

    test('createJiraPort refuses missing or malformed credentials before any request', async () => {
      const { createJiraPort } = await load();
      reset();
      const s = scratch();
      await assert.rejects(createJiraPort({ credentials_path: s.cred, primary_cli: PRIMARY_CLI }, { env: baseEnv(s.root), cwd: s.attempt }), (e) => e.code === 'missing');
      writeCred(s.cred, '{not json', 0o600);
      await assert.rejects(createJiraPort({ credentials_path: s.cred, primary_cli: PRIMARY_CLI }, { env: baseEnv(s.root), cwd: s.attempt }), (e) => e.code === 'malformed');
      assert.equal(fx.requests.length, 0);
    });

    test('readIssue returns the typed issue; the destination and credentials came from the private file, not ambient env', async () => {
      reset();
      const { port } = await mkPort();
      const r = await port.readIssue('ACME-1', soon());
      assert.equal(r.outcome, 'ok');
      assert.equal(r.issue.key, 'ACME-1');
      assert.equal(r.issue.summary, 'a fixture ticket');
      assert.deepEqual(r.issue.labels, ['a']);
      assert.match(r.issue.issue_sha256, /^[0-9a-f]{64}$/);
      assert.ok(fx.requests.length >= 1 && fx.requests.every((q) => q.authOk), 'every request carried the file credentials, not the ambient decoy');
      assert.deepEqual(leaks(r), []);
    });

    test('X14-2: a ticket with a non-string label, missing or malformed fix versions or a missing description is unreadable, never ok', async () => {
      const { port } = await mkPort();
      const bad = {
        'a numeric label': { labels: [7] },
        'a numeric label beside a real one': { labels: ['needs-readiness', 7] },
        'fix versions missing': { fixVersions: undefined },
        'fix versions not a list': { fixVersions: 'junk' },
        'a fix version without a name': { fixVersions: [{}] },
        'a fix version that is a bare string': { fixVersions: ['v1.1.3'] },
        'a description missing': { description: undefined },
      };
      for (const [name, fields] of Object.entries(bad)) {
        reset();
        fx.extraFields = fields;
        for (const [verb, call] of [['readIssue', () => port.readIssue('ACME-1', soon())], ['readback', () => port.readback('ACME-1', soon())]]) {
          const r = await call();
          assert.equal(r.outcome, 'error', `${verb}: ${name}`);
          assert.equal(r.code, 'unreadable', `${verb}: ${name}`);
        }
      }
      reset();
      fx.extraFields = { fixVersions: [{ name: 'v1.1.3' }], description: 'text' };
      const ok = await port.readIssue('ACME-1', soon());
      assert.equal(ok.outcome, 'ok', 'control: a well-formed ticket with a fix version and a description reads');
      assert.deepEqual(ok.issue.fixVersions, ['v1.1.3']);
      reset();
      const empty = await port.readIssue('ACME-1', soon());
      assert.equal(empty.outcome, 'ok', 'control: no fix versions (an empty list) and a null description read');
    });

    test('addReadinessLabel adds, is idempotent and removes; readback agrees with the service', async () => {
      reset();
      const { port } = await mkPort();
      const add = await port.addReadinessLabel('ACME-1', true, soon());
      assert.equal(add.outcome, 'ok');
      assert.deepEqual(fx.labels, ['a', LABEL]);
      const rb = await port.readback('ACME-1', soon());
      assert.equal(rb.outcome, 'ok');
      assert.equal(rb.kind, 'readback');
      assert.deepEqual(rb.issue.labels, ['a', LABEL]);
      assert.equal((await port.addReadinessLabel('ACME-1', true, soon())).outcome, 'ok');
      assert.deepEqual(fx.labels, ['a', LABEL], 'adding twice never duplicates');
      assert.equal((await port.addReadinessLabel('ACME-1', false, soon())).outcome, 'ok');
      assert.deepEqual(fx.labels, ['a']);
      assert.deepEqual((await port.readback('ACME-1', soon())).issue.labels, ['a']);
      assert.ok(fx.requests.every((q) => q.authOk));
    });

    test('a reflected-credential error is redacted before it reaches the caller (with a non-vacuity control)', async () => {
      reset();
      const { port, root, attempt } = await mkPort();
      fx.mode = 'reflect';
      const { buildChildEnv } = await load();
      const raw = await new Promise((done) => {
        execFile(process.execPath, [PRIMARY_CLI, 'get', 'ACME-1', '--json'], { env: buildChildEnv(goodCreds(fx.baseUrl), baseEnv(root)), cwd: attempt, encoding: 'utf8', timeout: 20000 },
          (err, so, se) => done(`${se}${so}`));
      });
      assert.ok(fx.reflected, 'the fixture reflected the credentials');
      assert.ok(leaks(raw).length > 0, 'control: unredacted CLI output carries the credential, so the redaction below is doing real work');
      reset(); fx.mode = 'reflect';
      for (const [expected, call] of [
        ['error', () => port.readIssue('ACME-1', soon())],
        ['error', () => port.readback('ACME-1', soon())],
        ['ambiguous', () => port.addReadinessLabel('ACME-1', true, soon())],
      ]) {
        const r = await call();
        assert.equal(r.outcome, expected);
        assert.deepEqual(leaks(r), [], 'no credential form in the typed result');
        assert.match(r.message, /\[redacted\]/);
      }
    });

    test('a nonzero write exit is ambiguous, even when the fixture knows it did not land', async () => {
      reset();
      const { port } = await mkPort();
      fx.mode = 'put-500-no-apply';
      const failed = await port.addReadinessLabel('ACME-1', true, soon());
      assert.equal(failed.outcome, 'ambiguous');
      assert.deepEqual(fx.labels, ['a']);
      reset(); fx.mode = 'hold-put';
      const lost = await port.addReadinessLabel('ACME-1', true, Date.now() + 2500);
      assert.equal(lost.outcome, 'ambiguous');
      assert.deepEqual(fx.labels, ['a', LABEL], 'the write really did land');
      fx.mode = 'ok';
      const rb = await port.readback('ACME-1', soon());
      assert.deepEqual(rb.issue.labels, ['a', LABEL], 'readback is how an ambiguous write is resolved');
    });

    test('the CLI request timeout after an applied write remains ambiguous', async () => {
      reset();
      const s = scratch();
      const { port } = await mkPort({ env: { ...baseEnv(s.root), JIRA_REQUEST_TIMEOUT_MS: '700' } });
      fx.mode = 'hold-put';
      const result = await port.addReadinessLabel('ACME-1', true, soon());
      assert.deepEqual(fx.labels, ['a', LABEL]);
      assert.equal(result.outcome, 'ambiguous');
      assert.match(result.message, /may have been applied/);
    });

    test('redaction cannot corrupt a typed JSON response', async () => {
      reset();
      const token = '\":\"Op';
      const s = scratch();
      writeCred(s.cred, { ...goodCreds(fx.baseUrl), api_token: token });
      fx.expectedAuth = `Basic ${Buffer.from(`${EMAIL}:${token}`).toString('base64')}`;
      fx.summary = `prefix ${token} suffix`;
      const { createJiraPort } = await load();
      const port = await createJiraPort({ credentials_path: s.cred, primary_cli: PRIMARY_CLI }, { env: baseEnv(s.root), cwd: cliRepo });
      const result = await port.readIssue('ACME-1', soon());
      assert.equal(result.outcome, 'ok');
      assert.equal(result.issue.key, 'ACME-1');
      assert.equal(result.issue.summary, 'prefix [redacted] suffix');
    });

    test('a credential collision with issue identity refuses instead of returning a changed key', async () => {
      reset();
      const token = PROJECT;
      const s = scratch();
      writeCred(s.cred, { ...goodCreds(fx.baseUrl), api_token: token });
      fx.expectedAuth = `Basic ${Buffer.from(`${EMAIL}:${token}`).toString('base64')}`;
      const { createJiraPort } = await load();
      const port = await createJiraPort({ credentials_path: s.cred, primary_cli: PRIMARY_CLI }, { env: baseEnv(s.root), cwd: cliRepo });
      const result = await port.readIssue('ACME-1', soon());
      assert.equal(result.outcome, 'error');
      assert.equal(result.code, 'unreadable');
      assert.equal(result.message.includes(token), false);
    });

    test('credential collisions cannot change authoritative issue fields', async () => {
      for (const [token, fields] of [
        ['needs', { labels: [LABEL] }],
        ['Open', { status: { name: 'Open' } }],
        ['Task', { issuetype: { name: 'Task' } }],
        ['version', { fixVersions: [{ name: 'version-one' }] }],
      ]) {
        reset();
        const s = scratch();
        writeCred(s.cred, { ...goodCreds(fx.baseUrl), api_token: token });
        fx.expectedAuth = `Basic ${Buffer.from(`${EMAIL}:${token}`).toString('base64')}`;
        fx.extraFields = fields;
        const { createJiraPort } = await load();
        const port = await createJiraPort({ credentials_path: s.cred, primary_cli: PRIMARY_CLI }, { env: baseEnv(s.root), cwd: cliRepo });
        const result = await port.readback('ACME-1', soon());
        assert.equal(result.outcome, 'error', token);
        assert.equal(result.code, 'unreadable', token);
      }
    });

    test('an expired deadline makes no request', async () => {
      reset();
      const { port } = await mkPort();
      for (const call of [() => port.readIssue('ACME-1', Date.now() - 1), () => port.addReadinessLabel('ACME-1', true, Date.now() - 1), () => port.readback('ACME-1', 0)]) {
        const r = await call();
        assert.equal(r.outcome, 'error');
        assert.equal(r.code, 'deadline');
      }
      assert.equal(fx.requests.length, 0);
    });

    test('a model-shaped key (url, option, shell text) is refused with zero requests', async () => {
      reset();
      const { port } = await mkPort();
      for (const bad of ['http://127.0.0.1:9/x', '--json', 'ACME-1; id', '../../etc/passwd', '', null]) {
        for (const r of [await port.readIssue(bad, soon()), await port.readback(bad, soon()), await port.addReadinessLabel(bad, true, soon())]) {
          assert.equal(r.outcome, 'error');
          assert.equal(r.code, 'bad-key');
        }
      }
      assert.equal(fx.requests.length, 0);
    });

    test('the other port methods stay unsupported and cause zero effects', async () => {
      reset();
      const { port } = await mkPort();
      for (const [name, args] of [
        ['findMarker', ['ACME-1', 'm', soon()]], ['postComment', ['ACME-1', 'm', 'text', soon()]], ['addBlocks', ['ACME-1', 'ACME-2', soon()]],
        ['findFollowup', ['id', soon()]], ['createBacklog', [{}, 'id', soon()]],
      ]) {
        const r = await port[name](...args);
        assert.deepEqual({ outcome: r.outcome, effects: r.effects }, { outcome: 'unsupported', effects: 0 }, name);
      }
      assert.equal(fx.requests.length, 0);
      assert.deepEqual(fx.labels, ['a']);
    });

    test('the port exposes no raw request, method, url, header or executable capability', async () => {
      const { port } = await mkPort();
      const names = Object.keys(port).sort();
      assert.deepEqual(names, ['addBlocks', 'addReadinessLabel', 'createBacklog', 'findFollowup', 'findMarker', 'kind', 'postComment', 'readIssue', 'readback']);
      assert.equal(port.kind, 'jira');
      assert.deepEqual(leaks(inspect(port, { showHidden: true, depth: 6 })), [], 'no credential in enumerable or hidden port state');
      assert.deepEqual(leaks(JSON.stringify(port)), []);
    });
  });

  describe('port selection', () => {
    test('the host picks the kind: copy never reads the credential file, jira reads it', async () => {
      const { selectPort } = await load();
      const s = scratch();
      let read = 0; let made = 0;
      const deps = { readCredentials: async () => { read += 1; throw new Error('must not be called'); }, makeCopyPort: () => { made += 1; return { kind: 'copy' }; } };
      const copy = await selectPort({ port: { kind: 'copy', credentials_path: join(s.attempt, 'does-not-exist.json'), primary_cli: PRIMARY_CLI } }, deps);
      assert.equal(copy.kind, 'copy');
      assert.equal(read, 0);
      assert.equal(made, 1);
    });

    test('jira kind with absent credentials refuses; an unknown kind refuses; neither builds a copy port', async () => {
      const { selectPort } = await load();
      const s = scratch();
      const env = baseEnv(s.root);
      let made = 0;
      const deps = { makeCopyPort: () => { made += 1; return { kind: 'copy' }; }, env, cwd: s.attempt };
      await assert.rejects(selectPort({ port: { kind: 'jira', credentials_path: s.cred, primary_cli: PRIMARY_CLI } }, deps), (e) => e.code === 'missing');
      await assert.rejects(selectPort({ port: { kind: 'raw-http', credentials_path: s.cred, primary_cli: PRIMARY_CLI } }, deps), (e) => e.code === 'bad-kind');
      await assert.rejects(selectPort({ port: { credentials_path: s.cred } }, deps), (e) => e.code === 'bad-kind');
      assert.equal(made, 0);
    });

    test('jira kind with good credentials yields the real port', async () => {
      reset();
      const { selectPort } = await load();
      const s = scratch();
      writeCred(s.cred, goodCreds(fx.baseUrl));
      const port = await selectPort({ port: { kind: 'jira', credentials_path: s.cred, primary_cli: PRIMARY_CLI } }, { env: baseEnv(s.root), cwd: s.attempt });
      assert.equal(port.kind, 'jira');
      assert.equal((await port.readIssue('ACME-1', soon())).outcome, 'ok');
    });
  });
});

describe('C0s2 credentials init', () => {
  const SENTINEL = 'fake-c0s2-init-token-5d1b7c9e';
  const fakePrimary = (client) => {
    const s = scratch();
    const dist = join(s.root, 'primary', 'scripts', 'jira', 'dist');
    mkdirSync(dist, { recursive: true });
    writeFileSync(join(dist, 'index.js'), '// fake primary CLI\n');
    writeFileSync(join(dist, 'client.js'), client);
    return { ...s, cli: join(dist, 'index.js'), out: join(s.attempt, 'credentials.json') };
  };
  const goodClient = (url = 'http://127.0.0.1:9') => `export const baseUrl = () => '${url}';
export const projectKey = () => 'FIXT';
export function authHeader() { return 'Basic ' + Buffer.from('fixture@example.invalid:${SENTINEL}').toString('base64'); }
`;
  const runCli = (args) => new Promise((done) => {
    execFile(process.execPath, [join(HERE, 'readiness-tools.mjs'), ...args], { env: { PATH: process.env.PATH, HOME: tmpdir() } }, (err, stdout, stderr) => {
      done({ code: err ? err.code : 0, stdout: String(stdout), stderr: String(stderr) });
    });
  });

  test('the client flow yields exactly the four fields in a private 0600 file; the CLI prints nothing', async () => {
    const f = fakePrimary(goodClient());
    const r = await runCli(['init-credentials', f.cli, f.out]);
    assert.equal(r.code, 0);
    assert.equal(r.stdout, '');
    assert.equal(r.stderr, '');
    assert.equal(statSync(f.out).mode & 0o777, 0o600);
    assert.deepEqual(JSON.parse(readFileSync(f.out, 'utf8')), { api_token: SENTINEL, base_url: 'http://127.0.0.1:9', email: 'fixture@example.invalid', project: 'FIXT' });
    const { readCredentials } = await load();
    assert.equal((await readCredentials(f.out)).api_token, SENTINEL);
  });

  test('every refusal says which rule failed and never prints a credential value', async () => {
    const cases = [
      ['a relative primary CLI', () => ['init-credentials', 'scripts/jira/dist/index.js', fakePrimary(goodClient()).out]],
      ['a primary CLI that is not index.js', () => { const f = fakePrimary(goodClient()); return ['init-credentials', join(f.root, 'primary', 'scripts', 'jira', 'dist', 'client.js'), f.out]; }],
      ['a primary CLI that does not exist', () => { const f = fakePrimary(goodClient()); return ['init-credentials', join(f.root, 'nope', 'index.js'), f.out]; }],
      ['a client with no complete configuration', () => { const f = fakePrimary(`export const baseUrl = () => { throw new Error('JIRA_BASE_URL is not set'); };\nexport const projectKey = () => 'FIXT';\nexport const authHeader = () => 'x';\n`); return ['init-credentials', f.cli, f.out]; }],
      ['a client whose authorization is not Basic', () => { const f = fakePrimary(goodClient().replace("'Basic '", "'Bearer '")); return ['init-credentials', f.cli, f.out]; }],
      ['a client module that cannot be loaded', () => { const f = fakePrimary('this is not javascript ((('); return ['init-credentials', f.cli, f.out]; }],
      ['a base URL with userinfo (the credential validator refuses it)', () => { const f = fakePrimary(goodClient('http://user:pw@127.0.0.1:9')); return ['init-credentials', f.cli, f.out]; }],
      ['an attempt directory that is not mode 0700', () => { const f = fakePrimary(goodClient()); chmodSync(f.attempt, 0o755); return ['init-credentials', f.cli, f.out]; }],
      ['a credential path that already exists (exclusive create)', () => { const f = fakePrimary(goodClient()); writeFileSync(f.out, 'old', { mode: 0o600 }); return ['init-credentials', f.cli, f.out]; }],
      ['a credential path in a missing directory', () => { const f = fakePrimary(goodClient()); return ['init-credentials', f.cli, join(f.root, 'no-dir', 'credentials.json')]; }],
      ['a wrong operand count', () => ['init-credentials', 'only-one']],
      ['an unknown verb', () => ['serve']],
    ];
    for (const [label, build] of cases) {
      const r = await runCli(build());
      assert.equal(r.code, 2, label);
      assert.equal(r.stdout, '', label);
      assert.ok(!r.stderr.includes(SENTINEL) && !r.stderr.includes('fixture@example.invalid'), `${label}: a credential value reached stderr`);
      assert.match(r.stderr, /readiness-tools|usage:/, label);
    }
  });

  test('a refused initialization leaves no credential file behind', async () => {
    const f = fakePrimary(goodClient().replace("'Basic '", "'Bearer '"));
    await runCli(['init-credentials', f.cli, f.out]);
    assert.equal(existsSync(f.out), false);
  });

  test('the library function accepts an injected client loader and still validates', async () => {
    const { initCredentials } = await load();
    const f = fakePrimary(goodClient());
    await initCredentials(f.cli, f.out, { importClient: async () => ({ baseUrl: () => 'http://127.0.0.1:7', projectKey: () => 'FIXT', authHeader: () => `Basic ${Buffer.from(`a@b.invalid:${SENTINEL}`).toString('base64')}` }) });
    assert.equal(JSON.parse(readFileSync(f.out, 'utf8')).base_url, 'http://127.0.0.1:7');
  });
});

describe('C0s2 adopted ownership', () => {
  const QL = join(HERE, '..', 'queue-lock.sh');
  const SESSION = join(HERE, '..', '..', 'hooks', 'readiness-session.sh');
  const PLUGIN_SESSION = join(PROJECT_ROOT, 'marketplace', 'plugins', 'himmel-ops', 'scripts', 'readiness-session.sh');
  const TOKEN_SENTINEL_ENV = 'ambient-secret-must-not-reach-the-child';
  function world() {
    const root = realpathSync(mkdtempSync(join(tmpdir(), 'c0s2-own-')));
    roots.push(root);
    const xdg = join(root, 'xdg'); mkdirSync(xdg, { mode: 0o700 }); chmodSync(xdg, 0o700);
    const hd = join(root, 'hd'); mkdirSync(join(hd, 'u', 'r'), { recursive: true });
    const home = join(root, 'home'); mkdirSync(home);
    const env = { PATH: process.env.PATH, HOME: home, XDG_RUNTIME_DIR: xdg, HANDOVER_DIR: hd };
    let n = 0;
    const ql = (verb, args, extra = {}) => spawnSync('bash', [QL, verb, ...args], { env: { ...env, ...extra }, encoding: 'utf8' });
    const w = {
      root, env, xdg, hd,
      status: (doc) => ql('status', [doc]).stdout.trim().split('\n').pop(),
      owner: (doc) => {
        const m = /"session":"([^"]+)"/.exec(ql('status', [doc]).stdout);
        return m ? m[1] : null;
      },
      hold: (doc, token) => ql('acquire', [doc, token]),
      drop: (doc, token) => ql('release', [doc, token]),
      attempt() {
        n += 1;
        const doc = join(hd, 'u', 'r', `readiness-v1.${n}.0.md`);
        writeFileSync(doc, '---\ndescription: fixture\n---\n');
        const sid = randomUUID();
        const base = join(xdg, 'himmel-readiness');
        mkdirSync(base, { recursive: true, mode: 0o700 }); chmodSync(base, 0o700);
        const dir = join(base, sid); mkdirSync(dir, { mode: 0o700 }); chmodSync(dir, 0o700);
        const startupPath = join(dir, 'startup.json');
        writeFileSync(startupPath, JSON.stringify({
          schema: 'readiness-startup-v1', attempt_id: `a-${sid}`, session_scope: sid, version: `v1.${n}.0`, doc, lane: 'native', model: 'fixture-model', queue_lock: QL, runtime_dir: xdg, handover_dir: hd, port: { kind: 'copy' },
        }), { mode: 0o600 });
        chmodSync(startupPath, 0o600);
        const acquired = ql('acquire', [doc], { QUEUE_LOCK_ON_BEHALF: '1' });
        const token = /release-token: `([^`]+)`/.exec(acquired.stdout)[1];
        writeFileSync(join(dir, 'lease-token'), `${token}\n`, { mode: 0o600 });
        chmodSync(join(dir, 'lease-token'), 0o600);
        return { doc, sid, dir, startupPath, token };
      },
      start: (a, { withTranscript = true, tool = SESSION, projectDir = PROJECT_ROOT, cwd } = {}) => {
        const transcript = join(home, 'projects', 'p', `${a.sid}.jsonl`);
        if (withTranscript) { mkdirSync(join(home, 'projects', 'p'), { recursive: true }); writeFileSync(transcript, ''); }
        return spawnSync('bash', [tool, 'startup'], {
          input: JSON.stringify({ session_id: a.sid, hook_event_name: 'SessionStart', source: 'startup', ...(withTranscript ? { transcript_path: transcript } : {}) }),
          env: { ...env, CLAUDE_CODE_SESSION_ID: a.sid, ...(projectDir === null ? {} : { CLAUDE_PROJECT_DIR: projectDir }) }, cwd, encoding: 'utf8',
        });
      },
    };
    return w;
  }
  const spyPort = () => {
    const calls = [];
    return { calls, port: { addReadinessLabel: async (...args) => { calls.push(args); return { outcome: 'ok' }; } } };
  };
  const SOON = () => Date.now() + 20000;
  const noToken = (value, token) => assert.ok(!JSON.stringify(value).includes(token), 'the lease token reached a returned value');

  test('loadStartup accepts the launcher-shaped private file and returns only what the adapter reads', async () => {
    const { loadStartup } = await load();
    const a = world().attempt();
    const s = loadStartup(a.startupPath);
    assert.deepEqual({ ...s, port: { ...s.port } }, { path: a.startupPath, dir: a.dir, session_scope: a.sid, doc: a.doc, version: 'v1.1.0', attempt_id: `a-${a.sid}`, port: { kind: 'copy' } });
    assert.ok(Object.isFrozen(s));
  });

  test('loadStartup refuses every shape that is not the private, bound startup file', async () => {
    const { loadStartup } = await load();
    const w = world();
    const cases = [
      ['a directory that is not mode 0700', 'dir-mode', (a) => chmodSync(a.dir, 0o755)],
      ['a file that is not mode 0600', 'startup-file', (a) => chmodSync(a.startupPath, 0o644)],
      ['a symlinked file', 'startup-file', (a) => { const real = join(a.dir, 'real.json'); renameSync(a.startupPath, real); symlinkSync(real, a.startupPath); }],
      ['a file with two links', 'startup-file', (a) => linkSync(a.startupPath, join(w.root, 'second-link'))],
      ['invalid JSON', 'malformed', (a) => writeFileSync(a.startupPath, 'not json', { mode: 0o600 })],
      ['another schema', 'malformed', (a) => rewrite(a, { schema: 'other' })],
      ['another lane', 'malformed', (a) => rewrite(a, { lane: 'openrouter' })],
      ['a scope that is not the directory id', 'malformed', (a) => rewrite(a, { session_scope: randomUUID() })],
      ['a scope that is not a uuid', 'malformed', (a) => rewrite(a, { session_scope: 'not-a-uuid' })],
      ['a relative doc', 'malformed', (a) => rewrite(a, { doc: 'readiness-v1.md' })],
      ['a queue lock that is not queue-lock.sh', 'malformed', (a) => rewrite(a, { queue_lock: '/bin/true' })],
      ['a missing version', 'malformed', (a) => rewrite(a, { version: '' })],
      ['a port kind that is neither copy nor jira', 'malformed', (a) => rewrite(a, { port: { kind: 'raw-http' } })],
    ];
    function rewrite(a, patch) {
      const cur = JSON.parse(readFileSync(a.startupPath, 'utf8'));
      writeFileSync(a.startupPath, JSON.stringify({ ...cur, ...patch }), { mode: 0o600 });
    }
    for (const [label, code, mutate] of cases) {
      const a = w.attempt();
      mutate(a);
      assert.throws(() => loadStartup(a.startupPath), (e) => e.code === code, label);
    }
    assert.throws(() => loadStartup('relative/startup.json'), (e) => e.code === 'bad-path');
    assert.throws(() => loadStartup(join(w.root, 'xdg', 'himmel-readiness', 'other.json')), (e) => e.code === 'bad-path');
  });

  test('before adoption every act and finish is refused with not-adopted, nothing runs, and the lease is untouched', async () => {
    const { loadStartup, checkAdopted, guardedLabel, finishAttempt } = await load();
    const w = world();
    const a = w.attempt();
    const startup = loadStartup(a.startupPath);
    const spy = spyPort();
    assert.deepEqual(await checkAdopted(startup, { env: w.env }), { ok: false, code: 'not-adopted', reason: 'this session has not adopted the readiness lease, or no longer holds it' });
    const label = await guardedLabel(startup, spy.port, 'ACME-1', true, SOON(), { env: w.env });
    assert.equal(label.code, 'not-adopted');
    assert.equal(spy.calls.length, 0, 'the port must not be touched before adoption');
    const fin = await finishAttempt(startup, { env: w.env });
    assert.equal(fin.code, 'not-adopted');
    assert.equal(w.owner(a.doc), a.token, 'finish before adoption must not release the on-behalf lease');
    assert.ok(existsSync(a.dir));
    noToken([label, fin], a.token);
  });

  test('after the session start adopts, an act reaches the port exactly once and is verified afresh each time', async () => {
    const { loadStartup, checkAdopted, guardedLabel } = await load();
    const w = world();
    const a = w.attempt();
    assert.equal(w.start(a).status, 0);
    const startup = loadStartup(a.startupPath);
    assert.deepEqual(await checkAdopted(startup, { env: w.env }), { ok: true });
    const spy = spyPort();
    const first = await guardedLabel(startup, spy.port, 'ACME-1', true, SOON(), { env: w.env });
    assert.deepEqual(first, { ok: true, type: 'label', key: 'ACME-1', outcome: 'updated', evidence_id: null });
    assert.equal(spy.calls.length, 1);
    assert.deepEqual(spy.calls[0].slice(0, 2), ['ACME-1', true]);
    w.drop(a.doc, a.token); w.hold(a.doc, 'successor-token-own1');
    const second = await guardedLabel(startup, spy.port, 'ACME-1', false, SOON(), { env: w.env });
    assert.equal(second.code, 'not-adopted');
    assert.equal(spy.calls.length, 1, 'a lost lease must stop the very next act before its effect');
    noToken([first, second], a.token);
  });

  test('a port that does not confirm the write is a conflict, not a success', async () => {
    const { loadStartup, guardedLabel } = await load();
    const w = world();
    const a = w.attempt();
    w.start(a);
    const r = await guardedLabel(loadStartup(a.startupPath), { addReadinessLabel: async () => ({ outcome: 'ambiguous', code: 'timeout' }) }, 'ACME-1', true, SOON(), { env: w.env });
    assert.equal(r.code, 'conflict');
  });

  test('finish releases exactly the adopted lease and removes the attempt; a repeated finish refuses', async () => {
    const { loadStartup, finishAttempt } = await load();
    const w = world();
    const a = w.attempt();
    w.start(a);
    const startup = loadStartup(a.startupPath);
    const done = await finishAttempt(startup, { env: w.env });
    assert.deepEqual(done, { ok: true, type: 'finish', key: null, outcome: 'finished', evidence_id: null });
    assert.equal(w.status(a.doc), 'free');
    assert.equal(existsSync(a.dir), false);
    assert.equal((await finishAttempt(startup, { env: w.env })).code, 'not-adopted');
    noToken(done, a.token);
  });

  test('finish never releases a successor\'s lock', async () => {
    const { loadStartup, finishAttempt } = await load();
    const w = world();
    const a = w.attempt();
    w.start(a);
    w.drop(a.doc, a.token); w.hold(a.doc, 'successor-token-own2');
    const r = await finishAttempt(loadStartup(a.startupPath), { env: w.env });
    assert.equal(r.code, 'not-adopted');
    assert.equal(w.owner(a.doc), 'successor-token-own2');
    assert.ok(existsSync(a.dir));
  });

  test('a session that started under another id adopts nothing: every act refuses and the on-behalf lease stays put', async () => {
    const { loadStartup, guardedLabel } = await load();
    const w = world();
    const a = w.attempt();
    const other = { ...a, sid: randomUUID() };
    assert.equal(w.start(other).status, 0);
    const spy = spyPort();
    assert.equal((await guardedLabel(loadStartup(a.startupPath), spy.port, 'ACME-1', true, SOON(), { env: w.env })).code, 'not-adopted');
    assert.equal(spy.calls.length, 0);
    assert.equal(w.owner(a.doc), a.token);
  });

  test('a session start whose payload carries no transcript adopts nothing: every act refuses and the on-behalf lease stays put', async () => {
    const { loadStartup, guardedLabel } = await load();
    const w = world();
    const a = w.attempt();
    assert.equal(w.start(a, { withTranscript: false }).status, 0);
    const spy = spyPort();
    assert.equal((await guardedLabel(loadStartup(a.startupPath), spy.port, 'ACME-1', true, SOON(), { env: w.env })).code, 'not-adopted');
    assert.equal(spy.calls.length, 0);
    assert.equal(w.owner(a.doc), a.token);
  });

  test('the verify child gets fixed argv and a finite environment, and its output is never relayed', async () => {
    const { loadStartup, checkAdopted, finishAttempt } = await load();
    const w = world();
    const a = w.attempt();
    const startup = loadStartup(a.startupPath);
    const log = join(w.root, 'child.log');
    const stub = join(w.root, 'stub-session.sh');
    writeFileSync(stub, `#!/usr/bin/env bash\nprintf 'argv:%s|' "$@" >> '${log}'\nenv | sort >> '${log}'\necho "stub-stdout-${TOKEN}"; echo "stub-stderr-${TOKEN}" >&2\nexit 0\n`, { mode: 0o755 });
    const ambient = { ...w.env, JIRA_API_TOKEN: TOKEN_SENTINEL_ENV, JIRA_EMAIL: EMAIL, ANTHROPIC_API_KEY: TOKEN_SENTINEL_ENV, WORKER_SESSION_ID: 'x' };
    const ok = await checkAdopted(startup, { env: ambient, sessionTool: stub });
    assert.deepEqual(ok, { ok: true });
    const fin = await finishAttempt(startup, { env: ambient, sessionTool: stub });
    assert.equal(fin.ok, true);
    const text = readFileSync(log, 'utf8');
    assert.match(text, new RegExp(`argv:verify\\|argv:${a.dir.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\|`));
    assert.match(text, new RegExp(`argv:finish\\|argv:${a.dir.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\|`));
    assert.ok(!text.includes(TOKEN_SENTINEL_ENV) && !text.includes(EMAIL), 'an ambient credential reached the session child');
    assert.ok(!/^JIRA_|^ANTHROPIC_|^WORKER_SESSION/m.test(text), 'a secret-bearing variable reached the session child');
    noToken([ok, fin], TOKEN);
    assert.ok(!JSON.stringify([ok, fin]).includes('stub-stdout'), 'child output was relayed');
  });

  test('R2-1: the verify child gets exactly one CLAUDE_PROJECT_DIR, this checkout\'s root from the adapter\'s own location, whatever the caller, the ambient environment or the startup config say', async () => {
    const { loadStartup, checkAdopted, finishAttempt } = await load();
    const w = world();
    const a = w.attempt();
    const cur = JSON.parse(readFileSync(a.startupPath, 'utf8'));
    writeFileSync(a.startupPath, JSON.stringify({ ...cur, project_dir: '/config/decoy', CLAUDE_PROJECT_DIR: '/config/decoy-too' }), { mode: 0o600 });
    const startup = loadStartup(a.startupPath);
    const log = join(w.root, 'child-env.log');
    const stub = join(w.root, 'stub-env.sh');
    writeFileSync(stub, `#!/usr/bin/env bash\nenv | sort > '${log}'\nexit 0\n`, { mode: 0o755 });
    for (const env of [{ ...w.env, CLAUDE_PROJECT_DIR: '/ambient/decoy', CLAUDE_CODE_SESSION_ID: 'x' }, { PATH: w.env.PATH, HOME: w.env.HOME }]) {
      for (const run of [(d) => checkAdopted(startup, d), (d) => finishAttempt(startup, d)]) {
        rmSync(log, { force: true });
        assert.equal((await run({ env, sessionTool: stub })).ok, true);
        const lines = readFileSync(log, 'utf8').split('\n').filter((l) => l !== '');
        assert.deepEqual(lines.filter((l) => /^CLAUDE_/.test(l)), [`CLAUDE_PROJECT_DIR=${realpathSync(PROJECT_ROOT)}`], 'exactly one project root, the checkout\'s own');
        assert.deepEqual(lines.map((l) => l.split('=')[0]).filter((k) => !['PWD', 'SHLVL', '_', 'OLDPWD'].includes(k)).sort(), ['CLAUDE_PROJECT_DIR', 'HOME', 'PATH'], 'nothing else reaches the child');
      }
    }
  });

  test('R2-1: the session script binds its queue library to the project root: the checkout root adopts in the project layout and in the plugin layout; a missing, empty, relative or decoy root adopts nothing and the decoy library is never sourced', async () => {
    const { loadStartup, checkAdopted, guardedLabel, finishAttempt } = await load();
    const w = world();
    const canary = join(w.root, 'decoy-sourced');
    const decoy = join(w.root, 'decoy-project');
    mkdirSync(join(decoy, 'scripts', 'handover'), { recursive: true });
    writeFileSync(join(decoy, 'scripts', 'handover', 'queue-lock.sh'), `touch '${canary}'\n`);
    for (const [label, opts] of [
      ['project layout, missing root', { projectDir: null }],
      ['project layout, empty root', { projectDir: '' }],
      ['project layout, relative root that names the checkout from the cwd', { projectDir: '.', cwd: PROJECT_ROOT }],
      ['project layout, decoy root', { projectDir: decoy }],
      ['plugin layout, missing root', { tool: PLUGIN_SESSION, projectDir: null }],
      ['plugin layout, decoy root', { tool: PLUGIN_SESSION, projectDir: decoy }],
    ]) {
      const a = w.attempt();
      const r = w.start(a, opts);
      assert.equal(r.status, 0, label);
      assert.equal(r.stderr.trim(), 'readiness-session: startup-queue-lock', label);
      assert.equal(existsSync(join(a.dir, 'confirmation.json')), false, `${label}: nothing is confirmed`);
      assert.equal(existsSync(join(a.dir, 'lease-token')), true, `${label}: the transport is kept`);
      assert.equal(w.owner(a.doc), a.token, `${label}: the lease is still the transported token's`);
      assert.equal(existsSync(canary), false, `${label}: the decoy library was never sourced`);
      assert.equal((await checkAdopted(loadStartup(a.startupPath), { env: w.env })).code, 'not-adopted', label);
    }
    for (const [label, tool] of [['project layout', SESSION], ['plugin layout', PLUGIN_SESSION]]) {
      const a = w.attempt();
      assert.equal(w.start(a, { tool }).stderr, '', `${label}: the checkout root adopts silently`);
      const startup = loadStartup(a.startupPath);
      const spy = spyPort();
      assert.deepEqual(await checkAdopted(startup, { env: w.env, sessionTool: tool }), { ok: true }, label);
      assert.equal((await guardedLabel(startup, spy.port, 'ACME-1', true, SOON(), { env: w.env, sessionTool: tool })).ok, true, label);
      assert.equal(spy.calls.length, 1, `${label}: the act reached the port once`);
      assert.deepEqual(await finishAttempt(startup, { env: w.env, sessionTool: tool }), { ok: true, type: 'finish', key: null, outcome: 'finished', evidence_id: null }, label);
      assert.equal(w.status(a.doc), 'free', `${label}: finish released exactly the adopted lease`);
      assert.equal(existsSync(a.dir), false, `${label}: the attempt is removed`);
    }
    assert.equal(existsSync(canary), false);
  });

  test('a session script that hangs, crashes or is absent is not-adopted', async () => {
    const { loadStartup, checkAdopted, finishAttempt } = await load();
    const w = world();
    const startup = loadStartup(w.attempt().startupPath);
    const hang = join(w.root, 'hang.sh'); writeFileSync(hang, '#!/usr/bin/env bash\nsleep 30\n', { mode: 0o755 });
    const crash = join(w.root, 'crash.sh'); writeFileSync(crash, '#!/usr/bin/env bash\nkill -KILL $$\n', { mode: 0o755 });
    assert.equal((await checkAdopted(startup, { env: w.env, sessionTool: hang, timeoutMs: 300 })).code, 'not-adopted');
    assert.equal((await checkAdopted(startup, { env: w.env, sessionTool: crash })).code, 'not-adopted');
    assert.equal((await finishAttempt(startup, { env: w.env, sessionTool: join(w.root, 'absent.sh') })).code, 'not-adopted');
  });
});

describe('C0 fixture sanity', () => {
  test('the built primary CLI exists and the scratch layout is mode 0700', () => {
    ensureCliCopy();
    assert.ok(existsSync(PRIMARY_CLI), `the built primary Jira CLI is required at ${PRIMARY_CLI} (npm run build in scripts/jira)`);
    const s = scratch();
    assert.equal(statSync(s.attempt).mode & 0o777, 0o700);
  });
});
