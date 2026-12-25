// Can a new or changed test fail at all? Usage: honesty-canfail.mjs [--run] [--files PATH...]
// Added files: H1 refuses; H2 and H3 print until PROVEN_REFUSES. Changed files: print only. --run also runs the test with its file broken.
import { execFileSync, spawnSync } from 'node:child_process';
import { chmodSync, existsSync, lstatSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, extname, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { vendoredRoot } from '../lanes/skill-cost.mjs';

const PROVEN_REFUSES = false;

const CHANGED_MAX_S = 30;
const BUDGET_S = 120;
const TEST_RE = /(^|\/)test[-_][^/]*\.(sh|py|mjs|cjs|js|ts|tsx)$|\.(test|spec)\.(mjs|cjs|js|jsx|ts|tsx|mts|cts)$/;
const SKIP_SEGMENTS = new Set(['dist', 'node_modules', 'fixture', 'fixtures', '__fixtures__', 'testdata']);
const CODE_KIND = { '.sh': 'sh', '.bash': 'sh', '.mjs': 'js', '.cjs': 'js', '.js': 'js', '.jsx': 'js', '.ts': 'js', '.mts': 'js', '.cts': 'js', '.tsx': 'js', '.py': 'py' };
const BREAK = {
  fail: { sh: 'return 97 2>/dev/null || exit 97', js: 'process.exit(97);', py: 'raise SystemExit(97)' },
  silent: { sh: 'return 0 2>/dev/null || exit 0', js: 'process.exit(0);', py: 'raise SystemExit(0)' },
};

function git(root, args) {
  return execFileSync('git', args, { cwd: root, encoding: 'utf8', maxBuffer: 1 << 28, stdio: ['ignore', 'pipe', 'pipe'] });
}

const nul = (s) => s.split('\0').filter(Boolean);

export function isTest(path, root) {
  if (!TEST_RE.test(path)) return false;
  if (path.split('/').slice(0, -1).some((s) => SKIP_SEGMENTS.has(s))) return false;
  return vendoredRoot(join(root, path), root) === null;
}

function baseRef(root) {
  if (process.env.HONESTY_BASE) return process.env.HONESTY_BASE;
  try {
    return git(root, ['merge-base', 'origin/main', 'HEAD']).trim();
  } catch {
    try {
      return git(root, ['rev-parse', '--verify', '-q', 'HEAD']).trim();
    } catch {
      return null;
    }
  }
}

function cutBeforeTheCheck(root) {
  try {
    const fork = git(root, ['merge-base', process.env.HONESTY_BASE || 'origin/main', process.env.HONESTY_HEAD || 'HEAD']).trim();
    return git(root, ['ls-tree', '--name-only', fork, '--', 'scripts/lint/honesty-canfail.mjs']).trim() === '';
  } catch {
    return false;
  }
}

function candidates(root, base) {
  if (!base) return { added: [], changed: [] };
  const diff = (filter) => nul(git(root, ['diff', '--no-renames', '--name-only', '-z', `--diff-filter=${filter}`, base, '--']));
  const untracked = nul(git(root, ['ls-files', '-z', '--others', '--exclude-standard']));
  const tests = (list) => list.filter((p) => isTest(p, root) && lstatSync(join(root, p), { throwIfNoEntry: false }));
  return { added: tests([...diff('A'), ...untracked]), changed: tests(diff('M')) };
}

const read = (root, p) => readFileSync(join(root, p), 'utf8');

export function declared(root, test) {
  for (const line of read(root, test).split('\n').slice(0, 40)) {
    const m = /^\s*(?:#|\/\/|\*)\s*Tests:\s*(.+?)\s*$/.exec(line);
    if (m) return m[1].split(/[\s,]+/).filter(Boolean);
  }
  return [];
}

function h1(root, test, files) {
  const named = declared(root, test);
  if (!named.length) return `${test} has no "# Tests: <path>" line. Name the one file this test would notice breaking.`;
  const bad = named.filter((p) => !files.has(p) || isTest(p, root));
  return bad.length ? `${test} has a "Tests:" line naming ${bad.join(' ')}, which is no tracked file apart from tests. Name the file under test.` : null;
}

const PASS_NAME = /^(t_|_)?(pass|passed|ok)$/i;
const FAIL_NAME = /^(t_|_)?(fail(ed|_[a-z0-9_]+)?|(assert|expect|check)(_[a-z0-9_]+)?|bad|nok|no|ko|ng|die|abort|false)$/i;

function walk(node, visit) {
  if (Array.isArray(node)) {
    for (const n of node) walk(n, visit);
  } else if (node && typeof node === 'object') {
    visit(node);
    for (const v of Object.values(node)) walk(v, visit);
  }
}

const literal = (word) => (word?.Parts ?? []).map((p) => (p.Value !== undefined ? p.Value : literal(p))).join('');

function branchKind(stmts) {
  let passes = false;
  let fails = false;
  const fed = new Set();
  walk(stmts, (n) => {
    if (n.Type === 'BinaryCmd' && n.Op.startsWith('|') && n.Op !== '||') fed.add(n.X?.Cmd);
    if (n.Type !== 'CallExpr') return;
    const [name, ...args] = (n.Args ?? []).map(literal);
    if (PASS_NAME.test(name ?? '')) passes = true;
    if (FAIL_NAME.test(name ?? '')) fails = true;
    if ((name === 'exit' || name === 'return') && args.length && args[0] !== '0') fails = true;
    if (args.some((a) => /^\W*FAIL/.test(a))) fails = true;
    if (!fed.has(n) && (name === 'echo' || name === 'printf') && args.some((a) => /^\W*(PASS|ok)\b/.test(a))) passes = true;
    if ((n.Assigns ?? []).some((a) => /fail/i.test(a.Name?.Value ?? ''))) fails = true;
  });
  return { passes, fails };
}

export function allPassIfs(source) {
  const r = spawnSync('shfmt', ['-ln', 'bash', '--to-json'], { input: source, encoding: 'utf8', maxBuffer: 1 << 28 });
  if (r.error?.code === 'ENOENT') return null;
  if (r.status !== 0) return false;
  const lines = [];
  const elifs = new Set();
  walk(JSON.parse(r.stdout), (n) => {
    if (!n.Cond || !n.Then || !n.FiPos || elifs.has(n)) return;
    const branches = [];
    for (let cur = n; cur; cur = cur.Else) {
      elifs.add(cur);
      branches.push(cur);
    }
    if (branches.length < 2 || branches.at(-1).Cond) return;
    if (branches.map((b) => branchKind(b.Then)).every((k) => k.passes && !k.fails)) lines.push(n.Position.Line);
  });
  return lines;
}

function kindOf(root, p) {
  const ext = extname(p);
  if (CODE_KIND[ext]) return CODE_KIND[ext];
  if (ext === '' && read(root, p).startsWith('#!')) return 'sh';
  return null;
}

function broken(root, p, how) {
  const kind = kindOf(root, p);
  if (!kind) return '';
  const text = read(root, p);
  const stmt = `${BREAK[how][kind]}\n`;
  if (!text.startsWith('#!')) return stmt + text;
  const cut = text.indexOf('\n') + 1;
  return text.slice(0, cut) + stmt + text.slice(cut);
}

function runner(root, test) {
  const ext = extname(test);
  if (ext === '.sh') return ['bash', test];
  if (ext === '.py') return /\bunittest\.main\b|__main__/.test(read(root, test)) ? ['python3', test] : ['python3', '-m', 'pytest', '-q', '-p', 'no:cacheprovider', test];
  if (/['"](bun:test|vitest)['"]/.test(read(root, test)) || /\.[mc]?tsx?$/.test(test)) return ['bun', 'test', `./${test}`];
  return ['node', '--test', test];
}

function which(name) {
  return (process.env.PATH ?? '').split(':').map((d) => join(d, name)).find((p) => existsSync(p)) ?? null;
}

export function sandbox(root) {
  if (process.platform !== 'linux' || !which('bwrap') || !which('prlimit')) return null;
  const work = mkdtempSync(join(tmpdir(), 'honesty-canfail.'));
  const script = join(root, 'scripts/lib/sandbox-run.sh');
  const masks = join(work, 'masks');
  spawnSync('bash', [script, '--write-mask-list', masks], { cwd: root, stdio: 'ignore' });
  const gitDir = resolve(root, git(root, ['rev-parse', '--git-common-dir']).trim());
  let n = 0;
  return {
    close: () => rmSync(work, { recursive: true, force: true }),
    run(test, breaks, how, limitS) {
      const [name, ...args] = runner(root, test);
      const found = which(name);
      if (!found) return { rc: 125, rows: 0, seconds: 0, out: `${name} not found` };
      const bin = realpathSync(found);
      const opts = /^(node|bun)$/.test(name) || /\b(node|bun)\b/.test(read(root, test)) ? ['--no-address-cap'] : [];
      if (!gitDir.startsWith(`${root}${sep}`)) opts.push('--read-only', gitDir);
      if (!/^\/(usr|bin)\//.test(bin)) opts.push('--read-only', dirname(bin));
      for (const p of breaks) {
        const copy = join(work, `b${n++}`);
        writeFileSync(copy, broken(root, p, how));
        chmodSync(copy, statSync(join(root, p)).mode & 0o777);
        opts.push('--bind-over', copy, join(root, p));
      }
      const setup = 'PATH="$1:$PATH:/usr/local/bin"; shift; git config --global user.name lint && git config --global user.email lint@example.invalid && git config --global init.defaultBranch main && git config --global safe.directory "*"; exec "$@"';
      const t0 = Date.now();
      const r = spawnSync('timeout', ['-k', '5', String(limitS), 'bash', script, ...opts, '--', 'bash', '-c', setup, '_', dirname(bin), name, ...args], {
        cwd: root, encoding: 'utf8', maxBuffer: 1 << 26, env: { ...process.env, SANDBOX_RUN_MASK_LIST: masks },
      });
      const out = `${r.stdout ?? ''}${r.stderr ?? ''}`;
      return { rc: r.status ?? 124, rows: (out.match(/^\s*(\[?PASS\]?|ok\b|✓)/gm) ?? []).length, seconds: (Date.now() - t0) / 1000, out };
    },
  };
}

function imports(source, target) {
  const stem = basename(target, extname(target)).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  if (extname(target) === '.py') return new RegExp(`^\\s*(from\\s+[\\w.]*\\b${stem}\\s+import|import\\s+[\\w.]*\\b${stem}\\b)`, 'm').test(source);
  return new RegExp(`(\\bfrom|\\bimport|\\brequire)\\s*\\(?\\s*['"]\\.[^'"]*/${stem}(\\.[mc]?[jt]sx?)?['"]`).test(source);
}

export function runBroken(root, box, test, targets, limitS) {
  const base = box.run(test, [], 'fail', limitS);
  if (base.rc !== 0) return { base };
  const short = Math.ceil(Math.max(2 * base.seconds + 10, 20));
  const fail = box.run(test, targets, 'fail', short);
  const code = targets.filter((p) => kindOf(root, p) === 'sh');
  const silent = fail.rc !== 0 && code.length ? box.run(test, code, 'silent', short) : null;
  return { base, fail, silent };
}

function guessed(root, test, files) {
  const byBase = new Map();
  for (const f of files) {
    if (isTest(f, root)) continue;
    byBase.set(basename(f), [...(byBase.get(basename(f)) ?? []), f]);
  }
  const words = new Set(read(root, test).match(/[A-Za-z0-9_.-]+\.[A-Za-z0-9]+/g) ?? []);
  return [...words].flatMap((w) => (w.length >= 6 && (byBase.get(w)?.length ?? 9) <= 3 ? byBase.get(w) : []));
}

function durations(root) {
  const file = join(root, 'scripts/ci/suite-durations.tsv');
  if (!existsSync(file)) return new Map();
  return new Map(readFileSync(file, 'utf8').split('\n').map((l) => l.split('\t')).filter((c) => c.length > 1).map((c) => [c[0], Number(c[1])]));
}

function main(argv) {
  const run = argv[0] === '--run';
  const rest = run ? argv.slice(1) : argv;
  if (rest.length && rest[0] !== '--files') {
    console.error('usage: honesty-canfail.mjs [--run] [--files PATH...]');
    return 2;
  }
  const root = realpathSync(git(process.cwd(), ['rev-parse', '--show-toplevel']).trim());
  let { added, changed } = candidates(root, baseRef(root));
  if (rest.length) {
    const want = new Set(rest.slice(1).map((p) => relative(root, resolve(p)).split(sep).join('/')));
    added = added.filter((p) => want.has(p));
    changed = changed.filter((p) => want.has(p));
  }
  if (!added.length && !changed.length) return 0;
  const files = new Set([...nul(git(root, ['ls-files', '-z'])), ...nul(git(root, ['ls-files', '-z', '--others', '--exclude-standard']))]);
  let rc = 0;
  const report = (refuses, line) => {
    console.log(refuses ? line : `note: ${line}`);
    if (refuses) rc = 1;
  };
  let noShfmt = false;
  const grace = cutBeforeTheCheck(root);
  const links = new Set([...added, ...changed].filter((p) => lstatSync(join(root, p)).isSymbolicLink()));
  for (const test of links) report(added.includes(test), `${test} is a link. Add the test as a file.`);
  added = added.filter((p) => !links.has(p));
  changed = changed.filter((p) => !links.has(p));
  for (const test of [...added, ...changed]) {
    const isNew = added.includes(test);
    const header = h1(root, test, files);
    if (header) report(isNew && !grace, header);
    if (test.endsWith('.sh')) {
      const lines = allPassIfs(read(root, test));
      if (lines === null) noShfmt = true;
      if (lines === false) report(isNew && process.env.OXLINT_FAIL_CLOSED === '1', `${test} could not be parsed by shfmt, so the check for an if whose every branch passes did not run.`);
      for (const line of lines || []) report(PROVEN_REFUSES && isNew, `${test}:${line} every branch of this if passes, so the row can't fail. Make one branch fail, or print SKIP and leave non-zero.`);
    }
  }
  if (noShfmt) report(process.env.OXLINT_FAIL_CLOSED === '1', 'shfmt not found on PATH: the check for an if whose every branch passes did not run.');
  if (!run) return rc;

  const box = sandbox(root);
  if (!box) {
    console.log('note: the runs with the tested file broken did not run: they need Linux with bubblewrap.');
    return rc;
  }
  try {
    const probe = spawnSync('bash', [join(root, 'scripts/lib/sandbox-run.sh'), '--', 'true'], { cwd: root, encoding: 'utf8' });
    if (probe.status !== 0) {
      console.log(`${process.env.GITHUB_ACTIONS ? '::warning::' : 'note: '}the runs with the tested file broken did not run: the sandbox cannot start here (${probe.stderr.trim().split('\n').at(-1) ?? ''}).`);
      return rc;
    }
    const known = durations(root);
    let spent = 0;
    for (const test of [...added, ...changed]) {
      const isNew = added.includes(test);
      if (!isNew && !(known.get(test) <= CHANGED_MAX_S && spent < BUDGET_S)) {
        console.log(`note: ${test}: not run, over the limit`);
        continue;
      }
      let targets = declared(root, test).filter((p) => files.has(p) && !isTest(p, root));
      if (!targets.length && !isNew) targets = guessed(root, test, files);
      if (!targets.length) continue;
      const r = runBroken(root, box, test, targets, isNew ? 120 : 60);
      if (!isNew) spent += [r.base, r.fail, r.silent].reduce((s, x) => s + (x?.seconds ?? 0), 0);
      const what = targets.join(' ');
      if (!r.fail) {
        console.log(`note: ${test}: not run in the sandbox (exit ${r.base.rc} with nothing broken): ${r.base.out.trim().split('\n').at(-1) ?? ''}`);
        continue;
      }
      if (r.fail.rc === 0 && /^\s*(\[?SKIP\]?)\b/m.test(r.base.out)) {
        console.log(`note: ${test}: not judged, it skips a part here`);
        continue;
      }
      if (r.fail.rc === 125) {
        console.log(`note: ${test}: not judged, the broken copy could not be put in place: ${r.fail.out.trim().split('\n').at(-1)}`);
        continue;
      }
      if ([r.fail, r.silent].some((x) => x?.rc === 124 || x?.rc === 137)) {
        console.log(`note: ${test}: not judged, the run with ${what} broken hit the time limit`);
        continue;
      }
      const loaded = targets.filter((p) => kindOf(root, p) !== 'sh' && imports(read(root, test), p));
      if (r.fail.rc !== 0 && loaded.length) {
        console.log(`note: ${test}: not judged, it imports ${loaded.join(' ')}, so breaking that only stops the load`);
        continue;
      }
      const refuses = PROVEN_REFUSES && isNew;
      if (r.fail.rc === 0) {
        report(refuses, `${test} is still green (${r.fail.rows} of ${r.base.rows} rows) with ${what} broken. It tests its own copy or the source text. Call the real file and assert on what it prints or writes.`);
        continue;
      }
      if (r.silent?.rc === 0) report(refuses, `${test} is green when ${what} does nothing. Assert on its output, not only on its exit status.`);
      if (r.fail.rows > 0) console.log(`for the review: ${r.fail.rows} of ${r.base.rows} rows of ${test} pass with ${what} broken. Which of them test the product?`);
    }
  } finally {
    box.close();
  }
  return rc;
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = main(process.argv.slice(2));
  } catch (err) {
    console.error(`honesty-canfail: ${err.message}`);
    process.exitCode = 1;
  }
}
