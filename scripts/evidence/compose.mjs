#!/usr/bin/env node
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFileSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir, userInfo } from 'node:os';
import { dirname, join, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const HEX40 = /^[0-9a-f]{40}$/;
const HEX64 = /^[0-9a-f]{64}$/;
const HEX32 = /^[0-9a-f]{32}$/;
const BOAT_VALS = ['--ticket', '--pr', '--slug', '--base', '--head', '--main', '--number', '--data-sha'];
const PLACES = ['boat', 'instabox'];
const PUBLISHED = { boat: ['sandbox', 'command', 'started_at', 'finished_at'], instabox: ['sandbox_sha256', 'command_sha256', 'started_at', 'finished_at'] };
const SLUG = /^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/;
const TICKET = /^[A-Z][A-Z0-9]*-[0-9]+$/;
const VERSION = /^[0-9]+\.[0-9]+\.[0-9]+$/;
const FRAME = /^[0-9]{5}\.txt$/;
const SIZE = /^([1-9][0-9]*)x([1-9][0-9]*)$/;
const DEFAULT_PIN = 'refs/remotes/origin/main';
const TOOLCHAIN_SET = [
    'scripts/evidence/record.sh', 'scripts/evidence/render.mjs', 'scripts/evidence/secret-scan.mjs', 'scripts/evidence/gate.sh',
    'scripts/evidence/compose.mjs', 'scripts/evidence/publish.sh', 'scripts/evidence/prove.sh',
    'scripts/handover/chief-kit/redact.mjs', 'scripts/handover/chief-kit/bucket-gitleaks.sh', 'scripts/guardrails/leak-classes.sh',
    'scripts/lib/session-lane.sh', 'scripts/lib/himmel-tmp.sh', '.gitleaks.toml',
];
const RECORD_ONLY_SET = ['scripts/evidence/opened-trace.py', 'scripts/evidence/mutate-resolve.awk'];
const DARWIN_ONLY_SET = ['scripts/evidence/pty-record.py', 'scripts/evidence/macos-sandbox.sb'];
const TOOL_PINS = 'scripts/vm/ci-runner/check25-tools.sh';
const ASSET_NAMES = ['before-screenshot.png', 'before-recording.mp4', 'before-transcript.txt', 'after-screenshot.png', 'after-recording.mp4', 'after-transcript.txt', 'driver.sh', 'before-after.mp4'];
const SIDE_FILES = ['screenshot.png', 'recording.mp4', 'transcript.txt'];

const HELP = `usage:
  compose.mjs build  --ticket <KEY> --pr <N> --slug <owner/name> --base <40 hex> --head <40 hex> --before <dir> --after <dir> [--out <bundle>] [--allow-unsandboxed] [--pin-ref <ref>] [--mutant <dir>] [--boat-record <boat.json>]
  compose.mjs verify <bundle> [--test-mode] [--pin-ref <ref>]
  compose.mjs boat-command <record> [--pin] [--script] [--place boat|instabox]
  compose.mjs boat-check   <record> [--pin] --boat-record <boat.json> --dir <folder of the sides> [--place boat|instabox]
      <record> is --ticket, --pr, --slug, --base, --head, --main <40 hex>, --number <32 hex>, --data-sha <64 hex>

verify options:
  --test-mode        accept test-stamped bundles; required for --pin-ref
  --pin-ref <ref>    toolchain pin to check against instead of ${DEFAULT_PIN} (needs --test-mode)
`;

class Refusal extends Error {
    constructor(text, code = 1) { super(text); this.code = code; }
}
const refuse = (text, code = 1) => { throw new Refusal(text, code); };
const sha256 = (b) => createHash('sha256').update(b).digest('hex');
const blobId = (b) => createHash('sha1').update(`blob ${b.length}\0`).update(b).digest('hex');
const git = (root, args) => execFileSync('git', ['-C', root, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const sameSet = (a, b) => a.length === b.length && a.every((x, i) => x === b[i]);
const overlaps = (a, b) => a === b || a.startsWith(b + sep) || b.startsWith(a + sep);

function usage(text) {
    process.stderr.write(`${text ? `${text}\n` : ''}${HELP}`);
    process.exit(2);
}

function parseArgs(argv, spec) {
    const out = {};
    const pos = [];
    for (let i = 0; i < argv.length; i++) {
        const a = argv[i];
        if (a === '--help' || a === '-h') { process.stdout.write(HELP); process.exit(0); }
        if (spec.bool.includes(a)) { out[a] = true; continue; }
        if (spec.val.includes(a)) {
            if (i + 1 >= argv.length) usage(`${a} needs a value`);
            out[a] = argv[++i];
            continue;
        }
        if (a.startsWith('-')) usage(`unknown option ${a}`);
        pos.push(a);
    }
    return { opt: out, pos };
}

function pinCheck(pinRef) {
    let root;
    try { root = git(HERE, ['rev-parse', '--show-toplevel']); } catch { refuse('toolchain-not-main scripts/evidence/compose.mjs', 2); }
    const pin = pinRef || DEFAULT_PIN;
    let pinCommit;
    try { pinCommit = git(root, ['rev-parse', `${pin}^{commit}`]); } catch { refuse(`toolchain-not-main ${pin}`, 2); }
    for (const p of TOOLCHAIN_SET) {
        const here = existsSync(join(root, p));
        let blob = '';
        try { blob = git(root, ['rev-parse', '-q', '--verify', `${pinCommit}:${p}`]); } catch { blob = ''; }
        if (!here && !blob) continue;
        if (!here || !blob) refuse(`toolchain-not-main ${p}`, 2);
        let mine = '';
        try { mine = git(root, ['hash-object', '--no-filters', '--', join(root, p)]); } catch { mine = ''; }
        if (mine !== blob) refuse(`toolchain-not-main ${p}`, 2);
    }
    return { root, pinCommit, toolchain: pinRef && pinRef !== DEFAULT_PIN ? 'test' : `main@${pinCommit}` };
}

function sameRecorder(root, commit, tip, darwin) {
    const blobAt = (c, p) => { try { return git(root, ['rev-parse', '-q', '--verify', `${c}:${p}`]); } catch { return ''; } };
    try { git(root, ['merge-base', '--is-ancestor', commit, tip]); } catch { return false; }
    return [...TOOLCHAIN_SET, ...RECORD_ONLY_SET, ...(darwin ? DARWIN_ONLY_SET : [])].every((p) => blobAt(commit, p) === blobAt(tip, p));
}

function stampRefusal(m, testMode) {
    const { before, after } = m.sides;
    for (const k of ['sandbox', 'toolchain', 'test']) {
        if (m[k] !== before[k] || m[k] !== after[k]) return 'stamp-mismatch';
    }
    if (m.sandbox !== 'bwrap' && !(testMode && m.test === true)) return 'unsandboxed';
    if (!testMode && !/^main@[0-9a-f]{40}$/.test(m.toolchain)) return 'toolchain-test';
    if (!testMode && m.test !== false) return 'test-bundle';
    return null;
}

function readJson(path) {
    try { return JSON.parse(readFileSync(path, 'utf8')); } catch { return null; }
}

function sideJsonShape(s) {
    return isObj(s) && s.schema === 1 && typeof s.mode === 'string' && typeof s.side === 'string' && typeof s.recorded_at === 'string'
        && HEX40.test(s.ref ?? '') && typeof s.driver_path === 'string' && HEX40.test(s.driver_blob ?? '')
        && Array.isArray(s.not_shown) && s.not_shown.every((x) => typeof x === 'string')
        && Number.isInteger(s.exit) && typeof s.claim === 'string' && Number.isInteger(s.duration_ms) && s.duration_ms >= 0
        && typeof s.size === 'string' && SIZE.test(s.size) && ['bwrap', 'none'].includes(s.sandbox)
        && typeof s.toolchain === 'string' && /^(test|main@[0-9a-f]{40})$/.test(s.toolchain) && typeof s.test === 'boolean'
        && isObj(s.text_hashes) && HEX64.test(s.text_hashes['final.txt'] ?? '') && isObj(s.text_hashes.frames)
        && Object.entries(s.text_hashes.frames).every(([k, v]) => FRAME.test(k) && HEX64.test(v))
        && isObj(s.files) && rentShape(s);
}

function rentShape(s) {
    if (s.recorded_on === undefined && s.pr_data_sha256 === undefined && s.boat_number === undefined) return true;
    if (typeof s.pr_data_sha256 !== 'string' || !HEX64.test(s.pr_data_sha256)) return false;
    if (PLACES.includes(s.recorded_on)) return typeof s.boat_number === 'string' && HEX32.test(s.boat_number);
    return s.recorded_on === 'google' && s.boat_number === undefined;
}

const RENTED = { google: 'on a rented Google machine, ', boat: 'on a rented Boat machine, ', instabox: 'on a rented InstaBox machine, ' };

const driverPath = (ticket) => {
    const [project, number] = ticket.split('-');
    return `scripts/evidence/drivers/${project.toLowerCase()}/${number}.sh`;
};

function mutateLine(driver) {
    for (const line of driver.split('\n')) {
        if (!line.startsWith('#')) break;
        const m = /^# mutate:(.*)$/.exec(line);
        if (m) return m[1].replace(/^[ \t]+|[ \t\r]+$/g, '');
    }
    return '';
}

function toolPins(root, main) {
    let text;
    try { text = git(root, ['show', `${main}:${TOOL_PINS}`]); } catch { refuse('tool-pin-unreadable'); }
    const pin = (key, form) => {
        const found = [...text.matchAll(new RegExp(`^${key}=(.*)$`, 'gm'))];
        if (found.length !== 1 || !form.test(found[0][1])) refuse(`tool-pin-unreadable ${key}`);
        return found[0][1];
    };
    return { node: pin('NODE_VERSION', VERSION), nodeSha: pin('NODE_SHA256', HEX64), bun: pin('BUN_VERSION', VERSION), bunSha: pin('BUN_SHA256', HEX64) };
}

function boatCommand(r, pins) {
    const pin = r.pin ? ` --pin-ref ${r.main}` : '';
    const place = r.place === 'instabox' ? ' --place instabox' : '';
    const side = (name, ref) => `run ${name} --mode pr --side ${name} --ref ${ref} --pr ${r.pr} --slug ${r.slug} --pr-data ../in/pr.json --boat-number ${r.number}${place}${pin}`;
    return [
        `: himmel-record ${r.number} ${r.base} ${r.head} ${r.main} ${r.dataSha}`,
        `cd himmel-rec/repo || exit 1`,
        `[ "$(git rev-parse HEAD)" = ${r.main} ] && [ "$(git rev-parse refs/remotes/origin/main)" = ${r.main} ] || exit 1`,
        `[ "$(sha256sum < ../in/pr.json | cut -c1-64)" = ${r.dataSha} ] || exit 1`,
        `t=$(cd ../tool && pwd) || exit 1`,
        `no() { echo "EVIDENCE-REFUSED $*" >&2; exit 2; }`,
        `get() {`,
        `curl -fsSL -o "$t/$1" "$2" || no tool-download $1`,
        `[ "$(sha256sum < "$t/$1" | cut -c1-64)" = $3 ] || no tool-checksum $1`,
        `python3 -I -m $4 -e "$t/$1" "$t/x" >&2 && install -Dm755 "$t/x/$5/$1" "$t/bin/$1" || no tool-unpack $1`,
        `}`,
        `PATH=$t/bin:$PATH`,
        `get node https://nodejs.org/dist/v${pins.node}/node-v${pins.node}-linux-x64.tar.xz ${pins.nodeSha} tarfile node-v${pins.node}-linux-x64/bin`,
        `[ "$(node --version)" = v${pins.node} ] || no tool-version node`,
        `sudo install -m755 "$t/bin/node" /usr/local/bin/node || no tool-install node`,
        `get bun https://github.com/oven-sh/bun/releases/download/bun-v${pins.bun}/bun-linux-x64.zip ${pins.bunSha} zipfile bun-linux-x64`,
        `[ "$(bun --version)" = ${pins.bun} ] || no tool-version bun`,
        `run() { n=$1; shift; bash scripts/evidence/record.sh --ticket ${r.ticket} --driver-ref ${r.head} --out ../out/$n "$@" >&2 </dev/null; rc=$?; echo "$n $rc $(sha256sum < ../out/$n/side.json | cut -c1-64)"; [ $rc = 0 ] || exit 1; }`,
        side('before', r.base),
        side('after', r.head),
        `git show ${r.head}:${driverPath(r.ticket)} > ../driver.sh || exit 1`,
        `h=$(bash scripts/evidence/record.sh --print-header ../driver.sh) || exit 1`,
        `m=$(printf '%s\\n' "$h" | sed -n 's/^mutate\\t//p' | head -n 1)`,
        `[ -z "$m" ] || run mutant --mode verify --side mutant --ref ${r.head} --base ${r.base} --mutate "$m" --expect fails${pin}`,
    ].join('\n');
}

function boatStored(script, place) {
    return `${place === 'instabox' ? "'bash'" : 'bash'} -c '${script.replaceAll("'", "'\\''")}'`;
}

function boatArgs(opt) {
    const forms = { '--ticket': TICKET, '--pr': /^[1-9][0-9]*$/, '--slug': SLUG, '--base': HEX40, '--head': HEX40, '--main': HEX40, '--number': HEX32, '--data-sha': HEX64 };
    for (const [k, re] of Object.entries(forms)) if (!re.test(opt[k] ?? '')) usage(`${k} is missing or malformed`);
    const place = opt['--place'] ?? 'boat';
    if (!PLACES.includes(place)) usage('--place is boat or instabox');
    return { place, ticket: opt['--ticket'], pr: opt['--pr'], slug: opt['--slug'], base: opt['--base'], head: opt['--head'], main: opt['--main'], number: opt['--number'], dataSha: opt['--data-sha'], pin: opt['--pin'] === true };
}

function serviceRecord(r, command, place) {
    const unproven = () => refuse('boat-unproven');
    const insta = place === 'instabox';
    const box = insta ? r?.sandbox?.id : r?.sandbox?.sandbox?.id;
    const entry = Array.isArray(r?.history?.commands) ? r.history.commands.find((c) => c?.command === command) : undefined;
    if (typeof box !== 'string' || !entry || (insta ? entry.machineId : entry.sandboxId) !== box) unproven();
    if (entry.status !== 'exited' || entry.exitCode !== 0 || entry.outputTruncated !== false) unproven();
    const [id, startedAt, finishedAt] = insta ? [entry.id, entry.startedAt, entry.endedAt] : [entry.commandId, entry.startedAt, entry.finishedAt];
    if (![id, startedAt, finishedAt].every((v) => typeof v === 'string' && v !== '')) unproven();
    const o = r.output;
    if (insta) {
        const t = r.sandbox.template;
        if (entry.truncated !== false || entry.timedOut !== false) unproven();
        if (![t?.id, t?.version].every((v) => typeof v === 'string' && v !== '')) unproven();
        if (o?.id !== id || o.command !== command || typeof o.stdout !== 'string' || Buffer.byteLength(o.stdout) !== entry.stdoutBytes) unproven();
        return { ran: { sandbox_sha256: sha256(box), command_sha256: sha256(id), started_at: startedAt, finished_at: finishedAt, template: { id: t.id, version: t.version } }, data: o.stdout };
    }
    if (o?.commandId !== id || o.done !== true || typeof o.data !== 'string') unproven();
    if (o.offset !== 0 || o.size !== Buffer.byteLength(o.data) || o.nextOffset !== o.size) unproven();
    return { ran: { sandbox: box, command: id, started_at: startedAt, finished_at: finishedAt }, data: o.data };
}

function boatProof(file, command, place, sidecars) {
    const unproven = () => refuse('boat-unproven');
    const { ran, data } = serviceRecord(readJson(file), command, place);
    const lines = data.split('\n');
    if (lines.some((l) => l.startsWith('mutant ')) && !sidecars.some(([name]) => name === 'mutant')) unproven();
    for (const [name, dir] of sidecars) {
        let bytes;
        try { bytes = readFileSync(join(dir, 'side.json')); } catch { unproven(); }
        if (!lines.includes(`${name} 0 ${sha256(bytes)}`)) unproven();
    }
    return ran;
}

function boatScript(opt) {
    const r = boatArgs(opt);
    return boatCommand(r, toolPins(git(HERE, ['rev-parse', '--show-toplevel']), r.main));
}

function printBoatCommand(argv) {
    const { opt } = parseArgs(argv, { val: [...BOAT_VALS, '--place'], bool: ['--pin', '--script'] });
    const script = boatScript(opt);
    process.stdout.write(opt['--script'] ? script : boatStored(script, opt['--place']));
    return 0;
}

function boatCheck(argv) {
    const { opt } = parseArgs(argv, { val: [...BOAT_VALS, '--place', '--boat-record', '--dir'], bool: ['--pin'] });
    if (!opt['--boat-record'] || !opt['--dir']) usage('--boat-record and --dir are required');
    const names = ['before', 'after', ...(existsSync(join(opt['--dir'], 'mutant')) ? ['mutant'] : [])];
    boatProof(opt['--boat-record'], boatStored(boatScript(opt), opt['--place']), opt['--place'] ?? 'boat', names.map((n) => [n, join(opt['--dir'], n)]));
    for (const name of names) {
        const dir = join(opt['--dir'], name);
        const s = readJson(join(dir, 'side.json'));
        if (!isObj(s?.files) || !isObj(s.text_hashes?.frames)) refuse('boat-unproven');
        if (name !== 'mutant' && SIDE_FILES.some((f) => s.files[f] === null)) refuse('boat-unproven');
        readSideBytes(dir, s, name);
    }
    return 0;
}

function readSide(dir, name) {
    const s = readJson(join(dir, 'side.json'));
    if (!sideJsonShape(s)) refuse(`side-shape ${name}`);
    if (s.mode !== 'pr') refuse(`mode-mismatch ${name}`);
    if (s.side !== name) refuse(`side-shape ${name}`);
    if (s.files['screenshot.png'] === null || s.files['recording.mp4'] === null) refuse(`side-shape ${name}`);
    for (const f of SIDE_FILES) if (!HEX64.test(s.files[f] ?? '')) refuse(`side-shape ${name}`);
    if (!isObj(s.stable) || s.stable.byte_identical !== true || s.stable.captures !== 2 || s.stable.gap_ms !== 500) refuse(`side-shape ${name}`);
    if (Object.keys(s.text_hashes.frames).length === 0) refuse(`side-shape ${name}`);
    return s;
}

function readSideBytes(dir, side, name) {
    const files = {};
    const check = (rel, want) => {
        const p = join(dir, rel);
        let st;
        try { st = lstatSync(p); } catch { refuse(`hash-mismatch ${name}/${rel}`); }
        if (!st.isFile() || st.isSymbolicLink()) refuse(`hash-mismatch ${name}/${rel}`);
        const b = readFileSync(p);
        if (sha256(b) !== want) refuse(`hash-mismatch ${name}/${rel}`);
        files[rel] = b;
    };
    check('final.txt', side.text_hashes['final.txt']);
    const wantFrames = Object.keys(side.text_hashes.frames).sort();
    let have = [];
    try { have = readdirSync(join(dir, 'frames')).sort(); } catch { refuse(`hash-mismatch ${name}/frames`); }
    if (!sameSet(have, wantFrames)) refuse(`hash-mismatch ${name}/frames`);
    for (const f of wantFrames) check(`frames/${f}`, side.text_hashes.frames[f]);
    for (const f of SIDE_FILES) if (side.files[f] !== null) check(f, side.files[f]);
    return files;
}

function stateDir() {
    const given = process.env.EVIDENCE_STATE_DIR;
    if (given) return resolve(given);
    let home = '';
    try { home = userInfo().homedir; } catch { home = homedir(); }
    return join(home, '.himmel', 'state', 'evidence');
}

function resolveBundle(out, defaultRel, before, after, root, ident) {
    const lexState = stateDir();
    mkdirSync(lexState, { recursive: true });
    const realState = realpathSync(lexState);
    const lexBundle = out ? resolve(out) : join(lexState, defaultRel);
    const unsafe = () => refuse('unsafe-out-dir', 2);
    let rel = null;
    for (const prefix of [lexState, realState]) {
        if (lexBundle.startsWith(prefix + sep)) { rel = lexBundle.slice(prefix.length + 1).split(sep).filter(Boolean); break; }
    }
    if (rel === null || rel.length === 0) unsafe();
    let cur = lexBundle.startsWith(lexState + sep) ? lexState : realState;
    for (const comp of rel) {
        cur = join(cur, comp);
        let st;
        try { st = lstatSync(cur); } catch (e) { if (e.code === 'ENOENT') break; throw e; }
        if (st.isSymbolicLink()) unsafe();
    }
    const realBundle = join(realState, ...rel);
    const home = (() => { try { return realpathSync(process.env.HOME || homedir()); } catch { return ''; } })();
    const realRoot = realpathSync(root);
    if (realBundle === sep || realBundle === realState || realBundle === realRoot || (home && realBundle === home)) unsafe();
    if (overlaps(realBundle, before) || overlaps(realBundle, after)) unsafe();
    let st;
    try { st = lstatSync(realBundle); } catch (e) { if (e.code === 'ENOENT') return realBundle; throw e; }
    if (st.isSymbolicLink() || !st.isDirectory()) unsafe();
    const entries = readdirSync(realBundle);
    if (entries.includes('.git')) unsafe();
    if (entries.length === 0) return realBundle;
    const markers = { 'manifest.json': 'himmel-pr-evidence', 'gate.json': 'himmel-pr-evidence-gate' };
    let valid = 0;
    for (const [name, kind] of Object.entries(markers)) {
        if (!entries.includes(name)) continue;
        const p = join(realBundle, name);
        const mst = lstatSync(p);
        if (!mst.isFile() || mst.isSymbolicLink()) unsafe();
        const j = readJson(p);
        if (!isObj(j) || j.kind !== kind) unsafe();
        for (const k of ['ticket', 'slug', 'pr', 'base', 'head']) if (j[k] !== ident[k]) unsafe();
        valid++;
    }
    if (valid === 0) unsafe();
    return realBundle;
}

function runTool(cmd, args, what) {
    const r = spawnSync(cmd, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
    if (r.error && r.error.code === 'ENOENT') refuse(`tool-missing ${cmd}`, 2);
    if (r.status !== 0) refuse(`media-failed ${what}`);
    return r.stdout;
}

function sideBySide(beforeMp4, afterMp4, dest) {
    const dur = (p) => {
        const d = Number(runTool('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'default=nw=1:nk=1', p], 'probe').trim());
        if (!Number.isFinite(d) || d <= 0) refuse('media-failed probe');
        return d;
    };
    const db = dur(beforeMp4);
    const da = dur(afterMp4);
    const longest = Math.max(db, da);
    const half = (i, own, label, tag) => `[${i}:v]scale=1280:720:force_original_aspect_ratio=decrease,pad=1280:720:(ow-iw)/2:(oh-ih)/2:color=black,`
        + `tpad=stop_mode=clone:stop_duration=${(longest - own).toFixed(3)},pad=1280:768:0:48:color=0x202020,`
        + `drawtext=text=${label}:font=Sans:fontsize=32:fontcolor=white:x=(w-text_w)/2:y=8[${tag}]`;
    const graph = [
        half(0, db, 'BEFORE', 'l'),
        half(1, da, 'AFTER', 'r'),
        '[l][r]hstack=inputs=2,format=yuv420p',
    ].join(';');
    const enc = `${dest}.enc.mp4`;
    try {
        runTool('ffmpeg', ['-y', '-v', 'error', '-nostdin', '-i', beforeMp4, '-i', afterMp4, '-filter_complex', graph, '-c:v', 'libx264', '-r', '8',
            '-map_metadata', '-1', '-fflags', '+bitexact', '-flags:v', '+bitexact', '-bsf:v', 'filter_units=remove_types=6', enc], 'side-by-side');
        runTool('ffmpeg', ['-y', '-v', 'error', '-nostdin', '-i', enc, '-c', 'copy', '-map_metadata', '-1', '-map_metadata:s:v', '-1',
            '-fflags', '+bitexact', '-movflags', '+faststart', dest], 'side-by-side');
    } finally {
        rmSync(enc, { force: true });
    }
}

function hostFor(slug) {
    const owner = slug.split('/')[0];
    return owner.startsWith('fixture-') ? `${owner}/fixture-evidence` : `${owner}/himmel-evidence`;
}

function driverClass(root, driver) {
    const dir = mkdtempSync(join(tmpdir(), 'compose-header-'));
    try {
        const p = join(dir, 'driver.sh');
        writeFileSync(p, driver);
        const r = spawnSync('bash', [join(root, 'scripts', 'evidence', 'record.sh'), '--print-header', p], { encoding: 'utf8' });
        if (r.status !== 0) {
            const word = /^EVIDENCE-REFUSED (.+)$/m.exec(r.stderr ?? '');
            refuse(word ? word[1] : 'header-invalid');
        }
        return (r.stdout ?? '').split('\n').find((l) => l.startsWith('verify\t'))?.slice('verify\t'.length) ?? '';
    } finally {
        rmSync(dir, { recursive: true, force: true });
    }
}

function sidesOk(root, driver, before, after) {
    const refactor = driverClass(root, driver) === 'refactor';
    const beforeOk = refactor ? before.exit === 0 && before.claim === 'holds' : before.exit === 1 && before.claim.startsWith('fails: ');
    if (!beforeOk || after.exit !== 0 || after.claim !== 'holds') refuse('claim-mismatch');
    if (refactor && before.files['transcript.txt'] !== after.files['transcript.txt']) refuse('transcript-mismatch');
}

function evidenceBody(m, claim, size, digest) {
    const [cols, rows] = size.split('x');
    const cl = (s) => s.replaceAll('|', '\\|');
    const c = cl(claim);
    const { before, after } = m.sides;
    const b12 = m.base.slice(0, 12);
    const h12 = m.head.slice(0, 12);
    const a = (n) => `{{asset:${n}}}`;
    const same = before.claim === 'holds';
    const outcome = same ? `The driver held on both commits with the same output (exit ${after.exit}).`
        : `Before ended \`EVIDENCE-CLAIM fails\` (exit ${before.exit}); After ended \`EVIDENCE-CLAIM holds\` (exit ${after.exit}).`;
    return [
        '## Evidence', '',
        `${c}. One driver ran on both commits ${RENTED[m.recorded_on] ?? ''}in an offline Linux sandbox (${cols}x${rows} terminal, empty home, no credentials). ${outcome}`, '',
        'Before (left) and After (right), side by side:', '', a('before-after.mp4'), '',
        '| Before | After |', '| --- | --- |',
        `| [${b12}](https://github.com/${m.slug}/commit/${m.base}) | [${h12}](https://github.com/${m.slug}/commit/${m.head}) |`,
        `| ![Before: ${c} ${same ? 'holds' : 'does not hold'}](${a('before-screenshot.png')}) | ![After: ${c} holds](${a('after-screenshot.png')}) |`,
        `| [Before recording (MP4)](${a('before-recording.mp4')}) · [Transcript](${a('before-transcript.txt')}) | [After recording (MP4)](${a('after-recording.mp4')}) · [Transcript](${a('after-transcript.txt')}) |`,
        `| exit ${before.exit}: ${cl(before.claim)} | exit ${after.exit}: ${cl(after.claim)} |`, '',
        m.mutant ? `With one line of the change taken out (\`${m.mutant.mutate}\`), the claim fails.` : 'No planted fault was tried.', '',
        `Driver: [driver.sh](${a('driver.sh')}) · [manifest.json](${a('manifest.json')}) sha256 \`${digest}\`. Each still is rendered from the final terminal frame; two renders 500 ms apart were byte-identical.`, '',
        '**Not shown:**', ...m.not_shown.map((x) => `- ${x}`), '', m.marker, '',
    ].join('\n');
}

function build(argv) {
    const { opt, pos } = parseArgs(argv, { val: ['--ticket', '--pr', '--slug', '--base', '--head', '--before', '--after', '--out', '--pin-ref', '--mutant', '--boat-record'], bool: ['--allow-unsandboxed'] });
    if (pos.length > 0) usage('build takes no positional arguments');
    const need = ['--ticket', '--pr', '--slug', '--base', '--head', '--before', '--after'];
    for (const k of need) if (!opt[k]) usage(`${k} is required`);
    if (!TICKET.test(opt['--ticket'])) usage('--ticket must be a Jira key');
    if (!/^[1-9][0-9]*$/.test(opt['--pr']) || !Number.isSafeInteger(Number(opt['--pr']))) usage('--pr must be a positive safe integer');
    if (!SLUG.test(opt['--slug'])) usage('--slug must be owner/name');
    if (!HEX40.test(opt['--base']) || !HEX40.test(opt['--head'])) usage('--base and --head must be 40 hex');
    const ticket = opt['--ticket'];
    const pr = Number(opt['--pr']);
    const slug = opt['--slug'];
    const base = opt['--base'];
    const head = opt['--head'];
    const pinRef = opt['--pin-ref'] || '';
    const allow = opt['--allow-unsandboxed'] === true;
    const { root, pinCommit, toolchain: pinToolchain } = pinCheck(pinRef);

    let realBefore;
    let realAfter;
    try { realBefore = realpathSync(opt['--before']); realAfter = realpathSync(opt['--after']); } catch { usage('--before and --after must be directories'); }
    if (!lstatSync(realBefore).isDirectory() || !lstatSync(realAfter).isDirectory()) usage('--before and --after must be directories');

    const before = readSide(realBefore, 'before');
    const after = readSide(realAfter, 'after');
    if (before.not_shown.length === 0 || after.not_shown.length === 0 || !sameSet(before.not_shown, after.not_shown)) refuse('not-shown');
    if (before.driver_path !== after.driver_path) refuse('driver-mismatch');
    if (before.driver_blob !== after.driver_blob) refuse('driver-mismatch');
    if (before.ref !== base || after.ref !== head) refuse('ref-mismatch');

    for (const k of ['sandbox', 'toolchain', 'test', 'recorded_on', 'pr_data_sha256', 'boat_number']) if (before[k] !== after[k]) refuse('stamp-mismatch');
    if (pinRef) {
        if (before.toolchain !== 'test' || before.test !== true) refuse('stamp-mismatch');
    } else if (before.toolchain === 'test') {
        refuse('toolchain-test');
    } else if (before.toolchain !== pinToolchain && !sameRecorder(root, before.toolchain.slice('main@'.length), pinCommit, ![before, after].every((s) => s.platform === 'linux'))) {
        refuse('stamp-mismatch');
    }
    if (before.sandbox === 'none') {
        if (before.test !== true) refuse('stamp-mismatch');
        if (!allow) refuse('unsandboxed');
    }
    const effectiveTest = before.test || Boolean(pinRef) || allow;

    let driver;
    try { driver = execFileSync('git', ['-C', root, 'show', `${head}:${before.driver_path}`], { stdio: ['ignore', 'pipe', 'ignore'], maxBuffer: 16 * 1024 * 1024 }); } catch { refuse(`driver-missing ${before.driver_path}`); }
    if (blobId(driver) !== before.driver_blob) refuse('hash-mismatch driver.sh');
    sidesOk(root, driver, before, after);
    const claimLine = driver.toString('utf8').split('\n').map((l) => /^# evidence:\s*(.*)$/.exec(l)).find(Boolean);
    if (!claimLine || !claimLine[1].trim()) refuse('driver-header');

    let mutant = null;
    if (opt['--mutant']) {
        const s = readJson(join(opt['--mutant'], 'side.json'));
        const line = mutateLine(driver.toString('utf8'));
        const same = isObj(s) && ['driver_path', 'driver_blob', 'toolchain', 'test'].every((k) => s[k] === before[k]);
        if (!same || s.side !== 'mutant' || s.mode !== 'verify' || s.ref !== head || s.exit !== 1 || !String(s.claim).startsWith('fails: ') || !line || s.mutate !== line) refuse('mutant-mismatch');
        mutant = { mutate: line, exit: s.exit, claim: s.claim };
    }

    let boat = null;
    const place = before.recorded_on;
    if (PLACES.includes(place)) {
        if (!opt['--boat-record'] || before.driver_path !== driverPath(ticket)) refuse('boat-unproven');
        const main = before.toolchain === 'test' ? pinCommit : before.toolchain.slice('main@'.length);
        const pins = toolPins(root, main);
        const command = boatStored(boatCommand({ ticket, pr, slug, base, head, main, number: before.boat_number, dataSha: before.pr_data_sha256, pin: pinToolchain === 'test', place }, pins), place);
        const ran = boatProof(opt['--boat-record'], command, place, [['before', realBefore], ['after', realAfter], ...(mutant ? [['mutant', opt['--mutant']]] : [])]);
        boat = { ...ran, tools: { node: pins.node, bun: pins.bun } };
    } else if (opt['--boat-record']) {
        refuse('boat-unproven');
    }

    const identity = { ticket, slug, pr, base, head };
    const comparison = sha256(JSON.stringify(identity)).slice(0, 12);
    const bundle = resolveBundle(opt['--out'], `${ticket}/${comparison}`, realBefore, realAfter, root, identity);
    const bytes = { before: readSideBytes(realBefore, before, 'before'), after: readSideBytes(realAfter, after, 'after') };

    const scratch = mkdtempSync(join(stateDir(), '.compose-'));
    let sideBySideBytes;
    try {
        writeFileSync(join(scratch, 'before.mp4'), bytes.before['recording.mp4']);
        writeFileSync(join(scratch, 'after.mp4'), bytes.after['recording.mp4']);
        sideBySide(join(scratch, 'before.mp4'), join(scratch, 'after.mp4'), join(scratch, 'before-after.mp4'));
        sideBySideBytes = readFileSync(join(scratch, 'before-after.mp4'));
    } finally {
        rmSync(scratch, { recursive: true, force: true });
    }

    mkdirSync(bundle, { recursive: true });
    for (const e of readdirSync(bundle)) rmSync(join(bundle, e), { recursive: true, force: true });
    const assets = {};
    for (const [name, side] of [['before', before], ['after', after]]) {
        mkdirSync(join(bundle, name, 'frames'), { recursive: true });
        for (const [rel, b] of Object.entries(bytes[name])) writeFileSync(join(bundle, name, rel), b);
        for (const f of SIDE_FILES) assets[`${name}-${f}`] = side.files[f];
    }
    writeFileSync(join(bundle, 'before-after.mp4'), sideBySideBytes);
    assets['before-after.mp4'] = sha256(sideBySideBytes);
    writeFileSync(join(bundle, 'driver.sh'), driver);
    assets['driver.sh'] = sha256(driver);
    assets['manifest.json'] = null;

    const sideEntry = (s) => ({
        recorded_at: s.recorded_at, ref: s.ref, driver_blob: s.driver_blob, exit: s.exit, claim: s.claim, size: s.size, duration_ms: s.duration_ms,
        sandbox: s.sandbox, toolchain: s.toolchain, test: effectiveTest,
        stable: { captures: 2, gap_ms: 500, byte_identical: true },
        text_hashes: { 'final.txt': s.text_hashes['final.txt'], frames: s.text_hashes.frames },
        files: { 'screenshot.png': s.files['screenshot.png'], 'recording.mp4': s.files['recording.mp4'], 'transcript.txt': s.files['transcript.txt'] },
    });
    const manifest = {
        schema: 1, kind: 'himmel-pr-evidence', ...identity, host: hostFor(slug), tag: `ev-${ticket.toLowerCase()}-${comparison}`,
        sandbox: before.sandbox, toolchain: before.toolchain, test: effectiveTest,
        ...(before.recorded_on ? { recorded_on: before.recorded_on } : {}),
        ...(boat ? { [place]: boat } : {}),
        ...(mutant ? { mutant } : {}),
        driver: { path: before.driver_path, blob: before.driver_blob, claim: claimLine[1].trim() },
        not_shown: before.not_shown, sides: { before: sideEntry(before), after: sideEntry(after) }, assets,
        marker: `<!-- himmel:evidence-${head} -->`,
    };
    const manifestText = `${JSON.stringify(manifest, null, 2)}\n`;
    writeFileSync(join(bundle, 'manifest.json'), manifestText);
    writeFileSync(join(bundle, 'release-notes.md'), `Evidence for ${slug}#${pr} at ${head.slice(0, 12)}.\n`);
    writeFileSync(join(bundle, 'EVIDENCE.md'), evidenceBody(manifest, manifest.driver.claim, before.size, sha256(manifestText)));

    const gate = spawnSync('bash', [join(root, 'scripts', 'evidence', 'gate.sh'), bundle, '--report', join(bundle, 'gate.json')], { stdio: 'inherit', env: process.env });
    if (gate.status !== 0) {
        if (gate.status === 1) return 1;
        refuse('gate-error', 2);
    }
    process.stdout.write(`EVIDENCE-BUILD ok ${bundle}\n`);
    return 0;
}

function manifestShape(m) {
    const side = (s) => isObj(s) && HEX40.test(s.ref ?? '') && HEX40.test(s.driver_blob ?? '') && Number.isInteger(s.exit) && typeof s.claim === 'string'
        && typeof s.size === 'string' && isObj(s.stable) && isObj(s.text_hashes) && isObj(s.text_hashes.frames) && HEX64.test(s.text_hashes['final.txt'] ?? '')
        && isObj(s.files) && SIDE_FILES.every((f) => HEX64.test(s.files[f] ?? ''));
    return m.schema === 1 && m.kind === 'himmel-pr-evidence' && typeof m.ticket === 'string' && SLUG.test(m.slug ?? '') && Number.isInteger(m.pr)
        && HEX40.test(m.base ?? '') && HEX40.test(m.head ?? '') && SLUG.test(m.host ?? '') && typeof m.tag === 'string'
        && isObj(m.driver) && typeof m.driver.path === 'string' && HEX40.test(m.driver.blob ?? '')
        && Array.isArray(m.not_shown) && m.not_shown.length > 0 && m.not_shown.every((x) => typeof x === 'string')
        && side(m.sides.before) && side(m.sides.after)
        && isObj(m.assets) && ASSET_NAMES.every((n) => HEX64.test(m.assets[n] ?? '') || (n === 'before-after.mp4' && !(n in m.assets))) && m.assets['manifest.json'] === null
        && (m.recorded_on === undefined || (typeof m.recorded_on === 'string' && Object.hasOwn(RENTED, m.recorded_on)))
        && PLACES.every((p) => (m.recorded_on === p ? isObj(m[p]) && PUBLISHED[p].every((k) => typeof m[p][k] === 'string' && m[p][k] !== '')
            && ['node', 'bun'].every((k) => typeof m[p].tools?.[k] === 'string' && VERSION.test(m[p].tools[k]))
            && (p !== 'instabox' || ['id', 'version'].every((k) => typeof m[p].template?.[k] === 'string' && m[p].template[k] !== '')) : m[p] === undefined))
        && (m.mutant === undefined || (isObj(m.mutant) && typeof m.mutant.mutate === 'string' && m.mutant.exit === 1 && String(m.mutant.claim).startsWith('fails: ')))
        && m.marker === `<!-- himmel:evidence-${m.head} -->`;
}

function verify(argv) {
    const { opt, pos } = parseArgs(argv, { val: ['--pin-ref'], bool: ['--test-mode'] });
    if (pos.length !== 1) usage('verify needs one <bundle>');
    const testMode = opt['--test-mode'] === true;
    const pinRef = opt['--pin-ref'] || '';
    if (pinRef && !testMode) usage('--pin-ref needs --test-mode');
    const { root } = pinCheck(testMode ? pinRef : '');
    let bundle;
    try { bundle = realpathSync(pos[0]); } catch { usage('bundle is not a directory'); }
    if (!lstatSync(bundle).isDirectory()) usage('bundle is not a directory');
    const mp = join(bundle, 'manifest.json');
    const mraw = (() => { try { return readFileSync(mp); } catch { return null; } })();
    if (mraw === null) refuse('manifest-shape');
    let m;
    try { m = JSON.parse(mraw.toString('utf8')); } catch { refuse('manifest-shape'); }
    const stampOk = isObj(m) && isObj(m.sides) && isObj(m.sides.before) && isObj(m.sides.after)
        && [m, m.sides.before, m.sides.after].every((x) => typeof x.sandbox === 'string' && typeof x.toolchain === 'string' && typeof x.test === 'boolean');
    if (!stampOk) refuse('manifest-shape');
    const stamp = stampRefusal(m, testMode);
    if (stamp) refuse(stamp);
    if (!manifestShape(m)) refuse('manifest-shape');

    const { before, after } = m.sides;
    for (const s of [before, after]) if (s.stable.byte_identical !== true || s.stable.captures !== 2 || s.stable.gap_ms !== 500) refuse('unstable-still');
    if (before.ref !== m.base || after.ref !== m.head) refuse('ref-mismatch');
    if (m.driver.blob !== before.driver_blob || m.driver.blob !== after.driver_blob) refuse('hash-mismatch manifest.json');

    const fileSha = (rel) => {
        const p = join(bundle, rel);
        let st;
        try { st = lstatSync(p); } catch { return null; }
        if (!st.isFile() || st.isSymbolicLink()) return null;
        return readFileSync(p);
    };
    for (const [name, s] of [['before', before], ['after', after]]) {
        const finalBytes = fileSha(`${name}/final.txt`);
        if (finalBytes === null || sha256(finalBytes) !== s.text_hashes['final.txt']) refuse(`hash-mismatch ${name}/final.txt`);
        let have = [];
        try { have = readdirSync(join(bundle, name, 'frames')).sort(); } catch { refuse(`hash-mismatch ${name}/frames`); }
        const want = Object.keys(s.text_hashes.frames).sort();
        if (want.length === 0 || !sameSet(have, want)) refuse(`hash-mismatch ${name}/frames`);
        for (const f of want) {
            const b = fileSha(`${name}/frames/${f}`);
            if (b === null || sha256(b) !== s.text_hashes.frames[f]) refuse(`hash-mismatch ${name}/frames/${f}`);
        }
        for (const f of SIDE_FILES) {
            const b = fileSha(`${name}/${f}`);
            if (b === null || sha256(b) !== s.files[f] || m.assets[`${name}-${f}`] !== s.files[f]) refuse(`hash-mismatch ${name}/${f}`);
        }
    }
    const ba = fileSha('before-after.mp4');
    if ((ba === null ? null : sha256(ba)) !== (m.assets['before-after.mp4'] ?? null)) refuse('hash-mismatch before-after.mp4');
    const drv = fileSha('driver.sh');
    if (drv === null || sha256(drv) !== m.assets['driver.sh'] || blobId(drv) !== m.driver.blob) refuse('hash-mismatch driver.sh');
    sidesOk(root, drv, before, after);

    const want = sha256(mraw);
    for (const name of ['EVIDENCE.md', 'EVIDENCE.final.md']) {
        const b = fileSha(name);
        if (b === null) {
            let present = true;
            try { lstatSync(join(bundle, name)); } catch { present = false; }
            if (name === 'EVIDENCE.md' || present) refuse(`hash-mismatch ${name}`);
            continue;
        }
        const text = b.toString('utf8');
        const q = /manifest\.json\]\([^)]*\) sha256 `([0-9a-f]{64})`/.exec(text);
        if (!q || q[1] !== want) refuse(`hash-mismatch ${name}`);
        const lines = text.split('\n').filter((l) => l.trim() !== '');
        if (lines[lines.length - 1] !== m.marker || text.split(m.marker).length !== 2) refuse(`marker ${name}`);
    }
    process.stdout.write('EVIDENCE-VERIFY ok\n');
    return 0;
}

function main() {
    const [cmd, ...rest] = process.argv.slice(2);
    try {
        if (cmd === '--help' || cmd === '-h') { process.stdout.write(HELP); return 0; }
        if (cmd === 'build') return build(rest);
        if (cmd === 'verify') return verify(rest);
        if (cmd === 'boat-command') return printBoatCommand(rest);
        if (cmd === 'boat-check') return boatCheck(rest);
        usage(cmd ? `unknown command ${cmd}` : '');
    } catch (e) {
        if (e instanceof Refusal) {
            process.stderr.write(`EVIDENCE-REFUSED ${e.message}\n`);
            return e.code;
        }
        throw e;
    }
    return 2;
}

export { sideBySide };

if (process.env.EVIDENCE_COMPOSE_AS_LIBRARY !== '1' || process.argv.length > 2) process.exitCode = main();
