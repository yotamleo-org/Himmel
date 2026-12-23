#!/usr/bin/env bash
# verify: feature
# mutate: scripts/handover/chief-kit/model-check-report.sh::replay_model; else replay_note
# evidence: the model replay stops a run at its log limit and calls it an infrastructure fault, the boxed install reaches neither this machine's loopback nor an abstract socket and its proxy tunnels only to the npm registry, a node_modules link left by an install is refused, and the model-check report takes any registry model id, states the real-code replay verdict, bundle and head, never passes on a model-only or infrastructure result, while the QA ledger records to a private default path
# not-shown: the 16 MiB default limit (this sandbox caps a file at 10 MiB, https://man7.org/linux/man-pages/man2/setrlimit.2.html), a real npm ci against the public registry (https://registry.npmjs.org/, no network here), a real TLC run (https://github.com/tlaplus/tlaplus; a stand-in java answers here), the real statechart compiler (https://github.com/cursor/plugins), a live pull request read (https://cli.github.com), and macOS, where there is no bwrap (https://github.com/containers/bubblewrap)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/qa/qa-replay-side.mjs ] || fail "no replay runner at this ref"
command -v node >/dev/null 2>&1 || fail "no node"
command -v bwrap >/dev/null 2>&1 || fail "no bwrap"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13215.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
chmod 700 "$w"

cat >"$w/check.mjs" <<'JS'
import { chmodSync, existsSync, mkdirSync, readFileSync, statSync } from 'node:fs';
import { createConnection, createServer } from 'node:net';
import { join, relative } from 'node:path';

const [repo, w] = process.argv.slice(2);
const load = (p) => import(join(repo, p));
const { put, repoWith } = await load('scripts/qa/qa-fixtures.mjs');
const { replayer, sandbox } = await load('scripts/qa/qa-replay-side.mjs');
const bad = [];
const check = (name, ok, got) => {
  console.log(`   ${ok ? 'ok  ' : 'FAIL'} ${name}: ${got}`);
  if (!ok) bad.push(name);
};
process["env"]["HIMMEL_SUITE_SEMAPHORE_DIR"] = join(w, 'slots');

async function once(name, files, step) {
  const dir = join(w, name);
  const work = join(dir, 'work');
  mkdirSync(work, { recursive: true });
  const [head] = repoWith(join(dir, 'repo'), [files]);
  const [got] = await replayer({ repo: join(dir, 'repo'), base: null, head, work, settings: { breach: '^FAIL', timeout_s: 60 } })({ replay: [step] });
  return got;
}

console.log('1. a command that writes 4 MB of log under a 1 MiB limit');
const { cleanEnv, runBounded } = await load('scripts/qa/qa-lib.mjs');
const { classifyReplay } = await load('scripts/qa/qa-replay-side.mjs');
const log = join(w, 'noisy.log');
const ran = await runBounded(['bash', '-c', 'echo "FAIL early"; head -c 4000000 /dev/zero; exit 1'], { cwd: w, env: cleanEnv(), timeoutS: 60, log, logLimit: 1024 * 1024 });
const noisy = classifyReplay(ran, /^FAIL/);
const size = statSync(log).size;
check('the log stays at the limit', size <= 1024 * 1024, `${size} bytes`);
check('the run is an infrastructure fault', noisy.outcome === 'error' && /log limit/.test(noisy.lines.join()), `${noisy.outcome}: ${noisy.lines.join()}`);

const listen = async (address) => {
  const server = createServer((c) => c.end());
  await new Promise((ok) => server.listen(address, ok));
  return server;
};
const local = await listen({ port: 0, host: '127.0.0.1' });
const abstract = `ev-13215-${process.pid}`;
const hidden = await listen(`\0${abstract}`);
const fake = put(w, 'net-bin/npm', `#!/usr/bin/env node
const net = require('node:net');
const reach = (name, opts) => new Promise((done) => {
  const c = net.connect(opts, () => { console.log(name + ' REACHED'); c.destroy(); });
  c.on('error', (e) => console.log(name + ' ' + e.code));
  c.on('close', done);
});
(async () => {
  await reach('loopback', { host: '127.0.0.1', port: ${local.address().port} });
  await reach('abstract', { path: '\\0${abstract}' });
  process.exit(1);
})();
`);
const link = put(w, 'link-bin/npm', "#!/usr/bin/env node\nrequire('node:fs').symlinkSync('..', require('node:path').join(process.argv[4], 'node_modules'));\n");
chmodSync(fake, 0o755);
chmodSync(link, 0o755);
const path = process["env"].PATH;
process["env"].HOME = join(w, 'home');
mkdirSync(process["env"].HOME);

console.log('2. what the boxed install reaches');
process["env"].PATH = `${join(w, 'net-bin')}:${path}`;
check('the sandbox runs here', sandbox({ writable: [], readable: [] }) !== null, 'bwrap');
const install = await once('net', { 'x': 'x' }, { cmd: ['true'], npm: true });
const said = install.runs[0].log ? readFileSync(install.runs[0].log, 'utf8').trim() : install.lines.join();
check('neither this machine nor its abstract socket', /loopback ECONNREFUSED/.test(said) && /abstract ECONNREFUSED/.test(said), said.replaceAll('\n', ', '));
local.close();
hidden.close();

console.log('3. what the proxy tunnels to');
if (!existsSync(join(repo, 'scripts/qa/qa-install-proxy.mjs'))) check('a registry-only proxy', false, 'there is none at this ref');
else {
  const { serveProxy } = await load('scripts/qa/qa-install-proxy.mjs');
  const registry = await listen({ port: 0, host: '127.0.0.1' });
  const dir = join(w, 'proxy');
  mkdirSync(dir);
  const proxy = await serveProxy(dir, { dial: () => createConnection(registry.address().port, '127.0.0.1') });
  for (const [target, want] of [['registry.npmjs.org:443', '200'], ['example.org:443', '403'], ['localhost:443', '403'], ['registry.npmjs.org:80', '403']]) {
    const answer = await new Promise((done) => {
      let got = '';
      const c = createConnection(relative(process.cwd(), proxy.socket), () => c.write(`CONNECT ${target} HTTP/1.1\r\n\r\n`));
      c.on('data', (d) => { got += d; if (got.includes('\r\n\r\n')) c.destroy(); });
      c.on('close', () => done(got.split(' ')[1]));
    });
    check(target, answer === want, `answered ${answer}`);
  }
  proxy.close();
  registry.close();
}

console.log('4. an install that leaves node_modules as a link');
process["env"].PATH = `${join(w, 'link-bin')}:${path}`;
const linked = await once('link', { 'x': 'x' }, { cmd: ['true'], npm: true });
check('refused before the suite', linked.outcome === 'error' && /not a plain directory/.test(linked.lines.join()), `${linked.outcome}: ${linked.lines.join()}`);

if (bad.length > 0) console.log(`   failed: ${bad.join('; ')}`);
process.exit(bad.length > 0 ? 1 : 0);
JS
node "$w/check.mjs" "$repo" "$w" || fail "a replay bound does not hold"

report_uses_registry() {
    unset HIMMEL_QA_LEDGER
    echo "1. the ledger has a default path"
    said="$(HOME="$w/ledger-home" node scripts/qa/qa-scorecard.mjs 2>&1)" || fail "the scorecard needs a ledger argument: $said"
    printf '%s\n' "${said%%$'\n'*}"
    HOME="$w/ledger-home" node scripts/qa/qa-ledger.mjs cost --label wave-1 --tokens 1 --source "usage ledger" || fail "a cost row was not recorded at the default path"
    [ -n "$(find "$w/ledger-home" -name qa-ledger.jsonl -size +0)" ] || fail "no ledger under the home folder"
    echo "   ok   recorded at the default path in a scratch home"

    echo "2. the report on registry model ids, with the replay on fixture code"
    [ -f scripts/qa/report-registry.test.mjs ] || fail "no report rows at this ref"
    node --test --test-reporter=tap scripts/qa/report-registry.test.mjs >"$w/rows.txt" 2>&1
    rc=$?
    grep -E '^(not )?ok ' "$w/rows.txt"
    [ "$rc" -eq 0 ] || fail "a report row failed"
}

report_uses_registry
echo "EVIDENCE-CLAIM holds"
