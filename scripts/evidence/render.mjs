#!/usr/bin/env node
// render.mjs - turns a `script` capture into canonical visible text and derived HTML frames (D5).
//   node render.mjs --raw <file> --timing <file> (--extract-payload <file> | --size <c>x<r> --label <text> --claim <text> [--scrub <from>=<to>...] --out <dir>)
import { readFileSync, writeFileSync, mkdirSync, realpathSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { redact } from '../handover/chief-kit/redact.mjs';

const SAMPLE_MS = 125;
const HOLD_S = 2;
const MAX_FRAMES = 1200;

const refuse = (reason) => {
    process.stderr.write(`EVIDENCE-REFUSED ${reason}\n`);
    process.exit(1);
};
const usage = () => {
    process.stderr.write('usage: render.mjs --raw <file> --timing <file> --size <c>x<r> --label <text> --claim <text> [--scrub <from>=<to>...] --out <dir>\n');
    process.exit(2);
};

const ESC_MAP = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;', '=': '&#61;', '(': '&#40;', ':': '&#58;' };
const esc = (s) => s.replace(/[&<>"'=(:]/g, (ch) => ESC_MAP[ch]);

const BASE16 = ['000000', 'cd3131', '0dbc79', 'e5e510', '2472c8', 'bc3fbc', '11a8cd', 'e5e5e5',
    '666666', 'f14c4c', '23d18b', 'f5f543', '3b8eea', 'd670d6', '29b8db', 'ffffff'];
const paletteHex = (n) => {
    if (n < 16) return BASE16[n];
    if (n < 232) {
        const k = n - 16;
        const lv = (v) => (v === 0 ? 0 : 55 + v * 40);
        return [lv(Math.floor(k / 36)), lv(Math.floor(k / 6) % 6), lv(k % 6)].map((v) => v.toString(16).padStart(2, '0')).join('');
    }
    const g = 8 + (n - 232) * 10;
    return g.toString(16).padStart(2, '0').repeat(3);
};

export function buildFrameHtml(canonicalTxt, sgrSpans) {
    const lines = canonicalTxt.split('\n');
    if (lines[lines.length - 1] === '') lines.pop();
    const byRow = new Map();
    const fgs = new Set();
    const bgs = new Set();
    for (const s of sgrSpans) {
        if (!byRow.has(s.row)) byRow.set(s.row, []);
        byRow.get(s.row).push(s);
        if (s.fg >= 0) fgs.add(s.fg);
        if (s.bg >= 0) bgs.add(s.bg);
    }
    let css = 'html,body{margin:0;padding:0;background:#0d1117;width:1920px;height:1080px;overflow:hidden}'
        + 'pre{margin:0;padding:8px 0 0 0;color:#c9d1d9;font:15px/17px monospace;white-space:pre}'
        + '.hd{color:#8b949e}.bo{font-weight:bold}.di{opacity:.6}.ul{text-decoration:underline}';
    for (const n of [...fgs].sort((a, b) => a - b)) css += `.f${n}{color:#${paletteHex(n)}}`;
    for (const n of [...bgs].sort((a, b) => a - b)) css += `.b${n}{background:#${paletteHex(n)}}`;
    let body = '';
    lines.forEach((line, i) => {
        if (i === 0) {
            body += `<span class="hd">${esc(line)}</span>\n`;
            return;
        }
        const spans = (byRow.get(i - 1) || []).slice().sort((a, b) => a.start - b.start);
        const cps = Array.from(line);
        let pos = 0;
        for (const s of spans) {
            const st = Math.max(pos, Math.min(s.start, cps.length));
            const en = Math.max(st, Math.min(s.end, cps.length));
            if (st > pos) body += esc(cps.slice(pos, st).join(''));
            const cls = [];
            if (s.fg >= 0) cls.push(`f${s.fg}`);
            if (s.bg >= 0) cls.push(`b${s.bg}`);
            if (s.bold) cls.push('bo');
            if (s.dim) cls.push('di');
            if (s.underline) cls.push('ul');
            body += `<span class="${cls.join(' ')}">${esc(cps.slice(st, en).join(''))}</span>`;
            pos = en;
        }
        if (pos < cps.length) body += esc(cps.slice(pos).join(''));
        body += '\n';
    });
    return '<!doctype html><html><head>'
        + '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; style-src \'unsafe-inline\'">'
        + '<meta charset="utf-8">'
        + `<style>${css}</style></head><body><pre>${body}</pre></body></html>`;
}

function parseArgs(argv) {
    const o = { scrub: [] };
    for (let i = 0; i < argv.length; i++) {
        const a = argv[i];
        const need = () => (i + 1 < argv.length ? argv[++i] : usage());
        if (a === '--raw') o.raw = need();
        else if (a === '--timing') o.timing = need();
        else if (a === '--size') o.size = need();
        else if (a === '--label') o.label = need();
        else if (a === '--claim') o.claim = need();
        else if (a === '--out') o.out = need();
        else if (a === '--extract-payload') o.extract = need();
        else if (a === '--scrub') {
            o.scrub.push(need());
            while (i + 1 < argv.length && !argv[i + 1].startsWith('--')) o.scrub.push(argv[++i]);
        } else usage();
    }
    return o;
}

function parseTiming(text) {
    const chunks = [];
    for (const line of text.split('\n')) {
        const t = line.trim().split(/\s+/);
        if (t[0] === '') continue;
        if (/^[A-Za-z]$/.test(t[0])) {
            const delay = Number(t[1]);
            if (!Number.isFinite(delay)) refuse('timing-mismatch');
            if (t[0] === 'O') {
                const n = Number(t[2]);
                if (!Number.isInteger(n) || n < 0) refuse('timing-mismatch');
                chunks.push({ delay, bytes: n });
            } else chunks.push({ delay, bytes: 0 });
        } else {
            const delay = Number(t[0]);
            const n = Number(t[1]);
            if (!Number.isFinite(delay) || !Number.isInteger(n) || n < 0) refuse('timing-mismatch');
            chunks.push({ delay, bytes: n });
        }
    }
    return chunks;
}

function readPayload(rawPath, timingPath) {
    const raw = readFileSync(rawPath);
    const chunks = parseTiming(readFileSync(timingPath, 'utf8'));
    const nl = raw.indexOf(0x0a);
    if (nl < 0) refuse('timing-mismatch');
    const start = nl + 1;
    const total = chunks.reduce((a, c) => a + c.bytes, 0);
    if (start + total > raw.length) refuse('timing-mismatch');
    return { payload: raw.subarray(start, start + total), chunks };
}

const DEFAULT_ATTR = Object.freeze({ fg: -1, bg: -1, bold: false, dim: false, underline: false });
const isDefault = (a) => a.fg < 0 && a.bg < 0 && !a.bold && !a.dim && !a.underline;

function applySgr(attr, params) {
    let a = { ...attr };
    const p = params === '' ? [0] : params.split(';').map((x) => (x === '' ? 0 : Number(x)));
    for (let i = 0; i < p.length; i++) {
        const c = p[i];
        if (c === 0) a = { ...DEFAULT_ATTR };
        else if (c === 1) a.bold = true;
        else if (c === 2) a.dim = true;
        else if (c === 4) a.underline = true;
        else if (c === 22) { a.bold = false; a.dim = false; }
        else if (c === 24) a.underline = false;
        else if (c >= 30 && c <= 37) a.fg = c - 30;
        else if (c === 39) a.fg = -1;
        else if (c >= 40 && c <= 47) a.bg = c - 40;
        else if (c === 49) a.bg = -1;
        else if (c >= 90 && c <= 97) a.fg = c - 90 + 8;
        else if (c >= 100 && c <= 107) a.bg = c - 100 + 8;
        else if (c === 38 || c === 48) {
            const key = c === 38 ? 'fg' : 'bg';
            if (p[i + 1] === 5 && Number.isInteger(p[i + 2])) {
                a[key] = Math.max(0, Math.min(255, p[i + 2]));
                i += 2;
            } else if (p[i + 1] === 2 && p.length >= i + 5) {
                const lv = (v) => Math.max(0, Math.min(5, Math.round(v / 51)));
                a[key] = 16 + 36 * lv(p[i + 2]) + 6 * lv(p[i + 3]) + lv(p[i + 4]);
                i += 4;
            }
        }
    }
    return a;
}

class Terminal {
    constructor() {
        this.lines = [[]];
        this.col = 0;
        this.attr = { ...DEFAULT_ATTR };
        this.state = 'ground';
        this.param = '';
    }

    get last() { return this.lines[this.lines.length - 1]; }

    put(ch) {
        const line = this.last;
        while (line.length < this.col) line.push({ c: ' ', a: DEFAULT_ATTR });
        const cell = { c: ch, a: this.attr };
        if (this.col < line.length) line[this.col] = cell;
        else line.push(cell);
        this.col++;
    }

    feed(str) {
        for (const ch of str) {
            const code = ch.codePointAt(0);
            if (this.state === 'esc') {
                if (ch === '[') { this.state = 'csi'; this.param = ''; } else refuse('control-sequence esc');
            } else if (this.state === 'csi') {
                if (code >= 0x40 && code <= 0x7e) { this.csi(ch); this.state = 'ground'; } else if (code >= 0x20 && code <= 0x3f) this.param += ch;
                else refuse('control-sequence csi');
            } else if (ch === '\x1b') this.state = 'esc';
            else if (ch === '\n') { this.lines.push([]); this.col = 0; } else if (ch === '\r') this.col = 0;
            else if (ch === '\b') this.col = Math.max(0, this.col - 1);
            else if (ch === '\t') this.col = (Math.floor(this.col / 8) + 1) * 8;
            else if (code < 0x20 || (code >= 0x7f && code <= 0x9f)) refuse('text-shape');
            else this.put(ch);
        }
    }

    csi(final) {
        const p = this.param;
        if (final === 'm' && /^[0-9;]*$/.test(p)) this.attr = applySgr(this.attr, p);
        else if (final === 'K' && /^[012]?$/.test(p)) {
            const line = this.last;
            const mode = p === '' ? 0 : Number(p);
            if (mode === 0) line.length = Math.min(line.length, this.col);
            else if (mode === 1) for (let i = 0; i <= this.col && i < line.length; i++) line[i] = { c: ' ', a: DEFAULT_ATTR };
            else line.length = 0;
        } else if (!((final === 'h' || final === 'l') && p === '?25')) refuse(`control-sequence csi-${final}`);
    }

    finish() {
        if (this.state !== 'ground') refuse('control-sequence unterminated');
    }
}

function makeCleaner(scrubs) {
    const sorted = scrubs.slice().sort((a, b) => b[0].length - a[0].length);
    const scrubCells = (cells) => {
        let arr = cells;
        for (const [from, to] of sorted) {
            const f = Array.from(from);
            if (f.length === 0) continue;
            const t = Array.from(to);
            const out = [];
            let i = 0;
            while (i < arr.length) {
                let hit = i + f.length <= arr.length;
                for (let k = 0; hit && k < f.length; k++) if (arr[i + k].c !== f[k]) hit = false;
                if (hit) {
                    const a = arr[i].a;
                    for (const c of t) out.push({ c, a });
                    i += f.length;
                } else out.push(arr[i++]);
            }
            arr = out;
        }
        return arr;
    };
    return (cells) => {
        const arr = scrubCells(cells);
        const bp = arr.map((x) => x.c);
        const before = bp.join('');
        const after = redact(before);
        if (after === before) return arr;
        const ap = Array.from(after);
        let p = 0;
        while (p < bp.length && p < ap.length && bp[p] === ap[p]) p++;
        let q = 0;
        while (q < bp.length - p && q < ap.length - p && bp[bp.length - 1 - q] === ap[ap.length - 1 - q]) q++;
        const a = (arr[p] || arr[p - 1] || { a: DEFAULT_ATTR }).a;
        return [...arr.slice(0, p), ...ap.slice(p, ap.length - q).map((c) => ({ c, a })), ...arr.slice(arr.length - q)];
    };
}

function cleanText(s, scrubs) {
    const cells = Array.from(s.replace(/\s+/g, ' ').trim()).map((c) => ({ c, a: DEFAULT_ATTR }));
    for (const x of cells) {
        const code = x.c.codePointAt(0);
        if (code < 0x20 || (code >= 0x7f && code <= 0x9f)) refuse('text-shape');
    }
    return makeCleaner(scrubs)(cells).map((x) => x.c).join('');
}

function snapshot(term, cols, rows, clean, header) {
    let end = term.lines.length;
    if (end > 0 && term.lines[end - 1].length === 0) end--;
    const picked = [];
    for (let i = end - 1; i >= 0 && picked.length < rows; i--) {
        const cells = clean(term.lines[i]);
        const nr = Math.max(1, Math.ceil(cells.length / cols));
        for (let r = nr - 1; r >= 0 && picked.length < rows; r--) picked.push(cells.slice(r * cols, (r + 1) * cols));
    }
    picked.reverse();
    while (picked.length < rows) picked.push([]);
    const spans = [];
    picked.forEach((cells, row) => {
        let i = 0;
        while (i < cells.length) {
            const a = cells[i].a;
            let j = i + 1;
            while (j < cells.length && cells[j].a === a) j++;
            if (!isDefault(a)) spans.push({ row, start: i, end: j, fg: a.fg, bg: a.bg, bold: a.bold, dim: a.dim, underline: a.underline });
            i = j;
        }
    });
    const txt = `${header}\n${picked.map((cells) => `${cells.map((x) => x.c).join('')}\n`).join('')}`;
    return { txt, spans };
}

function main() {
    const o = parseArgs(process.argv.slice(2));
    if (!o.raw || !o.timing) usage();
    const { payload, chunks } = readPayload(o.raw, o.timing);
    if (o.extract) {
        writeFileSync(o.extract, payload, { mode: 0o600 });
        return;
    }
    const m = /^([0-9]+)x([0-9]+)$/.exec(o.size || '');
    if (!m || o.label === undefined || o.claim === undefined || !o.out) usage();
    const cols = Number(m[1]);
    const rows = Number(m[2]);
    if (cols < 1 || cols > 200 || rows < 1 || rows > 60) usage();
    const scrubs = o.scrub.map((s) => {
        const k = s.indexOf('=');
        return k < 1 ? usage() : [s.slice(0, k), s.slice(k + 1)];
    });
    const header = `${cleanText(o.label, scrubs)} | ${cleanText(o.claim, scrubs)}`;
    const clean = makeCleaner(scrubs);
    const term = new Terminal();
    const dec = new TextDecoder('utf-8', { fatal: true });
    const frames = [];
    const commit = (bucket) => {
        const snap = snapshot(term, cols, rows, clean, header);
        const prev = frames[frames.length - 1];
        if (!prev || prev.txt !== snap.txt || JSON.stringify(prev.spans) !== JSON.stringify(snap.spans)) frames.push({ ...snap, ms: bucket * SAMPLE_MS });
    };
    let off = 0;
    let t = 0;
    let curBucket = null;
    for (const c of chunks) {
        t += c.delay * 1000;
        const bucket = Math.floor(t / SAMPLE_MS);
        if (c.bytes === 0) continue;
        if (curBucket !== null && bucket !== curBucket) commit(curBucket);
        curBucket = bucket;
        let s;
        try { s = dec.decode(payload.subarray(off, off + c.bytes), { stream: true }); } catch { return refuse('text-shape'); }
        off += c.bytes;
        term.feed(s);
        if (frames.length > MAX_FRAMES) return refuse('too-many-frames');
    }
    try { term.feed(dec.decode()); } catch { return refuse('text-shape'); }
    term.finish();
    commit(curBucket === null ? 0 : curBucket);
    if (frames.length > MAX_FRAMES) return refuse('too-many-frames');

    const out = o.out;
    mkdirSync(join(out, 'frames'), { recursive: true });
    let ff = 'ffconcat version 1.0\n';
    const name = (i) => String(i).padStart(5, '0');
    frames.forEach((f, i) => {
        writeFileSync(join(out, 'frames', `${name(i)}.txt`), f.txt);
        writeFileSync(join(out, 'frames', `${name(i)}.html`), buildFrameHtml(f.txt, f.spans));
        const dur = i + 1 < frames.length ? (frames[i + 1].ms - f.ms) / 1000 : HOLD_S;
        ff += `file 'frames/${name(i)}.png'\nduration ${dur}\n`;
    });
    ff += `file 'frames/${name(frames.length - 1)}.png'\n`;
    const fin = frames[frames.length - 1];
    writeFileSync(join(out, 'final.txt'), fin.txt);
    writeFileSync(join(out, 'final.html'), buildFrameHtml(fin.txt, fin.spans));
    writeFileSync(join(out, 'frames.ffconcat'), ff);
    let end = term.lines.length;
    if (end > 0 && term.lines[end - 1].length === 0) end--;
    const tr = term.lines.slice(0, end).map((cells) => `${clean(cells).map((x) => x.c).join('')}\n`).join('');
    writeFileSync(join(out, 'transcript.txt'), tr);
}

const self = process.argv[1] ? realpathSync(process.argv[1]) : '';
if (self === fileURLToPath(import.meta.url)) main();
