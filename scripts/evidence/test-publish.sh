#!/usr/bin/env bash
# Promise: publish.sh gates an immutable snapshot of a bundle, uploads it, upserts one comment and reads it back, and refuses with zero transport calls every mode, stamp, environment, scratch or pin that is wrong.
# Layer: shell CLI over a fixture git repo and a data-only gh fixture directory, with real ffmpeg media and the real gate for the bundle-gate rows.
# Nearest test: test-compose.sh covers building a bundle; it never uploads, comments or judges the publish modes.
# shellcheck disable=SC2015,SC2016,SC2119,SC2120
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only (requires GNU find/stat/date)" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
P=0
FAILN=0
SKIPN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
skip() { SKIPN=$((SKIPN + 1)); printf 'SKIP %s\n' "$1"; }

[ -f "$ROOT/scripts/evidence/publish.sh" ] || { echo "FAIL - scripts/evidence/publish.sh does not exist" >&2; exit 1; }

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
tmp_home_dir="$(himmel_tmp_home_root)" || tmp_home_dir=""
baseline_runs=""
[ -d "$tmp_home_dir" ] && baseline_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
SUITE="$(himmel_tmp_mkdir test-publish)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
OUTSIDE="$(himmel_tmp_mkdir test-publish-outside)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
trap 'chmod -R u+rwX "$SUITE" "$OUTSIDE" 2>/dev/null; rm -rf "$SUITE" "$OUTSIDE"' EXIT
SUITE="$(cd "$SUITE" && pwd -P)"
export TMPDIR="$SUITE" HOME="$SUITE/home" EVIDENCE_RUN_DIR="$SUITE/run" EVIDENCE_STATE_DIR="$SUITE/state"
mkdir -p "$HOME/himmel_tmp" "$EVIDENCE_RUN_DIR" "$EVIDENCE_STATE_DIR" && mkdir -m 0700 "$HOME/himmel_tmp/evidence"
: > "$HOME/himmel_tmp/evidence/.sentinel"
touch -t 202001020304 "$HOME/himmel_tmp/evidence/.sentinel" "$HOME/himmel_tmp/evidence"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
: > "$SUITE/denylist"
printf 'canary-operator-name\ncanary-host\n' > "$SUITE/identity"
export HIMMEL_LEAK_DENYLIST="$SUITE/denylist" EVIDENCE_IDENTITY_EXTRA="$SUITE/identity"
case "$HOME$EVIDENCE_RUN_DIR$EVIDENCE_STATE_DIR" in *"$SUITE"*"$SUITE"*"$SUITE"*) pass "scratch roots sit under the disk scratch" ;; *) bad "scratch roots" ;; esac
STATE="$EVIDENCE_STATE_DIR"
PW_HOME="$(getent passwd "$(id -u)" | cut -d: -f6)"

SLUG=fixture-org/fixture-repo
HOST=fixture-org/fixture-evidence
FX="$SUITE/fx"
FXJ="$SUITE/fx.mjs"
CMP="$FX/scripts/evidence/compose.mjs"
PUB="$FX/scripts/evidence/publish.sh"
fg() { git -C "$FX" -c user.name=t -c user.email=t@t.invalid "$@"; }
TFILES="scripts/evidence/record.sh scripts/evidence/render.mjs scripts/evidence/secret-scan.mjs scripts/evidence/compose.mjs scripts/evidence/publish.sh
scripts/handover/chief-kit/redact.mjs scripts/guardrails/leak-classes.sh
scripts/lib/session-lane.sh scripts/lib/himmel-tmp.sh scripts/lib/pr-poll-own-comment.sh scripts/lib/prim.sh scripts/hooks/lib/hook-jq.sh .gitleaks.toml"
mkdir -p "$FX"
git -C "$FX" init -q -b main
for p in $TFILES; do
    [ -f "$ROOT/$p" ] || continue
    mkdir -p "$FX/$(dirname "$p")"; cp "$ROOT/$p" "$FX/$p"
done
mkdir -p "$FX/scripts/handover/chief-kit"
cp "$ROOT/scripts/evidence/gate.sh" "$FX/scripts/evidence/gate-real.sh"
cp "$ROOT/scripts/handover/chief-kit/bucket-gitleaks.sh" "$FX/scripts/handover/chief-kit/bucket-gitleaks.sh"
cat > "$FX/scripts/evidence/gate.sh" <<SH
#!/usr/bin/env bash
gitleaks() { printf '%s\n' "\${TMPDIR:-}" >> "$FX/gitleaks-tmpdir.log"; command gitleaks "\$@"; }
export -f gitleaks
printf 'gate\n' >> "$SUITE/gate-calls.log"
[ ! -f "$SUITE/gate-hook.sh" ] || . "$SUITE/gate-hook.sh"
if [ -f "$SUITE/gate-replay" ] && [ ! -f "$SUITE/gate-hook.sh" ]; then
    rep=""; fb=""; prev=""
    for a in "\$@"; do
        case "\$prev" in --report) rep="\$a" ;; --final-body) fb="\$a" ;; esac
        prev="\$a"
    done
    [ -z "\$fb" ] || [ -r "\$fb" ] || exec bash "\${BASH_SOURCE[0]%/*}/gate-real.sh" "\$@"
    key="\$( (cd "\$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum; [ -z "\$fb" ] || sha256sum < "\$fb") | sha256sum | cut -c1-64)"
    c="$SUITE/gate-cache/\$key"
    if [ ! -d "\$c" ]; then
        mkdir -p "\$c.new"
        bash "\${BASH_SOURCE[0]%/*}/gate-real.sh" "\$@" > "\$c.new/out" 2> "\$c.new/err"
        printf '%s\n' "\$?" > "\$c.new/rc"
        [ -z "\$rep" ] || [ ! -f "\$rep" ] || cp "\$rep" "\$c.new/report" || exit 70
        mv "\$c.new" "\$c"
    fi
    cat "\$c/out"; cat "\$c/err" >&2
    [ -z "\$rep" ] || [ ! -f "\$c/report" ] || cp "\$c/report" "\$rep" || exit 70
    exit "\$(cat "\$c/rc")"
fi
exec bash "\${BASH_SOURCE[0]%/*}/gate-real.sh" "\$@"
SH
printf 'v1\n' > "$FX/app.txt"
fg add -A && fg commit -q -m base
BASE40="$(fg rev-parse HEAD)"
DRV=scripts/evidence/drivers/test/1.sh
mkdir -p "$FX/scripts/evidence/drivers/test"
cat > "$FX/$DRV" <<'SH'
#!/usr/bin/env bash
# evidence: the fixture claim
# not-shown: the fixture path
# size: 160x45
if [ ! -e head-marker ]; then echo "EVIDENCE-CLAIM fails: the thing is missing"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
SH
printf 'head\n' > "$FX/head-marker"
fg add -A && fg commit -q -m driver
HEAD40="$(fg rev-parse HEAD)"
BLOB="$(fg rev-parse "HEAD:$DRV")"
fg update-ref refs/remotes/origin/main "$HEAD40"
export FX_BASE="$BASE40" FX_HEAD="$HEAD40" FX_BLOB="$BLOB" FX_DRIVER="$DRV"
RKEY="$(printf '%s-%s' ABC 99)"
WKEY="$(printf '%s-%s' ABC 1)"
RV="\"toolchain\":\"main@$HEAD40\",\"test\":false"

cat > "$FXJ" <<'JS'
import { readFileSync, writeFileSync, mkdirSync, copyFileSync, readdirSync, existsSync } from 'node:fs';
import { createHash } from 'node:crypto';
const sha = (b) => createHash('sha256').update(b).digest('hex');
const rj = (p) => JSON.parse(readFileSync(p, 'utf8'));
const wj = (p, j) => writeFileSync(p, `${JSON.stringify(j, null, 2)}\n`);
const [cmd, ...a] = process.argv.slice(2);
const E = process.env;
const body = (m) => {
    const u = (n) => `{{asset:${n}}}`;
    return ['## Evidence', '', 'The fixture claim. One driver ran on both commits in an offline Linux sandbox.', '',
        'Before (left) and After (right), side by side:', '', u('before-after.mp4'), '',
        '| Before | After |', '| --- | --- |',
        `| [${m.base.slice(0, 12)}](https://github.com/${m.slug}/commit/${m.base}) | [${m.head.slice(0, 12)}](https://github.com/${m.slug}/commit/${m.head}) |`,
        `| ![Before: claim](${u('before-screenshot.png')}) | ![After: claim](${u('after-screenshot.png')}) |`,
        `| [Before recording (MP4)](${u('before-recording.mp4')}) · [Transcript](${u('before-transcript.txt')}) | [After recording (MP4)](${u('after-recording.mp4')}) · [Transcript](${u('after-transcript.txt')}) |`,
        '', `Driver: [driver.sh](${u('driver.sh')}) · [manifest.json](${u('manifest.json')}) sha256 \`DIGEST\`.`, '',
        '**Not shown:**', '- the fixture path', '', m.marker, ''].join('\n');
};
if (cmd === 'side') {
    const [d, side, over] = a;
    const s = { ref: side === 'before' ? E.FX_BASE : E.FX_HEAD, blob: E.FX_BLOB, driverPath: E.FX_DRIVER, sandbox: 'bwrap', toolchain: 'test', test: true, mode: 'pr', notShown: ['the fixture path'], ...JSON.parse(over || '{}') };
    const before = side === 'before';
    mkdirSync(`${d}/frames`, { recursive: true });
    const frames = {};
    for (const n of ['00000', '00001', '00002', '00003']) {
        const t = `fixture label | fixture claim\nrow two text ${n}\nrow three text\n`;
        writeFileSync(`${d}/frames/${n}.txt`, t);
        frames[`${n}.txt`] = sha(t);
    }
    const fin = 'fixture label | fixture claim\nrow two text final\nrow three text\n';
    writeFileSync(`${d}/final.txt`, fin);
    const tr = s.transcript ?? (before ? 'step one done\nEVIDENCE-CLAIM fails: the thing is missing\n' : 'step one done\nEVIDENCE-CLAIM holds\n');
    writeFileSync(`${d}/transcript.txt`, tr);
    if (s.media) { copyFileSync(`${s.media}/shot.png`, `${d}/screenshot.png`); copyFileSync(`${s.media}/rec.mp4`, `${d}/recording.mp4`); }
    else { writeFileSync(`${d}/screenshot.png`, `placeholder-shot-${side}\n`); writeFileSync(`${d}/recording.mp4`, `placeholder-rec-${side}\n`); }
    const h = (f) => sha(readFileSync(`${d}/${f}`));
    wj(`${d}/side.json`, {
        schema: 1, mode: s.mode, side, recorded_at: '2026-12-07T03:00:00Z', ref: s.ref, driver_path: s.driverPath, driver_blob: s.blob, not_shown: s.notShown,
        exit: s.exit ?? (before ? 1 : 0), claim: s.claim ?? (before ? 'fails: the thing is missing' : 'holds'), duration_ms: 1000, size: '160x45',
        sandbox: s.sandbox, toolchain: s.toolchain, test: s.test, stable: { captures: 2, gap_ms: 500, byte_identical: true },
        text_hashes: { 'final.txt': sha(fin), frames }, files: { 'transcript.txt': h('transcript.txt'), 'screenshot.png': h('screenshot.png'), 'recording.mp4': h('recording.mp4') },
    });
} else if (cmd === 'bundle') {
    const [d, bdir, adir, slug, host, driver] = a;
    mkdirSync(d, { recursive: true });
    const sides = {};
    const assets = {};
    for (const [name, src] of [['before', bdir], ['after', adir]]) {
        mkdirSync(`${d}/${name}/frames`, { recursive: true });
        const s = rj(`${src}/side.json`);
        for (const f of ['screenshot.png', 'recording.mp4', 'transcript.txt', 'final.txt']) copyFileSync(`${src}/${f}`, `${d}/${name}/${f}`);
        for (const f of readdirSync(`${src}/frames`)) copyFileSync(`${src}/frames/${f}`, `${d}/${name}/frames/${f}`);
        sides[name] = { recorded_at: s.recorded_at, ref: s.ref, driver_blob: s.driver_blob, exit: s.exit, claim: s.claim, size: s.size, duration_ms: s.duration_ms, sandbox: s.sandbox, toolchain: s.toolchain, test: s.test, stable: s.stable, text_hashes: s.text_hashes, files: s.files };
        for (const f of ['screenshot.png', 'recording.mp4', 'transcript.txt']) assets[`${name}-${f}`] = s.files[f];
    }
    copyFileSync(`${bdir}/recording.mp4`, `${d}/before-after.mp4`);
    assets['before-after.mp4'] = sha(readFileSync(`${d}/before-after.mp4`));
    copyFileSync(driver, `${d}/driver.sh`);
    assets['driver.sh'] = sha(readFileSync(driver));
    assets['manifest.json'] = null;
    const b = sides.before;
    const tk = E.FX_TICKET || 'TEST-1';
    const m = { schema: 1, kind: 'himmel-pr-evidence', ticket: tk, slug, pr: 12, base: E.FX_BASE, head: E.FX_HEAD, host, tag: `ev-${tk.toLowerCase()}-${E.FX_HEAD.slice(0, 12)}`, sandbox: b.sandbox, toolchain: b.toolchain, test: b.test, driver: { path: E.FX_DRIVER, blob: E.FX_BLOB, claim: 'the fixture claim' }, not_shown: ['the fixture path'], sides, assets, marker: `<!-- himmel:evidence-${E.FX_HEAD} -->` };
    wj(`${d}/manifest.json`, m);
    writeFileSync(`${d}/release-notes.md`, `Evidence for ${slug}#12 at ${E.FX_HEAD.slice(0, 12)}.\n`);
    writeFileSync(`${d}/EVIDENCE.md`, body(m).replace('DIGEST', sha(readFileSync(`${d}/manifest.json`))));
} else if (cmd === 'resync') {
    const [d] = a;
    const dg = sha(readFileSync(`${d}/manifest.json`));
    for (const n of ['EVIDENCE.md', 'EVIDENCE.final.md']) {
        if (existsSync(`${d}/${n}`)) writeFileSync(`${d}/${n}`, readFileSync(`${d}/${n}`, 'utf8').replace(/(manifest\.json\]\([^)]*\) sha256 `)[0-9a-f]{64}`/, `$1${dg}\``));
    }
} else if (cmd === 'patch') {
    const [f, expr] = a;
    const j = rj(f);
    new Function('j', expr)(j);
    wj(f, j);
} else if (cmd === 'check-published') {
    const [d, head, slug, host, tag, want] = a;
    const p = rj(`${d}/published.json`);
    const m = rj(`${d}/manifest.json`);
    const fail = (w) => { console.error(`bad: ${w}`); process.exit(1); };
    const names = ['before-screenshot.png', 'before-recording.mp4', 'before-transcript.txt', 'after-screenshot.png', 'after-recording.mp4', 'after-transcript.txt', 'driver.sh', 'manifest.json', 'before-after.mp4'];
    const keys = ['schema', 'kind', 'ticket', 'slug', 'pr', 'head', 'host', 'tag', 'manifest_sha256', 'assets', 'comment_id', 'comment_url', 'author_association', 'toolchain', 'gate_ok', 'test', 'published_at'];
    if (Object.keys(p).sort().join() !== [...keys].sort().join()) fail('keys');
    if (p.schema !== 1 || p.kind !== 'himmel-pr-evidence-published' || p.ticket !== 'TEST-1' || p.slug !== slug || p.host !== host || p.tag !== tag || p.head !== head) fail('identity');
    if (!Number.isInteger(p.pr) || p.pr < 1 || !Number.isInteger(p.comment_id) || p.comment_id < 1 || typeof p.comment_url !== 'string' || !p.comment_url) fail('ids');
    if (!/^[0-9a-f]{64}$/.test(p.manifest_sha256) || p.manifest_sha256 !== want) fail('manifest digest');
    if (Object.keys(p.assets).sort().join() !== [...names].sort().join() || !Object.values(p.assets).every((v) => /^[0-9a-f]{64}$/.test(v)) || p.assets['manifest.json'] !== want) fail('assets');
    if (!['OWNER', 'MEMBER', 'COLLABORATOR'].includes(p.author_association) || p.gate_ok !== true || typeof p.test !== 'boolean' || p.test !== m.test || p.toolchain !== m.toolchain) fail('flags');
    if (!/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/.test(p.published_at)) fail('published_at');
} else if (cmd === 'comment-body') {
    const c = rj(`${a[0]}/comments.json`).find((x) => String(x.id) === a[1]);
    process.stdout.write(c ? c.body : '');
}
JS
fxj() { node "$FXJ" "$@"; }

mkb() {
    local n="$1" sl="${2-}" ho="${3-}" tk="${4-}" ov="${5-}"
    [ -n "$sl" ] || sl="$SLUG"; [ -n "$ho" ] || ho="$HOST"; [ -n "$tk" ] || tk=TEST-1; [ -n "$ov" ] || ov='{}'
    B="$STATE/$n"; rm -rf "$SUITE/b.$n" "$B"
    fxj side "$SUITE/b.$n/before" before "$ov"; fxj side "$SUITE/b.$n/after" after "$ov"
    FX_TICKET="$tk" fxj bundle "$B" "$SUITE/b.$n/before" "$SUITE/b.$n/after" "$sl" "$ho" "$FX/$DRV"
}
mkrb() { mkb "$1" yotamleo-org/Himmel yotamleo-org/himmel-evidence "$RKEY" "{$RV}"; }
stamp() {
    fxj patch "$B/manifest.json" "$1"; fxj resync "$B"
}
mkgh() {
    GH="$SUITE/gh.$1"; rm -rf "$GH"; mkdir -p "$GH/releases"
    printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$BASE40" "$HEAD40" > "$GH/pr.json"
    printf '{"login":"station-user","author_association":"MEMBER"}\n' > "$GH/user.json"
    printf '{"empty":false}\n' > "$GH/host.json"
    printf '[]\n' > "$GH/comments.json"
    : > "$GH/calls.jsonl"
}
reset() { rm -f "$SUITE/gate-calls.log" "$SUITE/gate-hook.sh" "$FX/gitleaks-tmpdir.log"; }
runpub() { OUT="$("$@" 2>&1)"; RC=$?; }
tgh() { runpub bash "$PUB" --bundle "$B" --test-gh "$GH" --pin-ref HEAD "$@"; }
tgh_nr() { runpub env -u EVIDENCE_RUN_DIR HIMMEL_TMP_ROOT="$HOME/himmel_tmp" bash "$PUB" --bundle "$B" --test-gh "$GH" --pin-ref HEAD "$@"; }
real() { runpub bash "$PUB" --bundle "$B" "$@"; }
ncalls() { if [ -s "$GH/calls.jsonl" ]; then wc -l < "$GH/calls.jsonl"; else echo 0; fi; }
opcount() { local c; c="$(grep -c "\"op\":\"$1\"" "$GH/calls.jsonl" 2>/dev/null)"; printf '%s' "${c:-0}"; }
gate_runs() { if [ -f "$SUITE/gate-calls.log" ]; then wc -l < "$SUITE/gate-calls.log"; else echo 0; fi; }
refused() {
    if [ "$RC" -eq "$2" ] && printf '%s\n' "$OUT" | grep -q "^EVIDENCE-REFUSED $3"; then pass "$1"; else bad "$1 (rc=$RC, wanted $2 $3; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
}
new_real_runs() {
    local now=""
    [ -d "$tmp_home_dir" ] && now="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
    printf '%s\n' "$now" | grep -vxF -f <(printf '%s\n' "$baseline_runs" "") || true
}
sentinel_want="$(date -d '2020-01-02 03:04:00' +%s)" # gnu-ok: Linux-only suite
mtime() { stat -c %Y "$1"; } # gnu-ok: Linux-only suite
clean() {
    local left new
    left="$(find "$EVIDENCE_RUN_DIR" "$HOME/himmel_tmp" -maxdepth 2 -name 'himmel-evidence.*' 2>/dev/null)"
    new="$(new_real_runs)"
    if [ -z "$left" ] && [ -z "$new" ] && [ "$(mtime "$HOME/himmel_tmp/evidence/.sentinel")" = "$sentinel_want" ] && [ "$(mtime "$HOME/himmel_tmp/evidence")" = "$sentinel_want" ] && [ ! -e "$HOME/.himmel/state/evidence" ]; then
        pass "$1: no himmel-evidence.* dir survives and the fixture sentinel is untouched"
    else
        bad "$1: leftover run dirs or a moved sentinel (left: $left new: $new)"
    fi
}
nogate() { [ "$(gate_runs)" -eq 0 ] && pass "$1: gate.sh never ran" || bad "$1: gate.sh ran"; }
nocalls() { [ "$(ncalls)" -eq 0 ] && pass "$1: zero transport calls" || bad "$1: $(ncalls) transport calls"; }

reset; mkgh c; mkb c
printf 'tampered\n' >> "$B/before/transcript.txt"
tgh
refused "(c) a verify failure on <run>/snap refuses with hash-mismatch" 1 "hash-mismatch before/transcript.txt"
nogate "(c)"; nocalls "(c)"; clean "(c)"

for variant in testgh testgh-norun real; do
    reset; mkgh d
    case "$variant" in real) mkrb d1 ;; *) mkb d1 ;; esac
    stamp 'j.sandbox="none";j.sides.before.sandbox="none";j.sides.after.sandbox="none"'
    case "$variant" in testgh) tgh ;; testgh-norun) tgh_nr ;; real) real ;; esac
    refused "(d) $variant: concordant sandbox none refuses with unsandboxed" 1 unsandboxed
    nogate "(d) $variant"; nocalls "(d) $variant"
    case "$variant" in real) mkrb d2 ;; *) mkb d2 ;; esac
    stamp 'j.sides.after.sandbox="none"'
    case "$variant" in testgh) tgh ;; testgh-norun) tgh_nr ;; real) real ;; esac
    refused "(d) $variant: a discordant sandbox refuses with stamp-mismatch" 1 stamp-mismatch
    nogate "(d) $variant"; nocalls "(d) $variant"
    clean "(d) $variant"
done

reset; mkgh e1; mkb e1
mkdir -p "$SUITE/evilbin"
printf 'require("node:fs").writeFileSync("%s/evil-ran", "x");\n' "$SUITE" > "$SUITE/evil.js"
printf '#!/usr/bin/env bash\nprintf x >> "%s/evil-git-ran"\nexec /usr/bin/git "$@"\n' "$SUITE" > "$SUITE/evilbin/git"
chmod +x "$SUITE/evilbin/git"
rm -f "$SUITE/evil-ran" "$SUITE/evil-git-ran"
runpub env NODE_OPTIONS="--require=$SUITE/evil.js" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.pager GIT_CONFIG_VALUE_0=x PATH="$SUITE/evilbin:$PATH" \
    TMPDIR="$SUITE/caller-tmp" EVIDENCE_CHROMIUM=x GH_TOKEN=x XDG_RUNTIME_DIR="$SUITE/evil" bash "$PUB" --bundle "$B"
refused "(e1) a poisoned real-mode call re-execs and refuses with slug on the snapshot" 1 slug
env_line="$(printf '%s\n' "$OUT" | grep '^EVIDENCE-ENV ' | head -n 1)"
names="${env_line#EVIDENCE-ENV }"
# shellcheck disable=SC2086
sorted="$(printf '%s\n' $names | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
leak=0
for n in NODE_OPTIONS GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 TMPDIR EVIDENCE_CHROMIUM GH_TOKEN XDG_RUNTIME_DIR EVIDENCE_RUN_DIR EVIDENCE_STATE_DIR EVIDENCE_IDENTITY_EXTRA HIMMEL_LEAK_DENYLIST GIT_CONFIG_GLOBAL; do
    case " $names " in *" $n "*) leak=1 ;; esac
done
case "$names" in *=*) leak=1 ;; esac
[ -n "$names" ] && [ "$names" = "$sorted" ] && [ "$leak" -eq 0 ] && pass "(e1) EVIDENCE-ENV lists sorted names only, with no seam, caller TMPDIR or XDG_RUNTIME_DIR" || bad "(e1) EVIDENCE-ENV line: $env_line"
[ ! -e "$SUITE/evil-ran" ] && [ ! -e "$SUITE/evil-git-ran" ] && pass "(e1) neither evil.js nor the evil git shim ever ran" || bad "(e1) caller code ran"
nogate "(e1)"; clean "(e1)"

scratch_row() {
    refused "$1" 2 scratch-unavailable
    nogate "$1"
}
reset; mkgh e1b; mkb e1b
tgh_fs() { runpub env HIMMEL_TMP_FSTYPE_UNKNOWN=1 bash "$PUB" --bundle "$B" --test-gh "$GH" --pin-ref HEAD; }
tgh_fs
scratch_row "(e1) HIMMEL_TMP_FSTYPE_UNKNOWN=1 fails closed with scratch-unavailable"
nocalls "(e1) fstype"
mkdir -p "$SUITE/ro"; chmod 0500 "$SUITE/ro"
runpub env EVIDENCE_RUN_DIR="$SUITE/ro/run" bash "$PUB" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
scratch_row "(e1) an unwritable EVIDENCE_RUN_DIR fails closed with scratch-unavailable"
chmod 0700 "$SUITE/ro"
if command -v findmnt >/dev/null 2>&1; then
    ram_dir="$(findmnt -rn -t tmpfs -o TARGET 2>/dev/null | head -n 1)"
    if [ -n "$ram_dir" ]; then
        runpub env EVIDENCE_RUN_DIR="$ram_dir/ev-ram" bash "$PUB" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
        scratch_row "(e1) a live RAM-backed EVIDENCE_RUN_DIR fails closed with scratch-unavailable"
        [ ! -e "$ram_dir/ev-ram" ] && pass "(e1) nothing was created on the RAM mount" || bad "(e1) created a dir on the RAM mount"
    else
        skip "(e1) no tmpfs mount to probe"
    fi
else
    skip "no-tmpfs-mount (findmnt absent)"
fi
FX2="$SUITE/fx2"
cp -R "$FX" "$FX2"
printf '\nhimmel_tmp_mkdir() { return 1; }\n' >> "$FX2/scripts/lib/himmel-tmp.sh"
git -C "$FX2" -c user.name=t -c user.email=t@t.invalid commit -q -am "no scratch"
git -C "$FX2" update-ref refs/remotes/origin/main "$(git -C "$FX2" rev-parse HEAD)"
mkrb e1c
runpub bash "$FX2/scripts/evidence/publish.sh" --bundle "$B"
scratch_row "(e1) real mode fails closed with scratch-unavailable when himmel_tmp_mkdir returns 1"
clean "(e1) scratch"
rm -rf "$FX2"

reset; mkgh f1; mkb f1
real
refused "(f1) real mode with a fixture slug refuses with slug" 1 slug
real --pin-ref HEAD
[ "$RC" -eq 2 ] && pass "(f1) real mode with --pin-ref exits 2" || bad "(f1) real --pin-ref (rc=$RC)"
for want in stamp-mismatch unsandboxed toolchain-test test-bundle; do
    mkrb f1r
    case "$want" in
        stamp-mismatch) stamp 'j.sides.before.test=true' ;;
        unsandboxed) stamp 'j.sandbox="none";j.sides.before.sandbox="none";j.sides.after.sandbox="none"' ;;
        toolchain-test) stamp 'j.toolchain="test";j.sides.before.toolchain="test";j.sides.after.toolchain="test";j.test=true;j.sides.before.test=true;j.sides.after.test=true' ;;
        test-bundle) stamp 'j.test=true;j.sides.before.test=true;j.sides.after.test=true' ;;
    esac
    real
    refused "(f1) real mode follows the stamp precedence: $want" 1 "$want"
done
mkb f1t yotamleo-org/Himmel yotamleo-org/himmel-evidence TEST-1
tgh
refused "(f1) test mode with a real manifest slug refuses with slug" 1 slug
mkb f1u "" "" "$WKEY"
tgh
refused "(f1) test mode with a non-TEST ticket refuses with ticket" 1 ticket
nogate "(f1)"; nocalls "(f1)"

mkdir -p "$SUITE/inner" "$SUITE/outer" "$OUTSIDE/gh"
mkgh f1v; cp -R "$GH/." "$SUITE/outer/"
GHO="$SUITE/outer"
mkb f1v
inv() {
    local label="$1"; shift
    runpub "$@"
    refused "(f1) $label refuses with invalid-test-gh" 2 invalid-test-gh
}
mkgh f1o; cp -R "$GH/." "$OUTSIDE/gh/"
inv "a --test-gh dir outside both TMPDIR and EVIDENCE_RUN_DIR" bash "$PUB" --bundle "$B" --test-gh "$OUTSIDE/gh" --pin-ref HEAD
inv "an unset EVIDENCE_RUN_DIR with a narrower TMPDIR" env -u EVIDENCE_RUN_DIR TMPDIR="$SUITE/inner" bash "$PUB" --bundle "$B" --test-gh "$GHO" --pin-ref HEAD
inv "an unset TMPDIR with a narrower EVIDENCE_RUN_DIR" env -u TMPDIR EVIDENCE_RUN_DIR="$SUITE/inner" bash "$PUB" --bundle "$B" --test-gh "$GHO" --pin-ref HEAD
inv "both bases unset" env -u TMPDIR -u EVIDENCE_RUN_DIR bash "$PUB" --bundle "$B" --test-gh "$GHO" --pin-ref HEAD
inv "an unset EVIDENCE_RUN_DIR with TMPDIR=/" env -u EVIDENCE_RUN_DIR TMPDIR=/ bash "$PUB" --bundle "$B" --test-gh "$GHO" --pin-ref HEAD
mkgh f1s; GH2="$GH"
ln -s pr.json "$GH2/link.json"
inv "a symlink under the dir" bash "$PUB" --bundle "$B" --test-gh "$GH2" --pin-ref HEAD
rm -f "$GH2/link.json"
printf '#!/bin/sh\n' > "$GH2/gh"; chmod 0755 "$GH2/gh"
inv "an executable regular file" bash "$PUB" --bundle "$B" --test-gh "$GH2" --pin-ref HEAD
rm -f "$GH2/gh"
if mkfifo "$GH2/fifo" 2>/dev/null; then
    inv "a FIFO" bash "$PUB" --bundle "$B" --test-gh "$GH2" --pin-ref HEAD
    rm -f "$GH2/fifo"
else
    skip "(f1) FIFO row (mkfifo unavailable)"
fi
[ ! -s "$GH2/calls.jsonl" ] && pass "(f1) the invalid dirs made zero transport calls" || bad "(f1) transport calls on an invalid dir"
nogate "(f1) invalid"; clean "(f1)"

reset; mkgh g1; mkb g1
runpub env CODEX_THREAD_ID=x bash "$PUB" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
refused "(g1) CODEX_THREAD_ID without CODEX_EXTERNAL_WRITES_OK refuses with lane" 2 lane
printf '%s\n' "$OUT" | grep -q '^EVIDENCE-ENV' && bad "(g1) printed EVIDENCE-ENV before the lane refusal" || pass "(g1) no re-exec happened: no EVIDENCE-ENV line"
nocalls "(g1)"

reset; mkgh p; mkb p
printf '\n' >> "$FX/scripts/evidence/secret-scan.mjs"
tgh
refused "(p) a changed toolchain file refuses with toolchain-not-main before any gate or transport" 2 "toolchain-not-main scripts/evidence/secret-scan.mjs"
fg checkout -q -- scripts/evidence/secret-scan.mjs
nogate "(p)"; nocalls "(p)"

MEDIA_OK=1
encoders=""
command -v ffmpeg >/dev/null 2>&1 && encoders="$(ffmpeg -hide_banner -encoders 2>/dev/null)"
if command -v ffprobe >/dev/null 2>&1 && printf '%s\n' "$encoders" | grep -q libx264; then :; else MEDIA_OK=0; skip "media-tool-missing"; fi
command -v gitleaks >/dev/null 2>&1 || { MEDIA_OK=0; skip "scanner-tool-missing"; }

if [ "$MEDIA_OK" -eq 1 ]; then
MEDIA="$SUITE/media"
mkdir -p "$MEDIA"
(
    cd "$MEDIA" || exit 1
    ffmpeg -hide_banner -loglevel error -f lavfi -i color=c=black:s=1920x1080 -frames:v 1 -y shot.png \
        && printf 'ffconcat version 1.0\nfile shot.png\nduration 0.125\nfile shot.png\nduration 0.125\nfile shot.png\n' > frames.ffconcat \
        && ffmpeg -hide_banner -loglevel error -f concat -safe 0 -i frames.ffconcat -c:v libx264 -pix_fmt yuv420p -r 8 -map_metadata -1 -metadata:s:v:0 encoder= -fflags +bitexact -flags:v +bitexact -bsf:v filter_units=remove_types=6 -movflags +faststart -y raw.mp4 \
        && ffmpeg -y -v error -i raw.mp4 -c copy -map_metadata -1 -map_metadata:s:v -1 -metadata:s:v:0 encoder= -fflags +bitexact -movflags +faststart rec.mp4 \
        && rm -f raw.mp4
) || { echo "FAIL - could not generate the media fixtures" >&2; exit 1; }
MJ="\"media\":\"$MEDIA\""

mbuild() {
    local n="$1" sl="$2" tk="$3" ov="$4" extra="${5-}"; shift 5
    B="$STATE/$n"; rm -rf "$SUITE/m.$n" "$B"
    fxj side "$SUITE/m.$n/before" before "{$MJ${ov:+,$ov}}"
    fxj side "$SUITE/m.$n/after" after "{$MJ${ov:+,$ov}${extra:+,$extra}}"
    OUT="$(node "$CMP" build --ticket "$tk" --pr 12 --slug "$sl" --base "$BASE40" --head "$HEAD40" --before "$SUITE/m.$n/before" --after "$SUITE/m.$n/after" --out "$B" "$@" 2>&1)"; RC=$?
    rm -f "$SUITE/gate-calls.log"
}
mt() { mbuild "$1" "$SLUG" TEST-1 "" "${2-}" --pin-ref HEAD; }
mt_ok() {
    local n="$1"
    if [ -n "${2-}" ]; then mt "$@"
    else
        RC=0
        if [ ! -d "$STATE/pristine" ]; then
            mt pristine
            [ "$RC" -eq 0 ] || rm -rf "$STATE/pristine"
        fi
        if [ "$RC" -eq 0 ]; then
            B="$STATE/$n"; rm -rf "$B"
            cp -a "$STATE/pristine" "$B"; RC=$?
            rm -f "$SUITE/gate-calls.log"
        fi
    fi
    [ "$RC" -eq 0 ] || bad "fixture build $n failed (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
}

for variant in run norun; do
    reset; mkgh a
    mt "a$variant" '"transcript":"step one done\n/home/canaryuser/x\nEVIDENCE-CLAIM holds\n"' # leak-allow: home-path
    if [ "$variant" = run ]; then tgh; else tgh_nr; fi
    if [ "$RC" -eq 1 ] && printf '%s\n' "$OUT" | grep -q '^EVIDENCE-GATE FINDING home-path after/transcript.txt'; then pass "(a) $variant: a gate finding exits 1"; else bad "(a) $variant (rc=$RC; got: $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"; fi
    [ "$(opcount release_create)" -eq 0 ] && [ "$(opcount release_upload)" -eq 0 ] && [ "$(opcount comment_post)" -eq 0 ] && [ "$(opcount comment_patch)" -eq 0 ] && pass "(a) $variant: no release call and no comment call" || bad "(a) $variant made a write call"
    clean "(a) $variant"
done
printf '#!/usr/bin/env bash\n# evidence: the fixture claim\n# not-shown: the fixture path\n# size: 160x45\n# verify: refactor\necho fixture\n' > "$SUITE/refactor.sh"
RBLOB="$(git hash-object --no-filters "$SUITE/refactor.sh")"
HOLD='"exit":0,"claim":"holds","transcript":"step one done\nEVIDENCE-CLAIM holds\n"'
for row in "fix(x): a|1" "chore: a|0"; do
    reset; mkgh b1
    B="$STATE/b1"; rm -rf "$SUITE/b.b1" "$B"
    for s in before after; do FX_BLOB="$RBLOB" fxj side "$SUITE/b.b1/$s" "$s" "{$MJ,$HOLD}"; done
    FX_BLOB="$RBLOB" fxj bundle "$B" "$SUITE/b.b1/before" "$SUITE/b.b1/after" "$SLUG" "$HOST" "$SUITE/refactor.sh"
    printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null,"title":"%s"}\n' "$BASE40" "$HEAD40" "${row%|*}" > "$GH/pr.json"
    tgh
    if [ "${row#*|}" = 1 ]; then
        refused "B1 a refactor bundle for a PR with a fix title is title-mismatch" 1 title-mismatch
    elif [ "$RC" -eq 0 ]; then pass "B1 control: the same bundle publishes under a chore title"
    else bad "B1 control (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
    clean "B1 ${row%|*}"
done

reset; mkgh a
KEY="shpat_$(printf '0a1b2c3d%.0s' 1 2 3 4)" # gitleaks:allow
mbuild areal yotamleo-org/Himmel "$RKEY" "$RV" "\"transcript\":\"step one done\\n$KEY\\nEVIDENCE-CLAIM holds\\n\"" # gitleaks:allow
: > "$FX/gitleaks-tmpdir.log"
real
if [ "$RC" -eq 1 ] && printf '%s\n' "$OUT" | grep -q 'EVIDENCE-GATE FINDING gitleaks:shopify-access-token'; then pass "(a) real mode: the gitleaks-only key exits 1 with its rule id"; else bad "(a) real gitleaks (rc=$RC; got: $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"; fi
logged_run=""
ok=1
while IFS= read -r t; do
    [ -n "$t" ] || continue
    case "$t" in "$PW_HOME"/himmel_tmp/himmel-evidence.*/scratch/evidence-gate.*) ;; *) ok=0 ;; esac
    himmel_tmp_ram "$t" && ok=0
    logged_run="${t%/scratch/*}"
done < "$FX/gitleaks-tmpdir.log"
[ "$ok" -eq 1 ] && [ -n "$logged_run" ] && pass "(a) real mode: gitleaks ran with TMPDIR on disk inside <passwd home>/himmel_tmp/himmel-evidence.<id>/scratch" || bad "(a) real-mode gitleaks TMPDIR (log: $(head -2 "$FX/gitleaks-tmpdir.log" | tr '\n' '|'))"
[ -n "$logged_run" ] && [ ! -e "$logged_run" ] && pass "(a) real mode: the logged run dir was deleted on EXIT" || bad "(a) logged run dir survives"
printf '%s\n' "$OUT" | grep -Eq 'EVIDENCE-REFUSED (stale-head|fork-pr|transport-error|tool-missing)' && bad "(a) real mode reached the transport" || pass "(a) real mode: the gate refused before any PR metadata read"
clean "(a) real"

reset; mkgh b; mt_ok b
printf 'exit 2\n' > "$SUITE/gate-hook.sh"
tgh
[ "$RC" -eq 2 ] && [ "$(opcount release_create)" -eq 0 ] && [ "$(ncalls)" -eq 0 ] && pass "(b) a gate exit 2 exits 2 with zero transport calls" || bad "(b) (rc=$RC, calls=$(ncalls))"
clean "(b)"

reset; mkgh e2; mt_ok e2
mkdir -p "$SUITE/evilbin"
printf '#!/usr/bin/env bash\nprintf x >> "%s/evil-gitleaks.log"\nexit 0\n' "$SUITE" > "$SUITE/evilbin/gitleaks"
chmod +x "$SUITE/evilbin/gitleaks"
rm -f "$SUITE/evil-ran" "$SUITE/evil-gitleaks.log" "$SUITE/gate-env.log"
cat > "$SUITE/gate-hook.sh" <<SH
if [ "\${2:-}" != --final-body ]; then
    { compgen -e | LC_ALL=C sort | tr '\n' ' '; printf '\nPATH=%s\nTMPDIR=%s\n' "\$PATH" "\$TMPDIR"; } > "$SUITE/gate-env.log"
fi
SH
runpub env NODE_OPTIONS="--require=$SUITE/evil.js" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.pager GIT_CONFIG_VALUE_0=x PATH="$SUITE/evilbin:$PATH" \
    EVIDENCE_CHROMIUM=x GH_TOKEN=x XDG_RUNTIME_DIR="$SUITE/evil" bash "$PUB" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
genv="$(sed -n 1p "$SUITE/gate-env.log" 2>/dev/null)"
gpath="$(grep '^PATH=' "$SUITE/gate-env.log" 2>/dev/null)"
gtmp="$(grep '^TMPDIR=' "$SUITE/gate-env.log" 2>/dev/null)"
leak=0
for n in NODE_OPTIONS GIT_CONFIG_COUNT EVIDENCE_CHROMIUM GH_TOKEN XDG_RUNTIME_DIR; do case " $genv " in *" $n "*) leak=1 ;; esac; done
case " $genv " in *" TMPDIR "*) ;; *) leak=1 ;; esac
[ "$RC" -eq 0 ] && [ "$leak" -eq 0 ] && [ "$gpath" = "PATH=/usr/local/bin:/usr/bin:/bin" ] && pass "(e2) the gate sees the test allowlist with the fixed PATH and no poisoned name" || bad "(e2) gate env (rc=$RC; names: $genv; $gpath; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
case "$gtmp" in "TMPDIR=$EVIDENCE_RUN_DIR"/himmel-evidence.*/scratch) pass "(e2) the gate TMPDIR is the internal <run>/scratch" ;; *) bad "(e2) gate TMPDIR: $gtmp" ;; esac
[ ! -e "$SUITE/evil-ran" ] && [ ! -e "$SUITE/evil-gitleaks.log" ] && pass "(e2) evil.js never ran and the evil gitleaks log is empty" || bad "(e2) caller code ran"
clean "(e2)"

reset; mkgh f2; mt_ok f2
TAG="$(jq -er .tag "$B/manifest.json")" || exit 1
mkdir -p "$GH/releases/$TAG"; chmod 0755 "$GH/releases" "$GH/releases/$TAG"
printf '{"pr_view":{"exit":1}}\n' > "$GH/faults.json"
mkdir -p "$HOME/.config/gh"; printf 'github.com:\n  oauth_token: canary-token\n' > "$HOME/.config/gh/hosts.yml"
rm -rf "$SUITE/poison-gh"
runpub env GH_TOKEN=canary GH_CONFIG_DIR="$SUITE/poison-gh" HTTPS_PROXY=http://127.0.0.1:1 bash "$PUB" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
[ "$RC" -eq 1 ] && [ "$(opcount pr_view)" -eq 1 ] && [ "$(ncalls)" -eq 1 ] && pass "(f2) the nested fixture passes the snapshot verify and first gate, then one pr_view fault exits 1" || bad "(f2) (rc=$RC, calls=$(ncalls); $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
[ "$(gate_runs)" -eq 1 ] && [ ! -e "$SUITE/poison-gh" ] && pass "(f2) the first gate ran once and the poison gh config was never touched" || bad "(f2) gate runs=$(gate_runs) poison=$([ -e "$SUITE/poison-gh" ] && echo touched)"
sed -n "/<<'JSGHFX'/,/^JSGHFX\$/p" "$PUB" > "$SUITE/ghfx.src"
if [ -s "$SUITE/ghfx.src" ] && ! grep -Eq 'child_process|node:(http|https|net|tls|dns|worker_threads)|fetch\(|require\(' "$SUITE/ghfx.src"; then pass "(f2) the fixture transport imports no child_process, network or fetch module"; else bad "(f2) transport imports"; fi
rm -f "$GH/faults.json"
clean "(f2)"

reset; mkgh g2; mt_ok g2
cat > "$SUITE/gate-hook.sh" <<SH
if [ "\${2:-}" != --final-body ]; then compgen -e | LC_ALL=C sort | tr '\n' ' ' > "$SUITE/gate-env.log"; fi
SH
runpub env CODEX_THREAD_ID=x CODEX_EXTERNAL_WRITES_OK=1 bash "$PUB" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
env_line="$(printf '%s\n' "$OUT" | grep '^EVIDENCE-ENV ' | head -n 1)"
genv="$(cat "$SUITE/gate-env.log" 2>/dev/null)"
case "$env_line $genv" in *CODEX_*) bad "(g2) a CODEX name survived: $env_line | $genv" ;; *) [ -n "$env_line" ] && [ -n "$genv" ] && [ "$RC" -eq 0 ] && pass "(g2) the authorized lane re-execs and neither CODEX name reaches EVIDENCE-ENV or the gate" || bad "(g2) (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))" ;; esac
clean "(g2)"

: > "$SUITE/gate-replay"
reset; mkgh h; mt_ok h
printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$BASE40" "$BASE40" > "$GH/pr.json"
tgh
refused "(h) a stale head refuses with stale-head" 1 stale-head
[ "$(opcount release_create)" -eq 0 ] && [ "$(opcount comment_post)" -eq 0 ] && pass "(h) a stale head wrote nothing" || bad "(h) stale head wrote"
printf '{"state":"OPEN","isCrossRepository":true,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$BASE40" "$HEAD40" > "$GH/pr.json"
tgh
refused "(h) isCrossRepository=true refuses with fork-pr" 1 fork-pr
printf '{"state":"OPEN","baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$BASE40" "$HEAD40" > "$GH/pr.json"
tgh
refused "(h) a PR answer without isCrossRepository fails closed with fork-pr" 1 fork-pr
prjson() { printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$1" "$2" > "$GH/pr.json"; }
rented='j.recorded_on="google"'
reset; mkgh r1; mt_ok r1; stamp "$rented"
prjson "$HEAD40" "$HEAD40"
tgh
refused "14011 GitHub names another base: stale-base" 1 stale-base
[ "$(opcount release_create)" -eq 0 ] && [ "$(opcount release_upload)" -eq 0 ] && [ "$(opcount comment_post)" -eq 0 ] && pass "14011 stale-base: nothing uploaded" || bad "14011 stale-base wrote"
reset; mkgh r2; mt_ok r2; stamp "$rented"
prjson "$BASE40" "$BASE40"
tgh
refused "14011 GitHub names another head: stale-head, as before" 1 stale-head
reset; mkgh r3; mt_ok r3; stamp "$rented"
tgh
[ "$RC" -eq 0 ] && [ "$(opcount release_upload)" -eq 1 ] && pass "14011 a rented recording with GitHub's base unchanged is published" || bad "14011 rented publish (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"

reset; mkgh h2; mt_ok h2
mkdir "$B/published.json"
tgh
refused "(h) a directory named published.json refuses with published-failed before the snapshot" 1 published-failed
nocalls "(h) sidecar dir"
reset; mkgh h3; mt_ok h3
rm -f "$B/gate.json"; mkdir "$B/gate.json"
tgh
refused "(h) a directory named gate.json refuses with stray-file at the snapshot" 1 stray-file
nocalls "(h) gate dir"

reset; mkgh i; mt_ok i
printf '{"empty":true}\n' > "$GH/host.json"
tgh
refused "(i) an empty host refuses with host-empty" 1 host-empty
[ "$(opcount release_create)" -eq 0 ] && [ "$(opcount release_view)" -eq 0 ] && pass "(i) no release call after host-empty" || bad "(i) release call after host-empty"

reset; mkgh j1; mt_ok j1
tgh
[ "$RC" -eq 0 ] && [ "$(opcount release_create)" -eq 1 ] && grep '"op":"release_create"' "$GH/calls.jsonl" | grep -q '"prerelease":true' && pass "(j) a missing release gives one release_create with prerelease true" || bad "(j) create (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
original="$B"
B="$STATE/replacement"
printf '[]\n' > "$GH/comments.json"
if node "$CMP" build --ticket TEST-1 --pr 13 --slug "$SLUG" --base "$BASE40" --head "$HEAD40" \
    --before "$SUITE/m.pristine/before" --after "$SUITE/m.pristine/after" --out "$B" --pin-ref HEAD; then
    replacement="$(jq -er .tag "$B/manifest.json")" || exit 1
    tgh
    if [ "$RC" -eq 0 ] && [ "$(opcount release_create)" -eq 2 ] &&
        cmp -s "$original/manifest.json" "$GH/releases/$TAG/manifest.json" &&
        cmp -s "$B/manifest.json" "$GH/releases/$replacement/manifest.json" &&
        jq -e '.pr == 13' "$B/published.json" >/dev/null; then
        pass "(j) a replacement PR publishes to the same host without overwriting the first PR"
    else
        bad "(j) replacement PR publish (rc=$RC; $OUT)"
    fi
else
    bad "(j) could not compose the replacement PR"
fi
reset; mkgh j2; mt_ok j2
mkdir -p "$GH/releases/$TAG"
tgh
[ "$RC" -eq 0 ] && [ "$(opcount release_create)" -eq 0 ] && [ "$(opcount release_upload)" -eq 1 ] && pass "(j) an existing release gives no create" || bad "(j) reuse (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"

reset; mkgh k; mt_ok k
SOURCE_TR="$(sha256sum "$B/before/transcript.txt" | cut -d' ' -f1)"
ORIG_SHA="$(sha256sum "$B/manifest.json" | cut -d' ' -f1)"
printf '%s\n' "$B" > "$SUITE/hook.bundle"
cat > "$SUITE/gate-hook.sh" <<SH
if [ "\${2:-}" != --final-body ]; then
    {
        case "\$1" in "\$EVIDENCE_RUN_DIR"/himmel-evidence.*/snap) echo snap-path-ok ;; *) echo snap-path-bad ;; esac
        [ -z "\$(find "\$1" -type d ! -perm 500)" ] && echo dirs-ok || echo dirs-bad
        [ -z "\$(find "\$1" -type f ! -perm 444)" ] && echo files-ok || echo files-bad
    } > "$SUITE/snapcheck.log"
    b2="\$(cat "$SUITE/hook.bundle")"
    printf 'MUTATED\n' >> "\$b2/before/transcript.txt"; printf 'MUTATED\n' >> "\$b2/EVIDENCE.md"
    node "$FXJ" patch "\$b2/manifest.json" 'j.sandbox="none"'
fi
SH
tgh
if [ "$RC" -eq 0 ] && [ "$(tr '\n' ' ' < "$SUITE/snapcheck.log")" = "snap-path-ok dirs-ok files-ok " ]; then pass "(k) the first gate runs on a 0500/0444 <run>/snap inside EVIDENCE_RUN_DIR"; else bad "(k) snapshot gate (rc=$RC; $(tr '\n' ' ' < "$SUITE/snapcheck.log" 2>/dev/null); $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
rel="$GH/releases/$TAG"
names="$(find "$rel" -maxdepth 1 -type f ! -name release.json -printf '%f\n' | LC_ALL=C sort | tr '\n' ' ')"
[ "$names" = "after-recording.mp4 after-screenshot.png after-transcript.txt before-after.mp4 before-recording.mp4 before-screenshot.png before-transcript.txt driver.sh manifest.json " ] && pass "(k) exactly the nine upload files reached the release" || bad "(k) uploaded names: $names"
[ "$(sha256sum "$rel/before-transcript.txt" | cut -d' ' -f1)" = "$SOURCE_TR" ] && [ "$(sha256sum "$rel/manifest.json" | cut -d' ' -f1)" = "$ORIG_SHA" ] && pass "(k) mutating the caller bundle during the first gate changed no staged byte" || bad "(k) staged bytes changed"
cb="$(fxj comment-body "$GH" 1001)"
case "$cb" in *MUTATED*) bad "(k) the posted comment carries a mutated byte" ;; *"<!-- himmel:evidence-$HEAD40 -->"*) pass "(k) the posted comment is the snapshot's EVIDENCE.final.md" ;; *) bad "(k) comment body" ;; esac
grep '"op":"release_upload"' "$GH/calls.jsonl" | grep -q '"clobber":false' && pass "(k) upload passes the staged paths with no clobber" || bad "(k) clobber"
OUT2="$(fxj check-published "$B" "$HEAD40" "$SLUG" "$HOST" "$TAG" "$ORIG_SHA" 2>&1)" && pass "(k) published.json matches the exact D8.10 schema" || bad "(k) published.json ($OUT2)"
clean "(k) full publish, run dir"
UUID_RE='https://github.com/user-attachments/assets/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
ncomments() { node -e 'process.stdout.write(String(JSON.parse(require("node:fs").readFileSync(process.argv[1] + "/comments.json", "utf8")).length))' "$GH"; }
want_url() { local h; h="$(sha256sum "$1" | cut -d' ' -f1)"; printf 'https://github.com/user-attachments/assets/%s-%s-%s-%s-%s' "${h:0:8}" "${h:8:4}" "${h:12:4}" "${h:16:4}" "${h:20:12}"; }
attach_on() { printf '{"enabled":true}\n' > "$GH/attach.json"; }

reset; mkgh ka; attach_on; mt_ok ka
tgh
cb="$(fxj comment-body "$GH" 1001)"
WANT_URL="$(want_url "$B/before-after.mp4")"
[ "$RC" -eq 0 ] && pass "(k3) an attach-capable publish exits 0" || bad "(k3) attach publish (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
grep -qxF "$WANT_URL" <<<"$cb" && pass "(k3) the posted comment carries before-after.mp4 as a bare user-attachments URL line" || bad "(k3) no inline URL line in the comment"
case "$cb" in *"releases/download/$TAG/before-after.mp4"*) bad "(k3) the comment still links the release copy of the video" ;; *) pass "(k3) the video placeholder holds the inline URL, not the release link" ;; esac
case "$cb" in *"releases/download/$TAG/before-recording.mp4"*"releases/download/$TAG/after-recording.mp4"*) pass "(k3) the per-side recordings still link the release assets" ;; *) bad "(k3) per-side recording links changed" ;; esac
[ "$(opcount attach_supported)" -eq 1 ] && [ "$(opcount attach_comment)" -eq 1 ] && [ "$(opcount comment_post)" -eq 0 ] && [ "$(opcount comment_patch)" -eq 1 ] && [ "$(opcount comment_delete)" -eq 0 ] && [ "$(ncomments)" -eq 1 ] && pass "(k3) the attach comment became the evidence comment: one comment, no post, no delete" || bad "(k3) call counts attach=$(opcount attach_comment) post=$(opcount comment_post) patch=$(opcount comment_patch) delete=$(opcount comment_delete) comments=$(ncomments)"
grep -qxF "$WANT_URL" "$B/EVIDENCE.final.md" && pass "(k3) EVIDENCE.final.md in the bundle carries the inline URL" || bad "(k3) EVIDENCE.final.md lacks the inline URL"
grep -q "^EVIDENCE-INLINE $WANT_URL" <<<"$OUT" && pass "(k3) the run reports the inline URL" || bad "(k3) no EVIDENCE-INLINE line"
grep -qF '"op":"attach_comment","slug":"'"$SLUG"'","pr":12,"file":"before-after.mp4"' "$GH/calls.jsonl" && pass "(k3) only before-after.mp4 is attached" || bad "(k3) attach file"
[ -f "$GH/releases/$TAG/before-after.mp4" ] && [ "$(sha256sum "$GH/releases/$TAG/before-after.mp4" | cut -d' ' -f1)" = "$(sha256sum "$B/before-after.mp4" | cut -d' ' -f1)" ] && pass "(k3) the release archive still holds before-after.mp4" || bad "(k3) release copy of before-after.mp4"
OUT2="$(fxj check-published "$B" "$HEAD40" "$SLUG" "$HOST" "$TAG" "$(sha256sum "$B/manifest.json" | cut -d' ' -f1)" 2>&1)" && pass "(k3) published.json keeps the exact schema on the attach path" || bad "(k3) published.json ($OUT2)"
clean "(k3) attach publish"

reset; mkgh kb; mt_ok kb
tgh
cb="$(fxj comment-body "$GH" 1001)"
if [ "$RC" -eq 0 ] && [ "$(opcount attach_supported)" -eq 1 ] && [ "$(opcount attach_comment)" -eq 0 ] && [ "$(opcount comment_post)" -eq 1 ] && [ "$(ncomments)" -eq 1 ] \
    && ! grep -Eq "$UUID_RE" <<<"$cb" && grep -qxF "https://github.com/$HOST/releases/download/$TAG/before-after.mp4" <<<"$cb"; then pass "(k4) a gh without --attach falls back to the release link and a normal comment post"; else bad "(k4) old gh fallback (rc=$RC; post=$(opcount comment_post) attach=$(opcount attach_comment); $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
grep -q '^EVIDENCE-INLINE unavailable' <<<"$OUT" && pass "(k4) the fallback is reported" || bad "(k4) no fallback line"
[ -f "$GH/releases/$TAG/before-after.mp4" ] && pass "(k4) the release archive still holds before-after.mp4 on the fallback" || bad "(k4) fallback release copy"
clean "(k4) attach unsupported"

reset; mkgh kc; attach_on; mt_ok kc
printf '{"attach_comment":{"exit":1}}\n' > "$GH/faults.json"
tgh
cb="$(fxj comment-body "$GH" 1001)"
if [ "$RC" -eq 0 ] && [ "$(opcount attach_comment)" -eq 1 ] && [ "$(opcount comment_post)" -eq 1 ] && [ "$(ncomments)" -eq 1 ] && ! grep -Eq "$UUID_RE" <<<"$cb" && grep -qF "releases/download/$TAG/before-after.mp4" <<<"$cb"; then pass "(k5) a failed attach upload falls back to the release link with one comment"; else bad "(k5) attach failure fallback (rc=$RC; comments=$(ncomments); $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi

reset; mkgh kd; attach_on; mt_ok kd
printf '{"attach_no_url":true}\n' > "$GH/faults.json"
tgh
cb="$(fxj comment-body "$GH" 1001)"
if [ "$RC" -eq 0 ] && [ "$(opcount comment_delete)" -eq 1 ] && [ "$(ncomments)" -eq 1 ] && grep -qF "<!-- himmel:evidence-$HEAD40 -->" <<<"$cb" && ! grep -Eq "$UUID_RE" <<<"$cb"; then pass "(k6) an attach comment with no asset URL is deleted and the fallback posts the one comment"; else bad "(k6) no-url cleanup (rc=$RC; comments=$(ncomments) delete=$(opcount comment_delete); $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi

reset; mkgh ke; mt_ok ke
tgh
attach_on
: > "$GH/calls.jsonl"
tgh
cb="$(fxj comment-body "$GH" 1001)"
WANT_URL="$(want_url "$B/before-after.mp4")"
if [ "$RC" -eq 0 ] && [ "$(opcount comment_patch)" -eq 1 ] && [ "$(opcount comment_post)" -eq 0 ] && [ "$(opcount comment_delete)" -eq 1 ] && [ "$(ncomments)" -eq 1 ] && grep -qxF "$WANT_URL" <<<"$cb"; then pass "(k7) re-publishing over an existing evidence comment patches it with the inline URL and deletes the upload comment"; else bad "(k7) republish (rc=$RC; patch=$(opcount comment_patch) post=$(opcount comment_post) delete=$(opcount comment_delete) comments=$(ncomments); $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
rm -f "$B/published.json" "$B/EVIDENCE.final.md"
: > "$GH/calls.jsonl"
tgh
if [ "$RC" -eq 0 ] && [ "$(ncomments)" -eq 1 ] && [ "$(opcount comment_delete)" -eq 1 ]; then pass "(k7) a second inline re-publish still leaves exactly one comment"; else bad "(k7) second republish (rc=$RC; comments=$(ncomments))"; fi
clean "(k7) republish"

reset; mkgh kf; attach_on; mt_ok kf
printf '{"comment_patch":{"exit":1}}\n' > "$GH/faults.json"
tgh
if [ "$RC" -eq 1 ] && grep -q '^EVIDENCE-REFUSED transport-error comment_patch' <<<"$OUT" && [ "$(ncomments)" -eq 0 ]; then pass "(k8) a failure after the attach upload removes the upload comment, leaving no stray comment"; else bad "(k8) cleanup after failure (rc=$RC; comments=$(ncomments); $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
clean "(k8) cleanup"

reset; mkgh kg; attach_on; mt_ok kg
printf '{"attach_lost":true}\n' > "$GH/faults.json"
tgh
if [ "$RC" -eq 0 ] && [ "$(opcount comment_delete)" -eq 1 ] && [ "$(ncomments)" -eq 1 ] && [ "$(opcount comment_post)" -eq 1 ]; then pass "(k9) an upload whose response was lost is found by its text and deleted, leaving one comment"; else bad "(k9) lost upload response (rc=$RC; comments=$(ncomments) delete=$(opcount comment_delete); $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi

for ak in on off; do
    reset; mkgh kh; [ "$ak" = off ] || attach_on; mt_ok kh
    UA_LINE='https://github.com/user-attachments/assets/00000000-0000-0000-0000-000000000000'
    awk -v u="$UA_LINE" '/^\*\*Not shown:\*\*/ { print u; print "" } { print }' "$B/EVIDENCE.md" > "$B/EVIDENCE.new" && mv "$B/EVIDENCE.new" "$B/EVIDENCE.md"
    tgh
    refused "(k10) attach $ak: an attachment URL already in the bundle's comment text refuses with inline-url" 1 inline-url
    [ "$(opcount comment_post)" -eq 0 ] && [ "$(ncomments)" -eq 0 ] && pass "(k10) attach $ak: nothing was posted" || bad "(k10) attach $ak posted (comments=$(ncomments))"
done
clean "(k10) foreign attachment url"

reset; mkgh k2; mt_ok k2
tgh_nr
[ "$RC" -eq 0 ] && pass "(k) a full publish succeeds with the default scratch root" || bad "(k) norun publish (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
clean "(k) full publish, default scratch"
reset; mkgh k3; mt_ok k3
mkdir -p "$GH/releases/$TAG"; printf 'other bytes\n' > "$GH/releases/$TAG/driver.sh"
tgh
refused "(k) an existing asset with different bytes refuses with asset-differs" 1 asset-differs
[ "$(opcount release_upload)" -eq 0 ] && pass "(k) asset-differs uploaded nothing" || bad "(k) uploaded after asset-differs"
reset; mkgh k4; mt_ok k4
printf '{"release_view":{"tamper":{"file":"before-transcript.txt","append":"x"}}}\n' > "$GH/faults.json"
tgh
refused "(k) a mutated staged transcript refuses with hash-mismatch before upload" 1 "hash-mismatch before-transcript.txt"
[ "$(opcount release_upload)" -eq 0 ] && pass "(k) nothing was uploaded after the staged mutation" || bad "(k) uploaded after tamper"
reset; mkgh k5; mt_ok k5
printf '{"release_view":{"tamper":{"file":"driver.sh","append":"x"}}}\n' > "$GH/faults.json"
tgh
refused "(k) a mutated staged driver.sh refuses with hash-mismatch before upload" 1 "hash-mismatch driver.sh"
reset; mkgh k6; mt_ok k6
printf '{"release_view":{"tamper":{"file":"manifest.json","append":" "}}}\n' > "$GH/faults.json"
tgh
refused "(k) a mutated staged manifest.json refuses with hash-mismatch before upload" 1 "hash-mismatch manifest.json"
reset; mkgh k7; mt_ok k7
printf '{"release_view":{"tamper":{"file":"driver.sh","plant":"extra.txt"}}}\n' > "$GH/faults.json"
tgh
refused "(k) a planted ninth staged file refuses with stray-file before upload" 1 stray-file
[ "$(opcount release_upload)" -eq 0 ] && pass "(k) nothing was uploaded after the stray file" || bad "(k) uploaded after stray"
reset; mkgh k8; mt_ok k8
printf 'extra\n' > "$B/extra.txt"
tgh
refused "(k) an unlisted bundle file refuses with stray-file at the snapshot" 1 stray-file
nocalls "(k) stray"
reset; mkgh k9; mt_ok k9
printf 'tampered\n' >> "$B/driver.sh"
tgh
refused "(k) a bundle whose driver.sh drifted refuses at verify" 1 "hash-mismatch driver.sh"
clean "(k) refusals"

LEDGER="$HOME/.himmel/state/pr-poll/own-comments.tsv"
rm -rf "${HOME:?}/.himmel"
reset; mkgh l1; mt_ok l1
cat > "$GH/comments.json" <<JSON
[{"id":1001,"body":"old\n<!-- himmel:evidence-aaaa -->","user":{"login":"station-user"},"author_association":"MEMBER","html_url":"u1"},
 {"id":1002,"body":"theirs\n<!-- himmel:evidence-bbbb -->","user":{"login":"someone-else"},"author_association":"MEMBER","html_url":"u2"},
 {"id":1005,"body":"newer own\n<!-- himmel:evidence-cccc -->","user":{"login":"station-user"},"author_association":"MEMBER","html_url":"u3"}]
JSON
tgh
if [ "$RC" -eq 0 ] && [ "$(opcount comment_patch)" -eq 1 ] && [ "$(opcount comment_post)" -eq 0 ] && grep '"op":"comment_patch"' "$GH/calls.jsonl" | grep -q '"id":1005'; then pass "(l) the newest own-login evidence comment is PATCHed"; else bad "(l) patch (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
awk -F'\t' '$1=="1005" && $3=="evidence-publish" && $4=="12" {ok=1} END {exit !ok}' "$LEDGER" 2>/dev/null && pass "(l-ledger) a PATCHed evidence comment id is recorded in the own-comment ledger" || bad "(l-ledger) patch id missing; ledger='$(cat "$LEDGER" 2>/dev/null)'"
[ "$(fxj comment-body "$GH" 1002)" = $'theirs\n<!-- himmel:evidence-bbbb -->' ] && [ "$(fxj comment-body "$GH" 1001)" = $'old\n<!-- himmel:evidence-aaaa -->' ] && pass "(l) another login's comment and an older own comment are untouched" || bad "(l) other comments changed"
reset; mkgh l2; mt_ok l2
cat > "$GH/comments.json" <<JSON
[{"id":1002,"body":"theirs\n<!-- himmel:evidence-bbbb -->","user":{"login":"someone-else"},"author_association":"MEMBER","html_url":"u2"}]
JSON
tgh
[ "$RC" -eq 0 ] && [ "$(opcount comment_post)" -eq 1 ] && [ "$(opcount comment_patch)" -eq 0 ] && pass "(l) with no own comment a POST happens" || bad "(l) post (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
if grep '"op":"comment_post"' "$GH/calls.jsonl" | grep -q '"input":"comment.json"' && ! grep '"op":"comment_post"' "$GH/calls.jsonl" | grep -q 'MEMBER\|Evidence\|body'; then pass "(m) the comment goes in by --input file, never inline in argv"; else bad "(m) input file"; fi
[ "$(fxj comment-body "$GH" 1003)" = "$(cat "$B/EVIDENCE.final.md")" ] && pass "(m) the posted body equals the installed EVIDENCE.final.md bytes" || bad "(m) body differs from EVIDENCE.final.md"
[ -f "$B/gate.json" ] && [ -f "$B/published.json" ] && ! printf '%s\n' "$OUT" | grep -q stray && pass "(m) the sidecars are installed in the bundle" || bad "(m) sidecars"
awk -F'\t' '$1=="1003" && $3=="evidence-publish" && $4=="12" {ok=1} END {exit !ok}' "$LEDGER" 2>/dev/null && pass "(l-ledger) a POSTed evidence comment id is recorded in the own-comment ledger" || bad "(l-ledger) post id missing; ledger='$(cat "$LEDGER" 2>/dev/null)'"
reset; mkgh l3; mt_ok l3
rm -rf "${HOME:?}/.himmel"; mkdir -p "$SUITE/ledger-target" "$HOME/.himmel/state"; ln -s "$SUITE/ledger-target" "$HOME/.himmel/state/pr-poll"
tgh
[ "$RC" -eq 0 ] && [ "$(opcount comment_post)" -eq 1 ] && grep -q '^EVIDENCE-PUBLISHED ' <<<"$OUT" && [ -L "$HOME/.himmel/state/pr-poll" ] && [ ! -s "$SUITE/ledger-target/own-comments.tsv" ] && pass "(l-ledger) a ledger that cannot be written does not fail the publish" || bad "(l-ledger) best-effort (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
rm -rf "${HOME:?}/.himmel"

reset; mkgh n1; mt_ok n1
printf '{"readback":{"body":"no marker here"}}\n' > "$GH/faults.json"
tgh
[ "$RC" -eq 1 ] && [ ! -e "$B/published.json" ] && pass "(n) a read-back without the marker exits 1 with no published.json" || bad "(n) marker (rc=$RC)"
clean "(n) marker"
reset; mkgh n2; mt_ok n2
printf '{"login":"station-user","author_association":"NONE"}\n' > "$GH/user.json"
tgh
[ "$RC" -eq 1 ] && [ ! -e "$B/published.json" ] && pass "(n) a read-back with author_association NONE exits 1" || bad "(n) association (rc=$RC)"
clean "(n) association"

rm -f "$SUITE/gate-replay"
reset; mkgh q; mt_ok q
printf 'canary-operator-name\ncanary-host\nreleases/download\n' > "$SUITE/identity-q"
runpub env EVIDENCE_IDENTITY_EXTRA="$SUITE/identity-q" bash "$PUB" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
if [ "$RC" -eq 1 ] && printf '%s\n' "$OUT" | grep -q '^EVIDENCE-GATE FINDING identity' && [ "$(gate_runs)" -eq 2 ] && [ "$(opcount release_upload)" -eq 1 ] && [ "$(opcount comment_post)" -eq 0 ] && [ ! -e "$B/published.json" ]; then pass "(q) the second gate on EVIDENCE.final.md fails with identity after the upload and before any comment"; else bad "(q) second gate (rc=$RC, gates=$(gate_runs); $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"; fi
clean "(q)"

cap_ok=0; sb_ok=0
script_help="$({ /usr/bin/script --help || /bin/script --help; } 2>&1)"
case "$script_help" in *log-timing*) cap_ok=1 ;; esac
{ /usr/bin/bwrap --ro-bind / / true || /bin/bwrap --ro-bind / / true; } >/dev/null 2>&1 \
    && { /usr/bin/systemd-run --user --scope --quiet true || /bin/systemd-run --user --scope --quiet true; } >/dev/null 2>&1 && sb_ok=1
if [ "$cap_ok" -eq 1 ]; then
    BIN="$SUITE/bin"; mkdir -p "$BIN"
    printf '#!/usr/bin/env bash\nfor a; do last="$a"; done\ncp "%s/rec.mp4" "$last"\n' "$MEDIA" > "$BIN/ffmpeg"
    printf '#!/usr/bin/env bash\nfor a; do case "$a" in --screenshot=*) shot="${a#--screenshot=}" ;; esac; done\ncp "%s/shot.png" "$shot"\n' "$MEDIA" > "$BIN/chromium"
    chmod +x "$BIN/ffmpeg" "$BIN/chromium"
    e2e() {
        local n="$1"; shift
        rm -rf "$SUITE/o.$n"; mkdir -p "$SUITE/o.$n"
        local s r
        for s in before after; do
            r="$HEAD40"; [ "$s" = before ] && r="$BASE40"
            OUT="$(env EVIDENCE_CHROMIUM="$BIN/chromium" EVIDENCE_FFMPEG="$BIN/ffmpeg" bash "$FX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side "$s" --ref "$r" --driver-ref "$HEAD40" --pr 12 --slug "$SLUG" --out "$SUITE/o.$n/$s" --pin-ref HEAD --test-gh "$GH" "$@" 2>&1)"; RC=$?
            [ "$RC" -eq 0 ] || return 1
        done
        B="$STATE/o$n"; rm -rf "$B"
        OUT="$(node "$CMP" build --ticket TEST-1 --pr 12 --slug "$SLUG" --base "$BASE40" --head "$HEAD40" --before "$SUITE/o.$n/before" --after "$SUITE/o.$n/after" --out "$B" --pin-ref HEAD ${E2E_BUILD:-} 2>&1)"; RC=$?
        [ "$RC" -eq 0 ]
    }
    if [ "$sb_ok" -eq 1 ]; then
        reset; mkgh o1
        if E2E_BUILD="" e2e sb; then
            tgh
            if [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -q '^EVIDENCE-PUBLISHED ' && grep -q '"test": true' "$B/published.json"; then pass "(o) the sandbox chain record -> build -> publish prints EVIDENCE-PUBLISHED with test true"; else bad "(o) sandbox publish (rc=$RC; $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"; fi
            clean "(o) initial"
            OUTG="$(bash "$FX/scripts/evidence/gate.sh" "$B" 2>&1)"; RCG=$?
            tgh
            if [ "$RCG" -eq 0 ] && [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -q '^EVIDENCE-PUBLISHED ' && ! printf '%s\n' "$OUT$OUTG" | grep -q 'stray-file\|Permission denied' && [ -f "$B/EVIDENCE.final.md" ] && [ -f "$B/gate.json" ] && [ -f "$B/published.json" ]; then pass "(o) re-running the gate and publish on a published bundle replaces the sidecars without stray-file"; else bad "(o) repeat (rc=$RCG/$RC; $(printf '%s' "$OUTG$OUT" | head -4 | tr '\n' '|'))"; fi
            clean "(o) repeat"
        else
            bad "(o) sandbox chain could not record/build (rc=$RC; $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"
        fi
    else
        skip "no-sandbox-available (o sandbox leg)"
    fi
    reset; mkgh o2
    if E2E_BUILD="--allow-unsandboxed" e2e ns --no-sandbox; then
        tgh
        refused "(o) the no-sandbox chain refuses at publish with unsandboxed" 1 unsandboxed
        nocalls "(o) no-sandbox"; clean "(o) no-sandbox"
    else
        bad "(o) no-sandbox chain could not record/build (rc=$RC; $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"
    fi
else
    skip "capture-tool-missing (row o)"
fi
else
    skip "rows (a), (b), (e2), (f2), (g2), (h)-(o) and (q): media or scanner tool missing"
fi

[ "$(mtime "$HOME/himmel_tmp/evidence/.sentinel")" = "$sentinel_want" ] && [ "$(mtime "$HOME/himmel_tmp/evidence")" = "$sentinel_want" ] && pass "fixture sentinel mtime is intact" || bad "fixture sentinel mtime changed"
[ ! -e "$HOME/.himmel/state/evidence" ] && pass "no home state dir was created" || bad "home state dir created"
left="$(find "$EVIDENCE_RUN_DIR" "$HOME/himmel_tmp" -maxdepth 2 -name 'himmel-evidence.*' 2>/dev/null)"
[ -z "$left" ] && pass "no himmel-evidence.* dir survives in the fixture roots" || bad "fixture run dirs survive"
new_runs="$(new_real_runs)"
[ -z "$new_runs" ] && pass "this suite left no new himmel-evidence.* dir under the real temp root" || bad "new himmel-evidence.* dirs survive"
if git -C "$ROOT" rev-parse -q --verify origin/main >/dev/null 2>&1; then
    bash "$ROOT/scripts/lint/check-no-tmp-literal.sh" --range origin/main >/dev/null 2>&1 && pass "check-no-tmp-literal passes against origin/main" || bad "check-no-tmp-literal failed"
else
    skip "check-no-tmp-literal (no origin/main ref)"
fi

printf '%s passed, %s failed, %s skipped\n' "$P" "$FAILN" "$SKIPN"
[ "$FAILN" -eq 0 ] && [ "$P" -gt 0 ]
