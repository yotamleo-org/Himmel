#!/usr/bin/env node
// secret-scan.mjs - key and identity scanner for PR evidence (D4).
//
//   node secret-scan.mjs [--raw] [--driver] [--no-entropy] [--identity <file>] [--only-view <1|2|3|4a|4b>]
import { readFileSync, writeSync } from 'node:fs';

const B = '(?<![A-Za-z0-9_])';
const rx = (src, flags = '') => new RegExp(src, flags);

const rules = [
    { c: 'allow-marker', re: rx('gitleaks\\s*:\\s*allow', 'i'), r4: rx('gitleaks:allow', 'ig') },
    { c: 'allow-marker', re: rx('leak-allow\\s*:', 'i'), r4: rx('leak-allow:', 'ig') },
    { c: 'allow-marker', re: rx('secret-scan\\s*:\\s*ignore', 'i'), r4: rx('secret-scan:ignore', 'ig') },
    { c: 'allow-marker', re: rx('pragma\\s*:\\s*allowlist\\s+secret', 'i'), r4: rx('pragma:allowlistsecret', 'ig') },
    { c: 'provider-key', re: rx(B + 'sk-(?:ant-|proj-)[A-Za-z0-9_-]{20,}'), r4: rx('sk-(?:ant-|proj-)[A-Za-z0-9_-]{20,}', 'g') },
    { c: 'provider-key', re: rx(B + 'sk-(?!ant-|proj-)[A-Za-z0-9_-]{20,}'), lb: 'w', r4: rx('sk-(?!ant-|proj-)[A-Za-z0-9_-]{20,}', 'g') },
    { c: 'provider-key', re: rx(B + 'AIza[0-9A-Za-z_-]{35}'), r4: rx('AIza[0-9A-Za-z_-]{35}', 'g') },
    { c: 'provider-key', re: rx(B + 'gh[pousr]_[0-9A-Za-z]{36,}'), r4: rx('gh[pousr]_[0-9A-Za-z]{36,}', 'g') },
    { c: 'provider-key', re: rx(B + 'github_pat_[0-9A-Za-z_]{22,}'), r4: rx('github_pat_[0-9A-Za-z_]{22,}', 'g') },
    { c: 'provider-key', re: rx(B + 'ATATT[0-9A-Za-z_=-]{20,}'), r4: rx('ATATT[0-9A-Za-z_=-]{20,}', 'g') },
    { c: 'provider-key', re: rx(B + '(?:AKIA|ASIA)[0-9A-Z]{16}'), r4: rx('(?:AKIA|ASIA)[0-9A-Z]{16}', 'g') },
    { c: 'provider-key', re: rx(B + 'xox[baprs]-[0-9A-Za-z-]{10,}'), r4: rx('xox[baprs]-[0-9A-Za-z-]{10,}', 'g') },
    { c: 'provider-key', re: rx(B + 'hf_[0-9A-Za-z]{30,}'), r4: rx('hf_[0-9A-Za-z]{30,}', 'g') },
    { c: 'provider-key', re: rx(B + 'r8_[0-9A-Za-z]{30,}'), r4: rx('r8_[0-9A-Za-z]{30,}', 'g') },
    { c: 'provider-key', re: rx(B + 'gsk_[0-9A-Za-z]{30,}'), r4: rx('gsk_[0-9A-Za-z]{30,}', 'g') },
    { c: 'provider-key', re: rx(B + 'tvly-[0-9A-Za-z]{20,}'), r4: rx('tvly-[0-9A-Za-z]{20,}', 'g') },
    { c: 'provider-key', re: rx(B + 'fc-[0-9a-f]{32}'), lb: 'w', r4: rx('fc-[0-9a-f]{32}', 'g') },
    { c: 'provider-key', re: rx(B + 'BSA[0-9A-Za-z_-]{20,}'), r4: rx('BSA[0-9A-Za-z_-]{20,}', 'g') },
    { c: 'provider-key', re: rx(B + 'npm_[0-9A-Za-z]{36}'), r4: rx('npm_[0-9A-Za-z]{36}', 'g') },
    { c: 'provider-key', re: rx(B + 'pypi-[0-9A-Za-z_-]{50,}'), r4: rx('pypi-[0-9A-Za-z_-]{50,}', 'g') },
    { c: 'provider-key', re: rx(B + 'glpat-[0-9A-Za-z_-]{20}'), r4: rx('glpat-[0-9A-Za-z_-]{20}', 'g') },
    { c: 'provider-key', re: rx(B + 'ya29\\.[0-9A-Za-z_-]{20,}'), r4: rx('ya29\\.[0-9A-Za-z_-]{20,}', 'g') },
    { c: 'provider-key', re: rx(B + '(?:bot)?[0-9]{8,10}:[0-9A-Za-z_-]{35}'), lb: 'd', r4: rx('(?:bot)?[0-9]{8,10}:[0-9A-Za-z_-]{35}', 'g') },
    { c: 'private-key', re: rx('-----BEGIN\\s+(?:[A-Z]+\\s+)*PRIVATE\\s+KEY-----'), r4: rx('-----BEGIN[A-Z]*PRIVATEKEY-----', 'g') },
    { c: 'jwt', re: rx(B + 'eyJ[0-9A-Za-z_-]{10,}\\.[0-9A-Za-z_-]{10,}\\.[0-9A-Za-z_-]{10,}'), r4: rx('eyJ[0-9A-Za-z_-]{10,}\\.[0-9A-Za-z_-]{10,}\\.[0-9A-Za-z_-]{10,}', 'g') },
    { c: 'auth-header', re: rx('authorization:\\s*(?:bearer|basic|token)\\s+["\']?[^\\s"\',;}{()\\[\\]<>]+', 'i'), r4: rx('authorization:(?:bearer|basic|token)["\']?[^\\s"\',;}{()\\[\\]<>]+', 'ig') },
    { c: 'auth-header', re: rx('x-api-key:\\s*["\']?[^\\s"\',;}{()\\[\\]<>]+', 'i'), r4: rx('x-api-key:["\']?[^\\s"\',;}{()\\[\\]<>]+', 'ig') },
    { c: 'url-credential', behind: 1, re: rx('(?=:\\/\\/)(?<=[a-z][a-z0-9+.-]*):\\/\\/[^\\/\\s:@"\'()<>\\[\\]]+:[^\\/\\s@"\'()<>\\[\\]]+@', 'i'), r4: rx('(?=:\\/\\/)(?<=[a-z][a-z0-9+.-]*):\\/\\/[^\\/:@"\'()<>\\[\\]]+:[^\\/@"\'()<>\\[\\]]+@', 'ig') },
    { c: 'secret-query', re: rx('[?&](?:token|key|api_key|apikey|access_token|secret|password|sig|signature)=[^&\\s"\'()<>\\[\\]]{8,}', 'i'), r4: rx('[?&](?:token|key|api_key|apikey|access_token|secret|password|sig|signature)=[^&"\'()<>\\[\\]]{8,}', 'ig') },
    { c: 'secret-assignment', re: rx(B + '[A-Z0-9_]*(?:KEY|TOKEN|SECRET|PASSWORD|PASSWD)["\']?\\s*[=:]\\s*["\']?[^\\s"\',;}{]{8,}'), lb: 'w', r4: rx('[A-Z0-9_]*(?:KEY|TOKEN|SECRET|PASSWORD|PASSWD)["\']?[=:]["\']?[^\\s"\',;}{]{8,}', 'g') },
    { c: 'secret-assignment', re: rx(B + '[a-z0-9_]*_(?:key|token|secret|password)["\']?\\s*[=:]\\s*["\']?[^\\s"\',;}{]{8,}'), lb: 'w', r4: rx('[a-z0-9_]*_(?:key|token|secret|password)["\']?[=:]["\']?[^\\s"\',;}{]{8,}', 'g') },
];

const ENTROPY_MIN = 4.2;
const NONURL_EXEMPT = [
    /^[0-9a-f]{40}$/, /^[0-9a-f]{64}$/, /^ev-[a-z0-9]+-[0-9]+-[0-9a-f]{12}$/, /^evidence-[0-9a-f]{40}$/,
    /^[a-z_]+=[0-9a-f]{40}$/, /^(?:[a-z0-9._-]+\/)+[a-z0-9._-]+$/,
];
const URL_RE = /https?:\/\/[^\s()<>[\]"'`]+/gi;
const RUN_RE = /[A-Za-z0-9+/=_.-]{24,}/g;
const MASK_RE = /(?<![A-Za-z0-9_-])(?:[a-z_]+=[0-9a-f]{40}|evidence-[0-9a-f]{40}|ev-[a-z0-9]+-[0-9]+-[0-9a-f]{12}|[0-9a-f]{40,64})(?![A-Za-z0-9_-])/g;

const KEY_STORE_OFF = 'export HIMMEL_SECRETS_KEYRING=off';

const entropy = (s) => {
    const m = new Map();
    for (const ch of s) m.set(ch, (m.get(ch) || 0) + 1);
    let h = 0;
    for (const n of m.values()) h -= (n / s.length) * Math.log2(n / s.length);
    return h;
};
const runsHit = (s) => {
    for (const m of s.matchAll(RUN_RE)) {
        if (NONURL_EXEMPT.some((r) => r.test(m[0]))) continue;
        if (entropy(m[0]) >= ENTROPY_MIN) return m[0];
    }
    return null;
};

const die = (msg) => { writeSync(2, `secret-scan: ${msg}\n`); process.exit(2); };

const args = process.argv.slice(2);
const opt = { raw: false, driver: false, noEntropy: false, identity: null, only: null, cols: null, slug: null, host: null };
const files = [];
const SLUG = /^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/;
for (let i = 0; i < args.length; i++) {
    const a = args[i];
    const val = () => { if (i + 1 >= args.length) die(`${a} needs a value`); return args[++i]; };
    if (a === '--raw') opt.raw = true;
    else if (a === '--driver') opt.driver = true;
    else if (a === '--no-entropy') opt.noEntropy = true;
    else if (a === '--identity') opt.identity = val();
    else if (a === '--only-view') opt.only = val();
    else if (a === '--cols') opt.cols = val();
    else if (a === '--slug') opt.slug = val();
    else if (a === '--host') opt.host = val();
    else if (a === '--') { files.push(...args.slice(i + 1)); break; }
    else if (a.startsWith('--')) die(`unknown option ${a}`);
    else files.push(a);
}
if (files.length === 0) die('usage: secret-scan.mjs [options] <file>...');
if (opt.only !== null && !['1', '2', '3', '4a', '4b'].includes(opt.only)) die('--only-view must be 1, 2, 3, 4a or 4b');
if (opt.cols !== null && !/^[1-9][0-9]*$/.test(opt.cols)) die('--cols must be a positive integer');
const cols = opt.cols === null ? null : Number(opt.cols);
if (opt.only === '3' && cols === null) die('--only-view 3 needs --cols');
for (const k of ['slug', 'host']) if (opt[k] !== null && !SLUG.test(opt[k])) die(`--${k} must be owner/name`);

const escRe = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const repos = [opt.slug, opt.host].filter(Boolean).map(escRe);
const urlExempt = repos.length === 0 ? null : new RegExp(
    `^https:\\/\\/github\\.com\\/(?:(?:${repos.join('|')})\\/(?:commit\\/[0-9a-f]{40}|pull\\/[0-9]+(?:#issuecomment-[0-9]+)?|releases\\/download\\/ev-[a-z0-9]+-[0-9]+-[0-9a-f]{12}\\/(?:(?:before|after)-(?:screenshot\\.png|recording\\.mp4|transcript\\.txt)|before-after\\.mp4|driver\\.sh|manifest\\.json))|user-attachments\\/assets\\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$`);

let identFixed = [];
if (opt.identity !== null) {
    let t;
    try { t = readFileSync(opt.identity, 'utf8'); } catch { die('cannot read the identity file'); }
    identFixed = [...new Set(t.split(/\r?\n/).map((l) => l.trim().toLowerCase()).filter((l) => l.length >= 3))];
}

const PWD_PATH = /"\$(?:PWD|\{PWD\})\/((?:[a-z0-9._-]+\/)+[a-z0-9._-]+)"/g;
const noTraversal = (p) => !p.split('/').some((x) => x === '.' || x === '..');

function entropyStart(line) {
    let at = Infinity;
    const rest = line.replace(URL_RE, (m, off) => {
        const u = m.replace(/[.,;]+$/, '');
        if (!(urlExempt && urlExempt.test(u)) && runsHit(u) !== null) at = Math.min(at, off);
        return ' '.repeat(m.length);
    });
    for (const word of rest.matchAll(/\S+/g)) {
        const raw = word[0].replace(PWD_PATH, (m, p) => (noTraversal(p) ? `"${p}"` : m));
        const w = raw.replace(/^[()[\]<>"'`,;.]+|[()[\]<>"'`,;.]+$/g, '');
        if (w.length < 24 || NONURL_EXEMPT.some((r) => r.test(w))) continue;
        const run = runsHit(w);
        if (run !== null) return Math.min(at, word.index + word[0].indexOf(run));
    }
    return at === Infinity ? -1 : at;
}
function maskLine(l) {
    if (l === KEY_STORE_OFF) return '';
    let out = '', last = 0;
    for (const m of l.matchAll(URL_RE)) {
        out += l.slice(last, m.index).replace(MASK_RE, ' ');
        out += urlExempt && urlExempt.test(m[0].replace(/[.,;]+$/, '')) ? ' ' : m[0];
        last = m.index + m[0].length;
    }
    return out + l.slice(last).replace(MASK_RE, ' ');
}
function scanLine(s, out) {
    if (!opt.noEntropy && !out.has('high-entropy') && s.length >= 24 && entropyStart(s) >= 0) out.add('high-entropy');
    for (const r of rules) if (!out.has(r.c) && r.re.test(s)) out.add(r.c);
}

const STRIP = ['https://github.com/yotamleo-org/Himmel/', 'https://github.com/yotamleo-org/himmel-evidence/', 'yotamleo-org/Himmel', 'yotamleo-org/himmel-evidence']; // env-literal-ok: the repo names the identity check strips
const EMAIL = /[a-z0-9._%+-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+/;
const TSNET = /\.ts\.net(?![a-z0-9])/;
function identHit(s, fixed) {
    let t = s;
    for (const x of STRIP) t = t.split(x).join('');
    t = t.replace(/main@[0-9a-f]{40}/g, '').toLowerCase();
    for (const f of fixed) if (t.includes(f)) return true;
    return EMAIL.test(t) || TSNET.test(t) || t.includes('/handovers/');
}
function identStartsIn(s, fixed, head) {
    let t = s;
    for (const x of STRIP) t = t.split(x).join('\x01'.repeat(x.length));
    t = t.replace(/main@[0-9a-f]{40}/g, (m) => '\x01'.repeat(m.length)).toLowerCase();
    const within = (p) => p >= 0 && p < head;
    return [...fixed, '/handovers/'].some((f) => within(t.indexOf(f))) || within(t.search(EMAIL)) || within(t.search(TSNET) - 1);
}

const lineStartsOf = (text) => { const a = [0]; for (let i = text.indexOf('\n'); i >= 0; i = text.indexOf('\n', i + 1)) a.push(i + 1); return a; };
const lineAt = (starts, off) => { let lo = 0, hi = starts.length - 1; while (lo < hi) { const m = (lo + hi + 1) >> 1; if (starts[m] <= off) lo = m; else hi = m - 1; } return lo + 1; };

function stripEscapes(t) {
    let s = t.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '').replace(/\x1b[@-_]/g, '').replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    while (/[^\x08]\x08/.test(s)) s = s.replace(/[^\x08]\x08/g, '');
    return s.replace(/\x08/g, '');
}

function scanText(text, add) {
    const lines = text.split('\n').map((l) => l.replace(/\r$/, ''));
    const want = (v) => opt.only === null ? (v !== '2' && (v !== '3' || cols !== null)) : opt.only === v;
    const content = opt.identity === null;
    const test = (s, line) => {
        const o = new Set();
        if (content) scanLine(s, o);
        else if (identHit(s, identFixed)) o.add('identity');
        for (const c of o) add(c, line);
    };
    const testStart = (s, head, line) => {
        if (!content) { if (identStartsIn(s, identFixed, head)) add('identity', line); return; }
        const at = opt.noEntropy || s.length < 24 ? -1 : entropyStart(s);
        if (at >= 0 && at < head) add('high-entropy', line);
        for (const r of rules) {
            const hit = r.re.exec(s);
            if (hit !== null && hit.index - (r.behind ?? 0) < head) add(r.c, line);
        }
    };
    if (want('1') || want('2')) lines.forEach((l, i) => test(l, i + 1));
    if (want('3')) for (let i = 1; i + 1 < lines.length; i++) if ([...lines[i]].length === cols) test(lines[i] + lines[i + 1], i + 1);
    if (want('4a')) {
        const m = lines.map((l) => (content ? maskLine(l) : l));
        for (let i = 0; i < m.length; i++) {
            if (m[i].trim() === '') continue;
            let joined = m[i];
            for (let k = 0; k <= 8 && i + k < m.length; k++) {
                if (k > 0) joined += m[i + k].replace(/^[ \t]+/, '');
                testStart(joined, m[i].length, i + 1);
            }
        }
    }
    if (want('4b')) {
        const starts = lineStartsOf(text);
        const toks = [];
        const offs = [];
        const origIdx = [];
        let acc = 0;
        for (const m of text.matchAll(/\S+/g)) { toks.push(m[0]); offs.push([acc, m.index]); acc += m[0].length; for (let k = 0; k < m[0].length; k++) origIdx.push(m.index + k); }
        const coll = toks.join('');
        const lineOfColl = (p) => { let lo = 0, hi = offs.length - 1; while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (offs[mid][0] <= p) lo = mid; else hi = mid - 1; } return lineAt(starts, offs[lo][1] + (p - offs[lo][0])); };
        if (content) {
            for (const r of rules) {
                const re = new RegExp(r.r4.source, r.r4.flags);
                for (let m = re.exec(coll); m !== null; m = re.exec(coll)) {
                    if (r.lb) {
                        const o = origIdx[m.index];
                        const cls = r.lb === 'd' ? /[0-9]/ : /[A-Za-z0-9_]/;
                        const ok = o === 0 || (r.lb === 'd' && m[0].startsWith('bot')) || !cls.test(text[o - 1]);
                        if (!ok) {
                            let q = m.index + 1;
                            while (q < coll.length && origIdx[q] !== 0 && cls.test(text[origIdx[q] - 1]) && !(r.lb === 'd' && coll.startsWith('bot', q))) q++;
                            re.lastIndex = q;
                            continue;
                        }
                    }
                    add(r.c, lineOfColl(m.index));
                    if (m[0].length === 0) re.lastIndex++;
                }
            }
        } else {
            let s = coll;
            for (const x of STRIP) s = s.split(x).join('');
            s = s.replace(/main@[0-9a-f]{40}/g, '').toLowerCase();
            const hasAt = (re) => { for (const m of s.matchAll(new RegExp(re.source, 'g'))) add('identity', lineOfColl(Math.min(m.index, coll.length - 1))); };
            for (const f of identFixed) { if (f.length < 4) continue; for (let p = s.indexOf(f); p >= 0; p = s.indexOf(f, p + 1)) add('identity', lineOfColl(Math.min(p, coll.length - 1))); }
            hasAt(EMAIL); hasAt(TSNET);
            for (let p = s.indexOf('/handovers/'); p >= 0; p = s.indexOf('/handovers/', p + 1)) add('identity', lineOfColl(Math.min(p, coll.length - 1)));
        }
    }
}

const DRV = [/\.himmel/i, /\/\.env/i, /(^|[^A-Za-z0-9_])\.env([^A-Za-z0-9_]|$)/i, /secret-tool/i, /keyring/i, /credentials/i, /\/home\//i, /\/run\/user/i, /\/proc\/[^ ]*environ/i, /gitleaks:allow/i, /leak-allow:/i, /secret-scan:ignore/i, /pragma: allowlist secret/i];
const QUOTED_HEREDOC = /^cat > "\$[a-z]+\/[a-z0-9._-]+" <<'([A-Z]+)'$/;
const SCRATCH_SUB = /^([a-z_]+) = str\([^"'#]*\)\.replace\(str\([a-z_]+\), "<scratch>"\)$/;
const SCRATCH_CMP = /^(if ([a-z_]+) != "<scratch>)\/home(\/((?:[a-z0-9._-]+\/)*[a-z0-9._-]+)":)$/;
function dropScratchHome(lines) {
    let tag = null;
    let redacted = null;
    return lines.map((l, i) => {
        if (tag === null) {
            const open = QUOTED_HEREDOC.exec(l)?.[1];
            tag = open !== undefined && lines.includes(open, i + 1) ? open : null;
            redacted = null;
            return l;
        }
        if (l === tag) { tag = null; return l; }
        const m = SCRATCH_CMP.exec(l);
        if (m && m[2] === redacted && noTraversal(m[4])) return m[1] + m[3];
        if (!(redacted && l === `print(f"   {${redacted}}")`)) redacted = SCRATCH_SUB.exec(l)?.[1] ?? null;
        return l;
    });
}
const SCRATCH_NEW = /^([a-z_]+)="?\$\(mktemp -d "\$(?:TMPDIR|HOME|\{TMPDIR:\?\}|\{HOME:\?\})\/[A-Za-z0-9_-]+\.XXXXXX"\)"? \|\| (.*)$/;
const LEAVES = /^(?:exit [1-9]|\{ (?:echo "(?:[^"`\\$]|\$[1*@])*"(?: >&2)?; )?exit [1-9]; \})(?: *#.*)?$/;
const LINK_MAKER = /symlink|(?<![\w-])(?:ln|tar|rsync|cpio|unzip)(?![\w-])|(?<![\w-])cp\s+(?:\S+\s+)*?-|(?<![\w-])git(?![\w-])[^;|&]*?\s(?:checkout|checkout-index|clone|restore|reset|switch|worktree|stash|pull|merge|rebase|apply|am|cherry-pick|read-tree|submodule)(?![\w-])/;
const REDIRECTS = /(?<![\w-])(?:printf\s+-v\s*|(?:read|mapfile|readarray|unset|declare|typeset|local|export|readonly)(?:\s+[\w-]+)*\s+)["']?\$|(?<![\w-])(?:alias\s|function\s+(?:mktemp|echo|exit|cd)(?![\w-])|(?:mktemp|echo|exit|cd)\s*\(\))/;
const RUNS_UNSEEN = /(?:^|[;&|({`]|(?<![\w-])(?:then|do|else))\s*(?:(?:builtin|command)\s+)?(?:source|eval|\.)\s/;
function topLevel(before) {
    let depth = 0;
    const closed = before.every((l) => {
        if (/^\s*#/.test(l)) return true;
        const s = l.replace(/'[^']*'|"(?:[^"\\]|\\.)*"/g, '_').replace(/(^|\s)#.*$/, '');
        if (/["']|<<|[\\&|]\s*$|(?<![\w$-])case(?![\w-])/.test(s)) return false;
        for (const [t] of s.matchAll(/(?<![\w$-])(?:if|do|fi|done)(?![\w-])|[{}()]/g)) depth += /^(?:if|do|\{|\()$/.test(t) ? 1 : -1;
        return depth >= 0;
    });
    return closed && depth === 0;
}
function leaves(lines, at, handler) {
    if (LEAVES.test(handler)) return true;
    const name = /^([a-z_]+) "[^"$`]*"(?: *#.*)?$/.exec(handler)?.[1];
    if (name === undefined) return false;
    const def = new RegExp(`(?:^|[;{&|])\\s*(?:function\\s+${name}(?![\\w-])|${name}\\s*\\(\\))`);
    const defs = lines.flatMap((l, i) => (def.test(l) ? [i] : []));
    const i = defs[0];
    return defs.length === 1 && i < at && lines[i].startsWith(`${name}() `)
        && LEAVES.test(lines[i].slice(name.length + 3)) && topLevel(lines.slice(0, i));
}
function scratchLine(lines, name) {
    const resolve = new RegExp(`^${name}="\\$\\(cd "\\$${name}" && pwd -P\\)" \\|\\| (.*)$`);
    const use = new RegExp(`\\$(?:${name}(?![A-Za-z0-9_])|\\{${name}\\})`, 'g');
    const bare = new RegExp(`(?<![A-Za-z0-9_-])${name}(?![A-Za-z0-9_])`);
    const made = [];
    const only = lines.every((l, i) => {
        if (/^\s*#/.test(l)) return true;
        const m = SCRATCH_NEW.exec(l);
        const own = m !== null && m[1] === name;
        const again = own ? null : resolve.exec(l);
        if (own) made.push(i);
        const hit = own ? m : again;
        if (hit !== null && !leaves(lines, i, hit.at(-1))) return false;
        const rest = hit === null ? l : l.slice(l.length - hit.at(-1).length);
        return !bare.test(rest.replace(use, ''));
    });
    return only && made.length === 1 && topLevel(lines.slice(0, made[0])) ? made[0] : -1;
}
function dropScratchPaths(lines) {
    const unsure = (l) => LINK_MAKER.test(l.replace(/(?<=[\s=<>(])"\$[a-z_]+\/[A-Za-z0-9._\/-]+"/g, '""')) || RUNS_UNSEEN.test(l) || REDIRECTS.test(l);
    if (lines.some((l) => !/^\s*#/.test(l) && unsure(l))) return lines;
    const roots = lines.map((l) => SCRATCH_NEW.exec(l)?.[1]).filter(Boolean)
        .map((name) => ({ name, at: scratchLine(lines, name) })).filter((r) => r.at >= 0);
    return lines.map((l, i) => {
        const names = roots.filter((r) => i > r.at).map((r) => r.name).join('|');
        if (names === '') return l;
        const path = new RegExp(`(?<=^|[\\s=<>(])"\\$(?:(?:${names})|\\{(?:${names})\\})((?:/[A-Za-z0-9._-]+)+)/?"(?=$|[\\s;|&<>)])|'[^']*'|"(?:[^"\\\\]|\\\\.)*"`, 'g');
        return l.replace(path, (m, p) => (p !== undefined && noTraversal(p) ? '""' : m));
    });
}
function scanDriver(lines, add) {
    const ev = lines.filter((l) => /^# evidence:/.test(l)).length;
    const ns = lines.filter((l) => /^# not-shown:/.test(l)).length;
    let bad = ev !== 1 || ns < 1;
    let valid = !bad;
    lines.forEach((l, i) => {
        if (/EVIDENCE_SIDE/.test(l)) add('side-read', i + 1);
        if (!/^# size:/.test(l)) return;
        const m = /^# size: ([0-9]+)x([0-9]+)\s*$/.exec(l);
        if (!m || Number(m[1]) < 1 || Number(m[2]) < 1 || Number(m[1]) > 200 || Number(m[2]) > 60) { add('driver-header', i + 1); bad = false; valid = false; }
    });
    if (bad) add('driver-header', 1);
    (valid ? dropScratchPaths(dropScratchHome(lines)) : lines).forEach((l, i) => {
        if (l !== KEY_STORE_OFF && DRV.some((r) => r.test(l))) add('driver-secret-path', i + 1);
    });
}

const strict = new TextDecoder('utf-8', { fatal: true });
const lossy = new TextDecoder('utf-8');
const outLines = [];
for (const file of files) {
    let buf;
    try { buf = readFileSync(file); } catch { die('cannot read an input file'); }
    const hits = new Map();
    const add = (c, line) => hits.set(`${c}:${line}`, [c, line]);
    const nul = buf.indexOf(0);
    let text = null;
    if (nul >= 0) add('nul-byte', buf.subarray(0, nul).toString('latin1').split('\n').length);
    else {
        try { text = strict.decode(buf); } catch {
            const t = lossy.decode(buf);
            const p = t.indexOf('�');
            add('text-shape', p < 0 ? 1 : t.slice(0, p).split('\n').length);
        }
    }
    if (text !== null) {
        const variants = opt.raw ? [text, stripEscapes(text)] : [text];
        for (const v of variants) scanText(v, add);
        if (opt.driver) scanDriver(text.split('\n').map((l) => l.replace(/\r$/, '')), add);
    }
    for (const [c, line] of [...hits.values()].sort((a, b) => a[1] - b[1] || (a[0] < b[0] ? -1 : 1))) outLines.push(`${c} ${file}:${line}`);
}
if (outLines.length > 0) { process.stdout.write(`${outLines.join('\n')}\n`); process.exitCode = 1; }
