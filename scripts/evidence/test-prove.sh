#!/usr/bin/env bash
# Promise: prove.sh binds a published bundle to its owed proof by re-running the After driver at the merge commit, and refuses with no artifact every mode, stamp, published state, environment, scratch or pin that is wrong.
# Layer: shell CLI over a fixture git repo and a data-only gh fixture directory, with the real record.sh, compose.mjs, publish.sh, proof-validate.py and owe.sh in the integration rows.
# Nearest test: test-publish.sh covers publishing a bundle; it never merges, re-records at a merge commit or writes a proof artifact.
# shellcheck disable=SC2015,SC2016,SC2119,SC2120,SC2337
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only (requires GNU find/stat/date)" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
P=0
FAILN=0
SKIPN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
skip() { SKIPN=$((SKIPN + 1)); printf 'SKIP %s\n' "$1"; }

[ -f "$ROOT/scripts/evidence/prove.sh" ] || { echo "FAIL - scripts/evidence/prove.sh does not exist" >&2; exit 1; }

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
tmp_home_dir="$(himmel_tmp_home_root)" || tmp_home_dir=""
baseline_runs=""
[ -d "$tmp_home_dir" ] && baseline_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
SUITE="$(himmel_tmp_mkdir test-prove)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
OUTSIDE="$(himmel_tmp_mkdir test-prove-outside)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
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
PRV="$FX/scripts/evidence/prove.sh"
fg() { git -C "$FX" -c user.name=t -c user.email=t@t.invalid "$@"; }
TFILES="scripts/evidence/record.sh scripts/evidence/render.mjs scripts/evidence/secret-scan.mjs scripts/evidence/gate.sh scripts/evidence/compose.mjs
scripts/evidence/publish.sh scripts/evidence/prove.sh scripts/handover/chief-kit/redact.mjs scripts/handover/chief-kit/bucket-gitleaks.sh
scripts/guardrails/leak-classes.sh scripts/lib/session-lane.sh scripts/lib/himmel-tmp.sh .gitleaks.toml"
mkdir -p "$FX"
git -C "$FX" init -q -b main
for p in $TFILES; do
    [ -f "$ROOT/$p" ] || continue
    mkdir -p "$FX/$(dirname "$p")"; cp "$ROOT/$p" "$FX/$p"
done
cp "$FX/scripts/evidence/record.sh" "$FX/scripts/evidence/record-real.sh"
cat > "$FX/scripts/evidence/record.sh" <<SH
#!/usr/bin/env bash
[ "\${1:-}" = --print-header ] || printf 'TMPDIR=%s\nEVIDENCE_RUN_DIR=%s\nARGV=%s\n' "\${TMPDIR:-}" "\${EVIDENCE_RUN_DIR:-}" "\$*" >> "$FX/record-spy.log"
exec bash "\${BASH_SOURCE[0]%/*}/record-real.sh" "\$@"
SH
cp "$FX/scripts/evidence/compose.mjs" "$FX/scripts/evidence/compose-real.mjs"
cat > "$FX/scripts/evidence/compose.mjs" <<JS
import { appendFileSync } from 'node:fs';
appendFileSync('$FX/prove-tmpdir.log', \`\${process.env.TMPDIR ?? ''}\n\`);
await import('./compose-real.mjs');
JS
cp "$FX/scripts/handover/chief-kit/bucket-gitleaks.sh" "$FX/scripts/handover/chief-kit/bucket-gitleaks-real.sh"
cat > "$FX/scripts/handover/chief-kit/bucket-gitleaks.sh" <<SH
#!/usr/bin/env bash
printf '%s\n' "\${TMPDIR:-}" >> "$FX/gitleaks-tmpdir.log"
exec bash "\${BASH_SOURCE[0]%/*}/bucket-gitleaks-real.sh" "\$@"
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
if [ "$(cat app.txt)" = v2 ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: app.txt is not v2"
exit 1
SH
printf 'v2\n' > "$FX/app.txt"
fg add -A && fg commit -q -m head
HEAD40="$(fg rev-parse HEAD)"
HEAD12="${HEAD40:0:12}"
printf 'merged\n' > "$FX/notes.txt"
fg add -A && fg commit -q -m merge
MERGE40="$(fg rev-parse HEAD)"
printf 'v1\n' > "$FX/app.txt"
fg add -A && fg commit -q -m revert
REVERT40="$(fg rev-parse HEAD)"
OFF40="$(fg commit-tree "$HEAD40^{tree}" -p "$BASE40" -m off-main)"
TAG="ev-test-1-$HEAD12"
BLOB="$(fg rev-parse "$HEAD40:$DRV")"
fg update-ref refs/remotes/origin/main "$REVERT40"
export FX_BASE="$BASE40" FX_HEAD="$HEAD40" FX_BLOB="$BLOB" FX_DRIVER="$DRV"
RKEY="$(printf '%s-%s' ABC 99)"
RV="\"toolchain\":\"main@$REVERT40\",\"test\":false"

cat > "$FXJ" <<'JS'
import { readFileSync, writeFileSync, mkdirSync, copyFileSync, readdirSync, existsSync } from 'node:fs';
import { createHash } from 'node:crypto';
const sha = (b) => createHash('sha256').update(b).digest('hex');
const rj = (p) => JSON.parse(readFileSync(p, 'utf8'));
const wj = (p, j) => writeFileSync(p, `${JSON.stringify(j, null, 2)}\n`);
const [cmd, ...a] = process.argv.slice(2);
const E = process.env;
const UPLOAD = ['before-screenshot.png', 'before-recording.mp4', 'before-transcript.txt', 'after-screenshot.png', 'after-recording.mp4', 'after-transcript.txt', 'driver.sh', 'manifest.json', 'before-after.mp4'];
const body = (m, urls) => {
    const u = (n) => (urls ? `https://github.com/${m.host}/releases/download/${m.tag}/${n}` : `{{asset:${n}}}`);
    return ['## Evidence', '', 'The fixture claim. One driver ran on both commits in an offline Linux sandbox.', '',
        '| Before | After |', '| --- | --- |',
        `| ![Before: claim](${u('before-screenshot.png')}) | ![After: claim](${u('after-screenshot.png')}) |`,
        '', `Driver: [driver.sh](${u('driver.sh')}) · [manifest.json](${u('manifest.json')}) sha256 \`DIGEST\`.`, '',
        '**Not shown:**', '- the fixture path', '', m.marker, ''].join('\n');
};
if (cmd === 'side') {
    const [d, side, over] = a;
    const s = { ref: side === 'before' ? E.FX_BASE : E.FX_HEAD, blob: E.FX_BLOB, driverPath: E.FX_DRIVER, sandbox: 'bwrap', toolchain: 'test', test: true, mode: 'pr', notShown: ['the fixture path'], ...JSON.parse(over || '{}') };
    const before = side === 'before';
    mkdirSync(`${d}/frames`, { recursive: true });
    const frames = {};
    for (const n of ['00000', '00001']) {
        const t = `fixture label | fixture claim\nrow two text ${n}\n`;
        writeFileSync(`${d}/frames/${n}.txt`, t);
        frames[`${n}.txt`] = sha(t);
    }
    const fin = 'fixture label | fixture claim\nrow two text final\n';
    writeFileSync(`${d}/final.txt`, fin);
    writeFileSync(`${d}/transcript.txt`, s.transcript ?? (before ? 'step one done\nEVIDENCE-CLAIM fails: the thing is missing\n' : 'step one done\nEVIDENCE-CLAIM holds\n'));
    writeFileSync(`${d}/screenshot.png`, `placeholder-shot-${side}\n`);
    writeFileSync(`${d}/recording.mp4`, `placeholder-rec-${side}\n`);
    const h = (f) => sha(readFileSync(`${d}/${f}`));
    wj(`${d}/side.json`, {
        schema: 1, mode: s.mode, side, recorded_at: '2026-12-07T03:00:00Z', ref: s.ref, driver_path: s.driverPath, driver_blob: s.blob, not_shown: s.notShown,
        exit: s.exit ?? (before ? 1 : 0), claim: s.claim ?? (before ? 'fails: the thing is missing' : 'holds'), duration_ms: 1000, size: '160x45',
        sandbox: s.sandbox, toolchain: s.toolchain, test: s.test, stable: { captures: 2, gap_ms: 500, byte_identical: true },
        text_hashes: { 'final.txt': sha(fin), frames }, files: { 'transcript.txt': h('transcript.txt'), 'screenshot.png': h('screenshot.png'), 'recording.mp4': h('recording.mp4') },
    });
} else if (cmd === 'bundle') {
    const [d, bdir, adir, slug, host, driver, pub] = a;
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
    writeFileSync(`${d}/EVIDENCE.md`, body(m, false).replace('DIGEST', sha(readFileSync(`${d}/manifest.json`))));
    if (pub === 'published') {
        const mh = sha(readFileSync(`${d}/manifest.json`));
        writeFileSync(`${d}/EVIDENCE.final.md`, body(m, true).replace('DIGEST', mh));
        const pa = {};
        for (const n of UPLOAD) pa[n] = n === 'manifest.json' ? mh : m.assets[n];
        wj(`${d}/published.json`, {
            schema: 1, kind: 'himmel-pr-evidence-published', ticket: m.ticket, slug: m.slug, pr: m.pr, head: m.head, host: m.host, tag: m.tag, manifest_sha256: mh, assets: pa,
            comment_id: 1001, comment_url: `https://github.com/${m.slug}/pull/${m.pr}#issuecomment-1001`, author_association: 'MEMBER', toolchain: m.toolchain, gate_ok: true,
            test: m.test, published_at: '2026-12-07T03:05:00Z',
        });
        writeFileSync(`${d}/gate.json`, '{}\n');
    }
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
} else if (cmd === 'artifact-text') {
    const [bundle, merge, verdict] = a;
    const m = rj(`${bundle}/manifest.json`);
    const p = rj(`${bundle}/published.json`);
    const met = verdict === 'CLOSE' ? 'MET' : 'FAIL';
    process.stdout.write([
        `# Evidence proof ${m.ticket}`, `evidence-manifest: ${bundle}/manifest.json sha256=${sha(readFileSync(`${bundle}/manifest.json`))}`, `evidence-comment: ${p.comment_url}`, `main=${merge}`, '',
        '| # | Row | Result |', '|---|---|---|',
        `| 1 | Before driver at base ${m.base} ends EVIDENCE-CLAIM fails, exit 1 (recorded 2026-12-07, copied from the manifest) | MET |`,
        `| 2 | After driver at head ${m.head} ends EVIDENCE-CLAIM holds, exit 0 (recorded 2026-12-07, copied from the manifest) | MET |`,
        `| 3 | After driver at the merge commit ends EVIDENCE-CLAIM holds, exit 0 (executed by prove.sh) | ${met} |`,
        '| 4 | Leak gate on the published bundle (copied from published.json) | MET |', '', `VERDICT ${verdict}`, ''].join('\n'));
}
JS
fxj() { node "$FXJ" "$@"; }

mkpub() {
    local n="$1" sl="${2-}" ho="${3-}" tk="${4-}" ov="${5-}"
    [ -n "$sl" ] || sl="$SLUG"; [ -n "$ho" ] || ho="$HOST"; [ -n "$tk" ] || tk=TEST-1; [ -n "$ov" ] || ov='{}'
    B="$SUITE/bundles/$n"; rm -rf "$SUITE/b.$n" "$B"
    fxj side "$SUITE/b.$n/before" before "$ov"; fxj side "$SUITE/b.$n/after" after "$ov"
    FX_TICKET="$tk" fxj bundle "$B" "$SUITE/b.$n/before" "$SUITE/b.$n/after" "$sl" "$ho" "$FX/$DRV" published
}
mkrpub() { mkpub "$1" yotamleo-org/Himmel yotamleo-org/himmel-evidence "$RKEY" "{$RV}"; }
stamp() { fxj patch "$B/manifest.json" "$1"; fxj resync "$B"; }
mkgh() {
    GH="$SUITE/gh.$1"; rm -rf "$GH"; mkdir -p "$GH/releases/$TAG"
    chmod 0755 "$GH/releases" "$GH/releases/$TAG"
    printf '{"state":"MERGED","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":{"oid":"%s"}}\n' "$BASE40" "$HEAD40" "${2:-$MERGE40}" > "$GH/pr.json"
    : > "$GH/calls.jsonl"
}
reset() { rm -f "$FX/prove-tmpdir.log" "$FX/record-spy.log" "$FX/gitleaks-tmpdir.log"; }
runp() { OUT="$("$@" 2>&1)"; RC=$?; }
tgh() { runp bash "$PRV" --bundle "$B" --test-gh "$GH" --pin-ref HEAD "$@"; }
tgh_nr() { runp env -u EVIDENCE_RUN_DIR HIMMEL_TMP_ROOT="$HOME/himmel_tmp" bash "$PRV" --bundle "$B" --test-gh "$GH" --pin-ref HEAD "$@"; }
tgh_hm() { runp env -u EVIDENCE_RUN_DIR -u HIMMEL_TMP_ROOT bash "$PRV" --bundle "$B" --test-gh "$GH" --pin-ref HEAD "$@"; }
real() { runp bash "$PRV" --bundle "$B" "$@"; }
ncalls() { if [ -s "$GH/calls.jsonl" ]; then wc -l < "$GH/calls.jsonl"; else echo 0; fi; }
opcount() { local c; c="$(grep -c "\"op\":\"$1\"" "$GH/calls.jsonl" 2>/dev/null)"; printf '%s' "${c:-0}"; }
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
noart() { [ -z "$(find "$STATE" -name 'proof-*' 2>/dev/null)" ] && pass "$1: no proof artifact was written" || bad "$1: a proof artifact exists"; }
nocalls() { [ "$(ncalls)" -eq 0 ] && pass "$1: zero transport calls" || bad "$1: $(ncalls) transport calls"; }
norec() { [ ! -s "$FX/record-spy.log" ] && pass "$1: record.sh never ran" || bad "$1: record.sh ran"; }

reset; mkgh a; mkpub a
printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$BASE40" "$HEAD40" > "$GH/pr.json"
chmod 0444 "$GH/pr.json"
mkdir -p "$HOME/.config/gh"; printf 'github.com:\n  oauth_token: canary-token\n' > "$HOME/.config/gh/hosts.yml"
rm -rf "$SUITE/poison-gh"
runp env GH_TOKEN=canary GH_CONFIG_DIR="$SUITE/poison-gh" bash "$PRV" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
[ "$RC" -eq 3 ] && pass "(a) a PR that is not merged exits 3" || bad "(a) not merged (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
[ "$(opcount pr_view)" -eq 1 ] && [ "$(ncalls)" -eq 1 ] && [ ! -e "$SUITE/poison-gh" ] && pass "(a) the nested fixture dir is accepted, one pr_view is logged and the poison gh config is untouched" || bad "(a) calls=$(ncalls) poison=$([ -e "$SUITE/poison-gh" ] && echo touched)"
noart "(a)"; norec "(a)"; clean "(a)"

reset; mkgh b "$OFF40"; mkpub b
tgh
[ "$RC" -eq 3 ] && pass "(b) a merge commit that is not on origin/main exits 3" || bad "(b) off-main merge (rc=$RC)"
noart "(b)"; norec "(b)"

for variant in testgh testgh-norun real; do
    reset; mkgh c0; mkpub c0
    case "$variant" in real) mkrpub c0r; stamp 'j.sides.before.test=true' ;; *) stamp 'j.sides.after.sandbox="none"' ;; esac
    case "$variant" in testgh) tgh ;; testgh-norun) tgh_nr ;; real) real ;; esac
    refused "(c0) $variant: a discordant stamp refuses with stamp-mismatch" 1 stamp-mismatch
    case "$variant" in real) mkrpub c0r ;; *) mkpub c0 ;; esac
    stamp 'j.sandbox="none";j.sides.before.sandbox="none";j.sides.after.sandbox="none"'
    case "$variant" in testgh) tgh ;; testgh-norun) tgh_nr ;; real) real ;; esac
    refused "(c0) $variant: a concordant sandbox none refuses with unsandboxed" 1 unsandboxed
    nocalls "(c0) $variant"
done
for want in toolchain-test test-bundle; do
    mkrpub c0t
    case "$want" in
        toolchain-test) stamp 'j.toolchain="test";j.sides.before.toolchain="test";j.sides.after.toolchain="test";j.test=true;j.sides.before.test=true;j.sides.after.test=true' ;;
        test-bundle) stamp 'j.test=true;j.sides.before.test=true;j.sides.after.test=true' ;;
    esac
    real
    refused "(c0) real mode follows the stamp precedence: $want" 1 "$want"
done
mkpub c0s yotamleo-org/Himmel yotamleo-org/himmel-evidence TEST-1
tgh
refused "(c0) test mode with a real manifest slug refuses with slug" 1 slug
mkpub c0u "" "" "$RKEY"
tgh
refused "(c0) test mode with a non-TEST ticket refuses with ticket" 1 ticket
mkpub c0f
real
refused "(c0) real mode with a fixture slug refuses with slug" 1 slug
real --pin-ref HEAD
[ "$RC" -eq 2 ] && pass "(c0) real mode with --pin-ref exits 2" || bad "(c0) real --pin-ref (rc=$RC)"
noart "(c0) stamps"; norec "(c0) stamps"

mkdir -p "$SUITE/inner" "$SUITE/outer" "$OUTSIDE/gh"
mkgh c0v; cp -R "$GH/." "$SUITE/outer/"; GHO="$SUITE/outer"
mkpub c0v
inv() {
    local label="$1"; shift
    runp "$@"
    refused "(c0) $label refuses with invalid-test-gh" 2 invalid-test-gh
}
mkgh c0o; cp -R "$GH/." "$OUTSIDE/gh/"
inv "a --test-gh dir outside both TMPDIR and EVIDENCE_RUN_DIR" bash "$PRV" --bundle "$B" --test-gh "$OUTSIDE/gh" --pin-ref HEAD
inv "an unset EVIDENCE_RUN_DIR with a narrower TMPDIR" env -u EVIDENCE_RUN_DIR TMPDIR="$SUITE/inner" bash "$PRV" --bundle "$B" --test-gh "$GHO" --pin-ref HEAD
inv "an unset TMPDIR with a narrower EVIDENCE_RUN_DIR" env -u TMPDIR EVIDENCE_RUN_DIR="$SUITE/inner" bash "$PRV" --bundle "$B" --test-gh "$GHO" --pin-ref HEAD
inv "an empty --test-gh value" bash "$PRV" --bundle "$B" --test-gh "" --pin-ref HEAD
inv "both bases unset" env -u TMPDIR -u EVIDENCE_RUN_DIR bash "$PRV" --bundle "$B" --test-gh "$GHO" --pin-ref HEAD
inv "an unset EVIDENCE_RUN_DIR with TMPDIR=/" env -u EVIDENCE_RUN_DIR TMPDIR=/ bash "$PRV" --bundle "$B" --test-gh "$GHO" --pin-ref HEAD
mkgh c0s; GH2="$GH"
ln -s pr.json "$GH2/link.json"
inv "a symlink under the dir" bash "$PRV" --bundle "$B" --test-gh "$GH2" --pin-ref HEAD
rm -f "$GH2/link.json"
printf '#!/bin/sh\n' > "$GH2/gh"; chmod 0755 "$GH2/gh"
inv "an executable regular file" bash "$PRV" --bundle "$B" --test-gh "$GH2" --pin-ref HEAD
rm -f "$GH2/gh"
if mkfifo "$GH2/fifo" 2>/dev/null; then
    inv "a FIFO" bash "$PRV" --bundle "$B" --test-gh "$GH2" --pin-ref HEAD
    rm -f "$GH2/fifo"
else
    skip "(c0) FIFO row (mkfifo unavailable)"
fi
[ ! -s "$GH2/calls.jsonl" ] && pass "(c0) the invalid dirs made zero transport calls" || bad "(c0) transport calls on an invalid dir"
sed -n "/<<'JSPRV'/,/^JSPRV\$/p" "$FX/scripts/evidence/prove.sh" > "$SUITE/prv.src"
if [ -s "$SUITE/prv.src" ] && ! grep -Eq 'child_process|node:(http|https|net|tls|dns|worker_threads)|fetch\(|require\(' "$SUITE/prv.src"; then pass "(c0) the fixture transport imports no child_process, network or fetch module"; else bad "(c0) transport imports"; fi
noart "(c0) invalid dirs"; clean "(c0) invalid dirs"

mkgh c0p; mkpub c0p
cp -a "$B" "$SUITE/bundles/pristine"
PUBOK="$SUITE/bundles/pristine"
printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$BASE40" "$HEAD40" > "$GH/pr.json"
tgh
[ "$RC" -eq 3 ] && pass "(c0) the pristine published.json passes the D9.1 validation and reaches the merge check" || bad "(c0) pristine published.json (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
pubbad() {
    local label="$1" expr="$2"
    reset
    mkgh c0m; rm -rf "$SUITE/bundles/pm"; cp -a "$PUBOK" "$SUITE/bundles/pm"; B="$SUITE/bundles/pm"
    [ -z "$expr" ] || fxj patch "$B/published.json" "$expr"
    tgh
    refused "(c0) $label refuses with invalid-published-state" 1 invalid-published-state
    [ "$(ncalls)" -eq 0 ] && [ ! -s "$FX/record-spy.log" ] || bad "(c0) $label reached the transport or record.sh"
}
mkgh c0m; rm -rf "$SUITE/bundles/pm"; cp -a "$PUBOK" "$SUITE/bundles/pm"; rm -f "$SUITE/bundles/pm/published.json"; B="$SUITE/bundles/pm"; tgh
refused "(c0) a missing published.json refuses with invalid-published-state" 1 invalid-published-state
pubbad "schema 2" 'j.schema=2'
pubbad "kind himmel-pr-evidence-gate" 'j.kind="himmel-pr-evidence-gate"'
pubbad "kind other" 'j.kind="other"'
pubbad "gate_ok false" 'j.gate_ok=false'
pubbad "author_association NONE" 'j.author_association="NONE"'
pubbad "a mismatched ticket" 'j.ticket="TEST-2"'
pubbad "a mismatched slug" 'j.slug="fixture-org/other"'
pubbad "a mismatched pr" 'j.pr=13'
pubbad "a mismatched head" 'j.head="'"$BASE40"'"'
pubbad "a mismatched host" 'j.host="fixture-org/other"'
pubbad "a mismatched tag" 'j.tag="ev-test-1-000000000000"'
pubbad "a mismatched toolchain" 'j.toolchain="main@'"$BASE40"'"'
pubbad "a mismatched test flag" 'j.test=false'
pubbad "a mismatched manifest_sha256" 'j.manifest_sha256="'"$(printf '0%.0s' $(seq 64))"'"'
for an in before-screenshot.png before-recording.mp4 before-transcript.txt after-screenshot.png after-recording.mp4 after-transcript.txt driver.sh manifest.json before-after.mp4; do
    pubbad "a mismatched $an digest" "j.assets[\"$an\"]=\"$(printf '1%.0s' $(seq 64))\""
done
pubbad "an eight-asset published.json beside a manifest that lists the video" 'delete j.assets["before-after.mp4"]'
mkgh c0q; rm -rf "$SUITE/bundles/pq"; cp -a "$PUBOK" "$SUITE/bundles/pq"; B="$SUITE/bundles/pq"
rm -f "$B/before-after.mp4"
stamp 'delete j.assets["before-after.mp4"]'
newsha="$(sha256sum "$B/manifest.json")"; newsha="${newsha%% *}"
fxj patch "$B/published.json" 'delete j.assets["before-after.mp4"]; j.assets["manifest.json"]="'"$newsha"'"; j.manifest_sha256="'"$newsha"'"'
printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$BASE40" "$HEAD40" > "$GH/pr.json"
tgh
[ "$RC" -eq 3 ] && pass "(c0) a published.json from before the video existed (eight assets) still validates" || bad "(c0) eight-asset published.json (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
pubbad "a malformed comment_url" 'j.comment_url="https://example.invalid/x"'
noart "(c0) published"; clean "(c0) published"

reset; mkgh c1; mkrpub c1r
rm -f "$B/published.json"
mkdir -p "$SUITE/evilbin"
printf 'require("node:fs").writeFileSync("%s/evil-ran", "x");\n' "$SUITE" > "$SUITE/evil.js"
rm -f "$SUITE/evil-ran"
: > "$FX/prove-tmpdir.log"
runp env NODE_OPTIONS="--require=$SUITE/evil.js" GH_TOKEN=x PATH="$SUITE/evilbin:$PATH" TMPDIR="$SUITE/caller-tmp" EVIDENCE_RUN_DIR="$SUITE/caller-run" XDG_RUNTIME_DIR="$SUITE/evil" bash "$PRV" --bundle "$B"
refused "(c1) a poisoned real-mode call re-execs and refuses locally with invalid-published-state" 1 invalid-published-state
env_line="$(printf '%s\n' "$OUT" | grep '^EVIDENCE-ENV ' | head -n 1)"
names="${env_line#EVIDENCE-ENV }"
leak=0
for n in NODE_OPTIONS GH_TOKEN TMPDIR EVIDENCE_RUN_DIR XDG_RUNTIME_DIR EVIDENCE_STATE_DIR GIT_CONFIG_GLOBAL; do
    case " $names " in *" $n "*) leak=1 ;; esac
done
case "$names" in *=*) leak=1 ;; esac
[ -n "$names" ] && [ "$leak" -eq 0 ] && pass "(c1) EVIDENCE-ENV lists names only, without the caller seams or a non-matching XDG_RUNTIME_DIR" || bad "(c1) EVIDENCE-ENV line: $env_line"
[ ! -e "$SUITE/evil-ran" ] && pass "(c1) evil.js never ran" || bad "(c1) caller code ran"
logged_run=""
ok=1
while IFS= read -r t; do
    [ -n "$t" ] || continue
    case "$t" in "$PW_HOME"/himmel_tmp/himmel-evidence.*/scratch) ;; *) ok=0 ;; esac
    himmel_tmp_ram "$t" && ok=0
    logged_run="${t%/scratch}"
done < "$FX/prove-tmpdir.log"
[ "$ok" -eq 1 ] && [ -n "$logged_run" ] && pass "(c1) real mode allocates <passwd home>/himmel_tmp/himmel-evidence.<id>/scratch on disk and exports it as TMPDIR" || bad "(c1) real-mode TMPDIR (log: $(head -2 "$FX/prove-tmpdir.log" | tr '\n' '|'))"
[ -n "$logged_run" ] && [ ! -e "$logged_run" ] && pass "(c1) the logged run dir was deleted on EXIT" || bad "(c1) logged run dir survives"
clean "(c1) real"
runp env XDG_RUNTIME_DIR="/run/user/$(id -u)" bash "$PRV" --bundle "$B"
case " $(printf '%s\n' "$OUT" | sed -n 's/^EVIDENCE-ENV //p' | head -n 1) " in *" XDG_RUNTIME_DIR "*) pass "(c1) a matching XDG_RUNTIME_DIR is kept" ;; *) bad "(c1) matching XDG_RUNTIME_DIR dropped" ;; esac

scratch_row() { refused "$1" 2 scratch-unavailable; }
reset; mkgh c1b; mkpub c1b
runp env HIMMEL_TMP_FSTYPE_UNKNOWN=1 bash "$PRV" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
scratch_row "(c1) HIMMEL_TMP_FSTYPE_UNKNOWN=1 fails closed with scratch-unavailable"
nocalls "(c1) fstype"
mkdir -p "$SUITE/ro"; chmod 0500 "$SUITE/ro"
runp env EVIDENCE_RUN_DIR="$SUITE/ro/run" bash "$PRV" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
scratch_row "(c1) an unwritable EVIDENCE_RUN_DIR fails closed with scratch-unavailable"
chmod 0700 "$SUITE/ro"
if command -v findmnt >/dev/null 2>&1; then
    ram_dir="$(findmnt -rn -t tmpfs -o TARGET 2>/dev/null | head -n 1)"
    if [ -n "$ram_dir" ]; then
        runp env EVIDENCE_RUN_DIR="$ram_dir/ev-ram" bash "$PRV" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
        scratch_row "(c1) a live RAM-backed EVIDENCE_RUN_DIR fails closed with scratch-unavailable"
        [ ! -e "$ram_dir/ev-ram" ] && pass "(c1) nothing was created on the RAM mount" || bad "(c1) created a dir on the RAM mount"
    else
        skip "(c1) no tmpfs mount to probe"
    fi
else
    skip "no-tmpfs-mount (findmnt absent)"
fi
FX2="$SUITE/fx2"
cp -R "$FX" "$FX2"
printf '\nhimmel_tmp_mkdir() { return 1; }\n' >> "$FX2/scripts/lib/himmel-tmp.sh"
git -C "$FX2" -c user.name=t -c user.email=t@t.invalid commit -q -am "no scratch"
git -C "$FX2" update-ref refs/remotes/origin/main "$(git -C "$FX2" rev-parse HEAD)"
mkrpub c1c
runp bash "$FX2/scripts/evidence/prove.sh" --bundle "$B"
scratch_row "(c1) real mode fails closed with scratch-unavailable when himmel_tmp_mkdir returns 1"
rm -rf "$FX2"
clean "(c1) scratch"

reset; mkgh c2; mkpub c2
printf '\n' >> "$FX/scripts/evidence/record.sh"
tgh
refused "(c2) a changed toolchain file refuses with toolchain-not-main before any gh or record.sh call" 2 "toolchain-not-main scripts/evidence/record.sh"
fg checkout -q -- scripts/evidence/record.sh
nocalls "(c2)"; norec "(c2)"; noart "(c2)"

mirror="$SUITE/mirror"; mkdir -p "$mirror"
cat > "$mirror/TEST-1.md" <<'MD'
## Description
### DoD
- the evidence driver holds at the merge commit
### Proof
- the evidence driver holds at the merge commit
MD
BKT="$SUITE/bucket"; mkdir -p "$BKT"
if command -v python3 >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    OWE="$ROOT/scripts/handover/chief-kit/owe.sh"
    PVAL="$ROOT/scripts/handover/chief-kit/proof-validate.py"
    bash "$OWE" add --bucket "$BKT" --chief t --kind proof --key TEST-1 --text 'evidence proof for TEST-1' >/dev/null
    mkgh e; mkpub e
    ART="$SUITE/proof-TEST-1-${MERGE40:0:12}.md"
    fxj artifact-text "$B" "$MERGE40" CLOSE > "$ART"
    DG="$(python3 -I - "$PVAL" "$mirror/TEST-1.md" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('pv', sys.argv[1])
pv = importlib.util.module_from_spec(spec)
sys.path.insert(0, __import__('os').path.dirname(sys.argv[1]))
spec.loader.exec_module(pv)
print(pv.requirements(pv.Path(sys.argv[2])))
PY
)"
    BRIEF="$SUITE/brief-TEST-1.md"
    printf '> **Proof leg:** TEST-1\nrequirements-sha256 TEST-1=%s\nproof-rows: o1\n\n## Results\n- 02:00 WRAPPED proof TEST-1 evidence=%s verdict=CLOSE\n' "$DG" "$ART" > "$BRIEF"
    mkdir -p "$SUITE/tss"
    OUTV="$(PROOF_MIRROR_DIR="$mirror" TICKET_STATUS_STATE_DIR="$SUITE/tss" python3 "$PVAL" --bucket "$BKT" --doc "$BRIEF" 2>&1)"; RCV=$?
    if [ "$RCV" -eq 0 ] && [ "$OUTV" = "PROOF-RECORDED TEST-1 o2" ] || { [ "$RCV" -eq 0 ] && printf '%s\n' "$OUTV" | grep -q '^PROOF-RECORDED TEST-1'; }; then pass "(e) proof-validate records the artifact: PROOF-RECORDED TEST-1"; else bad "(e) record (rc=$RCV; $OUTV)"; fi
    row="$(bash "$OWE" list --bucket "$BKT" --all --json | jq -c '[.[] | select(.action=="validate-proof")] | last')"
    if [ "$(printf '%s' "$row" | jq -r '.binding')" = matched ] && [ "$(printf '%s' "$row" | jq -r '.recommendation')" = CLOSE ] && [ "$(printf '%s' "$row" | jq -c '.owed_refs')" = '["o1"]' ] \
        && [ "$(printf '%s' "$row" | jq -r '[.issues[] | select(. != "positive-controls-unvalidated" and . != "candidate-ancestry-unvalidated" and . != "coverage-unvalidated")] | length')" = 0 ]; then
        pass "(e) the new row has binding matched, recommendation CLOSE, owed_refs [o1] and no unexpected issues"
    else
        bad "(e) row: $row"
    fi
    VID="$(printf '%s' "$row" | jq -r '.id')"
    IDENT="$(printf '%s' "$row" | jq -r '.identity')"
    cat > "$SUITE/decision.json" <<JSON
{"identity":"$IDENT","verdict":"CLOSE","coverage":[{"obligation":"the evidence driver holds at the merge commit","evidence":"| 3 | After driver at the merge commit ends EVIDENCE-CLAIM holds"}],
 "controls":[{"obligation":"the evidence driver holds at the merge commit","evidence":"| 1 | Before driver at base"}],"ancestry":"main=$MERGE40 is the executed merge commit","rationale":"row 3 holds at the merge commit"}
JSON
    OUTC="$(printf '{"key":"TEST-1","mirror":%s}' "$(jq -Rs . < "$mirror/TEST-1.md")" | PROOF_MIRROR_DIR="$mirror" TICKET_STATUS_STATE_DIR="$SUITE/tss" python3 "$PVAL" --bucket "$BKT" --check "$VID" --decision "$SUITE/decision.json" --current-stdin 2>&1)"; RCC=$?
    if [ "$RCC" -eq 0 ] && printf '%s\n' "$OUTC" | grep -q '"verdict": "CLOSE"'; then pass "(f) the check exits 0 and prints verdict CLOSE"; else bad "(f) check (rc=$RCC; $OUTC)"; fi
    mkdir -p "$BKT/evidence"; cp "$ART" "$BKT/evidence/"
    JSTUB="$SUITE/jira-stub"
    cat > "$JSTUB" <<'STUB'
#!/bin/sh
echo "$*" >> "$STUB_DIR/calls.log"
case "$1" in
    comment) printf '%s\n' "$3" >> "$STUB_DIR/comments.$2" ;;
    comments) cat "$STUB_DIR/comments.$2" 2>/dev/null; exit 0 ;;
esac
STUB
    chmod +x "$JSTUB"
    OUTO="$(OWE_JIRA_CLI="$JSTUB" STUB_DIR="$SUITE" bash "$OWE" close --bucket "$BKT" --id o1 --key TEST-1 --proof-result PASS --proof-artifact "$BKT/evidence/$(basename "$ART")" --ticket TEST-1 2>&1)"; RCO=$?
    [ "$RCO" -eq 0 ] && grep -q '^PROOF o1 PASS' "$SUITE/comments.TEST-1" && pass "(g) owe.sh close accepts the artifact unchanged" || bad "(g) owe close (rc=$RCO; $OUTO)"
else
    skip "(e)-(g): python3 or jq missing"
fi

MEDIA_OK=1
encoders=""
command -v ffmpeg >/dev/null 2>&1 && encoders="$(ffmpeg -hide_banner -encoders 2>/dev/null)"
if command -v ffprobe >/dev/null 2>&1 && printf '%s\n' "$encoders" | grep -q libx264; then :; else MEDIA_OK=0; skip "media-tool-missing"; fi
command -v gitleaks >/dev/null 2>&1 || { MEDIA_OK=0; skip "scanner-tool-missing"; }
cap_ok=0; sb_ok=0
script_help="$({ /usr/bin/script --help || /bin/script --help; } 2>&1)"
case "$script_help" in *log-timing*) cap_ok=1 ;; esac
{ /usr/bin/bwrap --ro-bind / / true || /bin/bwrap --ro-bind / / true; } >/dev/null 2>&1 \
    && { /usr/bin/systemd-run --user --scope --quiet true || /bin/systemd-run --user --scope --quiet true; } >/dev/null 2>&1 && sb_ok=1
command -v gitleaks >/dev/null 2>&1 || cap_ok=0
[ "$cap_ok" -eq 1 ] || skip "capture-tool-missing (sandbox rows c, d, h)"
[ "$cap_ok" -eq 0 ] || [ "$sb_ok" -eq 1 ] || skip "no-sandbox-available (sandbox rows c, d, h)"

if [ "$cap_ok" -eq 1 ] && [ "$sb_ok" -eq 1 ]; then
reset; mkgh p1; rm -rf "$STATE/TEST-1"
printf '#!/usr/bin/env bash\n# evidence: the fixture claim\n# not-shown: the fixture path\n# size: 160x45\n# verify: refactor\necho fixture\n' > "$SUITE/refactor.sh"
RBLOB="$(git hash-object --no-filters "$SUITE/refactor.sh")"
HOLD='{"exit":0,"claim":"holds","transcript":"step one done\nEVIDENCE-CLAIM holds\n"}'
B="$SUITE/bundles/p1"; rm -rf "$SUITE/b.p1" "$B"
for s in before after; do FX_BLOB="$RBLOB" fxj side "$SUITE/b.p1/$s" "$s" "$HOLD"; done
FX_BLOB="$RBLOB" fxj bundle "$B" "$SUITE/b.p1/before" "$SUITE/b.p1/after" "$SLUG" "$HOST" "$SUITE/refactor.sh" published
tgh
art="$STATE/TEST-1/proof-TEST-1-${MERGE40:0:12}.md"
if [ "$RC" -eq 0 ] && grep -qF "| 1 | Before driver at base $BASE40 ends EVIDENCE-CLAIM holds, exit 0, with the same output as After (recorded 2026-12-07, copied from the manifest) | MET |" "$art"; then pass "P1 the proof of a refactoring says in row 1 that Before holds with the same output"; else bad "P1 (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
rm -rf "$STATE/TEST-1"
    reset; mkgh sc "$REVERT40"; mkpub sc
    tgh_nr
    art="$STATE/TEST-1/proof-TEST-1-${REVERT40:0:12}.md"
    if [ "$RC" -eq 1 ] && [ -f "$art" ] && grep -q '^| 3 | .* | FAIL |$' "$art" && grep -q '^VERDICT KEEP$' "$art"; then pass "(c) a driver that fails at the merge commit writes row 3 FAIL, VERDICT KEEP and exits 1"; else bad "(c) failing merge (rc=$RC; $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"; fi
    ! printf '%s\n' "$OUT" | grep -q invalid-test-gh && pass "(c) the nested record.sh ran against the staged fixture without invalid-test-gh" || bad "(c) invalid-test-gh"
    clean "(c)"

    for cfg in tgh tgh_nr tgh_hm; do
        reset; mkgh sd; mkpub sd
        GH="$SUITE/ghfix"; rm -rf "$GH"; mkdir -p "$GH/releases/$TAG"
        printf '{"state":"MERGED","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":{"oid":"%s"}}\n' "$BASE40" "$HEAD40" "$MERGE40" > "$GH/pr.json"
        : > "$GH/calls.jsonl"; printf '{}\n' > "$GH/releases/$TAG/note.json"
        chmod 0444 "$GH/pr.json" "$GH/releases/$TAG/note.json"; chmod 0500 "$GH/releases/$TAG"
        rm -rf "$STATE/TEST-1"
        BK="$SUITE/bucket-d"; rm -rf "$BK"; mkdir -p "$BK"
        bash "$ROOT/scripts/handover/chief-kit/owe.sh" add --bucket "$BK" --chief t --kind proof --key TEST-1 --text 'evidence proof for TEST-1' >/dev/null 2>&1
        cp "$BK/owed.jsonl" "$SUITE/owed.before" 2>/dev/null || : > "$SUITE/owed.before"
        case "$cfg" in
            tgh) runp env GH_TOKEN=x FOO_CANARY=1 XDG_RUNTIME_DIR="/run/user/$(id -u)" bash "$PRV" --bundle "$B" --bucket "$BK" --test-gh "$GH" --pin-ref HEAD ;;
            tgh_nr) runp env GH_TOKEN=x FOO_CANARY=1 XDG_RUNTIME_DIR="/run/user/$(id -u)" env -u EVIDENCE_RUN_DIR HIMMEL_TMP_ROOT="$HOME/himmel_tmp" bash "$PRV" --bundle "$B" --bucket "$BK" --test-gh "$GH" --pin-ref HEAD ;;
            tgh_hm) runp env GH_TOKEN=x FOO_CANARY=1 XDG_RUNTIME_DIR="/run/user/$(id -u)" env -u EVIDENCE_RUN_DIR -u HIMMEL_TMP_ROOT bash "$PRV" --bundle "$B" --bucket "$BK" --test-gh "$GH" --pin-ref HEAD ;;
        esac
        art="$STATE/TEST-1/proof-TEST-1-${MERGE40:0:12}.md"
        if [ "$RC" -eq 0 ] && [ -f "$art" ] && printf '%s\n' "$OUT" | grep -q "^PROVE-READY TEST-1 artifact=$art\$"; then pass "(d) $cfg: success prints PROVE-READY and writes the persistent artifact"; else bad "(d) $cfg (rc=$RC; $(printf '%s' "$OUT" | head -5 | tr '\n' '|'))"; fi
        if [ -f "$art" ]; then
            ref_art="$SUITE/ref-art.md"
            fxj artifact-text "$B" "$MERGE40" CLOSE > "$ref_art"
            [ "$(sed -E 's/[0-9a-f]{7,}/H/g' "$art")" = "$(sed -E 's/[0-9a-f]{7,}/H/g' "$ref_art")" ] && pass "(d) $cfg: the artifact has the same line structure as the (e) fixture artifact" || bad "(d) $cfg: artifact differs from the format"
            [ "$(grep -c '^| [1-4] | .* | MET |$' "$art")" -eq 4 ] && grep -q "^main=$MERGE40\$" "$art" && grep -q '^VERDICT CLOSE$' "$art" && pass "(d) $cfg: main=<merge40>, four MET rows, VERDICT CLOSE" || bad "(d) $cfg: artifact content"
        fi
        rtmp="$(sed -n 's/^TMPDIR=//p' "$FX/record-spy.log" | head -n 1)"; rrun="$(sed -n 's/^EVIDENCE_RUN_DIR=//p' "$FX/record-spy.log" | head -n 1)"
        argv="$(sed -n 's/^ARGV=//p' "$FX/record-spy.log" | head -n 1)"
        case "$rtmp" in */himmel-evidence.*/scratch) sc_ok=1 ;; *) sc_ok=0 ;; esac
        if [ "$sc_ok" -eq 1 ] && [ "$rtmp" = "$rrun" ] && ! himmel_tmp_ram "$rtmp" \
            && case "$argv" in "--mode proof --ticket TEST-1 --side after --ref $MERGE40 --driver-ref $MERGE40 --pr 12 --slug $SLUG --out ${rtmp%/scratch}/proof --no-media --test-gh $rtmp/test-gh --pin-ref HEAD") true ;; *) false ;; esac; then
            pass "(d) $cfg: record.sh got TMPDIR and EVIDENCE_RUN_DIR set to <run>/scratch and the staged <run>/scratch/test-gh"
        else
            bad "(d) $cfg: record.sh seams (tmp=$rtmp run=$rrun argv=$argv)"
        fi
        gtmp="$(tail -n 1 "$FX/gitleaks-tmpdir.log" 2>/dev/null)"
        [ "$gtmp" = "$rtmp" ] && pass "(d) $cfg: the bucket gitleaks check ran with TMPDIR=<run>/scratch" || bad "(d) $cfg: gitleaks TMPDIR ($gtmp)"
        ops="$(sed -n 's/.*"op":"\([a-z_]*\)".*/\1/p' "$GH/calls.jsonl" | tr '\n' ' ')"
        [ "$ops" = "pr_view pr_view " ] && pass "(d) $cfg: the caller calls.jsonl holds prove.sh's pr_view then the nested record.sh pr_view" || bad "(d) $cfg: calls.jsonl ops: $ops"
        [ -f "$BK/evidence/proof-TEST-1-${MERGE40:0:12}.md" ] && cmp -s "$BK/owed.jsonl" "$SUITE/owed.before" && pass "(d) $cfg: the bucket copy exists and owed.jsonl is byte-unchanged" || bad "(d) $cfg: bucket copy or owed.jsonl"
        chmod 0700 "$GH/releases/$TAG"
        clean "(d) $cfg"
    done

    if [ "$MEDIA_OK" -eq 1 ] && [ "$cap_ok" -eq 1 ]; then
        MEDIA="$SUITE/media"; mkdir -p "$MEDIA"
        (
            cd "$MEDIA" || exit 1
            ffmpeg -hide_banner -loglevel error -f lavfi -i color=c=black:s=1920x1080 -frames:v 1 -y shot.png \
                && printf 'ffconcat version 1.0\nfile shot.png\nduration 0.125\nfile shot.png\nduration 0.125\nfile shot.png\n' > frames.ffconcat \
                && ffmpeg -hide_banner -loglevel error -f concat -safe 0 -i frames.ffconcat -c:v libx264 -pix_fmt yuv420p -r 8 -map_metadata -1 -metadata:s:v:0 encoder= -fflags +bitexact -flags:v +bitexact -bsf:v filter_units=remove_types=6 -movflags +faststart -y raw.mp4 \
                && ffmpeg -y -v error -i raw.mp4 -c copy -map_metadata -1 -map_metadata:s:v -1 -metadata:s:v:0 encoder= -fflags +bitexact -movflags +faststart rec.mp4 \
                && rm -f raw.mp4
        ) || { echo "FAIL - could not generate the media fixtures" >&2; exit 1; }
        BIN="$SUITE/bin"; mkdir -p "$BIN"
        printf '#!/usr/bin/env bash\nfor a; do last="$a"; done\ncp "%s/rec.mp4" "$last"\n' "$MEDIA" > "$BIN/ffmpeg"
        printf '#!/usr/bin/env bash\nfor a; do case "$a" in --screenshot=*) shot="${a#--screenshot=}" ;; esac; done\ncp "%s/shot.png" "$shot"\n' "$MEDIA" > "$BIN/chromium"
        chmod +x "$BIN/ffmpeg" "$BIN/chromium"
        reset; mkgh h; GH="$SUITE/gh.h"
        printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null}\n' "$BASE40" "$HEAD40" > "$GH/pr.json"
        rm -rf "$SUITE/o.h"; mkdir -p "$SUITE/o.h"
        okh=1
        for s in before after; do
            r="$HEAD40"; [ "$s" = before ] && r="$BASE40"
            OUT="$(env EVIDENCE_CHROMIUM="$BIN/chromium" EVIDENCE_FFMPEG="$BIN/ffmpeg" bash "$FX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side "$s" --ref "$r" --driver-ref "$HEAD40" --pr 12 --slug "$SLUG" --out "$SUITE/o.h/$s" --pin-ref HEAD --test-gh "$GH" 2>&1)"; RC=$?
            [ "$RC" -eq 0 ] || { okh=0; break; }
        done
        if [ "$okh" -eq 1 ]; then
            B="$STATE/h"; rm -rf "$B"
            OUT="$(node "$FX/scripts/evidence/compose.mjs" build --ticket TEST-1 --pr 12 --slug "$SLUG" --base "$BASE40" --head "$HEAD40" --before "$SUITE/o.h/before" --after "$SUITE/o.h/after" --out "$B" --pin-ref HEAD 2>&1)"; RC=$?
            [ "$RC" -eq 0 ] || okh=0
        fi
        if [ "$okh" -eq 1 ]; then
            runp bash "$FX/scripts/evidence/publish.sh" --bundle "$B" --test-gh "$GH" --pin-ref HEAD
            [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -q '^EVIDENCE-PUBLISHED ' || okh=0
        fi
        if [ "$okh" -eq 1 ]; then
            printf '{"state":"MERGED","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":{"oid":"%s"}}\n' "$BASE40" "$HEAD40" "$MERGE40" > "$GH/pr.json"
            rm -rf "$STATE/TEST-1"
            tgh
            art="$STATE/TEST-1/proof-TEST-1-${MERGE40:0:12}.md"
            ops="$(sed -n 's/.*"op":"\([a-z_]*\)".*/\1/p' "$GH/calls.jsonl" | tr '\n' ' ')"
            if [ "$RC" -eq 0 ] && [ -f "$art" ] && grep -q '^VERDICT CLOSE$' "$art" && ! printf '%s\n' "$OUT" | grep -q invalid-test-gh; then pass "(h) the unwrapped real chain ends with prove.sh VERDICT CLOSE"; else bad "(h) prove (rc=$RC; $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"; fi
            case "$ops" in *"comment_get pr_view pr_view ") pass "(h) the caller calls.jsonl records publish.sh, then prove.sh's pr_view, then the nested record.sh pr_view in order" ;; *) bad "(h) call order: $ops" ;; esac
        else
            bad "(h) the real record -> build -> publish chain failed (rc=$RC; $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"
        fi
        clean "(h)"
    else
        skip "media-tool-missing (row h)"
    fi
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
