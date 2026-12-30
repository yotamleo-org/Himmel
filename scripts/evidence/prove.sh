#!/usr/bin/env bash
# prove.sh - binds a published PR evidence bundle to its owed proof by re-running the After driver at the merge commit (D9).
#   prove.sh --bundle <dir> [--bucket <b>] [--test-gh <dir> [--pin-ref <ref>]]
# shellcheck disable=SC2015,SC2329
set -u

SELF="${BASH_SOURCE[0]}"
case "$SELF" in /*) ;; *) SELF="$PWD/$SELF" ;; esac
HERE="${SELF%/*}"

refuse() { printf 'EVIDENCE-REFUSED %s\n' "$1" >&2; exit "${2:-2}"; }
reject() { refuse "$1" 1; }
usage() { printf 'usage: prove.sh --bundle <dir> [--bucket <b>] [--test-gh <dir> [--pin-ref <ref>]]\n' >&2; exit 2; }

case "${OSTYPE:-}" in linux*) ;; *) refuse "platform: Linux only" ;; esac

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
uid="$("$IDB" -u)"
pw_home="$("$GETENT" passwd "$uid" | "$CUTB" -d: -f6)"
[ -n "$pw_home" ] || refuse "scratch-unavailable"
xdg_ok=0
[ "${XDG_RUNTIME_DIR:-}" = "/run/user/$uid" ] && xdg_ok=1
[ "$xdg_ok" -eq 0 ] || allowed="$allowed XDG_RUNTIME_DIR "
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
    [ "$xdg_ok" -eq 0 ] || reexec+=("XDG_RUNTIME_DIR=/run/user/$uid")
    if [ "$tmode" -eq 1 ]; then
        for n in $seams; do
            v="${!n:-}"
            [ -z "$v" ] || reexec+=("$n=$v")
        done
    fi
    exec "$ENVB" -i "${reexec[@]}" "$BASH" "$SELF" "$@"
fi
printf 'EVIDENCE-ENV %s\n' "$(compgen -e | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')" >&2

bundle="" bucket="" test_gh="" pin_ref=""
while [ $# -gt 0 ]; do
    case "$1" in
        --bundle) [ $# -ge 2 ] || usage; bundle="$2"; shift 2 ;;
        --bucket) [ $# -ge 2 ] || usage; bucket="$2"; shift 2 ;;
        --test-gh) [ $# -ge 2 ] || usage; test_gh="$2"; shift 2 ;;
        --pin-ref) [ $# -ge 2 ] || usage; pin_ref="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$bundle" ] || usage
[ "$tmode" -eq 0 ] || [ -n "$test_gh" ] || refuse "invalid-test-gh"
[ -z "$pin_ref" ] || [ -n "$test_gh" ] || usage
[ -z "$pin_ref" ] || [[ $pin_ref =~ ^[A-Za-z0-9._/@^~-]+$ ]] || usage

ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" || ROOT=""
[ -n "$ROOT" ] || refuse "toolchain-not-main scripts/evidence/prove.sh"
for t in node git; do command -v "$t" >/dev/null 2>&1 || refuse "tool-missing $t"; done

default_pin=refs/remotes/origin/main
pin="${pin_ref:-$default_pin}"
git -C "$ROOT" rev-parse -q --verify "$pin^{commit}" >/dev/null 2>&1 || refuse "toolchain-not-main $pin"
pin_commit="$(git -C "$ROOT" rev-parse "$pin^{commit}")"
for p in scripts/evidence/record.sh scripts/evidence/render.mjs scripts/evidence/secret-scan.mjs scripts/evidence/gate.sh \
    scripts/evidence/compose.mjs scripts/evidence/publish.sh scripts/evidence/prove.sh \
    scripts/handover/chief-kit/redact.mjs scripts/handover/chief-kit/bucket-gitleaks.sh scripts/guardrails/leak-classes.sh \
    scripts/lib/session-lane.sh scripts/lib/himmel-tmp.sh .gitleaks.toml; do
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
[ -z "$bucket" ] || [ -d "$bucket" ] || usage

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
run=""
cleanup() {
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
(umask 077 && mkdir "$run/scratch") 2>/dev/null || refuse "scratch-unavailable"
[ -d "$run/scratch" ] && [ ! -L "$run/scratch" ] && [ -O "$run/scratch" ] || refuse "scratch-unavailable"
export TMPDIR="$run/scratch"
umask 077

PRV="$run/scratch/prove.mjs"
cat > "$PRV" <<'JSPRV'
import { readFileSync, writeFileSync, appendFileSync, lstatSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
const sha = (b) => createHash('sha256').update(b).digest('hex');
const rj = (p) => { try { return JSON.parse(readFileSync(p, 'utf8')); } catch { return null; } };
const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const FIXTURE = /^fixture-[A-Za-z0-9._-]+\/fixture-[A-Za-z0-9._-]+$/;
const UPLOAD = ['before-screenshot.png', 'before-recording.mp4', 'before-transcript.txt', 'after-screenshot.png', 'after-recording.mp4', 'after-transcript.txt', 'driver.sh', 'manifest.json', 'before-after.mp4'];
const PUBKEYS = ['schema', 'kind', 'ticket', 'slug', 'pr', 'head', 'host', 'tag', 'manifest_sha256', 'assets', 'comment_id', 'comment_url', 'author_association', 'toolchain', 'gate_ok', 'test', 'published_at'];
const refuse = (t, c = 1) => { process.stderr.write(`EVIDENCE-REFUSED ${t}\n`); process.exit(c); };
const [cmd, ...a] = process.argv.slice(2);

if (cmd === 'elig') {
    const [bundle, mode] = a;
    const m = rj(join(bundle, 'manifest.json'));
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
} else if (cmd === 'published') {
    const [bundle] = a;
    const bad = () => refuse('invalid-published-state');
    const reg = (n) => { try { const st = lstatSync(join(bundle, n)); return st.isFile() && !st.isSymbolicLink(); } catch { return false; } };
    if (!reg('published.json') || !reg('EVIDENCE.final.md') || !reg('manifest.json')) bad();
    const p = rj(join(bundle, 'published.json'));
    const mraw = readFileSync(join(bundle, 'manifest.json'));
    const m = JSON.parse(mraw.toString('utf8'));
    if (!isObj(p) || Object.keys(p).sort().join() !== [...PUBKEYS].sort().join()) bad();
    if (p.schema !== 1 || p.kind !== 'himmel-pr-evidence-published' || p.gate_ok !== true) bad();
    if (!['OWNER', 'MEMBER', 'COLLABORATOR'].includes(p.author_association)) bad();
    for (const k of ['ticket', 'slug', 'pr', 'head', 'host', 'tag', 'toolchain', 'test']) if (p[k] !== m[k]) bad();
    const want = sha(mraw);
    if (typeof p.manifest_sha256 !== 'string' || p.manifest_sha256 !== want) bad();
    const q = /manifest\.json\]\([^)]*\) sha256 `([0-9a-f]{64})`/.exec(readFileSync(join(bundle, 'EVIDENCE.final.md'), 'utf8'));
    if (!q || q[1] !== want) bad();
    if (!isObj(p.assets)) bad();
    const OLD = UPLOAD.filter((n) => n !== 'before-after.mp4');
    const have = Object.keys(p.assets).sort().join();
    const names = have === [...UPLOAD].sort().join() ? UPLOAD : have === [...OLD].sort().join() && !('before-after.mp4' in m.assets) ? OLD : null;
    if (names === null) bad();
    for (const n of names) if (p.assets[n] !== (n === 'manifest.json' ? want : m.assets[n]) || !/^[0-9a-f]{64}$/.test(p.assets[n])) bad();
    if (!Number.isInteger(p.comment_id) || p.comment_id < 1 || !Number.isInteger(p.pr) || p.pr < 1) bad();
    const esc = m.slug.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&');
    if (typeof p.comment_url !== 'string' || !new RegExp(`^https://github\\.com/${esc}/pull/${p.pr}#issuecomment-[0-9]+$`).test(p.comment_url)) bad();
    if (typeof p.published_at !== 'string' || !/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/.test(p.published_at)) bad();
} else if (cmd === 'field') {
    let v = rj(a[0]);
    for (const k of a[1].split('.')) v = isObj(v) ? v[k] : undefined;
    process.stdout.write(`${typeof v === 'string' || typeof v === 'number' ? v : ''}\n`);
} else if (cmd === 'sha') {
    process.stdout.write(`${sha(readFileSync(a[0]))}\n`);
} else if (cmd === 'pr') {
    const j = rj(a[0]);
    if (!isObj(j)) process.exit(1);
    const f = (v) => (typeof v === 'string' ? v : '');
    process.stdout.write(`${f(j.state)}\n${f(isObj(j.mergeCommit) ? j.mergeCommit.oid : '')}\n`);
} else if (cmd === 'fixture-pr') {
    const [dir, pr, slug] = a;
    appendFileSync(join(dir, 'calls.jsonl'), `${JSON.stringify({ op: 'pr_view', pr: Number(pr), slug })}\n`);
    process.stdout.write(readFileSync(join(dir, 'pr.json'), 'utf8'));
} else if (cmd === 'append') {
    appendFileSync(a[1], readFileSync(a[0]));
} else if (cmd === 'artifact') {
    const [bundle, merge, verdict, dest] = a;
    const m = rj(join(bundle, 'manifest.json'));
    const p = rj(join(bundle, 'published.json'));
    const day = (s) => String(s.recorded_at).slice(0, 10);
    const met = verdict === 'CLOSE' ? 'MET' : 'FAIL';
    const out = [
        `# Evidence proof ${m.ticket}`,
        `evidence-manifest: ${join(bundle, 'manifest.json')} sha256=${sha(readFileSync(join(bundle, 'manifest.json')))}`,
        `evidence-comment: ${p.comment_url}`,
        `main=${merge}`,
        '',
        '| # | Row | Result |',
        '|---|---|---|',
        `| 1 | Before driver at base ${m.base} ends EVIDENCE-CLAIM ${m.sides.before.claim === 'holds' ? 'holds, exit 0, with the same output as After' : 'fails, exit 1'} (recorded ${day(m.sides.before)}, copied from the manifest) | MET |`,
        `| 2 | After driver at head ${m.head} ends EVIDENCE-CLAIM holds, exit 0 (recorded ${day(m.sides.after)}, copied from the manifest) | MET |`,
        '| 3 | After driver at the merge commit ends EVIDENCE-CLAIM holds, exit 0 (executed by prove.sh) | ' + met + ' |',
        '| 4 | Leak gate on the published bundle (copied from published.json) | MET |',
        '',
        `VERDICT ${verdict}`,
        '',
    ].join('\n');
    writeFileSync(dest, out, { mode: 0o600 });
}
JSPRV
nj() { node "$PRV" "$@"; }

emode="real"
[ "$tmode" -eq 0 ] || emode="test"
relay() {
    local line="${1%%$'\n'*}"
    case "$line" in "EVIDENCE-REFUSED "*) printf '%s\n' "$line" >&2 ;; *) printf 'EVIDENCE-REFUSED scanner-error\n' >&2 ;; esac
    exit "$2"
}
o="$(nj elig "$bundle" "$emode" 2>&1)" || relay "$o" 1

verify_args=(verify "$bundle")
[ "$tmode" -eq 0 ] || verify_args+=(--test-mode)
[ -z "$pin_ref" ] || verify_args+=(--pin-ref "$pin_ref")
o="$(node "$ROOT/scripts/evidence/compose.mjs" "${verify_args[@]}" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || relay "$o" "$rc"
o="$(nj published "$bundle" 2>&1)" || relay "$o" 1

m="$bundle/manifest.json"
key="$(nj field "$m" ticket)"; slug="$(nj field "$m" slug)"; pr="$(nj field "$m" pr)"
[[ $key =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] && [[ $pr =~ ^[1-9][0-9]*$ ]] || reject "invalid-published-state"

GH_BIN=""
if [ "$tmode" -eq 0 ]; then
    GH_BIN="$(sysbin gh)" || GH_BIN=""
    [ -n "$GH_BIN" ] || { d=/usr/local/bin/gh; [ -x "$d" ] && GH_BIN="$d"; }
    [ -n "$GH_BIN" ] || refuse "tool-missing gh"
    "$GH_BIN" pr view "$pr" --repo "$slug" --json state,mergeCommit > "$run/scratch/pr.json" 2>"$run/scratch/err.txt" || reject "transport-error pr_view"
else
    mkdir "$run/scratch/ghhome" || refuse "scratch-unavailable"
    HOME="$run/scratch/ghhome" node "$PRV" fixture-pr "$real_dir" "$pr" "$slug" > "$run/scratch/pr.json" 2>"$run/scratch/err.txt" || reject "transport-error pr_view"
fi
pr_lines="$(nj pr "$run/scratch/pr.json")" || reject "transport-error pr_view"
pr_state="$(printf '%s\n' "$pr_lines" | sed -n 1p)"
merge="$(printf '%s\n' "$pr_lines" | sed -n 2p)"
notyet() { printf 'PROVE-NOT-YET %s\n' "$1" >&2; exit 3; }
[ "$pr_state" = MERGED ] || notyet "state"
[[ $merge =~ ^[0-9a-f]{40}$ ]] || notyet "merge-commit"
git -C "$ROOT" merge-base --is-ancestor "$merge" refs/remotes/origin/main 2>/dev/null || notyet "not-on-main"

rec_args=(--mode proof --ticket "$key" --side after --ref "$merge" --driver-ref "$merge" --pr "$pr" --slug "$slug" --out "$run/proof" --no-media)
if [ "$tmode" -eq 1 ]; then
    stage="$run/scratch/test-gh"
    cp -RPp "$real_dir" "$stage" || refuse "scratch-unavailable"
    find "$stage" -type d -exec chmod u+rwx -- {} \; 2>/dev/null || true
    find "$stage" -type f -exec chmod u+rw -- {} + 2>/dev/null || true
    rm -f -- "$stage/calls.jsonl" && : > "$stage/calls.jsonl" || refuse "scratch-unavailable"
    bad_entries="$(find "$stage" \( -type l -o \( -type f -perm /111 \) -o \( ! -type d ! -type f \) \) 2>/dev/null)" || refuse "invalid-test-gh"
    [ -z "$bad_entries" ] || refuse "invalid-test-gh"
    rec_args+=(--test-gh "$stage")
    [ -z "$pin_ref" ] || rec_args+=(--pin-ref "$pin_ref")
fi
rec_out="$(TMPDIR="$run/scratch" EVIDENCE_RUN_DIR="$run/scratch" bash "$ROOT/scripts/evidence/record.sh" "${rec_args[@]}" 2>&1)"; rec_rc=$?
if [ "$tmode" -eq 1 ]; then
    [ -f "$stage/calls.jsonl" ] && [ ! -L "$stage/calls.jsonl" ] || refuse "scratch-unavailable"
    nj append "$stage/calls.jsonl" "$real_dir/calls.jsonl" || refuse "scratch-unavailable"
fi
case "$rec_rc" in
    0) verdict=CLOSE ;;
    1) verdict=KEEP ;;
    *) relay "$(printf '%s\n' "$rec_out" | grep -m1 '^EVIDENCE-REFUSED ')" 2 ;;
esac

state_root="${EVIDENCE_STATE_DIR:-$pw_home/.himmel/state/evidence}"
[ "$tmode" -eq 1 ] || state_root="$pw_home/.himmel/state/evidence"
merge12="${merge:0:12}"
art_dir="$state_root/$key"
art="$art_dir/proof-$key-$merge12.md"
(umask 077 && mkdir -p "$art_dir") 2>/dev/null || refuse "scratch-unavailable"
nj artifact "$bundle" "$merge" "$verdict" "$run/scratch/artifact.md" || refuse "scratch-unavailable"
if [ -n "$bucket" ]; then
    gl="$(bash "$ROOT/scripts/handover/chief-kit/bucket-gitleaks.sh" --config "$ROOT/.gitleaks.toml" "$run/scratch/artifact.md" 2>/dev/null)"; gl_rc=$?
    [ "$gl_rc" -eq 0 ] && [ "$gl" = "GITLEAKS ok" ] || reject "secret-in-proof-artifact"
fi
cp -- "$run/scratch/artifact.md" "$art.new.$$" && mv -f -- "$art.new.$$" "$art" || { rm -f -- "$art.new.$$"; refuse "scratch-unavailable"; }

if [ -n "$bucket" ]; then
    mkdir -p -- "$bucket/evidence" && cp -- "$run/scratch/artifact.md" "$bucket/evidence/proof-$key-$merge12.md" || refuse "scratch-unavailable"
    printf 'PROVE-BUCKET %s\n' "$bucket/evidence/proof-$key-$merge12.md"
fi
if [ "$verdict" = CLOSE ]; then
    printf 'PROVE-READY %s artifact=%s\n' "$key" "$art"
    exit 0
fi
printf 'PROVE-KEEP %s artifact=%s\n' "$key" "$art"
exit 1
