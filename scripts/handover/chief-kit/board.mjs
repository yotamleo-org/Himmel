#!/usr/bin/env node
// board.mjs — Write the chief board model: <chief doc stem>.board.json beside the chief doc
// (schema himmel.board/1). The config UI Fleet page (himmelctl ui) serves that file; this
// script writes nothing else.
//
//   node board.mjs --doc <chief doc> [--workers "<worker doc> ..."] [--repo <dir>] [--json <file>] [--changed]
//
// --changed (Ask 1): still writes the board file, but prints one line -- `CHANGED <path>` or
// `UNCHANGED <path>` -- instead of the bare path, so a caller can run this after every
// Live-state mutation (dispatch, verdict, GO, MERGED, WRAPPED) and grep the answer instead of
// diffing the file itself. "Changed" compares the freshness signatures (below) against what the
// board file on disk carried before this write.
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
// board is structurally visible. Nonces, lock tokens and token spans are redacted
// from everything written.
//
// Optional Live-state line the chief may keep (chief-template.md):
//   versions: v1.0.0, v1.0.1                one milestone entry per Jira fixVersion
//
// PLATFORM GUARD: The chief kit is Linux-only (tick.sh
// reads pgrep, atq and the konsole launch logs). Node ESM, no dependencies.
//
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { closeSync, existsSync, openSync, readFileSync, readSync, readdirSync, renameSync, statSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gitClean } from '../../lanes/git-clean.mjs';
import { legacyNamesOn } from '../../lib/env-alias.mjs';
import { readToolHealth } from '../../eval/worker-digest/tool-health.mjs';
import { redact, goalOf } from './redact.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));

const USAGE = 'usage: board.mjs --doc <chief doc> [--workers "<worker doc> ..."] [--repo <dir>] [--json <file>] [--changed]';
const rawArgs = process.argv.slice(2);
const changedFlag = rawArgs.includes('--changed');
const args = rawArgs.filter((a) => a !== '--changed');
if (args.includes('--out') || args.includes('--view')) {
    console.error('board.mjs no longer writes an HTML page: the chief board is the config UI Fleet page (himmelctl ui). It writes only <chief doc stem>.board.json.');
    process.exit(2);
}
const opt = {};
for (let i = 0; i < args.length; i += 2) {
    if (!['--doc', '--workers', '--repo', '--json'].includes(args[i]) || args[i + 1] === undefined) {
        console.error(USAGE);
        process.exit(2);
    }
    opt[args[i].slice(2)] = args[i + 1];
}
if (!opt.doc) {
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
const jsonPath = resolve(opt.json || join(bucket, `${basename(docPath, '.md')}.board.json`));

// ---------------------------------------------------------------- chief doc
const docText = readFileSync(docPath, 'utf8');
const docLines = docText.split('\n');
// A section runs from its heading to the next `## ` heading -- never past it. The
// tick reads `## Live state` by exact heading, so `exact` mirrors that.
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
// The workers: BLOCK, read by tick.sh's own grammar: every `workers:` line
// plus the lines wrapped under it, up to the first blank line, the next `word:`
// field, or a list-marker / `>` / `#` line (a detail bullet may quote a span
// freely). An entry is a backtick span of exactly four non-empty colon fields
// `<label>:<nonce>:<lock-token>:<pid>`, no whitespace, the label all
// WORKER_SESSION_LABEL_CLASS (scripts/lib/worker-identity.sh: letters, digits, `_`, `.`, `-`),
// so a worker doc stem parses too. Only the label and the nonce are kept: the nonce
// picks the worker's doc among docs sharing a label, and is never rendered.
const WORKER_SESSION_LABEL_CLASS = /^[A-Za-z0-9_.-]+$/;
const liveEntries = [];
{
    // The line is `workers:`; the pre-rename `legs:` line is read only while legacy names are on,
    // and `workers:` wins when a doc carries both.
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
// A version name lands inside a JQL string: only a plain release token is accepted.
const versionsDeclared = liveField('versions').split(/[,\s]+/).filter((v) => /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(v));
// The release the release manager rules: the same plain-token rule.
const releaseDeclared = [liveField('release')].find((v) => /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(v)) || '';
const lastGo = liveField('last GO').replace(/`/g, '');

// ---------------------------------------------------------------- worker docs
// A worker's label comes from worker-identity.sh, the ONE derivation the tick uses for
// worker docs and its own workers= (a local regex here is how the two drift). One bash
// call labels every name.
// A lookup that fails, or labels fewer names than it was given, is not an empty
// fleet: it is reported on stderr and the board renders "worker labels unavailable".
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
// A worker's description comes from worker_description (worker-identity.sh): the field, then
// the ticket title, the PR title, the H1, the stem. One bash call describes every doc; a
// failed lookup leaves the descriptions empty and the label alone on its row.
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
// with no --workers, the chief's fleet manifest (<chief doc stem>.fleet.json,
// the file tick.sh --workers-from reads) IS the worker set. It is read through
// fleet-manifest.sh list -- the one validation -- never a second parser here. No manifest
// keeps the Live-state scan below; one that fails validation is reported and falls back.
const manifestPath = join(bucket, `${basename(docPath).replace(/\.md$/, '')}.fleet.json`);
let manifestDocs = null;
if (opt.workers === undefined && existsSync(manifestPath)) {
    try {
        manifestDocs = execFileSync('bash', [join(HERE, 'fleet-manifest.sh'), 'list', manifestPath],
            { encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'ignore'] }).split('\n').filter(Boolean);
    } catch { console.error(`board: warning: fleet manifest unreadable (${manifestPath}); falling back to the Live-state worker scan`); }
}
// --changed folds this in: the tick fingerprint only moves with a lock or tail, so a worker
// added to the manifest before it holds a lock would otherwise read UNCHANGED.
// A digest, not the paths: a fleet of 40 docs would put kilobytes of file names on the page.
const manifestSig = manifestDocs ? createHash('sha256').update(manifestDocs.join(',')).digest('hex').slice(0, 16) : '';
let legFiles;
if (opt.workers !== undefined || manifestDocs) {
    legFiles = (opt.workers !== undefined ? opt.workers.split(/[\s,]+/).filter(Boolean) : manifestDocs).map((f) => resolve(f));
    primeLabels([...liveEntries.map((e) => e.stem), ...legFiles.map((f) => basename(f))]);
} else {
    const docs = readdirSync(bucket).filter((f) => f.endsWith('-RESUME.md'));
    primeLabels([...liveEntries.map((e) => e.stem), ...docs]);
    // One doc per Live-state entry, from the worker's identity: the doc its stem names,
    // else -- among docs sharing the label -- the one holding the entry's nonce,
    // else the newest by mtime (a label alone cannot tell two chiefs' N1 apart).
    const byLabel = new Map();
    for (const e of liveEntries) {
        const label = labelOf(e.stem);
        if (!label || byLabel.has(label)) continue;
        const exact = docs.find((f) => f === `${e.stem}.md` || f === `${e.stem}-RESUME.md`);
        const cands = docs.filter((f) => labelOf(f) === label).map((f) => join(bucket, f));
        // The nonce must stand alone as a token: a longer token that merely starts with it is another worker's.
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
    // A worker's PR comes only from the canonical grammar, anchored at the bullet's own
    // marker: `LIVE — PR <n> open`, `READY <pr> <head>`, `MERGED #<n>`. A FINDING or
    // prose that merely cites a PR (`#1039`, `PR 1039 merged`, a /pull/ URL) owns none.
    for (const b of bullets) {
        const m = /^- (?:\d{1,2}:\d{2}\s+)?(?:LIVE\s*[-–—:]?\s*PR\s*#?(\d{2,})\s+open\b|READY\s+#?(\d{2,})\s+[0-9a-f]{7,}|MERGED\s+#(\d{2,})\b)/.exec(b);
        if (m) pr = Number(m[1] || m[2] || m[3]);
    }
    const last = bullets.length ? bullets[bullets.length - 1] : '';
    legInfo.set(label, { file: f, ticket: ticketOf(f), desc: descOf.get(f) || '', last: last.slice(2), marker: markerOf(last), bullets, pr });
}

// ---------------------------------------------------------------- tick
const tickBin = process.env.BOARD_TICK || join(HERE, 'tick.sh');
const tickArgs = ['--doc', docPath, '--repo', repo, '--emit-fp'];
if (opt.workers !== undefined) tickArgs.push('--workers', opt.workers);
else if (legFiles.length) tickArgs.push('--workers', legFiles.join(' '));
// tick's own DOC/TOKEN/WORKERS env must not leak in: a board render sends no
// heartbeat (no token) and reads exactly the arm passed above.
const tickEnv = { ...process.env };
for (const k of ['DOC', 'TOKEN', 'WORKERS']) delete tickEnv[k];
if (tickEnv.TICK_DEADLINE_SEC === undefined) tickEnv.TICK_DEADLINE_SEC = '30';
tickEnv.TICK_FAST = '1';
const tickTimeoutMs = Number(process.env.BOARD_TICK_TIMEOUT_MS) > 0 ? Number(process.env.BOARD_TICK_TIMEOUT_MS) : 40000;
let tickLine = '';
let fp = '';
const queueLines = [];
try {
    const cmd = tickBin.endsWith('.sh') ? ['bash', [tickBin, ...tickArgs]] : [tickBin, tickArgs];
    const out = execFileSync(cmd[0], cmd[1], { encoding: 'utf8', env: tickEnv, timeout: tickTimeoutMs, killSignal: 'SIGKILL', stdio: ['ignore', 'pipe', 'ignore'] });
    for (const l of out.split('\n')) {
        if (l.startsWith('TICK ') && !tickLine) tickLine = l;
        const m = /^board-fp=([0-9a-f]{16})$/.exec(l);
        if (m) fp = m[1];
        if (/^# queue(-head)?\t/.test(l)) queueLines.push(l.split('\t'));
    }
} catch (e) {
    if (e && e.code === 'ETIMEDOUT') {
        console.error(`board: tick.sh did not finish within ${Math.round(tickTimeoutMs / 1000)}s (stalled); the board was not refreshed`);
        process.exit(3);
    }
    /* degraded: the board still renders, marked tick-unavailable, with no fingerprint */
}
if (!tickLine) fp = '';
const field = {};
for (const m of tickLine.matchAll(/(?:^|\s)([a-z]+)=(\S*)/g)) field[m[1]] = m[2];
const pairs = (v) => new Map((v || '').split(',').map((p) => p.split(':')).filter((p) => /^N\d+[a-z]*$/.test(p[0] || '')).map((p) => [p[0], p.slice(1).join(':')]));
// workers=, or legs= from an older tick.sh.
const locks = pairs(field.workers ?? field.legs);
// usage=, or bank= from an older tick.sh.
const usage = field.usage ?? field.bank;
const tails = pairs(field.tails);
const [fleetLive, fleetCap] = (field.fleet || '').split('/').map(Number);
const fleetOk = Number.isFinite(fleetLive) && Number.isFinite(fleetCap) && fleetCap > 0;
const idle = fleetOk ? Math.max(0, fleetCap - fleetLive) : 0;
const poolValues = /^(\d+)\/(\d+)\/(\d+)\/(\d+)$/.exec(field.pool || '');
const pool = poolValues ? Object.fromEntries(['open', 'in_flight', 'dispositioned', 'undispositioned'].map((k, i) => [k, Number(poolValues[i + 1])])) : null;
const poolSig = pool ? field.pool : '?';
const QUEUE_ROWS = 50;
const queue = (() => {
    const q = { version: '', total: 0, doc: '', pline: '', state: 'unavailable', reason: 'tick', incoming_total: 0, incoming: [] };
    const heads = queueLines.filter((f) => f[0] === '# queue-head');
    const rows = queueLines.filter((f) => f[0] === '# queue');
    if (heads.length !== 1) return heads.length ? { ...q, reason: 'incomplete' } : q;
    const h = heads[0];
    if (h[1] === 'unavailable') return { ...q, reason: redact(h[2] || 'unknown') };
    const kv = Object.fromEntries(h.slice(3).map((x) => [x.slice(0, x.indexOf('=')), x.slice(x.indexOf('=') + 1)]));
    const total = /^\d+$/.test(h[2] || '') ? Number(h[2]) : -1;
    const keys = new Set(rows.map((r) => r[2]));
    if (total !== rows.length || keys.size !== rows.length || rows.some((r, i) => r.length < 6 || r[1] !== String(i + 1))) return { ...q, reason: 'incomplete' };
    const known = kv.owners === 'known';
    const incoming = known ? rows.filter((r) => r[4] === 'incoming') : [];
    return { version: redact(h[1]), total, doc: redact(kv.doc || ''), pline: redact(kv.pline || ''), state: known ? 'ok' : 'unknown', reason: '',
        incoming_total: incoming.length, incoming: incoming.slice(0, QUEUE_ROWS).map((r) => ({ n: Number(r[1]), key: r[2], priority: redact(r[3]), title: redact(r[5]) })) };
})();
const queueSig = createHash('sha256').update(JSON.stringify([queue.state, queue.reason, queue.version, queue.total, queue.doc, queue.incoming_total, queue.incoming])).digest('hex').slice(0, 16);

// ---------------------------------------------------------------- gh
// A chief always runs in himmel; the checkout it is FOR is recorded on the
// doc's project line (chief.sh writes it, `none — ...` for himmel itself).
// Its PRs are the ones the board shows, so gh asks that checkout. A recorded
// path that is gone reads `gh unavailable`, never himmel's PRs. tick.sh reads
// the same line for prs=, so the board fingerprint stays in step.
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
// ---------------------------------------------------------------- releases
// One Jira CLI `list` per declared version, by the PRIMARY checkout's absolute path
// (a worktree has no dist/). BOARD_JIRA overrides it (test seam, mirrors BOARD_TICK).
// Any failure -- missing CLI, non-zero exit, timeout, unparseable output -- is that
// version's `unavailable`; the render never fails on it.
const primaryRoot = () => {
    try {
        const common = gitClean(['-C', HERE, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
            { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
        if (common) return dirname(common);
    } catch { /* fall through to the tree this script sits in */ }
    return resolve(HERE, '..', '..', '..');
};
const JIRA_CLI = process.env.BOARD_JIRA || (versionsDeclared.length || releaseDeclared ?join(primaryRoot(), 'scripts', 'jira', 'dist', 'index.js') : '');
// the workers' Jira ladder, in the order a Release panel shows it.
const WORKER_SESSION_STATUSES = ['To Do', 'In Progress', 'In Review', 'IN CI', 'Done'];
const DONE_STATUS = /^(done|resolved|in public)$/i;
// Closed and won't do are out of every count, as the tracker has it.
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
    // `list --labels` rows: key, type, status, title, labels (tab-separated).
    // The CLI prints only ticket rows, so any other non-blank line means a garbled answer.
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
// The release manager's state: ONE `release state <R> --json` call, the engine's own
// counts. Exit 3 is the CLI's not-OK status and still prints the state; any other
// failure reads unavailable.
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
// A separate fingerprint (as the census one is): tick.sh never sees these counts.
const releaseSig = releases.map((r) => (r.unavailable ? `${r.version}=unavailable`
    : `${r.version}=${r.done}/${r.total}/${r.open}/${r.residual}:${WORKER_SESSION_STATUSES.map((st) => r.byStatus[st]).join('/')}:${r.blockers.map((b) => `${b.key}@${b.status}@${redact(b.title)}`).join('+')}`))
    .concat(rmState ? [`rm:${rmState.unavailable ? 'unavailable' : JSON.stringify([rmState.status, rmState.burndown, rmState.leaks, rmState.trend])}`] : []).join(',');
const ciOf = (pr) => {
    const rollup = (pr && pr.statusCheckRollup) || [];
    // No checks reported yet is not a green build: it reads pending.
    if (!rollup.length) return 'pending';
    // A rollup mixes CheckRuns (status + conclusion) and StatusContexts (state only).
    const verdict = (c) => c.conclusion || c.state || '';
    if (rollup.some((c) => ['FAILURE', 'ERROR', 'TIMED_OUT', 'CANCELLED', 'STARTUP_FAILURE'].includes(verdict(c)))) return 'failing';
    if (rollup.some((c) => (c.status ? c.status !== 'COMPLETED' : false) || ['', 'PENDING', 'EXPECTED'].includes(verdict(c)))) return 'pending';
    return 'green';
};
const openByNum = new Map((openPrs || []).map((p) => [p.number, p]));
// Merge state is asked of each PR a worker names (`gh pr view`), not read off the
// 24 h merged panel: a worker whose PR merged yesterday must still read MERGED.
const mergedNums = new Set((mergedPrs || []).map((p) => p.number));
const mergedAtByNum = new Map((mergedPrs || []).map((p) => [p.number, Date.parse(p.mergedAt)]).filter(([, t]) => Number.isFinite(t)));
for (const n of new Set([...legInfo.values()].map((i) => i.pr).filter(Boolean))) {
    if (openByNum.has(n) || mergedNums.has(n)) continue;
    const v = ghJson(['pr', 'view', String(n), '--json', 'state']);
    if (v && v.state === 'MERGED') mergedNums.add(n);
}

// ---------------------------------------------------------------- phases
const labels = [...new Set([...liveLabels, ...locks.keys(), ...tails.keys(), ...legInfo.keys()])]
    .sort((a, b) => parseInt(a.slice(1), 10) - parseInt(b.slice(1), 10) || a.localeCompare(b));
const workers = labels.map((label) => {
    const info = legInfo.get(label) || { ticket: '', last: '', pr: null };
    // tick marks a READY past the GO-hold `READY!stale`; the board's phase is READY either way.
    const tail = (tails.get(label) || '').replace(/!stale$/, '');
    const lock = locks.get(label) || '';
    // A judge's label is its doc stem, which tick's tails= never carries: with no tail,
    // the doc's own last marker says whether it finished (WRAPPED, or a judge's VERDICT).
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

// ------------------------------------------------- WRAPPED window still open
// Ask 3: tick.sh's procs= counts only HELD (FRESH/STALE) workers,
// so a worker whose lock/tail already reads WRAPPED (the normal end of a worker) can
// still own a live claude window nobody is watching -- invisible to tick.sh.
// This reads the SAME process census tick.sh's procs= builds from
// (claude-sessions.sh's claude_sessions()) and the SAME candidate-name
// derivation (worker-identity.sh's worker_identity(), not worker_label() -- a label
// alone cannot be matched against a census row), independently of tick.sh, so
// tick.sh itself is never touched. BOARD_SESSIONS overrides the sourced file
// (test seam, mirrors BOARD_TICK/BOARD_LEGID); its absence from the census (or
// the census itself being unavailable) is never treated as "still open".
const SESSIONS_BIN = process.env.BOARD_SESSIONS || join(HERE, '..', '..', 'lanes', 'lib', 'claude-sessions.sh');
let censusNames = null; // null = census unavailable -- never read as "nothing is running"
try {
    const out = execFileSync('bash', ['-c', 'source "$1" || exit 1; claude_sessions', 'bash', SESSIONS_BIN],
        { encoding: 'utf8', timeout: 30000, stdio: ['ignore', 'pipe', 'ignore'] });
    censusNames = new Set(out.split('\n').filter((l) => l && !l.startsWith('#')).map((l) => l.split('\t')[1]).filter(Boolean));
} catch { censusNames = null; }
// The pre-close checks a hand-close needs: close-wrapped-worker.sh --check signals nothing,
// exits 0 when safe, and otherwise names what is still running. A check that cannot run
// reads as unknown, never as safe.
const CLOSE_CHECK = process.env.BOARD_CLOSE_CHECK || join(HERE, 'close-wrapped-worker.sh');
// One board render waits at most CLOSE_BUDGET_MS in all, so several slow checks cannot stall it.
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
// This census runs after tick's --emit-fp is already captured, so a window
// closing/reopening on an otherwise-unchanged tick fingerprint is invisible to
// board-fp; --changed folds this signature in separately (below) rather than
// asking tick.sh to account for a read it never performs.
const censusSig = workers.filter((l) => l.phase === 'WRAPPED, window still open').map((l) => l.label).sort().join(',');
// tick keeps CI colour and fleet capacity out of board-fp on purpose (they
// move without a chief act), but the page shows them, so --changed must see them too.
// board.mjs is the only reader that knows what it rendered; tick.sh stays untouched.
const ciFleetSig = [fleetOk ? `${fleetLive}/${fleetCap}` : '', ...(openPrs || []).map((p) => `#${p.number}=${ciOf(p)}`), ...workers.filter((l) => l.ci).map((l) => `${l.label}=${l.ci}`)].join(',');

// ---------------------------------------------------------------- render
const now = new Date();
const stamp = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')} ${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`;
const consoleName = basename(docPath, '.md');

const doneLegs = workers.filter((l) => l.phase === 'WRAPPED' || l.phase === 'MERGED');
const liveLegs = workers.filter((l) => l.phase !== 'WRAPPED' && l.phase !== 'MERGED');

const trend = { cost: null, exploration: null, failures: null };

// Cost today: one line from the worker cost ledger close-wrapped-worker.sh
// appends to (WORKER_SESSION_COST_LEDGER, else $HANDOVER_DIR/.ledger/leg-cost.jsonl). An absent
// or unreadable ledger, or no usable row dated today, renders nothing and never fails
// the render. Not part of the fingerprint: --changed does not move on a new ledger row.
(() => {
    try {
        const ledger = process.env.WORKER_SESSION_COST_LEDGER
            || (process.env.HANDOVER_DIR ? join(process.env.HANDOVER_DIR, '.ledger', 'leg-cost.jsonl') : '');
        if (!ledger) return;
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
        if (!n) return;
        const median = (a) => { const s = [...a].sort((x, y) => x - y); const m = s.length >> 1; return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2; };
        trend.cost = { unit: 'cost-eq', sessions: n, total, median_by_class: Object.fromEntries(Object.keys(byClass).sort().map((c) => [redact(c), median(byClass[c])])) };
    } catch {}
})();

// Exploration cost: the weighted tokens each session spent before its first
// edit or commit, read from the digest markers worker_ledger.py leaves in
// WORKER_SESSION_DIGEST_STATE_DIR (else ~/.himmel/state/leg-digest) -- the digest's own `exploration`
// field, not tick data. Sessions that started in the last BOARD_EXPLORATION_HOURS (24) and
// were cut by an edit or commit: fleet median, worst 10, and a FLAG on any session over
// WORKER_SESSION_EXPLORATION_FLAG_TOKENS (100000). No such session, or an unreadable dir, renders
// nothing and never fails the render; not part of the fingerprint.
(() => {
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
            rows.push({ id: name.slice(0, 8), model: typeof r.model === 'string' ? r.model : '?', tokens: x.tokens });
        }
        if (!rows.length) return;
        rows.sort((a, b) => b.tokens - a.tokens);
        const asc = rows.map((r) => r.tokens).reverse(), m = asc.length >> 1;
        const median = asc.length % 2 ? asc[m] : (asc[m - 1] + asc[m]) / 2;
        const over = rows.filter((r) => r.tokens > flagAt).length;
        trend.exploration = { window_h: hours > 0 ? hours : 24, flag_tokens: flagAt, sessions: rows.length, median_tokens: median, over_flag: over,
            worst: rows.slice(0, 10).map((r) => ({ session: redact(r.id), model: redact(r.model), tokens: r.tokens })) };
    } catch {}
})();

// Failure classes this shift: the worker-failures
// ledger (HIMMEL_WORKER_SESSION_FAILURES_LEDGER, the seam worker_ledger.py writes through) since
// the chief lock's `started`, grouped by class -- distinct workers, events (sum of
// count), recovered share, and the failure router's latest decision for the class
// from its log (HIMMEL_FAILURE_ROUTES_LOG; "signal" until P5 routes one). At most 10
// rows, by workers then events. A line under the table counts the memory inbox's `- `
// lines (<bucket>/failure-loop/memory-inbox.md). No lock start or an unreadable
// ledger reads "worker failures unavailable"; never fatal; not part of the fingerprint.
(() => {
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
        if (!start) return;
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
        trend.failures = { since: start, memory_inbox: inbox, classes: [] };
        if (!sorted.length) return;
        const toolHealth = readToolHealth(process.env, new URLSearchParams({ since: start }));
        const rates = toolHealth.class_rates || {}, counts = toolHealth.class_counts || {};
        const rateOf = (cls, c) => (typeof rates[cls] === 'number' && counts[cls] === c.events ? rates[cls] : null);
        trend.failures.classes = sorted.map(([cls, c]) => ({ class: redact(cls), sessions: c.workers.size, events: c.events, rate: rateOf(cls, c),
            recovered: c.known ? c.rec / c.known : null, route: redact(route(cls)) }));
    } catch {}
})();

// Red main: merges on this checkout's main over the last 30 days whose body names a
// red main, from the checkout's own scripts/insights/self-review.sh (its red-main:
// line). A checkout without it renders no panel; a failed run reads "red-main count
// unavailable" and a null count. Never fatal; not part of the fingerprint.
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
// CR loop, last 7 days: rounds per merged PR (distinct ledger `score` heads per merged
// branch), preflight adoption and hits per PR (`preflight` rows' `hits[]`; n/a until the pre-round pass writes them),
// residuals per merged PR as the CR_BEFORE baseline counted them (distinct ledger `deferred_to` keys on merged
// branches, created in the window, over merged PRs; the residual-labelled part is `labelled_share`),
// residual inflow/outflow from the Jira mirror, each version's residual slots against the
// soft cap (a warning colour, never a refusal), open restructure tickets, cadence staleness
// (days since the newest cr-tune/proposals-*.md and since the newest restructure-class ticket
// created or updated, stale past CR_CADENCE_STALE_DAYS; CR_TUNE_DIR is the proposals seam),
// and the plan's "before" row. CR_LEDGER and BOARD_MIRROR are the seams. Anything unreadable is n/a (null),
// never a failure; not part of the fingerprint. The mirror's `updated` is no proxy for Done.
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
(() => {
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
    } catch { /* no proposals dir: never run, stale */ }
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
            // an amend row can carry an empty branch; its finding row names the branch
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
    } catch { /* no readable ledger: rounds and preflight stay n/a */ }
    try {
        const dir = boardMirrorDir();
        const released = new Set();
        try {
            for (const l of readFileSync(join(dirname(dir), `${basename(dir)}.versions.tsv`), 'utf8').split('\n')) {
                const f = l.split('\t');
                if (f[1] === 'true') released.add(f[0]);
            }
        } catch { /* no version list: every version with residual slots shows */ }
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
    } catch { /* no readable mirror: residual fields stay n/a */ }
})();
const capSig = (trend.cr_loop.versions || []).filter((v) => v.over).map((v) => `${v.version}=${v.slots}`).join(',');

// ICE-parked follow-ups: HIMMEL keys cited as follow-ups in the last 14 days of comments
// that now live in the icebox, from ice-followups.sh over the Jira mirror (BOARD_MIRROR is
// the seam; local files only, no network).
trend.ice_followups = { count: null, keys: [] };
(() => {
    try {
        const dir = boardMirrorDir();
        const lines = execFileSync('bash', [join(HERE, 'ice-followups.sh'), dir],
            { encoding: 'utf8', timeout: 15000, stdio: ['ignore', 'pipe', 'ignore'] }).split('\n').filter(Boolean);
        const m = /^ice-followups=(\d+)$/.exec(lines[0] || '');
        if (!m) return;
        trend.ice_followups = { count: Number(m[1]), keys: lines.slice(1).filter((k) => /^HIMMEL-\d+$/.test(k)) };
    } catch {}
})();

// Classes overdue for escalation: the PROPOSE lines of `known-findings.sh --ladder`, read
// as printed -- the ladder is never recomputed here. A `retire` proposal is not an escalation
// and is left out. BOARD_KNOWN_FINDINGS overrides the script (test seam).
const KNOWN_FINDINGS_BIN = process.env.BOARD_KNOWN_FINDINGS || join(HERE, '..', '..', 'cr', 'known-findings.sh');
trend.overdue_classes = [];
(() => {
    try {
        const out = execFileSync('bash', [KNOWN_FINDINGS_BIN, '--ladder'], { encoding: 'utf8', timeout: 60000, stdio: ['ignore', 'pipe', 'ignore'] });
        for (const l of out.split('\n')) {
            const m = /^\s*PROPOSE \[([^\]]+)\] (.*?)\s*$/.exec(l.replace(/\r$/, ''));
            if (m && !/^retire\b/.test(m[2])) trend.overdue_classes.push({ id: m[1], proposal: m[2] });
        }
    } catch { trend.overdue_classes = []; }
})();

// ---------------------------------------------------------------- board model
// himmel.board/1: the reads above as data, for the Fleet page to render. Fields are
// only ever added within /1; a rename or removal bumps the schema. Times are ISO with
// the local offset, or null. Every bullet passes redact(): no nonce, no lock token.
const p2 = (n) => String(n).padStart(2, '0');
const isoOf = (ms) => {
    if (!Number.isFinite(ms)) return null;
    const d = new Date(ms), o = -d.getTimezoneOffset();
    return `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())}T${p2(d.getHours())}:${p2(d.getMinutes())}${o < 0 ? '-' : '+'}${p2(Math.floor(Math.abs(o) / 60))}:${p2(Math.abs(o) % 60)}`;
};
// A bullet's first HH:MM on its doc's date (the stem's YYYY-MM-DD, else fallbackMs's day);
// a time earlier than the bullet before it rolled past midnight.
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
// GitHub blob/PR links from a checkout's origin remote; anything else reads null.
const githubOf = (dir) => {
    try {
        const url = gitClean(['-C', dir, 'remote', 'get-url', 'origin'], { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
        const m = /github\.com[:/]([^/\s]+)\/([^/\s]+?)(?:\.git)?$/.exec(url);
        if (!m) return null;
        const top = gitClean(['-C', dir, 'rev-parse', '--show-toplevel'], { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
        return { base: `https://github.com/${m[1]}/${m[2]}`, top };
    } catch { return null; }
};
const bucketGh = githubOf(bucket);
const prGh = githubOf(prRepo);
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

// Session transcripts: one jsonl per session under BOARD_TRANSCRIPTS (else this checkout's
// ~/.claude/projects dir); line 1 names the session (custom-title = a chief doc stem).
// Only files touched in the last 48 h are opened. A message is counted once by id, in
// Opus-eq: input + cache_read x0.1 + cache_write x2 + output x5. Unreadable reads empty.
const txByTitle = new Map();
try {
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
        } catch { /* not a titled transcript */ }
    }
} catch { /* no transcript dir: no console cost, no succession row */ }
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
// The succession into this chief as a tool-eval row: the predecessor is the one the
// live workers' `SUCCESSION accepted: <this chief> replaces <pred>` bullets name. The window
// runs from this session's first message to its first `LIVE` Results bullet (the
// `<code> LIVE sent to <pred>` line), for both sessions.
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

// The legend keys every colour the UI draws; colours are theme token names (--acc, --ok, ...).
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

// One recommended action per report card, derived from the data above; the UI only renders it.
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
    queue,
    bank: bankOut,
    ci: openPrs === null ? null : ciOut,
    red_main: redMain,
    milestones,
    needs_you: needsYou,
    legs: legsOut,
    trends: { leg_time: { unit: 'min', today: legTimeToday }, cost: trend.cost, console_cost: consoleCost, exploration: trend.exploration, failures: trend.failures, cr_loop: trend.cr_loop, ice_followups: trend.ice_followups, overdue_classes: trend.overdue_classes, tools: succession },
    legend,
    cards,
    // What tick.sh's board= and --changed compare, kept in the board file itself: board_fp is
    // tick's fingerprint (null when tick was unavailable); the rest are the signatures of what the
    // page shows that the fingerprint leaves out. Every value is a string, '' when there is none.
    freshness: { board_fp: fp || null, pool: poolSig, queue: queueSig, census: censusSig, ci_fleet: ciFleetSig, versions: releaseSig, manifest: manifestSig, cap: capSig },
};

// Ask 1: --changed reads the PREVIOUS render's freshness out of the board file
// before overwriting it, so a chief can call this after every Live-state
// mutation and know from one line whether the render moved. No previous file, or one
// without a freshness object, is a change.
let prevFresh = null;
if (changedFlag && existsSync(jsonPath)) {
    try { prevFresh = JSON.parse(readFileSync(jsonPath, 'utf8')).freshness || null; } catch { prevFresh = null; } // swallow-ok: an unreadable previous board is a change
}
const moved = !prevFresh || Object.entries(boardModel.freshness).some(([k, v]) => (v ?? '') !== (prevFresh[k] ?? ''));
{
    const jsonTmp = `${jsonPath}.tmp${process.pid}`;
    writeFileSync(jsonTmp, `${JSON.stringify(boardModel, null, 1)}\n`);
    renameSync(jsonTmp, jsonPath);
}
console.log(changedFlag ? `${moved ? 'CHANGED' : 'UNCHANGED'} ${jsonPath}` : jsonPath);
