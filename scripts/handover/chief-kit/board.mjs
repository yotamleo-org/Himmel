#!/usr/bin/env node
// board.mjs — Render the chief's progress board: the board model
// (<chief doc stem>.board.json beside the chief doc, schema himmel.board/1) that
// shows the fleet, every worker's phase, what needs the chief, epic progress and
// the operator's open decisions. The AG-UI board and the Shift page serve that
// file. With --out it also writes the same state as a self-contained HTML page
// (and its archive); a chief that wants the page asks for it, the default writes none.
//
//   node board.mjs --doc <chief doc> [--workers "<worker doc> ..."] [--out <file>] [--repo <dir>] [--changed]
//
// --view user: the user shift board (board-user.mjs) instead of the operator board: running now,
// waiting on you, shipped. Same reads, written to --out (default chief-shift-board.html);
// the operator board, its archive and its json are not written.
//
// --changed (Ask 1): still renders and writes the board file, but prints
// one line -- `CHANGED <path>` or `UNCHANGED <path>` -- instead of the bare
// path, so a chief can call this after every Live-state mutation (dispatch,
// verdict, GO, MERGED, WRAPPED) and grep the answer instead of diffing the
// file itself. The path is the HTML page when --out names one, else the board
// file. "Changed" compares the freshness signatures (below) against what the
// board file on disk carried before this render; it needs no HTML page.
//
// Exit 3: tick.sh stalled past BOARD_TICK_TIMEOUT_MS (default 40 s); the line says so and no board is written.
//
// Worker set: --workers wins; else the chief's fleet manifest
// (<chief doc stem>.fleet.json, via fleet-manifest.sh list); else the Live-state scan.
//
// State comes from tick.sh (worker locks, tails, fleet, open PRs, and the board
// fingerprint via --emit-fp), the chief doc's `## Live state` block, the worker
// docs' Results bullets, `gh` (open + merged PRs), and -- for a WRAPPED worker
// only -- the SAME process census tick.sh's procs= builds from
// (claude-sessions.sh), read independently because tick.sh's own procs= counts
// only HELD workers. tick.sh's `board=` field compares the fingerprint kept in
// the board file's `freshness` object with a freshly recomputed one, so a stale
// board is structurally visible. The board is public-ish: nonces, lock tokens and token
// spans are redacted from everything before it is escaped.
//
// Optional Live-state lines the chief may keep (chief-template.md):
//   epics: KEY-1=4, KEY-2=2                 declared totals; merged is counted from gh
//   decisions: first?; second?              open operator decisions, ';'-separated
//   decisions: specs/decisions/chief-decisions-<date>.md (latest #<n>)
//                                           the `(N) ` entries of the named bucket file(s)
//   versions: v1.0.0, v1.0.1                one `Release <v>` panel per Jira fixVersion
//
// The page (written only with --out) shows live work only. WRAPPED and MERGED workers and the
// merged PRs go to <out>-archive.html beside it: local,
// never published, one item per line so a grep finds a ticket key, a PR or a last bullet.
//
//
// PLATFORM GUARD: The chief kit is Linux-only (tick.sh
// reads pgrep, atq and the konsole launch logs). Node ESM, no dependencies.
//
//
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { closeSync, existsSync, openSync, readFileSync, readSync, readdirSync, renameSync, statSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gitClean } from '../../lanes/git-clean.mjs';
import { legacyNamesOn } from '../../lib/env-alias.mjs';
import { readToolHealth } from '../../eval/worker-digest/tool-health.mjs';
import { redact } from './redact.mjs';
import { collect as collectCloud } from './cloud-liveness.mjs';
import { goalOf, renderUserBoard } from './board-user.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));

const USAGE = 'usage: board.mjs --doc <console doc> [--workers "<worker doc> ..."] [--out <file>] [--repo <dir>] [--json <file>] [--changed] [--view user]';
const rawArgs = process.argv.slice(2);
const changedFlag = rawArgs.includes('--changed');
const args = rawArgs.filter((a) => a !== '--changed');
const opt = {};
for (let i = 0; i < args.length; i += 2) {
    if (!['--doc', '--workers', '--out', '--repo', '--json', '--view'].includes(args[i]) || args[i + 1] === undefined) {
        console.error(USAGE);
        process.exit(2);
    }
    opt[args[i].slice(2)] = args[i + 1];
}
if (!opt.doc || (opt.view !== undefined && opt.view !== 'user') || (opt.view === 'user' && (changedFlag || opt.json !== undefined))) {
    console.error(USAGE);
    process.exit(2);
}
const docPath = resolve(opt.doc);
if (!existsSync(docPath)) {
    console.error(`board: no such console doc: ${docPath}`);
    process.exit(1);
}
const bucket = dirname(docPath);
const repo = resolve(opt.repo || join(HERE, '..', '..', '..'));
const writePage = opt.out !== undefined;
const outPath = resolve(opt.out || join(bucket, 'board.html'));
const jsonPath = resolve(opt.json || join(bucket, `${basename(docPath, '.md')}.board.json`));

const esc = (s) => String(s)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
const clip = (s, n) => (s.length > n ? `${s.slice(0, n - 1)}…` : s);
const safe = (s, n = Infinity) => esc(clip(redact(String(s)), n));

const docText = readFileSync(docPath, 'utf8');
const docLines = docText.split('\n');
const sectionOf = (lines, title, exact = false) => {
    const out = [];
    let on = false;
    for (const l of lines) {
        if (on && /^## /.test(l)) break;
        if (on) out.push(l);
        if (l === title || (!exact && l.startsWith(`${title} `))) on = true;
    }
    return out;
};
const section = (title, exact) => sectionOf(docLines, title, exact);
const live = section('## Live state', true);
const liveField = (key) => {
    const l = live.find((x) => x.startsWith(`${key}:`));
    return l ? l.slice(key.length + 1).trim() : '';
};
const WORKER_SESSION_LABEL_CLASS = /^[A-Za-z0-9_.-]+$/;
const liveEntries = [];
{
    const lineRe = live.some((l) => /^workers:/.test(l)) || !legacyNamesOn() ? /^workers:/ : /^legs:/;
    let inBlock = false;
    for (const l of live) {
        if (lineRe.test(l)) inBlock = true;
        else if (inBlock && (/^\s*$/.test(l) || /^[A-Za-z][A-Za-z ]*:/.test(l) || /^\s*([-*+]|\d+[.)])\s/.test(l) || /^\s*[>#]/.test(l))) inBlock = false;
        if (!inBlock) continue;
        for (const m of l.matchAll(/`([^`]*)`/g)) {
            const f = m[1].split(':');
            if (/\s/.test(m[1]) || f.length !== 4 || f.some((x) => !x) || !WORKER_SESSION_LABEL_CLASS.test(f[0])) continue;
            liveEntries.push({ stem: f[0], nonce: f[1] });
        }
    }
}
const epicsDeclared = liveField('epics').split(/[,\s]+/).filter(Boolean).map((e) => {
    const m = /^([A-Z][A-Z0-9]*-\d+)=(\d+)$/.exec(e);
    return m ? { key: m[1], total: Number(m[2]) } : null;
}).filter(Boolean);
const versionsDeclared = liveField('versions').split(/[,\s]+/).filter((v) => /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(v));
const releaseDeclared = [liveField('release')].find((v) => /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(v)) || '';
const splitTopLevel = (s) => {
    const out = [];
    let depth = 0;
    let cur = '';
    for (const ch of s) {
        if (ch === '(') depth += 1;
        else if (ch === ')') depth = Math.max(0, depth - 1);
        if (ch === ';' && depth === 0) { out.push(cur); cur = ''; } else cur += ch;
    }
    out.push(cur);
    return out;
};
const numberedEntries = (text) => text.split('\n')
    .flatMap((l) => l.split(/(?=\(\d+\) )/)).filter((e) => /^\(\d+\) /.test(e)).map((e) => e.trim());
const decisionsLine = liveField('decisions');
const decisionFiles = decisionsLine.match(/specs\/decisions\/(?:chief|console)-decisions-[0-9-]+\.md/g) || [];
const fileDecisions = [
    ...decisionFiles.flatMap((f) => (existsSync(join(bucket, f))
        ? numberedEntries(readFileSync(join(bucket, f), 'utf8')) : [`missing decisions file: ${f}`])),
    ...(decisionFiles.length ? numberedEntries(decisionsLine) : []),
];
const decisions = fileDecisions.length ? fileDecisions
    : splitTopLevel(decisionsLine).map((d) => d.trim()).filter((d) => d && d !== 'none');
const queueLine = liveField('queue');
const lastGo = liveField('last GO').replace(/`/g, '');
const consoleResults = section('## Results').filter((l) => l.startsWith('- ')).slice(-8);

const LEGID = process.env.BOARD_LEGID || join(HERE, '..', '..', 'lib', 'worker-identity.sh');
const legLabel = new Map();
let labelFailure = '';
const primeLabels = (names) => {
    const todo = [...new Set(names)].filter((n) => !legLabel.has(n));
    if (!todo.length) return;
    let out = '';
    try {
        out = execFileSync('bash', ['-c', 'source "$1" || exit 1; shift; for s in "$@"; do worker_label "$s"; printf "\\n"; done', 'bash', LEGID, ...todo],
            { encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'ignore'] });
    } catch (e) { labelFailure ||= `the lookup failed (${e.status !== null && e.status !== undefined ? `rc=${e.status}` : e.code || e.signal || 'no exit status'})`; }
    const lines = out.split('\n');
    todo.forEach((n, i) => legLabel.set(n, lines[i] || ''));
    const got = todo.filter((n, i) => lines[i]).length;
    if (!labelFailure && got < todo.length) labelFailure = `the lookup returned ${got} of ${todo.length} labels`;
};
const labelOf = (name) => legLabel.get(name) || '';
const descOf = new Map();
const primeDescriptions = (files) => {
    const todo = [...new Set(files)].filter((f) => existsSync(f));
    if (!todo.length) return;
    let out = '';
    try {
        out = execFileSync('bash', ['-c', 'source "$1" || exit 1; shift; for f in "$@"; do worker_description "$f"; printf "\\n"; done', 'bash', LEGID, ...todo],
            { encoding: 'utf8', timeout: 60000, stdio: ['ignore', 'pipe', 'ignore'] });
    } catch { return; }
    const lines = out.split('\n');
    todo.forEach((f, i) => descOf.set(f, (lines[i] || '').trim()));
};
const ticketOf = (file) => (/^([A-Z][A-Z0-9]*-\d+)/.exec(basename(file)) || [])[1] || '';
const newer = (a, b) => (statSync(a).mtimeMs >= statSync(b).mtimeMs ? a : b);
const manifestPath = join(bucket, `${basename(docPath).replace(/\.md$/, '')}.fleet.json`);
let manifestDocs = null;
if (opt.workers === undefined && existsSync(manifestPath)) {
    try {
        manifestDocs = execFileSync('bash', [join(HERE, 'fleet-manifest.sh'), 'list', manifestPath],
            { encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'ignore'] }).split('\n').filter(Boolean);
    } catch { console.error(`board: warning: fleet manifest unreadable (${manifestPath}); falling back to the Live-state worker scan`); }
}
const manifestSig = manifestDocs ? createHash('sha256').update(manifestDocs.join(',')).digest('hex').slice(0, 16) : '';
let legFiles;
if (opt.workers !== undefined || manifestDocs) {
    legFiles = (opt.workers !== undefined ? opt.workers.split(/[\s,]+/).filter(Boolean) : manifestDocs).map((f) => resolve(f));
    primeLabels([...liveEntries.map((e) => e.stem), ...legFiles.map((f) => basename(f))]);
} else {
    const docs = readdirSync(bucket).filter((f) => f.endsWith('-RESUME.md'));
    primeLabels([...liveEntries.map((e) => e.stem), ...docs]);
    const byLabel = new Map();
    for (const e of liveEntries) {
        const label = labelOf(e.stem);
        if (!label || byLabel.has(label)) continue;
        const exact = docs.find((f) => f === `${e.stem}.md` || f === `${e.stem}-RESUME.md`);
        const cands = docs.filter((f) => labelOf(f) === label).map((f) => join(bucket, f));
        const tokenRe = new RegExp(`(?<![A-Za-z0-9_.-])${e.nonce.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}(?![A-Za-z0-9_.-])`);
        const holders = cands.filter((f) => tokenRe.test(readFileSync(f, 'utf8')));
        const pool = holders.length ? holders : cands;
        const doc = exact ? join(bucket, exact) : (pool.length ? pool.reduce(newer) : null);
        if (doc) byLabel.set(label, doc);
    }
    legFiles = [...byLabel.values()];
}
if (labelFailure) console.error(`board: warning: worker labels unavailable — ${labelFailure}; the board renders the unavailable state, not an empty fleet`);
const liveLabels = [...new Set(liveEntries.map((e) => labelOf(e.stem)).filter(Boolean))];
primeDescriptions(legFiles);
const legInfo = new Map();
const markerOf = (b) => (/^- (?:\d{1,2}:\d{2}\s+)?([A-Z][A-Z-]*[A-Z])\b/.exec(b) || [])[1] || '';
for (const f of legFiles) {
    const label = labelOf(basename(f));
    if (!label || !existsSync(f)) continue;
    const bullets = sectionOf(readFileSync(f, 'utf8').split('\n'), '## Results').filter((l) => l.startsWith('- '));
    let pr = null;
    for (const b of bullets) {
        const m = /^- (?:\d{1,2}:\d{2}\s+)?(?:LIVE\s*[-–—:]?\s*PR\s*#?(\d{2,})\s+open\b|READY\s+#?(\d{2,})\s+[0-9a-f]{7,}|MERGED\s+#(\d{2,})\b)/.exec(b);
        if (m) pr = Number(m[1] || m[2] || m[3]);
    }
    const last = bullets.length ? bullets[bullets.length - 1] : '';
    legInfo.set(label, { file: f, ticket: ticketOf(f), desc: descOf.get(f) || '', last: last.slice(2), marker: markerOf(last), bullets, pr });
}

const tickBin = process.env.BOARD_TICK || join(HERE, 'tick.sh');
const tickArgs = ['--doc', docPath, '--repo', repo, '--emit-fp'];
if (opt.workers !== undefined) tickArgs.push('--workers', opt.workers);
else if (legFiles.length) tickArgs.push('--workers', legFiles.join(' '));
const tickEnv = { ...process.env };
for (const k of ['DOC', 'TOKEN', 'WORKERS']) delete tickEnv[k];
if (tickEnv.TICK_DEADLINE_SEC === undefined) tickEnv.TICK_DEADLINE_SEC = '30';
tickEnv.TICK_FAST = '1';
const tickTimeoutMs = Number(process.env.BOARD_TICK_TIMEOUT_MS) > 0 ? Number(process.env.BOARD_TICK_TIMEOUT_MS) : 40000;
let tickLine = '';
let fp = '';
try {
    const cmd = tickBin.endsWith('.sh') ? ['bash', [tickBin, ...tickArgs]] : [tickBin, tickArgs];
    const out = execFileSync(cmd[0], cmd[1], { encoding: 'utf8', env: tickEnv, timeout: tickTimeoutMs, killSignal: 'SIGKILL', stdio: ['ignore', 'pipe', 'ignore'] });
    for (const l of out.split('\n')) {
        if (l.startsWith('TICK ') && !tickLine) tickLine = l;
        const m = /^board-fp=([0-9a-f]{16})$/.exec(l);
        if (m) fp = m[1];
    }
} catch (e) {
    if (e && e.code === 'ETIMEDOUT') {
        console.error(`board: tick.sh did not finish within ${Math.round(tickTimeoutMs / 1000)}s (stalled); the board was not refreshed`);
        process.exit(3);
    }
}
if (!tickLine) fp = '';
const field = {};
for (const m of tickLine.matchAll(/(?:^|\s)([a-z]+)=(\S*)/g)) field[m[1]] = m[2];
const pairs = (v) => new Map((v || '').split(',').map((p) => p.split(':')).filter((p) => /^N\d+[a-z]*$/.test(p[0] || '')).map((p) => [p[0], p.slice(1).join(':')]));
const locks = pairs(field.workers ?? field.legs);
const usage = field.usage ?? field.bank;
const tails = pairs(field.tails);
const [fleetLive, fleetCap] = (field.fleet || '').split('/').map(Number);
const fleetOk = Number.isFinite(fleetLive) && Number.isFinite(fleetCap) && fleetCap > 0;
const idle = fleetOk ? Math.max(0, fleetCap - fleetLive) : 0;
const poolValues = /^(\d+)\/(\d+)\/(\d+)\/(\d+)$/.exec(field.pool || '');
const pool = poolValues ? Object.fromEntries(['open', 'in_flight', 'dispositioned', 'undispositioned'].map((k, i) => [k, Number(poolValues[i + 1])])) : null;
const poolSig = pool ? field.pool : '?';

const projectLine = /The project this console is FOR is \*\*`([^`]*)`\*\*/.exec(docText);
const prRepo = projectLine && projectLine[1].startsWith('/') ? projectLine[1] : repo;
const readHelper = fileURLToPath(new URL('../../lib/gh-read.sh', import.meta.url));
const GH = process.env.BOARD_GH || (existsSync(readHelper) ? readHelper : 'gh');
const ghJson = (ghArgs) => {
    try {
        return JSON.parse(execFileSync(GH, ghArgs, { cwd: prRepo, encoding: 'utf8', timeout: 45000, stdio: ['ignore', 'pipe', 'ignore'], env: { ...process.env, GH_READ_QUIET: '1' } }));
    } catch { return null; }
};
const gh = (ghArgs) => {
    const v = ghJson(ghArgs);
    return Array.isArray(v) ? v : null;
};
const openPrs = gh(['pr', 'list', '--state', 'open', '--limit', '100', '--json', 'number,title,headRefName,isDraft,statusCheckRollup']);
const since = new Date(Date.now() - 86400e3).toISOString().slice(0, 19) + 'Z';
const mergedPrs = gh(['pr', 'list', '--state', 'merged', '--limit', '1000', '--search', `merged:>=${since}`, '--json', 'number,title,mergedAt,headRefName']);
const epics = epicsDeclared.map((e) => {
    const found = gh(['pr', 'list', '--state', 'merged', '--limit', '200', '--search', `${e.key} in:title`, '--json', 'number,title']);
    const merged = found ? new Set(found.filter((p) => String(p.title).includes(`[${e.key}]`)).map((p) => p.number)).size : '?';
    return { ...e, merged };
});

const primaryRoot = () => {
    try {
        const common = gitClean(['-C', HERE, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
            { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
        if (common) return dirname(common);
    } catch { }
    return resolve(HERE, '..', '..', '..');
};
const JIRA_CLI = process.env.BOARD_JIRA || (versionsDeclared.length || releaseDeclared ?join(primaryRoot(), 'scripts', 'jira', 'dist', 'index.js') : '');
const WORKER_SESSION_STATUSES = ['To Do', 'In Progress', 'In Review', 'IN CI', 'Done'];
const DONE_STATUS = /^(done|resolved|in public)$/i;
const OUT_STATUS = /^(closed|won['’]?t do|won['’]?t fix)$/i;
const RESIDUAL_LABEL = /(^|-)residual(-|$)/;
const RELEASE_LIMIT = 5000;
const releaseOf = (version) => {
    const a = ['list', '--jql', `project = HIMMEL AND fixVersion = "${version}"`, '--labels', '--limit', String(RELEASE_LIMIT)]; // env-literal-ok: the board's own project key
    let out;
    try {
        out = execFileSync(...(JIRA_CLI.endsWith('.js') ? ['node', [JIRA_CLI, ...a]] : [JIRA_CLI, a]),
            { encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'ignore'] });
    } catch { return { version, unavailable: true }; }
    const lines = out.split('\n').filter((l) => l.trim()).map((l) => l.split('\t'));
    const rows = lines.filter((f) => f.length >= 5 && /^[A-Z][A-Z0-9]*-\d+$/.test(f[0]))
        .map((f) => ({ key: f[0], status: f[2].trim(), title: f[3], labels: (f[4] || '').split(',').map((x) => x.trim()) }));
    if (rows.length !== lines.length || rows.length >= RELEASE_LIMIT) return { version, unavailable: true };
    const counted = rows.filter((r) => !OUT_STATUS.test(r.status));
    const open = counted.filter((r) => !DONE_STATUS.test(r.status));
    const byStatus = Object.fromEntries(WORKER_SESSION_STATUSES.map((st) => [st, rows.filter((r) => r.status === st).length]));
    const residual = open.filter((r) => r.labels.some((l) => RESIDUAL_LABEL.test(l)));
    return { version, done: counted.length - open.length, total: counted.length, open: open.length, residual: residual.length, byStatus, blockers: open.filter((r) => r.labels.includes('v1-blocker')) };
};
const releases = versionsDeclared.map(releaseOf);
const rmState = (() => {
    if (!releaseDeclared) return null;
    const a = ['release', 'state', releaseDeclared, '--json'];
    let out;
    try {
        out = execFileSync(...(JIRA_CLI.endsWith('.js') ? ['node', [JIRA_CLI, ...a]] : [JIRA_CLI, a]),
            { encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'ignore'] });
    } catch (e) {
        if (e.status !== 3) return { release: releaseDeclared, unavailable: true };
        out = e.stdout;
    }
    try {
        const s = JSON.parse(out);
        return s && s.burndown && s.trend && s.leaks ? s : { release: releaseDeclared, unavailable: true };
    } catch { return { release: releaseDeclared, unavailable: true }; }
})();
const releaseSig = releases.map((r) => (r.unavailable ? `${r.version}=unavailable`
    : `${r.version}=${r.done}/${r.total}/${r.open}/${r.residual}:${WORKER_SESSION_STATUSES.map((st) => r.byStatus[st]).join('/')}:${r.blockers.map((b) => `${b.key}@${b.status}@${redact(b.title)}`).join('+')}`))
    .concat(rmState ? [`rm:${rmState.unavailable ? 'unavailable' : JSON.stringify([rmState.status, rmState.burndown, rmState.leaks, rmState.trend])}`] : []).join(',');
const ciOf = (pr) => {
    const rollup = (pr && pr.statusCheckRollup) || [];
    if (!rollup.length) return 'pending';
    const verdict = (c) => c.conclusion || c.state || '';
    if (rollup.some((c) => ['FAILURE', 'ERROR', 'TIMED_OUT', 'CANCELLED', 'STARTUP_FAILURE'].includes(verdict(c)))) return 'failing';
    if (rollup.some((c) => (c.status ? c.status !== 'COMPLETED' : false) || ['', 'PENDING', 'EXPECTED'].includes(verdict(c)))) return 'pending';
    return 'green';
};
const openByNum = new Map((openPrs || []).map((p) => [p.number, p]));
const mergedNums = new Set((mergedPrs || []).map((p) => p.number));
const mergedAtByNum = new Map((mergedPrs || []).map((p) => [p.number, Date.parse(p.mergedAt)]).filter(([, t]) => Number.isFinite(t)));
for (const n of new Set([...legInfo.values()].map((i) => i.pr).filter(Boolean))) {
    if (openByNum.has(n) || mergedNums.has(n)) continue;
    const v = ghJson(['pr', 'view', String(n), '--json', 'state']);
    if (v && v.state === 'MERGED') mergedNums.add(n);
}

const LADDER = ['LIVE', 'PARKED-USAGE', 'READY-TO-OPEN', 'PR open', 'READY', 'BLOCKED','MERGED', 'WRAPPED', 'WRAPPED, window still open'];
const labels = [...new Set([...liveLabels, ...locks.keys(), ...tails.keys(), ...legInfo.keys()])]
    .sort((a, b) => parseInt(a.slice(1), 10) - parseInt(b.slice(1), 10) || a.localeCompare(b));
const workers = labels.map((label) => {
    const info = legInfo.get(label) || { ticket: '', last: '', pr: null };
    const tail = (tails.get(label) || '').replace(/!stale$/, '');
    const lock = locks.get(label) || '';
    const docDone = !tails.has(label) && (info.marker === 'WRAPPED' || info.marker === 'VERDICT');
    let phase;
    if (tail === 'WRAPPED' || lock === 'WRAPPED' || docDone) phase = 'WRAPPED';
    else if (info.pr && mergedNums.has(info.pr)) phase = 'MERGED';
    else if (tail === 'BLOCKED' || tail === 'HALTED') phase = 'BLOCKED';
    else if (tail === 'PARKED-USAGE' || tail === 'PARKED-BANK') phase = 'PARKED-USAGE';
    else if (tail === 'READY') phase = info.pr ? 'READY' : 'READY-TO-OPEN';
    else if (info.pr && openByNum.has(info.pr)) phase = 'PR open';
    else phase = 'LIVE';
    const pr = info.pr ? openByNum.get(info.pr) : null;
    const lostLock = ['STALE', 'FREE', 'MISSING', 'CORRUPT'].includes(lock) && phase !== 'WRAPPED' && phase !== 'MERGED';
    const needs = phase === 'READY' || phase === 'READY-TO-OPEN' || phase === 'BLOCKED' || tail === 'FINDING' || lostLock;
    return { label, ticket: info.ticket, desc: info.desc || '', phase, tail, lock, prNum: info.pr, ci: pr ? ciOf(pr) : '', last: info.last, needs, lostLock };
});

const SESSIONS_BIN = process.env.BOARD_SESSIONS || join(HERE, '..', '..', 'lanes', 'lib', 'claude-sessions.sh');
let censusNames = null;
try {
    const out = execFileSync('bash', ['-c', 'source "$1" || exit 1; claude_sessions', 'bash', SESSIONS_BIN],
        { encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'ignore'] });
    censusNames = new Set(out.split('\n').filter((l) => l && !l.startsWith('#')).map((l) => l.split('\t')[1]).filter(Boolean));
} catch { censusNames = null; }
const CLOSE_CHECK = process.env.BOARD_CLOSE_CHECK || join(HERE, 'close-wrapped-worker.sh');
const CLOSE_BUDGET_MS = 60000;
let closeBudgetLeft = CLOSE_BUDGET_MS;
const closeNote = (doc) => {
    if (closeBudgetLeft <= 0) return 'close check skipped (time budget spent)';
    const t0 = Date.now();
    const r = spawnSync('bash', [CLOSE_CHECK, '--check', doc], { encoding: 'utf8', timeout: closeBudgetLeft, killSignal: 'SIGKILL' });
    closeBudgetLeft -= Date.now() - t0;
    if (r.error || r.status === null) return 'close check did not run';
    if (r.status === 0) return 'safe to close';
    if (r.status < 3 || r.status > 7) return 'close check failed (rc ' + r.status + ')';
    const lines = (r.stdout + '\n' + r.stderr).split('\n').map((x) => x.trim()).filter(Boolean);
    const what = lines.find((x) => x.startsWith('WITHHELD')) || lines[lines.length - 1] || 'close check refused (rc ' + r.status + ')';
    return 'still running: ' + what.replace(/^close-wrapped-worker: /, '');
};
const wrappedLegs = workers.filter((l) => l.phase === 'WRAPPED' && legInfo.get(l.label)?.file);
if (censusNames && wrappedLegs.length) {
    let out = '';
    try {
        out = execFileSync('bash', ['-c', 'source "$1" || exit 1; shift; for s in "$@"; do worker_identity "$s"; done', 'bash', LEGID,
            ...wrappedLegs.map((l) => basename(legInfo.get(l.label).file))],
            { encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'ignore'] });
    } catch { out = ''; }
    const lines = out.split('\n').filter(Boolean);
    wrappedLegs.forEach((l, i) => {
        const names = (lines[i] || '').split('\t')[1] || '';
        const stillOpen = names.split(',').filter(Boolean).some((n) => censusNames.has(n));
        if (stillOpen) {
            l.phase = 'WRAPPED, window still open';
            l.needs = true;
            l.closeNote = closeNote(legInfo.get(l.label).file);
        }
    });
}
const censusSig = workers.filter((l) => l.phase === 'WRAPPED, window still open').map((l) => l.label).sort().join(',');
const ciFleetSig = [fleetOk ? `${fleetLive}/${fleetCap}` : '', ...(openPrs || []).map((p) => `#${p.number}=${ciOf(p)}`), ...workers.filter((l) => l.ci).map((l) => `${l.label}=${l.ci}`)].join(',');

const now = new Date();
const stamp = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')} ${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`;
const consoleName = basename(docPath, '.md');

if (opt.view === 'user') {
    const owedRun = spawnSync(process.env.BOARD_BUN || 'bun', ['-e', `const { readOwed } = await import(${JSON.stringify(join(HERE, '..', '..', 'config-ui', 'board.ts'))}); console.log(JSON.stringify(readOwed(process.env)));`],
        { encoding: 'utf8', timeout: 30000, env: { ...process.env, HIMMEL_BUCKET_DIR: bucket, HIMMEL_CHIEF_DOC: docPath } });
    let owed;
    try {
        const o = JSON.parse(owedRun.stdout);
        owed = o.state === 'ok' ? { items: o.items.filter((i) => i.actor === 'operator'), unread: (o.unread || []).join(', ') } : { items: [], unread: o.reason };
    } catch {
        owed = { items: [], unread: 'the owed reader did not run' };
    }
    const prTitle = (n) => ((openByNum.get(n) || {}).title || '');
    const waitingLegs = workers.filter((l) => l.phase !== 'WRAPPED' && l.phase !== 'MERGED'
        && (l.phase === 'READY' || l.phase === 'BLOCKED' || l.tail === 'FINDING'));
    const waitingSet = new Set(waitingLegs.map((l) => l.label));
    const running = workers.filter((l) => (l.phase === 'LIVE' || l.phase === 'PR open') && !waitingSet.has(l.label))
        .map((l) => ({ ticket: l.ticket || 'worker session', goal: goalOf(prTitle(l.prNum)) || l.desc, tag: l.phase === 'PR open' ? 'in review' : 'building' }));
    const waiting = [
        ...waitingLegs.map((l) => (l.phase === 'READY'
            ? { ticket: l.ticket, goal: goalOf(prTitle(l.prNum)) || l.desc, tag: `GO · PR #${l.prNum}` }
            : { ticket: l.ticket, goal: goalOf(prTitle(l.prNum)) || l.desc, tag: 'question', text: l.last.replace(/^(?:\d{1,2}:\d{2}\s+)?[A-Z][A-Z-]*[A-Z]\s*[—–:-]*\s*/, '') })),
        ...decisions.map((d) => ({ tag: 'decision', text: d })),
        ...owed.items.map((i) => ({ ticket: i.key || '', goal: i.title, tag: i.source, text: `${i.ctx}; action: ${i.act}` })),
    ];
    const shipped = (mergedPrs || []).map((p) => ({ ticket: (/\[([A-Z][A-Z0-9]*-\d+)\]/.exec(p.title) || [])[1] || '', goal: goalOf(p.title), tag: `PR #${p.number}` }));
    const userOut = resolve(opt.out || join(bucket, 'chief-shift-board.html'));
    const userTmp = `${userOut}.tmp${process.pid}`;
    writeFileSync(userTmp, renderUserBoard({ stamp, running, waiting, shipped, shippedNote: mergedPrs ? '' : 'merged PRs unavailable', owedUnread: owed.unread }));
    renameSync(userTmp, userOut);
    console.log(userOut);
    process.exit(0);
}

const legCard = (l) => `<li data-label="${esc(l.label)}" data-phase="${esc(l.phase)}"${l.ci ? ` data-ci="${l.ci}"` : ''}><b>${esc(l.label)}</b> <span class="tk">${esc(l.ticket)}</span> <span class="ph">${esc(l.phase)}</span>${l.prNum ? ` <span class="pr">PR #${l.prNum}${l.ci ? ` · ${l.ci}` : ''}</span>` : ''}<p>${l.last ? safe(l.last, l.desc ? Math.max(40, 108 - Math.min(l.desc.length, 60)) : 130) : '<i>no handover bullet yet</i>'}</p>${l.desc ? `<p class="ds">${safe(l.desc, 60)}</p>` : ''}</li>`;
const ladder = LADDER.map((p) => `<li data-ladder="${esc(p)}" data-count="${workers.filter((l) => l.phase === p).length}"><span>${esc(p)}</span><b>${workers.filter((l) => l.phase === p).length}</b></li>`).join('\n');
const needRows = workers.filter((l) => l.needs).map((l) => {
    const tailWhy = l.phase === 'READY' ? `READY${l.prNum ? ` · PR #${l.prNum}` : ''} — awaiting GO`
        : l.phase === 'READY-TO-OPEN' ? 'READY-TO-OPEN — awaiting PR open'
            : l.phase === 'BLOCKED' ? 'BLOCKED — needs a ruling'
                : l.phase === 'WRAPPED, window still open' ? 'WRAPPED, window still open — ' + (l.closeNote || 'close the worker window')
                    : l.tail === 'FINDING' ? 'FINDING — needs a ruling'
                        : '';
    const lockWhy = l.lostLock ? `lock ${l.lock} — lost or stale` : '';
    const why = [tailWhy, lockWhy].filter(Boolean).join(' · ');
    return `<li data-need="${esc(l.label)}"><b>${esc(l.label)}</b> ${esc(why)}</li>`;
}).join('\n');
const orphanField = /(?:^|\s)orphans-wip=(\S*)/.exec(tickLine);
const orphanMatch = orphanField && /^([1-9]\d*)(?::(\S+))?$/.exec(orphanField[1]);
const orphanRows = !orphanMatch ? ''
    : orphanMatch[2]
        ? orphanMatch[2].split(',').filter((k) => /^[A-Z][A-Z0-9]*-\d+$/.test(k)).map((k) => `<li data-orphan="${esc(k)}"><b>${esc(k)}</b> in work, no worker, no open PR — dispatch as RESUME</li>`).join('\n')
        : `<li data-orphans="${esc(orphanMatch[1])}"><b>${esc(orphanMatch[1])} tickets</b> in work, no worker, no open PR — run next-dispatchable.sh</li>`;
const epicRows = epics.map((e) => {
    const pct = e.merged === '?' ? 0 : Math.min(100, Math.round((e.merged / Math.max(1, e.total)) * 100));
    return `<li data-epic="${esc(e.key)}" data-merged="${e.merged}" data-total="${e.total}"><b>${esc(e.key)}</b> ${e.merged}/${e.total}<div class="bar"><i style="width:${pct}%"></i></div></li>`;
}).join('\n');
const releasePanel = (r) => {
    if (r.unavailable) return `<section data-release="${esc(r.version)}" data-unavailable="1"><h2>Release ${safe(r.version)}</h2><p class="none">unavailable</p></section>`;
    const breakdown = WORKER_SESSION_STATUSES.map((st) => `<span data-status="${esc(st)}" data-count="${r.byStatus[st]}">${esc(st)} ${r.byStatus[st]}</span>`).join(' · ');
    const blockers = r.blockers.map((b) => `<li data-blocker="${esc(b.key)}"><b>${esc(b.key)}</b> ${safe(b.title, 90)} <span class="pr">${safe(b.status)}</span></li>`).join('\n');
    return `<section data-release="${esc(r.version)}" data-open="${r.open}" data-residual="${r.residual}"><h2>Release ${safe(r.version)}</h2><b>open ${r.open}</b> · <span class="residual">residual ${r.residual}</span><p class="status">${breakdown}</p>${blockers ? `<ul>${blockers}</ul>` : '<p class="none">no open v1-blocker tickets</p>'}</section>`;
};
const rmPanel = (s) => {
    if (s.unavailable) return `<section data-rm-release="${esc(s.release)}" data-unavailable="1"><h2>Release manager ${safe(s.release)}</h2><p class="none">unavailable</p></section>`;
    const n = Number;
    const bd = Object.entries(s.burndown).map(([v, b]) => `<li data-burndown="${esc(v)}" data-baseline-open="${n(b.baseline_open)}" data-baseline="${n(b.baseline)}"><b>${safe(v)}</b> baseline open ${n(b.baseline_open)}/${n(b.baseline)} · admitted open ${n(b.admitted_open)} · emergency open ${n(b.emergency_open)} · deferred out ${n(b.deferred_out)}</li>`);
    const leaks = [...(s.leaks.unauthorized || []), ...(s.leaks.ruled_in_non_member || [])].map((k) => `<li data-leak="${esc(k)}"><b>${safe(k)}</b> leak</li>`);
    const trend = Object.keys(s.trend).sort().slice(-7).map((day) => `<li data-trend="${esc(day)}">${safe(day)}: ${Object.keys(s.trend[day]).sort().map((k) => `${safe(k)} ${n(s.trend[day][k])}`).join(' · ')}</li>`);
    return `<section data-rm-release="${esc(s.release)}" data-status="${esc(s.status)}"><h2>Release manager ${safe(s.release)} · ${safe(s.status)}</h2><ul>${[...bd, ...leaks, ...trend].join('\n')}</ul></section>`;
};
const repairPanel = (() => {
    if (!releaseDeclared) return '';
    try {
        const f = join(process.env.HIMMEL_RELEASE_STATE_DIR || join(bucket, 'release'), releaseDeclared, 'repair-held.json');
        const classes = (JSON.parse(readFileSync(f, 'utf8')).classes || []).filter((c) => c && typeof c.class === 'string' && Array.isArray(c.keys)).slice(0, 10);
        if (!classes.length) return '';
        const rows = classes.map((c) => `<li data-repair-class="${esc(c.class)}" data-keys="${c.keys.length}"><b>${safe(c.class)}</b> ${c.keys.length} ${c.keys.length === 1 ? 'key' : 'keys'}: ${c.keys.slice(0, 5).map((k) => safe(k)).join(', ')}${c.keys.length > 5 ? ` +${c.keys.length - 5}` : ''}${typeof c.question === 'string' ? ` — ${safe(c.question, 160)}` : ''}</li>`).join('\n');
        return `<section data-repair-release="${esc(releaseDeclared)}"><h2>Version repair — held</h2><ul>${rows}</ul></section>`;
    } catch { return ''; }
})();
const prRows = (openPrs || []).map((p) => `<li data-ci="${ciOf(p)}"><b>#${p.number}</b> ${safe(p.title, 90)} <span class="pr">${ciOf(p)}${p.isDraft ? ' · draft' : ''}</span></li>`).join('\n');
const doneLegs = workers.filter((l) => l.phase === 'WRAPPED' || l.phase === 'MERGED');
const liveLegs = workers.filter((l) => l.phase !== 'WRAPPED' && l.phase !== 'MERGED');
const archivePath = `${outPath.replace(/\.html$/, '')}-archive.html`;
const logRows = consoleResults.map((l) => `<li>${safe(l.slice(2), 200)}</li>`).join('\n');
const panel = (title, body, empty) => `<section><h2>${title}</h2>${body ? `<ul>${body}</ul>` : `<p class="none">${empty}</p>`}</section>`;

const cloudPanel = (() => {
    if (!existsSync(join(bucket, 'cloud-sessions.tsv'))) return '';
    let r = { skip: true };
    try { r = collectCloud({ bucket, repo: prRepo, ...(process.env.CLOUD_LIVENESS_NOW ? { now: Date.parse(process.env.CLOUD_LIVENESS_NOW) } : {}) }); } catch { }
    if (r.skip) return `<section data-cloud-panel="unavailable"><h2>Cloud sessions</h2><p class="none">unavailable — gh or the sessions file could not be read</p></section>`;
    const rows = r.states.map((s) => `<li data-cloud-ticket="${esc(s.ticket)}" data-state="${esc(s.state)}" data-stall="${s.stall ? 'yes' : 'no'}"><b>${esc(s.ticket)}</b> ${esc(s.state)}${s.pr ? ` · PR #${esc(s.pr)}` : ''}${s.detail ? ` — ${safe(s.detail, 140)}` : ''}</li>`).join('\n');
    return panel('Cloud sessions', rows, 'no cloud session launched in the last 48 hours');
})();

const USAGE_LIFT_BIN = process.env.BOARD_USAGE_LIFT || join(HERE, '..', '..', 'lib', 'usage-lift.sh');
const bankLiftLine = (() => {
    const row = (kind, text) => `<p class="sub" data-bank-lift="${kind}">weekly budget override: ${text}</p>`;
    try {
        let out = '';
        try {
            out = execFileSync('bash', [USAGE_LIFT_BIN, 'show'], { encoding: 'utf8', timeout: 15000, stdio: ['ignore', 'pipe', 'ignore'] });
        } catch (e) {
            out = e && e.stdout ? String(e.stdout) : '';
        }
        const lines = out.split('\n').map((l) => l.replace(/\r$/, ''));
        let status = null;
        for (const l of lines) { const m = /^usage-lift: (VALID|INVALID: (.+))$/.exec(l); if (m) status = m; }
        if (!status) return row('?', 'unavailable');
        if (lines.some((l) => /^usage-lift: none$/.test(l)) || status[2] === 'missing') return row('none', 'no lift set');
        if (status[1] !== 'VALID') return row('invalid', `lift set but INVALID: ${safe(status[2], 40)}`);
        let tail = '';
        try {
            const blocks = [[]];
            for (const l of lines) {
                if (/^usage-lift:/.test(l)) blocks.push([]);
                else blocks[blocks.length - 1].push(l);
            }
            const js = blocks.filter((b) => b.join('').trim()).map((b) => JSON.parse(b.join('\n')));
            const windows = js.filter((j) => j.standing !== true);
            const untils = (windows.length ? windows : js).map((j) => j.until).filter((u) => typeof u === 'number' && Number.isFinite(u));
            if (untils.length) {
                const u = new Date(Math.min(...untils) * 1000);
                const p2 = (n) => String(n).padStart(2, '0');
                tail = ` until ${u.getFullYear()}-${p2(u.getMonth() + 1)}-${p2(u.getDate())} ${p2(u.getHours())}:${p2(u.getMinutes())}`;
            }
            tail += js.length && js.every((j) => j.standing === true) ? ' · standing' : ' · window';
        } catch { tail = tail || ' · window'; }
        return row('valid', `VALID${tail}`);
    } catch { return row('?', 'unavailable'); }
})();

const trend = { cost: null, exploration: null, failures: null };
const archiveTables = [];

const costSection = (() => {
    try {
        const ledger = process.env.WORKER_SESSION_COST_LEDGER
            || (process.env.HANDOVER_DIR ? join(process.env.HANDOVER_DIR, '.ledger', 'leg-cost.jsonl') : '');
        if (!ledger) return '';
        const d = new Date();
        const today = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
        const byClass = Object.create(null);
        let n = 0;
        let total = 0;
        for (const line of readFileSync(ledger, 'utf8').split('\n')) {
            let r;
            try { r = JSON.parse(line); } catch { continue; }
            if (!r || r.date !== today || typeof r.cost_eq !== 'number') continue;
            (byClass[r.class || 'unknown'] ||= []).push(r.cost_eq);
            n += 1;
            total += r.cost_eq;
        }
        if (!n) return '';
        const fmt = (v) => (v >= 1e6 ? `${(v / 1e6).toFixed(1)}M` : v >= 1e3 ? `${Math.round(v / 1e3)}k` : String(Math.round(v)));
        const median = (a) => { const s = [...a].sort((x, y) => x - y); const m = s.length >> 1; return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2; };
        trend.cost = { unit: 'cost-eq', sessions: n, total, median_by_class: Object.fromEntries(Object.keys(byClass).sort().map((c) => [redact(c), median(byClass[c])])) };
        const per = Object.keys(byClass).sort().map((c) => `${safe(c, 20)} ${fmt(median(byClass[c]))}`).join(', ');
        return `<section data-cost-workers="${n}"><h2>Cost today</h2><p class="sub">${n} worker session${n === 1 ? '' : 's'} · ${fmt(total)} cost-eq · median ${per}</p></section>`;
    } catch { return ''; }
})();

const explorationSection = (() => {
    try {
        const dir = process.env.WORKER_SESSION_DIGEST_STATE_DIR || join(process.env.HOME || '', '.himmel', 'state', 'leg-digest');
        const hours = Number.parseInt(process.env.BOARD_EXPLORATION_HOURS || '', 10);
        const since = Date.now() - (hours > 0 ? hours : 24) * 3600 * 1000;
        const limit = Number.parseInt(process.env.WORKER_SESSION_EXPLORATION_FLAG_TOKENS || '', 10);
        const flagAt = limit > 0 ? limit : 100000;
        const rows = [];
        for (const name of readdirSync(dir)) {
            if (!name.endsWith('.json')) continue;
            let r;
            try {
                if (statSync(join(dir, name)).mtimeMs < since) continue;
                r = JSON.parse(readFileSync(join(dir, name), 'utf8'));
            } catch { continue; }
            const x = r && r.exploration;
            if (!x || (x.cut !== 'edit' && x.cut !== 'commit') || !Number.isFinite(x.tokens) || x.tokens < 0) continue;
            if (!(r.started_ts >= since)) continue;
            rows.push({ id: name.slice(0, 8), model: typeof r.model === 'string' ? r.model : '?', tokens: x.tokens, reads: x.reads, searches: x.searches });
        }
        if (!rows.length) return '';
        rows.sort((a, b) => b.tokens - a.tokens);
        const asc = rows.map((r) => r.tokens).reverse(), m = asc.length >> 1;
        const median = asc.length % 2 ? asc[m] : (asc[m - 1] + asc[m]) / 2;
        const fmt = (v) => (v >= 1e6 ? `${(v / 1e6).toFixed(1)}M` : v >= 1e3 ? `${Math.round(v / 1e3)}k` : String(Math.round(v)));
        const over = rows.filter((r) => r.tokens > flagAt).length;
        trend.exploration = { window_h: hours > 0 ? hours : 24, flag_tokens: flagAt, sessions: rows.length, median_tokens: median, over_flag: over,
            worst: rows.slice(0, 10).map((r) => ({ session: redact(r.id), model: redact(r.model), tokens: r.tokens })) };
        const trOf = (r) => `<tr data-session="${safe(r.id, 8)}"><td>${safe(r.id, 8)}</td><td>${safe(r.model, 40)}</td><td>${fmt(r.tokens)}</td><td>${Number.isFinite(r.reads) ? r.reads : '-'}r ${Number.isFinite(r.searches) ? r.searches : '-'}s</td><td>${r.tokens > flagAt ? 'OVER' : ''}</td></tr>`;
        const head = '<tr><th>session</th><th>model</th><th>tokens</th><th>reads/searches</th><th>flag</th></tr>';
        archiveTables.push(`<h2>Exploration cost — every session</h2>\n<table>${head}\n${rows.map(trOf).join('\n')}\n</table>`);
        return `<section data-exploration="${rows.length}" data-exploration-over="${over}"><h2>Exploration cost</h2><p class="sub">${rows.length} session${rows.length === 1 ? '' : 's'} · median ${fmt(median)} tokens before first edit · ${over} over ${fmt(flagAt)}${rows.length > 5 ? ' · top 5, the rest in the archive' : ''}</p><div class="tscroll"><table>${head}\n${rows.slice(0, 5).map(trOf).join('\n')}</table></div></section>`;
    } catch { return ''; }
})();

const failuresSection = (() => {
    const title = '<h2>Failure classes — this shift</h2>';
    const unavailable = `<section data-failures="?">${title}<p class="none">worker failures unavailable</p></section>`;
    const jsonRows = (path, start) => {
        if (!existsSync(path)) return [];
        const rows = [];
        for (const line of readFileSync(path, 'utf8').split('\n')) {
            let r;
            try { r = JSON.parse(line); } catch { continue; }
            if (r && typeof r === 'object' && typeof r.ts === 'string' && r.ts >= start && typeof r.class === 'string') rows.push(r);
        }
        return rows;
    };
    try {
        let lock = '';
        try {
            lock = execFileSync('bash', [join(repo, 'scripts', 'handover', 'queue-lock.sh'), 'status', docPath],
                { encoding: 'utf8', timeout: 15000, stdio: ['ignore', 'pipe', 'ignore'] });
        } catch (e) { lock = String(e.stdout || ''); }
        const start = (/"started":"([0-9TZ:-]+)"/.exec(lock) || [])[1];
        if (!start) return unavailable;
        const home = process.env.HOME || '';
        const rows = jsonRows(process.env.HIMMEL_WORKER_SESSION_FAILURES_LEDGER || join(home, '.himmel', 'leg-failures.jsonl'), start);
        const routes = jsonRows(process.env.HIMMEL_FAILURE_ROUTES_LOG || join(home, '.himmel', 'state', 'failure-routes.log.jsonl'), start);
        const byClass = new Map();
        for (const r of rows) {
            const c = byClass.get(r.class) || { workers: new Set(), events: 0, rec: 0, known: 0 };
            c.workers.add(r.leg);
            c.events += typeof r.count === 'number' ? r.count : 1;
            if (typeof r.recovered === 'boolean') { c.known += 1; if (r.recovered) c.rec += 1; }
            byClass.set(r.class, c);
        }
        const lastRoute = new Map();
        for (const r of routes) if (typeof r.decision === 'string') lastRoute.set(r.class, r);
        const sorted = [...byClass].sort(([a, x], [b, y]) => y.workers.size - x.workers.size || y.events - x.events || (a < b ? -1 : a > b ? 1 : 0));
        const route = (cls) => {
            const r = lastRoute.get(cls);
            if (!r) return 'signal';
            const at = `${r.decision} ${r.ts.slice(11, 16)}`;
            return typeof r.ticket === 'string' && r.ticket ? `${r.ticket} (${at})` : at;
        };
        let inbox = 0;
        const inboxPath = join(bucket, 'failure-loop', 'memory-inbox.md');
        if (existsSync(inboxPath)) inbox = readFileSync(inboxPath, 'utf8').split('\n').filter((l) => l.startsWith('- ')).length;
        const inboxLine = `<p class="sub">memory inbox: ${inbox} pending</p>`;
        trend.failures = { since: start, memory_inbox: inbox, classes: [] };
        if (!sorted.length) return `<section data-failures="0">${title}<p class="none">no worker failures this shift</p>${inboxLine}</section>`;
        const toolHealth = readToolHealth(process.env, new URLSearchParams({ since: start }));
        const rates = toolHealth.class_rates || {}, counts = toolHealth.class_counts || {};
        const rateOf = (cls, c) => (typeof rates[cls] === 'number' && counts[cls] === c.events ? rates[cls] : null);
        trend.failures.classes = sorted.map(([cls, c]) => ({ class: redact(cls), sessions: c.workers.size, events: c.events, rate: rateOf(cls, c),
            recovered: c.known ? c.rec / c.known : null, route: redact(route(cls)) }));
        const trOf = ([cls, c]) => `<tr data-class="${safe(cls, 80)}"><td>${safe(cls, 80)}</td><td>${c.workers.size}</td><td>${c.events}</td><td>${rateOf(cls, c) === null ? '—' : `${(rateOf(cls, c) * 100).toFixed(1)} %`}</td><td>${c.known ? `${Math.round((c.rec / c.known) * 100)} %` : '—'}</td><td>${safe(route(cls), 60)}</td></tr>`;
        const head = '<tr><th>class</th><th>worker sessions</th><th>events</th><th>rate</th><th>recovered</th><th>route</th></tr>';
        archiveTables.push(`<h2>Failure classes — this shift, every class</h2>\n<table>${head}\n${sorted.map(trOf).join('\n')}\n</table>`);
        const more = sorted.length > 5 ? `<p class="sub">top 5 of ${sorted.length} classes; the rest in the archive</p>` : '';
        return `<section class="wide" data-failures="${sorted.length}">${title}<div class="tscroll"><table>${head}\n${sorted.slice(0, 5).map(trOf).join('\n')}\n</table></div>${more}${inboxLine}</section>`;
    } catch { return unavailable; }
})();

const flakesSection = (() => {
    const reader = join(repo, 'scripts', 'observability', 'suite-flake-summary.sh');
    if (!existsSync(reader)) return '';
    const d = Number.parseInt(process.env.BOARD_FLAKE_DAYS || '', 10);
    const days = Number.isInteger(d) && d > 0 && d <= 3650 ? d : 7;
    const title = `<h2>Suite flakes — last ${days} days</h2>`;
    try {
        const out = execFileSync('bash', [reader, '--days', String(days), '--format', 'counts'],
            { encoding: 'utf8', timeout: 15000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
        if (out === '?') return `<section data-flakes="?">${title}<p class="none">suite flakes unavailable</p></section>`;
        const rows = out.split('\n').map((l) => /^(\d+)\t(.+)$/.exec(l)).filter(Boolean).slice(0, 10);
        if (!rows.length) return `<section data-flakes="0">${title}<p class="none">no suite flakes in the last ${days} days</p></section>`;
        const tr = rows.map((m) => `<tr data-suite="${safe(m[2], 80)}"><td>${safe(m[2], 80)}</td><td>${m[1]}</td></tr>`).join('\n');
        return `<section data-flakes="${rows.length}">${title}<table><tr><th>suite</th><th>flakes</th></tr>\n${tr}\n</table></section>`;
    } catch { return `<section data-flakes="?">${title}<p class="none">suite flakes unavailable</p></section>`; }
})();

const RED_MAIN_DAYS = 30;
const redMain = (() => {
    const reader = join(repo, 'scripts', 'insights', 'self-review.sh');
    if (!existsSync(reader)) return null;
    try {
        const out = execFileSync('bash', [reader, '--repo', repo, '--since', `${RED_MAIN_DAYS}.days.ago`],
            { encoding: 'utf8', timeout: 15000, stdio: ['ignore', 'pipe', 'ignore'] });
        const m = /^red-main: (\d+)$/m.exec(out);
        return { days: RED_MAIN_DAYS, merges: m ? Number(m[1]) : null };
    } catch { return { days: RED_MAIN_DAYS, merges: null }; }
})();
const redMainSection = (() => {
    if (!redMain) return '';
    const title = `<h2>Red main — last ${redMain.days} days</h2>`;
    if (redMain.merges === null) return `<section data-red-main="?">${title}<p class="none">red-main count unavailable</p></section>`;
    return `<section data-red-main="${redMain.merges}">${title}<p>${redMain.merges} merge${redMain.merges === 1 ? '' : 's'} named a red main</p></section>`;
})();

const CR_SOFT_CAP = 15;
const CR_CADENCE_STALE_DAYS = 8;
const CR_BEFORE = { window: '2026-10-04..2026-10-18', rounds_mean: 2.71, rounds_p50: 2, rounds_p90: 5, residuals_per_merged_pr: 0.41, residual_inflow_per_week: 200 };
const boardMirrorDir = () => {
    if (process.env.BOARD_MIRROR) return process.env.BOARD_MIRROR;
    const out = execFileSync('bash', ['-c', '. "$1/jira-project.sh" && jira_mirror_dir', 'board', join(HERE, '../../lib')],
        { encoding: 'utf8', timeout: 15000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
    if (!out) throw new Error('jira_mirror_dir resolved nothing');
    return out;
};
const crLoopSection = (() => {
    const out = { window_days: 7, soft_cap: CR_SOFT_CAP, rounds: { prs: 0, mean: null, p90: null }, preflight: { hits: null, per_pr: null, prs: null, merged: null },
        residual: { inflow: null, outflow: null, net: null, per_merged_pr: null, labelled_share: null, outflow_note: 'outflow needs a resolved date in the mirror' },
        versions: [], restructure_open: null, before: CR_BEFORE,
        cadence: { stale_after_days: CR_CADENCE_STALE_DAYS, proposals_days: null, proposals_stale: true, restructure_days: null, restructure_stale: true } };
    trend.cr_loop = out;
    const dayStart = (t) => Math.floor(t / 86400e3);
    const setCadence = (key, newestMs) => {
        if (newestMs === null) return;
        const days = Math.max(0, dayStart(Date.now()) - dayStart(newestMs));
        out.cadence[key + '_days'] = days;
        out.cadence[key + '_stale'] = days > CR_CADENCE_STALE_DAYS;
    };
    try {
        const tune = process.env.CR_TUNE_DIR || (process.env.HANDOVER_DIR ? join(process.env.HANDOVER_DIR, 'cr-tune') : '');
        let newest = null;
        for (const name of readdirSync(tune)) {
            const m = /^proposals-(\d{4}-\d{2}-\d{2})(-standards)?\.md$/.exec(name);
            const t = m ? Date.parse(m[1] + 'T00:00:00Z') : NaN;
            if (!Number.isNaN(t) && (newest === null || t > newest)) newest = t;
        }
        setCadence('proposals', newest);
    } catch { }
    let newestRestructure = null;
    const since = Date.now() - 7 * 86400e3;
    const round2 = (v) => Math.round(v * 100) / 100;
    const merged = ghJson(['pr', 'list', '--state', 'merged', '--limit', '1000', '--search', `merged:>=${new Date(since).toISOString().slice(0, 10)}`, '--json', 'number,headRefName,mergedAt']);
    const mergedWin = Array.isArray(merged) ? merged.filter((p) => Date.parse(p.mergedAt) >= since) : null;
    const branches = new Set((mergedWin || []).map((p) => p.headRefName));
    let deferred = null;
    try {
        const ledger = process.env.CR_LEDGER || join(primaryRoot(), '.git', 'cr-critic-scores.jsonl');
        const heads = new Map(), pre = new Map(), deferrals = new Set(), rows = [], owner = new Map();
        for (const line of readFileSync(ledger, 'utf8').split('\n')) {
            if (!line.includes('"kind":"score"') && !line.includes('"kind":"preflight"') && !line.includes('"deferred_to"') && !line.includes('"kind":"finding"')) continue;
            let r;
            try { r = JSON.parse(line); } catch { continue; }
            if (!r) continue;
            if (r.kind === 'finding') owner.set(`${r.head}|${r.finding_id}`, r.branch);
            rows.push(r);
        }
        for (const r of rows) {
            const branch = r.branch || (r.kind === 'amend' ? owner.get(`${r.target_head}|${r.finding_id}`) : r.branch);
            if (!branches.has(branch)) continue;
            if (r.kind === 'score') (heads.get(branch) || heads.set(branch, new Set()).get(branch)).add(r.head);
            else if (r.kind === 'preflight') pre.set(branch, Array.isArray(r.hits) ? r.hits.length : 0);
            const to = r.deferred_to || (r.set && r.set.deferred_to);
            if (typeof to === 'string' && to) deferrals.add(to);
        }
        deferred = deferrals;
        const rounds = [...heads.values()].map((s) => s.size).sort((a, b) => a - b);
        if (rounds.length) out.rounds = { prs: rounds.length, mean: round2(rounds.reduce((s, n) => s + n, 0) / rounds.length), p90: rounds[Math.ceil(0.9 * rounds.length) - 1] };
        out.preflight.prs = pre.size;
        out.preflight.merged = mergedWin ? mergedWin.length : null;
        if (pre.size) { const hits = [...pre.values()].reduce((s, n) => s + n, 0); out.preflight.hits = hits; out.preflight.per_pr = round2(hits / pre.size); }
    } catch { }
    try {
        const dir = boardMirrorDir();
        const released = new Set();
        try {
            for (const l of readFileSync(join(dirname(dir), `${basename(dir)}.versions.tsv`), 'utf8').split('\n')) {
                const f = l.split('\t');
                if (f[1] === 'true') released.add(f[0]);
            }
        } catch { }
        let inflow = 0, restructure = 0, doneMissing = 0, outflow = 0;
        const slots = new Map(), tickets = new Map();
        for (const name of readdirSync(dir)) {
            if (!name.endsWith('.md')) continue;
            const head = readFileSync(join(dir, name), 'utf8').slice(0, 3000).split('\n---')[0];
            const val = (k) => { const m = new RegExp(`^${k}: (.*)$`, 'm').exec(head); if (!m) return null; try { return JSON.parse(m[1]); } catch { return m[1]; } };
            const labels = val('labels') || [], status = String(val('status') || ''), cat = String(val('statusCategory') || '');
            const out = OUT_STATUS.test(status) || OUT_STATUS.test(cat);
            const done = !out && (DONE_STATUS.test(status) || DONE_STATUS.test(cat));
            if (labels.some((x) => /^restructure-class-/.test(x))) {
                for (const k of ['created', 'updated']) {
                    const t = Date.parse(val(k));
                    if (!Number.isNaN(t) && (newestRestructure === null || t > newestRestructure)) newestRestructure = t;
                }
                if (!done && !out) restructure += 1;
            }
            const isResidual = labels.some((x) => /(^|-)residual(-|$)/.test(x));
            tickets.set(name.slice(0, -3), { created: Date.parse(val('created')), isResidual });
            if (!isResidual) continue;
            if (Date.parse(val('created')) >= since) inflow += 1;
            if (done) {
                const res = Date.parse(val('resolved'));
                if (Number.isNaN(res)) doneMissing += 1; else if (res >= since) outflow += 1;
            } else if (!out) {
                for (const v of val('fixVersions') || []) slots.set(v, (slots.get(v) || 0) + 1);
            }
        }
        const nMerged = mergedWin ? mergedWin.length : 0;
        out.residual.inflow = inflow;
        if (!doneMissing) { out.residual.outflow = outflow; out.residual.net = inflow - outflow; }
        if (nMerged && deferred) {
            const fresh = [...deferred].map((k) => tickets.get(k)).filter((t) => t && t.created >= since);
            out.residual.per_merged_pr = round2(fresh.length / nMerged);
            if (fresh.length) out.residual.labelled_share = round2(fresh.filter((t) => t.isResidual).length / fresh.length);
        }
        out.restructure_open = restructure;
        setCadence('restructure', newestRestructure);
        out.versions = [...slots].filter(([v]) => !released.has(v)).sort(([a], [b]) => a.localeCompare(b, 'en', { numeric: true }))
            .map(([version, n]) => ({ version: redact(version), slots: n, over: n > CR_SOFT_CAP }));
    } catch { }
    const na = (v, f) => (v === null ? 'n/a' : f(v));
    const cadenceTxt = (days, stale) => (days === null ? 'never' : days + 'd') + (stale ? ' (stale)' : '');
    const r = out.residual;
    const dark = out.rounds.mean === null && out.preflight.per_pr === null && r.inflow === null;
    const line = dark ? 'n/a — no readable CR ledger or Jira mirror' : `rounds/PR ${na(out.rounds.mean, (v) => v.toFixed(1))} (p90 ${na(out.rounds.p90, String)}) · preflight ${na(out.preflight.prs, String)}/${na(out.preflight.merged, String)} PRs · ${na(out.preflight.per_pr, (v) => v.toFixed(1))} hits/PR · residuals/PR ${na(r.per_merged_pr, (v) => v.toFixed(2))} (labelled ${na(r.labelled_share, (v) => Math.round(v * 100))} %) · residuals in ${na(r.inflow, String)} · out ${na(r.outflow, String)}${r.outflow === null ? ' (needs a resolved date)' : ''} · net ${na(r.net, (v) => (v > 0 ? `+${v}` : String(v)))} · restructure open ${na(out.restructure_open, String)} · cadence ${cadenceTxt(out.cadence.proposals_days, out.cadence.proposals_stale)} · restructure seen ${cadenceTxt(out.cadence.restructure_days, out.cadence.restructure_stale)} · before ${CR_BEFORE.rounds_mean}/PR, ${CR_BEFORE.residual_inflow_per_week}/wk in`;
    const rows = out.versions.map((v) => `<li data-cr-version="${esc(v.version)}" data-over="${v.over ? 1 : 0}">${esc(v.version)} ${v.slots}/${CR_SOFT_CAP} slots${v.over ? ' — past the soft cap' : ''}</li>`).join('\n');
    return `<section class="wide" data-cr-loop="1"><h2>CR loop (7d)</h2><p class="sub">${esc(line)}</p>${rows ? `<ul class="crv">${rows}</ul>` : ''}</section>`;
})();
const capSig = (trend.cr_loop.versions || []).filter((v) => v.over).map((v) => `${v.version}=${v.slots}`).join(',');

const iceFollowupsSection = (() => {
    const title = '<h2>ICE-parked follow-ups (14d)</h2>';
    const na = '';
    trend.ice_followups = { count: null, keys: [] };
    try {
        const dir = boardMirrorDir();
        const lines = execFileSync('bash', [join(HERE, 'ice-followups.sh'), dir],
            { encoding: 'utf8', timeout: 15000, stdio: ['ignore', 'pipe', 'ignore'] }).split('\n').filter(Boolean);
        const m = /^ice-followups=(\d+)$/.exec(lines[0] || '');
        if (!m) return na;
        const keys = lines.slice(1).filter((k) => /^HIMMEL-\d+$/.test(k));
        trend.ice_followups = { count: Number(m[1]), keys };
        if (!keys.length) return na;
        return `<section data-ice-followups="${keys.length}">${title}<p class="sub">ice-followups=${keys.length}: cited as follow-ups, now parked in ICE</p><ul>${keys.map((k) => `<li data-ice-key="${esc(k)}">${esc(k)}</li>`).join('')}</ul></section>`;
    } catch { return na; }
})();

const KNOWN_FINDINGS_BIN = process.env.BOARD_KNOWN_FINDINGS || join(HERE, '..', '..', 'cr', 'known-findings.sh');
const overdueClassesSection = (() => {
    trend.overdue_classes = [];
    try {
        const out = execFileSync('bash', [KNOWN_FINDINGS_BIN, '--ladder'], { encoding: 'utf8', timeout: 60000, stdio: ['ignore', 'pipe', 'ignore'] });
        for (const l of out.split('\n')) {
            const m = /^\s*PROPOSE \[([^\]]+)\] (.*?)\s*$/.exec(l.replace(/\r$/, ''));
            if (m && !/^retire\b/.test(m[2])) trend.overdue_classes.push({ id: m[1], proposal: m[2] });
        }
        if (!trend.overdue_classes.length) return '';
        const rows = trend.overdue_classes.map((c) => `<li data-overdue-class="${esc(c.id)}"><b>${safe(c.id, 80)}</b> ${safe(c.proposal, 240)}</li>`).join('');
        return `<section data-overdue-classes="${trend.overdue_classes.length}"><h2>Classes overdue for escalation</h2><p class="sub">PROPOSE lines of known-findings.sh --ladder; the refresh prints the same</p><ul>${rows}</ul></section>`;
    } catch { trend.overdue_classes = []; return ''; }
})();

const archiveHtml = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="color-scheme" content="dark"><title>Supervisor Session Board — archive</title><style>:root { color-scheme:dark; }</style></head>
<body>
<h1>Supervisor Session Board — archive</h1>
<p>${safe(consoleName)} · rendered ${stamp} · local only, never published · one item per line: grep it</p>
<h2>Done workers</h2>
<ul>
${doneLegs.map((l) => `<li data-archive-worker="${esc(l.label)}">${esc(l.label)} ${esc(l.ticket || '-')} ${esc(l.phase)}${l.prNum ? ` PR #${l.prNum}` : ''} — ${safe(l.last || 'no handover bullet', 400)}</li>`).join('\n')}
</ul>
<h2>Merged PRs</h2>
<ul>
${(mergedPrs || []).map((p) => `<li data-archive-pr="${p.number}">PR #${p.number} merged — ${safe(p.title, 200)}${p.mergedAt ? ` · ${safe(String(p.mergedAt).slice(0, 10))}` : ''}</li>`).join('\n')}
</ul>
${archiveTables.join('\n')}
</body></html>
`;

const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Supervisor Session Board</title>
<style>
:root { --bg:#0f1318; --surface:#181d24; --text:#e6e9ed; --muted:#96a1ad; --line:#2b333d; --accent:#7aa2ff; --ok:#3fb950; --warn:#d29922; --bad:#ff7b72; color-scheme:dark; }
:root[data-theme="light"] { --bg:#f6f7f9; --surface:#fff; --text:#1c2128; --muted:#5b6672; --line:#d9dee4; --accent:#2457c5; --ok:#1a7f37; --warn:#9a6700; --bad:#cf222e; color-scheme:light; }
* { box-sizing: border-box; }
body { margin:0; padding:16px; background:var(--bg); color:var(--text); font:15px/1.45 system-ui, sans-serif; overflow-wrap:anywhere; }
main { max-width:1100px; margin:0 auto; }
h1 { font-size:1.35rem; margin:0 0 2px; } h2 { font-size:.8rem; text-transform:uppercase; letter-spacing:.06em; color:var(--muted); margin:0 0 8px; }
.sub { color:var(--muted); font-size:.85rem; margin:0 0 14px; }
.banner { background:var(--surface); border:1px solid var(--bad); color:var(--bad); border-radius:8px; padding:8px 12px; margin:0 0 12px; }
.grid { display:grid; grid-template-columns:repeat(auto-fit, minmax(min(100%, 300px), 1fr)); gap:12px; }
section { background:var(--surface); border:1px solid var(--line); border-radius:10px; padding:12px; min-width:0; }
ul { list-style:none; margin:0; padding:0; } li { padding:6px 0; border-top:1px solid var(--line); } li:first-child { border-top:0; }
.none { color:var(--muted); margin:0; }
.ladder li { display:flex; justify-content:space-between; gap:8px; padding:3px 0; } .ladder li[data-count="0"] { opacity:.45; }
.fleet { font-size:1.6rem; font-weight:650; } .fleet small { font-size:.85rem; color:var(--muted); font-weight:400; }
.idle { color:var(--warn); font-weight:600; }
.tk, .pr, li[data-label] p { color:var(--muted); font-size:.85rem; } li[data-label] p { margin:2px 0 0; } .ph { color:var(--accent); font-weight:600; }
li[data-phase="BLOCKED"] .ph, li[data-phase="WRAPPED, window still open"] .ph, li[data-ci="failing"] .pr { color:var(--bad); } li[data-phase="WRAPPED"] .ph, li[data-phase="MERGED"] .ph, li[data-ci="green"] .pr { color:var(--ok); } li[data-ci="pending"] .pr { color:var(--warn); }
.bar { height:6px; background:var(--line); border-radius:3px; margin-top:4px; } .bar i { display:block; height:100%; background:var(--accent); border-radius:3px; }
.wide { grid-column:1 / -1; }
table { width:100%; border-collapse:collapse; font-size:.85rem; } th, td { text-align:left; padding:4px 6px; border-top:1px solid var(--line); } th { color:var(--muted); font-weight:500; }
.tscroll { overflow-x:auto; } .tscroll table { width:max-content; min-width:100%; }
li[data-over="1"] { color:var(--warn); font-weight:600; }
[data-failures] td:first-child { word-break:normal; overflow-wrap:normal; }
[data-failures] th:nth-child(n+2):nth-child(-n+5), [data-failures] td:nth-child(n+2):nth-child(-n+5) { text-align:right; white-space:nowrap; }
</style>
</head>
<body>
<main>
<h1>Supervisor Session Board</h1>
<p class="sub">${safe(consoleName)} · rendered ${stamp}${lastGo ? ` · last GO ${safe(lastGo)}` : ''}${queueLine ? ` · queue ${safe(queueLine)}` : ''}</p>
<p class="sub" data-archive="${doneLegs.length}">${doneLegs.length} done worker${doneLegs.length === 1 ? '' : 's'} and the merged PRs are in ${safe(basename(archivePath))} (local, not published)</p>
${fp ? '' : '<p class="banner">tick unavailable — this board has no state fingerprint and will read STALE until it is re-rendered.</p>'}
${labelFailure ? `<p class="banner" data-banner="labels-unavailable">worker labels unavailable — ${safe(labelFailure)}; the workers below may be missing or incomplete, not an empty fleet.</p>` : ''}
<div class="grid">
<section>
<h2>Fleet</h2>
${fleetOk ? `<div class="fleet" data-fleet="${fleetLive}/${fleetCap}">${fleetLive}<small>/${fleetCap} workers live</small></div>${idle ? `<div class="idle" data-idle="${idle}">${idle} idle slot${idle === 1 ? '' : 's'} — underfilled</div>` : ''}` : '<p class="none">fleet unavailable</p>'}
${pool ? `<p class="sub" data-pool="${poolSig}">Current version: ${pool.open} open · ${pool.in_flight} in flight · ${pool.dispositioned} dispositioned · ${pool.undispositioned} undispositioned</p>` : '<p class="none">version pool unavailable</p>'}
<p class="sub">subscription usage budget ${safe(usage || '?')} · gql ${safe(field.gql || '?')}</p>
${bankLiftLine}
</section>
<section>
<h2>Phase ladder</h2>
<ul class="ladder">
${ladder}
</ul>
</section>
${costSection}
${explorationSection}
${failuresSection}
${flakesSection}
${redMainSection}
${crLoopSection}
${iceFollowupsSection}
${overdueClassesSection}
${panel('Needs the supervisor session', [needRows, orphanRows].filter(Boolean).join('\n'),'nothing waiting on the supervisor session')}
${panel('Open operator decisions', decisions.map((d) => `<li>${safe(d)}</li>`).join('\n'), 'none recorded (Live state decisions:)')}
${epics.length ? panel('Epics — merged / total', epicRows, '') : ''}${releases.map((r) => `\n${releasePanel(r)}`).join('')}${rmState ? `\n${rmPanel(rmState)}` : ''}${repairPanel ? `\n${repairPanel}` : ''}
<section class="wide">
<h2>Worker sessions</h2>
${liveLegs.length ? `<ul>${liveLegs.map(legCard).join('\n')}</ul>` : `<p class="none">${labelFailure ? 'worker-session labels unavailable' : 'no live worker sessions'}</p>`}
</section>
${cloudPanel}
${panel('Open PRs', prRows, openPrs ? 'none open' : 'gh unavailable')}
${panel('Supervisor session log — newest last', logRows, 'no Results yet')}
</div>
</main>
</body>
</html>
`;

const p2 = (n) => String(n).padStart(2, '0');
const isoOf = (ms) => {
    if (!Number.isFinite(ms)) return null;
    const d = new Date(ms), o = -d.getTimezoneOffset();
    return `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())}T${p2(d.getHours())}:${p2(d.getMinutes())}${o < 0 ? '-' : '+'}${p2(Math.floor(Math.abs(o) / 60))}:${p2(Math.abs(o) % 60)}`;
};
const bulletTimes = (bullets, file, fallbackMs) => {
    const ymd = /(\d{4})-(\d{2})-(\d{2})/.exec(basename(file));
    const day = ymd ? new Date(+ymd[1], +ymd[2] - 1, +ymd[3]) : Number.isFinite(fallbackMs) ? new Date(fallbackMs) : null;
    let prev = -Infinity, roll = 0;
    return bullets.map((b) => {
        const m = /^- (\d{1,2}):(\d{2})\b/.exec(b);
        if (!m || !day) return null;
        let t = new Date(day.getFullYear(), day.getMonth(), day.getDate() + roll, +m[1], +m[2]).getTime();
        if (t < prev) { roll += 1; t = new Date(day.getFullYear(), day.getMonth(), day.getDate() + roll, +m[1], +m[2]).getTime(); }
        prev = t;
        return t;
    });
};
const docResults = section('## Results').filter((l) => l.startsWith('- '));
const docTimes = bulletTimes(docResults, docPath);
const goAt = new Map();
docResults.forEach((b, i) => {
    const m = /^- \d{1,2}:\d{2}(?:\s+\d{1,2}:\d{2})?\s+GO\s+#?(\d{2,})\s+[0-9a-f]{7,}/.exec(b);
    if (m && docTimes[i] !== null && !goAt.has(Number(m[1]))) goAt.set(Number(m[1]), docTimes[i]);
});
const githubOf = (dir) => {
    try {
        const url = gitClean(['-C', dir, 'remote', 'get-url', 'origin'], { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
        const m = /github\.com[:/]([^/\s]+)\/([^/\s]+?)(?:\.git)?$/.exec(url);
        if (!m) return null;
        const top = gitClean(['-C', dir, 'rev-parse', '--show-toplevel'], { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
        return { base: `https://github.com/${m[1]}/${m[2]}`, top };
    } catch { return null; }
};
const bucketGh = opt.json ? githubOf(bucket) : null;
const prGh = opt.json ? githubOf(prRepo) : null;
const briefUrl = (file) => (bucketGh && file && file.startsWith(`${bucketGh.top}/`) ? `${bucketGh.base}/blob/main/${file.slice(bucketGh.top.length + 1)}` : null);
const PR_OPEN = /^- (?:\d{1,2}:\d{2}\s+)?LIVE\s*[-–—:]?\s*PR\s*#?\d{2,}\s+open\b/;
const STAGES = ['dispatch', 'live', 'pr', 'ready', 'go', 'merged'];
const legModel = (l) => {
    const info = legInfo.get(l.label) || { bullets: [], file: '' };
    const bullets = info.bullets || [];
    const times = bulletTimes(bullets, info.file || '');
    const firstAt = (re) => { const i = bullets.findIndex((b) => re.test(b)); return i < 0 ? null : times[i]; };
    const stages = { dispatch: null, live: times.find((t) => t !== null) ?? null, pr: null, ready: firstAt(/^- (?:\d{1,2}:\d{2}\s+)?READY\b(?!-)/), go: null, merged: firstAt(/^- (?:\d{1,2}:\d{2}\s+)?MERGED\b/) };
    if (stages.merged === null && l.prNum && mergedAtByNum.has(l.prNum)) stages.merged = mergedAtByNum.get(l.prNum);
    const prAt = firstAt(PR_OPEN);
    stages.pr = prAt !== null && (stages.ready === null || prAt <= stages.ready) ? prAt : stages.ready;
    if (l.prNum && goAt.has(l.prNum)) stages.go = goAt.get(l.prNum);
    let stage = 'dispatch';
    for (const s of STAGES) if (stages[s] !== null) stage = s;
    let at = 'live';
    const timeline = bullets.map((b, i) => {
        if (PR_OPEN.test(b)) at = 'pr';
        const mk = markerOf(b);
        if (mk === 'READY') at = 'ready';
        if (mk === 'MERGED') at = 'merged';
        return { at: isoOf(times[i]), stage: at, marker: mk.toLowerCase(), text: redact(b.slice(2)).slice(0, 400) };
    });
    const state = l.phase === 'BLOCKED' ? 'blocked'
        : l.tail === 'FINDING' ? 'needs-decision'
            : l.lostLock || l.phase === 'READY-TO-OPEN' || l.phase === 'WRAPPED, window still open' ? 'needs-operator'
                : l.phase === 'READY' ? (l.prNum && lastGo.startsWith(`${l.prNum}:`) ? 'merging' : 'ready-for-go')
                    : l.phase === 'PR open' ? 'in-review' : 'building';
    const pr = l.prNum ? openByNum.get(l.prNum) : null;
    const goal = pr ? goalOf(pr.title) : '';
    return { leg: l.label, ticket: l.ticket || '', goal, description: redact(info.desc || ''), state, stage, stages: Object.fromEntries(STAGES.map((s) => [s, isoOf(stages[s] ?? NaN)])),
        pr: l.prNum ? { number: l.prNum, url: prGh ? `${prGh.base}/pull/${l.prNum}` : null } : null,
        links: { ticket: l.ticket && process.env.JIRA_BASE_URL ? `${process.env.JIRA_BASE_URL.replace(/\/$/, '')}/browse/${l.ticket}` : null, brief: briefUrl(info.file) },
        timeline, lastAt: [...times].reverse().find((t) => t !== null) ?? null };
};
const legRows = liveLegs.map((l) => ({ l, m: legModel(l) }));
const needOf = ({ l, m }) => {
    const readyB = [...(legInfo.get(l.label)?.bullets || [])].reverse().find((b) => markerOf(b) === 'READY') || '';
    const head = (/READY\s+#?\d{2,}\s+([0-9a-f]{7,40})\b/.exec(readyB) || [])[1];
    const [verb, action, command] = m.state === 'ready-for-go' ? ['go', `judge and GO PR #${l.prNum}`, head ? `bash scripts/handover/chief-kit/go.sh --contract yes-or-no ${l.prNum} ${head}` : null]
        : m.state === 'blocked' ? ['unblock', 'clear the BLOCKED worker', null]
            : m.state === 'needs-decision' ? ['decide', 'rule on the FINDING', null]
                : l.lostLock ? ['act', `lock ${l.lock.toLowerCase()}: re-arm or wrap the worker`, null]
                    : l.phase === 'READY-TO-OPEN' ? ['act', 'open the PR', null]
                        : ['act', 'close the worker window', null];
    return { leg: l.label, verb, action: action.slice(0, 90), detail: redact(l.last || ''), command, since: isoOf(m.lastAt ?? NaN) };
};
const needsYou = legRows.filter(({ l }) => l.needs).map(needOf).sort((a, b) => String(a.since).localeCompare(String(b.since)));
const STAGE_RANK = Object.fromEntries(STAGES.map((s, i) => [s, i]));
const needSet = new Set(needsYou.map((n) => n.leg));
const legsOut = legRows.map(({ m }) => m).sort((a, b) => (needSet.has(b.leg) - needSet.has(a.leg)) || STAGE_RANK[b.stage] - STAGE_RANK[a.stage])
    .map(({ lastAt, ...m }) => m);
const ciRows = (openPrs || []).map((p) => (!(p.statusCheckRollup || []).length ? 'no_checks' : ciOf(p) === 'failing' ? 'red' : ciOf(p)));
const ciOut = { open: ciRows.length, green: 0, pending: 0, no_checks: 0, red: 0 };
for (const c of ciRows) ciOut[c] += 1;
const pct = (re) => { const m = re.exec(usage || ''); return m ? Number(m[1]) : null; };
const bankOut = { week_pct: pct(/wk(\d+)/), five_hour_pct: pct(/5h(\d+)/) };
const todayKey = stamp.slice(0, 10);
const mergedToday = mergedPrs === null ? null : mergedPrs.filter((p) => p.mergedAt && isoOf(Date.parse(p.mergedAt))?.slice(0, 10) === todayKey).length;
const milestones = releases.map((r) => (r.unavailable ? { version: r.version, unavailable: true }
    : { version: r.version, done: r.done, total: r.total, open: r.open, residual: r.residual, open_blockers: r.blockers.map((b) => b.key) }));

const txByTitle = new Map();
if (opt.json) try {
    const TX_DIR = process.env.BOARD_TRANSCRIPTS || join(process.env.HOME || '', '.claude', 'projects', primaryRoot().replace(/[^A-Za-z0-9]/g, '-'));
    const cutoff = Date.now() - 48 * 3600e3;
    for (const f of readdirSync(TX_DIR)) {
        if (!f.endsWith('.jsonl')) continue;
        const p = join(TX_DIR, f);
        try {
            if (statSync(p).mtimeMs < cutoff) continue;
            const fd = openSync(p, 'r'), buf = Buffer.alloc(4096);
            const n = readSync(fd, buf, 0, 4096, 0);
            closeSync(fd);
            const t = JSON.parse(buf.toString('utf8', 0, n).split('\n')[0]).customTitle;
            if (typeof t === 'string') txByTitle.set(t, [...(txByTitle.get(t) || []), p]);
        } catch { }
    }
} catch { }
const messagesOf = (title) => {
    const byId = new Map();
    for (const p of txByTitle.get(title) || []) {
        let text = '';
        try { text = readFileSync(p, 'utf8'); } catch { continue; }
        for (const line of text.split('\n')) {
            if (!line.includes('"usage"')) continue;
            let r;
            try { r = JSON.parse(line); } catch { continue; }
            const u = r && r.message && r.message.usage, id = r && r.message && r.message.id, ts = Date.parse(r && r.timestamp);
            if (!u || !id || !Number.isFinite(ts)) continue;
            const eq = Math.round((u.input_tokens || 0) + (u.cache_read_input_tokens || 0) * 0.1 + (u.cache_creation_input_tokens || 0) * 2 + (u.output_tokens || 0) * 5);
            byId.set(id, { ts: byId.has(id) ? byId.get(id).ts : ts, eq });
        }
    }
    return [...byId.values()].sort((a, b) => a.ts - b.ts);
};
const sumEq = (ms) => ms.reduce((s, m) => s + m.eq, 0);
const consoleMsgs = messagesOf(consoleName);
const consoleCost = (() => {
    if (!consoleMsgs.length) return null;
    const hourly = new Map();
    for (const m of consoleMsgs) {
        const d = new Date(m.ts);
        const h = new Date(d.getFullYear(), d.getMonth(), d.getDate(), d.getHours()).getTime();
        hourly.set(h, (hourly.get(h) || 0) + m.eq);
    }
    const eq = sumEq(consoleMsgs);
    const span = (consoleMsgs[consoleMsgs.length - 1].ts - consoleMsgs[0].ts) / 3600e3;
    return { unit: 'opus-eq', since: isoOf(consoleMsgs[0].ts), messages: consoleMsgs.length, eq, per_hour: Math.round(eq / Math.max(1, span)),
        hourly: [...hourly].sort((a, b) => a[0] - b[0]).map(([h, v]) => ({ hour: isoOf(h), eq: v })), fleet_eq: trend.cost ? Math.round(trend.cost.total) : null };
})();
const SUCCESSION_TARGET = { eq: 457000, turns: 20 };
const succession = (() => {
    const accepts = liveLegs.map((l) => [...(legInfo.get(l.label)?.bullets || [])].reverse()
        .map((b) => /SUCCESSION accepted:\s*(\S+)\s+replaces\s+(\S+)/.exec(b)).find((m) => m && m[1] === consoleName)).filter(Boolean);
    if (!accepts.length || !consoleMsgs.length) return [];
    const pred = accepts[0][2].replace(/[.,;]+$/, '');
    const start = consoleMsgs[0].ts;
    const liveIdx = docResults.findIndex((b) => /^- \d{1,2}:\d{2}(?:\s+\d{1,2}:\d{2})?\s+(?:[A-Z]{1,3}\s+)?LIVE\b/.test(b));
    const liveAt = liveIdx < 0 ? null : bulletTimes(docResults, docPath, start)[liveIdx];
    const end = liveAt === null ? Infinity : liveAt;
    const win = [...consoleMsgs, ...messagesOf(pred)].filter((m) => m.ts >= start && m.ts <= end);
    const eq = sumEq(win), turns = win.length;
    const silent = Math.max(0, liveLegs.length - accepts.length);
    const pass = liveAt !== null && eq <= SUCCESSION_TARGET.eq && turns <= SUCCESSION_TARGET.turns;
    const recommendation = liveAt === null ? 'succession still running: no LIVE bullet yet'
        : `${pass ? 'within target' : `over target (${Math.round(eq / 1e3)}k eq, ${turns} turns vs ${SUCCESSION_TARGET.eq / 1e3}k, ${SUCCESSION_TARGET.turns}): script the hand-off steps`}${silent ? `; re-brief the ${silent} silent worker${silent === 1 ? '' : 's'} from the predecessor` : ''}`;
    return [{ tool: 'chief-succession', from: redact(pred), to: consoleName, started: isoOf(start), live_at: isoOf(liveAt ?? NaN), wall_min: liveAt === null ? null : Math.round((liveAt - start) / 60000),
        turns, eq, legs_quoted: accepts.length, legs_silent: silent, target: SUCCESSION_TARGET, pass, recommendation }];
})();

const LEGEND = {
    stage: { dispatch: ['mut', 'dispatched'], live: ['acc', 'LIVE'], pr: ['vio', 'PR open'], ready: ['warn', 'READY'], go: ['ok', 'GO'], merged: ['ok', 'merged'] },
    state: { building: ['acc', 'building'], 'in-review': ['vio', 'in review · CI'], 'needs-decision': ['bad', 'needs a decision'], 'needs-operator': ['bad', 'needs the operator'],
        'ready-for-go': ['warn', 'waiting for GO'], blocked: ['bad', 'blocked'], merging: ['ok', 'merging'] },
    verb: { decide: ['acc', 'Decide'], act: ['bad', 'Act'], go: ['warn', 'GO'], unblock: ['bad', 'Unblock'] },
    ci: { green: ['ok', 'green'], pending: ['warn', 'pending'], no_checks: ['mut', 'no checks yet'], red: ['bad', 'red'] },
    budget: { ok: ['ok', 'under 70 %'], high: ['warn', '70 to 84 %'], critical: ['bad', '85 % and over'] },
    failure: { denial: ['warn', 'guard denial'], error: ['bad', 'tool error'], traj: ['vio', 'trajectory'], suite: ['bad', 'suite red'], blocked: ['warn', 'BLOCKED'], other: ['mut', 'other'] },
    marker: { live: ['acc', 'LIVE'], finding: ['warn', 'FINDING'], resolved: ['ok', 'RESOLVED'], ready: ['ok', 'READY'], blocked: ['bad', 'BLOCKED'], halted: ['bad', 'HALTED'], wrapped: ['mut', 'WRAPPED'] },
};
const legend = Object.fromEntries(Object.entries(LEGEND).map(([k, v]) => [k, Object.fromEntries(Object.entries(v).map(([n, [color, label]]) => [n, { color, label }]))]));

const countState = (s) => legsOut.filter((l) => l.state === s).length;
const cards = {
    velocity: { recommendation: countState('ready-for-go') ? `${mergedToday === null ? 'merged today unavailable' : `${mergedToday} merged today`}; ${countState('ready-for-go')} READY wait for GO: judge them first`
        : countState('in-review') ? `${mergedToday === null ? 'merged today unavailable' : `${mergedToday} merged today`}; ${countState('in-review')} in review: keep /pr-check and CI moving`
            : mergedToday === null ? 'merged today unavailable: GitHub did not answer'
                : mergedToday ? `${mergedToday} merged today; nothing waits for GO` : 'none merged today: check what the live workers are stuck on' },
    health: { recommendation: needsYou.length ? `${needsYou.length} worker${needsYou.length === 1 ? '' : 's'} need you: start with ${needsYou[0].leg} (${needsYou[0].verb})`
        : ciOut.red ? `${ciOut.red} open PR${ciOut.red === 1 ? '' : 's'} red: triage the CI`
            : bankOut.week_pct !== null && bankOut.week_pct >= 85 ? `weekly budget at ${bankOut.week_pct} %: hold new dispatches`
                : idle ? `${idle} idle slot${idle === 1 ? '' : 's'}: dispatch the next ticket` : 'fleet healthy: nothing to do' },
    tools: { recommendation: succession.length && !succession[0].pass ? `console succession: ${succession[0].recommendation}`
        : trend.failures && trend.failures.classes.length ? `${trend.failures.classes[0].class} hit ${trend.failures.classes[0].sessions} session${trend.failures.classes[0].sessions === 1 ? '' : 's'}: ${trend.failures.classes[0].route === 'signal' ? 'file a ticket or a memory for it' : `follow ${trend.failures.classes[0].route}`}`
            : trend.exploration && trend.exploration.over_flag ? `${trend.exploration.over_flag} session${trend.exploration.over_flag === 1 ? '' : 's'} explored past the flag: tighten their briefs`
                : 'no tool failures this shift' },
    roadmap: { recommendation: (() => {
        const ok = milestones.filter((m) => !m.unavailable);
        const blocked = ok.find((m) => m.open_blockers.length);
        if (blocked) return `${blocked.version}: open ${blocked.open}, residual ${blocked.residual}; clear ${blocked.open_blockers.join(', ')} first`;
        const open = ok.find((m) => m.open > 0);
        if (open) return `${open.version}: open ${open.open}, residual ${open.residual}`;
        if (!milestones.length) return 'add a versions: line to Live state to track milestones';
        return ok.length ? 'every milestone is done' : 'milestones unavailable: check the Jira CLI';
    })() },
};
const legTimeToday = legRows.map(({ m }) => m).concat(doneLegs.map((l) => legModel(l)))
    .filter((m) => m.stages.merged && m.stages.merged.slice(0, 10) === todayKey)
    .map((m) => {
        const min = (a, b) => (m.stages[a] && m.stages[b] ? Math.round((Date.parse(m.stages[b]) - Date.parse(m.stages[a])) / 60000) : null);
        return { leg: m.leg, live_at: m.stages.live, merged_at: m.stages.merged, live_to_merged_min: min('live', 'merged'), to_pr_min: min('live', 'pr'), ready_to_merged_min: min('ready', 'merged') };
    });
const boardModel = {
    schema: 'himmel.board/1',
    generated_at: isoOf(now.getTime()),
    console: { name: consoleName, archive_legs: doneLegs.length },
    headline: { live: fleetOk ? fleetLive : liveLegs.length, cap: fleetOk ? fleetCap : null, merged_today: mergedToday, needs_you: needsYou.length, blocked: countState('blocked') },
    pool,
    bank: bankOut,
    ci: openPrs === null ? null : ciOut,
    red_main: redMain,
    milestones,
    needs_you: needsYou,
    legs: legsOut,
    trends: { leg_time: { unit: 'min', today: legTimeToday }, cost: trend.cost, console_cost: consoleCost, exploration: trend.exploration, failures: trend.failures, cr_loop: trend.cr_loop, ice_followups: trend.ice_followups, overdue_classes: trend.overdue_classes, tools: succession },
    legend,
    cards,
    freshness: { board_fp: fp || null, pool: poolSig, census: censusSig, ci_fleet: ciFleetSig, versions: releaseSig, manifest: manifestSig, cap: capSig },
};

let prevFresh = null;
if (changedFlag && existsSync(jsonPath)) {
    try { prevFresh = JSON.parse(readFileSync(jsonPath, 'utf8')).freshness || null; } catch { prevFresh = null; } // swallow-ok: an unreadable previous board is a change
}
const moved = !prevFresh || Object.entries(boardModel.freshness).some(([k, v]) => (v ?? '') !== (prevFresh[k] ?? ''));
if (writePage) {
    const tmp = `${outPath}.tmp${process.pid}`;
    writeFileSync(tmp, html);
    renameSync(tmp, outPath);
    const archiveTmp = `${archivePath}.tmp${process.pid}`;
    writeFileSync(archiveTmp, archiveHtml);
    renameSync(archiveTmp, archivePath);
}
{
    const jsonTmp = `${jsonPath}.tmp${process.pid}`;
    writeFileSync(jsonTmp, `${JSON.stringify(boardModel, null, 1)}\n`);
    renameSync(jsonTmp, jsonPath);
}
const shown = writePage ? outPath : jsonPath;
console.log(changedFlag ? `${moved ? 'CHANGED' : 'UNCHANGED'} ${shown}` : shown);
