#!/usr/bin/env bash
# required.sh - decides whether a PR needs before/after evidence and finds a trusted evidence comment for a head (D10).
#   required.sh decide --proof <file> --changed <file>  |  required.sh match --comments <json file> --head <40 hex>
set -uo pipefail

command -v node >/dev/null 2>&1 || { printf 'required.sh: node is missing\n' >&2; exit 2; }

read -r -d '' JS <<'JS_END' || true
const fs = require('fs');
const [TSV, verb, ...rest] = process.argv.slice(1);

const die = (why) => { process.stderr.write(`required.sh: ${why}\n`); process.exit(2); };
const out = (line, code) => { process.stdout.write(`${line}\n`); process.exit(code); };
const read = (path) => { try { return fs.readFileSync(path, 'utf8'); } catch { return die(`cannot read ${path}`); } };
const flags = (names) => {
    const got = {};
    for (let i = 0; i < rest.length; i += 2) {
        if (!names.includes(rest[i]) || i + 1 >= rest.length || rest[i] in got) die(`usage: required.sh decide --proof <file> --changed <file> | match --comments <json file> --head <40 hex>`);
        got[rest[i]] = rest[i + 1];
    }
    if (!names.every((n) => n in got)) die(`${verb} needs ${names.join(' ')}`);
    return got;
};
const lines = (text) => text.split('\n').map((l) => l.replace(/\r$/, ''));

const DOCS_ROOT = /^(README|CONTRIBUTING|CHANGELOG|SECURITY|CODE_OF_CONDUCT|THIRD-PARTY-NOTICES)\.md$/;
const STEERS = [/(^|\/)(AGENTS|CLAUDE|GEMINI|SKILL)\.md$/, /(^|\/)\.(agents|claude|codex|gemini)\//];
const TESTS = [/(^|\/)test-[^/]*\.sh$/, /(^|\/)test_[^/]*\.py$/, /\.test\.[A-Za-z0-9]+$/, /(^|\/)tests?\//, /(^|\/)fixtures\//, /(^|\/)testdata\//];
const CHORE = [/^\.github\/dependabot\.yml$/, /(^|\/)bun\.lock$/, /(^|\/)package-lock\.json$/, /(^|\/)uv\.lock$/, /^LICENSE/, /(^|\/)\.gitignore$/, /(^|\/)\.gitattributes$/, /(^|\/)\.gitkeep$/];
const POLICY = [/^scripts\/verify\/e2e-proofs\.tsv$/, /^scripts\/verify\/e2e-active$/];
const exempt = (p) => {
    if (DOCS_ROOT.test(p)) return true;
    if (/^scripts\/evidence\/drivers\//.test(p)) return true;
    if (/^docs\//.test(p) && !STEERS.some((r) => r.test(p))) return true;
    return [...TESTS, ...CHORE, ...POLICY].some((r) => r.test(p));
};
const isRuntime = (p) => !exempt(p) && !/^\.github\//.test(p)
    && (!/\.(md|txt)$/.test(p) || STEERS.some((r) => r.test(p)));

const ANY = () => true;
const CLASSES = {
    'docs-only': (p) => /\.md$/.test(p),
    'test-only': (p) => /(^|\/)test[^/]*$/.test(p),
    'comment-only': ANY, vm: ANY, macos: ANY, 'nested-bwrap': ANY, 'live-api': ANY, 'browser-tui': ANY, 'host-tool': ANY,
};
const SYNTAX = 'Evidence: none (class: <class>; paths: <file or dir/>, ...) — <reason>';

const optOut = (line) => {
    const m = /^Evidence:[ \t]+none(?:[ \t]+\(((?:[^()]|\([^()]*\))*)\))?[ \t]+(—|--|-)[ \t]+(.{10,})$/u.exec(line);
    if (!m || m[3].trim().length < 10) die('Evidence: none needs a reason of 10 or more characters');
    const reason = m[3];
    const scope = /^[ \t]*class:[ \t]*([A-Za-z-]+)[ \t]*;[ \t]*paths:(.*)$/.exec(m[1] || '');
    if (!scope) return { reason, why: `no class and paths scope; write ${SYNTAX}` };
    const name = scope[1].toLowerCase();
    if (!Object.hasOwn(CLASSES, name)) return { reason, why: `unknown class ${name}; use one of ${Object.keys(CLASSES).join(', ')}` };
    const paths = scope[2].split(',').map((p) => p.trim().replace(/^`|`$/g, '')).filter((p) => p !== '');
    if (paths.length === 0) return { reason, why: 'the paths list is empty' };
    return { reason, covers: (p) => CLASSES[name](p) && paths.some((s) => (s.endsWith('/') ? p.startsWith(s) : p === s)) };
};

const USAGE_E2E = 'usage: required.sh e2e --proof <file> --changed <file> --title <title> --main-registry <file> --head-registry <file> --active <file> [--keyless] | e2e --declared <file>';
const unread = (input, why) => die(`unread ${input}: ${why}`);
const input = (name, path) => { try { return lines(fs.readFileSync(path, 'utf8')); } catch { return unread(name, `cannot read ${path}`); } };
const ID = '[a-z0-9][a-z0-9-]{0,47}';
const E2E_LINE = new RegExp(`^E2E:[ \\t]+(browser|vm)[ \\t]+(${ID}(?:[ \\t]*,[ \\t]*${ID})*)[ \\t]*$`);
const declared = (proof) => {
    const named = [], bad = [];
    for (const l of proof.filter((x) => x.startsWith('E2E:'))) {
        const m = E2E_LINE.exec(l);
        if (m) for (const id of m[2].split(',')) named.push({ kind: m[1], id: id.trim() });
        else bad.push(l);
    }
    return { named, bad };
};
const matching = (ere, paths, name) => {
    const r = require('child_process').spawnSync('grep', ['-E', '-n', '--', ere], { input: `${paths.join('\n')}\n`, encoding: 'utf8' });
    if (r.status !== 0 && r.status !== 1) unread(name, `bad pattern ${ere}`);
    return new Set(r.stdout.split('\n').filter(Boolean).map((l) => paths[Number(l.split(':')[0]) - 1]));
};
const vmTarget = (target) => {
    let t;
    try { t = JSON.parse(target); } catch { return null; }
    const strings = (a) => Array.isArray(a) && a.length > 0 && a.every((x) => typeof x === 'string' && x !== '');
    return t && typeof t.harness === 'string' && strings(t.argv) && strings(t.asserts) && t.argv[0] === t.harness ? t : null;
};
const registry = (name, path) => input(name, path).filter((l) => l.trim() !== '' && !l.startsWith('#')).map((l) => {
    const cols = l.split('\t');
    const [id, kind, target, covers] = cols;
    let ok = cols.length === 4 && new RegExp(`^${ID}$`).test(id) && covers !== '';
    if (ok && kind === 'browser') ok = /^scripts\/config-ui\/tests\/e2e\/[A-Za-z0-9._-]+\.e2e\.ts::.+$/.test(target) && covers.startsWith('^scripts/config-ui/');
    else if (ok) ok = kind === 'vm' && vmTarget(target) !== null;
    if (!ok) unread(name, `malformed row: ${l}`);
    matching(covers, [''], name);
    return { id, kind, target, covers };
});
const e2e = () => {
    if (rest[0] === '--declared') {
        if (rest.length !== 2) die(USAGE_E2E);
        for (const n of declared(input('proof', rest[1])).named) process.stdout.write(`${n.id}\n`);
        return;
    }
    const valued = ['--proof', '--changed', '--title', '--main-registry', '--head-registry', '--active'];
    const got = {};
    let keyless = false;
    for (let i = 0; i < rest.length; i += 1) {
        if (rest[i] === '--keyless') { keyless = true; continue; }
        if (!valued.includes(rest[i]) || i + 1 >= rest.length || rest[i] in got) die(USAGE_E2E);
        got[rest[i]] = rest[i + 1];
        i += 1;
    }
    if (!valued.every((n) => n in got)) die(USAGE_E2E);

    const proof = input('proof', got['--proof']);
    if (keyless && proof.some((l) => l.trim() !== '')) unread('proof', '--keyless needs an empty proof');
    const changed = input('changed', got['--changed']).filter((l) => l.trim() !== '');
    if (changed.length === 0) unread('changed', 'it lists no paths');
    const main = registry('main-registry', got['--main-registry']);
    const head = registry('head-registry', got['--head-registry']);
    const activeLines = input('active', got['--active']).filter((l) => l.trim() !== '');
    if (!activeLines.every((l) => l === 'browser' || l === 'vm')) unread('active', 'each line is browser or vm');
    const active = new Set(activeLines);
    const classes = {};
    for (const l of input('paths.tsv', TSV)) {
        const [cls, ere] = l.split('\t');
        if (!['darwin', 'browser', 't3'].includes(cls) || !ere) continue;
        classes[cls] = new Set([...(classes[cls] || []), ...matching(ere, changed, 'paths.tsv')]);
    }
    const has = (cls, p) => Boolean(classes[cls]?.has(p));

    const mainIds = new Set(main.map((r) => r.id));
    const added = new Set(head.filter((r) => r.kind === 'browser' && !mainIds.has(r.id)));
    const rows = [...main, ...added];
    const harnesses = new Set(main.filter((r) => r.kind === 'vm').map((r) => vmTarget(r.target).harness));
    const kindOf = (p) => (has('darwin', p) ? 'darwin' : harnesses.has(p) ? 'ordinary' : has('browser', p) ? 'browser' : has('t3', p) ? 'vm' : 'ordinary');

    const fails = [];
    const seenIds = new Set(), seenTargets = new Set();
    for (const r of rows) {
        if (seenIds.has(r.id)) fails.push(`duplicate ${r.id}`);
        if (seenTargets.has(r.target)) fails.push(`duplicate ${r.target}`);
        seenIds.add(r.id);
        seenTargets.add(r.target);
    }
    const { named, bad } = declared(proof);
    for (const l of bad) fails.push(`malformed line: ${l}`);
    for (const n of named) if (!rows.some((r) => r.id === n.id && r.kind === n.kind)) fails.push(`unknown ${n.kind} journey ${n.id}`);

    for (const p of changed) process.stdout.write(`path ${kindOf(p)} ${p}\n`);
    const owed = changed.filter((p) => isRuntime(p) && active.has(kindOf(p)));
    if (keyless && owed.some((p) => kindOf(p) === 'vm')) fails.push('a vm change needs a ticket');
    const required = [];
    const covered = new Set();
    for (const row of rows) {
        const own = owed.filter((p) => kindOf(p) === row.kind);
        const hit = own.length > 0 ? matching(row.covers, own, mainIds.has(row.id) ? 'main-registry' : 'head-registry') : new Set();
        for (const p of hit) covered.add(p);
        if (hit.size > 0) {
            required.push(row);
        }
    }
    for (const r of required) process.stdout.write(`require ${r.kind} ${r.id} ${r.target}\n`);
    for (const p of owed) if (!covered.has(p)) fails.push(`no registered ${kindOf(p)} journey covers ${p}`);
    if (!keyless) for (const r of required) if (r.kind === 'vm' && !named.some((n) => n.id === r.id && n.kind === r.kind)) fails.push(`required journey ${r.id} not named`);
    const feat = /^\s*feat(\([^()]*\))?!?(:|$)/i.test(got['--title']);
    if (feat && required.some((r) => r.kind === 'browser') && !required.some((r) => added.has(r))) fails.push('a feat must register a new journey');

    if (fails.length > 0) { process.stdout.write(`e2e: FAIL ${fails[0]}\n`); process.exitCode = 1; return; }
    process.stdout.write(required.length > 0 ? 'e2e: required\n' : 'e2e: not required (no active-kind path)\n');
};

if (verb === 'decide') {
    const o = flags(['--proof', '--changed']);
    const proof = lines(read(o['--proof']));
    const none = proof.filter((l) => /^Evidence:[ \t]+none([ \t]|$)/.test(l));
    const beforeAfter = proof.some((l) => /^Evidence:[ \t]+before-after([ \t]|$)/.test(l));
    if (beforeAfter && none.length > 0) die('conflicting Evidence lines');
    const optOuts = none.map(optOut);
    if (beforeAfter) out('evidence: required', 0);
    const changed = lines(read(o['--changed'])).filter((l) => l.trim() !== '');
    if (changed.length === 0) die('--changed lists no paths');
    const behaviour = changed.filter((p) => !exempt(p));
    if (behaviour.length === 0) {
        out('evidence: not required (exempt: docs/test/chore only)', 0);
    }
    const valid = optOuts.filter((x) => x.covers);
    const uncovered = behaviour.filter((p) => !valid.some((x) => x.covers(p)));
    if (uncovered.length === 0) out(`evidence: not required (opt-out: ${valid.filter((x) => behaviour.some(x.covers)).map((x) => x.reason).join('; ')})`, 0);
    for (const x of optOuts) if (x.why) process.stderr.write(`required.sh: opt-out refused: ${x.why}\n`);
    if (valid.length > 0) process.stderr.write(`required.sh: opt-out refused: no scope covers ${uncovered[0]}\n`);
    out('evidence: required', 0);
} else if (verb === 'match') {
    const o = flags(['--comments', '--head']);
    const head = o['--head'];
    if (!/^[0-9a-f]{40}$/.test(head)) die('--head needs 40 lowercase hex characters');
    let data;
    try { data = JSON.parse(read(o['--comments'])); } catch { die('invalid comments JSON'); }
    if (!Array.isArray(data)) die('invalid comments JSON');
    const marker = `<!-- himmel:evidence-${head} -->`;
    const trusted = new Set(['OWNER', 'MEMBER', 'COLLABORATOR']);
    const satisfies = (c) => {
        if (c === null || typeof c !== 'object' || typeof c.body !== 'string' || !trusted.has(c.author_association)) return false;
        const body = lines(c.body).filter((l) => l.trim() !== '');
        return body[body.length - 1] === marker && /manifest\.json\]\([^)]*\) sha256 `[0-9a-f]{64}`/.test(c.body);
    };
    const hit = data.flat().find(satisfies);
    if (hit) out(`evidence: ok ${hit.html_url}`, 0);
    out(`evidence: FAIL no trusted before/after evidence for head ${head.slice(0, 12)}`, 1);
} else if (verb === 'e2e') {
    e2e();
} else if (verb === 'runtime') {
    for (const p of rest) if (isRuntime(p)) process.stdout.write(`${p}\n`);
    process.exitCode = 0;
} else {
    die('usage: required.sh decide --proof <file> --changed <file> | match --comments <json file> --head <40 hex> | runtime <path>... | e2e <flags>');
}
JS_END

exec node -e "$JS" -- "$(dirname "${BASH_SOURCE[0]}")/../verify/paths.tsv" "$@"
