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

// A reason must name a sandbox limit; test coverage or CI alone proves no behaviour.
const LIMIT = /\b(network|internet|credentials?|api[- ]keys?|paid|live[- ](paid[- ])?api|vms?|virtual machines?|macos|tart|nested|bwrap|namespaces?|sandbox|browser|tui|desktop|operator.?s? home|real home|hardware|gpu|systemd|sudo|docker|keychain|home directory|docs-only|comment-only)\b|\$\{?HOME\b|~\//i;
const BROAD = /^(\*+|\*\*\/\*+|\.\/\*+)$/;
const SPECIAL = /[\\^.+(){}|[\]$]/g;
const globRe = (g) => {
    const dir = g.endsWith('/');
    const base = dir ? g.slice(0, -1) : g;
    const body = base.replace(SPECIAL, '\\$&').replace(/(^|\/)\*\*\//g, '$1\u0001').replace(/\*\*/g, '\u0000').replace(/\*/g, '[^/]*').replace(/\?/g, '[^/]').replace(/\u0001/g, '(?:.*/)?').replace(/\u0000/g, '.*');
    return new RegExp('^' + body + (dir ? '/.*' : '') + '$');
};
const PROBES = ['a', '.a', 'a/b.c', 'scripts/x/y.sh', 'a/b/c/d/e.f'];

if (verb === 'decide') {
    const o = flags(['--proof', '--changed']);
    const proof = lines(read(o['--proof']));
    const none = proof.filter((l) => /^Evidence:[ \t]+none([ \t(]|$)/.test(l));
    const beforeAfter = proof.some((l) => /^Evidence:[ \t]+before-after([ \t]|$)/.test(l));
    if (beforeAfter && none.length > 0) die('conflicting Evidence lines');
    const changed = lines(read(o['--changed'])).filter((l) => l.trim() !== '');
    if (none.length > 0) {
        const m = /^Evidence:[ \t]+none(?:[ \t]+\(scope:([^)]*)\))?[ \t]+(—|--|-)[ \t]+(.{10,})$/u.exec(none[0]);
        if (!m || m[3].trim().length < 10) die('Evidence: none needs a reason of 10 or more characters, written as: Evidence: none (scope: <path glob>[, ...]) - <reason>');
        const reason = m[3];
        const scope = m[1] === undefined ? null : m[1].split(',').map((g) => g.trim());
        if (changed.length === 0) die('--changed lists no paths');
        const runtime = changed.filter((p) => !exempt(p));
        if (runtime.length === 0) out('evidence: not required (opt-out: ' + reason + ')', 0);
        if (!LIMIT.test(reason)) die('Evidence: none reason names no sandbox limit; test coverage or CI alone does not qualify, so name what stops a Before/After recording (network, credentials, VM, macOS, nested namespaces)');
        if (scope && scope.some((g) => g === '' || /\s/.test(g) || g.startsWith('/') || g.split('/').includes('..') || BROAD.test(g))) die('Evidence: none scope needs comma-separated relative path globs with no spaces that do not cover every path');
        if (scope && PROBES.every((p) => scope.some((g) => globRe(g).test(p)))) die('Evidence: none scope needs comma-separated relative path globs with no spaces that do not cover every path');
        if (scope === null) out('evidence: required (opt-out names no scope; write: Evidence: none (scope: <path glob>[, ...]) - <reason>)', 0);
        const res = scope.map(globRe);
        const outside = runtime.filter((p) => !res.some((r) => r.test(p)));
        const shown = outside.slice(0, 3).join(', ') + (outside.length > 3 ? ', +' + (outside.length - 3) + ' more' : '');
        if (outside.length > 0) out('evidence: required (opt-out scope ' + scope.join(', ') + ' does not cover ' + shown + ')', 0);
        out('evidence: not required (opt-out: ' + reason + ')', 0);
    }
    if (beforeAfter) out('evidence: required', 0);
    if (changed.length === 0) die('--changed lists no paths');
    if (changed.every(exempt)) out('evidence: not required (exempt: docs/test/chore only)', 0);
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
} else {
    die('usage: required.sh decide --proof <file> --changed <file> | match --comments <json file> --head <40 hex>');
}
JS_END

exec node -e "$JS" -- "$@"
