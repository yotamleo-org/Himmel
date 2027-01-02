#!/usr/bin/env bash
# Promise: gate.sh passes a clean bundle and names the class of every planted defect, on a read-only snapshot too, without ever printing the planted value.
# Layer: shell CLI over a fixture bundle built with real ffmpeg media, one planted defect per row.
# Nearest test: test-secret-scan.sh covers the scanner alone; it never runs the gate's checks, the file-set rules or the manifest hashes.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only (requires GNU find/stat/date)" >&2; exit 2; }

PART=a
if [ "${1:-}" = --part ]; then
  case "${2:-}" in
    a|b) PART="$2" ;;
    *) echo "test-gate.sh: --part takes a or b" >&2; exit 1 ;;
  esac
fi
_part() { [ "$PART" = "$1" ]; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GATE="$ROOT/scripts/evidence/gate.sh"
SCAN="$ROOT/scripts/evidence/secret-scan.mjs"
P=0
FAILN=0
SKIPN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
skip() { SKIPN=$((SKIPN + 1)); printf 'SKIP %s\n' "$1"; }

[ -f "$GATE" ] || { echo "FAIL - $GATE does not exist" >&2; exit 1; }

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
tmp_home_dir="$(himmel_tmp_home_root)" || tmp_home_dir=""
baseline_runs=""
[ -d "$tmp_home_dir" ] && baseline_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
SUITE="$(himmel_tmp_mkdir test-gate)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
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

rep() { printf '%*s' "$2" '' | tr ' ' "$1"; }
run_gate() { OUT="$(bash "$GATE" "$@" 2>&1)"; RC=$?; }
finding() {
    if [ "$RC" -eq 1 ] && grep -q "^EVIDENCE-GATE FINDING $2 ${3-}" <<< "$OUT"; then pass "$1"; else bad "$1 (rc=$RC, wanted $2 ${3-}; got: $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"; fi
}
clean_ok() { if [ "$RC" -eq 0 ] && [ "$OUT" = "EVIDENCE-GATE ok" ]; then pass "$1"; else bad "$1 (rc=$RC; got: $(printf '%s' "$OUT" | head -4 | tr '\n' '|'))"; fi; }

if _part a; then
EMPTY="$SUITE/empty-bundle"
mkdir -p "$EMPTY"
run_gate
[ "$RC" -eq 2 ] && pass "(q) no bundle argument exits 2" || bad "(q) no bundle argument"
run_gate "$SUITE/no-such-bundle"
[ "$RC" -eq 2 ] && pass "(q) a missing bundle directory exits 2" || bad "(q) missing bundle"
for drop in gitleaks ffprobe; do
    BIN="$SUITE/bin-no-$drop"
    if [ "$drop" = ffprobe ]; then other=gitleaks; else other=ffprobe; fi
    command -v "$other" >/dev/null 2>&1 || { skip "(q) $drop row needs $other on PATH"; continue; }
    mkdir -p "$BIN"
    for t in node git ffprobe gitleaks dirname; do
        [ "$t" = "$drop" ] && continue
        src="$(command -v "$t" 2>/dev/null)" || continue
        ln -s "$src" "$BIN/$t"
    done
    OUT="$(PATH="$BIN" "$BASH" "$GATE" "$EMPTY" 2>&1)"; RC=$?
    if [ "$RC" -eq 2 ] && grep -q "tool-missing $drop" <<< "$OUT"; then pass "(q) $drop missing from PATH exits 2"; else bad "(q) $drop missing (rc=$RC)"; fi
done
if command -v gitleaks >/dev/null 2>&1 && command -v ffprobe >/dev/null 2>&1; then
    OUT="$(HIMMEL_TMP_FSTYPE_UNKNOWN=1 bash "$GATE" "$EMPTY" 2>&1)"; RC=$?
    if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED scratch-unavailable" <<< "$OUT"; then pass "(q) an unknown filesystem type refuses scratch-unavailable"; else bad "(q) fstype unknown (rc=$RC)"; fi
else
    skip "(q) unknown-fstype row needs gitleaks and ffprobe"
fi
if command -v gitleaks >/dev/null 2>&1 && command -v ffprobe >/dev/null 2>&1; then
    OUT="$(EVIDENCE_IDENTITY_EXTRA="$SUITE" bash "$GATE" "$EMPTY" 2>&1)"; RC=$?
    if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED identity-unreadable" <<< "$OUT"; then pass "(q) an unreadable identity file refuses identity-unreadable"; else bad "(q) identity file is a directory (rc=$RC)"; fi
else
    skip "(q) identity-unreadable row needs gitleaks and ffprobe"
fi
mkdir -p "$SUITE/ro"
chmod 0500 "$SUITE/ro"
if [ -w "$SUITE/ro" ]; then
    skip "(q) unwritable scratch (this account ignores directory modes)"
else
    OUT="$(TMPDIR="$SUITE/ro/t" HIMMEL_TMP_ROOT="$SUITE/ro/r" bash "$GATE" "$EMPTY" 2>&1)"; RC=$?
    if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED scratch-unavailable" <<< "$OUT"; then pass "(q) an unwritable scratch root refuses scratch-unavailable"; else bad "(q) unwritable scratch (rc=$RC)"; fi
fi
chmod 0700 "$SUITE/ro"
if command -v findmnt >/dev/null 2>&1; then
    ram_dir="$(findmnt -rn -t tmpfs -o TARGET 2>/dev/null | head -n 1)"
    if [ -n "$ram_dir" ] && [ -d "$ram_dir" ]; then
        OUT="$(TMPDIR="$ram_dir" HIMMEL_TMP_ROOT="$ram_dir/ev" bash "$GATE" "$EMPTY" 2>&1)"; RC=$?
        if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED scratch-unavailable" <<< "$OUT"; then pass "(q) a live tmpfs mount refuses scratch-unavailable"; else bad "(q) tmpfs scratch (rc=$RC)"; fi
    else
        skip "no-tmpfs-mount"
    fi
else
    skip "no-tmpfs-mount (findmnt absent)"
fi
fi

MEDIA_OK=1
encoders=""
command -v ffmpeg >/dev/null 2>&1 && encoders="$(ffmpeg -hide_banner -encoders 2>/dev/null)"
if command -v ffprobe >/dev/null 2>&1 && grep -q libx264 <<< "$encoders"; then :; else MEDIA_OK=0; skip "media-tool-missing"; fi
command -v gitleaks >/dev/null 2>&1 || { MEDIA_OK=0; skip "scanner-tool-missing"; }

if [ "$MEDIA_OK" -eq 1 ]; then
SLUG=fixture-org/fixture-repo
HOST=fixture-org/fixture-evidence
HEAD40=a3f9c2e8b1d47065f2a9e3c8d1b4a7f0e6c25d93
BASE40=0e6c25d93a3f9c2e8b1d47065f2a9e3c8d1b4a7f

MEDIA="$SUITE/media"
mkdir -p "$MEDIA"
(
    cd "$MEDIA" || exit 1
    ffmpeg -hide_banner -loglevel error -f lavfi -i color=c=black:s=1920x1080 -frames:v 1 -y shot.png \
        && ffmpeg -hide_banner -loglevel error -f lavfi -i color=c=black:s=1280x720 -frames:v 1 -y small.png \
        && printf 'ffconcat version 1.0\nfile shot.png\nduration 0.125\nfile shot.png\nduration 0.125\nfile shot.png\n' > frames.ffconcat \
        && ffmpeg -hide_banner -loglevel error -f concat -safe 0 -i frames.ffconcat -c:v libx264 -pix_fmt yuv420p -r 8 -map_metadata -1 -metadata:s:v:0 encoder= -fflags +bitexact -flags:v +bitexact -bsf:v filter_units=remove_types=6 -movflags +faststart -y raw.mp4 \
        && ffmpeg -y -v error -i raw.mp4 -c copy -map_metadata -1 -map_metadata:s:v -1 -metadata:s:v:0 encoder= -fflags +bitexact -movflags +faststart rec.mp4 \
        && rm -f raw.mp4 \
        && ffmpeg -hide_banner -loglevel error -i rec.mp4 -c copy -metadata title=x -y tagged.mp4 \
        && ffmpeg -y -v error -i rec.mp4 -i rec.mp4 -filter_complex hstack=inputs=2,format=yuv420p -c:v libx264 -r 8 -map_metadata -1 -metadata:s:v:0 encoder= -fflags +bitexact -flags:v +bitexact -bsf:v filter_units=remove_types=6 -movflags +faststart ba-raw.mp4 \
        && ffmpeg -y -v error -i ba-raw.mp4 -c copy -map_metadata -1 -map_metadata:s:v -1 -fflags +bitexact -movflags +faststart ba.mp4 \
        && rm -f ba-raw.mp4 \
        && ffmpeg -hide_banner -loglevel error -i ba.mp4 -c copy -metadata title=x -y ba-tagged.mp4
) || { echo "FAIL - could not generate the media fixtures" >&2; exit 1; }

cat > "$SUITE/mk.mjs" <<'JS'
import { readFileSync, writeFileSync, readdirSync, existsSync } from 'node:fs';
import { createHash } from 'node:crypto';
const [dir, slug, host, head, base] = process.argv.slice(2);
const sha = (b) => createHash('sha256').update(b).digest('hex');
const blob = (b) => createHash('sha1').update(`blob ${b.length}\0`).update(b).digest('hex');
const rd = (p) => readFileSync(`${dir}/${p}`);
const tag = `ev-test-1-${head.slice(0, 12)}`;
const sides = {};
const assets = {};
for (const side of ['before', 'after']) {
    const frames = {};
    for (const n of readdirSync(`${dir}/${side}/frames`).sort()) frames[n] = sha(rd(`${side}/frames/${n}`));
    const files = {};
    for (const n of ['screenshot.png', 'recording.mp4', 'transcript.txt']) { files[n] = existsSync(`${dir}/${side}/${n}`) ? sha(rd(`${side}/${n}`)) : null; assets[`${side}-${n}`] = files[n]; }
    sides[side] = { recorded_at: '2026-12-07T03:00:00Z', ref: side === 'before' ? base : head, driver_blob: blob(rd('driver.sh')), exit: side === 'before' ? 1 : 0, claim: side === 'before' ? 'fails: the thing is missing' : 'holds', size: '160x45', duration_ms: 1000, sandbox: 'bwrap', toolchain: `main@${head}`, test: false, stable: { captures: 2, gap_ms: 500, byte_identical: true }, text_hashes: { 'final.txt': sha(rd(`${side}/final.txt`)), frames }, files };
}
if (existsSync(`${dir}/before-after.mp4`)) assets['before-after.mp4'] = sha(rd('before-after.mp4'));
assets['driver.sh'] = sha(rd('driver.sh'));
assets['manifest.json'] = null;
const m = { schema: 1, kind: 'himmel-pr-evidence', ticket: 'TEST-1', slug, pr: 12, base, head, host, tag, sandbox: 'bwrap', toolchain: `main@${head}`, test: false, driver: { path: 'scripts/evidence/drivers/test/1.sh', blob: blob(rd('driver.sh')), claim: 'the fixture claim' }, not_shown: ['the fixture path'], sides, assets, marker: `<!-- himmel:evidence-${head} -->` };
writeFileSync(`${dir}/manifest.json`, `${JSON.stringify(m, null, 2)}\n`);
const dg = sha(readFileSync(`${dir}/manifest.json`));
const u = (n) => `https://github.com/${host}/releases/download/${tag}/${n}`;
const body = [
    '## Evidence', '', 'The fixture claim. One driver ran on both commits in an offline sandbox.', '',
    '| Before | After |', '| --- | --- |',
    `| [${base.slice(0, 12)}](https://github.com/${slug}/commit/${base}) | [${head.slice(0, 12)}](https://github.com/${slug}/commit/${head}) |`,
    `| ![Before: claim](${u('before-screenshot.png')}) | ![After: claim](${u('after-screenshot.png')}) |`,
    `| [Before recording (MP4)](${u('before-recording.mp4')}) · [Transcript](${u('before-transcript.txt')}) | [After recording (MP4)](${u('after-recording.mp4')}) · [Transcript](${u('after-transcript.txt')}) |`,
    '', `Driver: [driver.sh](${u('driver.sh')}) · [manifest.json](${u('manifest.json')}) sha256 \`${dg}\`.`, '',
    '**Not shown:**', '- the fixture path', '', `<!-- himmel:evidence-${head} -->`, ''].join('\n');
writeFileSync(`${dir}/EVIDENCE.md`, body);
writeFileSync(`${dir}/release-notes.md`, `Evidence for ${slug}#12 at ${head.slice(0, 12)}.\n`);
JS
resync() { node "$SUITE/mk.mjs" "$1" "${2:-$SLUG}" "${3:-$HOST}" "$HEAD40" "$BASE40"; }

CLEAN="$SUITE/clean"
mk_clean() {
    local d="$1" side n
    mkdir -p "$d"
    printf '#!/usr/bin/env bash\n# evidence: the fixture claim\n# not-shown: the fixture path\n# size: 160x45\necho fixture\n' > "$d/driver.sh"
    for side in before after; do
        mkdir -p "$d/$side/frames"
        cp "$MEDIA/shot.png" "$d/$side/screenshot.png"
        cp "$MEDIA/rec.mp4" "$d/$side/recording.mp4"
        if [ "$side" = before ]; then printf 'step one done\nEVIDENCE-CLAIM fails: the thing is missing\n' > "$d/$side/transcript.txt"; else printf 'step one done\nEVIDENCE-CLAIM holds\n' > "$d/$side/transcript.txt"; fi
        for n in 00000 00001 00002 00003; do printf 'fixture label | fixture claim\nrow two text %s\nrow three text\n' "$n" > "$d/$side/frames/$n.txt"; done
        printf 'fixture label | fixture claim\nrow two text final\nrow three text\n' > "$d/$side/final.txt"
    done
    cp "$MEDIA/ba.mp4" "$d/before-after.mp4"
    resync "$d" "${2:-$SLUG}" "${3:-$HOST}"
}
mk_clean "$CLEAN"
work() { W="$SUITE/w.$1"; rm -rf "$W"; cp -R "$CLEAN" "$W"; }
KEY="sk-proj-$(rep a 20)" # gitleaks:allow
SHP="shp""at_0a1b2c3d0a1b2c3d""0a1b2c3d0a1b2c3d"
FINAL_OK="$SUITE/final-ok.md"
cp "$CLEAN/EVIDENCE.md" "$FINAL_OK"

if _part a; then

run_gate "$CLEAN"
clean_ok "baseline: a clean bundle prints EVIDENCE-GATE ok"
[ "$RC" -eq 0 ] || ffprobe -v error -show_format -show_streams -of json "$CLEAN/before/recording.mp4" | node -e 'const j = JSON.parse(require("node:fs").readFileSync(0, "utf8")); console.error("ffprobe format.tags", JSON.stringify((j.format || {}).tags || {}), "streams.tags", JSON.stringify((j.streams || []).map((s) => s.tags || {})));'
run_gate "$CLEAN" --report "$SUITE/report.json"
if [ "$RC" -eq 0 ] && node -e 'const r = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")); process.exit(r.kind === "himmel-pr-evidence-gate" && r.ok === true && r.ticket === "TEST-1" && r.pr === 12 && Array.isArray(r.findings) && r.findings.length === 0 ? 0 : 1)' "$SUITE/report.json"; then pass "--report writes the gate.json object"; else bad "--report json"; fi

work a1; printf 'x\n' > "$W/extra.txt"; run_gate "$W"; finding "(a) an unlisted file is stray-file" stray-file extra.txt
work a2; printf '{"schema":1,"kind":"himmel-pr-evidence-gate","ok":true}\n' > "$W/gate.json"; printf '{"schema":1,"kind":"himmel-pr-evidence-published"}\n' > "$W/published.json"; run_gate "$W"; clean_ok "(a) gate.json and published.json are accepted"
work a3; mkdir "$W/before/extra"; run_gate "$W"; finding "(a) an extra directory is stray-file" stray-file before/extra
work a4; ln -s driver.sh "$W/link.txt"; run_gate "$W"; finding "(a) a symlink is stray-file" stray-file link.txt

work b; printf 'ls .himmel\n' >> "$W/driver.sh"; resync "$W"; run_gate "$W"; finding "(b) a driver naming .himmel gives driver-secret-path" driver-secret-path driver.sh
work b2; printf '#!/usr/bin/env bash\necho x\n' > "$W/driver.sh"; resync "$W"; run_gate "$W"; finding "(b) a driver without headers gives driver-header" driver-header driver.sh

work c; printf 'a\0b\n' >> "$W/before/frames/00001.txt"; resync "$W"; run_gate "$W"; finding "(c) a NUL in a frame text gives nul-byte" nul-byte before/frames/00001.txt

work d; printf '/home/canaryuser/x\n' >> "$W/after/transcript.txt"; resync "$W"; run_gate "$W"; finding "(d) a home path in a transcript gives home-path" home-path after/transcript.txt # leak-allow: home-path

work e1; printf '/home/canaryuser/x | fixture claim\nrow two text\nrow three text\n' > "$W/before/final.txt"; run_gate "$W"; finding "(e) a home path on the header strip gives home-path" home-path before/final.txt:1 # leak-allow: home-path
finding "(e) the changed final.txt also gives hash-mismatch" hash-mismatch before/final.txt
work e2; printf 'fixture label | fixture claim\nrow two /home/canaryuser/x\nrow three text\n' > "$W/before/frames/00003.txt"; run_gate "$W"; finding "(e) a home path in a terminal row gives home-path" home-path before/frames/00003.txt:2 # leak-allow: home-path
finding "(e) the changed frame also gives hash-mismatch" hash-mismatch before/frames/00003.txt

work f; printf '%s\n' "$SHP" >> "$W/after/transcript.txt"; resync "$W"; run_gate "$W"; finding "(f) a gitleaks-only key gives gitleaks:shopify-access-token" gitleaks:shopify-access-token after/transcript.txt
printf '%s\n' "$SHP" > "$SUITE/shp.txt"
if node "$SCAN" "$SUITE/shp.txt" >/dev/null 2>&1; then pass "(f) secret-scan.mjs alone passes that file, so the gitleaks check is not redundant"; else bad "(f) scanner alone flags the gitleaks-only key"; fi

g_one() {
    work "g$3"; printf '%s\n' "$KEY" >> "$W/$1"; run_gate "$W"; finding "(g) a key in $1 gives provider-key" provider-key "$1"
    [ "$2" != hash ] || finding "(g) a key in $1 also gives hash-mismatch" hash-mismatch "$1"
}
g_one before/transcript.txt hash 1
g_one after/transcript.txt hash 2
g_one before/frames/00003.txt no 3
g_one after/final.txt no 4
g_one driver.sh hash 5
g_one EVIDENCE.md no 6
work g7; printf '%s\n' "$KEY" > "$W/EVIDENCE.final.md"; run_gate "$W"; finding "(g) a key in EVIDENCE.final.md inside the bundle gives provider-key" provider-key EVIDENCE.final.md
work g8; node -e 'const fs = require("node:fs"); const p = process.argv[1]; const m = JSON.parse(fs.readFileSync(p, "utf8")); m.not_shown = [process.argv[2]]; fs.writeFileSync(p, JSON.stringify(m, null, 2) + "\n");' "$W/manifest.json" "$KEY"
run_gate "$W"; finding "(g) a key in a manifest.json string gives provider-key" provider-key manifest.json
finding "(g) the changed manifest.json also gives hash-mismatch" hash-mismatch
SNAP="$SUITE/snap"
rm -rf "$SNAP"; cp -R "$CLEAN" "$SNAP"
find "$SNAP" -type d -exec chmod 0500 {} \;
find "$SNAP" -type f -exec chmod 0444 {} \;
FINAL_KEY="$SUITE/final-key.md"; FINAL_BAD="$SUITE/final-bad.md"
{ cat "$CLEAN/EVIDENCE.md"; printf '%s\n' "$KEY"; } > "$FINAL_KEY"
sed 's/sha256 `[0-9a-f]\{64\}`/sha256 `0000000000000000000000000000000000000000000000000000000000000000`/' "$CLEAN/EVIDENCE.md" > "$FINAL_BAD"
before_perm="$(stat -c '%a' "$SNAP" "$SNAP/before" "$SNAP/manifest.json" | tr '\n' ' ')" # gnu-ok: Linux-only suite
snap_list="$(find "$SNAP" -printf '%P %s %T@\n' | sort)"
run_gate "$SNAP" --final-body "$FINAL_OK" --report "$SUITE/snap-report.json"; clean_ok "(g) a 0500/0444 snapshot with a clean --final-body passes"
run_gate "$SNAP" --final-body "$FINAL_KEY"; finding "(g) a key in --final-body on a read-only snapshot gives provider-key" provider-key EVIDENCE.final.md
run_gate "$SNAP" --final-body "$FINAL_BAD"; finding "(g) a wrong manifest sha256 in --final-body gives hash-mismatch" hash-mismatch EVIDENCE.final.md
[ "$(stat -c '%a' "$SNAP" "$SNAP/before" "$SNAP/manifest.json" | tr '\n' ' ')" = "$before_perm" ] && pass "(g) the snapshot's modes are untouched" || bad "(g) snapshot modes changed" # gnu-ok: Linux-only suite
[ "$(find "$SNAP" -printf '%P %s %T@\n' | sort)" = "$snap_list" ] && pass "(g) the snapshot gained no file and no file changed" || bad "(g) snapshot written"
chmod -R u+rwX "$SNAP"

work h1; printf 'canary-operator-name\n' >> "$W/after/transcript.txt"; resync "$W"; run_gate "$W"; finding "(h) the EVIDENCE_IDENTITY_EXTRA canary gives identity" identity after/transcript.txt
work h2; printf 'by %s here\n' "$(id -un)" >> "$W/before/transcript.txt"; resync "$W"; run_gate "$W"
if [ "$RC" -eq 1 ] && grep -q '^EVIDENCE-GATE FINDING identity before/transcript.txt' <<< "$OUT"; then pass "(h) the live user name gives identity"; else bad "(h) live user name (rc=$RC)"; fi

SP160="$(rep ' ' 147)"
work i
{
    printf 'step one done\n'
    printf 'canary-operator-name |\n'
    printf 'canary-operat\n  or-name |\n'
    printf 'canary-operator -name |\n'
    printf 'mailbox @ example.com |\n'
    printf 'canary.ts .net |\n'
    printf '/hand overs/ |\n'
    printf 'mailbox@\n  example.com |\n'
    printf 'canary.ts\n  .net |\n'
    printf '/hand\n  overs/ |\n'
} > "$W/before/transcript.txt"
printf 'fixture label | fixture claim\n%scanary-operat\nor-name\n' "$SP160" > "$W/before/frames/00002.txt"
printf 'canary-operator-name | fixture claim\nrow two text\nrow three text\n' > "$W/after/final.txt"
resync "$W"; run_gate "$W"
if [ "$RC" -eq 1 ]; then
    miss=""
    for ln in 2 3 5 6 7 8 9 11 13; do grep -q "^EVIDENCE-GATE FINDING identity before/transcript.txt:$ln\$" <<< "$OUT" || miss="$miss $ln"; done
    grep -q '^EVIDENCE-GATE FINDING identity before/frames/00002.txt:2$' <<< "$OUT" || miss="$miss frame"
    grep -q '^EVIDENCE-GATE FINDING identity after/final.txt:1$' <<< "$OUT" || miss="$miss final"
    [ -z "$miss" ] && pass "(i) every identity rule is caught in each of its views through the whole gate" || bad "(i) identity matrix missed:$miss"
else
    bad "(i) identity matrix (rc=$RC)"
fi
work i2
{
    printf 'step one done\n'
    printf 'canary-operator-nam |\n'
    printf 'canary-operat\n  or-nam |\n'
    printf 'canary-operator -nam |\n'
    printf 'mailbox  example.com |\n'
    printf 'canary.ts  net |\n'
    printf '/hand overs |\n'
    printf 'mailbox\n  example.com |\n'
    printf 'canary.ts\n  net |\n'
    printf '/hand\n  overs |\n'
} > "$W/before/transcript.txt"
printf 'fixture label | fixture claim\n%scanary-operat\nor-nam\n' "$SP160" > "$W/before/frames/00002.txt"
printf 'canary-operator-nam | fixture claim\nrow two text\nrow three text\n' > "$W/after/final.txt"
resync "$W"; run_gate "$W"; clean_ok "(i) the paired clean twin bundle passes"

mk_clean "$SUITE/real" yotamleo-org/Himmel yotamleo-org/himmel-evidence
printf 'canary-operator-name\ncanary-host\nyotamleo\n' > "$SUITE/identity-j"
OUT="$(EVIDENCE_IDENTITY_EXTRA="$SUITE/identity-j" bash "$GATE" "$SUITE/real" 2>&1)"; RC=$?; clean_ok "(j) yotamleo-org/Himmel and himmel-evidence links pass with the handle in the identity list"
work j2; printf 'a yotamleo line\n' >> "$W/after/transcript.txt"; resync "$W"
OUT="$(EVIDENCE_IDENTITY_EXTRA="$SUITE/identity-j" bash "$GATE" "$W" 2>&1)"; RC=$?; finding "(j) a bare handle line gives identity" identity after/transcript.txt

printf 'canary-deny-word\n' > "$SUITE/denylist-k"
work k1; printf 'canary-deny-word\n' >> "$W/after/transcript.txt"; resync "$W"
OUT="$(HIMMEL_LEAK_DENYLIST="$SUITE/denylist-k" bash "$GATE" "$W" 2>&1)"; RC=$?; finding "(k) a denylist line gives identity" identity after/transcript.txt
work k2; printf 'mail user@example.com now\n' >> "$W/after/transcript.txt"; resync "$W"; run_gate "$W"; finding "(k) an e-mail address gives identity" identity after/transcript.txt
work k3; printf 'host canary.ts.net up\n' >> "$W/after/transcript.txt"; resync "$W"; run_gate "$W"; finding "(k) canary.ts.net gives identity" identity after/transcript.txt

work l
{
    printf 'step one done\n'
    printf '# leak-allow: home-path |\n'
    printf '# gitleaks:allow |\n'
    printf 'secret-scan:ignore |\n'
    printf 'pragma: allowlist secret |\n'
    printf '# leak - allow : x |\n'
    printf '# git leaks : allow |\n'
    printf 'secret - scan : ignore |\n'
    printf 'prag ma : allowlist secret |\n'
} > "$W/before/transcript.txt"
resync "$W"; run_gate "$W"
miss=""
for ln in 2 3 4 5 6 7 8 9; do grep -q "^EVIDENCE-GATE FINDING allow-marker before/transcript.txt:$ln\$" <<< "$OUT" || miss="$miss $ln"; done
[ -z "$miss" ] && [ "$RC" -eq 1 ] && pass "(l) all four markers give allow-marker, plain and split" || bad "(l) markers missed:$miss (rc=$RC)"

work m; printf 'nonce R-%s\n' "$(rep a 32)" >> "$W/after/transcript.txt"; resync "$W"; run_gate "$W"; finding "(m) an R-<32 hex> residue gives redact-residue" redact-residue after/transcript.txt

node -e '
const fs = require("node:fs"), z = require("node:zlib");
const b = fs.readFileSync(process.argv[1]);
const text = Buffer.from("Comment\0hi", "latin1");
const head = Buffer.alloc(8); head.writeUInt32BE(text.length, 0); head.write("tEXt", 4, "latin1");
const crc = Buffer.alloc(4); crc.writeUInt32BE(z.crc32(Buffer.concat([Buffer.from("tEXt"), text])) >>> 0, 0);
fs.writeFileSync(process.argv[2], Buffer.concat([b.subarray(0, 33), head, text, crc, b.subarray(33)]));
' "$MEDIA/shot.png" "$MEDIA/text.png" 2>/dev/null
work n1; cp "$MEDIA/text.png" "$W/after/screenshot.png"; resync "$W"; run_gate "$W"; finding "(n) a PNG with a tEXt chunk gives png-chunk" png-chunk after/screenshot.png
work n2; cp "$MEDIA/small.png" "$W/after/screenshot.png"; resync "$W"; run_gate "$W"; finding "(n) a 1280x720 PNG gives media-shape" media-shape after/screenshot.png
node -e '
const fs = require("node:fs"), z = require("node:zlib");
const b = fs.readFileSync(process.argv[1]);
fs.writeFileSync(process.argv[2], Buffer.concat([b.subarray(0, 33), b.subarray(b.length - 12)]));
const pay = Buffer.from(process.argv[4], "latin1");
const head = Buffer.alloc(8); head.writeUInt32BE(pay.length, 0); head.write("PLTE", 4, "latin1");
const crc = Buffer.alloc(4); crc.writeUInt32BE(z.crc32(Buffer.concat([Buffer.from("PLTE"), pay])) >>> 0, 0);
fs.writeFileSync(process.argv[3], Buffer.concat([b.subarray(0, 33), head, pay, crc, b.subarray(33)]));
' "$MEDIA/shot.png" "$MEDIA/noidat.png" "$MEDIA/plte.png" "$KEY" 2>/dev/null
work n3; cp "$MEDIA/noidat.png" "$W/after/screenshot.png"; resync "$W"; run_gate "$W"; finding "(n) a PNG with IHDR and IEND but no IDAT gives media-shape" media-shape after/screenshot.png
work n4; cp "$MEDIA/plte.png" "$W/after/screenshot.png"; resync "$W"; run_gate "$W"; finding "(n) a key inside a PLTE chunk of a 1920x1080 PNG gives provider-key" provider-key after/screenshot.png

work o2; ffmpeg -hide_banner -loglevel error -i "$MEDIA/rec.mp4" -c copy -bsf:v h264_mp4toannexb -f h264 -y "$MEDIA/raw.h264" 2>/dev/null; cp "$MEDIA/raw.h264" "$W/before/recording.mp4"; resync "$W"; run_gate "$W"; finding "(o) a raw .h264 stream named recording.mp4 gives media-shape" media-shape before/recording.mp4
work o1; cp "$MEDIA/tagged.mp4" "$W/after/recording.mp4"; resync "$W"; run_gate "$W"; finding "(o) an MP4 with a title tag gives media-tag" media-tag after/recording.mp4
run_gate "$CLEAN"; clean_ok "(o) the recipe MP4 passes"
work o3; cp "$MEDIA/ba-tagged.mp4" "$W/before-after.mp4"; resync "$W"; run_gate "$W"; finding "(o) a before-after.mp4 with a title tag gives media-tag" media-tag before-after.mp4
work o4; printf 'not a video\n' > "$W/before-after.mp4"; resync "$W"; run_gate "$W"; finding "(o) a before-after.mp4 that is not an MP4 gives media-shape" media-shape before-after.mp4
work o5; cp "$MEDIA/rec.mp4" "$W/before-after.mp4"; resync "$W"; run_gate "$W"; clean_ok "(o) a before-after.mp4 of any even size passes"
work o6; printf 'x' >> "$W/before-after.mp4"; run_gate "$W"; finding "(o) a changed before-after.mp4 byte gives hash-mismatch" hash-mismatch before-after.mp4
work o7; rm -f "$W/before-after.mp4"; run_gate "$W"; finding "(o) a before-after.mp4 listed in the manifest but missing gives hash-mismatch" hash-mismatch before-after.mp4
work o8; node -e 'const fs = require("node:fs"); const p = process.argv[1]; const m = JSON.parse(fs.readFileSync(p, "utf8")); delete m.assets["before-after.mp4"]; fs.writeFileSync(p, JSON.stringify(m, null, 2) + "\n");' "$W/manifest.json"; run_gate "$W"; finding "(o) a before-after.mp4 the manifest does not list gives hash-mismatch" hash-mismatch before-after.mp4

work p1; printf 'x' >> "$W/before/screenshot.png"; run_gate "$W"; finding "(p) one changed byte in an asset gives hash-mismatch" hash-mismatch before/screenshot.png
work p2; printf '# one more\n' >> "$W/driver.sh"; run_gate "$W"; finding "(p) a changed driver.sh gives hash-mismatch" hash-mismatch driver.sh
for side in before after; do
    work "p3$side"
    node -e 'const fs = require("node:fs"); const p = process.argv[1]; const m = JSON.parse(fs.readFileSync(p, "utf8")); m.sides[process.argv[2]].driver_blob = "0".repeat(40); fs.writeFileSync(p, JSON.stringify(m, null, 2) + "\n");' "$W/manifest.json" "$side"
    run_gate "$W"; finding "(p) a changed $side driver_blob gives hash-mismatch" hash-mismatch driver.sh
done
work p4; printf 'fixture label | fixture claim\nextra row\nrow three text\n' > "$W/before/frames/00009.txt"; run_gate "$W"; finding "(p) an added frame gives hash-mismatch" hash-mismatch before/frames/00009.txt
work p5; rm "$W/after/frames/00001.txt"; run_gate "$W"; finding "(p) a removed frame gives hash-mismatch" hash-mismatch after/frames/00001.txt
work p6; printf 'fixture label | fixture claim\nrow two other\nrow three text\n' > "$W/after/final.txt"; run_gate "$W"; finding "(p) a changed final.txt gives hash-mismatch" hash-mismatch after/final.txt
work p7; node -e 'const fs = require("node:fs"); const p = process.argv[1]; const m = JSON.parse(fs.readFileSync(p, "utf8")); m.pr = 13; fs.writeFileSync(p, JSON.stringify(m, null, 2) + "\n");' "$W/manifest.json"; run_gate "$W"; finding "(p) a manifest.json that differs from the quoted sha256 gives hash-mismatch" hash-mismatch EVIDENCE.md

work r; printf '%s\ncanary-operator-name\n/home/canaryuser/x\n%s\n' "$KEY" "$SHP" >> "$W/after/transcript.txt"; resync "$W"; run_gate "$W" # leak-allow: home-path
if [ "$RC" -eq 1 ] && ! grep -qF -e "$KEY" -e "canary-operator-name" -e "canaryuser" -e "$SHP" <<< "$OUT"; then pass "(r) the output names classes and files, never a planted value"; else bad "(r) canary in output or no finding"; fi

work s1; printf '%s\n' "$KEY" > "$W/before/frames/00001.txt"$'\nd\tbefore'; run_gate "$W"; finding "(s) a file name with a newline and a tab gives stray-file, never ok" stray-file '<unsafe-name>'
work s2; printf '%s\n' "$KEY" > "$W/after/final.txt"$'\t'; run_gate "$W"; finding "(s) a file name ending in a tab gives stray-file, never ok" stray-file '<unsafe-name>'
fi

if _part b; then
work t1; ln -s "$SUITE/outside.json" "$W/gate.json"; run_gate "$W" --report "$W/gate.json"
if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED report-unwritable" <<< "$OUT" && [ ! -e "$SUITE/outside.json" ]; then pass "(t) a gate.json symlink in the bundle is refused and its target is not written"; else bad "(t) gate.json symlink (rc=$RC)"; fi
work t2; before_sum="$(cksum < "$W/driver.sh")"; ln -s "$W/driver.sh" "$SUITE/report-link.json"; run_gate "$W" --report "$SUITE/report-link.json"
if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED report-unwritable" <<< "$OUT" && [ "$(cksum < "$W/driver.sh")" = "$before_sum" ]; then pass "(t) a --report symlink to driver.sh is refused and driver.sh is untouched"; else bad "(t) report symlink to driver.sh (rc=$RC)"; fi
work t3; before_sum="$(cksum < "$W/driver.sh")"; run_gate "$W" --report "$W/driver.sh"
if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED report-unwritable" <<< "$OUT" && [ "$(cksum < "$W/driver.sh")" = "$before_sum" ]; then pass "(t) --report naming a bundle input other than gate.json is refused"; else bad "(t) report into the bundle (rc=$RC)"; fi
work t4; before_sum="$(cksum < "$W/driver.sh")"; ln "$W/driver.sh" "$SUITE/report-hard.json"; run_gate "$W" --report "$SUITE/report-hard.json"
if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED report-unwritable" <<< "$OUT" && [ "$(cksum < "$W/driver.sh")" = "$before_sum" ]; then pass "(t) a --report hardlink to driver.sh is refused and driver.sh is untouched"; else bad "(t) report hardlink to driver.sh (rc=$RC)"; fi
rm -f "$SUITE/report-hard.json"
work t5; before_sum="$(cksum < "$W/driver.sh")"; ln "$W/driver.sh" "$W/gate.json"; run_gate "$W" --report "$W/gate.json"
if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED report-unwritable" <<< "$OUT" && [ "$(cksum < "$W/driver.sh")" = "$before_sum" ]; then pass "(t) a bundle gate.json hardlinked to driver.sh is refused and driver.sh is untouched"; else bad "(t) gate.json hardlink to driver.sh (rc=$RC)"; fi
work t6; printf 'stale stale stale stale stale stale stale stale stale stale\n' > "$W/gate.json"; run_gate "$W" --report "$W/gate.json"
if [ "$RC" -eq 0 ] && node -e 'const r = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")); process.exit(r.kind === "himmel-pr-evidence-gate" && r.ok === true ? 0 : 1)' "$W/gate.json"; then pass "(t) an existing single-link gate.json is rewritten"; else bad "(t) rewrite of gate.json (rc=$RC)"; fi

work v1; : > "$W/$KEY"; run_gate "$W" --report "$SUITE/v1-report.json"
if [ "$RC" -eq 1 ] && grep -q '^EVIDENCE-GATE FINDING stray-file <unsafe-name>$' <<< "$OUT" && ! grep -qF -e "$KEY" <<< "$OUT" && ! grep -qF -e "$KEY" "$SUITE/v1-report.json"; then pass "(v) a key-shaped stray file name is redacted in the output and the report"; else bad "(v) key-shaped file name echoed (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
work v2; : > "$W/extra-notes.txt"; run_gate "$W"; finding "(v) an ordinary stray file name is still echoed" stray-file extra-notes.txt
work v3; node -e 'const fs = require("node:fs"); const p = process.argv[1]; const m = JSON.parse(fs.readFileSync(p, "utf8")); m.sides.before.text_hashes.frames[process.argv[2]] = "0".repeat(64); fs.writeFileSync(p, JSON.stringify(m, null, 2) + "\n");' "$W/manifest.json" "$KEY"
run_gate "$W"
if [ "$RC" -eq 1 ] && grep -q '^EVIDENCE-GATE FINDING hash-mismatch <unsafe-name>$' <<< "$OUT" && ! grep -qF -e "$KEY" <<< "$OUT"; then pass "(v) a key-shaped manifest frame name is redacted in the hash-mismatch finding"; else bad "(v) key-shaped frame name echoed (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi

run_gate_t() { OUT="$(timeout -k 2 20 bash "$GATE" "$@" 2>&1)"; RC=$?; } # gnu-ok: Linux-only suite
work w1; rm "$W/after/final.txt"; mkfifo "$W/after/final.txt"; run_gate_t "$W"
if [ "$RC" -eq 1 ] && grep -q '^EVIDENCE-GATE FINDING stray-file after/final.txt$' <<< "$OUT"; then pass "(w) a FIFO named after/final.txt fails closed without hanging"; else bad "(w) FIFO final.txt (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
work w2; rm "$W/before/frames/00001.txt"; mkfifo "$W/before/frames/00001.txt"; run_gate_t "$W"
if [ "$RC" -eq 1 ] && grep -q '^EVIDENCE-GATE FINDING stray-file before/frames/00001.txt$' <<< "$OUT"; then pass "(w) a FIFO frame text fails closed without hanging"; else bad "(w) FIFO frame (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
work w3; rm "$W/manifest.json"; mkfifo "$W/manifest.json"; run_gate_t "$W" --report "$SUITE/w3-report.json"
if [ "$RC" -eq 1 ] && grep -q '^EVIDENCE-GATE FINDING hash-mismatch manifest.json$' <<< "$OUT"; then pass "(w) a FIFO manifest.json fails closed with --report without hanging"; else bad "(w) FIFO manifest (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
work w4; rm "$W/EVIDENCE.md"; mkfifo "$W/EVIDENCE.md"; run_gate_t "$W"
if [ "$RC" -eq 1 ] && grep -q '^EVIDENCE-GATE FINDING hash-mismatch EVIDENCE.md$' <<< "$OUT"; then pass "(w) a FIFO EVIDENCE.md fails closed without hanging"; else bad "(w) FIFO EVIDENCE.md (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi

node -e '
const fs = require("node:fs"), z = require("node:zlib"), c = require("node:crypto");
const chunk = (t, d) => { const h = Buffer.alloc(8); h.writeUInt32BE(d.length, 0); h.write(t, 4, "latin1"); const k = Buffer.alloc(4); k.writeUInt32BE(z.crc32(Buffer.concat([Buffer.from(t), d])) >>> 0, 0); return Buffer.concat([h, d, k]); };
const sig = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(1920, 0); ihdr.writeUInt32BE(1080, 4); ihdr[8] = 8;
const raw = Buffer.alloc(1080 * 1921);
for (let y = 0; y < 1080; y++) c.randomFillSync(raw, y * 1921 + 1, 1920);
fs.writeFileSync(process.argv[1], Buffer.concat([sig, chunk("IHDR", ihdr), chunk("IDAT", z.deflateSync(raw)), chunk("IEND", Buffer.alloc(0))]));
fs.writeFileSync(process.argv[2], Buffer.concat([sig, chunk("IHDR", ihdr), chunk("IDAT", z.deflateSync(Buffer.from(process.argv[3]), { level: 0 })), chunk("IEND", Buffer.alloc(0))]));
fs.writeFileSync(process.argv[4], Buffer.concat([sig, chunk("IHDR", ihdr), chunk("IDAT", z.deflateSync(Buffer.from(process.argv[3].slice(0, 14) + "\n" + process.argv[3].slice(14)), { level: 0 })), chunk("IEND", Buffer.alloc(0))]));
' "$MEDIA/noise.png" "$MEDIA/idat-key.png" "$KEY" "$MEDIA/idat-split.png" 2>/dev/null
[ -s "$MEDIA/noise.png" ] && [ -s "$MEDIA/idat-key.png" ] && [ -s "$MEDIA/idat-split.png" ] || { echo "FAIL - could not generate the noise and IDAT-key PNG fixtures" >&2; exit 1; }
work n5
if cp "$MEDIA/noise.png" "$W/after/screenshot.png" && resync "$W"; then run_gate "$W"; clean_ok "(n) a pure random-noise 1920x1080 PNG passes"; else bad "(n) noise PNG fixture setup failed"; fi
work n6
if cp "$MEDIA/idat-key.png" "$W/after/screenshot.png" && resync "$W"; then run_gate "$W"; finding "(n) a key stored uncompressed in an IDAT chunk gives provider-key" provider-key after/screenshot.png; else bad "(n) IDAT key PNG fixture setup failed"; fi
work n7
if cp "$MEDIA/idat-split.png" "$W/after/screenshot.png" && resync "$W"; then run_gate "$W"; finding "(n) a key split by a line break into two 14-character runs in IDAT gives provider-key" provider-key after/screenshot.png; else bad "(n) IDAT split key PNG fixture setup failed"; fi

GLS="$SUITE/gl-shim"
mkdir -p "$GLS"
cat > "$GLS/gitleaks" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GL_LOG"
rep="" src="" prev=""
for a in "$@"; do
    case "$prev" in -r) rep="$a" ;; --source) src="$a" ;; esac
    prev="$a"
done
if [ "$GL_MODE" = keep ]; then
    "$REAL_GL" "$@" > "$GL_KEEP/out" 2> "$GL_KEEP/err"; rc=$?
    cp "$rep" "$GL_KEEP/report"
    cat "$GL_KEEP/out"; cat "$GL_KEEP/err" >&2
    exit "$rc"
fi
[ -d "$src" ] || exec "$REAL_GL" "$@"
n="$(find "$src" -type f ! -name '*.png' -exec cat {} + | wc -c)"
entry="[{\"RuleID\":\"made-up\",\"File\":\"$src/b/driver.sh\"}]"
rc=0 body='[]'
case "$GL_MODE" in
    exit3) rc=3 ;;
    empty1) rc=1 ;;
    unlisted) rc=1 body="[{\"RuleID\":\"made-up\",\"File\":\"$src/b/nope.txt\"}]" ;;
    norule) rc=1 body="[{\"File\":\"$src/b/driver.sh\"}]" ;;
    entry0) body="$entry" ;;
    cut) body="${entry%\}]}" ;;
    noreport) body="" ;;
    short) n=$((n - 1)) ;;
    noline) n="" ;;
esac
[ -z "$body" ] || printf '%s\n' "$body" > "$rep"
[ -z "$n" ] || printf 'INF scanned ~%s bytes (made up) in 1ms\n' "$n" >&2
exit "$rc"
SH
chmod +x "$GLS/gitleaks"
REAL_GL="$(command -v gitleaks)"
GL_KEEP="$SUITE/gl-keep"
shim_gate() {
    mkdir -p "$GL_KEEP"; rm -f "${GL_KEEP:?}"/*; : > "$SUITE/gl.log"
    OUT="$(PATH="$GLS:$PATH" REAL_GL="$REAL_GL" GL_MODE="$1" GL_LOG="$SUITE/gl.log" GL_KEEP="$GL_KEEP" bash "$GATE" "$2" 2>&1)"; RC=$?
}
gl_lines() { grep '^EVIDENCE-GATE FINDING gitleaks:' <<< "$OUT"; }
gl_only() {
    if [ "$RC" -eq 1 ] && [ "$(gl_lines)" = "EVIDENCE-GATE FINDING gitleaks:shopify-access-token $2" ]; then pass "$1"; else bad "$1 (rc=$RC; got: $(printf '%s' "$OUT" | head -6 | tr '\n' '|'))"; fi
}
gl_none() {
    if [ "$RC" -eq 1 ] && [ -z "$(gl_lines)" ] && grep -q "^EVIDENCE-GATE FINDING $2 $3" <<< "$OUT"; then pass "$1"; else bad "$1 (rc=$RC; got: $(printf '%s' "$OUT" | head -6 | tr '\n' '|'))"; fi
}
gl_refused() {
    if [ "$RC" -eq 2 ] && [ "$OUT" = "EVIDENCE-REFUSED $2" ]; then pass "$1"; else bad "$1 (rc=$RC; got: $(printf '%s' "$OUT" | head -6 | tr '\n' '|'))"; fi
}

shim_gate keep "$CLEAN"
if [ "$RC" -eq 0 ] && [ "$(grep -c . "$SUITE/gl.log")" -eq 1 ]; then pass "(x) a bundle of several files starts the scanner once"; else bad "(x) scanner starts (rc=$RC, starts=$(grep -c . "$SUITE/gl.log"))"; fi

work x1; printf '# %s\n' "$SHP" >> "$W/driver.sh"; resync "$W"; run_gate "$W"; gl_only "(x) a secret in a driver file is found in that file" driver.sh
work x2; sed "s/the fixture path/$SHP/" "$CLEAN/manifest.json" > "$W/manifest.json"; run_gate "$W"; gl_only "(x) a secret in a manifest file is found in that file" manifest.json
work x3; printf '%s\n' "$SHP" >> "$W/EVIDENCE.md"; run_gate "$W"; gl_only "(x) a secret in an EVIDENCE.md file is found in that file" EVIDENCE.md
FINAL_SHP="$SUITE/final-shp.md"
{ cat "$CLEAN/EVIDENCE.md"; printf '%s\n' "$SHP"; } > "$FINAL_SHP"
work x4; cp "$FINAL_SHP" "$W/EVIDENCE.final.md"; run_gate "$W" --final-body "$FINAL_OK"; gl_only "(x) a secret in a bundle final body file is found in that file" EVIDENCE.final.md
work x5; cp "$W/EVIDENCE.md" "$W/EVIDENCE.final.md"; run_gate "$W" --final-body "$FINAL_SHP"; gl_only "(x) a secret in a --final-body file is found in that file" EVIDENCE.final.md
work x6; printf '%s\n' "$SHP" >> "$W/before/transcript.txt"; resync "$W"; run_gate "$W"; gl_only "(x) a secret in a transcript file is found in that file" before/transcript.txt
work x7; printf '%s\n' "$SHP" >> "$W/after/final.txt"; resync "$W"; run_gate "$W"; gl_only "(x) a secret in a final text file is found in that file" after/final.txt
work x8; printf '%s\n' "$SHP" >> "$W/before/frames/00002.txt"; resync "$W"; run_gate "$W"; gl_only "(x) a secret in a frame file is found in that file" before/frames/00002.txt
work x9; ffmpeg -hide_banner -loglevel error -i "$MEDIA/rec.mp4" -c copy -metadata "title=$SHP" -y "$W/after/recording.mp4"; resync "$W"; run_gate "$W"; gl_only "(x) a secret in a video's ffprobe text file is found in that file" after/recording.mp4
work x10; { for _ in $(seq 1 9000); do printf 'step one done\n'; done; printf '%s\n' "$SHP"; } > "$W/after/transcript.txt"; resync "$W"; run_gate "$W"; gl_only "(x) a secret in a text over 100 kB file is found in that file" after/transcript.txt

node -e '
const fs = require("node:fs"), z = require("node:zlib");
const b = fs.readFileSync(process.argv[1]);
const pay = Buffer.from(process.argv[3], "latin1");
const head = Buffer.alloc(8); head.writeUInt32BE(pay.length, 0); head.write("PLTE", 4, "latin1");
const crc = Buffer.alloc(4); crc.writeUInt32BE(z.crc32(Buffer.concat([Buffer.from("PLTE"), pay])) >>> 0, 0);
fs.writeFileSync(process.argv[2], Buffer.concat([b.subarray(0, 33), head, pay, crc, b.subarray(33)]));
' "$MEDIA/shot.png" "$MEDIA/shp.png" "$SHP"
work x11
if grep -qaF -e "$SHP" "$MEDIA/shp.png" && cp "$MEDIA/shp.png" "$W/after/screenshot.png" && resync "$W"; then run_gate "$W"; gl_none "(x) a secret in a picture gives no gitleaks finding, as before" high-entropy after/screenshot.png; else bad "(x) picture fixture setup failed"; fi
work x12; printf '%s\n' "$SHP" > "$W/extra.txt"; run_gate "$W"; gl_none "(x) a stray file with a secret gives stray-file only" stray-file extra.txt
work x13; printf 'a\0b\n%s\n' "$SHP" >> "$W/before/frames/00001.txt"; resync "$W"; run_gate "$W"; gl_none "(x) a frame with a NUL byte and a secret gives no scanner finding" nul-byte before/frames/00001.txt

shim_gate exit3 "$CLEAN"; gl_refused "(y) a scanner exit of 3 refuses" "tool-missing gitleaks"
shim_gate empty1 "$CLEAN"; gl_refused "(y) exit 1 with an empty report refuses" scanner-error
shim_gate unlisted "$CLEAN"; gl_refused "(y) exit 1 with an entry for an unlisted path refuses" scanner-error
shim_gate norule "$CLEAN"; gl_refused "(y) exit 1 with an entry without a rule refuses" scanner-error
shim_gate entry0 "$CLEAN"; gl_refused "(y) exit 0 with an entry refuses" scanner-error
shim_gate cut "$CLEAN"; gl_refused "(y) a report cut off in the middle refuses" scanner-error
shim_gate noreport "$CLEAN"; gl_refused "(y) no report refuses" scanner-error

work z; printf '%s\n' "$SHP" >> "$W/before/transcript.txt"; resync "$W"
shim_gate short "$W"; gl_only "(z) a byte number one too small scans file by file and finds the secret" before/transcript.txt
shim_gate noline "$W"; gl_only "(z) no byte line scans file by file and finds the secret" before/transcript.txt
shim_gate keep "$W"
if [ "$RC" -eq 1 ] && [ -s "$GL_KEEP/report" ] && grep -q shopify-access-token "$GL_KEEP/report" && ! grep -qF -e "$SHP" "$GL_KEEP/out" "$GL_KEEP/err" "$GL_KEEP/report" && ! grep -qF -e "$SHP" <<< "$OUT" && grep -q -- '--redact' "$SUITE/gl.log" && ! grep -q -- '--log-level' "$SUITE/gl.log"; then pass "(z) the matched text never leaves the scanner"; else bad "(z) matched text or scanner arguments (rc=$RC)"; fi

SHIM="$SUITE/shim"
mkdir -p "$SHIM"
cat > "$SHIM/node" <<'SH'
#!/usr/bin/env bash
if [ "${SHIM_SUB:-}" = scan ]; then case "${1:-}" in *secret-scan.mjs) exit 1 ;; esac; fi
if [ -n "${SHIM_SUB:-}" ] && [ "${2:-}" = "$SHIM_SUB" ]; then exit 3; fi
exec "$REAL_NODE" "$@"
SH
chmod +x "$SHIM/node"
REAL_NODE="$(command -v node)"
for sub in meta shape redact scan; do
    OUT="$(PATH="$SHIM:$PATH" REAL_NODE="$REAL_NODE" SHIM_SUB="$sub" bash "$GATE" "$CLEAN" 2>&1)"; RC=$?
    if [ "$RC" -eq 2 ] && grep -q "EVIDENCE-REFUSED scanner-error" <<< "$OUT"; then pass "(u) a failing $sub step refuses scanner-error"; else bad "(u) failing $sub step (rc=$RC; got: $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"; fi
done
fi

leftover="$(find "$SUITE" "$EVIDENCE_RUN_DIR" -maxdepth 1 -name 'evidence-gate.*' 2>/dev/null)"
[ -z "$leftover" ] && pass "gate.sh removed its scratch dir, read-only modes included" || bad "gate scratch survives"
else
    skip "rows (a)-(p) and (r): media or scanner tool missing"
fi

sentinel_want="$(date -d '2020-01-02 03:04:00' +%s)" # gnu-ok: Linux-only suite
[ "$(stat -c %Y "$HOME/himmel_tmp/evidence/.sentinel")" = "$sentinel_want" ] && [ "$(stat -c %Y "$HOME/himmel_tmp/evidence")" = "$sentinel_want" ] && pass "fixture sentinel mtime is intact" || bad "fixture sentinel mtime changed"
[ ! -e "$HOME/.himmel/state/evidence" ] && pass "no state dir was created" || bad "state dir created"
left="$(find "$EVIDENCE_RUN_DIR" "$HOME/himmel_tmp" -maxdepth 2 -name 'himmel-evidence.*' 2>/dev/null)"
[ -z "$left" ] && pass "no himmel-evidence.* dir survives in the fixture roots" || bad "fixture run dirs survive"
now_runs=""
[ -d "$tmp_home_dir" ] && now_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
new_runs="$(printf '%s\n' "$now_runs" | grep -vxF -f <(printf '%s\n' "$baseline_runs" "") || true)"
[ -z "$new_runs" ] && pass "this suite left no new himmel-evidence.* dir under the real temp root" || bad "new himmel-evidence.* dirs survive"
if ! _part a; then :
elif git -C "$ROOT" rev-parse -q --verify origin/main >/dev/null 2>&1; then
    bash "$ROOT/scripts/lint/check-no-tmp-literal.sh" --range origin/main >/dev/null 2>&1 && pass "check-no-tmp-literal passes against origin/main" || bad "check-no-tmp-literal failed"
else
    skip "check-no-tmp-literal (no origin/main ref)"
fi

printf '%s passed, %s failed, %s skipped\n' "$P" "$FAILN" "$SKIPN"
[ "$FAILN" -eq 0 ]
