#!/usr/bin/env bash
# Promise: compose.mjs builds a hashed bundle from two recorded sides and refuses, before the gate runs, every side pair, stamp, output directory or toolchain that is wrong.
# Layer: shell CLI over hand-written fixture side dirs in a fixture git repo, with real ffmpeg media and the real gate for the full-build rows.
# Nearest test: test-gate.sh covers the gate alone; it never builds a bundle or judges the stamps.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only (requires GNU find/stat/date)" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
P=0
FAILN=0
SKIPN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
skip() { SKIPN=$((SKIPN + 1)); printf 'SKIP %s\n' "$1"; }

[ -f "$ROOT/scripts/evidence/compose.mjs" ] || { echo "FAIL - scripts/evidence/compose.mjs does not exist" >&2; exit 1; }

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
tmp_home_dir="$(himmel_tmp_home_root)" || tmp_home_dir=""
baseline_runs=""
[ -d "$tmp_home_dir" ] && baseline_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
SUITE="$(himmel_tmp_mkdir test-compose)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
trap 'chmod -R u+rwX "$SUITE"; rm -rf "$SUITE"' EXIT
export TMPDIR="$SUITE" HOME="$SUITE/home" EVIDENCE_RUN_DIR="$SUITE/run" EVIDENCE_STATE_DIR="$SUITE/state"
mkdir -p "$HOME/himmel_tmp" "$EVIDENCE_RUN_DIR" && mkdir -m 0700 "$HOME/himmel_tmp/evidence"
: > "$HOME/himmel_tmp/evidence/.sentinel"
touch -t 202001020304 "$HOME/himmel_tmp/evidence/.sentinel" "$HOME/himmel_tmp/evidence"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
: > "$SUITE/denylist"
printf 'canary-operator-name\ncanary-host\n' > "$SUITE/identity"
export HIMMEL_LEAK_DENYLIST="$SUITE/denylist" EVIDENCE_IDENTITY_EXTRA="$SUITE/identity"
case "$HOME$EVIDENCE_RUN_DIR$EVIDENCE_STATE_DIR" in *"$SUITE"*"$SUITE"*"$SUITE"*) pass "scratch roots sit under the disk scratch" ;; *) bad "scratch roots" ;; esac
STATE="$EVIDENCE_STATE_DIR"
mkdir -p "$STATE"

SLUG=fixture-org/fixture-repo
HOST=fixture-org/fixture-evidence
FX="$SUITE/fx"
FXJ="$SUITE/fx.mjs"
CMP="$FX/scripts/evidence/compose.mjs"
fg() { git -C "$FX" -c user.name=t -c user.email=t@t.invalid "$@"; }
TFILES="scripts/evidence/record.sh scripts/evidence/render.mjs scripts/evidence/secret-scan.mjs scripts/evidence/gate.sh scripts/evidence/compose.mjs
scripts/handover/chief-kit/redact.mjs scripts/handover/chief-kit/bucket-gitleaks.sh scripts/guardrails/leak-classes.sh
scripts/lib/session-lane.sh scripts/lib/himmel-tmp.sh .gitleaks.toml"
mkdir -p "$FX"
git -C "$FX" init -q -b main
for p in $TFILES; do
    [ -f "$ROOT/$p" ] || continue
    mkdir -p "$FX/$(dirname "$p")"; cp "$ROOT/$p" "$FX/$p"
done
printf 'v1\n' > "$FX/app.txt"
BOX="$SUITE/box"
PINS=scripts/vm/ci-runner/check25-tools.sh
mkdir -p "$BOX/bin" "$BOX/dl/node-v7.7.7-linux-x64/bin" "$BOX/dl/bun-linux-x64" "$FX/scripts/vm/ci-runner"
printf '#!/bin/sh\necho "v${ODD_NODE:-7.7.7}"\n' > "$BOX/dl/node-v7.7.7-linux-x64/bin/node"
printf '#!/bin/sh\necho "${ODD_BUN:-8.8.8}"\n' > "$BOX/dl/bun-linux-x64/bun"
(cd "$BOX/dl" && python3 -I -m tarfile -c node.tar.xz node-v7.7.7-linux-x64 && python3 -I -m zipfile -c bun.zip bun-linux-x64) || { echo "FAIL - no made-up tool archives" >&2; exit 1; }
printf 'NODE_VERSION=7.7.7\nNODE_SHA256=%s\nBUN_VERSION=8.8.8\nBUN_SHA256=%s\n' "$(sha256sum < "$BOX/dl/node.tar.xz" | cut -c1-64)" "$(sha256sum < "$BOX/dl/bun.zip" | cut -c1-64)" > "$FX/$PINS"
fg add -A && fg commit -q -m base
BASE40="$(fg rev-parse HEAD)"
DRV=scripts/evidence/drivers/test/1.sh
mkdir -p "$FX/scripts/evidence/drivers/test"
printf '#!/usr/bin/env bash\n# evidence: the fixture claim\n# not-shown: the fixture path\n# size: 160x45\n# mutate: app.txt::v1\necho fixture\n' > "$FX/$DRV"
fg add -A && fg commit -q -m driver
HEAD40="$(fg rev-parse HEAD)"
BLOB="$(fg rev-parse "HEAD:$DRV")"
fg update-ref refs/remotes/origin/main "$HEAD40"
OTHER40=1111111111111111111111111111111111111111
export FX_BASE="$BASE40" FX_HEAD="$HEAD40" FX_BLOB="$BLOB" FX_DRIVER="$DRV"
PIN=(--pin-ref HEAD)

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
        sandbox: s.sandbox, toolchain: s.toolchain, test: s.test, platform: s.platform, stable: { captures: 2, gap_ms: 500, byte_identical: true },
        text_hashes: { 'final.txt': sha(fin), frames }, files: { 'transcript.txt': h('transcript.txt'), 'screenshot.png': h('screenshot.png'), 'recording.mp4': h('recording.mp4') },
        ...(s.extra || {}),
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
    const m = { schema: 1, kind: 'himmel-pr-evidence', ticket: 'TEST-1', slug, pr: 12, base: E.FX_BASE, head: E.FX_HEAD, host, tag: `ev-test-1-${E.FX_HEAD.slice(0, 12)}`, sandbox: b.sandbox, toolchain: b.toolchain, test: b.test, driver: { path: E.FX_DRIVER, blob: E.FX_BLOB, claim: 'the fixture claim' }, not_shown: ['the fixture path'], sides, assets, marker: `<!-- himmel:evidence-${E.FX_HEAD} -->` };
    wj(`${d}/manifest.json`, m);
    writeFileSync(`${d}/release-notes.md`, `Evidence for ${slug}#12 at ${E.FX_HEAD.slice(0, 12)}.\n`);
    writeFileSync(`${d}/EVIDENCE.md`, body(m).replace('DIGEST', sha(readFileSync(`${d}/manifest.json`))));
} else if (cmd === 'resync') {
    const [d] = a;
    const dg = sha(readFileSync(`${d}/manifest.json`));
    for (const n of ['EVIDENCE.md', 'EVIDENCE.final.md']) {
        if (existsSync(`${d}/${n}`)) writeFileSync(`${d}/${n}`, readFileSync(`${d}/${n}`, 'utf8').replace(/(manifest\.json\]\([^)]*\) sha256 `)[0-9a-f]{64}`/, `$1${dg}\``));
    }
} else if (cmd === 'boat') {
    const [out, command, bdir, adir, mdir] = a;
    const data = [['before', bdir], ['after', adir], ['mutant', mdir]].filter(([, d]) => d).map(([n, d]) => `${n} 0 ${sha(readFileSync(`${d}/side.json`))}\n`).join('');
    const entry = { commandId: 'cmd_t1', sandboxId: 'bx_t1', mode: 'sync', status: 'exited', exitCode: 0, startedAt: '2026-12-25T10:00:00Z', finishedAt: '2026-12-25T10:01:00Z', outputTruncated: false, command };
    wj(out, {
        sandbox: { sandbox: { id: 'bx_t1', state: 'idle', createdAt: '2026-12-25T09:59:00Z' } },
        history: { commands: [entry] },
        output: { commandId: 'cmd_t1', data, done: true, encoding: 'utf8', nextOffset: data.length, offset: 0, size: data.length, stream: 'stdout' },
    });
} else if (cmd === 'final') {
    const [d] = a;
    const m = rj(`${d}/manifest.json`);
    writeFileSync(`${d}/EVIDENCE.final.md`, readFileSync(`${d}/EVIDENCE.md`, 'utf8').replace(/\{\{asset:([^}]+)\}\}/g, (_, n) => `https://github.com/${m.host}/releases/download/${m.tag}/${n}`));
} else if (cmd === 'patch') {
    const [f, expr] = a;
    const j = rj(f);
    new Function('j', expr)(j);
    wj(f, j);
}
JS
fxj() { node "$FXJ" "$@"; }
mkside() { fxj side "$1" "$2" "${3-}"; }
pair() {
    local n="$1"
    BF="$SUITE/p.$n/before"; AF="$SUITE/p.$n/after"; OD="$STATE/$n"
    OUTA=(--out "$OD")
    rm -rf "$SUITE/p.$n" "$OD"
    mkside "$BF" before "${2-}"; mkside "$AF" after "${3-}"
}
OUTA=()
cb() { build_pr 12 "$@"; }
build_pr() { local pr="$1"; shift; OUT="$(node "$CMP" build --ticket TEST-1 --pr "$pr" --slug "$SLUG" --base "$BASE40" --head "$HEAD40" --before "$BF" --after "$AF" "${OUTA[@]}" "$@" 2>&1)"; RC=$?; }
vf() { OUT="$(node "$CMP" verify "$@" 2>&1)"; RC=$?; }
refused() {
    if [ "$RC" -eq "$2" ] && printf '%s\n' "$OUT" | grep -q "^EVIDENCE-REFUSED $3" && [ ! -e "$OD/gate.json" ]; then pass "$1"; else bad "$1 (rc=$RC, wanted $2 $3; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
}
vrefused() {
    if [ "$RC" -eq "$2" ] && printf '%s\n' "$OUT" | grep -q "^EVIDENCE-REFUSED $3"; then pass "$1"; else bad "$1 (rc=$RC, wanted $2 $3; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
}
vok() { if [ "$RC" -eq 0 ] && [ "$OUT" = "EVIDENCE-VERIFY ok" ]; then pass "$1"; else bad "$1 (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi; }

OUT="$(node "$CMP" --help 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -q -- '--test-mode' && printf '%s\n' "$OUT" | grep -qF -- '--pin-ref <ref>'; then pass "--help documents --test-mode and --pin-ref <ref>"; else bad "--help (rc=$RC)"; fi
OUT="$(EVIDENCE_COMPOSE_AS_LIBRARY=1 node --input-type=module -e 'const m = await import(process.argv[1]); process.stdout.write(typeof m.sideBySide)' "$CMP" 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && [ "$OUT" = function ] && pass "EVIDENCE_COMPOSE_AS_LIBRARY=1 imports compose.mjs as a library without running the CLI" || bad "library import (rc=$RC; got: $(printf '%s' "$OUT" | head -2 | tr '\n' '|'))"
OUT="$(EVIDENCE_COMPOSE_AS_LIBRARY=1 node "$CMP" build --ticket TEST-1 2>&1)"; RC=$?
[ "$RC" -eq 2 ] && pass "an inherited EVIDENCE_COMPOSE_AS_LIBRARY=1 does not turn a CLI command into a silent success" || bad "library env with a command (rc=$RC)"
OUT="$(node "$CMP" frobnicate 2>&1)"; RC=$?
[ "$RC" -eq 2 ] && pass "an unknown command exits 2" || bad "unknown command (rc=$RC)"
OUT="$(node "$CMP" build --ticket TEST-1 2>&1)"; RC=$?
[ "$RC" -eq 2 ] && pass "build without its required options exits 2" || bad "build usage (rc=$RC)"

pair a1 '{"notShown":[]}' '{"notShown":[]}'
cb "${PIN[@]}"
refused "(a) no not-shown line refuses before the gate" 1 not-shown
pair a2 '{"notShown":["one"]}' '{"notShown":["two"]}'
cb "${PIN[@]}"
refused "(a) differing not-shown lines refuse before the gate" 1 not-shown

pair b1 '{"exit":0,"claim":"holds"}' '{}'
cb "${PIN[@]}"
refused "(b) a Before that holds (exit 0) refuses before the gate" 1 claim-mismatch
pair b2 '{}' '{"exit":1,"claim":"fails: still broken"}'
cb "${PIN[@]}"
refused "(b) an After that fails (exit 1) refuses before the gate" 1 claim-mismatch
pair b3 '{"exit":1,"claim":"holds"}' '{}'
cb "${PIN[@]}"
refused "(b) a claim contradicting its exit refuses before the gate" 1 claim-mismatch
pair b4 '{"mode":"proof"}' '{"mode":"proof"}'
cb "${PIN[@]}"
refused "(b) mode proof refuses before the gate" 1 mode-mismatch
pair cv1 '{"mode":"verify"}' '{"mode":"verify"}'
cb "${PIN[@]}"
refused "(C-v1) a verify-mode side refuses before the gate" 1 mode-mismatch

pair c1 '{}' '{"blob":"2222222222222222222222222222222222222222"}'
cb "${PIN[@]}"
refused "(c) a differing driver_blob across the sides refuses before the gate" 1 driver-mismatch
pair c2 '{"blob":"2222222222222222222222222222222222222222"}' '{"blob":"2222222222222222222222222222222222222222"}'
cb "${PIN[@]}"
refused "(c) driver.sh bytes disagreeing with driver_blob refuse before the gate" 1 hash-mismatch
pair c3 '{"driverPath":"scripts/evidence/drivers/test/9.sh"}' '{"driverPath":"scripts/evidence/drivers/test/9.sh"}'
cb "${PIN[@]}"
refused "(c) a driver missing at --head refuses before the gate" 1 driver-missing

pair h1
printf 'x' >> "$BF/final.txt"
cb "${PIN[@]}"
refused "(c2) a changed final.txt refuses hash-mismatch before the gate" 1 hash-mismatch
pair h2
printf 'x' >> "$AF/frames/00002.txt"
cb "${PIN[@]}"
refused "(c2) a changed frame text refuses hash-mismatch before the gate" 1 hash-mismatch
pair h3
printf 'extra\n' > "$BF/frames/00009.txt"
cb "${PIN[@]}"
refused "(c2) an extra frame file refuses hash-mismatch before the gate" 1 hash-mismatch
pair h4
rm "$AF/frames/00000.txt"
cb "${PIN[@]}"
refused "(c2) a missing frame file refuses hash-mismatch before the gate" 1 hash-mismatch
pair h5
printf 'x' >> "$AF/transcript.txt"
cb "${PIN[@]}"
refused "(c2) a changed transcript refuses hash-mismatch before the gate" 1 hash-mismatch
pair h6
printf 'x' >> "$BF/screenshot.png"
cb "${PIN[@]}"
refused "(c2) a changed screenshot refuses hash-mismatch before the gate" 1 hash-mismatch

pair d1 '{}' '{"sandbox":"none"}'
cb "${PIN[@]}"
refused "(d) differing sandbox across the sides refuses stamp-mismatch" 1 stamp-mismatch
pair d2 '{}' "{\"toolchain\":\"main@$HEAD40\",\"test\":false}"
cb "${PIN[@]}"
refused "(d) differing toolchain across the sides refuses stamp-mismatch" 1 stamp-mismatch
pair d3 '{}' '{"test":false}'
cb "${PIN[@]}"
refused "(d) differing test across the sides refuses stamp-mismatch" 1 stamp-mismatch
pair d4 "{\"toolchain\":\"main@$HEAD40\",\"test\":false}" "{\"toolchain\":\"main@$HEAD40\",\"test\":false}"
cb "${PIN[@]}"
refused "(d) --pin-ref on main@-stamped sides refuses stamp-mismatch" 1 stamp-mismatch
pair d5 "{\"sandbox\":\"none\",\"toolchain\":\"main@$HEAD40\",\"test\":false}" "{\"sandbox\":\"none\",\"toolchain\":\"main@$HEAD40\",\"test\":false}"
cb
refused "(d) sandbox none with test false refuses stamp-mismatch" 1 stamp-mismatch
pair d6
cb
refused "(d) toolchain test sides without --pin-ref refuse toolchain-test" 1 toolchain-test
pair d7 "{\"toolchain\":\"main@$OTHER40\",\"test\":false}" "{\"toolchain\":\"main@$OTHER40\",\"test\":false}"
cb
refused "(d) a main@ stamp for another commit refuses stamp-mismatch" 1 stamp-mismatch

main_to() { fg update-ref refs/remotes/origin/main "$1"; }
MOVED40="$(fg commit-tree "$HEAD40^{tree}" -p "$HEAD40" -m 'main moves')"
STRAY40="$(fg commit-tree "$HEAD40^{tree}" -m 'not on main')"
OLDBLOB="$(printf 'another gate\n' | git -C "$FX" hash-object -w --stdin)"
# shellcheck disable=SC2030
OLDTREE="$(export GIT_INDEX_FILE="$SUITE/old.index"; fg read-tree "$HEAD40" && fg update-index --cacheinfo "100755,$OLDBLOB,scripts/evidence/gate.sh" && fg write-tree)"
OLD40="$(fg commit-tree "$OLDTREE" -p "$HEAD40" -m 'another recorder')"
BACK40="$(fg commit-tree "$HEAD40^{tree}" -p "$OLD40" -m 'recorder back')"
stamp() { printf '{"toolchain":"main@%s","test":false}' "$1"; }
pair d13 "$(stamp "$MOVED40")" "$(stamp "$MOVED40")"
cb
refused "(d) a main@ stamp newer than origin/main refuses stamp-mismatch" 1 stamp-mismatch
main_to "$MOVED40"
pair d8 "$(stamp "$HEAD40")" "$(stamp "$MOVED40")"
cb
refused "(d) halves that name different main commits refuse stamp-mismatch" 1 stamp-mismatch
pair d9 "$(stamp "$STRAY40")" "$(stamp "$STRAY40")"
cb
refused "(d) a main@ stamp for a commit that is not on main refuses stamp-mismatch" 1 stamp-mismatch
main_to "$BACK40"
pair d10 "$(stamp "$OLD40")" "$(stamp "$OLD40")"
cb
refused "(d) a main@ stamp whose recorder files differ from main refuses stamp-mismatch" 1 stamp-mismatch
# shellcheck disable=SC2031
MACTREE="$(export GIT_INDEX_FILE="$SUITE/mac.index"; fg read-tree "$HEAD40" && fg update-index --add --cacheinfo "100644,$OLDBLOB,scripts/evidence/macos-sandbox.sb" && fg write-tree)"
MAC40="$(fg commit-tree "$MACTREE" -p "$HEAD40" -m 'another mac profile')"
MACSIDE="{\"toolchain\":\"main@$HEAD40\",\"test\":false,\"platform\":\"darwin\"}"
main_to "$MAC40"
pair d11 "$MACSIDE" "$MACSIDE"
cb
refused "(d) darwin halves refuse stamp-mismatch when a macOS recorder file differs from main" 1 stamp-mismatch
pair d12 "$(stamp "$HEAD40")" "$(stamp "$HEAD40")"
cb
refused "(d) halves that name no platform refuse stamp-mismatch when a macOS recorder file differs from main" 1 stamp-mismatch
ti() { GIT_INDEX_FILE="$SUITE/tool.index" git -C "$FX" "$@"; }
TOOLTREE="$(ti read-tree "$HEAD40" && ti update-index --add --cacheinfo "100644,$OLDBLOB,scripts/evidence/opened-trace.py" && ti write-tree)"
TOOL40="$(fg commit-tree "$TOOLTREE" -p "$HEAD40" -m 'one more recorder file')"
GONE40="$(fg commit-tree "$HEAD40^{tree}" -p "$TOOL40" -m 'that file is gone')"
lstamp() { printf '{"toolchain":"main@%s","test":false,"platform":"linux"}' "$1"; }
main_to "$TOOL40"
pair d14 "$(lstamp "$HEAD40")" "$(lstamp "$HEAD40")"
cb
refused "(d) a main@ stamp whose commit lacks a recorder file of main refuses stamp-mismatch" 1 stamp-mismatch
main_to "$GONE40"
pair d15 "$(lstamp "$TOOL40")" "$(lstamp "$TOOL40")"
cb
refused "(d) a main@ stamp whose commit has a recorder file that main lacks refuses stamp-mismatch" 1 stamp-mismatch
main_to "$HEAD40"

pair e1 '{"sandbox":"none"}' '{"sandbox":"none"}'
cb "${PIN[@]}"
refused "(e1) two sandbox none sides without --allow-unsandboxed refuse unsandboxed" 1 unsandboxed

pair m1 "{\"ref\":\"$OTHER40\"}" '{}'
cb "${PIN[@]}"
refused "(m) a Before ref that is not --base refuses ref-mismatch" 1 ref-mismatch
pair m2 '{}' "{\"ref\":\"$OTHER40\"}"
cb "${PIN[@]}"
refused "(m) an After ref that is not --head refuses ref-mismatch" 1 ref-mismatch

RSHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
OSHA=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
rent() { printf '{"extra":{"recorded_on":"%s","pr_data_sha256":"%s"}}' "$1" "$2"; }
RENT="$(rent google "$RSHA")"
pair r1 "$RENT" '{}'
cb "${PIN[@]}"
refused "14011 one half with and one without the machine: stamp-mismatch (Before)" 1 stamp-mismatch
pair r2 '{}' "$RENT"
cb "${PIN[@]}"
refused "14011 one half with and one without the machine: stamp-mismatch (After)" 1 stamp-mismatch
pair r3 "$RENT" "$(rent google "$OSHA")"
cb "${PIN[@]}"
refused "14011 two data files: stamp-mismatch" 1 stamp-mismatch
ONLY_ON='{"extra":{"recorded_on":"google"}}'
pair r4 "$ONLY_ON" "$ONLY_ON"
cb "${PIN[@]}"
refused "14011 a half that names a machine and no data file is refused" 1 side-shape
ONLY_SHA="{\"extra\":{\"pr_data_sha256\":\"$RSHA\"}}"
pair r5 "$ONLY_SHA" "$ONLY_SHA"
cb "${PIN[@]}"
refused "14011 a half that names a data file and no machine is refused" 1 side-shape
pair r6 "$(rent elsewhere "$RSHA")" "$(rent elsewhere "$RSHA")"
cb "${PIN[@]}"
refused "14011 an unknown machine name in a half is refused" 1 side-shape

printf '#!/bin/sh\necho v20.20.2\n' > "$BOX/bin/node"
printf '#!/bin/sh\necho 1.3.14\n' > "$BOX/bin/bun"
cat > "$BOX/bin/curl" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${@: -1}" >> "$BOX/asked"
case "${@: -1}" in */node-*) tool=node file=node.tar.xz ;; *) tool=bun file=bun.zip ;; esac
[ "${FAULT-}" != "download $tool" ] || exit 22
cp "$BOX/dl/$file" "$3"
[ "${FAULT-}" != "checksum $tool" ] || printf x >> "$3"
SH
cat > "$BOX/bin/sudo" <<'SH'
#!/usr/bin/env bash
[ "${FAULT-}" != 'install node' ] || exit 1
[ "$*" = "install -m755 $BOX/himmel-rec/tool/bin/node /usr/local/bin/node" ] && cp "$3" "$BOX/guest-node"
SH
chmod +x "$BOX"/bin/*
export BOX
unset FAULT ODD_NODE ODD_BUN
box_run() {
    rm -rf "$BOX/himmel-rec" "$BOX/asked" "$BOX/ran" "$BOX/guest-node"
    mkdir -p "$BOX/himmel-rec/tool" "$BOX/himmel-rec/in" "$BOX/himmel-rec/out/before" "$BOX/himmel-rec/out/after"
    printf '{}\n' > "$BOX/himmel-rec/in/pr.json"
    git clone -q "$FX" "$BOX/himmel-rec/repo" && git -C "$BOX/himmel-rec/repo" update-ref refs/remotes/origin/main "$HEAD40"
    printf '#!/usr/bin/env bash\n[ "$1" != --print-header ] || exit 0\nprintf "%%s %%s\\n" "$(node --version)" "$(bun --version)" >> "$BOX/ran"\n: > "$6/side.json"\n' > "$BOX/himmel-rec/repo/scripts/evidence/record.sh"
    script="$(node "$CMP" boat-command --ticket TEST-1 --pr 12 --slug "$SLUG" --number 0123456789abcdef0123456789abcdef --base "$BASE40" --head "$HEAD40" --main "$HEAD40" --data-sha "$(sha256sum < "$BOX/himmel-rec/in/pr.json" | cut -c1-64)" --script)"
    OUT="$(cd "$BOX" && env "$@" PATH="$BOX/bin:$PATH" bash -c "$script" 2>&1)"; RC=$?
}
box_refused() {
    box_run "$2"
    if [ "$RC" -eq 2 ] && grep -qx "EVIDENCE-REFUSED $1" <<<"$OUT" && [ ! -e "$BOX/ran" ]; then pass "14245 $1: refused before a side is recorded"; else bad "14245 $1 (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
}
box_run FAULT=
if [ "$RC" -eq 0 ] && [ "$(cat "$BOX/ran")" = $'v7.7.7 8.8.8\nv7.7.7 8.8.8' ]; then pass "14245 both sides are recorded with the pinned Node and Bun, not the machine's"; else bad "14245 pinned tools (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
[ "$("$BOX/guest-node" 2>/dev/null)" = v7.7.7 ] && pass "14245 a driver finds the pinned Node" || bad "14245 a driver's Node"
[ "$(cat "$BOX/asked")" = $'https://nodejs.org/dist/v7.7.7/node-v7.7.7-linux-x64.tar.xz\nhttps://github.com/oven-sh/bun/releases/download/bun-v8.8.8/bun-linux-x64.zip' ] && pass "14245 the pinned versions come from their makers" || bad "14245 addresses (got: $(tr '\n' '|' < "$BOX/asked"))"
for tool in node bun; do
    box_refused "tool-download $tool" "FAULT=download $tool"
    box_refused "tool-checksum $tool" "FAULT=checksum $tool"
done
box_refused "tool-version node" ODD_NODE=7.7.8
box_refused "tool-version bun" ODD_BUN=8.8.9
box_refused "tool-install node" "FAULT=install node"
pi() { GIT_INDEX_FILE="$SUITE/pins.index" git -C "$FX" -c user.name=t -c user.email=t@t.invalid "$@"; }
pins_refused() {
    local blob tree at
    pi read-tree "$HEAD40"
    if [ -n "$2" ]; then
        blob="$(sed "$2" "$FX/$PINS" | git -C "$FX" hash-object -w --stdin)"
        pi update-index --cacheinfo "100644,$blob,$PINS"
    else pi update-index --force-remove "$PINS"; fi
    tree="$(pi write-tree)"; at="$(fg commit-tree "$tree" -p "$HEAD40" -m pins)"
    OUT="$(node "$CMP" boat-command --ticket TEST-1 --pr 12 --slug "$SLUG" --number 0123456789abcdef0123456789abcdef --base "$BASE40" --head "$HEAD40" --main "$at" --data-sha "$RSHA" 2>&1)"; RC=$?
    if [ "$RC" -ne 0 ] && [ "$OUT" = "EVIDENCE-REFUSED tool-pin-unreadable$3" ]; then pass "14245 $1: no command"; else bad "14245 $1 (rc=$RC; got: $(printf '%s' "$OUT" | head -1))"; fi
}
pins_refused "no pins at that commit" '' ''
pins_refused "a version that is none" 's/^BUN_VERSION=.*/BUN_VERSION=latest/' ' BUN_VERSION'
pins_refused "a pin named twice" 's/^NODE_SHA256=.*/&\n&/' ' NODE_SHA256'

J="$SUITE/j"
mkside "$J/before" before
mkside "$J/after" after
VALID="$J/valid"
fxj bundle "$VALID" "$J/before" "$J/after" "$SLUG" "$HOST" "$FX/$DRV"
vf "$VALID" --test-mode --pin-ref HEAD
vok "(j) a hand-assembled valid bundle verifies with --test-mode --pin-ref HEAD"
vf "$VALID" --pin-ref HEAD
[ "$RC" -eq 2 ] && pass "(j) --pin-ref without --test-mode exits 2" || bad "(j) --pin-ref alone (rc=$RC)"
vf "$VALID" --test-mode --pin-ref HEAD extra-arg
[ "$RC" -eq 2 ] && pass "(j) a second positional argument exits 2" || bad "(j) extra positional (rc=$RC)"

jb() { rm -rf "${J:?}/$1"; cp -R "$VALID" "$J/$1"; JB="$J/$1"; }
jstamp() {
    fxj patch "$JB/manifest.json" "j.sandbox=$1;j.toolchain=$2;j.test=$3;for (const s of ['before','after']) { j.sides[s].sandbox=$1;j.sides[s].toolchain=$2;j.sides[s].test=$3; }"
    fxj resync "$JB"
}
jb s1a; fxj patch "$JB/manifest.json" 'j.test=true;j.sides.before.test=false'; fxj resync "$JB"
vf "$JB"; vrefused "(j.1) manifest.test true with sides.before.test false refuses stamp-mismatch" 1 stamp-mismatch
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j.1) the same bundle refuses stamp-mismatch in --test-mode" 1 stamp-mismatch
jb s1b; fxj patch "$JB/manifest.json" 'j.test=false;j.sides.after.test=true'; fxj resync "$JB"
vf "$JB"; vrefused "(j.1) sides.after.test true with manifest.test false refuses stamp-mismatch" 1 stamp-mismatch
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j.1) the same bundle refuses stamp-mismatch in --test-mode" 1 stamp-mismatch
jb s1c; fxj patch "$JB/manifest.json" 'j.sides.after.sandbox="none"'; fxj resync "$JB"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j.1) a discordant sandbox refuses stamp-mismatch before unsandboxed" 1 stamp-mismatch
jb s1d; fxj patch "$JB/manifest.json" 'j.sides.before.toolchain="main@'"$HEAD40"'"'; fxj resync "$JB"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j.1) a discordant toolchain refuses stamp-mismatch" 1 stamp-mismatch
jb s2; jstamp '"none"' '"test"' true
vf "$JB"; vrefused "(j.2) concordant sandbox none refuses unsandboxed in default verify" 1 unsandboxed
vf "$JB" --test-mode --pin-ref HEAD; vok "(j.2) concordant sandbox none with test true passes verify --test-mode"
jb s2b; jstamp '"none"' '"test"' false
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j.2) sandbox none with test false refuses unsandboxed even in --test-mode" 1 unsandboxed
jb s3; jstamp '"bwrap"' '"test"' true
vf "$JB"; vrefused "(j.3) concordant bwrap, test, true refuses toolchain-test in default verify" 1 toolchain-test
jb s4; jstamp '"bwrap"' "\"main@$HEAD40\"" true
vf "$JB"; vrefused "(j.4) concordant bwrap, main@, test true refuses test-bundle in default verify" 1 test-bundle
vf "$JB" --test-mode; vok "(j.4) the same bundle passes verify --test-mode"
jb s5; jstamp '"bwrap"' "\"main@$HEAD40\"" false
vf "$JB"; vok "(j) a real-shaped bundle (bwrap, main@, test false) verifies in default mode"

jb r7; fxj patch "$JB/manifest.json" 'j.recorded_on="elsewhere"'; fxj resync "$JB"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "14011 an unknown machine name in a manifest is refused" 1 manifest-shape

jb t1; printf 'x' >> "$JB/before/screenshot.png"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a changed asset byte fails verify" 1 hash-mismatch
jb t1b; printf 'x' >> "$JB/before-after.mp4"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a changed before-after.mp4 byte fails verify" 1 "hash-mismatch before-after.mp4"
jb t1c; rm -f "$JB/before-after.mp4"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a missing before-after.mp4 fails verify" 1 "hash-mismatch before-after.mp4"
jb t2; printf 'x' >> "$JB/after/frames/00001.txt"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a changed frame text fails verify" 1 hash-mismatch
jb t3; printf 'extra\n' > "$JB/before/frames/00009.txt"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) an added frame text fails verify" 1 hash-mismatch
jb t4; rm "$JB/after/frames/00003.txt"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a removed frame text fails verify" 1 hash-mismatch
jb t5; printf 'x' >> "$JB/before/final.txt"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a changed final.txt fails verify" 1 hash-mismatch
jb t6; printf 'x' >> "$JB/driver.sh"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a changed driver.sh fails verify" 1 hash-mismatch
jb t7; fxj patch "$JB/manifest.json" 'j.driver.blob="2222222222222222222222222222222222222222"'; fxj resync "$JB"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a changed manifest.driver.blob fails verify" 1 hash-mismatch
jb t8; fxj patch "$JB/manifest.json" 'j.sides.before.driver_blob="2222222222222222222222222222222222222222"'; fxj resync "$JB"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a changed sides.before.driver_blob fails verify" 1 hash-mismatch
jb t9; fxj patch "$JB/manifest.json" 'j.sides.after.driver_blob="2222222222222222222222222222222222222222"'; fxj resync "$JB"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a changed sides.after.driver_blob fails verify" 1 hash-mismatch
jb t10; fxj patch "$JB/manifest.json" 'j.ticket="TEST-2"'
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a manifest.json that no longer matches EVIDENCE.md's sha256 fails verify" 1 hash-mismatch
jb t11; fxj final "$JB"; sed -i 's/sha256 `[0-9a-f]\{64\}`/sha256 `aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa`/' "$JB/EVIDENCE.final.md" # gnu-ok: Linux-only suite
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) an EVIDENCE.final.md quoting another digest fails verify" 1 "hash-mismatch EVIDENCE.final.md"
jb t13; ln -s EVIDENCE.md "$JB/EVIDENCE.final.md"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a symlinked EVIDENCE.final.md fails verify instead of being skipped" 1 "hash-mismatch EVIDENCE.final.md"
jb t14; fxj patch "$JB/manifest.json" "j.sides.before.ref=\"$OTHER40\""; fxj resync "$JB"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a side ref that is not manifest.base fails verify" 1 ref-mismatch
jb t15; fxj patch "$JB/manifest.json" 'j.sides.after.stable.gap_ms=0'; fxj resync "$JB"
vf "$JB" --test-mode --pin-ref HEAD; vrefused "(j) a stable block without two captures 500 ms apart fails verify" 1 unstable-still
jb t12; fxj final "$JB"
vf "$JB" --test-mode --pin-ref HEAD; vok "(j) an EVIDENCE.final.md quoting the same digest verifies"

STATE_SRC="$STATE/src"
mkdir -p "$STATE_SRC"
pair k1
rm -rf "$STATE_SRC/before" "$STATE_SRC/after"
BF="$STATE_SRC/before"; AF="$STATE_SRC/after"
mkside "$BF" before; mkside "$AF" after
MARK='{"schema":1,"kind":"himmel-pr-evidence","ticket":"TEST-1","slug":"'"$SLUG"'","pr":12,"base":"'"$BASE40"'","head":"'"$HEAD40"'"}'
GMARK='{"schema":1,"kind":"himmel-pr-evidence-gate","ticket":"TEST-1","slug":"'"$SLUG"'","pr":12,"base":"'"$BASE40"'","head":"'"$HEAD40"'","ok":true,"checked_at":"2026-12-07T03:00:00Z","findings":[]}'
printf '%s\n' "$MARK" > "$SUITE/valid-marker.json"
mkdir -p "$SUITE/elsewhere"; printf 'keep\n' > "$SUITE/elsewhere/keep.txt"
ln -s "$SUITE/elsewhere" "$STATE/linkout"
mkdir -p "$STATE/non-bundle" "$STATE/other-bundle" "$STATE/other-gate" "$STATE/git-bundle/.git" "$STATE/symlink-marker" "$STATE/symlink-gate" "$STATE/nonreg-manifest/manifest.json" "$STATE/nonreg-gate/gate.json" "$STATE/fifo-marker"
for d in non-bundle other-bundle other-gate git-bundle symlink-marker symlink-gate nonreg-manifest nonreg-gate fifo-marker; do printf 'keep\n' > "$STATE/$d/keep.txt"; done
printf '{"schema":1}\n' > "$STATE/non-bundle/gate.json"
printf '%s\n' "${MARK/TEST-1/TEST-2}" > "$STATE/other-bundle/manifest.json"
printf '%s\n' "${GMARK/$HEAD40/$OTHER40}" > "$STATE/other-gate/gate.json"
printf '%s\n' "$MARK" > "$STATE/git-bundle/manifest.json"
ln -s "$SUITE/valid-marker.json" "$STATE/symlink-marker/manifest.json"
printf '%s\n' "$GMARK" > "$SUITE/valid-gate.json"
ln -s "$SUITE/valid-gate.json" "$STATE/symlink-gate/gate.json"
printf 'inner\n' > "$STATE/nonreg-manifest/manifest.json/inner.txt"
printf 'inner\n' > "$STATE/nonreg-gate/gate.json/inner.txt"
fifo_ok=0
mkfifo "$STATE/fifo-marker/manifest.json" 2>/dev/null && fifo_ok=1
fp() { { find "$STATE" "$HOME" "$FX" ! -path "$FX/.git/*" -printf '%y %p %l\n' | sort; find "$STATE" "$HOME" -type f -exec sha256sum {} + | sort; } | sha256sum; }
k1row() {
    local label="$1" out="$2" before after
    before="$(fp)"
    OD="$out"
    cb --out "$out" "${PIN[@]}"
    after="$(fp)"
    if [ "$RC" -eq 2 ] && printf '%s\n' "$OUT" | grep -q '^EVIDENCE-REFUSED unsafe-out-dir' && [ "$before" = "$after" ]; then pass "(k1) $label refuses unsafe-out-dir and touches nothing"; else bad "(k1) $label (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
}
k1row "--out \$HOME" "$HOME"
k1row "--out the fixture repo" "$FX"
k1row "--out \$EVIDENCE_STATE_DIR itself" "$STATE"
k1row "a symlink --out" "$STATE/linkout"
k1row "--out equal to --before" "$BF"
k1row "--out an ancestor of --before" "$STATE_SRC"
k1row "--out a subdirectory of --after" "$AF/sub"
k1row "a non-empty dir with a generic schema-1 gate.json" "$STATE/non-bundle"
k1row "another bundle's manifest.json" "$STATE/other-bundle"
k1row "another bundle's gate.json" "$STATE/other-gate"
k1row "a matching bundle that holds .git" "$STATE/git-bundle"
k1row "a symlinked manifest.json" "$STATE/symlink-marker"
k1row "a symlinked gate.json" "$STATE/symlink-gate"
k1row "a manifest.json that is a directory" "$STATE/nonreg-manifest"
k1row "a gate.json that is a directory" "$STATE/nonreg-gate"
if [ "$fifo_ok" -eq 1 ]; then k1row "a manifest.json that is a FIFO" "$STATE/fifo-marker"; else skip "(k1) FIFO row (mkfifo unavailable)"; fi
[ "$(cat "$STATE/non-bundle/keep.txt")" = keep ] && [ -d "$STATE/git-bundle/.git" ] && [ -f "$STATE/nonreg-manifest/manifest.json/inner.txt" ] && pass "(k1) keep.txt, inner.txt and .git are intact" || bad "(k1) files were removed"

pair n1
cp "$FX/scripts/evidence/gate.sh" "$SUITE/gate.sh.orig"
printf '\n' >> "$FX/scripts/evidence/gate.sh"
cb "${PIN[@]}"
refused "(n) an uncommitted change to gate.sh refuses build toolchain-not-main" 2 "toolchain-not-main scripts/evidence/gate.sh"
vf "$VALID" --test-mode --pin-ref HEAD
vrefused "(n) the same change refuses verify toolchain-not-main" 2 "toolchain-not-main scripts/evidence/gate.sh"
cp "$SUITE/gate.sh.orig" "$FX/scripts/evidence/gate.sh"
vf "$VALID" --test-mode --pin-ref HEAD
vok "(n) restoring the file lets verify pass again"
vf "$VALID" --test-mode --pin-ref refs/heads/no-such-ref
vrefused "(n) an unresolvable pin refuses toolchain-not-main" 2 toolchain-not-main

L1="$J/l1"
rm -rf "$L1"; mkdir -p "$L1/s"
mkside "$L1/s/before" before; mkside "$L1/s/after" after
fxj bundle "$L1/fixture" "$L1/s/before" "$L1/s/after" "$SLUG" "$HOST" "$FX/$DRV"
fxj bundle "$L1/real" "$L1/s/before" "$L1/s/after" yotamleo-org/Himmel yotamleo-org/himmel-evidence "$FX/$DRV"
for b in fixture real; do
    fxj final "$L1/$b"
    if [ "$b" = fixture ]; then sl="$SLUG"; ho="$HOST"; else sl=yotamleo-org/Himmel; ho=yotamleo-org/himmel-evidence; fi
    OUT="$(node "$FX/scripts/evidence/secret-scan.mjs" --slug "$sl" --host "$ho" "$L1/$b/EVIDENCE.md" "$L1/$b/EVIDENCE.final.md" "$L1/$b/manifest.json" 2>&1)"; RC=$?
    [ "$RC" -eq 0 ] && pass "(l1) the scanner reports 0 hits on the $b-name bundle's comment, final comment and manifest" || bad "(l1) $b bundle (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
done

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

pair e2a "{$MJ,\"sandbox\":\"none\"}" "{$MJ,\"sandbox\":\"none\"}"
cb "${PIN[@]}" --allow-unsandboxed
if [ "$RC" -eq 0 ] && node -e 'const m = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")); process.exit(m.sandbox === "none" && m.test === true && m.sides.before.sandbox === "none" && m.sides.after.sandbox === "none" && m.sides.before.test === true && m.sides.after.test === true ? 0 : 1)' "$OD/manifest.json"; then pass "(e2) --allow-unsandboxed writes concordant sandbox none and test true"; else bad "(e2) unsandboxed build (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
vf "$OD" --test-mode --pin-ref HEAD
vok "(e2) the sandbox none bundle passes verify --test-mode"
pair e2b "{$MJ,\"toolchain\":\"main@$HEAD40\",\"test\":false}" "{$MJ,\"toolchain\":\"main@$HEAD40\",\"test\":false}"
cb --allow-unsandboxed
if [ "$RC" -eq 0 ] && node -e 'const m = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")); process.exit(m.sandbox === "bwrap" && m.test === true && m.sides.before.test === true && m.sides.after.test === true ? 0 : 1)' "$OD/manifest.json"; then pass "(e2) --allow-unsandboxed on bwrap main@ sides propagates effective test true to all three positions"; else bad "(e2) effective test (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
vf "$OD" --test-mode
vok "(e2) the propagated bundle passes verify --test-mode without stamp-mismatch"
vf "$OD"
vrefused "(e2) the propagated bundle refuses default verify with test-bundle" 1 test-bundle

main_to "$MOVED40"
pair e3 "{$MJ,\"toolchain\":\"main@$HEAD40\",\"test\":false}" "{$MJ,\"toolchain\":\"main@$HEAD40\",\"test\":false}"
cb
if [ "$RC" -eq 0 ] && grep -q "\"toolchain\": \"main@$HEAD40\"" "$OD/manifest.json"; then pass "(e3) main moving after the halves were recorded still builds, on the halves' commit"; else bad "(e3) moved main (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
vf "$OD"
vok "(e3) that bundle passes the default verify"
main_to "$MAC40"
pair e4 "{$MJ,\"toolchain\":\"main@$HEAD40\",\"test\":false,\"platform\":\"linux\"}" "{$MJ,\"toolchain\":\"main@$HEAD40\",\"test\":false,\"platform\":\"linux\"}"
cb
if [ "$RC" -eq 0 ]; then pass "(e4) linux halves build although a macOS recorder file changed on main"; else bad "(e4) mac file moved (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
main_to "$HEAD40"

pair f "{$MJ}" "{$MJ}"
cb "${PIN[@]}"
B="$OD"
if [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -q "^EVIDENCE-BUILD ok"; then pass "(f) a full build exits 0 through the real gate"; else bad "(f) build (rc=$RC; got: $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"; fi
vf "$B" --test-mode --pin-ref HEAD
vok "(f) the built bundle verifies with --test-mode --pin-ref HEAD"
cat > "$SUITE/chk.mjs" <<'JS'
import { createHash } from 'node:crypto';
import { readFileSync, readdirSync } from 'node:fs';
const [dir, slug, host, head, base, blob] = process.argv.slice(2);
const m = JSON.parse(readFileSync(`${dir}/manifest.json`, 'utf8'));
const g = JSON.parse(readFileSync(`${dir}/gate.json`, 'utf8'));
const fail = (w) => { console.error(`bad: ${w}`); process.exit(1); };
const names = ['before-screenshot.png', 'before-recording.mp4', 'before-transcript.txt', 'after-screenshot.png', 'after-recording.mp4', 'after-transcript.txt', 'driver.sh', 'manifest.json', 'before-after.mp4'];
if (m.schema !== 1 || m.kind !== 'himmel-pr-evidence' || m.ticket !== 'TEST-1' || m.slug !== slug || m.pr !== 12 || m.base !== base || m.head !== head || m.host !== host) fail('identity');
const identity = { ticket: 'TEST-1', slug, pr: 12, base, head };
const suffix = createHash('sha256').update(JSON.stringify(identity)).digest('hex').slice(0, 12);
if (m.tag !== `ev-test-1-${suffix}` || m.marker !== `<!-- himmel:evidence-${head} -->`) fail('tag or marker');
for (const k of ['sandbox', 'toolchain', 'test']) if (m[k] !== m.sides.before[k] || m[k] !== m.sides.after[k]) fail(`stamp ${k}`);
if (m.driver.blob !== blob || m.sides.before.driver_blob !== blob || m.sides.after.driver_blob !== blob) fail('driver blob');
for (const s of ['before', 'after']) {
    const x = m.sides[s];
    if (x.stable.byte_identical !== true || x.stable.captures !== 2 || x.stable.gap_ms !== 500) fail('stable');
    if (Object.keys(x.text_hashes.frames).length === 0 || !/^[0-9a-f]{64}$/.test(x.text_hashes['final.txt'])) fail('text_hashes');
    if (Object.keys(x.files).sort().join() !== 'recording.mp4,screenshot.png,transcript.txt') fail('files');
}
if (Object.keys(m.assets).sort().join() !== [...names].sort().join() || m.assets['manifest.json'] !== null) fail('assets');
if (m.not_shown.length < 1 || typeof m.driver.claim !== 'string' || !m.driver.claim) fail('driver or not_shown');
if (g.schema !== 1 || g.kind !== 'himmel-pr-evidence-gate' || g.ticket !== 'TEST-1' || g.slug !== slug || g.pr !== 12 || g.base !== base || g.head !== head || g.ok !== true || !Array.isArray(g.findings) || typeof g.checked_at !== 'string') fail('gate.json');
const top = readdirSync(dir).sort().join();
if (top !== 'EVIDENCE.md,after,before,before-after.mp4,driver.sh,gate.json,manifest.json,release-notes.md') fail(`top-level files ${top}`);
JS
OUT="$(node "$SUITE/chk.mjs" "$B" "$SLUG" "$HOST" "$HEAD40" "$BASE40" "$BLOB" 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && pass "(f) manifest.json and gate.json match the D7 schemas with nine flattened assets" || bad "(f) schema check ($OUT)"

probe() { ffprobe -v error -select_streams v:0 -show_entries "$2" -of default=nw=1:nk=1 "$1"; }
BA="$B/before-after.mp4"
[ "$(probe "$BA" stream=codec_name)" = h264 ] && [ "$(probe "$BA" stream=width)" = 2560 ] && [ "$(probe "$BA" stream=height)" = 768 ] && pass "(f2) before-after.mp4 is one h264 video, two 1280-wide halves under a label bar" || bad "(f2) before-after.mp4 shape ($(probe "$BA" stream=codec_name) $(probe "$BA" stream=width)x$(probe "$BA" stream=height))"
[ -z "$(ffprobe -v error -show_entries stream_tags=encoder:format_tags=encoder -of default=nw=1:nk=1 "$BA")" ] && [ ! -e "$BA.enc.mp4" ] && pass "(f2) before-after.mp4 carries no encoder tag (ffmpeg 6.1 re-adds it to a one-pass encode) and leaves no scratch file" || bad "(f2) before-after.mp4 encoder tag or leftover scratch"
[ "$(sha256sum "$BA" | cut -d' ' -f1)" = "$(node -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")).assets["before-after.mp4"])' "$B/manifest.json")" ] && pass "(f2) manifest.json records the SHA-256 of before-after.mp4" || bad "(f2) manifest digest of before-after.mp4"
grep -qF '{{asset:before-after.mp4}}' "$B/EVIDENCE.md" && pass "(f2) EVIDENCE.md places the side-by-side video placeholder" || bad "(f2) no before-after placeholder"
label_peak() { ffmpeg -v error -nostdin -ss 0 -i "$1" -frames:v 1 -vf "crop=$2:48:$3:0,signalstats,metadata=print:file=-" -f null - 2>/dev/null | sed -n 's/^lavfi.signalstats.YMAX=//p' | head -1; }
[ "$(label_peak "$BA" 1280 0)" -gt 200 ] && [ "$(label_peak "$BA" 1280 1280)" -gt 200 ] && pass "(f2) both halves carry a drawn BEFORE / AFTER label" || bad "(f2) labels missing ($(label_peak "$BA" 1280 0) / $(label_peak "$BA" 1280 1280))"

MEDIA2="$SUITE/media2"
mkdir -p "$MEDIA2"
cp "$MEDIA/shot.png" "$MEDIA2/shot.png"
ffmpeg -hide_banner -loglevel error -i "$MEDIA/rec.mp4" -frames:v 1 -c:v libx264 -pix_fmt yuv420p -r 8 -map_metadata -1 -metadata:s:v:0 encoder= -fflags +bitexact -flags:v +bitexact -bsf:v filter_units=remove_types=6 -movflags +faststart -y "$MEDIA2/raw.mp4" \
    && ffmpeg -y -v error -i "$MEDIA2/raw.mp4" -c copy -map_metadata -1 -map_metadata:s:v -1 -metadata:s:v:0 encoder= -fflags +bitexact -movflags +faststart "$MEDIA2/rec.mp4"
MJ2="\"media\":\"$MEDIA2\""
pair f3 "{$MJ2}" "{$MJ}"
cb "${PIN[@]}"
long="$(probe "$MEDIA/rec.mp4" stream=nb_frames)"; short="$(probe "$MEDIA2/rec.mp4" stream=nb_frames)"; got="$(probe "$OD/before-after.mp4" stream=nb_frames)"
[ "$RC" -eq 0 ] && [ "$short" -lt "$long" ] && [ "$got" -ge "$long" ] && pass "(f3) a shorter Before is padded with its last frame, so the side by side runs as long as the longer clip" || bad "(f3) unequal clips (rc=$RC, frames short=$short long=$long got=$got; $(printf '%s' "$OUT" | head -2 | tr '\n' '|'))"
vf "$OD" --test-mode --pin-ref HEAD
vok "(f3) the unequal-length bundle verifies"
pair f4 "{$MJ}" "{$MJ}"
cb "${PIN[@]}"
printf 'x' >> "$OD/before-after.mp4"
OUT2="$(bash "$FX/scripts/evidence/gate.sh" "$OD" 2>&1)"; RC2=$?
if [ "$RC2" -eq 1 ] && grep -q 'EVIDENCE-GATE FINDING hash-mismatch before-after.mp4' <<<"$OUT2"; then pass "(f4) the gate flags a before-after.mp4 that no longer matches the manifest"; else bad "(f4) gate tamper (rc=$RC2; got: $(printf '%s' "$OUT2" | head -3 | tr '\n' '|'))"; fi
pair f5 "{$MJ}" "{$MJ}"
cb "${PIN[@]}"
printf 'not a video\n' > "$OD/before-after.mp4"
OUT2="$(bash "$FX/scripts/evidence/gate.sh" "$OD" 2>&1)"; RC2=$?
if [ "$RC2" -eq 1 ] && grep -q 'EVIDENCE-GATE FINDING media-shape before-after.mp4' <<<"$OUT2"; then pass "(f5) the gate flags a before-after.mp4 that is not a valid MP4"; else bad "(f5) gate non-video (rc=$RC2; got: $(printf '%s' "$OUT2" | head -3 | tr '\n' '|'))"; fi
pair f7 "{}" "{}"
cb "${PIN[@]}"
if [ "$RC" -eq 1 ] && grep -q '^EVIDENCE-REFUSED media-failed' <<<"$OUT" && [ ! -e "$OD" ]; then pass "(f7) a failed side-by-side build leaves no half-built bundle directory"; else bad "(f7) failed build (rc=$RC; dir=$([ -e "$OD" ] && echo present || echo absent); got: $(printf '%s' "$OUT" | head -2 | tr '\n' '|'))"; fi
mkside "$BF" before "{$MJ}"; mkside "$AF" after "{$MJ}"
cb "${PIN[@]}"
if [ "$RC" -eq 0 ] && grep -q "^EVIDENCE-BUILD ok" <<<"$OUT"; then pass "(f7) the same --out then builds once the media is good"; else bad "(f7) retry (rc=$RC; got: $(printf '%s' "$OUT" | head -2 | tr '\n' '|'))"; fi

last="$(grep -v '^[[:space:]]*$' "$B/EVIDENCE.md" | tail -n 1)"
[ "$last" = "<!-- himmel:evidence-$HEAD40 -->" ] && [ "$(grep -cF "<!-- himmel:evidence-$HEAD40 -->" "$B/EVIDENCE.md")" -eq 1 ] && pass "(g) the last non-empty line is the one marker" || bad "(g) marker (got: $last)"
want="$(sha256sum "$B/manifest.json" | cut -d' ' -f1)"
grep -qF "sha256 \`$want\`" "$B/EVIDENCE.md" && pass "(g) EVIDENCE.md carries the manifest sha256" || bad "(g) manifest digest line"

ok=1
for needle in "https://github.com/$SLUG/commit/$BASE40" "https://github.com/$SLUG/commit/$HEAD40" '{{asset:before-screenshot.png}}' '{{asset:after-screenshot.png}}' '{{asset:before-recording.mp4}}' '{{asset:after-recording.mp4}}' '{{asset:before-transcript.txt}}' '{{asset:after-transcript.txt}}' '{{asset:driver.sh}}' '{{asset:manifest.json}}' '(MP4)' 'byte-identical'; do
    grep -qF -- "$needle" "$B/EVIDENCE.md" || { ok=0; bad "(h) EVIDENCE.md lacks: $needle"; }
done
[ "$ok" -eq 1 ] && pass "(h) the table holds the commit links, every asset placeholder, the (MP4) and byte-identical wording"

pair i "{$MJ}" "{$MJ,\"transcript\":\"step one done\\n/home/canaryuser/x\\nEVIDENCE-CLAIM holds\\n\"}" # leak-allow: home-path
cb "${PIN[@]}"
if [ "$RC" -eq 1 ] && printf '%s\n' "$OUT" | grep -q '^EVIDENCE-GATE FINDING home-path after/transcript.txt' && node -e 'const g = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")); process.exit(g.schema === 1 && g.kind === "himmel-pr-evidence-gate" && g.ok === false && g.findings.some((f) => f.class === "home-path") ? 0 : 1)' "$OD/gate.json"; then pass "(i) a planted home path makes the real gate exit 1 and gate.json ok false"; else bad "(i) planted home path (rc=$RC; got: $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"; fi

rm -rf "$STATE/TEST-1"
pair k2 "{$MJ}" "{$MJ}"
OUTA=()
cb "${PIN[@]}"
D="${OUT##*EVIDENCE-BUILD ok }"
if [ "$RC" -ne 0 ] || [[ "$D" != "$STATE/TEST-1/"* ]] || [ ! -f "$D/manifest.json" ] || [ ! -f "$D/gate.json" ]; then
    bad "(k2) default bundle missing (rc=$RC; got: $OUT)"
    exit 1
fi
tag="$(jq -er .tag "$D/manifest.json")" || exit 1
[ "$D" = "$STATE/TEST-1/${tag#ev-test-1-}" ] || bad "(k2) bundle directory and release suffix disagree"
cp "$D/manifest.json" "$SUITE/pr12.json"
build_pr 13 "${PIN[@]}"
other="${OUT##*EVIDENCE-BUILD ok }"
if [ "$RC" -eq 0 ] && [ "$other" != "$D" ] && jq -e --arg old "$tag" '.pr == 13 and .tag != $old' "$other/manifest.json" >/dev/null; then
    pass "(k2) a replacement PR on the same head has its own directory and release tag"
    vf "$other" --test-mode --pin-ref HEAD
    vok "(k2) replacement bundle verifies"
else
    bad "(k2) replacement PR collided with the original (rc=$RC; got: $OUT)"
fi
build_pr 13 "${PIN[@]}" --out "$D"
if [ "$RC" -eq 2 ] && [[ "$OUT" == *"EVIDENCE-REFUSED unsafe-out-dir"* ]] && cmp -s "$D/manifest.json" "$SUITE/pr12.json"; then
    pass "(k2) an explicit collision refuses without changing the original"
else
    bad "(k2) original bundle was not protected (rc=$RC; got: $OUT)"
fi
vf "$D" --test-mode --pin-ref HEAD
vok "(k2) the original still verifies"
printf '{}\n' > "$D/published.json"; printf 'stale\n' > "$D/EVIDENCE.final.md"; printf 'stale\n' > "$D/zz-stale.txt"
cb "${PIN[@]}"
if [ "$RC" -eq 0 ] && [ "${OUT##*EVIDENCE-BUILD ok }" = "$D" ] && [ "$(jq -r .tag "$D/manifest.json")" = "$tag" ] && [ ! -e "$D/published.json" ] && [ ! -e "$D/EVIDENCE.final.md" ] && [ ! -e "$D/zz-stale.txt" ] && [ -f "$D/manifest.json" ]; then pass "(k2) a matching manifest.json lets a rebuild clear the stale files"; else bad "(k2) rebuild over manifest.json (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
rm -f "$D/manifest.json"; printf '{}\n' > "$D/published.json"; printf 'stale\n' > "$D/EVIDENCE.final.md"
cb "${PIN[@]}"
if [ "$RC" -eq 0 ] && [ ! -e "$D/published.json" ] && [ ! -e "$D/EVIDENCE.final.md" ] && [ -f "$D/manifest.json" ]; then pass "(k2) a matching gate.json alone also lets a rebuild clear the stale files"; else bad "(k2) rebuild over gate.json (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi

pair l2a "{$MJ}" "{$MJ}"
cb "${PIN[@]}"
OUT2="$(bash "$FX/scripts/evidence/gate.sh" "$OD" 2>&1)"; RC2=$?
if [ "$RC" -eq 0 ] && [ "$RC2" -eq 0 ] && [ "$OUT2" = "EVIDENCE-GATE ok" ]; then pass "(l2) the gate passes the fixture-slug bundle"; else bad "(l2) fixture bundle (rc=$RC/$RC2; got: $(printf '%s' "$OUT$OUT2" | head -3 | tr '\n' '|'))"; fi
pair l2b "{$MJ}" "{$MJ}"
OUT="$(node "$CMP" build --ticket TEST-1 --pr 12 --slug yotamleo-org/Himmel --base "$BASE40" --head "$HEAD40" --before "$BF" --after "$AF" --out "$OD" "${PIN[@]}" 2>&1)"; RC=$?
OUT2="$(bash "$FX/scripts/evidence/gate.sh" "$OD" 2>&1)"; RC2=$?
if [ "$RC" -eq 0 ] && [ "$RC2" -eq 0 ] && [ "$OUT2" = "EVIDENCE-GATE ok" ] && grep -q '"host": "yotamleo-org/himmel-evidence"' "$OD/manifest.json"; then pass "(l2) the gate passes the real-name bundle"; else bad "(l2) real-name bundle (rc=$RC/$RC2; got: $(printf '%s' "$OUT$OUT2" | head -3 | tr '\n' '|'))"; fi
sentence() { grep -F 'One driver ran on both commits' "$OD/EVIDENCE.md"; }
want_line() {
    local claim
    claim="$(node -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")).driver.claim)' "$OD/manifest.json")"
    printf '%s. One driver ran on both commits %san offline Linux sandbox (160x45 terminal, empty home, no credentials). Before ended `EVIDENCE-CLAIM fails` (exit 1); After ended `EVIDENCE-CLAIM holds` (exit 0).' "$claim" "$1"
}
WITH="{$MJ,\"extra\":{\"recorded_on\":\"google\",\"pr_data_sha256\":\"$RSHA\"}}"
pair r8 "$WITH" "$WITH"
cb "${PIN[@]}"
if [ "$RC" -eq 0 ] && grep -q '"recorded_on": "google"' "$OD/manifest.json" && [ "$(sentence)" = "$(want_line 'on a rented Google machine, in ')" ]; then pass "14011 the sentence names the machine"; else bad "14011 the sentence names the machine (rc=$RC; got: $(sentence))"; fi
pair r9 "{$MJ}" "{$MJ}"
cb "${PIN[@]}"
if [ "$RC" -eq 0 ] && ! grep -q recorded_on "$OD/manifest.json" && [ "$(sentence)" = "$(want_line 'in ')" ]; then pass "14011 without the field it is the old sentence, byte for byte"; else bad "14011 old sentence (rc=$RC; got: $(sentence))"; fi
BNUM=0123456789abcdef0123456789abcdef
ONBOAT="{$MJ,\"extra\":{\"recorded_on\":\"boat\",\"boat_number\":\"$BNUM\",\"pr_data_sha256\":\"$RSHA\"}}"
MF="$SUITE/planted"
mkfault() {
    rm -rf "$MF"
    mkside "$MF" after '{"mode":"verify","exit":1,"claim":"fails: the line is gone","extra":{"mutate":"app.txt::v1"}}'
    fxj patch "$MF/side.json" "j.side = \"mutant\"; ${1-}"
}
bcmd() {
    node "$CMP" boat-command --ticket TEST-1 --pr 12 --slug "$SLUG" --number "${1:-$BNUM}" --base "${2:-$BASE40}" --head "${3:-$HEAD40}" --main "${4:-$HEAD40}" --data-sha "${5:-$RSHA}" --pin 2>/dev/null
}
BJ="$SUITE/boat.json"
mkboat() { rm -f "$BJ"; fxj boat "$BJ" "$(bcmd)" "$BF" "$AF" "${1-}"; }

pair c1 "$ONBOAT" "$ONBOAT"; mkboat
cb "${PIN[@]}" --boat-record "$BJ"
if [ "$RC" -eq 0 ] && grep -q '"recorded_on": "boat"' "$OD/manifest.json" && grep -q '"cmd_t1"' "$OD/manifest.json" && grep -q '"bx_t1"' "$OD/manifest.json" && [ "$(sentence)" = "$(want_line 'on a rented Boat machine, in ')" ]; then pass "14032 C1 a matching record: bundle and comment name Boat"; else bad "14032 C1 (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
vf "$OD" --test-mode --pin-ref HEAD
vok "14032 C1 the Boat bundle verifies"
[ "$(node -p 'JSON.stringify(JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")).boat.tools)' "$OD/manifest.json")" = '{"node":"7.7.7","bun":"8.8.8"}' ] && pass "14245 the bundle names the versions of Node and Bun" || bad "14245 versions in the bundle"
cp "$OD/manifest.json" "$SUITE/with-tools.json"
fxj patch "$OD/manifest.json" 'delete j.boat.tools'; fxj resync "$OD"
vf "$OD" --test-mode --pin-ref HEAD
vrefused "14245 a Boat bundle without the versions does not verify" 1 manifest-shape
cp "$SUITE/with-tools.json" "$OD/manifest.json"
fxj patch "$OD/manifest.json" 'j.boat.tools.node = ["7.7.7"]'; fxj resync "$OD"
vf "$OD" --test-mode --pin-ref HEAD
vrefused "14245 a version in a list does not verify" 1 manifest-shape
cp "$SUITE/with-tools.json" "$OD/manifest.json"; fxj resync "$OD"
fxj patch "$OD/manifest.json" 'delete j.boat'; fxj resync "$OD"
vf "$OD" --test-mode --pin-ref HEAD
vrefused "14032 C1 a Boat bundle without Boat's record does not verify" 1 manifest-shape
fxj patch "$OD/manifest.json" 'j.recorded_on = ["boat"]'; fxj resync "$OD"
vf "$OD" --test-mode --pin-ref HEAD
vrefused "14032 C1 a machine name that is not a text does not verify" 1 manifest-shape

unproven() {
    cb "${PIN[@]}" --boat-record "$BJ" "${@:2}"
    refused "14032 C2 $1: boat-unproven" 1 boat-unproven
}
for v in number base head main data; do
    pair c2 "$ONBOAT" "$ONBOAT"
    case "$v" in
        number) c="$(bcmd ffffffffffffffffffffffffffffffff)" ;;
        base) c="$(bcmd "$BNUM" "$OTHER40")" ;;
        head) c="$(bcmd "$BNUM" "$BASE40" "$OTHER40")" ;;
        main) c="$(bcmd "$BNUM" "$BASE40" "$HEAD40" "$MOVED40")" ;;
        data) c="$(bcmd "$BNUM" "$BASE40" "$HEAD40" "$HEAD40" "$OSHA")" ;;
    esac
    rm -f "$BJ"; fxj boat "$BJ" "$c" "$BF" "$AF"
    unproven "another $v"
done
pair c2 "$ONBOAT" "$ONBOAT"; mkboat; fxj patch "$BJ" 'j.history.commands[0].exitCode = 1'; unproven "exit code 1"
pair c2 "$ONBOAT" "$ONBOAT"; mkboat; fxj patch "$BJ" 'j.history.commands[0].outputTruncated = true'; unproven "cut output"
pair c2 "$ONBOAT" "$ONBOAT"; mkboat; fxj patch "$BJ" 'j.output.data = j.output.data.replace(/^(after 0 )(.)/m, (m, p, c) => p + (c === "0" ? "1" : "0"))'; unproven "one sum"
pair c2 "$ONBOAT" "$ONBOAT"; mkboat; fxj patch "$BJ" 'j.history.commands[0].command = j.history.commands[0].command.split("\n")[0] + "\necho anything"'; unproven "the right first line and another body"
pair c2 "$ONBOAT" "$ONBOAT"; mkfault; mkboat; unproven "the planted fault's sum missing from the output" --mutant "$MF"

pair c3 "$ONBOAT" "$ONBOAT"
cb "${PIN[@]}"
refused "14032 C3 Boat without a record is refused" 1 boat-unproven
pair c3 "$WITH" "$WITH"; mkboat
cb "${PIN[@]}" --boat-record "$BJ"
refused "14032 C3 a record with a Google half is refused" 1 boat-unproven
pair c3 "$ONBOAT" "$WITH"; mkboat
cb "${PIN[@]}" --boat-record "$BJ"
refused "14032 C3 one half Boat, one Google is refused" 1 stamp-mismatch

fault_line='With one line of the change taken out (`app.txt::v1`), the claim fails.'
pair c4 "$ONBOAT" "$ONBOAT"; mkfault; mkboat "$MF"
cb "${PIN[@]}" --boat-record "$BJ" --mutant "$MF"
if [ "$RC" -eq 0 ] && grep -qxF "$fault_line" "$OD/EVIDENCE.md" && grep -q '"mutate": "app.txt::v1"' "$OD/manifest.json"; then pass "14032 C4 a planted fault gets its line (Boat)"; else bad "14032 C4 Boat (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
fxj patch "$OD/manifest.json" 'j.mutant.claim = "holds"'; fxj resync "$OD"
vf "$OD" --test-mode --pin-ref HEAD
vrefused "14032 C4 a bundle whose planted fault holds does not verify" 1 manifest-shape
pair c4 "$ONBOAT" "$ONBOAT"; mkfault; mkboat "$MF"
unproven "a planted fault in Boat's record and none given"
pair c4 "$WITH" "$WITH"; mkfault
cb "${PIN[@]}" --mutant "$MF"
if [ "$RC" -eq 0 ] && grep -qxF "$fault_line" "$OD/EVIDENCE.md"; then pass "14032 C4 a planted fault gets its line (Google)"; else bad "14032 C4 Google (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
for v in script holds line; do
    pair c4 "$WITH" "$WITH"
    case "$v" in
        script) mkfault "j.driver_blob = \"$OTHER40\"" ;;
        holds) mkfault 'j.exit = 0; j.claim = "holds"' ;;
        line) mkfault 'j.mutate = "app.txt::v2"' ;;
    esac
    cb "${PIN[@]}" --mutant "$MF"
    refused "14032 C4 a planted fault with another $v is refused" 1 mutant-mismatch
done
pair c4 "$WITH" "$WITH"
cb "${PIN[@]}"
if [ "$RC" -eq 0 ] && grep -qxF 'No planted fault was tried.' "$OD/EVIDENCE.md"; then pass "14032 C4 no folder: the comment says none was tried"; else bad "14032 C4 none (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi

ONINSTA="{$MJ,\"extra\":{\"recorded_on\":\"instabox\",\"boat_number\":\"$BNUM\",\"pr_data_sha256\":\"$RSHA\"}}"
mkinsta() {
    mkboat
    CMD="$(bcmd) " fxj patch "$BJ" 'const out = j.output.data; const cmd = process.env.CMD.trimEnd().replace(/^bash -c /, "\x27bash\x27 -c ");
        j.sandbox = { id: "m_t1", template: { id: "agent-browser", version: "v1" } };
        j.history = { commands: [{ id: "ex_t1", machineId: "m_t1", command: cmd, status: "exited", exitCode: 0, timedOut: false, truncated: false, outputTruncated: false, startedAt: "2026-12-25T10:00:00Z", endedAt: "2026-12-25T10:01:00Z", stdoutBytes: Buffer.byteLength(out) }] };
        j.output = { id: "ex_t1", command: cmd, stdout: out }'
}
bcmd_insta() {
    node "$CMP" boat-command --ticket TEST-1 --pr 12 --slug "$SLUG" --number "$BNUM" --base "$BASE40" --head "$HEAD40" --main "$HEAD40" --data-sha "$RSHA" --pin --place instabox 2>/dev/null
}
insta_record() { local keep; keep="$(declare -f bcmd)"; bcmd() { bcmd_insta; }; mkinsta; eval "$keep"; }
pair i1 "$ONINSTA" "$ONINSTA"; insta_record
cb "${PIN[@]}" --boat-record "$BJ"
if [ "$RC" -eq 0 ] && grep -q '"recorded_on": "instabox"' "$OD/manifest.json" && grep -q '"agent-browser"' "$OD/manifest.json" && ! grep -q 'm_t1\|ex_t1' "$OD/manifest.json" && grep -qF "\"sandbox_sha256\": \"$(printf %s m_t1 | sha256sum | cut -c1-64)\"" "$OD/manifest.json" && grep -qF "\"command_sha256\": \"$(printf %s ex_t1 | sha256sum | cut -c1-64)\"" "$OD/manifest.json" && [ "$(sentence)" = "$(want_line 'on a rented InstaBox machine, in ')" ]; then pass "14032 I1 a matching record: bundle and comment name InstaBox"; else bad "14032 I1 (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
vf "$OD" --test-mode --pin-ref HEAD
vok "14032 I1 the InstaBox bundle verifies"
fxj patch "$OD/manifest.json" 'delete j.instabox.template'; fxj resync "$OD"
vf "$OD" --test-mode --pin-ref HEAD
vrefused "14032 I1 an InstaBox bundle without the template does not verify" 1 manifest-shape
for v in machine exit template; do
    pair i2 "$ONINSTA" "$ONINSTA"; insta_record
    case "$v" in
        machine) fxj patch "$BJ" 'j.history.commands[0].machineId = "m_other"' ;;
        exit) fxj patch "$BJ" 'j.history.commands[0].exitCode = 1' ;;
        template) fxj patch "$BJ" 'delete j.sandbox.template' ;;
    esac
    cb "${PIN[@]}" --boat-record "$BJ"
    refused "14032 I2 another $v: boat-unproven" 1 boat-unproven
done
pair i3 "$ONINSTA" "$ONINSTA"; mkboat
cb "${PIN[@]}" --boat-record "$BJ"
refused "14032 I3 InstaBox halves with a Boat record are refused" 1 boat-unproven
boat_at() { fxj boat "$BJ" "$(node "$CMP" boat-command --ticket TEST-1 --pr 12 --slug "$SLUG" --number "$BNUM" --base "$BASE40" --head "$HEAD40" --main "$1" --data-sha "$RSHA")" "$BF" "$AF"; }
REALBOAT="{\"toolchain\":\"main@$HEAD40\",\"test\":false,\"platform\":\"linux\",${ONBOAT#?}"
main_to "$MOVED40"
pair m1 "$REALBOAT" "$REALBOAT"; boat_at "$HEAD40"
cb --boat-record "$BJ"
if [ "$RC" -eq 0 ] && grep -q "\"toolchain\": \"main@$HEAD40\"" "$OD/manifest.json" && grep -q '"cmd_t1"' "$OD/manifest.json"; then pass "13789 a Boat command run at the halves' main builds after main moved"; else bad "13789 Boat after main moved (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
vf "$OD"
vok "13789 that Boat bundle passes the default verify"
pair m2 "$REALBOAT" "$REALBOAT"; boat_at "$MOVED40"
cb --boat-record "$BJ"
refused "13789 a Boat command run at another main than the halves name is refused" 1 boat-unproven
main_to "$HEAD40"
refdrv() {
    local n="$1"; shift
    { printf '#!/usr/bin/env bash\n# evidence: the fixture claim\n# not-shown: the fixture path\n# size: 160x45\n'; printf '%s\n' "$@"; echo 'echo fixture'; } > "$FX/scripts/evidence/drivers/test/$n.sh"
}
refdrv 1 '# verify: refactor' '# mutate: app.txt::v1' '# mutate: app.txt::v2'
refdrv 2 '# verify: refactor'
refdrv 3 '# verify: refactor' '# verify: refactor'
refdrv 4 ':' '# verify: refactor'
refdrv 5 '# verify: fix'
refdrv 6 $'# verify: refactor\xe2\x80\xa8x'
fg add -A && fg commit -q -m refactor-drivers
HEAD40="$(fg rev-parse HEAD)"
export FX_HEAD="$HEAD40"
use_driver() {
    export FX_DRIVER="scripts/evidence/drivers/test/$1.sh"
    FX_BLOB="$(fg rev-parse "HEAD:$FX_DRIVER")"
    export FX_BLOB
}
HOLD='"exit":0,"claim":"holds","transcript":"step one done\nEVIDENCE-CLAIM holds\n"'
DIFF='"exit":0,"claim":"holds","transcript":"step two done\nEVIDENCE-CLAIM holds\n"'
use_driver 2
pair c1r "{$MJ,$HOLD}" "{$MJ,$HOLD}"
cb "${PIN[@]}"
if [ "$RC" -eq 0 ] && grep -qF 'The driver held on both commits with the same output (exit 0)' "$OD/EVIDENCE.md" && grep -qF '![Before: the fixture claim holds]' "$OD/EVIDENCE.md" && ! grep -q 'does not hold\|EVIDENCE-CLAIM fails' "$OD/EVIDENCE.md"; then pass "C1 a refactor bundle whose sides both hold builds with the new words"; else bad "C1 build (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
vf "$OD" --test-mode --pin-ref HEAD
vok "C1 the refactor bundle verifies"
pair c2r "{$HOLD}" "{$DIFF}"
cb "${PIN[@]}"
refused "C2 build: both hold with different output is transcript-mismatch" 1 transcript-mismatch
D="$SUITE/c2bundle"; rm -rf "$D"
fxj bundle "$D" "$BF" "$AF" "$SLUG" "$HOST" "$FX/$FX_DRIVER"
vf "$D" --test-mode --pin-ref HEAD
vrefused "C2 verify: both hold with different output is transcript-mismatch" 1 transcript-mismatch
use_driver 5
pair c3r "{$HOLD}" "{$HOLD}"
cb "${PIN[@]}"
refused "C3 build: a fix bundle whose Before holds is refused" 1 claim-mismatch
D="$SUITE/c3bundle"; rm -rf "$D"
fxj bundle "$D" "$BF" "$AF" "$SLUG" "$HOST" "$FX/$FX_DRIVER"
vf "$D" --test-mode --pin-ref HEAD
vrefused "C3 verify: a fix bundle whose Before holds is refused" 1 claim-mismatch
for row in "3|twice" "4|below the header"; do
    use_driver "${row%%|*}"
    pair c4r "{$HOLD}" "{$HOLD}"
    cb "${PIN[@]}"
    refused "C4 build: '# verify: refactor' ${row#*|} is header-invalid" 1 'header-invalid verify'
    D="$SUITE/c4bundle"; rm -rf "$D"
    fxj bundle "$D" "$BF" "$AF" "$SLUG" "$HOST" "$FX/$FX_DRIVER"
    vf "$D" --test-mode --pin-ref HEAD
    vrefused "C4 verify: '# verify: refactor' ${row#*|} is header-invalid" 1 'header-invalid verify'
done
use_driver 6
pair c5r "{$HOLD}" "{$HOLD}"
cb "${PIN[@]}"
refused "C5 build: a class that only starts with refactor is not a refactoring" 1 claim-mismatch
use_driver 1
HELD='The driver held on both commits with the same output (exit 0).'
for v in Boat Google; do
    side="$ONBOAT"; [ "$v" = Boat ] || side="$WITH"
    pair c6r "{$HOLD,${side#?}" "{$HOLD,${side#?}"; mkfault
    rec=(); [ "$v" = Google ] || { mkboat "$MF"; rec=(--boat-record "$BJ"); }
    cb "${PIN[@]}" ${rec[@]+"${rec[@]}"} --mutant "$MF"
    if [ "$RC" -eq 0 ] && [ "$(sentence)" = "the fixture claim. One driver ran on both commits on a rented $v machine, in an offline Linux sandbox (160x45 terminal, empty home, no credentials). $HELD" ] && grep -qxF "$fault_line" "$OD/EVIDENCE.md"; then pass "C6 a refactor bundle names the rented $v machine, the same output and the planted fault"; else bad "C6 $v (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
    vf "$OD" --test-mode --pin-ref HEAD
    vok "C6 the refactor bundle from a rented $v machine verifies"
done
pair c7r "{$HOLD,${ONBOAT#?}" "{$DIFF,${ONBOAT#?}"; mkboat
cb "${PIN[@]}" --boat-record "$BJ"
refused "C7 a matching Boat record does not excuse different output" 1 transcript-mismatch
pair c7r "$ONBOAT" "$ONBOAT"; mkboat
cb "${PIN[@]}" --boat-record "$BJ"
refused "C7 a matching Boat record does not excuse a refactor whose Before fails" 1 claim-mismatch
pair c8r "{$HOLD,${ONBOAT#?}" "{$HOLD,${ONBOAT#?}"; mkfault 'j.mutate = "app.txt::v2"'; mkboat "$MF"
cb "${PIN[@]}" --boat-record "$BJ" --mutant "$MF"
refused "C8 of several planted faults the bundle takes the first" 1 mutant-mismatch
pick="$(node "$CMP" boat-command --ticket TEST-1 --pr 12 --slug "$SLUG" --number "$BNUM" --base "$BASE40" --head "$HEAD40" --main "$HEAD40" --data-sha "$RSHA" --pin --script | grep '^m=')"
h="$(bash "$FX/scripts/evidence/record.sh" --print-header "$FX/$FX_DRIVER")"
got="$(h="$h" bash -c "$pick"'; printf %s "$m"')"
[ "$got" = 'app.txt::v1' ] && pass "C8 the Boat command plants the first of several faults" || bad "C8 the Boat command's fault (got: $(printf '%s' "$got" | tr '\n' '|'))"
leftover="$(find "$SUITE" "$EVIDENCE_RUN_DIR" -maxdepth 1 -name 'evidence-gate.*' 2>/dev/null)"
[ -z "$leftover" ] && pass "gate.sh removed its scratch dirs" || bad "gate scratch survives"
else
    skip "rows (e2), (f)-(i), (k2) and (l2): media or scanner tool missing"
fi

sentinel_want="$(date -d '2020-01-02 03:04:00' +%s)" # gnu-ok: Linux-only suite
[ "$(stat -c %Y "$HOME/himmel_tmp/evidence/.sentinel")" = "$sentinel_want" ] && [ "$(stat -c %Y "$HOME/himmel_tmp/evidence")" = "$sentinel_want" ] && pass "fixture sentinel mtime is intact" || bad "fixture sentinel mtime changed"
[ ! -e "$HOME/.himmel/state/evidence" ] && pass "no home state dir was created" || bad "home state dir created"
left="$(find "$EVIDENCE_RUN_DIR" "$HOME/himmel_tmp" -maxdepth 2 -name 'himmel-evidence.*' 2>/dev/null)"
[ -z "$left" ] && pass "no himmel-evidence.* dir survives in the fixture roots" || bad "fixture run dirs survive"
now_runs=""
[ -d "$tmp_home_dir" ] && now_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
new_runs="$(printf '%s\n' "$now_runs" | grep -vxF -f <(printf '%s\n' "$baseline_runs" "") || true)"
[ -z "$new_runs" ] && pass "this suite left no new himmel-evidence.* dir under the real temp root" || bad "new himmel-evidence.* dirs survive"
if git -C "$ROOT" rev-parse -q --verify origin/main >/dev/null 2>&1; then
    bash "$ROOT/scripts/lint/check-no-tmp-literal.sh" --range origin/main >/dev/null 2>&1 && pass "check-no-tmp-literal passes against origin/main" || bad "check-no-tmp-literal failed"
else
    skip "check-no-tmp-literal (no origin/main ref)"
fi

printf '%s passed, %s failed, %s skipped\n' "$P" "$FAILN" "$SKIPN"
[ "$FAILN" -eq 0 ]
