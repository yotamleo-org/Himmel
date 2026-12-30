#!/usr/bin/env bash
# gate.sh - the publish gate for a PR evidence bundle (D6).
#
#   gate.sh <bundle> [--final-body <file>] [--report <json-out>]
# shellcheck disable=SC2015,SC2329
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)"
SCAN="$HERE/secret-scan.mjs"

refuse() { printf 'EVIDENCE-REFUSED %s\n' "$1" >&2; exit 2; }
usage() { printf 'usage: gate.sh <bundle> [--final-body <file>] [--report <json-out>]\n' >&2; exit 2; }

bundle="" final_body="" report=""
while [ $# -gt 0 ]; do
    case "$1" in
        --final-body) [ $# -ge 2 ] || usage; final_body="$2"; shift 2 ;;
        --report) [ $# -ge 2 ] || usage; report="$2"; shift 2 ;;
        -*) usage ;;
        *) [ -z "$bundle" ] || usage; bundle="$1"; shift ;;
    esac
done
[ -n "$bundle" ] && [ -d "$bundle" ] || usage
if [ -n "$final_body" ] && { [ ! -f "$final_body" ] || [ -L "$final_body" ] || [ ! -r "$final_body" ]; }; then usage; fi
bundle="$(cd "$bundle" && pwd -P)"

for t in node gitleaks git ffprobe; do command -v "$t" >/dev/null 2>&1 || refuse "tool-missing $t"; done
[ -n "$ROOT" ] && [ -f "$ROOT/scripts/lib/himmel-tmp.sh" ] || refuse "toolchain-not-main scripts/lib/himmel-tmp.sh"
# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"

raw_gate_tmp=""
if [ -n "${TMPDIR:-}" ] && [ -d "$TMPDIR" ] && [ ! -L "$TMPDIR" ] && [ -O "$TMPDIR" ] && ! himmel_tmp_ram "$TMPDIR"; then
    raw_gate_tmp="$(mktemp -d "${TMPDIR%/}/evidence-gate.XXXXXX" 2>/dev/null)" || raw_gate_tmp="" # prim-ok: TMPDIR was just checked to be an owned disk dir
else
    raw_gate_tmp="$(himmel_tmp_mkdir evidence-gate)" || raw_gate_tmp=""
fi
[ -n "${raw_gate_tmp:-}" ] && [ -d "$raw_gate_tmp" ] && [ ! -L "$raw_gate_tmp" ] && [ -O "$raw_gate_tmp" ] || refuse "scratch-unavailable"
gate_tmp="$raw_gate_tmp"
cleanup() {
    if [ -n "${gate_tmp:-}" ] && [ -d "$gate_tmp" ] && [ ! -L "$gate_tmp" ] && [ -O "$gate_tmp" ]; then
        find "$gate_tmp" -type d -exec chmod u+rwx -- {} \; 2>/dev/null
        find "$gate_tmp" ! -type l -exec chmod u+rwX -- {} + 2>/dev/null
        rm -rf -- "$gate_tmp"
    fi
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
canon_gate_tmp="$(cd "$raw_gate_tmp" 2>/dev/null && pwd -P)"
[ -n "$canon_gate_tmp" ] && [ -O "$canon_gate_tmp" ] && ! himmel_tmp_ram "$canon_gate_tmp" || refuse "scratch-unavailable"
gate_tmp="$canon_gate_tmp"
export TMPDIR="$gate_tmp"
umask 077

tree="$gate_tmp/tree"
FIND="$gate_tmp/findings.tsv"
HELP="$gate_tmp/helper.mjs"
mkdir "$tree" "$tree/b" "$tree/f" "$tree/n" "$tree/m" || refuse "scratch-unavailable"
: > "$FIND"

cat > "$HELP" <<'JS'
import { readFileSync, readdirSync, writeFileSync, openSync, closeSync, fstatSync, statSync, ftruncateSync, constants } from 'node:fs';
import { createHash } from 'node:crypto';
import { pathToFileURL } from 'node:url';
const [cmd, ...a] = process.argv.slice(2);
const out = [];
const emit = (c, f, l) => out.push(l ? `${c} ${f}:${l}` : `${c} ${f}`);
const rd = (p) => {
    let fd = -1;
    try {
        fd = openSync(p, constants.O_RDONLY | constants.O_NONBLOCK | constants.O_NOFOLLOW);
        return fstatSync(fd).isFile() ? readFileSync(fd) : null;
    } catch { return null; } finally { if (fd >= 0) closeSync(fd); }
};
const sha = (b) => createHash('sha256').update(b).digest('hex');
const blob = (b) => createHash('sha1').update(`blob ${b.length}\0`).update(b).digest('hex');
const SLUG = /^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/;
const PNG_OK = new Set(['IHDR', 'PLTE', 'IDAT', 'IEND', 'sRGB', 'gAMA', 'cHRM', 'pHYs']);
const MP4_FMT = new Set(['major_brand', 'minor_version', 'compatible_brands']);
const MP4_STREAM = { language: 'und', handler_name: 'VideoHandler', vendor_id: '[0][0][0][0]' };
if (cmd === 'list') {
    const SAFE = /^[A-Za-z0-9._-]+$/;
    const rows = [];
    const walk = (rel) => {
        for (const e of readdirSync(rel ? `${a[0]}/${rel}` : a[0], { withFileTypes: true })) {
            const r = rel ? `${rel}/${e.name}` : e.name;
            const typ = e.isSymbolicLink() ? 'l' : e.isDirectory() ? 'd' : e.isFile() ? 'f' : 'x';
            if (!SAFE.test(e.name)) rows.push('u\t-');
            else rows.push(`${typ}\t${r}`);
            if (typ === 'd' && SAFE.test(e.name)) walk(r);
        }
    };
    walk('');
    out.push(...rows.sort());
} else if (cmd === 'shape') {
    for (const f of a) {
        const b = rd(f);
        if (!b) continue;
        const at = (n) => b.subarray(0, n).toString('latin1').split('\n').length;
        const z = b.indexOf(0);
        if (z >= 0) { emit('nul-byte', f, at(z)); continue; }
        let bad = -1;
        for (let i = 0; i < b.length; i++) if (b[i] < 32 && b[i] !== 9 && b[i] !== 10) { bad = i; break; }
        if (bad >= 0) { emit('text-shape', f, at(bad)); continue; }
        try { new TextDecoder('utf-8', { fatal: true }).decode(b); } catch { emit('text-shape', f, 1); }
    }
} else if (cmd === 'png') {
    const [src, shown, listOut, idatOut, idatLongOut] = a;
    const b = rd(src);
    const types = [];
    let ok = b !== null && b.length >= 33 && b.subarray(0, 8).equals(Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]));
    let w = 0, h = 0;
    let p = 8;
    for (; ok && p + 8 <= b.length;) {
        const len = b.readUInt32BE(p), t = b.subarray(p + 4, p + 8).toString('latin1');
        if (p + 12 + len > b.length) { ok = false; break; }
        types.push(t);
        if (t === 'IHDR' && len >= 8) { w = b.readUInt32BE(p + 8); h = b.readUInt32BE(p + 12); }
        p += 12 + len;
    }
    if (ok && (p !== b.length || types[types.length - 1] !== 'IEND' || !types.includes('IDAT'))) ok = false;
    const printable = (x) => Array.from(x, (c) => (c >= 32 && c <= 126 ? String.fromCharCode(c) : ' ')).join('');
    const texts = [];
    const idatTexts = [];
    const idatLong = [];
    if (b) {
        const idat = [];
        for (let q = 8; q + 8 <= b.length;) {
            const len = b.readUInt32BE(q);
            if (q + 12 + len > b.length) break;
            const t = b.subarray(q + 4, q + 8).toString('latin1');
            if (t === 'PLTE') texts.push(printable(b.subarray(q + 8, q + 8 + len)));
            if (t === 'IDAT') idat.push([q + 8, q + 8 + len]);
            q += 12 + len;
        }
        const rest = Buffer.from(b);
        for (const [s, e] of idat) rest.fill(0, s, e);
        const stream = Buffer.concat(idat.map(([s, e]) => b.subarray(s, e)));
        for (const m of stream.toString('latin1').matchAll(/[\x20-\x7e]{8,}/g)) { idatTexts.push(m[0]); if (m[0].length >= 16) idatLong.push(m[0]); }
        for (const m of rest.toString('latin1').matchAll(/[\x20-\x7e]{8,}/g)) texts.push(m[0]);
    }
    writeFileSync(listOut, `${[...types, ...texts].join('\n')}\n`);
    writeFileSync(idatOut, idatTexts.length ? `${idatTexts.join('\n')}\n` : '');
    writeFileSync(idatLongOut, idatLong.length ? `${idatLong.join('\n')}\n` : '');
    if (!ok) emit('media-shape', shown);
    else {
        if (types.some((t) => !PNG_OK.has(t))) emit('png-chunk', shown);
        if (w !== 1920 || h !== 1080) emit('media-shape', shown);
    }
} else if (cmd === 'mp4') {
    const [src, shown, wide] = a;
    let j = null;
    try { j = JSON.parse(readFileSync(src, 'utf8')); } catch { j = null; }
    if (!j || !Array.isArray(j.streams) || j.streams.length === 0 || !String((j.format && j.format.format_name) || '').split(',').includes('mp4')) emit('media-shape', shown);
    else {
        if (Object.keys((j.format && j.format.tags) || {}).some((k) => !MP4_FMT.has(k))) emit('media-tag', shown);
        for (const s of j.streams) {
            if (Object.entries(s.tags || {}).some(([k, v]) => MP4_STREAM[k] === undefined || MP4_STREAM[k] !== v)) emit('media-tag', shown);
            const sized = wide === 'wide' ? s.width > 0 && s.height > 0 && s.width % 2 === 0 && s.height % 2 === 0 : s.width === 1920 && s.height === 1080;
            if (s.codec_type !== 'video' || s.codec_name !== 'h264' || !sized) emit('media-shape', shown);
        }
    }
} else if (cmd === 'redact') {
    const { redact } = await import(pathToFileURL(a[0]).href);
    for (const f of a.slice(1)) {
        const b = rd(f);
        if (!b) continue;
        b.toString('utf8').split('\n').forEach((l, i) => { if (redact(l) !== l) emit('redact-residue', f, i + 1); });
    }
} else if (cmd === 'gl') {
    const [rep, rc, err, root, ...files] = a;
    const listed = new Set(files);
    let j = null;
    try { j = JSON.parse(rd(rep).toString('utf8')); } catch { j = null; }
    if (!Array.isArray(j) || (rc === '0') !== (j.length === 0)) process.exit(3);
    const got = new Set();
    for (const e of j) {
        const r = e && e.RuleID, p = e && e.File;
        const f = typeof p === 'string' && p.startsWith(`${root}/`) ? p.slice(root.length + 1) : '';
        if (typeof r !== 'string' || !/^\S+$/.test(r) || !listed.has(f)) process.exit(3);
        got.add(`${f}\t${r}`);
    }
    const want = files.filter((f) => !f.endsWith('.png')).reduce((n, f) => n + statSync(f).size, 0);
    const seen = /scanned ~([0-9]+) bytes/.exec(String(rd(err)));
    if (seen && Number(seen[1]) === want) out.push('ok', ...[...got].sort());
    else out.push('slow');
} else if (cmd === 'meta') {
    let m = null;
    try { m = JSON.parse(rd(a[0]).toString('utf8')); } catch { m = null; }
    const cols = (s) => { const x = /^([0-9]+)x[0-9]+$/.exec(String((s && s.size) || '')); return x ? x[1] : '160'; };
    if (m && typeof m.slug === 'string' && SLUG.test(m.slug)) console.log(`slug=${m.slug}`);
    if (m && typeof m.host === 'string' && SLUG.test(m.host)) console.log(`host=${m.host}`);
    console.log(`bcols=${cols(m && m.sides && m.sides.before)}`);
    console.log(`acols=${cols(m && m.sides && m.sides.after)}`);
} else if (cmd === 'hash') {
    const [dir, body] = a;
    const mb = rd(`${dir}/manifest.json`);
    let m = null;
    try { m = JSON.parse(mb.toString('utf8')); } catch { m = null; }
    if (!m || typeof m !== 'object') emit('hash-mismatch', 'manifest.json');
    else {
        for (const side of ['before', 'after']) {
            const S = (m.sides && m.sides[side]) || null;
            if (!S) { emit('hash-mismatch', 'manifest.json'); continue; }
            const th = S.text_hashes || {};
            const want = { 'final.txt': th['final.txt'] };
            for (const [k, v] of Object.entries(th.frames || {})) want[/^[0-9]{5}\.txt$/.test(k) ? `frames/${k}` : `frames/?${k}`] = v;
            let frames = [];
            try { frames = readdirSync(`${dir}/${side}/frames`).filter((n) => n.endsWith('.txt')).map((n) => `frames/${n}`); } catch { frames = []; }
            const disk = new Set(frames);
            if (rd(`${dir}/${side}/final.txt`)) disk.add('final.txt');
            for (const n of new Set([...Object.keys(want), ...disk])) {
                const b = rd(`${dir}/${side}/${n}`);
                if (!disk.has(n) || want[n] === undefined || !b || sha(b) !== want[n]) emit('hash-mismatch', `${side}/${n}`);
            }
            for (const n of ['screenshot.png', 'recording.mp4', 'transcript.txt']) {
                const b = rd(`${dir}/${side}/${n}`);
                const got = b ? sha(b) : null;
                const f = S.files || {}, as = m.assets || {};
                if ((f[n] ?? null) !== got || (as[`${side}-${n}`] ?? null) !== got) emit('hash-mismatch', `${side}/${n}`);
            }
        }
        const ba = rd(`${dir}/before-after.mp4`);
        if (((m.assets || {})['before-after.mp4'] ?? null) !== (ba ? sha(ba) : null)) emit('hash-mismatch', 'before-after.mp4');
        const d = rd(`${dir}/driver.sh`);
        const dblob = d ? blob(d) : null;
        const drv = m.driver || {};
        if (!d || sha(d) !== (m.assets || {})['driver.sh'] || dblob !== drv.blob || dblob !== (((m.sides || {}).before) || {}).driver_blob || dblob !== (((m.sides || {}).after) || {}).driver_blob) emit('hash-mismatch', 'driver.sh');
        const want = sha(mb);
        const quoted = (t) => { const x = /manifest\.json\]\([^)]*\) sha256 `([0-9a-f]{64})`/.exec(t); return x ? x[1] : null; };
        const docs = [['EVIDENCE.md', rd(`${dir}/EVIDENCE.md`), true], ['EVIDENCE.final.md', rd(`${dir}/EVIDENCE.final.md`), false], ['EVIDENCE.final.md', body ? rd(body) : null, false]];
        for (const [name, b, req] of docs) if ((b || req) && (!b || quoted(b.toString('utf8')) !== want)) emit('hash-mismatch', name);
    }
} else if (cmd === 'report') {
    const [man, findings, ok, dest] = a;
    let m = {};
    try { m = JSON.parse(rd(man).toString('utf8')); } catch { m = {}; }
    const list = readFileSync(findings, 'utf8').split('\n').filter(Boolean).map((l) => { const [c, f, n] = l.split('\t'); return { class: c, file: f, line: n ? Number(n) : null }; });
    const str = (v) => (typeof v === 'string' ? v : '');
    const rep = { schema: 1, kind: 'himmel-pr-evidence-gate', ticket: str(m.ticket), slug: str(m.slug), pr: Number.isInteger(m.pr) ? m.pr : 0, base: str(m.base), head: str(m.head), ok: ok === '1', checked_at: new Date().toISOString().replace(/\.[0-9]+Z$/, 'Z'), findings: list };
    const fd = openSync(dest, constants.O_WRONLY | constants.O_CREAT | constants.O_NOFOLLOW | constants.O_NONBLOCK, 0o644);
    try {
        const st = fstatSync(fd);
        if (!st.isFile() || st.nlink !== 1) throw new Error('report target is not a single-link regular file');
        ftruncateSync(fd, 0);
        writeFileSync(fd, `${JSON.stringify(rep, null, 2)}\n`);
    } finally { closeSync(fd); }
}
process.stdout.write(out.length ? `${out.join('\n')}\n` : '');
JS

add_finding() {
    local f="$2"
    case "$f" in ''|*[!A-Za-z0-9._/?-]*) f="<unsafe-name>" ;; esac
    [ "${#f}" -le 120 ] || f="<unsafe-name>"
    case "$1" in
        stray-file|hash-mismatch) if [ "$f" != "<unsafe-name>" ] && ! allowed_file "$f" && name_secretish "$f"; then f="<unsafe-name>"; fi ;;
    esac
    printf '%s\t%s\t%s\n' "$1" "$f" "${3:-}" >> "$FIND" || { : > "$gate_tmp/write-failed"; refuse "scratch-unavailable"; }
}
name_secretish() {
    printf '%s\n' "$1" > "$gate_tmp/name.txt" || return 0
    ! node "$SCAN" -- "$gate_tmp/name.txt" >/dev/null 2>&1
}
ingest() {
    local l cls rest file line
    while IFS= read -r l; do
        cls="${l%% *}"
        [ "$cls" != "$l" ] || continue
        rest="${l#* }"
        line="${rest##*:}"; file="${rest%:*}"
        case "$line" in ''|*[!0-9]*) line=""; file="$rest" ;; esac
        [ "$file" != "$rest" ] || line=""
        case "$file" in b/*|f/*|n/*|m/*) file="${file#?/}" ;; esac
        add_finding "$cls" "$file" "$line"
    done
}
helper() { (cd "$tree" && node "$HELP" "$@" 2>/dev/null); }
helper_ingest() { local o rc; o="$(helper "$@")"; rc=$?; [ "$rc" -eq 0 ] || refuse "scanner-error"; printf '%s\n' "$o" | ingest; }
run_scan() {
    local args=() o rc
    while [ "$1" != "--" ]; do args+=("$1"); shift; done
    shift
    [ $# -gt 0 ] || return 0
    o="$(cd "$tree" && node "$SCAN" ${args[@]+"${args[@]}"} "$@" 2>/dev/null)"; rc=$?
    case "$rc" in 0) ;; 1) [ -n "$o" ] || refuse "scanner-error"; printf '%s\n' "$o" | ingest ;; *) refuse "scanner-error" ;; esac
}

allowed_file() {
    case "$1" in
        driver.sh|manifest.json|release-notes.md|EVIDENCE.md|EVIDENCE.final.md|gate.json|published.json|before-after.mp4) return 0 ;;
        before/screenshot.png|before/recording.mp4|before/transcript.txt|before/final.txt) return 0 ;;
        after/screenshot.png|after/recording.mp4|after/transcript.txt|after/final.txt) return 0 ;;
        before/frames/[0-9][0-9][0-9][0-9][0-9].txt|after/frames/[0-9][0-9][0-9][0-9][0-9].txt) return 0 ;;
    esac
    return 1
}
TEXTS="$gate_tmp/texts.list"
: > "$TEXTS"
list_out="$(helper list "$bundle")" || refuse "scanner-error"
: > "$gate_tmp/entries.list"
[ -z "$list_out" ] || printf '%s\n' "$list_out" > "$gate_tmp/entries.list" || refuse "scratch-unavailable"
while IFS="$(printf '\t')" read -r typ rel; do
    case "$typ" in
        d) case "$rel" in before|after|before/frames|after/frames) ;; *) add_finding stray-file "$rel" ;; esac ;;
        f)
            if ! allowed_file "$rel"; then add_finding stray-file "$rel"
            else
                case "$rel" in *.png|*.mp4) ;; *)
                    mkdir -p "$tree/b/$(dirname "$rel")" && cat "$bundle/$rel" > "$tree/b/$rel" 2>/dev/null || refuse "scratch-unavailable"
                    printf 'b/%s\n' "$rel" >> "$TEXTS" || refuse "scratch-unavailable" ;;
                esac
            fi ;;
        u) add_finding stray-file "<unsafe-name>" ;;
        *) add_finding stray-file "$rel" ;;
    esac
done < "$gate_tmp/entries.list"
if [ -n "$final_body" ]; then
    cat "$final_body" > "$tree/f/EVIDENCE.final.md" 2>/dev/null || refuse "scratch-unavailable"
    printf 'f/EVIDENCE.final.md\n' >> "$TEXTS" || refuse "scratch-unavailable"
fi

for side in before after; do
    if [ -f "$bundle/$side/screenshot.png" ] && [ ! -L "$bundle/$side/screenshot.png" ]; then
        mkdir -p "$tree/b/$side" "$tree/n/$side" "$tree/m/$side"
        helper_ingest png "$bundle/$side/screenshot.png" "$side/screenshot.png" "$tree/b/$side/screenshot.png" "$tree/n/$side/screenshot.png" "$tree/m/$side/screenshot.png"
        printf 'b/%s/screenshot.png\nn/%s/screenshot.png\nm/%s/screenshot.png\n' "$side" "$side" "$side" >> "$TEXTS" || refuse "scratch-unavailable"
    fi
    if [ -f "$bundle/$side/recording.mp4" ] && [ ! -L "$bundle/$side/recording.mp4" ]; then
        mkdir -p "$tree/b/$side"
        if (cd "$bundle/$side" && ffprobe -v error -show_format -show_streams -of json recording.mp4 > "$tree/b/$side/recording.mp4" 2>/dev/null); then
            helper_ingest mp4 "$tree/b/$side/recording.mp4" "$side/recording.mp4"
        else
            : > "$tree/b/$side/recording.mp4"
            add_finding media-shape "$side/recording.mp4"
        fi
        printf 'b/%s/recording.mp4\n' "$side" >> "$TEXTS" || refuse "scratch-unavailable"
    fi
done
if [ -f "$bundle/before-after.mp4" ] && [ ! -L "$bundle/before-after.mp4" ]; then
    mkdir -p "$tree/b"
    if (cd "$bundle" && ffprobe -v error -show_format -show_streams -of json before-after.mp4 > "$tree/b/before-after.mp4" 2>/dev/null); then
        helper_ingest mp4 "$tree/b/before-after.mp4" "before-after.mp4" wide
    else
        : > "$tree/b/before-after.mp4"
        add_finding media-shape "before-after.mp4"
    fi
    printf 'b/before-after.mp4\n' >> "$TEXTS" || refuse "scratch-unavailable"
fi

ALL=()
while IFS= read -r l; do ALL+=("$l"); done < "$TEXTS"
if [ "${#ALL[@]}" -gt 0 ]; then
    shape_out="$(helper shape "${ALL[@]}")" || refuse "scanner-error"
    printf '%s\n' "$shape_out" | ingest
    printf '%s\n' "$shape_out" | while IFS= read -r l; do [ -n "$l" ] || continue; r="${l#* }"; printf '%s\n' "${r%:*}"; done > "$gate_tmp/bad.list"
else
    : > "$gate_tmp/bad.list"
fi
FILES=()
FRAMES_B=()
FRAMES_A=()
for l in ${ALL[@]+"${ALL[@]}"}; do
    grep -qxF -- "$l" "$gate_tmp/bad.list" && continue
    FILES+=("$l")
    case "$l" in
        b/before/final.txt|b/before/frames/*.txt) FRAMES_B+=("$l") ;;
        b/after/final.txt|b/after/frames/*.txt) FRAMES_A+=("$l") ;;
    esac
done
OTHERS=()
NOISE=()
LONGRUNS=()
for l in ${FILES[@]+"${FILES[@]}"}; do
    case "$l" in b/before/final.txt|b/before/frames/*.txt|b/after/final.txt|b/after/frames/*.txt) ;; n/*) NOISE+=("$l") ;; m/*) LONGRUNS+=("$l") ;; *) OTHERS+=("$l") ;; esac
done

slug="" host="" bcols=160 acols=160
if [ -f "$bundle/manifest.json" ]; then
    meta_out="$(helper meta "$bundle/manifest.json")" || refuse "scanner-error"
    while IFS='=' read -r k v; do
        case "$k" in slug) slug="$v" ;; host) host="$v" ;; bcols) bcols="$v" ;; acols) acols="$v" ;; esac
    done <<EOF
$meta_out
EOF
fi
sh_args=()
[ -z "$slug" ] || sh_args+=(--slug "$slug")
[ -z "$host" ] || sh_args+=(--host "$host")

[ ! -f "$tree/b/driver.sh" ] || run_scan --driver ${sh_args[@]+"${sh_args[@]}"} -- b/driver.sh
run_scan ${sh_args[@]+"${sh_args[@]}"} -- ${OTHERS[@]+"${OTHERS[@]}"}
run_scan --no-entropy ${sh_args[@]+"${sh_args[@]}"} -- ${NOISE[@]+"${NOISE[@]}"}
run_scan ${sh_args[@]+"${sh_args[@]}"} --cols "$bcols" -- ${FRAMES_B[@]+"${FRAMES_B[@]}"}
run_scan ${sh_args[@]+"${sh_args[@]}"} --cols "$acols" -- ${FRAMES_A[@]+"${FRAMES_A[@]}"}

gl_per_file() {
    local l r rc g gl_n=0
    for l in ${FILES[@]+"${FILES[@]}"}; do
        gl_n=$((gl_n + 1))
        { bash "$ROOT/scripts/handover/chief-kit/bucket-gitleaks.sh" --config "$ROOT/.gitleaks.toml" "$tree/$l" > "$gate_tmp/gl.$gl_n.out" 2>/dev/null; printf '%s\n' "$?" > "$gate_tmp/gl.$gl_n.rc"; } &
        [ $((gl_n % 8)) -ne 0 ] || wait
    done
    wait
    gl_n=0
    for l in ${FILES[@]+"${FILES[@]}"}; do
        gl_n=$((gl_n + 1))
        rc="$(cat "$gate_tmp/gl.$gl_n.rc" 2>/dev/null)"; g="$(cat "$gate_tmp/gl.$gl_n.out" 2>/dev/null)"
        case "$rc" in
            0) ;;
            1) case "$g" in "GITLEAKS FINDING "?*) ;; *) refuse "scanner-error" ;; esac
               for r in $(printf '%s\n' "${g#GITLEAKS FINDING }" | tr ',' ' '); do add_finding "gitleaks:$r" "${l#?/}"; done ;;
            *) refuse "tool-missing gitleaks" ;;
        esac
    done
}
if [ "${#FILES[@]}" -gt 0 ]; then
    gl_dir="$gate_tmp/scan"
    mkdir "$gl_dir" || refuse "scratch-unavailable"
    for l in "${FILES[@]}"; do
        [ -d "$gl_dir/${l%/*}" ] || mkdir -p "$gl_dir/${l%/*}" || refuse "scratch-unavailable"
        cat "$tree/$l" > "$gl_dir/$l" 2>/dev/null || refuse "scratch-unavailable"
    done
    [ "$(find "$gl_dir" -type f | wc -l)" -eq "${#FILES[@]}" ] || refuse "scratch-unavailable"
    gitleaks detect --no-git --no-banner --redact -f json -r "$gate_tmp/gl.json" --config "$ROOT/.gitleaks.toml" --source "$gl_dir" >/dev/null 2>"$gate_tmp/gl.err"
    gl_rc=$?
    case "$gl_rc" in 0|1) ;; *) refuse "tool-missing gitleaks" ;; esac
    gl_out="$(helper gl "$gate_tmp/gl.json" "$gl_rc" "$gate_tmp/gl.err" "$gl_dir" "${FILES[@]}")" || refuse "scanner-error"
    case "$gl_out" in
        slow) gl_per_file ;;
        ok*)
            printf '%s\n' "$gl_out" > "$gate_tmp/gl.found" || refuse "scratch-unavailable"
            for l in "${FILES[@]}"; do
                while IFS="$(printf '\t')" read -r f r; do
                    [ "$f" != "$l" ] || add_finding "gitleaks:$r" "${l#?/}"
                done < "$gate_tmp/gl.found" || refuse "scratch-unavailable"
            done ;;
        *) refuse "scanner-error" ;;
    esac
fi

if [ "${#FILES[@]}" -gt 0 ]; then
    unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR
    git init -q --template= "$tree" >/dev/null 2>&1 || refuse "scratch-unavailable"
    (cd "$tree" && git add -A >/dev/null 2>&1) || refuse "scanner-error"
    lc="$(cd "$tree" && bash "$ROOT/scripts/guardrails/leak-classes.sh" --files "${FILES[@]}" 2>/dev/null)"; rc=$?
    case "$rc" in
        0) ;;
        1) lc_parsed="$(printf '%s\n' "$lc" | while IFS= read -r l; do
               if [[ $l =~ ^([a-z][a-z-]*)\ ([^:\ ]+):([0-9]+): ]]; then printf '%s %s:%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"; fi
           done)"
           [ -n "$lc_parsed" ] || refuse "scanner-error"
           printf '%s\n' "$lc_parsed" | ingest ;;
        *) refuse "scanner-error" ;;
    esac
fi

idf="$gate_tmp/identity.txt"
: > "$idf"
[ -z "${EVIDENCE_IDENTITY_EXTRA:-}" ] || { [ -f "$EVIDENCE_IDENTITY_EXTRA" ] && [ -r "$EVIDENCE_IDENTITY_EXTRA" ]; } || refuse "identity-unreadable"
[ -z "${HIMMEL_LEAK_DENYLIST:-}" ] || { [ -f "$HIMMEL_LEAK_DENYLIST" ] && [ -r "$HIMMEL_LEAK_DENYLIST" ]; } || refuse "identity-unreadable"
{
    id -un 2>/dev/null
    uname -n 2>/dev/null
    command -v hostname >/dev/null 2>&1 && hostname 2>/dev/null
    getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6
    printf '%s\n' "${HOME:-}"
    git -C "$ROOT" config user.name 2>/dev/null
    git -C "$ROOT" config user.email 2>/dev/null
    ( . "$ROOT/scripts/lib/handover-path.sh" 2>/dev/null && handover_root 2>/dev/null )
    bash "$ROOT/scripts/handover/chief-kit/vault-status.sh" --path 2>/dev/null
    dl="${HIMMEL_LEAK_DENYLIST:-${HOME:-}/.claude/himmel-leak-denylist.txt}"
    [ -r "$dl" ] && grep -v '^[[:space:]]*\(#\|$\)' "$dl"
    # read-sink-ok: local identity-canary list for redaction matcher; contents are never printed or exported
    [ -n "${EVIDENCE_IDENTITY_EXTRA:-}" ] && [ -r "$EVIDENCE_IDENTITY_EXTRA" ] && cat "$EVIDENCE_IDENTITY_EXTRA"
} 2>/dev/null | awk 'NF' > "$idf" || refuse "scratch-unavailable"
run_scan --identity "$idf" -- ${OTHERS[@]+"${OTHERS[@]}"} ${LONGRUNS[@]+"${LONGRUNS[@]}"}
run_scan --identity "$idf" --cols "$bcols" -- ${FRAMES_B[@]+"${FRAMES_B[@]}"}
run_scan --identity "$idf" --cols "$acols" -- ${FRAMES_A[@]+"${FRAMES_A[@]}"}

[ "${#FILES[@]}" -eq 0 ] || helper_ingest redact "$ROOT/scripts/handover/chief-kit/redact.mjs" "${FILES[@]}"

if [ -f "$bundle/manifest.json" ]; then
    hash_out="$(node "$HELP" hash "$bundle" ${final_body:+"$tree/f/EVIDENCE.final.md"} 2>/dev/null)" || refuse "scanner-error"
    printf '%s\n' "$hash_out" | ingest
else
    add_finding hash-mismatch manifest.json
fi

[ ! -e "$gate_tmp/write-failed" ] || refuse "scratch-unavailable"
awk '!seen[$0]++' "$FIND" > "$gate_tmp/findings.uniq" || refuse "scanner-error"
FIND="$gate_tmp/findings.uniq"
ok=1
[ -s "$FIND" ] && ok=0
if [ -n "$report" ]; then
    report_dir="$(cd "$(dirname "$report")" 2>/dev/null && pwd -P)" || refuse "report-unwritable"
    case "$report_dir/$(basename "$report")" in "$bundle/gate.json") ;; "$bundle"/*) refuse "report-unwritable" ;; esac
    node "$HELP" report "$bundle/manifest.json" "$FIND" "$ok" "$report" 2>/dev/null || refuse "report-unwritable"
fi
if [ "$ok" -eq 1 ]; then
    printf 'EVIDENCE-GATE ok\n'
    exit 0
fi
while IFS="$(printf '\t')" read -r cls file line; do
    if [ -n "$line" ]; then printf 'EVIDENCE-GATE FINDING %s %s:%s\n' "$cls" "$file" "$line"; else printf 'EVIDENCE-GATE FINDING %s %s\n' "$cls" "$file"; fi
done < "$FIND"
exit 1
