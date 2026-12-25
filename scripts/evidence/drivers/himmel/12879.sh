#!/usr/bin/env bash
# evidence: the evidence composer joins a Before and an After recording into one labelled side-by-side MP4, and holds the shorter clip on its last frame so both sides stay visible to the end.
# not-shown: the real GitHub upload through gh --attach and the player GitHub draws in a comment (test-publish.sh covers the inline URL and its fallback against the gh fixture), a real terminal recording, and macOS
# mutate: scripts/evidence/compose.mjs::'[l][r]hstack=inputs=2,format=yuv420p',
set -u

compose="$PWD/scripts/evidence/compose.mjs"
[ -f "$compose" ] || { echo "setup: $compose is absent"; exit 2; }
for t in node ffmpeg ffprobe; do
    command -v "$t" >/dev/null 2>&1 || { echo "setup: no $t"; exit 2; }
done

w="$(mktemp -d "${TMPDIR:?}/ev-12879.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

clip() { ffmpeg -v error -y -f lavfi -i "color=c=$1:s=1920x1080:d=$2:r=8" -c:v libx264 -pix_fmt yuv420p "$3"; }
if ! clip red 3 "$w/before.mp4" || ! clip blue 0.5 "$w/a1.mp4" || ! clip green 0.5 "$w/a2.mp4" || ! ffmpeg -v error -y -i "$w/a1.mp4" -i "$w/a2.mp4" -filter_complex "[0:v][1:v]concat=n=2:v=1[v]" -map "[v]" -c:v libx264 -pix_fmt yuv420p "$w/after.mp4"; then echo "setup: could not make the two clips"; exit 2; fi
echo "1. two recordings: Before is 3 s of red, After is 0.5 s of blue then 0.5 s of green, both 1920x1080"

echo "2. build the side-by-side video with compose.mjs"
out="$(EVIDENCE_COMPOSE_AS_LIBRARY=1 D_COMPOSE="$compose" D_B="$w/before.mp4" D_A="$w/after.mp4" D_O="$w/ba.mp4" node --input-type=module -e '
const e = process.env;
const m = await import(e.D_COMPOSE);
if (typeof m.sideBySide !== "function") { console.log("compose.mjs has no side-by-side builder"); process.exit(3); }
try { m.sideBySide(e.D_B, e.D_A, e.D_O); } catch (x) { console.log(String(x.message || x)); process.exit(4); }
' 2>&1)"
rc=$?
if [ "$rc" -ne 0 ] || [ ! -s "$w/ba.mp4" ]; then
    echo "   exit code $rc: ${out:-no message}"
    echo "EVIDENCE-CLAIM fails: compose.mjs cannot build a side-by-side video"
    exit 1
fi

probe() { ffprobe -v error -select_streams v:0 -show_entries "$1" -of default=nw=1:nk=1 "$w/ba.mp4"; }
codec="$(probe stream=codec_name)"; width="$(probe stream=width)"; height="$(probe stream=height)"; dur="$(probe format=duration)"
echo "3. the video is $codec ${width}x${height} and runs ${dur%???} s"
if [ "$codec" != h264 ] || [ "$width" != 2560 ] || [ "$height" != 768 ]; then
    echo "EVIDENCE-CLAIM fails: the video is not one h264 frame holding two 1280-wide halves under a label bar"
    exit 1
fi
if ! awk -v d="$dur" 'BEGIN { exit (d >= 2.9) ? 0 : 1 }'; then
    echo "EVIDENCE-CLAIM fails: the video is shorter than the longer recording"
    exit 1
fi

px() { ffmpeg -v error -nostdin -sseof -0.2 -i "$w/ba.mp4" -frames:v 1 -vf "format=rgb24,crop=1:1:$1:$2" -f rawvideo - | od -An -tu1 | tr -s ' ' | sed 's/^ //'; }
left="$(px 640 400)"; right="$(px 1920 400)"
echo "4. in the last 0.2 s, the Before half is rgb $left and the After half, which ended 2 s earlier and went blue then green, is rgb $right"
read -r lr lg _ <<<"$left"
read -r rr rg _ <<<"$right"
if [ "${lr:-0}" -lt 200 ] || [ "${lg:-255}" -gt 60 ]; then
    echo "EVIDENCE-CLAIM fails: the Before half is not red at the end"
    exit 1
fi
if [ "${rg:-0}" -lt 100 ] || [ "${rr:-255}" -gt 60 ]; then
    echo "EVIDENCE-CLAIM fails: the shorter After clip is not held on its last frame"
    exit 1
fi

peak() { ffmpeg -v error -nostdin -i "$w/ba.mp4" -frames:v 1 -vf "crop=1280:48:$1:0,signalstats,metadata=print:file=-" -f null - | sed -n 's/^lavfi.signalstats.YMAX=//p' | head -1; }
bp="$(peak 0)"; ap="$(peak 1280)"
echo "5. the label bar above each half holds bright text (peak luma Before $bp, After $ap)"
if [ "${bp:-0}" -lt 200 ] || [ "${ap:-0}" -lt 200 ]; then
    echo "EVIDENCE-CLAIM fails: a half has no BEFORE or AFTER label"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0
