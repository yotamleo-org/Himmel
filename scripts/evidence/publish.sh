#!/usr/bin/env bash
# publish.sh - publishes a built PR evidence bundle to the evidence host and the PR comment (D8).
#   publish.sh --bundle <dir> [--test-gh <dir> [--pin-ref <ref>]]
# shellcheck disable=SC2015
set -u

SELF="${BASH_SOURCE[0]}"
case "$SELF" in /*) ;; *) SELF="$PWD/$SELF" ;; esac
HERE="${SELF%/*}"

refuse() { printf 'EVIDENCE-REFUSED %s\n' "$1" >&2; exit "${2:-2}"; }
reject() { refuse "$1" 1; }
usage() { printf 'usage: publish.sh --bundle <dir> [--test-gh <dir> [--pin-ref <ref>]]\n' >&2; exit 2; }

case "${OSTYPE:-}" in linux*) ;; *) refuse "platform: Linux only" ;; esac

# shellcheck source=../lib/session-lane.sh
. "$HERE/../lib/session-lane.sh" 2>/dev/null || refuse "toolchain-not-main scripts/lib/session-lane.sh"
if lane_sig="$(session_lane_signal)"; then
    [ "${CODEX_EXTERNAL_WRITES_OK:-}" = 1 ] || refuse "lane $lane_sig"
fi

sysbin() {
    local d
    for d in /usr/bin /bin; do
        [ -x "$d/$1" ] && { printf '%s\n' "$d/$1"; return 0; }
    done
    return 1
}

tmode=0
for a in "$@"; do [ "$a" = --test-gh ] && tmode=1; done
want_path=/usr/local/bin:/usr/bin:/bin
seams="TMPDIR EVIDENCE_STATE_DIR EVIDENCE_RUN_DIR EVIDENCE_IDENTITY_EXTRA HIMMEL_LEAK_DENYLIST HIMMEL_TMP_ROOT HIMMEL_TMP_FSTYPE_UNKNOWN GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM"
allowed=" PATH HOME LANG PWD SHLVL _ OLDPWD "
[ "$tmode" -eq 0 ] || allowed="$allowed$seams "
ENVB="$(sysbin env)" || refuse "tool-missing env"
GETENT="$(sysbin getent)" || refuse "tool-missing getent"
IDB="$(sysbin id)" || refuse "tool-missing id"
CUTB="$(sysbin cut)" || refuse "tool-missing cut"
pw_home="$("$GETENT" passwd "$("$IDB" -u)" | "$CUTB" -d: -f6)"
[ -n "$pw_home" ] || refuse "scratch-unavailable"
need=0
for n in $(compgen -e); do
    case "$allowed" in *" $n "*) ;; *) need=1 ;; esac
done
[ "${PATH:-}" = "$want_path" ] || need=1
[ "${LANG:-}" = C.UTF-8 ] || need=1
if [ "$tmode" -eq 1 ]; then
    [ -n "${HOME:-}" ] || need=1
    home_v="${HOME:-$pw_home}"
else
    [ "${HOME:-}" = "$pw_home" ] || need=1
    home_v="$pw_home"
fi
if [ "$need" -eq 1 ]; then
    reexec=(PATH="$want_path" HOME="$home_v" LANG=C.UTF-8)
    if [ "$tmode" -eq 1 ]; then
        for n in $seams; do
            v="${!n:-}"
            [ -z "$v" ] || reexec+=("$n=$v")
        done
    fi
    exec "$ENVB" -i "${reexec[@]}" "$BASH" "$SELF" "$@"
fi
printf 'EVIDENCE-ENV %s\n' "$(compgen -e | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')" >&2

bundle="" test_gh="" pin_ref=""
while [ $# -gt 0 ]; do
    case "$1" in
        --bundle) [ $# -ge 2 ] || usage; bundle="$2"; shift 2 ;;
        --test-gh) [ $# -ge 2 ] || usage; test_gh="$2"; shift 2 ;;
        --pin-ref) [ $# -ge 2 ] || usage; pin_ref="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$bundle" ] || usage
[ -z "$pin_ref" ] || [ -n "$test_gh" ] || usage
[ -z "$pin_ref" ] || [[ $pin_ref =~ ^[A-Za-z0-9._/@^~-]+$ ]] || usage

ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" || ROOT=""
[ -n "$ROOT" ] || refuse "toolchain-not-main scripts/evidence/publish.sh"
for t in node git; do command -v "$t" >/dev/null 2>&1 || refuse "tool-missing $t"; done

default_pin=refs/remotes/origin/main
pin="${pin_ref:-$default_pin}"
git -C "$ROOT" rev-parse -q --verify "$pin^{commit}" >/dev/null 2>&1 || refuse "toolchain-not-main $pin"
pin_commit="$(git -C "$ROOT" rev-parse "$pin^{commit}")"
for p in scripts/evidence/record.sh scripts/evidence/render.mjs scripts/evidence/secret-scan.mjs scripts/evidence/gate.sh \
    scripts/evidence/compose.mjs scripts/evidence/publish.sh scripts/evidence/prove.sh \
    scripts/handover/chief-kit/redact.mjs scripts/handover/chief-kit/bucket-gitleaks.sh scripts/guardrails/leak-classes.sh \
    scripts/lib/session-lane.sh scripts/lib/himmel-tmp.sh scripts/lib/pr-poll-own-comment.sh scripts/lib/prim.sh scripts/hooks/lib/hook-jq.sh .gitleaks.toml; do
    here_has=0
    [ -e "$ROOT/$p" ] && here_has=1
    pin_blob="$(git -C "$ROOT" rev-parse -q --verify "$pin_commit:$p" 2>/dev/null)" || pin_blob=""
    [ "$here_has" -eq 0 ] && [ -z "$pin_blob" ] && continue
    [ "$here_has" -eq 1 ] && [ -n "$pin_blob" ] || refuse "toolchain-not-main $p"
    [ "$(git -C "$ROOT" hash-object --no-filters -- "$ROOT/$p" 2>/dev/null)" = "$pin_blob" ] || refuse "toolchain-not-main $p"
done

real_dir=""
if [ -n "$test_gh" ]; then
    bases=()
    for val in "${TMPDIR:-}" "${EVIDENCE_RUN_DIR:-}"; do
        [ -n "$val" ] && [ -d "$val" ] || continue
        base="$(cd "$val" 2>/dev/null && pwd -P)"
        [ -n "$base" ] && [ "$base" != "/" ] && bases+=("$base")
    done
    [ "${#bases[@]}" -gt 0 ] || refuse "invalid-test-gh"
    [ -d "$test_gh" ] && [ ! -L "$test_gh" ] || refuse "invalid-test-gh"
    real_dir="$(cd "$test_gh" 2>/dev/null && pwd -P)"
    [ -n "$real_dir" ] || refuse "invalid-test-gh"
    inside=0
    for base in "${bases[@]}"; do
        case "$real_dir" in "$base"/*) inside=1 ;; esac
    done
    [ "$inside" -eq 1 ] || refuse "invalid-test-gh"
    bad_entries="$(find "$real_dir" \( -type l -o \( -type f -perm /111 \) -o \( ! -type d ! -type f \) \) 2>/dev/null)" || refuse "invalid-test-gh"
    [ -z "$bad_entries" ] || refuse "invalid-test-gh"
fi

[ -d "$bundle" ] && [ ! -L "$bundle" ] || usage
bundle="$(cd "$bundle" 2>/dev/null && pwd -P)"
[ -n "$bundle" ] || usage

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
run=""
tid_pending=""
ATTACH_BODY="Uploading the side-by-side video for the evidence comment. (upload ${RANDOM}${RANDOM}-$$)"
cleanup() {
    [ -z "$tid_pending" ] || tp comment_delete "$slug" "$tid_pending" >/dev/null 2>&1
    if [ -n "${run:-}" ] && [ -d "$run" ] && [ ! -L "$run" ] && [ -O "$run" ]; then
        find "$run" -type d -exec chmod u+rwx -- {} \; 2>/dev/null || true
        find "$run" ! -type l -exec chmod u+rwX -- {} + 2>/dev/null || true
        rm -rf -- "$run"
    fi
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM

if [ -n "${EVIDENCE_RUN_DIR:-}" ]; then
    himmel_tmp_ram "$EVIDENCE_RUN_DIR" && refuse "scratch-unavailable"
    { [ -d "$EVIDENCE_RUN_DIR" ] || (umask 077 && mkdir -p "$EVIDENCE_RUN_DIR") 2>/dev/null; } || refuse "scratch-unavailable"
    run_root="$(cd "$EVIDENCE_RUN_DIR" 2>/dev/null && pwd -P)"
    [ -n "$run_root" ] && [ -d "$EVIDENCE_RUN_DIR" ] && [ ! -L "$EVIDENCE_RUN_DIR" ] && [ -O "$run_root" ] && ! himmel_tmp_ram "$run_root" || refuse "scratch-unavailable"
    raw_run="$(mktemp -d "${run_root%/}/himmel-evidence.XXXXXX" 2>/dev/null)" || raw_run="" # prim-ok: run_root was just checked to be an owned disk dir
else
    raw_run="$(himmel_tmp_mkdir himmel-evidence)" || raw_run=""
fi
run="$raw_run"
[ -n "$raw_run" ] && [ -d "$raw_run" ] && [ ! -L "$raw_run" ] && [ -O "$raw_run" ] || refuse "scratch-unavailable"
canon_run="$(cd "$raw_run" 2>/dev/null && pwd -P)"
[ -n "$canon_run" ] && [ -O "$canon_run" ] && ! himmel_tmp_ram "$canon_run" || refuse "scratch-unavailable"
run="$canon_run"
(umask 077 && mkdir "$run/scratch" "$run/final") 2>/dev/null || refuse "scratch-unavailable"
[ -d "$run/scratch" ] && [ ! -L "$run/scratch" ] && [ -O "$run/scratch" ] || refuse "scratch-unavailable"
export TMPDIR="$run/scratch"
umask 077

PUB="$run/scratch/pub.mjs"
cat > "$PUB" <<'JSPUB'
import { readFileSync, writeFileSync, readdirSync, lstatSync, mkdirSync, chmodSync, copyFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
const sha = (b) => createHash('sha256').update(b).digest('hex');
const blob = (b) => createHash('sha1').update(`blob ${b.length}\0`).update(b).digest('hex');
const rj = (p) => { try { return JSON.parse(readFileSync(p, 'utf8')); } catch { return null; } };
const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const SAFE = /^[A-Za-z0-9._-]+$/;
const FIXTURE = /^fixture-[A-Za-z0-9._-]+\/fixture-[A-Za-z0-9._-]+$/;
const FILES = ['screenshot.png', 'recording.mp4', 'transcript.txt'];
const UPLOAD = ['before-screenshot.png', 'before-recording.mp4', 'before-transcript.txt', 'after-screenshot.png', 'after-recording.mp4', 'after-transcript.txt', 'driver.sh', 'manifest.json', 'before-after.mp4'];
const INLINE = /^https:\/\/github\.com\/user-attachments\/assets\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const refuse = (t, c = 1) => { process.stderr.write(`EVIDENCE-REFUSED ${t}\n`); process.exit(c); };
const shown = (r) => (SAFE.test(r.split('/').pop()) && r.length < 120 ? r : '<unsafe-name>');
const [cmd, ...a] = process.argv.slice(2);

if (cmd === 'sha') {
    process.stdout.write(`${sha(readFileSync(a[0]))}\n`);
} else if (cmd === 'snap') {
    const [src, dst] = a;
    const top = new Set(['driver.sh', 'manifest.json', 'release-notes.md', 'EVIDENCE.md', 'before-after.mp4']);
    const out = new Set(['EVIDENCE.final.md', 'gate.json', 'published.json']);
    const side = new Set(['screenshot.png', 'recording.mp4', 'transcript.txt', 'final.txt']);
    const dirs = [];
    mkdirSync(dst, { mode: 0o700 });
    dirs.push(dst);
    const put = (rel, kind) => {
        const st = lstatSync(join(src, rel));
        if (kind === 'd') {
            if (!st.isDirectory() || st.isSymbolicLink()) refuse(`stray-file ${shown(rel)}`);
            mkdirSync(join(dst, rel), { mode: 0o700 });
            dirs.push(join(dst, rel));
        } else {
            if (!st.isFile() || st.isSymbolicLink()) refuse(`stray-file ${shown(rel)}`);
            writeFileSync(join(dst, rel), readFileSync(join(src, rel)), { mode: 0o600 });
            chmodSync(join(dst, rel), 0o444);
        }
    };
    for (const e of readdirSync(src)) {
        const st = lstatSync(join(src, e));
        if (out.has(e)) {
            if (!st.isFile() || st.isSymbolicLink()) refuse(`stray-file ${shown(e)}`);
            continue;
        }
        if (top.has(e)) { put(e, 'f'); continue; }
        if (e === 'before' || e === 'after') {
            if (!st.isDirectory() || st.isSymbolicLink()) refuse(`stray-file ${shown(e)}`);
            put(e, 'd');
            for (const f of readdirSync(join(src, e))) {
                const rel = `${e}/${f}`;
                if (side.has(f)) put(rel, 'f');
                else if (f === 'frames') {
                    put(rel, 'd');
                    for (const g of readdirSync(join(src, rel))) {
                        if (/^[0-9]{5}\.txt$/.test(g)) put(`${rel}/${g}`, 'f');
                        else refuse(`stray-file ${shown(`${rel}/${g}`)}`);
                    }
                } else refuse(`stray-file ${shown(rel)}`);
            }
            continue;
        }
        refuse(`stray-file ${shown(e)}`);
    }
    for (const d of dirs.reverse()) chmodSync(d, 0o500);
} else if (cmd === 'elig') {
    const [snap, mode] = a;
    const m = rj(join(snap, 'manifest.json'));
    if (!isObj(m) || !isObj(m.sides) || !isObj(m.sides.before) || !isObj(m.sides.after)) refuse('manifest-shape');
    const real = mode === 'real';
    const slug = typeof m.slug === 'string' ? m.slug : '';
    const host = typeof m.host === 'string' ? m.host : '';
    const ticket = typeof m.ticket === 'string' ? m.ticket : '';
    if (real ? (slug !== 'yotamleo-org/Himmel' || host !== 'yotamleo-org/himmel-evidence') : (!FIXTURE.test(slug) || !FIXTURE.test(host))) refuse('slug'); // env-literal-ok: real mode is bound to the one evidence host and source repo by design
    const isTest = /^TEST-[0-9]+$/.test(ticket);
    if (real ? isTest : !isTest) refuse('ticket');
    const { before, after } = m.sides;
    for (const k of ['sandbox', 'toolchain', 'test']) if (m[k] !== before[k] || m[k] !== after[k]) refuse('stamp-mismatch');
    if (m.sandbox !== 'bwrap') refuse('unsandboxed');
    if (real && !/^main@[0-9a-f]{40}$/.test(String(m.toolchain))) refuse('toolchain-test');
    if (real && m.test !== false) refuse('test-bundle');
} else if (cmd === 'stage') {
    const [snap, up, want, copy] = a;
    const m = rj(join(snap, 'manifest.json'));
    if (!isObj(m)) refuse('manifest-shape');
    if (copy === 'copy') {
        mkdirSync(up, { mode: 0o700 });
        const map = { 'driver.sh': 'driver.sh', 'manifest.json': 'manifest.json', 'before-after.mp4': 'before-after.mp4' };
        for (const s of ['before', 'after']) for (const f of FILES) map[`${s}-${f}`] = `${s}/${f}`;
        for (const n of UPLOAD) {
            writeFileSync(join(up, n), readFileSync(join(snap, map[n])), { mode: 0o600 });
            chmodSync(join(up, n), 0o444);
        }
    }
    const have = readdirSync(up).sort();
    if (have.join() !== [...UPLOAD].sort().join()) refuse('stray-file upload');
    const bytes = (n) => readFileSync(join(up, n));
    for (const s of ['before', 'after']) {
        for (const f of FILES) {
            const n = `${s}-${f}`;
            const h = sha(bytes(n));
            if (h !== (m.assets || {})[n] || h !== (((m.sides || {})[s] || {}).files || {})[f]) refuse(`hash-mismatch ${n}`);
        }
    }
    if (sha(bytes('before-after.mp4')) !== (m.assets || {})['before-after.mp4']) refuse('hash-mismatch before-after.mp4');
    const d = bytes('driver.sh');
    const b = blob(d);
    if (sha(d) !== (m.assets || {})['driver.sh'] || b !== (m.driver || {}).blob || b !== m.sides.before.driver_blob || b !== m.sides.after.driver_blob) refuse('hash-mismatch driver.sh');
    const mh = sha(bytes('manifest.json'));
    const q = /manifest\.json\]\([^)]*\) sha256 `([0-9a-f]{64})`/.exec(readFileSync(join(snap, 'EVIDENCE.md'), 'utf8'));
    if (mh !== want || !q || q[1] !== mh) refuse('hash-mismatch manifest.json');
} else if (cmd === 'final') {
    const [snap, dest, inline] = a;
    const m = rj(join(snap, 'manifest.json'));
    let bad = false;
    if (inline && !INLINE.test(inline)) refuse('inline-url');
    const body = readFileSync(join(snap, 'EVIDENCE.md'), 'utf8').replace(/\{\{asset:([^}]*)\}\}/g, (_, n) => {
        if (!UPLOAD.includes(n)) { bad = true; return ''; }
        if (inline && n === 'before-after.mp4') return inline;
        return `https://github.com/${m.host}/releases/download/${m.tag}/${n}`;
    });
    if (bad) refuse('placeholder');
    const urls = body.match(/https:\/\/github\.com\/user-attachments\/[^\s)]*/g) || [];
    if (inline ? urls.length !== 1 || urls[0] !== inline : urls.length > 0) refuse('inline-url');
    writeFileSync(dest, body, { mode: 0o600 });
} else if (cmd === 'pr') {
    const j = rj(a[0]);
    if (!isObj(j)) process.exit(1);
    const f = (v) => (typeof v === 'string' ? v : '');
    process.stdout.write(`${[f(j.state), j.isCrossRepository === false ? 'false' : 'true', f(j.baseRefOid), f(j.headRefOid), f(j.title).split('\n')[0]].join('\n')}\n`);
} else if (cmd === 'login') {
    const j = rj(a[0]);
    const l = isObj(j) && typeof j.login === 'string' ? j.login : '';
    if (!/^[A-Za-z0-9-]+$/.test(l)) process.exit(1);
    process.stdout.write(`${l}\n`);
} else if (cmd === 'nonempty') {
    const j = rj(a[0]);
    process.exit(Array.isArray(j) && j.length > 0 ? 0 : 1);
} else if (cmd === 'assets') {
    const j = rj(a[0]);
    for (const x of isObj(j) && Array.isArray(j.assets) ? j.assets : []) if (x && typeof x.name === 'string' && SAFE.test(x.name)) process.stdout.write(`${x.name}\n`);
} else if (cmd === 'count') {
    const j = rj(a[0]);
    process.stdout.write(`${Array.isArray(j) ? j.length : 0}\n`);
} else if (cmd === 'pick') {
    const [login, ...files] = a;
    let best = 0;
    for (const f of files) {
        const j = rj(f);
        for (const c of Array.isArray(j) ? j : []) {
            if (isObj(c) && isObj(c.user) && c.user.login === login && typeof c.body === 'string' && c.body.includes('<!-- himmel:evidence-') && Number.isInteger(c.id) && c.id > best) best = c.id;
        }
    }
    process.stdout.write(best ? `${best}\n` : '\n');
} else if (cmd === 'comment-json') {
    writeFileSync(a[1], JSON.stringify({ body: readFileSync(a[0], 'utf8') }), { mode: 0o600 });
} else if (cmd === 'strays') {
    const [login, text, ...files] = a;
    for (const f of files) {
        const j = rj(f);
        for (const c of Array.isArray(j) ? j : []) {
            if (isObj(c) && isObj(c.user) && c.user.login === login && typeof c.body === 'string' && c.body.startsWith(text) && !c.body.includes('<!-- himmel:evidence-') && Number.isInteger(c.id)) process.stdout.write(`${c.id}\n`);
        }
    }
} else if (cmd === 'attach-id') {
    const x = /#issuecomment-([0-9]+)\s*$/.exec(readFileSync(a[0], 'utf8'));
    if (!x) process.exit(1);
    process.stdout.write(`${x[1]}\n`);
} else if (cmd === 'attach-url') {
    const j = rj(a[0]);
    const x = isObj(j) && typeof j.body === 'string' ? /https:\/\/github\.com\/user-attachments\/assets\/[0-9a-f-]{36}(?![0-9a-zA-Z-])/.exec(j.body) : null;
    if (!x || !INLINE.test(x[0])) process.exit(1);
    process.stdout.write(`${x[0]}\n`);
} else if (cmd === 'cid') {
    const j = rj(a[0]);
    if (!isObj(j) || !Number.isInteger(j.id) || j.id < 1) process.exit(1);
    process.stdout.write(`${j.id}\n`);
} else if (cmd === 'readback') {
    const [file, marker, want, id] = a;
    const j = rj(file);
    if (!isObj(j) || j.id !== Number(id) || typeof j.body !== 'string') refuse('readback');
    const lines = j.body.split('\n').filter((l) => l.trim() !== '');
    if (lines[lines.length - 1] !== marker || j.body.split(marker).length !== 2) refuse('readback-marker');
    if (!j.body.includes(want)) refuse('readback-digest');
    const assoc = typeof j.author_association === 'string' ? j.author_association : '';
    if (!['OWNER', 'MEMBER', 'COLLABORATOR'].includes(assoc)) refuse('readback-association');
    if (typeof j.html_url !== 'string' || !j.html_url) refuse('readback');
    process.stdout.write(`${assoc}\n${j.html_url}\n`);
} else if (cmd === 'published') {
    const [snap, assoc, url, id, dest, pr, want] = a;
    const m = rj(join(snap, 'manifest.json'));
    const assets = {};
    for (const n of UPLOAD) assets[n] = n === 'manifest.json' ? want : m.assets[n];
    const p = {
        schema: 1, kind: 'himmel-pr-evidence-published', ticket: m.ticket, slug: m.slug, pr: Number(pr), head: m.head, host: m.host, tag: m.tag,
        manifest_sha256: want, assets, comment_id: Number(id), comment_url: url, author_association: assoc, toolchain: m.toolchain, gate_ok: true,
        test: m.test, published_at: new Date().toISOString().replace(/\.[0-9]+Z$/, 'Z'),
    };
    writeFileSync(dest, `${JSON.stringify(p, null, 2)}\n`, { mode: 0o600 });
} else if (cmd === 'field') {
    const j = rj(a[0]);
    let v = j;
    for (const k of a[1].split('.')) v = isObj(v) ? v[k] : undefined;
    process.stdout.write(`${typeof v === 'string' || typeof v === 'number' ? v : ''}\n`);
}
JSPUB

GHFX="$run/scratch/ghfx.mjs"
cat > "$GHFX" <<'JSGHFX'
import { readFileSync, writeFileSync, appendFileSync, existsSync, mkdirSync, chmodSync, readdirSync } from 'node:fs';
import { join, basename } from 'node:path';
import { createHash } from 'node:crypto';
const argv = process.argv.slice(2);
const ui = argv.indexOf('--upload-dir');
const upDir = ui >= 0 ? argv[ui + 1] : '';
if (ui >= 0) argv.splice(ui, 2);
const [dir, op, ...a] = argv;
const rd = (n) => { try { return JSON.parse(readFileSync(join(dir, n), 'utf8')); } catch { return null; } };
const wr = (n, j) => writeFileSync(join(dir, n), `${JSON.stringify(j, null, 2)}\n`, { mode: 0o644 });
const log = (o) => appendFileSync(join(dir, 'calls.jsonl'), `${JSON.stringify({ op, ...o })}\n`);
const out = (j) => process.stdout.write(`${JSON.stringify(j)}\n`);
const die = (msg, c = 1) => { process.stderr.write(`${msg}\n`); process.exit(c); };
const faults = rd('faults.json') || {};
const releases = join(dir, 'releases');
const tamper = () => {
    const t = faults[op] && faults[op].tamper;
    if (!t || !upDir) return;
    if (t.append) { chmodSync(join(upDir, t.file), 0o644); appendFileSync(join(upDir, t.file), t.append); }
    if (t.plant) writeFileSync(join(upDir, t.plant), 'planted\n');
};
const known = { pr_view: () => ({ pr: Number(a[0]), slug: a[1] }), user: () => ({}), host_commits: () => ({ host: a[0] }), release_view: () => ({ tag: a[0], host: a[1] }),
    release_create: () => ({ tag: a[0], host: a[1], prerelease: true, target: 'main' }), asset_get: () => ({ tag: a[0], host: a[1], name: a[2] }),
    release_upload: () => ({ tag: a[0], host: a[1], names: a.slice(2).map((p) => basename(p)), clobber: false }), comments: () => ({ slug: a[0], pr: Number(a[1]), page: Number(a[2]) }),
    comment_post: () => ({ slug: a[0], pr: Number(a[1]), input: basename(a[2]) }), comment_patch: () => ({ slug: a[0], id: Number(a[1]), input: basename(a[2]) }), comment_get: () => ({ slug: a[0], id: Number(a[1]) }),
    attach_supported: () => ({}), attach_comment: () => ({ slug: a[0], pr: Number(a[1]), file: basename(a[2]) }), comment_delete: () => ({ slug: a[0], id: Number(a[1]) }) };
if (!known[op]) die(`unknown op ${op}`, 2);
log(known[op]());
const f = faults[op];
if (f && Number.isInteger(f.exit)) die(`fixture fault: ${op}`, f.exit);
const user = rd('user.json') || { login: 'station-user', author_association: 'MEMBER' };
if (op === 'pr_view') {
    const pr = rd('pr.json');
    if (!pr) die('no pr.json');
    out(pr);
} else if (op === 'user') {
    out({ login: user.login });
} else if (op === 'host_commits') {
    const h = rd('host.json') || {};
    if (h.empty) die('HTTP 409: Git Repository is empty.');
    out([{ sha: 'fixture' }]);
} else if (op === 'release_view') {
    tamper();
    const d = join(releases, a[0]);
    if (!existsSync(d)) die('release not found');
    out({ assets: readdirSync(d).filter((n) => n !== 'release.json').map((name) => ({ name })) });
} else if (op === 'release_create') {
    mkdirSync(join(releases, a[0]), { recursive: true });
    wr(`releases/${a[0]}/release.json`, { tag: a[0], host: a[1], prerelease: true, target: 'main', notes: basename(a[2] || '') });
    out({ tag: a[0] });
} else if (op === 'asset_get') {
    const p = join(releases, a[0], a[2]);
    if (!existsSync(p)) die('asset not found');
    writeFileSync(join(a[3], a[2]), readFileSync(p), { mode: 0o600 });
} else if (op === 'release_upload') {
    const d = join(releases, a[0]);
    if (!existsSync(d)) die('release not found');
    for (const p of a.slice(2)) {
        const dest = join(d, basename(p));
        if (existsSync(dest)) die('asset already exists');
        writeFileSync(dest, readFileSync(p), { mode: 0o644 });
    }
} else if (op === 'comments') {
    out(Number(a[2]) === 1 ? (rd('comments.json') || []) : []);
} else if (op === 'comment_post' || op === 'comment_patch') {
    const list = rd('comments.json') || [];
    const body = JSON.parse(readFileSync(a[2], 'utf8')).body;
    let c;
    if (op === 'comment_patch') {
        c = list.find((x) => x.id === Number(a[1]));
        if (!c) die('comment not found');
        c.body = body;
    } else {
        const id = list.reduce((m, x) => Math.max(m, x.id), 1000) + 1;
        c = { id, body, user: { login: user.login }, author_association: user.author_association || 'MEMBER', html_url: `https://github.com/${a[0]}/pull/${a[1]}#issuecomment-${id}` };
        list.push(c);
    }
    wr('comments.json', list);
    out(c);
} else if (op === 'attach_supported') {
    if (!rd('attach.json')) die('flag --attach not found', 1);
} else if (op === 'attach_comment') {
    const list = rd('comments.json') || [];
    const id = list.reduce((m, x) => Math.max(m, x.id), 1000) + 1;
    const h = createHash('sha256').update(readFileSync(a[2])).digest('hex');
    const url = `https://github.com/user-attachments/assets/${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20, 32)}`;
    const html = `https://github.com/${a[0]}/pull/${a[1]}#issuecomment-${id}`;
    const lead = a[3];
    list.push({ id, body: faults.attach_no_url ? lead : `${lead}\n\n${url}`, user: { login: user.login }, author_association: user.author_association || 'MEMBER', html_url: html });
    wr('comments.json', list);
    if (faults.attach_lost) die('connection lost after the upload', 1);
    process.stdout.write(`${html}\n`);
} else if (op === 'comment_delete') {
    const list = rd('comments.json') || [];
    if (!list.some((x) => x.id === Number(a[1]))) die('comment not found');
    wr('comments.json', list.filter((x) => x.id !== Number(a[1])));
} else if (op === 'comment_get') {
    const c = (rd('comments.json') || []).find((x) => x.id === Number(a[1]));
    if (!c) die('comment not found');
    const rb = faults.readback;
    out(rb && typeof rb.body === 'string' ? { ...c, body: rb.body } : c);
}
JSGHFX

nj() { node "$PUB" "$@"; }
snap="$run/snap"
upload="$run/upload"
dl="$run/scratch/dl"
ghhome="$run/scratch/ghhome"
mkdir "$dl" "$ghhome" || refuse "scratch-unavailable"

rm -f -- "$bundle/published.json" || reject "published-failed"
o="$(nj snap "$bundle" "$snap" 2>&1)"; rc=$?
if [ "$rc" -ne 0 ]; then
    case "$o" in "EVIDENCE-REFUSED "*) printf '%s\n' "${o%%$'\n'*}" >&2 ;; *) printf 'EVIDENCE-REFUSED snapshot-failed\n' >&2 ;; esac
    exit 1
fi
SNAPSHOT_MANIFEST_SHA256="$(nj sha "$snap/manifest.json" 2>/dev/null)" || reject "manifest-shape"
[[ $SNAPSHOT_MANIFEST_SHA256 =~ ^[0-9a-f]{64}$ ]] || reject "manifest-shape"

relay() {
    local line="${1%%$'\n'*}"
    case "$line" in "EVIDENCE-REFUSED "*) printf '%s\n' "$line" >&2 ;; *) printf 'EVIDENCE-REFUSED scanner-error\n' >&2 ;; esac
    exit "$2"
}

emode="real"
[ "$tmode" -eq 0 ] || emode="test"
o="$(nj elig "$snap" "$emode" 2>&1)" || relay "$o" 1

verify_args=(verify "$snap")
[ "$tmode" -eq 0 ] || verify_args+=(--test-mode)
[ -z "$pin_ref" ] || verify_args+=(--pin-ref "$pin_ref")
o="$(node "$ROOT/scripts/evidence/compose.mjs" "${verify_args[@]}" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || relay "$o" "$rc"

bash "$ROOT/scripts/evidence/gate.sh" "$snap" --report "$run/final/gate.json"; rc=$?
[ "$rc" -eq 0 ] || exit "$rc"

GH_BIN=""
if [ "$tmode" -eq 0 ]; then
    GH_BIN="$(sysbin gh)" || GH_BIN=""
    [ -n "$GH_BIN" ] || { d=/usr/local/bin/gh; [ -x "$d" ] && GH_BIN="$d"; }
    [ -n "$GH_BIN" ] || refuse "tool-missing gh"
fi
errf="$run/scratch/err.txt"
tp() {
    if [ "$tmode" -eq 1 ]; then
        HOME="$ghhome" node "$GHFX" "$real_dir" "$@" --upload-dir "$upload" 2>"$errf"
        return
    fi
    local op="$1"; shift
    case "$op" in
        pr_view) "$GH_BIN" pr view "$1" --repo "$2" --json state,isCrossRepository,baseRefOid,headRefOid,mergeCommit,title 2>"$errf" ;;
        user) "$GH_BIN" api user 2>"$errf" ;;
        host_commits) "$GH_BIN" api "repos/$1/commits?per_page=1" 2>"$errf" ;;
        release_view) "$GH_BIN" release view "$1" --repo "$2" --json assets 2>"$errf" ;;
        release_create) "$GH_BIN" release create "$1" --repo "$2" --prerelease --title "$1" --notes-file "$3" --target main 2>"$errf" ;;
        asset_get) "$GH_BIN" release download "$1" --repo "$2" --pattern "$3" --dir "$4" 2>"$errf" ;;
        release_upload) local t="$1" h="$2"; shift 2; "$GH_BIN" release upload "$t" --repo "$h" "$@" 2>"$errf" ;;
        comments) "$GH_BIN" api "repos/$1/issues/$2/comments?per_page=100&page=$3" 2>"$errf" ;;
        comment_post) "$GH_BIN" api -X POST "repos/$1/issues/$2/comments" --input "$3" 2>"$errf" ;;
        comment_patch) "$GH_BIN" api -X PATCH "repos/$1/issues/comments/$2" --input "$3" 2>"$errf" ;;
        comment_get) "$GH_BIN" api "repos/$1/issues/comments/$2" 2>"$errf" ;;
        attach_supported) local help_text; help_text="$("$GH_BIN" pr comment --help 2>"$errf")" && [[ $help_text == *--attach* ]] ;;
        attach_comment) "$GH_BIN" pr comment "$2" --repo "$1" --body "$4" --attach "$3" 2>"$errf" ;;
        comment_delete) "$GH_BIN" api -X DELETE "repos/$1/issues/comments/$2" 2>"$errf" ;;
    esac
}
tfail() { reject "transport-error $1"; }

m="$snap/manifest.json"
slug="$(nj field "$m" slug)"; host="$(nj field "$m" host)"; tag="$(nj field "$m" tag)"
head="$(nj field "$m" head)"; marker="$(nj field "$m" marker)"; pr="$(nj field "$m" pr)"
[[ $pr =~ ^[1-9][0-9]*$ ]] || reject "manifest-shape"

tp pr_view "$pr" "$slug" > "$run/scratch/pr.json" || tfail pr_view
pr_lines="$(nj pr "$run/scratch/pr.json")" || tfail pr_view
pr_cross="$(printf '%s\n' "$pr_lines" | sed -n 2p)"
pr_base="$(printf '%s\n' "$pr_lines" | sed -n 3p)"
pr_head="$(printf '%s\n' "$pr_lines" | sed -n 4p)"
[ "$pr_cross" = false ] || reject "fork-pr"
[ "$pr_head" = "$head" ] || reject "stale-head"
drv_header="$(bash "$ROOT/scripts/evidence/record.sh" --print-header "$snap/driver.sh" 2>&1)" || relay "$drv_header" 1
if [ "$(printf '%s\n' "$drv_header" | awk -F'\t' '$1 == "verify" { print $2 }')" = refactor ]; then
    title_type="$(printf '%s\n' "$pr_lines" | sed -n 5p)"
    title_type="${title_type#"${title_type%%[![:space:]]*}"}"
    title_type="$(printf '%s' "${title_type%%[(\!:]*}" | tr '[:upper:]' '[:lower:]')"
    case "$title_type" in fix|feat) reject "title-mismatch" ;; esac
fi
if [ -n "$(nj field "$m" recorded_on)" ]; then
    [ "$pr_base" = "$(nj field "$m" base)" ] || reject "stale-base"
fi

o="$(nj stage "$snap" "$upload" "$SNAPSHOT_MANIFEST_SHA256" copy 2>&1)" || relay "$o" 1

tp host_commits "$host" > "$run/scratch/host.json"; rc=$?
if [ "$rc" -ne 0 ]; then
    grep -q 409 "$errf" 2>/dev/null && reject "host-empty"
    tfail host_commits
fi
nj nonempty "$run/scratch/host.json" || reject "host-empty"
tp release_view "$tag" "$host" > "$run/scratch/rel.json"; rc=$?
if [ "$rc" -ne 0 ]; then
    grep -qi 'not found' "$errf" 2>/dev/null || tfail release_view
    tp release_create "$tag" "$host" "$snap/release-notes.md" >/dev/null || tfail release_create
    printf '{"assets":[]}\n' > "$run/scratch/rel.json"
fi
nj assets "$run/scratch/rel.json" > "$run/scratch/rel.names"
o="$(nj stage "$snap" "$upload" "$SNAPSHOT_MANIFEST_SHA256" check 2>&1)" || relay "$o" 1
missing=()
for n in before-screenshot.png before-recording.mp4 before-transcript.txt after-screenshot.png after-recording.mp4 after-transcript.txt driver.sh manifest.json before-after.mp4; do
    if grep -qxF -- "$n" "$run/scratch/rel.names"; then
        tp asset_get "$tag" "$host" "$n" "$dl" >/dev/null || tfail asset_get
        [ "$(nj sha "$dl/$n")" = "$(nj sha "$upload/$n")" ] || reject "asset-differs $n"
    else
        missing+=("$upload/$n")
    fi
done
if [ "${#missing[@]}" -gt 0 ]; then
    tp release_upload "$tag" "$host" "${missing[@]}" >/dev/null || tfail release_upload
fi

o="$(nj final "$snap" "$run/final/EVIDENCE.final.md" 2>&1)" || relay "$o" 1
[ "$(nj sha "$snap/manifest.json")" = "$SNAPSHOT_MANIFEST_SHA256" ] || reject "hash-mismatch manifest.json"
bash "$ROOT/scripts/evidence/gate.sh" "$snap" --final-body "$run/final/EVIDENCE.final.md" --report "$run/final/gate.json"; rc=$?
[ "$rc" -eq 0 ] || exit "$rc"

tp user > "$run/scratch/user.json" || tfail user
login="$(nj login "$run/scratch/user.json")" || tfail user
pages=()
fetch_comments() {
    local page=1
    pages=()
    while [ "$page" -le 10 ]; do
        tp comments "$slug" "$pr" "$page" > "$run/scratch/comments.$page.json" || tfail comments
        pages+=("$run/scratch/comments.$page.json")
        [ "$(nj count "$run/scratch/comments.$page.json")" -ge 100 ] || break
        page=$((page + 1))
    done
}
sweep_attach() {
    local id
    fetch_comments
    for id in $(nj strays "$login" "$ATTACH_BODY" "${pages[@]}"); do
        tp comment_delete "$slug" "$id" >/dev/null || tfail comment_delete
    done
}
fetch_comments
cid="$(nj pick "$login" "${pages[@]}")"
tid=""
if tp attach_supported; then
    if o="$(tp attach_comment "$slug" "$pr" "$upload/before-after.mp4" "$ATTACH_BODY")" && tid="$(printf '%s\n' "$o" | nj attach-id /dev/stdin)" && [ -n "$tid" ]; then
        tid_pending="$tid"
        if tp comment_get "$slug" "$tid" > "$run/scratch/attach.json" && inline="$(nj attach-url "$run/scratch/attach.json")" && [ -n "$inline" ]; then
            o="$(nj final "$snap" "$run/final/EVIDENCE.final.md" "$inline" 2>&1)" || relay "$o" 1
            bash "$ROOT/scripts/evidence/gate.sh" "$snap" --final-body "$run/final/EVIDENCE.final.md" --report "$run/final/gate.json"; rc=$?
            [ "$rc" -eq 0 ] || exit "$rc"
            printf 'EVIDENCE-INLINE %s\n' "$inline" >&2
        else
            tp comment_delete "$slug" "$tid" >/dev/null && tid_pending="" || tfail comment_delete
            tid=""
            printf 'EVIDENCE-INLINE unavailable, using the release link\n' >&2
        fi
    else
        sweep_attach
        tid=""
        printf 'EVIDENCE-INLINE unavailable, using the release link\n' >&2
    fi
else
    printf 'EVIDENCE-INLINE unavailable, using the release link\n' >&2
fi

nj comment-json "$run/final/EVIDENCE.final.md" "$run/final/comment.json" || reject "comment-failed"
if [ -n "$tid" ] && [ -z "$cid" ]; then
    cid="$tid"
    tp comment_patch "$slug" "$cid" "$run/final/comment.json" > "$run/scratch/resp.json" || tfail comment_patch
    tid_pending=""
elif [ -n "$cid" ]; then
    tp comment_patch "$slug" "$cid" "$run/final/comment.json" > "$run/scratch/resp.json" || tfail comment_patch
    if [ -n "$tid" ]; then
        tp comment_delete "$slug" "$tid" >/dev/null || tfail comment_delete
        tid_pending=""
    fi
else
    tp comment_post "$slug" "$pr" "$run/final/comment.json" > "$run/scratch/resp.json" || tfail comment_post
fi
bash "$ROOT/scripts/lib/pr-poll-own-comment.sh" record "$(<"$run/scratch/resp.json")" evidence-publish "$pr" >/dev/null || true
cid="$(nj cid "$run/scratch/resp.json")" || reject "comment-failed"

tp comment_get "$slug" "$cid" > "$run/scratch/readback.json" || tfail comment_get
o="$(nj readback "$run/scratch/readback.json" "$marker" "$SNAPSHOT_MANIFEST_SHA256" "$cid" 2>&1)" || relay "$o" 1
assoc="$(printf '%s\n' "$o" | sed -n 1p)"
url="$(printf '%s\n' "$o" | sed -n 2p)"
nj published "$snap" "$assoc" "$url" "$cid" "$run/final/published.json" "$pr" "$SNAPSHOT_MANIFEST_SHA256" || reject "published-failed"
install_side() {
    local tmpf
    [ ! -d "$bundle/$2" ] && [ ! -L "$bundle/$2" ] || return 1
    tmpf="$(mktemp "$bundle/.install.XXXXXX")" || return 1 # prim-ok: the temp file must sit beside its target for an atomic mv
    cp -- "$1" "$tmpf" && chmod 0644 "$tmpf" && mv -f -- "$tmpf" "$bundle/$2" || { rm -f -- "$tmpf"; return 1; }
}
install_side "$run/final/EVIDENCE.final.md" EVIDENCE.final.md || reject "install-failed"
install_side "$run/final/gate.json" gate.json || reject "install-failed"
install_side "$run/final/published.json" published.json || reject "install-failed"
ticket="$(nj field "$m" ticket)"
# shellcheck source=scripts/lib/go-step-record.sh
if . "$HERE/../lib/go-step-record.sh" 2>/dev/null; then  # swallow-ok: recording a step is advisory and never fails a published recording
    go_step_record "$ticket" "$pr" "$head" recorded
fi
printf 'EVIDENCE-PUBLISHED %s\n' "$url"
