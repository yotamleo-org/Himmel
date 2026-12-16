#!/usr/bin/env bash
# required.sh - decides whether a PR needs before/after evidence and finds a trusted evidence comment for a head (D10).
#   required.sh decide --proof <file> --changed <file>  |  required.sh match --comments <json file> --head <40 hex>
set -uo pipefail

command -v node >/dev/null 2>&1 || { printf 'required.sh: node is missing\n' >&2; exit 2; }

read -r -d '' JS <<'JS_END' || true
const fs = require('fs');
const [verb, ...rest] = process.argv.slice(1);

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
const exempt = (p) => {
    if (DOCS_ROOT.test(p)) return true;
    if (/^docs\//.test(p) && !STEERS.some((r) => r.test(p))) return true;
    return [...TESTS, ...CHORE].some((r) => r.test(p));
};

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
} else if (verb === 'runtime') {
    const isRuntime = (p) => !exempt(p) && !/^\.github\//.test(p) && !/^scripts\/evidence\/drivers\//.test(p)
        && (!/\.(md|txt)$/.test(p) || STEERS.some((r) => r.test(p)));
    for (const p of rest) if (isRuntime(p)) process.stdout.write(`${p}\n`);
    process.exitCode = 0;
} else {
    die('usage: required.sh decide --proof <file> --changed <file> | match --comments <json file> --head <40 hex> | runtime <path>...');
}
JS_END

exec node -e "$JS" -- "$@"
