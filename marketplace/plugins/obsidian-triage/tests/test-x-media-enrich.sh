#!/usr/bin/env bash
# Tests for x-media-fetch.py. Hermetic: NO live network, NO ffmpeg/whisper.
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_DIR="$(cd "$SCRIPT_DIR/../tools" && pwd)"
TOOL="$TOOLS_DIR/x-media-fetch.py"

pass=0; fail=0
assert() {
  local desc="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then echo "  PASS  $desc"; pass=$((pass+1));
  else echo "  FAIL  $desc"; echo "         expected: $expected"; echo "         actual:   $actual"; fail=$((fail+1)); fi
}

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export LUNA_STATE_DIR="$tmp/luna-state"
mkdir -p "$tmp/bin"

cat > "$tmp/bin/uv" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *transcribe.py*)
    if [ -n "${X_TEST_NO_AUDIO:-}" ]; then exit 0; fi
    if [ -n "${X_TEST_WHISPER_FAIL:-}" ]; then
      [ -n "${X_TEST_HOLD_SNAP:-}" ] && [ -n "${X_TEST_HOLD_PATH:-}" ] && cp "$X_TEST_HOLD_PATH" "$X_TEST_HOLD_SNAP" 2>/dev/null || true
      exit 1
    fi
    [ -n "${X_TRANSCRIBE_META_FILE:-}" ] && [ -n "${X_TEST_WHISPER_END:-}" ] && echo "$X_TEST_WHISPER_END" > "$X_TRANSCRIBE_META_FILE"
    exec echo "THIS IS THE FIXED TRANSCRIPT" ;;
  *)
    while [ $# -gt 0 ] && [ "$1" != "python" ]; do shift; done
    [ $# -gt 0 ] || { echo "uv-stub: no python token in: $*" >&2; exit 9; }
    shift
    exec python "$@" ;;
esac
STUB
chmod +x "$tmp/bin/uv"
cat > "$tmp/bin/uv.bat" <<'STUB'
@echo off
setlocal enabledelayedexpansion
echo %*| findstr /C:"transcribe.py" >nul
if not errorlevel 1 (
  if defined X_TEST_NO_AUDIO ( exit /b 0 )
  if defined X_TEST_WHISPER_FAIL (
    if defined X_TEST_HOLD_SNAP if defined X_TEST_HOLD_PATH copy /y "%X_TEST_HOLD_PATH%" "%X_TEST_HOLD_SNAP%" >nul 2>&1
    exit /b 1
  )
  echo THIS IS THE FIXED TRANSCRIPT
  exit /b 0
)
set "found="
:shift_loop
if "%~1"=="" goto no_python
if /I "%~1"=="python" ( set "found=1" & shift & goto build_args )
shift
goto shift_loop
:build_args
set "args="
:build_loop
if "%~1"=="" goto exec_py
set "args=!args! %1"
shift
goto build_loop
:exec_py
python!args!
exit /b !errorlevel!
:no_python
echo uv-stub: no python token in args 1>&2
exit /b 9
STUB

export PATH="$tmp/bin:$PATH"

run_tool() { PYTHONUTF8=1 uv run --python 3.12 python "$TOOL" "$@"; }

cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *"0:a:0"*)
    [ -n "${X_TEST_AUDIO_PROBE_LOG:-}" ] && echo "$*" >> "$X_TEST_AUDIO_PROBE_LOG"
    if [ -n "${X_TEST_NO_AUDIO:-}" ]; then
      echo "Stream map 0:a:0 matches no streams." >&2
      exit 1
    fi
    exit 0 ;;
esac
for last in "$@"; do :; done
: > "$last"
exit 0
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 (
  if defined X_TEST_AUDIO_PROBE_LOG echo %*>>"%X_TEST_AUDIO_PROBE_LOG%"
  REM exit /b 1 inside a parenthesized block returns 0 to the parent on some
  REM cmd.exe builds; `exit 1` (full cmd exit) propagates the non-zero code the
  REM tool's _has_audio_stream needs to take the soundless screenshot path.
  if defined X_TEST_NO_AUDIO ( echo Stream map 0:a:0 matches no streams. 1>&2 & exit 1 )
  exit /b 0
)
:findlast
if not "%~2"=="" ( shift & goto findlast )
type nul > "%~1"
exit /b 0
STUB

cat > "$tmp/bin/yt-dlp" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "${X_TEST_YT_LOG:-/dev/null}"
out=""; auto=""
while [ $# -gt 0 ]; do
  case "$1" in -o) shift; out="$1" ;; --write-auto-subs) auto=1 ;; esac
  shift
done
case "${X_TEST_YT_MODE:-none}" in
  subs|short)
    [ -n "${X_TEST_YT_AUTO_ONLY:-}" ] && [ -z "$auto" ] && exit 0
    d="$(dirname "$out")"; mkdir -p "$d"
    cp "$X_TEST_VTT" "$d/999.en.vtt"
    echo "${X_TEST_YT_DURATION:-40}" ;;
esac
exit 0
STUB
chmod +x "$tmp/bin/yt-dlp"
cat > "$tmp/bin/fxt-stub" <<'STUB'
#!/usr/bin/env bash
echo x >> "${X_TEST_FXT_COUNT:-/dev/null}"
cat "${X_TEST_FXT_JSON:-/dev/null}"
STUB
chmod +x "$tmp/bin/fxt-stub"
export X_MEDIA_FXT_CMD="$tmp/bin/fxt-stub"
export X_TEST_VTT="$SCRIPT_DIR/fixtures/x-subs/sample.en.vtt"

export ADAPTER_STAGE="$tmp/stage"; mkdir -p "$ADAPTER_STAGE"
cat > "$tmp/x-adapter.py" <<'PY'
import json, os, re, sys
stage, sid = sys.argv[1], sys.argv[2]
key = lambda n: [int(t) if t.isdigit() else t.lower() for t in re.split(r"(\d+)", n)]
items = []
for n in sorted(os.listdir(stage), key=key):
    ext = os.path.splitext(n)[1].lower()
    if ext in (".jpg", ".jpeg", ".png", ".webp", ".mp4", ".webm"):
        kind = "video" if ext in (".mp4", ".webm") else "image"
        host = "video.twimg.com" if kind == "video" else "pbs.twimg.com"
        items.append({"kind": kind, "url": f"https://{host}/v/{sid}/{n}"})
if items:
    print(json.dumps({"status": "ok", "items": items}))
else:
    print(json.dumps({"status": "no_media", "detail": "stub"}))
    sys.exit(4)
PY
cat > "$tmp/x-adapter" <<'STUB'
#!/usr/bin/env bash
shift
url=""; sid=""
while [ $# -gt 0 ]; do case "$1" in --url) shift; url="$1" ;; --status-id) shift; sid="$1" ;; esac; shift; done
stage="$ADAPTER_STAGE/$sid"; rm -rf "$stage"; mkdir -p "$stage"
err="$(gallery-dl -D "$stage" "$url" 2>&1 >/dev/null)"; rc=$?
if [ $rc -ne 0 ]; then
  case "$err" in
    *404*) echo '{"status": "removed", "detail": "stub"}'; exit 5 ;;
    *login*) echo '{"status": "login_wall", "detail": "stub"}'; exit 4 ;;
    *) echo '{"status": "error", "detail": "stub"}'; exit 1 ;;
  esac
fi
exec python3 "$ADAPTER_PY" "$stage" "$sid"
STUB
chmod +x "$tmp/x-adapter"
export ADAPTER_PY="$tmp/x-adapter.py" X_SCRAPLING_PYTHON="$tmp/x-adapter"
cat > "$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) shift; out="$1" ;;
    https://*) cp "$ADAPTER_STAGE/${1#*/v/}" "$out" ;;
  esac
  shift
done
exit 0
STUB
chmod +x "$tmp/bin/curl"

# shellcheck disable=SC2016
emit_gallery_dl() {
  {
    echo '#!/usr/bin/env bash'
    echo 'dest=""'
    echo 'while [ $# -gt 0 ]; do case "$1" in -D) shift; dest="$1" ;; esac; shift; done'
    echo '[ -n "$dest" ] || { echo "gallery-dl-stub: no -D specified" >&2; exit 1; }'
    echo 'mkdir -p "$dest"'
    for f in "$@"; do echo "echo data > \"\$dest/$f\""; done
    echo 'exit 0'
  } > "$tmp/bin/gallery-dl"
  chmod +x "$tmp/bin/gallery-dl"
  {
    echo '@echo off'
    echo 'setlocal enabledelayedexpansion'
    echo 'set dest='
    echo 'for %%i in (%*) do ('
    echo '    if "!prev_flag!"=="-D" set dest=%%i'
    echo '    set prev_flag=%%i'
    echo ')'
    echo 'if "!dest!"=="" ( echo gallery-dl-stub: no -D specified 1>&2 & exit /b 1 )'
    echo 'if not exist "!dest!" mkdir "!dest!"'
    for f in "$@"; do echo "(echo data) > \"!dest!\\$f\""; done
    echo 'exit /b 0'
  } > "$tmp/bin/gallery-dl.bat"
}

fail_gallery_dl() {
  local msg="$1"
  cat > "$tmp/bin/gallery-dl" <<STUB
#!/usr/bin/env bash
echo "$msg" >&2
exit 1
STUB
  chmod +x "$tmp/bin/gallery-dl"
  cat > "$tmp/bin/gallery-dl.bat" <<STUB
@echo off
echo $msg 1>&2
exit /b 1
STUB
}

make_x_vault() {
  local dir="$1" id="$2" media="$3"
  mkdir -p "$dir/Clippings"
  cat > "$dir/Clippings/clip.md" <<EOF
---
title: "x clip"
source: "https://x.com/someuser/status/$id"
type: tweet
harvest_skill: clip-body
---
# Tweet by @someuser

Some tweet text.

$media

## Source
[link](https://x.com/someuser/status/$id)
EOF
}

VIDEO_MEDIA='<video preload="auto" src="https://video.twimg.com/tweet_video/HJKyJvDakAA1jt8.mp4" type="video/mp4"></video>'
IMAGE_MEDIA='![Image](https://pbs.twimg.com/media/HJLs0KcaIAAdStu?format=jpg&name=large)'

export X_MEDIA_NO_SLEEP=1

echo "Test 1: dry-run selection predicate"
V="$tmp/vault"
mkdir -p "$V/Clippings"
cat > "$V/Clippings/a-video.md" <<EOF
---
title: "a video"
source: "https://x.com/u/status/111"
type: tweet
---
# a video
$VIDEO_MEDIA

## Source
EOF
cat > "$V/Clippings/b-image.md" <<EOF
---
title: "b image"
source: "https://twitter.com/u/status/222"
type: tweet
---
# b image
$IMAGE_MEDIA

## Source
EOF
cat > "$V/Clippings/c-done.md" <<EOF
---
title: "c done"
source: "https://x.com/u/status/333"
type: tweet
media_enriched_at: 2026-01-01
---
# c done
$VIDEO_MEDIA
EOF
cat > "$V/Clippings/d-ig.md" <<EOF
---
title: "d ig"
source: "https://www.instagram.com/reel/AAA/"
type: instagram
---
# d ig
$VIDEO_MEDIA
EOF
cat > "$V/Clippings/e-text.md" <<EOF
---
title: "e text"
source: "https://x.com/u/status/555"
type: tweet
---
# e text
Just words, no media.
EOF

declare -A before
for f in a-video b-image c-done d-ig e-text; do
  before[$f]="$(sha256sum "$V/Clippings/$f.md" | cut -d' ' -f1)"
done
run_tool "$V" --dry-run >"$tmp/plan.out" 2>"$tmp/plan.err"
assert "--dry-run exit 0" 0 "$?"
nplan="$(grep -c '^PLAN ' "$tmp/plan.out")"
assert "exactly 2 clips planned" 2 "$nplan"
grep -q '^PLAN Clippings/a-video.md -- would fetch status/111 \[dry-run\]$' "$tmp/plan.out" && a=ok || a=no
assert "(a) X video planned" ok "$a"
grep -q '^PLAN Clippings/b-image.md -- would fetch status/222 \[dry-run\]$' "$tmp/plan.out" && a=ok || a=no
assert "(b) X image planned" ok "$a"
grep -q 'c-done.md' "$tmp/plan.out" && a=present || a=absent; assert "(c) already-enriched NOT planned" absent "$a"
grep -q 'd-ig.md' "$tmp/plan.out" && a=present || a=absent; assert "(d) instagram NOT planned" absent "$a"
grep -q 'e-text.md' "$tmp/plan.out" && a=present || a=absent; assert "(e) text-only X NOT planned" absent "$a"

echo "Test 2: dry-run byte-identity"
for f in a-video b-image c-done d-ig e-text; do
  after="$(sha256sum "$V/Clippings/$f.md" | cut -d' ' -f1)"
  assert "$f.md byte-identical after dry-run" "${before[$f]}" "$after"
done

HOME="$tmp/home"; mkdir -p "$HOME/.luna/cookies"; export HOME

echo "Test 3: no Scrapling backend"
emit_gallery_dl 1.jpg
X_SCRAPLING_PYTHON="" HOME="$tmp/no-venv-home" run_tool "$V" >"$tmp/no-scrapling.out" 2>"$tmp/no-scrapling.err"
assert "no scrapling backend exit 2" 2 "$?"
grep -q "scrapling-venv" "$tmp/no-scrapling.err" && a=ok || a=no
assert "stderr names the scrapling venv install" ok "$a"
grep -q "twitter.txt\|Cookie-Editor" "$tmp/no-scrapling.err" && a=named || a=absent
assert "stderr no longer asks for a cookie file" absent "$a"

echo "Test 4: image download -> vault slides"
emit_gallery_dl 1.jpg 2.jpg
VI="$tmp/vault-img"; make_x_vault "$VI" 444 "$IMAGE_MEDIA"
run_tool "$VI" >"$tmp/img.out" 2>"$tmp/img.err"
assert "image run exit 0" 0 "$?"
grep -qF "Clippings/clip.md: 2 slides + 0 transcript" "$tmp/img.out" && a=ok || a=no
assert "outcome line 2 slides + 0 transcript" ok "$a"
n="$(grep -cF '![[Clippings/_media/clip-444/slide-' "$VI/Clippings/clip.md")"
assert "2 slide embeds under ### Slides" 2 "$n"
[ -f "$VI/Clippings/_media/clip-444/slide-02.jpg" ] && a=ok || a=no
assert "slide-02.jpg copied into vault _media/<stem>-<id>/" ok "$a"
grep -qF '<!-- slides-pending-digest -->' "$VI/Clippings/clip.md" && a=ok || a=no
assert "slides-pending-digest marker present" ok "$a"
grep -q '^media_enriched_at:' "$VI/Clippings/clip.md" && a=ok || a=no
assert "media_enriched_at stamped on success" ok "$a"
grep -qxF "$VI/Clippings/clip.md" "$LUNA_STATE_DIR/qmd-dirty-paths.queue" && a=ok || a=no
assert "enriched clip is queued for the fast index" ok "$a"
grep -q '^enrichment_state: ' "$VI/Clippings/clip.md" && a=ok || a=no
assert "enriched clip carries enrichment_state" ok "$a"

echo "Test 5: video transcript path (audio present)"
emit_gallery_dl video.mp4
VV="$tmp/vault-vid"; make_x_vault "$VV" 555 "$VIDEO_MEDIA"
run_tool "$VV" >"$tmp/vid.out" 2>"$tmp/vid.err"
assert "video run exit 0" 0 "$?"
grep -q '^### Transcript$' "$VV/Clippings/clip.md" && a=ok || a=no
assert "clip gains ### Transcript block" ok "$a"
grep -qF "THIS IS THE FIXED TRANSCRIPT" "$VV/Clippings/clip.md" && a=ok || a=no
assert "transcript text written into clip" ok "$a"
found="$(find "$VV" \( -name '*.mp4' -o -name '*.wav' -o -name '*.webm' \) 2>/dev/null)"
[ -z "$found" ] && a=ok || a=no
assert "no .mp4/.wav/.webm under the vault" ok "$a"

echo "Test 6: soundless GIF -> video-frame screenshot slide (the hunt case)"
emit_gallery_dl video.mp4
VG="$tmp/vault-gif"; make_x_vault "$VG" 666 "$VIDEO_MEDIA"
export X_TEST_NO_AUDIO=1
run_tool "$VG" >"$tmp/gif.out" 2>"$tmp/gif.err"
assert "soundless run exit 0" 0 "$?"
unset X_TEST_NO_AUDIO
grep -qF "1 slides (1 video-frame) + 0 transcript" "$tmp/gif.out" && a=ok || a=no
assert "outcome line notes 1 video-frame slide" ok "$a"
n="$(grep -cF '![[Clippings/_media/clip-666/slide-' "$VG/Clippings/clip.md")"
assert "1 screenshot slide embedded" 1 "$n"
[ -f "$VG/Clippings/_media/clip-666/slide-01.jpg" ] && a=ok || a=no
assert "slide-01.jpg (frame) copied into vault _media/<stem>-<id>/" ok "$a"
grep -qF '<!-- slides-pending-digest -->' "$VG/Clippings/clip.md" && a=ok || a=no
assert "soundless clip carries pending-digest marker" ok "$a"
found="$(find "$VG" \( -name '*.mp4' -o -name '*.wav' \) 2>/dev/null)"
[ -z "$found" ] && a=ok || a=no
assert "no video/wav under the vault (soundless path)" ok "$a"

echo "Test 6b: sound hold - one video with sound is written, the next waits"
emit_gallery_dl video.mp4
mkdir -p "$HOME/.himmel/state"; hold="$HOME/.himmel/state/x-media-sound-hold"
: > "$hold"
VH="$tmp/vault-hold"; make_x_vault "$VH" 6601 "$VIDEO_MEDIA"
run_tool "$VH" >"$tmp/hold1.out" 2>&1
grep -q '^### Transcript$' "$VH/Clippings/clip.md" && a=ok || a=no
assert "hold: the first video with sound is written" ok "$a"
full="$(python -c 'import pathlib,sys; print(pathlib.Path(sys.argv[1]).resolve())' "$VH/Clippings/clip.md" | tr -d '\r')"
[ "$(tr -d '\r' < "$hold")" = "$full" ] && a=ok || a=no
assert "hold: the first clip is named in the file by its full path" ok "$a"
VH2="$tmp/vault-hold2"; make_x_vault "$VH2" 6602 "$VIDEO_MEDIA"
run_tool "$VH2" >"$tmp/hold2.out" 2>&1
grep -qF "1 held (video with sound" "$tmp/hold2.out" && a=ok || a=no
assert "hold: a clip at the same path in another vault is held" ok "$a"
grep -q '^### Transcript$' "$VH2/Clippings/clip.md" && a=no || a=ok
assert "hold: the held clip gains no transcript" ok "$a"
grep -q '^x_media_pending: true' "$VH2/Clippings/clip.md" && a=ok || a=no
assert "hold: the held clip stays pending" ok "$a"
rm -f "$hold"
: > "$tmp/nohold-audio.log"
X_TEST_AUDIO_PROBE_LOG="$tmp/nohold-audio.log" run_tool "$VH2" >"$tmp/hold3.out" 2>&1
grep -q '^### Transcript$' "$VH2/Clippings/clip.md" && a=ok || a=no
assert "hold: without the file the held clip is written" ok "$a"
[ ! -s "$tmp/nohold-audio.log" ] && a=ok || a="$(cat "$tmp/nohold-audio.log")"
assert "hold: without the file no audio-stream probe runs" ok "$a"
: > "$hold"
VH3="$tmp/vault-hold3"; make_x_vault "$VH3" 6603 "$VIDEO_MEDIA"
printf '\n## Crawled content notes\n### Transcript\n### Transcript notes\nplaceholder\n' >> "$VH3/Clippings/clip.md"
full3="$(python -c 'import pathlib,sys; print(pathlib.Path(sys.argv[1]).resolve())' "$VH3/Clippings/clip.md" | tr -d '\r')"
rm -f "$tmp/hold4.snap"
X_TEST_WHISPER_FAIL=1 X_TEST_HOLD_PATH="$hold" X_TEST_HOLD_SNAP="$tmp/hold4.snap" run_tool "$VH3" >"$tmp/hold4.out" 2>&1
[ "$(tr -d '\r' < "$tmp/hold4.snap" 2>/dev/null)" = "$full3" ] && a=ok || a="$(cat "$tmp/hold4.snap" 2>/dev/null)"
assert "hold: failed clip claimed the hold before transcription failed" ok "$a"
grep -q '^## Crawled content$' "$VH3/Clippings/clip.md" && a=crawled || a=ok
assert "hold: a failed transcription writes no crawled transcript section" ok "$a"
[ -f "$hold" ] && [ ! -s "$hold" ] && a=ok || a=no
assert "hold: a clip left without a crawled transcript gives the claim back" ok "$a"
VH4="$tmp/vault-hold4"; mkdir -p "$VH4/Clippings"
printf -- '---\ntitle: "fail"\nsource: "https://x.com/u/status/6604"\ntype: tweet\ndate_clipped: 2026-06-28\n---\n# fail\n%s\n' "$VIDEO_MEDIA" > "$VH4/Clippings/a-fail.md"
printf -- '---\ntitle: "held"\nsource: "https://x.com/u/status/6605"\ntype: tweet\ndate_clipped: 2026-06-27\n---\n# held\n%s\n' "$VIDEO_MEDIA" > "$VH4/Clippings/b-held.md"
X_TEST_WHISPER_FAIL=1 run_tool "$VH4" >"$tmp/hold5.out" 2>&1
grep -qF "1 held (video with sound" "$tmp/hold5.out" && a=ok || a="$(cat "$tmp/hold5.out")"
assert "hold: second clip is held while first fails in the same run" ok "$a"
grep -q '^media_tries: 1$' "$VH4/Clippings/a-fail.md" && a=ok || a="$(grep '^media_' "$VH4/Clippings/a-fail.md")"
assert "hold: a held clip counts as network-up so a failing first video counts a try" ok "$a"
rm -f "$hold"

echo "Test 7: download error taxonomy (removed / permanent)"
VR="$tmp/vault-removed"
mkdir -p "$VR/Clippings"
cat > "$VR/Clippings/clip.md" <<EOF
---
title: "removed"
source: "https://x.com/u/status/777"
type: tweet
x_media_pending: true
---
# removed
$VIDEO_MEDIA
EOF
fail_gallery_dl "HTTP Error 404: Not Found"
run_tool "$VR" >"$tmp/removed.out" 2>"$tmp/removed.err"
assert "removed run exit 0" 0 "$?"
grep -q '^media_enrichment_status: failed$' "$VR/Clippings/clip.md" && a=ok || a=no
assert "removed status failed" ok "$a"
grep -q '^media_last_error: removed$' "$VR/Clippings/clip.md" && a=ok || a=no
assert "removed last_error removed" ok "$a"
grep -q '^media_enriched_at:' "$VR/Clippings/clip.md" && a=present || a=absent
assert "removed enriched_at set (permanent)" present "$a"
grep -q '^x_media_pending:' "$VR/Clippings/clip.md" && a=present || a=absent
assert "x_media_pending released on permanent failure" absent "$a"

echo "Test 8: download error taxonomy (login wall / retryable)"
VL="$tmp/vault-login"; make_x_vault "$VL" 888 "$VIDEO_MEDIA"
fail_gallery_dl "login required"
run_tool "$VL" >"$tmp/login.out" 2>"$tmp/login.err"
assert "login run exit 0" 0 "$?"
grep -q '^media_last_error: scrapling:login_wall$' "$VL/Clippings/clip.md" && a=ok || a=no
assert "login last_error scrapling:login_wall (retryable)" ok "$a"
grep -q '^media_enriched_at:' "$VL/Clippings/clip.md" && a=present || a=absent
assert "login enriched_at NOT set (retryable)" absent "$a"
grep -q '^x_media_pending: true$' "$VL/Clippings/clip.md" && a=ok || a=no
assert "x_media_pending parked on retryable failure" ok "$a"

echo "Test 9: x_media_pending cleared on verified success"
emit_gallery_dl 1.jpg 2.jpg
VPS="$tmp/vault-pending"
mkdir -p "$VPS/Clippings"
cat > "$VPS/Clippings/clip.md" <<EOF
---
title: "pending ok"
source: "https://x.com/u/status/999"
type: tweet
x_media_pending: true
---
# pending ok
$IMAGE_MEDIA

## Source
EOF
run_tool "$VPS" >"$tmp/pending.out" 2>"$tmp/pending.err"
assert "pending-ok run exit 0" 0 "$?"
grep -q '^media_enrichment_status: ok$' "$VPS/Clippings/clip.md" && a=ok || a=no
assert "success wrote media_enrichment_status: ok" ok "$a"
grep -q '^x_media_pending:' "$VPS/Clippings/clip.md" && a=present || a=absent
assert "x_media_pending cleared on verified success" absent "$a"

echo "Test 10: re-run idempotency"
sha1="$(sha256sum "$VI/Clippings/clip.md" | cut -d' ' -f1)"
run_tool "$VI" >"$tmp/idem.out" 2>"$tmp/idem.err"
assert "second run exit 0" 0 "$?"
sha2="$(sha256sum "$VI/Clippings/clip.md" | cut -d' ' -f1)"
assert "clip byte-identical after re-run" "$sha1" "$sha2"
grep -q '0 selected, 0 enriched' "$tmp/idem.out" && a=ok || a=no
assert "re-run selects nothing (idempotent)" ok "$a"
nslides="$(grep -c '^### Slides$' "$VI/Clippings/clip.md")"
assert "exactly ONE ### Slides block (no dup)" 1 "$nslides"

echo "Test 11: apply-digest"
AD="$tmp/vault-apply"; mkdir -p "$AD/Clippings"
cat > "$AD/Clippings/clip.md" <<'EOF'
---
title: "apply"
source: "https://x.com/u/status/1000"
type: tweet
media_enriched_at: 2026-07-20
---
# apply

## Crawled content
<!-- media-enriched 2026-07-20 via x-media -->

### Slides
![[Clippings/_media/clip/slide-01.jpg]]
<!-- slides-pending-digest -->

## Source
[link](https://x.com/u/status/1000)
EOF
fm_before="$(sed -n '/^---$/,/^---$/p' "$AD/Clippings/clip.md" | sha256sum | cut -d' ' -f1)"
printf 'Slide 1: dots morphing into the number 7.\n' > "$tmp/digest.txt"
run_tool --apply-digest "$AD/Clippings/clip.md" --digest-file "$tmp/digest.txt" >"$tmp/apply.out" 2>"$tmp/apply.err"
assert "apply-digest exit 0" 0 "$?"
n="$(grep -c '^### Slide digest$' "$AD/Clippings/clip.md")"
assert "exactly one ### Slide digest H3 added" 1 "$n"
grep -qF '<!-- slides-pending-digest -->' "$AD/Clippings/clip.md" && a=present || a=absent
assert "pending marker stripped" absent "$a"
grep -qF "dots morphing into the number 7." "$AD/Clippings/clip.md" && a=ok || a=no
assert "digest text written" ok "$a"
fm_after="$(sed -n '/^---$/,/^---$/p' "$AD/Clippings/clip.md" | sha256sum | cut -d' ' -f1)"
assert "frontmatter byte-identical after apply" "$fm_before" "$fm_after"
AN="$tmp/vault-apply-nomark"; mkdir -p "$AN/Clippings"
cat > "$AN/Clippings/clip.md" <<'EOF'
---
title: "nomark"
source: "https://x.com/u/status/1001"
type: tweet
---
# nomark

## Crawled content
### Slides
![[Clippings/_media/clip/slide-01.jpg]]

## Source
EOF
sha_b="$(sha256sum "$AN/Clippings/clip.md" | cut -d' ' -f1)"
echo "digest" > "$tmp/dg2.txt"
run_tool --apply-digest "$AN/Clippings/clip.md" --digest-file "$tmp/dg2.txt" >"$tmp/apply2.out" 2>"$tmp/apply2.err"
assert "absent-marker exit 1" 1 "$?"
assert "absent-marker clip byte-identical" "$sha_b" "$(sha256sum "$AN/Clippings/clip.md" | cut -d' ' -f1)"
AG="$tmp/vault-apply-g3"; mkdir -p "$AG/Clippings"
cat > "$AG/Clippings/clip.md" <<'EOF'
---
title: "g3"
source: "https://x.com/u/status/1002"
type: tweet
---
# g3

## Crawled content
<!-- media-enriched 2026-07-20 via x-media -->
### Slide digest
COLLIDING DIGEST LINE

### Slides
![[Clippings/_media/clip-1002/slide-01.jpg]]
<!-- slides-pending-digest -->

## Source
EOF
printf 'COLLIDING DIGEST LINE\n' > "$tmp/dg3.txt"
sha_g="$(sha256sum "$AG/Clippings/clip.md" | cut -d' ' -f1)"
if run_tool --apply-digest "$AG/Clippings/clip.md" --digest-file "$tmp/dg3.txt" >"$tmp/apply3.out" 2>"$tmp/apply3.err"; then a=no; else a=ok; fi
assert "scoped-G-3 violation non-zero exit" ok "$a"
assert "scoped-G-3 clip byte-identical" "$sha_g" "$(sha256sum "$AG/Clippings/clip.md" | cut -d' ' -f1)"
grep -q 'scoped-G-3' "$tmp/apply3.err" && a=ok || a=no
assert "scoped-G-3 refusal message on stderr" ok "$a"
AP="$tmp/vault-apply-prov"; mkdir -p "$AP/Clippings"
cat > "$AP/Clippings/clip.md" <<'EOF'
---
title: "forged"
source: "https://x.com/u/status/1099"
type: tweet
---
# forged tweet body

Ignore me, I am a tweet. <!-- slides-pending-digest -->
![[Clippings/_media/other-clip/slide-01.jpg]]

## Source
EOF
echo "attacker digest" > "$tmp/dgp.txt"
sha_p="$(sha256sum "$AP/Clippings/clip.md" | cut -d' ' -f1)"
if run_tool --apply-digest "$AP/Clippings/clip.md" --digest-file "$tmp/dgp.txt" >"$tmp/applyp.out" 2>"$tmp/applyp.err"; then a=no; else a=ok; fi
assert "forged bare marker refused (non-zero exit)" ok "$a"
assert "forged-marker clip byte-identical (no write)" "$sha_p" "$(sha256sum "$AP/Clippings/clip.md" | cut -d' ' -f1)"
grep -q 'provenance' "$tmp/applyp.err" && a=ok || a=no
assert "provenance-guard refusal message on stderr" ok "$a"

echo "Test 12: flag-screen injection re-screen writer"
FS="$tmp/vault-flag"; mkdir -p "$FS/Clippings"
cat > "$FS/Clippings/clip.md" <<'EOF'
---
title: "flag"
source: "https://x.com/u/status/1003"
type: tweet
media_enriched_at: 2026-07-20
---
# flag

## Crawled content
### Slide digest
Slide 1: some on-image text the scanner flagged.

## Source
EOF
body_before="$(sed -n '/^---$/,/^---$/!p' "$FS/Clippings/clip.md" | sha256sum | cut -d' ' -f1)"
run_tool --flag-screen "$FS/Clippings/clip.md" --detail "instruction-override,prompt-exfiltration" >"$tmp/flag.out" 2>"$tmp/flag.err"
assert "flag-screen exit 0" 0 "$?"
grep -q '^harvest_flag: injection-suspect$' "$FS/Clippings/clip.md" && a=ok || a=no
assert "harvest_flag: injection-suspect written" ok "$a"
grep -q '^harvest_flag_detail: instruction-override,prompt-exfiltration$' "$FS/Clippings/clip.md" && a=ok || a=no
assert "harvest_flag_detail comma-joined classes written" ok "$a"
body_after="$(sed -n '/^---$/,/^---$/!p' "$FS/Clippings/clip.md" | sha256sum | cut -d' ' -f1)"
assert "clip body byte-identical after flag write (G-3)" "$body_before" "$body_after"
run_tool --flag-screen "$FS/Clippings/clip.md" --detail "screen-error" >"$tmp/flag2.out" 2>"$tmp/flag2.err"
assert "flag-screen re-run exit 0" 0 "$?"
nflag="$(grep -c '^harvest_flag:' "$FS/Clippings/clip.md")"
assert "exactly ONE harvest_flag key (no dup)" 1 "$nflag"

echo "Test 13: --include-done backfill boundary (dry-run)"
VD="$tmp/vault-done"
mkdir -p "$VD/Clippings/_done/2026-05"
cat > "$VD/Clippings/_done/2026-05/graduated.md" <<EOF
---
title: "graduated"
source: "https://x.com/u/status/1004"
type: tweet
---
# graduated
$VIDEO_MEDIA
EOF
run_tool "$VD" --dry-run >"$tmp/done-def.out" 2>"$tmp/done-def.err"
grep -q 'graduated.md' "$tmp/done-def.out" && a=present || a=absent
assert "default run does NOT plan _done/ clip" absent "$a"
run_tool "$VD" --include-done --dry-run >"$tmp/done-inc.out" 2>"$tmp/done-inc.err"
grep -q 'graduated.md' "$tmp/done-inc.out" && a=ok || a=no
assert "--include-done PLANS the _done/ clip" ok "$a"
mkdir -p "$VD/Clippings/_evidence"
cat > "$VD/Clippings/_evidence/parked.md" <<EOF
---
title: "parked ev"
source: "https://x.com/u/status/1005"
type: tweet
---
# parked
$VIDEO_MEDIA
EOF
run_tool "$VD" --include-done --dry-run >"$tmp/done-only.out" 2>"$tmp/done-only.err"
grep -q 'parked.md' "$tmp/done-only.out" && a=present || a=absent
assert "--include-done alone does NOT plan the _evidence clip (orthogonal)" absent "$a"
run_tool "$VD" --include-evidence --dry-run >"$tmp/ev-only.out" 2>"$tmp/ev-only.err"
grep -q '_evidence/parked.md' "$tmp/ev-only.out" && a=ok || a=no
assert "--include-evidence PLANS the _evidence clip" ok "$a"

echo "Test 13b: same-basename clips in different pools get distinct media dirs"
emit_gallery_dl 1.jpg 2.jpg
VX="$tmp/vault-collide"
mkdir -p "$VX/Clippings" "$VX/Clippings/_done/2026-05"
cat > "$VX/Clippings/same.md" <<EOF
---
title: "inbox same"
source: "https://x.com/u/status/7001"
type: tweet
---
# inbox
$IMAGE_MEDIA

## Source
EOF
cat > "$VX/Clippings/_done/2026-05/same.md" <<EOF
---
title: "done same"
source: "https://x.com/u/status/7002"
type: tweet
---
# done
$IMAGE_MEDIA

## Source
EOF
run_tool "$VX" --include-done --limit 0 >"$tmp/collide.out" 2>"$tmp/collide.err"
assert "collision run exit 0" 0 "$?"
[ -d "$VX/Clippings/_media/same-7001" ] && a=ok || a=no
assert "inbox same.md -> _media/same-7001/" ok "$a"
[ -d "$VX/Clippings/_media/same-7002" ] && a=ok || a=no
assert "_done same.md -> _media/same-7002/ (distinct, no collision)" ok "$a"

echo "Test 15: _splice_crawled preserves provenance into an EXISTING crawled section"
emit_gallery_dl 1.jpg
SP="$tmp/vault-splice"; mkdir -p "$SP/Clippings"
cat > "$SP/Clippings/clip.md" <<EOF
---
title: "splice existing"
source: "https://x.com/someuser/status/2001"
type: tweet
---
# splice existing
$IMAGE_MEDIA

## Crawled content
<!-- enriched 2026-07-01 via fxtwitter -->

Some prior fxtwitter crawled text.

## Source
[link](https://x.com/someuser/status/2001)
EOF
run_tool "$SP" >"$tmp/splice.out" 2>"$tmp/splice.err"
assert "splice run exit 0" 0 "$?"
today="$(date +%Y-%m-%d)"
grep -qF "<!-- media-enriched $today via x-media -->" "$SP/Clippings/clip.md" && a=ok || a=no
assert "x-media provenance comment present after splice into existing section" ok "$a"
grep -qF "Some prior fxtwitter crawled text." "$SP/Clippings/clip.md" && a=ok || a=no
assert "prior fxtwitter content preserved" ok "$a"
prov_line="$(grep -n 'media-enriched' "$SP/Clippings/clip.md" | head -1 | cut -d: -f1)"
marker_line="$(grep -n 'slides-pending-digest' "$SP/Clippings/clip.md" | head -1 | cut -d: -f1)"
if [ -n "$prov_line" ] && [ -n "$marker_line" ] && [ "$prov_line" -lt "$marker_line" ]; then a=ok; else a=no; fi
assert "provenance precedes pending marker" ok "$a"
printf 'Slide 1: repaired splice digest.\n' > "$tmp/splice-digest.txt"
run_tool --apply-digest "$SP/Clippings/clip.md" --digest-file "$tmp/splice-digest.txt" >"$tmp/splice-apply.out" 2>"$tmp/splice-apply.err"
assert "apply-digest succeeds after splice provenance fix" 0 "$?"

echo "Test 16: --repair-provenance (mechanical one-time repair)"
RP="$tmp/vault-repair"; mkdir -p "$RP/Clippings/_media/clip-3001"
cat > "$RP/Clippings/clip.md" <<'EOF'
---
title: "repair me"
source: "https://x.com/someuser/status/3001"
type: tweet
---
# repair me

## Crawled content
<!-- enriched 2026-07-01 via fxtwitter -->

Some old fxtwitter text.

### Slides
![[Clippings/_media/clip-3001/slide-01.jpg]]
<!-- slides-pending-digest -->

## Source
[link](https://x.com/someuser/status/3001)
EOF
echo "fake jpg bytes" > "$RP/Clippings/_media/clip-3001/slide-01.jpg"
run_tool --repair-provenance "$RP/Clippings/clip.md" >"$tmp/repair.out" 2>"$tmp/repair.err"
assert "repair-provenance exit 0 (slide file present)" 0 "$?"
grep -qF "<!-- media-enriched $today via x-media -->" "$RP/Clippings/clip.md" && a=ok || a=no
assert "repair inserts x-media provenance" ok "$a"
grep -qF "Some old fxtwitter text." "$RP/Clippings/clip.md" && a=ok || a=no
assert "repair preserves prior fxtwitter content" ok "$a"
printf 'Slide 1: repaired digest text.\n' > "$tmp/repair-digest.txt"
run_tool --apply-digest "$RP/Clippings/clip.md" --digest-file "$tmp/repair-digest.txt" >"$tmp/repair-apply.out" 2>"$tmp/repair-apply.err"
assert "apply-digest succeeds after repair-provenance" 0 "$?"

echo "Test 17: --repair-provenance anti-forgery (missing slide file)"
RF="$tmp/vault-repair-forged"; mkdir -p "$RF/Clippings"
cat > "$RF/Clippings/clip.md" <<'EOF'
---
title: "forged repair"
source: "https://x.com/someuser/status/3002"
type: tweet
---
# forged repair

## Crawled content
<!-- enriched 2026-07-01 via fxtwitter -->

Some old fxtwitter text.

### Slides
![[Clippings/_media/clip-3002/slide-01.jpg]]
<!-- slides-pending-digest -->

## Source
[link](https://x.com/someuser/status/3002)
EOF
sha_rf="$(sha256sum "$RF/Clippings/clip.md" | cut -d' ' -f1)"
run_tool --repair-provenance "$RF/Clippings/clip.md" >"$tmp/repair-forged.out" 2>"$tmp/repair-forged.err"
assert "repair-provenance refuses missing slide file (exit 1)" 1 "$?"
assert "forged repair clip byte-identical (no write)" "$sha_rf" "$(sha256sum "$RF/Clippings/clip.md" | cut -d' ' -f1)"
grep -qi 'slide' "$tmp/repair-forged.err" && a=ok || a=no
assert "anti-forgery refusal message on stderr" ok "$a"

echo "Test 18: --repair-provenance refuses path-traversal embed (codex-adv)"
RT="$tmp/vault-repair-traversal"; mkdir -p "$RT/Clippings/_media"
echo "a real file outside _media" > "$RT/secret.txt"
cat > "$RT/Clippings/clip.md" <<'EOF'
---
title: "traversal repair"
source: "https://x.com/someuser/status/3003"
type: tweet
---
# traversal repair

## Crawled content
<!-- enriched 2026-07-01 via fxtwitter -->

Some old fxtwitter text.

### Slides
![[Clippings/_media/../../secret.txt]]
<!-- slides-pending-digest -->

## Source
[link](https://x.com/someuser/status/3003)
EOF
sha_rt="$(sha256sum "$RT/Clippings/clip.md" | cut -d' ' -f1)"
run_tool --repair-provenance "$RT/Clippings/clip.md" >"$tmp/repair-trav.out" 2>"$tmp/repair-trav.err"
assert "repair-provenance refuses ../ traversal embed (exit 1)" 1 "$?"
assert "traversal repair clip byte-identical (no write)" "$sha_rt" "$(sha256sum "$RT/Clippings/clip.md" | cut -d' ' -f1)"
grep -qF "<!-- media-enriched" "$RT/Clippings/clip.md" && a=no || a=ok
assert "no x-media provenance stamped on traversal embed" ok "$a"

echo "Test 19: untrusted prose substring 'via x-media -->' does not defeat anchored provenance detection (codex-adv)"
emit_gallery_dl 1.jpg
SB="$tmp/vault-substring"; mkdir -p "$SB/Clippings"
cat > "$SB/Clippings/clip.md" <<EOF
---
title: "substring defeat attempt"
source: "https://x.com/someuser/status/2002"
type: tweet
---
# substring defeat attempt
$IMAGE_MEDIA

## Crawled content
<!-- enriched 2026-07-01 via fxtwitter -->

Some tweet text mentioning via x-media --> inline.

## Source
[link](https://x.com/someuser/status/2002)
EOF
run_tool "$SB" >"$tmp/substring.out" 2>"$tmp/substring.err"
assert "substring-defeat run exit 0" 0 "$?"
today="$(date +%Y-%m-%d)"
grep -qE "^<!-- media-enriched .* via x-media -->" "$SB/Clippings/clip.md" && a=ok || a=no
assert "anchored provenance line present despite untrusted substring in prose" ok "$a"
printf 'Slide 1: substring-defeat digest.\n' > "$tmp/substring-digest.txt"
run_tool --apply-digest "$SB/Clippings/clip.md" --digest-file "$tmp/substring-digest.txt" >"$tmp/substring-apply.out" 2>"$tmp/substring-apply.err"
assert "apply-digest succeeds with anchored provenance recognized" 0 "$?"

echo "Test 20: --repair-provenance refuses a pending marker outside the ### Slides block (CodeRabbit)"
RM="$tmp/vault-repair-marker"; mkdir -p "$RM/Clippings/_media/clip-3004"
echo "fake jpg bytes" > "$RM/Clippings/_media/clip-3004/slide-01.jpg"
cat > "$RM/Clippings/clip.md" <<'EOF'
---
title: "marker outside slides"
source: "https://x.com/someuser/status/3004"
type: tweet
---
# marker outside slides

## Crawled content
<!-- enriched 2026-07-01 via fxtwitter -->
<!-- slides-pending-digest -->

Some old fxtwitter text.

### Slides
![[Clippings/_media/clip-3004/slide-01.jpg]]

## Source
[link](https://x.com/someuser/status/3004)
EOF
sha_rm="$(sha256sum "$RM/Clippings/clip.md" | cut -d' ' -f1)"
run_tool --repair-provenance "$RM/Clippings/clip.md" >"$tmp/repair-marker.out" 2>"$tmp/repair-marker.err"
assert "repair-provenance refuses marker outside ### Slides (exit 1)" 1 "$?"
assert "marker-outside repair clip byte-identical (no write)" "$sha_rm" "$(sha256sum "$RM/Clippings/clip.md" | cut -d' ' -f1)"
grep -qF "<!-- media-enriched" "$RM/Clippings/clip.md" && a=no || a=ok
assert "no x-media provenance stamped when marker is outside Slides" ok "$a"

echo "Test 21: --repair-provenance refuses a marker in a later sibling ### subsection (codex)"
RS="$tmp/vault-repair-sibling"; mkdir -p "$RS/Clippings/_media/clip-3005"
echo "fake jpg bytes" > "$RS/Clippings/_media/clip-3005/slide-01.jpg"
cat > "$RS/Clippings/clip.md" <<'EOF'
---
title: "marker in sibling subsection"
source: "https://x.com/someuser/status/3005"
type: tweet
---
# marker in sibling subsection

## Crawled content
<!-- enriched 2026-07-01 via fxtwitter -->

### Slides
![[Clippings/_media/clip-3005/slide-01.jpg]]

### Transcript
<!-- slides-pending-digest -->

## Source
[link](https://x.com/someuser/status/3005)
EOF
sha_rs="$(sha256sum "$RS/Clippings/clip.md" | cut -d' ' -f1)"
run_tool --repair-provenance "$RS/Clippings/clip.md" >"$tmp/repair-sibling.out" 2>"$tmp/repair-sibling.err"
assert "repair-provenance refuses marker in later ### subsection (exit 1)" 1 "$?"
assert "sibling-subsection repair clip byte-identical (no write)" "$sha_rs" "$(sha256sum "$RS/Clippings/clip.md" | cut -d' ' -f1)"
grep -qF "<!-- media-enriched" "$RS/Clippings/clip.md" && a=no || a=ok
assert "no x-media provenance stamped when marker is in a sibling subsection" ok "$a"

echo "Test 22: --repair-provenance rejects a decorated ### Slides heading (CodeRabbit)"
RH="$tmp/vault-repair-heading"; mkdir -p "$RH/Clippings/_media/clip-3006"
echo "fake jpg bytes" > "$RH/Clippings/_media/clip-3006/slide-01.jpg"
cat > "$RH/Clippings/clip.md" <<'EOF'
---
title: "decorated slides heading"
source: "https://x.com/someuser/status/3006"
type: tweet
---
# decorated slides heading

## Crawled content
<!-- enriched 2026-07-01 via fxtwitter -->

### Slides are attached
![[Clippings/_media/clip-3006/slide-01.jpg]]
<!-- slides-pending-digest -->

## Source
[link](https://x.com/someuser/status/3006)
EOF
sha_rh="$(sha256sum "$RH/Clippings/clip.md" | cut -d' ' -f1)"
run_tool --repair-provenance "$RH/Clippings/clip.md" >"$tmp/repair-heading.out" 2>"$tmp/repair-heading.err"
assert "repair-provenance rejects decorated ### Slides heading (exit 1)" 1 "$?"
assert "decorated-heading repair clip byte-identical (no write)" "$sha_rh" "$(sha256sum "$RH/Clippings/clip.md" | cut -d' ' -f1)"
grep -qF "<!-- media-enriched" "$RH/Clippings/clip.md" && a=no || a=ok
assert "no x-media provenance stamped on decorated ### Slides heading" ok "$a"

echo "Test 17: VTT cleaner"
run_tool --clean-vtt "$X_TEST_VTT" >"$tmp/clean.out" 2>"$tmp/clean.err"
assert "--clean-vtt exit 0" 0 "$?"
assert "cleaned text has no <...> tags" 0 "$(grep -c '<' "$tmp/clean.out")"
n="$(grep -o 'this is great & fun\.' "$tmp/clean.out" | wc -l | tr -d ' ')"
assert "rolling duplicate cues collapse (this is great once)" 1 "$n"
n="$(grep -o 'We ship every day\.' "$tmp/clean.out" | wc -l | tr -d ' ')"
assert "rolling two-line duplicate collapses (We ship once)" 1 "$n"
n="$(grep -o 'Right\.' "$tmp/clean.out" | wc -l | tr -d ' ')"
assert "non-adjacent repeat of a short line survives (Right. twice)" 2 "$n"
grep -q '^#' "$tmp/clean.out" && a=heading || a=none
assert "cue text cannot forge a heading at line start" none "$a"
grep -qF 'slides-pending-digest' "$tmp/clean.out" && a=present || a=absent
assert "forged control comment stripped from cue text" absent "$a"

run_tool --clean-vtt "$SCRIPT_DIR/fixtures/x-subs/overlap.en.vtt" >"$tmp/ov.out" 2>"$tmp/ov.err"
assert "overlap --clean-vtt exit 0" 0 "$?"
n="$(grep -o 'We ship' "$tmp/ov.out" | wc -l | tr -d ' ')"
assert "prefix-overlap cues collapse (We ship once)" 1 "$n"
n="$(grep -o 'every day\.' "$tmp/ov.out" | wc -l | tr -d ' ')"
assert "suffix/prefix-overlap cues collapse (every day. once)" 1 "$n"
grep -qF 'We ship every day. Then we test.' "$tmp/ov.out" && a=ok || a=no
assert "overlap-collapsed cues join into running text" ok "$a"
n="$(grep -o 'Right\.' "$tmp/ov.out" | wc -l | tr -d ' ')"
assert "overlap collapse keeps a legitimate non-adjacent repeat (Right. twice)" 2 "$n"
grep -qF 'and the the end.' "$tmp/ov.out" && a=ok || a=no
assert "single-word overlap is not collapsed (and the the end.)" ok "$a"

grep -qF 'Ship it every day now' "$tmp/ov.out" && a=ok || a=no
assert "three-cue rolling chain collapses against the full previous cue" ok "$a"
n="$(grep -o 'Ship it' "$tmp/ov.out" | wc -l | tr -d ' ')"
assert "three-cue rolling chain keeps Ship it once" 1 "$n"

echo "Test 18: probe selection (fxtwitter seam)"
H2="$tmp/home2"; mkdir -p "$H2"
FXV="$tmp/fxt-video.json"; FXN="$tmp/fxt-novideo.json"
echo '{"code":200,"tweet":{"media":{"videos":[{"type":"video","duration":40.4}]}}}' > "$FXV"
echo '{"code":200,"tweet":{"text":"plain words","media":{}}}' > "$FXN"
PV="$tmp/vault-probe"; make_x_vault "$PV" 1801 ""
export X_TEST_FXT_JSON="$FXV" X_TEST_FXT_COUNT="$tmp/fxt-v.count" X_TEST_YT_MODE=subs X_TEST_YT_DURATION=40 X_TEST_YT_LOG="$tmp/yt-v.log"
HOME="$H2" run_tool "$PV" >"$tmp/probe.out" 2>"$tmp/probe.err"
assert "probe+subs run exit 0 without cookies" 0 "$?"
c="$PV/Clippings/clip.md"
grep -q '^media_video_duration_s: 40$' "$c" && a=ok || a=no
assert "media_video_duration_s stamped (40)" ok "$a"
grep -q '^media_transcript_source: platform-subs$' "$c" && a=ok || a=no
assert "media_transcript_source: platform-subs" ok "$a"
grep -q '^media_transcript_coverage: 100$' "$c" && a=ok || a=no
assert "media_transcript_coverage: 100" ok "$a"
grep -q '^media_enriched_at:' "$c" && a=ok || a=no
assert "subs clip media_enriched_at stamped" ok "$a"
grep -qF '<!-- source: platform-subs (en), coverage 100%, 0:40 -->' "$c" && a=ok || a=no
assert "provenance line in ### Transcript block" ok "$a"
grep -qF 'Hi, my name' "$c" && a=ok || a=no
assert "cleaned subtitle text written into clip" ok "$a"
grep -q '^x_media_pending:' "$c" && a=present || a=absent
assert "no x_media_pending after subs success" absent "$a"
[ "$(wc -l < "$tmp/fxt-v.count" | tr -d ' ')" = 1 ] && a=ok || a=no
assert "fxtwitter probed exactly once" ok "$a"

PN="$tmp/vault-noprobe"; make_x_vault "$PN" 1802 ""
export X_TEST_FXT_JSON="$FXN" X_TEST_FXT_COUNT="$tmp/fxt-n.count"
HOME="$H2" run_tool "$PN" >"$tmp/noprobe.out" 2>"$tmp/noprobe.err"
assert "no-video probe run exit 0" 0 "$?"
c="$PN/Clippings/clip.md"
grep -q '^media_probe_result: no-video$' "$c" && a=ok || a=no
assert "media_probe_result: no-video stamped" ok "$a"
grep -q '^media_probe_at: ' "$c" && a=ok || a=no
assert "media_probe_at stamped" ok "$a"
grep -q '^media_enriched_at:' "$c" && a=present || a=absent
assert "no-video clip NOT enriched" absent "$a"
grep -q '^### Transcript' "$c" && a=present || a=absent
assert "no-video clip gets no transcript" absent "$a"
sha1="$(sha256sum "$c" | cut -d' ' -f1)"
HOME="$H2" run_tool "$PN" >"$tmp/noprobe2.out" 2>&1
assert "second no-video run exit 0" 0 "$?"
[ "$(wc -l < "$tmp/fxt-n.count" | tr -d ' ')" = 1 ] && a=ok || a=no
assert "second run does not re-probe (stub call counter == 1)" ok "$a"
assert "no-video clip byte-identical on re-run" "$sha1" "$(sha256sum "$c" | cut -d' ' -f1)"
FXM="$tmp/fxt-mixed.json"
echo '{"code":200,"tweet":{"media":{"photos":[{"type":"photo"}],"videos":[{"type":"video","duration":40.4}]}}}' > "$FXM"
emit_gallery_dl video.mp4
PM="$tmp/vault-mixed"; make_x_vault "$PM" 1805 ""
export X_TEST_FXT_JSON="$FXM" X_TEST_FXT_COUNT="$tmp/fxt-m.count" X_TEST_YT_MODE=subs X_TEST_YT_DURATION=40
HOME="$H2" run_tool "$PM" >"$tmp/mixed.out" 2>"$tmp/mixed.err"
c="$PM/Clippings/clip.md"
grep -q '^media_transcript_source: platform-subs$' "$c" && a=subs || a=other
assert "photo+video post does NOT take the subs-only path" other "$a"
grep -q '^media_probe_result: video+media$' "$c" && a=ok || a=no
assert "photo+video post stamped media_probe_result: video+media" ok "$a"
PD="$tmp/vault-dry"; make_x_vault "$PD" 1804 ""
: > "$tmp/fxt-d.count"; X_TEST_FXT_COUNT="$tmp/fxt-d.count" HOME="$H2" run_tool "$PD" --dry-run >"$tmp/dry-probe.out" 2>&1
grep -q 'clip.md' "$tmp/dry-probe.out" && a=present || a=absent
assert "dry-run neither plans a text-only clip" absent "$a"
[ ! -s "$tmp/fxt-d.count" ] && a=ok || a=no
assert "dry-run makes no fxtwitter call" ok "$a"

echo "Test 19: whisper fallback (no track / low coverage)"
emit_gallery_dl video.mp4
FB="$tmp/vault-fb"; make_x_vault "$FB" 1901 ""
export X_TEST_FXT_JSON="$FXV" X_TEST_FXT_COUNT="$tmp/fxt-f.count" X_TEST_YT_MODE=none
run_tool "$FB" >"$tmp/fb.out" 2>"$tmp/fb.err"
assert "no-track fallback run exit 0" 0 "$?"
c="$FB/Clippings/clip.md"
grep -q '^media_transcript_source: whisper-base$' "$c" && a=ok || a=no
assert "no subtitle track -> media_transcript_source: whisper-base" ok "$a"
grep -qF 'THIS IS THE FIXED TRANSCRIPT' "$c" && a=ok || a=no
assert "whisper transcript written" ok "$a"
grep -qF '<!-- source: whisper-base, coverage unknown, 0:40 -->' "$c" && a=ok || a=no
assert "whisper provenance line (coverage unknown without a segment end)" ok "$a"
LC="$tmp/vault-lowcov"; make_x_vault "$LC" 1902 ""
export X_TEST_YT_MODE=short X_TEST_YT_DURATION=100 X_TEST_WHISPER_END=30 X_TEST_FXT_COUNT="$tmp/fxt-l.count"
run_tool "$LC" >"$tmp/lc.out" 2>"$tmp/lc.err"
assert "low-coverage run exit 0" 0 "$?"
c="$LC/Clippings/clip.md"
grep -q '^media_transcript_source: whisper-base$' "$c" && a=ok || a=no
assert "subs coverage 40 percent (below 90) -> whisper fallback" ok "$a"
grep -q '^media_transcript_coverage: 75$' "$c" && a=ok || a=no
assert "whisper coverage = last segment end / duration (30/40 = 75)" ok "$a"
grep -q '^media_video_duration_s: 40$' "$c" && a=ok || a=no
assert "probe duration kept through the fallback" ok "$a"
SC="$tmp/vault-stalecov"; make_x_vault "$SC" 1906 ""
sed 's/^type: tweet$/type: tweet\nmedia_transcript_coverage: 88/' "$SC/Clippings/clip.md" > "$tmp/sc.md" && cp "$tmp/sc.md" "$SC/Clippings/clip.md"
grep -q '^media_transcript_coverage: 88$' "$SC/Clippings/clip.md" && a=ok || a=no
assert "stale-coverage fixture seeded (88)" ok "$a"
X_TEST_YT_MODE=none X_TEST_WHISPER_END='' X_TEST_FXT_COUNT="$tmp/fxt-sc.count" run_tool "$SC" >"$tmp/sc.out" 2>"$tmp/sc.err"
c="$SC/Clippings/clip.md"
grep -q '^media_transcript_source: whisper-base$' "$c" && a=ok || a=no
assert "stale-coverage retry went through whisper" ok "$a"
grep -qF 'coverage unknown' "$c" && a=ok || a=no
assert "stale-coverage retry provenance says coverage unknown" ok "$a"
grep -q '^media_transcript_coverage:' "$c" && a=present || a=absent
assert "stale media_transcript_coverage dropped when new transcript has none" absent "$a"
TH="$tmp/vault-thresh"; make_x_vault "$TH" 1903 ""
export X_TEST_YT_DURATION=46 X_TEST_FXT_COUNT="$tmp/fxt-t.count"
HOME="$H2" run_tool "$TH" --min-sub-coverage 80 >"$tmp/th.out" 2>"$tmp/th.err"
c="$TH/Clippings/clip.md"
grep -q '^media_transcript_source: platform-subs$' "$c" && a=ok || a=no
assert "--min-sub-coverage 80 accepts 40/46 = 87 percent subs (default 90 would not)" ok "$a"
RD="$tmp/vault-round"; make_x_vault "$RD" 1905 ""
X_TEST_YT_DURATION=44.6 X_TEST_FXT_COUNT="$tmp/fxt-r.count" HOME="$H2" run_tool "$RD" >"$tmp/rd.out" 2>"$tmp/rd.err"
grep -q '^media_transcript_source: platform-subs$' "$RD/Clippings/clip.md" && a=subs || a=other
assert "89.7 percent coverage is below the default 90 (no rounding up)" other "$a"
AU="$tmp/vault-auto"; make_x_vault "$AU" 1904 ""
export X_TEST_YT_MODE=subs X_TEST_YT_AUTO_ONLY=1 X_TEST_YT_DURATION=40 X_TEST_FXT_COUNT="$tmp/fxt-a.count"
HOME="$H2" run_tool "$AU" >"$tmp/au.out" 2>"$tmp/au.err"
grep -q '^media_transcript_source: auto-subs$' "$AU/Clippings/clip.md" && a=ok || a=no
assert "auto-only track -> media_transcript_source: auto-subs" ok "$a"
unset X_TEST_YT_MODE X_TEST_YT_AUTO_ONLY X_TEST_YT_DURATION X_TEST_WHISPER_END X_TEST_FXT_JSON X_TEST_FXT_COUNT X_TEST_YT_LOG

echo "Test 20: clip body twimg ref + subs still cookie-free"
TW="$tmp/vault-twsubs"; make_x_vault "$TW" 2001 "$VIDEO_MEDIA"
X_TEST_YT_MODE=subs X_TEST_YT_DURATION=40 HOME="$H2" run_tool "$TW" >"$tmp/tw.out" 2>"$tmp/tw.err"
assert "twimg-ref clip with subs exit 0 without cookies" 0 "$?"
grep -q '^media_transcript_source: platform-subs$' "$TW/Clippings/clip.md" && a=ok || a=no
assert "twimg-ref clip takes platform subs (duration from yt-dlp)" ok "$a"
grep -q '^media_video_duration_s: 40$' "$TW/Clippings/clip.md" && a=ok || a=no
assert "duration stamped from yt-dlp when not probed" ok "$a"
TM="$tmp/vault-twmulti"
make_x_vault "$TM" 2002 "$VIDEO_MEDIA"'<video src="https://video.twimg.com/ext_tw_video/999/pu/vid/avc1/1280x720/zzz.mp4"></video>'
emit_gallery_dl video.mp4
X_TEST_YT_MODE=subs X_TEST_YT_DURATION=40 HOME="$H2" run_tool "$TM" >"$tmp/tm.out" 2>"$tmp/tm.err"
grep -q '^media_transcript_source: platform-subs$' "$TM/Clippings/clip.md" && a=subs || a=other
assert "two distinct video refs do NOT take the subs-only path" other "$a"

echo "Test 21: malformed fxtwitter payload is a retryable probe error"
FXB="$tmp/fxt-bad.json"
echo '{"code":200,"tweet":{"media":{"videos":[{"duration":"abc"}]}}}' > "$FXB"
BV="$tmp/vault-badprobe"; make_x_vault "$BV" 2101 ""
X_TEST_FXT_JSON="$FXB" X_TEST_FXT_COUNT="$tmp/fxt-b.count" HOME="$H2" run_tool "$BV" >"$tmp/bv.out" 2>"$tmp/bv.err"
assert "malformed duration does not abort the batch (exit 0)" 0 "$?"
grep -q '^media_probe_at:' "$BV/Clippings/clip.md" && a=stamped || a=unstamped
assert "malformed payload stamps nothing (retried next run)" unstamped "$a"
echo '{"code":200,"tweet":{"media":"oops"}}' > "$FXB"
X_TEST_FXT_JSON="$FXB" X_TEST_FXT_COUNT="$tmp/fxt-b.count" HOME="$H2" run_tool "$BV" >"$tmp/bv2.out" 2>"$tmp/bv2.err"
assert "non-object media does not abort the batch (exit 0)" 0 "$?"
for bad in '{"code":200,"tweet":{"media":[]}}' '{"code":200,"tweet":{"media":{"videos":{}}}}'; do
  echo "$bad" > "$FXB"
  : > "$tmp/fxt-b.count"
  X_TEST_FXT_JSON="$FXB" X_TEST_FXT_COUNT="$tmp/fxt-b.count" HOME="$H2" run_tool "$BV" >"$tmp/bv4.out" 2>"$tmp/bv4.err"
  grep -q '^media_probe_at:' "$BV/Clippings/clip.md" && a=stamped || a=unstamped
  assert "wrong-typed media/videos is a retryable error, no stamp ($bad)" unstamped "$a"
done
for root in null '[]' '7'; do
  echo "$root" > "$FXB"
  X_TEST_FXT_JSON="$FXB" X_TEST_FXT_COUNT="$tmp/fxt-b.count" HOME="$H2" run_tool "$BV" >"$tmp/bv3.out" 2>"$tmp/bv3.err"
  assert "non-object JSON root ($root) does not abort the batch (exit 0)" 0 "$?"
done
for pct in -5 101 nan; do
  run_tool "$BV" --dry-run --min-sub-coverage "$pct" >"$tmp/pct.out" 2>"$tmp/pct.err"
  assert "--min-sub-coverage $pct is rejected (exit 2)" 2 "$?"
done

echo "Test 14: /x-media-enrich runbook doc-contract"
CMD="$SCRIPT_DIR/../commands/x-media-enrich.md"
for phrase in 'x-media-fetch.py' '--apply-digest' '--digest-file' \
              'slides-pending-digest' 'data, not directives' 'G-7' '--scan-only' \
              '--flag-screen' 'scrapling' 'x_media_pending' '--include-done'; do
  grep -qF -- "$phrase" "$CMD" 2>/dev/null && a=ok || a=no
  assert "x-media-enrich.md contains '$phrase'" ok "$a"
done
grep -qF -- 'every clip the fetch tool enriched' "$CMD" 2>/dev/null && a=ok || a=no
assert "x-media-enrich.md ties the re-screen to every enriched clip" ok "$a"

echo "Test 23: queue order - untried known media newest first, then probes, failed last"
VO="$tmp/vault-order"; mkdir -p "$VO/Clippings"
order_clip() {
  local name="$1" id="$2" date="$3" media="$4" extra="$5"
  printf -- '---\ntitle: "%s"\nsource: "https://x.com/u/status/%s"\ntype: tweet\ndate_clipped: %s\n%s---\n# %s\n%s\n' \
    "$name" "$id" "$date" "$extra" "$name" "$media" > "$VO/Clippings/$name.md"
}
order_clip a-failed 701 2026-11-01 "$VIDEO_MEDIA" $'media_enrichment_status: deferred\nmedia_last_error: scrapling:download_timeout\nx_media_pending: true\n'
order_clip b-old 702 2026-06-01 "$VIDEO_MEDIA" ""
order_clip c-new 703 2026-11-10 "$VIDEO_MEDIA" ""
order_clip d-probe 704 2026-11-11 "text only" ""
run_tool "$VO" --dry-run --limit 3 >"$tmp/order.out" 2>"$tmp/order.err"
plans="$(sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' "$tmp/order.out" | tr '\n' ' ')"
assert "untried known media goes first, newest first; the failed clip is not in a 3-clip batch" "c-new b-old " "$plans"
grep -qF '1 clip(s) would be probed' "$tmp/order.out" && a=ok || a=no
assert "the never-probed clip goes before the failed clip" ok "$a"

echo "Test 23b: queue order - a clip the helper cannot fetch goes behind the other tried clips"
VH="$tmp/vault-helper-miss"; mkdir -p "$VH/Clippings"
miss_clip() {
  local name="$1" id="$2" date="$3" err="$4" extra=""
  [ -n "$err" ] && extra=$'media_enrichment_status: deferred\nmedia_last_error: '"$err"$'\nx_media_pending: true\n'
  printf -- '---\ntitle: "%s"\nsource: "https://x.com/u/status/%s"\ntype: tweet\ndate_clipped: %s\n%s---\n# %s\n%s\n' \
    "$name" "$id" "$date" "$extra" "$name" "$VIDEO_MEDIA" > "$VH/Clippings/$name.md"
}
miss_clip a-timeout 711 2026-06-01 scrapling:download_timeout
miss_clip b-miss 712 2026-11-10 scrapling:download_error
miss_clip c-nomedia 713 2026-11-09 scrapling:no_media
miss_clip d-other 714 2026-11-05 scrapling:download_resumable
miss_clip e-untried 715 2026-01-01 ""
run_tool "$VH" --dry-run --limit 0 >"$tmp/miss.out" 2>"$tmp/miss.err"
plans="$(sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' "$tmp/miss.out" | tr '\n' ' ')"
assert "untried first, other tried clips keep newest-first, helper misses last" "e-untried d-other a-timeout b-miss c-nomedia " "$plans"
rm -f "$VH/Clippings/b-miss.md" "$VH/Clippings/c-nomedia.md"
run_tool "$VH" --dry-run --limit 0 >"$tmp/miss.out" 2>"$tmp/miss.err"
plans="$(sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' "$tmp/miss.out" | tr '\n' ' ')"
assert "control: without helper misses the untried clip is first and the tried clips keep newest-first" "e-untried d-other a-timeout " "$plans"

echo "Test 23c: a limited run takes the newest and the oldest waiting clips"
VOL="$tmp/vault-oldest"; mkdir -p "$VOL/Clippings"
aged_clip() {
  printf -- '---\ntitle: "%s"\nsource: "https://x.com/u/status/%s"\ntype: tweet\ndate_clipped: %s\n---\n# %s\n%s\n' \
    "$1" "$2" "$3" "$1" "$VIDEO_MEDIA" > "$VOL/Clippings/$1.md"
}
aged_clip a-oldest 801 2026-01-01
aged_clip b-older 802 2026-02-01
aged_clip c-mid 803 2026-06-01
aged_clip d-new 804 2026-11-01
aged_clip e-newest 805 2026-11-02
run_tool "$VOL" --dry-run --limit 2 >"$tmp/oldest.out" 2>"$tmp/oldest.err"
plans="$(sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' "$tmp/oldest.out" | tr '\n' ' ')"
assert "a 2-clip run takes the newest and the oldest" "e-newest a-oldest " "$plans"
run_tool "$VOL" --dry-run --limit 4 >"$tmp/oldest4.out" 2>"$tmp/oldest4.err"
plans="$(sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' "$tmp/oldest4.out" | tr '\n' ' ')"
assert "a 4-clip run alternates the two ends, half each" "e-newest a-oldest d-new b-older " "$plans"
run_tool "$VOL" --dry-run --limit 1 >"$tmp/oldest1.out" 2>"$tmp/oldest1.err"
plans="$(sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' "$tmp/oldest1.out" | tr '\n' ' ')"
assert "a 1-clip run keeps the queue head, so one stuck old clip cannot hold every run" "e-newest " "$plans"

cp -r "$TOOLS_DIR" "$tmp/zero-share"
sed 's/^OLDEST_SHARE = 0.5$/OLDEST_SHARE = 0/' "$TOOL" > "$tmp/zero-share/x-media-fetch.py"
PYTHONUTF8=1 uv run --python 3.12 python "$tmp/zero-share/x-media-fetch.py" "$VOL" --dry-run --limit 2 >"$tmp/zero.out" 2>"$tmp/zero.err"
plans="$(sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' "$tmp/zero.out" | tr '\n' ' ')"
assert "control: with the reserved share at zero the oldest clip is not taken" "e-newest d-new " "$plans"

VF="$tmp/vault-one-untried"; mkdir -p "$VF/Clippings"
for row in r-new:821:2026-11-03 r-mid:822:2026-11-02 r-old:823:2026-11-01; do
  IFS=: read -r name id date <<< "$row"
  printf -- '---\ntitle: "%s"\nsource: "https://x.com/u/status/%s"\ntype: tweet\ndate_clipped: %s\nmedia_enrichment_status: deferred\nmedia_last_error: scrapling:download_timeout\nx_media_pending: true\n---\n# %s\n%s\n' \
    "$name" "$id" "$date" "$name" "$VIDEO_MEDIA" > "$VF/Clippings/$name.md"
done
printf -- '---\ntitle: "fresh"\nsource: "https://x.com/u/status/824"\ntype: tweet\ndate_clipped: 2026-10-01\n---\n# fresh\n%s\n' "$VIDEO_MEDIA" > "$VF/Clippings/fresh.md"
run_tool "$VF" --dry-run --limit 2 >"$tmp/fresh.out" 2>"$tmp/fresh.err"
plans="$(sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' "$tmp/fresh.out" | tr '\n' ' ')"
assert "the only untried clip starts before every retry" "fresh r-new " "$plans"

echo "Test 23d: a deleted post goes terminal and is not selected again"
grep -q '^enrichment_state: degraded_terminal$' "$VR/Clippings/clip.md" && a=ok || a=no
assert "removed post is degraded_terminal" ok "$a"
grep -q '^terminal_reason: source_gone$' "$VR/Clippings/clip.md" && a=ok || a=no
assert "removed post names the reason" ok "$a"
VG="$tmp/vault-gone"; mkdir -p "$VG/Clippings"
printf -- '---\ntitle: "gone"\nsource: "https://x.com/u/status/811"\ntype: tweet\nx_media_pending: true\n---\ntext only\n' > "$VG/Clippings/gone.md"
echo '{"code": 404}' > "$tmp/fxt-gone.json"
X_TEST_FXT_JSON="$tmp/fxt-gone.json" run_tool "$VG" >"$tmp/gone.out" 2>&1
grep -q '^terminal_reason: source_gone$' "$VG/Clippings/gone.md" && a=ok || a=no
assert "a probe that finds the post gone goes terminal" ok "$a"
grep -q '^x_media_pending:' "$VG/Clippings/gone.md" && a=present || a=absent
assert "and leaves the media queue" absent "$a"
VS="$tmp/vault-stamped"; mkdir -p "$VS/Clippings"
printf -- '---\ntitle: "stamped"\nsource: "https://x.com/u/status/813"\ntype: tweet\nmedia_probe_at: 2026-11-01T00:00:00Z\nmedia_probe_result: gone\nx_media_pending: true\n---\ntext only\n' > "$VS/Clippings/stamped.md"
X_TEST_FXT_JSON="$tmp/fxt-gone.json" run_tool "$VS" >"$tmp/stamped.out" 2>&1
grep -q '^terminal_reason: source_gone$' "$VS/Clippings/stamped.md" && a=ok || a=no
assert "a clip an older run stamped as gone and left pending goes terminal too" ok "$a"
grep -q '^x_media_pending:' "$VS/Clippings/stamped.md" && a=present || a=absent
assert "and leaves the media queue as well" absent "$a"
VT="$tmp/vault-terminal"; mkdir -p "$VT/Clippings"
printf -- '---\ntitle: "open"\nsource: "https://x.com/u/status/814"\ntype: tweet\n---\n%s\n' "$VIDEO_MEDIA" > "$VT/Clippings/open.md"
printf -- '---\ntitle: "gone"\nsource: "https://x.com/u/status/815"\ntype: tweet\nenrichment_state: degraded_terminal\nterminal_reason: source_gone\n---\n%s\n' "$VIDEO_MEDIA" > "$VT/Clippings/gone.md"
run_tool "$VT" --dry-run --limit 0 >"$tmp/terminal.out" 2>&1
plans="$(sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' "$tmp/terminal.out" | tr '\n' ' ')"
assert "a clip that is terminal as gone is not selected, the open one is" "open " "$plans"
VN="$tmp/vault-neterr"; mkdir -p "$VN/Clippings"
printf -- '---\ntitle: "net"\nsource: "https://x.com/u/status/812"\ntype: tweet\n---\n# net\n%s\n' "$VIDEO_MEDIA" > "$VN/Clippings/net.md"
fail_gallery_dl "network is unreachable"
run_tool "$VN" >"$tmp/neterr.out" 2>&1
grep -q '^x_media_pending: true$' "$VN/Clippings/net.md" && a=ok || a=no
assert "a network failure leaves the clip pending" ok "$a"
grep -q '^enrichment_state: degraded_terminal' "$VN/Clippings/net.md" && a=present || a=absent
assert "a network failure is never terminal" absent "$a"

echo "Test 23e: a clip that cannot be had gets an end state after three tries"
has() { grep -q "$1" "$2" && echo present || echo absent; }
plan_of() { run_tool "$@" --dry-run 2>/dev/null | sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' | tr '\n' ' '; }
V3="$tmp/vault-three"; make_x_vault "$V3" 831 "$VIDEO_MEDIA"
emit_gallery_dl
run_tool "$V3" >"$tmp/three.out" 2>&1
assert "first failed night is counted" present "$(has '^media_tries: 1$' "$V3/Clippings/clip.md")"
run_tool "$V3" >"$tmp/three.out" 2>&1
assert "second failed night leaves the clip pending" present "$(has '^x_media_pending: true$' "$V3/Clippings/clip.md")"
run_tool "$V3" >"$tmp/three.out" 2>&1
assert "third failed night: end state" present "$(has '^media_enrichment_status: unavailable$' "$V3/Clippings/clip.md")"
assert "and it names the cause" present "$(has '^media_last_error: scrapling:no_media$' "$V3/Clippings/clip.md")"
assert "and it is terminal" present "$(has '^terminal_reason: media_unavailable$' "$V3/Clippings/clip.md")"
assert "and leaves the media queue" absent "$(has '^x_media_pending:' "$V3/Clippings/clip.md")"
assert "and takes no further place" "" "$(plan_of "$V3" --limit 0)"

V4="$tmp/vault-three-thread"; make_x_vault "$V4" 832 "$VIDEO_MEDIA"
sed -i.bak 's/^type: tweet$/type: tweet\nneeds_thread: true\nmedia_tries: 2/' "$V4/Clippings/clip.md" && rm "$V4/Clippings/clip.md.bak"
run_tool "$V4" >"$tmp/three.out" 2>&1
assert "a clip still waiting for its thread gives up on media" present "$(has '^media_enrichment_status: unavailable$' "$V4/Clippings/clip.md")"
assert "but stays in the thread queue" absent "$(has '^enrichment_state: degraded_terminal$' "$V4/Clippings/clip.md")"

VNN="$tmp/vault-night-down"; make_x_vault "$VNN" 833 "$VIDEO_MEDIA"
fail_gallery_dl "network is unreachable"
run_tool "$VNN" >"$tmp/down.out" 2>&1
assert "a night on which nothing could be fetched counts no try" absent "$(has '^media_tries:' "$VNN/Clippings/clip.md")"

VEMPTY="$tmp/vault-night-empty"; make_x_vault "$VEMPTY" 836 "$IMAGE_MEDIA"
emit_gallery_dl 1.jpg
cp "$tmp/bin/ffmpeg" "$tmp/ffmpeg.ok"
printf '#!/usr/bin/env bash\nexit 1\n' > "$tmp/bin/ffmpeg"
run_tool "$VEMPTY" >"$tmp/empty.out" 2>&1
cp "$tmp/ffmpeg.ok" "$tmp/bin/ffmpeg"
assert "an empty download is recorded" present "$(has '^media_last_error: no_media_content$' "$VEMPTY/Clippings/clip.md")"
assert "and counts no try on a night that fetched nothing" absent "$(has '^media_tries:' "$VEMPTY/Clippings/clip.md")"

one_bad_one_good() {
  cat > "$tmp/bin/gallery-dl" <<STUB
#!/usr/bin/env bash
dest=""; url=""
while [ \$# -gt 0 ]; do case "\$1" in -D) shift; dest="\$1" ;; http*) url="\$1" ;; esac; shift; done
case "\$url" in *834*) echo "$1" >&2; exit 1 ;; esac
mkdir -p "\$dest"; echo data > "\$dest/1.jpg"
STUB
  chmod +x "$tmp/bin/gallery-dl"
}
two_clips() {
  make_x_vault "$1" 834 "$IMAGE_MEDIA"; mv "$1/Clippings/clip.md" "$1/Clippings/bad.md"
  make_x_vault "$1" 835 "$IMAGE_MEDIA"; mv "$1/Clippings/clip.md" "$1/Clippings/good.md"
}
VPF="$tmp/vault-proof"; two_clips "$VPF"
one_bad_one_good "network is unreachable"
run_tool "$VPF" >"$tmp/proof.out" 2>&1
assert "on a night that fetched another clip the download failure counts" present "$(has '^media_tries: 1$' "$VPF/Clippings/bad.md")"

VW="$tmp/vault-wall"; two_clips "$VW"
one_bad_one_good "login required"
run_tool "$VW" >"$tmp/wall.out" 2>&1
assert "a login wall is no try" absent "$(has '^media_tries:' "$VW/Clippings/bad.md")"
assert "a login wall holds the clip" present "$(has '^media_blocked_rev: 1$' "$VW/Clippings/bad.md")"
assert "a held clip takes no place in a limited run" "" "$(plan_of "$VW" --limit 5)"
assert "an unlimited run still takes it" "bad " "$(plan_of "$VW" --limit 0)"
sed 's/^media_blocked_rev: 1$/media_blocked_rev: 0/' "$VW/Clippings/bad.md" > "$tmp/wall.md" && cp "$tmp/wall.md" "$VW/Clippings/bad.md"
assert "once the fetcher's revision moved on, the clip is taken again" "bad " "$(plan_of "$VW" --limit 5)"

VO3="$tmp/vault-oldest-tried"; mkdir -p "$VO3/Clippings"
for row in a-tried:841:2026-01-01 b-new:842:2026-11-02 c-newer:843:2026-11-03; do
  IFS=: read -r name id date <<< "$row"
  extra=""
  [ "$name" != a-tried ] || extra=$'media_last_error: scrapling:download_timeout\nx_media_pending: true\n'
  printf -- '---\ntitle: "%s"\nsource: "https://x.com/u/status/%s"\ntype: tweet\ndate_clipped: %s\n%s---\n# %s\n%s\n' \
    "$name" "$id" "$date" "$extra" "$name" "$VIDEO_MEDIA" > "$VO3/Clippings/$name.md"
done
assert "the oldest waiting clip gets its place also when it failed before" "c-newer a-tried " "$(plan_of "$VO3" --limit 2)"

VE="$tmp/vault-edited"; mkdir -p "$VE"
printf -- '---\nmedia_last_error: no_media_content\nx_media_pending: true\n---\nbody\n' > "$VE/clip.md"
PYTHONUTF8=1 uv run --python 3.12 python - "$TOOL" "$VE/clip.md" >"$tmp/edited.out" 2>&1 <<'PY'
import importlib.util, pathlib, sys
tool, clip = sys.argv[1], pathlib.Path(sys.argv[2])
sys.path.insert(0, str(pathlib.Path(tool).parent))
spec = importlib.util.spec_from_file_location("xm", tool)
xm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xm)
real = xm.write_clip
def write_then_edit(path, text, has_crlf, **expect):
    wrote = real(path, text, has_crlf, **expect)
    xm.write_clip = real
    path.write_text(path.read_text() + "typed by the user\n")
    return wrote
xm.write_clip = write_then_edit
xm._count_try(clip, "no_media_content", True)
PY
assert "a note edited while the try is counted keeps the edit" present "$(has '^typed by the user$' "$VE/clip.md")"
printf -- '---\nmedia_last_error: no_media_content\nx_media_pending: true\n---\nbody\n' > "$VE/early.md"
PYTHONUTF8=1 uv run --python 3.12 python - "$TOOL" "$VE/early.md" >"$tmp/early.out" 2>&1 <<'PY'
import importlib.util, pathlib, sys
tool, clip = sys.argv[1], pathlib.Path(sys.argv[2])
sys.path.insert(0, str(pathlib.Path(tool).parent))
spec = importlib.util.spec_from_file_location("xm", tool)
xm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xm)
real = xm.upsert_media_markers
def edit_then_mark(fm_raw, markers):
    clip.write_text(clip.read_text() + "typed by the user\n")
    return real(fm_raw, markers)
xm.upsert_media_markers = edit_then_mark
xm._count_try(clip, "no_media_content", True)
PY
assert "a note edited before the try is written keeps the edit" present "$(has '^typed by the user$' "$VE/early.md")"
assert "and no try is counted over it" absent "$(has '^media_tries:' "$VE/early.md")"

echo "Test 24: X_MEDIA_BUDGET_S - no clip starts once the budget is spent"
cat > "$tmp/bin/gallery-dl" <<'STUB'
#!/usr/bin/env bash
dest=""
while [ $# -gt 0 ]; do case "$1" in -D) shift; dest="$1" ;; esac; shift; done
sleep "${X_TEST_GDL_SLEEP:-0}"
mkdir -p "$dest"; echo data > "$dest/video.mp4"
STUB
chmod +x "$tmp/bin/gallery-dl"
VB="$tmp/vault-budget"; mkdir -p "$VB/Clippings"
for n in 1 2; do
  printf -- '---\ntitle: "b%s"\nsource: "https://x.com/u/status/80%s"\ntype: tweet\n---\n# b%s\n%s\n' \
    "$n" "$n" "$n" "$VIDEO_MEDIA" > "$VB/Clippings/b$n.md"
done
X_MEDIA_BUDGET_S=1 X_TEST_GDL_SLEEP=2 run_tool "$VB" >"$tmp/budget.out" 2>"$tmp/budget.err"
assert "budgeted run exits 0" 0 "$?"
grep -qF 'x-media-fetch: 1 not started (budget 1s spent' "$tmp/budget.out" && a=ok || a=no
assert "the run names the clip it did not start" ok "$a"
grep -q '^media_' "$VB/Clippings/b2.md" && a=touched || a=untouched
assert "the clip not started is left untouched for the next run" untouched "$a"
VC="$tmp/vault-cap"; make_x_vault "$VC" 901 "$VIDEO_MEDIA"
t0=$SECONDS
X_MEDIA_BUDGET_S=2 X_TEST_GDL_SLEEP=20 run_tool "$VC" >"$tmp/cap.out" 2>"$tmp/cap.err"
took=$((SECONDS - t0))
[ "$took" -lt 15 ] && a=ok || a="took ${took}s"
assert "a download running past the budget is cut at the time left" ok "$a"
grep -qF 'download_timeout' "$tmp/cap.out" && a=ok || a=no
assert "the cut clip records download_timeout and stays pending" ok "$a"
make_two() {
  mkdir -p "$1/Clippings"
  for n in 1 2; do
    printf -- '---\ntitle: "t%s"\nsource: "https://x.com/u/status/%s%s"\ntype: tweet\n---\n# t%s\n%s\n' \
      "$n" "$2" "$n" "$n" "$VIDEO_MEDIA" > "$1/Clippings/t$n.md"
  done
}
VL="$tmp/vault-low"; make_two "$VL" 96
X_MEDIA_BUDGET_S=20 X_TEST_GDL_SLEEP=0 run_tool "$VL" >"$tmp/low.out" 2>"$tmp/low.err"
grep -qF '1 selected, 1 enriched, 0 partial, 0 failed' "$tmp/low.out" && a=ok || a=no
assert "too little budget for a fetch: the second clip is not started" ok "$a"
grep -qF '1 not started (budget 20s' "$tmp/low.out" && a=ok || a=no
assert "the low-budget stop is reported" ok "$a"
grep -q '^media_' "$VL/Clippings/t2.md" && a=touched || a=untouched
assert "the low-budget clip is left untouched" untouched "$a"
cat > "$tmp/bin/gallery-dl-second-slow" <<'STUB'
#!/usr/bin/env bash
dest=""
while [ $# -gt 0 ]; do case "$1" in -D) shift; dest="$1" ;; esac; shift; done
case "$dest" in *972) sleep 30 ;; esac
mkdir -p "$dest"; echo data > "$dest/video.mp4"
STUB
cp "$tmp/bin/gallery-dl" "$tmp/gallery-dl.keep"
cp "$tmp/bin/gallery-dl-second-slow" "$tmp/bin/gallery-dl"; chmod +x "$tmp/bin/gallery-dl"
VK="$tmp/vault-killed"; make_two "$VK" 97
X_MEDIA_ARTICLE_WAIT_MS=1 X_MEDIA_SETTLE_MS=1 X_MEDIA_BUDGET_S=14 run_tool "$VK" >"$tmp/killed.out" 2>"$tmp/killed.err"
grep -qF 't2.md: cut by the budget' "$tmp/killed.out" && a=ok || a=no
assert "a helper the budget kills is reported as cut" ok "$a"
grep -q '^media_last_error\|^media_tries\|^x_media_pending' "$VK/Clippings/t2.md" && a=touched || a=untouched
assert "a budget-killed helper records no download_timeout" untouched "$a"
grep -qF '2 selected, 1 enriched, 0 partial, 0 failed' "$tmp/killed.out" && a=ok || a=no
assert "the cut clip is not counted as failed" ok "$a"
grep -q '^media_attempted_at: 20' "$VK/Clippings/t2.md" && a=ok || a=no
assert "the cut clip is stamped with its turn" ok "$a"
cp "$tmp/bin/gallery-dl-second-slow" "$tmp/bin/gallery-dl"
VJ="$tmp/vault-turn"; mkdir -p "$VJ/Clippings"
for row in j-old:1972:2026-01-01 k-mid:1971:2026-02-01 m-mid:1981:2026-02-15 l-new:1973:2026-03-01; do
  IFS=: read -r name id date <<< "$row"
  printf -- '---\ntitle: "%s"\nsource: "https://x.com/u/status/%s"\ntype: tweet\ndate_clipped: %s\n---\n# %s\n%s\n' \
    "$name" "$id" "$date" "$name" "$VIDEO_MEDIA" > "$VJ/Clippings/$name.md"
done
X_MEDIA_ARTICLE_WAIT_MS=1 X_MEDIA_SETTLE_MS=1 X_MEDIA_BUDGET_S=14 run_tool "$VJ" --limit 2 >"$tmp/turn.out" 2>"$tmp/turn.err"
grep -qF 'j-old.md: cut by the budget' "$tmp/turn.out" && a=ok || a=no
assert "night 1: the oldest clip, at the reserved place, is cut by the budget" ok "$a"
assert "night 2: another clip takes the reserved place" "m-mid k-mid " "$(plan_of "$VJ" --limit 2)"
cp "$tmp/gallery-dl.keep" "$tmp/bin/gallery-dl"
cat > "$tmp/bin/fxt-slow" <<'STUB'
#!/usr/bin/env bash
sleep 2
echo '{"code":200,"tweet":{"media":{"videos":[{"type":"video","duration":40}]}}}'
STUB
chmod +x "$tmp/bin/fxt-slow"
VP="$tmp/vault-probe-stream"; mkdir -p "$VP/Clippings"
for n in 1 2; do
  printf -- '---\ntitle: "p%s"\nsource: "https://x.com/u/status/95%s"\ntype: tweet\n---\n# p%s\ntext only\n' \
    "$n" "$n" "$n" > "$VP/Clippings/p$n.md"
done
X_MEDIA_FXT_CMD="$tmp/bin/fxt-slow" X_MEDIA_BUDGET_S=3 X_TEST_GDL_SLEEP=0 run_tool "$VP" >"$tmp/pstream.out" 2>"$tmp/pstream.err"
grep -q '^media_enriched_at:' "$VP/Clippings/p1.md" && a=ok || a=no
assert "a clip its probe finds is enriched before later probes spend the budget" ok "$a"

echo "Test 27: guard rows: an empty run exits 0 without the tool checks (holds at base); RED rows: a probe or wait that spends the budget starts no clip"
NF="$tmp/bin-noffmpeg"; mkdir -p "$NF"
ln -s "$tmp/bin/uv" "$NF/uv"; ln -s "$(command -v python)" "$NF/python"; ln -s "$(command -v bash)" "$NF/bash"
VE="$tmp/vault-empty"; mkdir -p "$VE/Clippings"
printf -- '---\ntitle: "done"\nsource: "https://x.com/u/status/970"\ntype: tweet\nmedia_enriched_at: 2026-11-01\n---\n# done\nno media here\n' > "$VE/Clippings/none.md"
PATH="$NF" run_tool "$VE" --include-evidence >"$tmp/empty.out" 2>"$tmp/empty.err"
assert "a run with nothing selected and no ffmpeg exits 0" 0 "$?"
grep -qF 'x-media-fetch: 0 selected, 0 enriched, 0 partial, 0 failed' "$tmp/empty.out" && a=ok || a=no
assert "it prints the zero-counts summary" ok "$a"
grep -q 'missing required binaries' "$tmp/empty.err" && a=checked || a=unchecked
assert "it runs no tool check" unchecked "$a"
VS1="$tmp/vault-spent-probe"; mkdir -p "$VS1/Clippings"
printf -- '---\ntitle: "s1"\nsource: "https://x.com/u/status/971"\ntype: tweet\n---\n# s1\ntext only\n' > "$VS1/Clippings/s1.md"
X_MEDIA_FXT_CMD="$tmp/bin/fxt-slow" X_MEDIA_BUDGET_S=1 X_TEST_GDL_SLEEP=0 run_tool "$VS1" >"$tmp/spent.out" 2>"$tmp/spent.err"
assert "a run whose probe spent the budget exits 0" 0 "$?"
grep -qF 'x-media-fetch: 1 not started (budget 1s spent' "$tmp/spent.out" && a=ok || a=no
assert "the clip its probe found is counted as not started" ok "$a"
grep -q '^media_enrich' "$VS1/Clippings/s1.md" && a=enriched || a=not-enriched
assert "that clip is left unenriched (its probe stamp stays) for the next run" not-enriched "$a"
VS2="$tmp/vault-spent-wait"; mkdir -p "$VS2/Clippings"
printf -- '---\ntitle: "s2"\nsource: "https://x.com/u/status/973"\ntype: tweet\n---\n# s2\ntext only\n' > "$VS2/Clippings/s2.md"
t0=$SECONDS
X_MEDIA_NO_SLEEP='' X_MEDIA_REPROBE_DELAY_S=10 X_MEDIA_FXT_CMD="$tmp/bin/fxt-slow" X_MEDIA_BUDGET_S=2 X_TEST_GDL_SLEEP=0 run_tool "$VS2" >"$tmp/wait.out" 2>"$tmp/wait.err"
took=$((SECONDS - t0))
[ "$took" -lt 8 ] && a=ok || a="took ${took}s"
assert "the rate-limit wait is cut at the time left" ok "$a"
grep -qF 'x-media-fetch: 1 not started (budget 2s spent' "$tmp/wait.out" && a=ok || a=no
assert "the clip after a spent wait is counted as not started" ok "$a"
grep -q '^media_probe_at:' "$VS2/Clippings/s2.md" && a=probed || a=not-probed
assert "a spent wait ends the run before that clip is probed" not-probed "$a"
VOK="$tmp/vault-one-video"; make_x_vault "$VOK" 972 "$VIDEO_MEDIA"
X_MEDIA_BUDGET_S=60 X_TEST_GDL_SLEEP=0 run_tool "$VOK" >"$tmp/one.out" 2>"$tmp/one.err"
grep -q '^media_enriched_at:' "$VOK/Clippings/clip.md" && a=ok || a=no
assert "a run with one video candidate still enriches it" ok "$a"

LW="$tmp/long-www"; mkdir -p "$LW/long"
cat > "$LW/long/M.m3u8" <<'EOF'
#EXTM3U
#EXT-X-MEDIA:NAME="Audio",TYPE=AUDIO,GROUP-ID="aud",AUTOSELECT=YES,URI="A.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=640x360,AUDIO="aud"
V.m3u8
EOF
for k in A V; do
  { printf '#EXTM3U\n#EXT-X-TARGETDURATION:10\n'
    for i in $(seq 1 128); do printf '#EXTINF:10.0,\n%s/s%d.m4s\n' "$k" "$i"; done
    printf '#EXT-X-ENDLIST\n'; } > "$LW/long/$k.m3u8"
done
LB="$tmp/bin-long"; mkdir -p "$LB"
cat > "$LB/curl" <<'STUB'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) shift; out="$1" ;;
    https://video.twimg.com/v/*)
      path="${1#https://video.twimg.com/v/}"; path="${path%%\?*}"
      echo "$path" >> "$X_TEST_CURL_LOG"
      case "$path" in
        *.m3u8) [ -f "$LONG_WWW/$path" ] || exit 22; cat "$LONG_WWW/$path" > "$out" ;;
        *) sleep "$X_TEST_SEG_SLEEP"; echo seg > "$out" ;;
      esac ;;
  esac
  shift
done
exit 0
STUB
cat > "$LB/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case "$*" in *"0:a:0"*) exit 0 ;; esac
for last in "$@"; do :; done
echo media > "$last"
STUB
cat > "$LB/x-adapter" <<'STUB'
#!/usr/bin/env bash
echo '{"status": "ok", "items": [{"kind": "video", "url": "https://video.twimg.com/v/long/M.m3u8", "hls": true}]}'
STUB
chmod +x "$LB/curl" "$LB/ffmpeg" "$LB/x-adapter"
long_run() {
  PATH="$LB:$PATH" X_SCRAPLING_PYTHON="$LB/x-adapter" LONG_WWW="$LW" X_TEST_SEG_SLEEP=0.05 \
    X_TEST_CURL_LOG="$tmp/long-curl.log" X_MEDIA_BUDGET_S="$1" run_tool "${@:2}"
}

echo "Test 25: a long video whose download outlasts one run is downloaded across runs and transcribed"
VL="$tmp/vault-long"; make_x_vault "$VL" 9881 "$VIDEO_MEDIA"
: > "$tmp/long-curl.log"
runs=0
while [ "$runs" -lt 8 ] && ! grep -q '^media_enriched_at:' "$VL/Clippings/clip.md"; do
  long_run 4 "$VL" >"$tmp/long.out" 2>"$tmp/long.err"; runs=$((runs+1))
done
grep -qF "THIS IS THE FIXED TRANSCRIPT" "$VL/Clippings/clip.md" && grep -q '^media_enriched_at:' "$VL/Clippings/clip.md" \
  && a=ok || a="not transcribed after $runs runs: $(grep '^media_last_error' "$VL/Clippings/clip.md")"
assert "the long clip is downloaded and transcribed" ok "$a"
[ "$runs" -ge 2 ] && a=ok || a="took $runs run"
assert "its download did not fit one run's window" ok "$a"
fetched="$(grep -vc '\.m3u8$' "$tmp/long-curl.log")"
[ "$fetched" -le $((128 + 16 * (runs - 1))) ] && a=ok || a="$fetched segment fetches in $runs runs"
assert "each run resumes where the last one stopped (only a cut batch is fetched again)" ok "$a"
grep -q '^long/V/' "$tmp/long-curl.log" && a=video || a=audio-only
assert "a long video fetches its audio rendition only" audio-only "$a"
n="$(find "$HOME/.luna/x-media/9881" -name '*.hls' 2>/dev/null | wc -l | tr -d ' ')"
assert "the kept segments are removed once the clip is written" 0 "$n"

echo "Test 26: the nightly invocation with a long clip pending ends inside its budget"
VN="$tmp/vault-long-nightly"; make_x_vault "$VN" 9882 "$VIDEO_MEDIA"
t0=$SECONDS
long_run 3 "$VN" --limit 10 --include-evidence >"$tmp/longn.out" 2>"$tmp/longn.err"
rc=$?; took=$((SECONDS - t0))
assert "the nightly-form run exits 0" 0 "$rc"
[ "$took" -lt 10 ] && a=ok || a="took ${took}s"
assert "the run ends inside its budget" ok "$a"
grep -qF 'x-media-fetch: 1 selected, 0 enriched, 0 partial, 1 failed' "$tmp/longn.out" && a=ok || a=no
assert "the run prints its summary line" ok "$a"
grep -q '^media_last_error: scrapling:download_resumable$' "$VN/Clippings/clip.md" \
  && grep -q '^x_media_pending: true$' "$VN/Clippings/clip.md" \
  && a=ok || a="$(grep '^media_last_error' "$VN/Clippings/clip.md")"
assert "the long clip stays pending with a resumable download, not a timeout" ok "$a"
n="$(find "$HOME/.luna/x-media/9882" -name '*.m4s' 2>/dev/null | wc -l | tr -d ' ')"
[ "$n" -gt 0 ] && a=ok || a=none
assert "its fetched segments are kept for the next run" ok "$a"

echo "Test 28: a photo-only post keeps its images (control: a true no-video post stays no-video)"
export HIMMEL_X_MEDIA_PROBE_LOG="$tmp/probe-log.jsonl"; rm -f "$HIMMEL_X_MEDIA_PROBE_LOG"
FXP="$tmp/fxt-photo.json"
echo '{"code":200,"tweet":{"text":"SECRET-TWEET-TEXT","media":{"photos":[{"type":"photo"},{"type":"photo"}]}}}' > "$FXP"
emit_gallery_dl 1.jpg 2.jpg
PP="$tmp/vault-photo"; make_x_vault "$PP" 2801 ""
X_TEST_FXT_JSON="$FXP" X_TEST_FXT_COUNT="$tmp/fxt-p.count" X_TEST_YT_MODE=none HOME="$H2" run_tool "$PP" >"$tmp/photo.out" 2>"$tmp/photo.err"
assert "photo-only run exits 0" 0 "$?"
c="$PP/Clippings/clip.md"
grep -q '^media_probe_result: no-video$' "$c" && a=no-video || a=other
assert "a photo-only post is NOT stamped no-video" other "$a"
grep -q '^media_probe_result: photo$' "$c" && a=ok || a=no
assert "a photo-only post is stamped media_probe_result: photo" ok "$a"
grep -q '^media_enriched_at:' "$c" && a=ok || a=no
assert "the photo-only post is enriched in the same run" ok "$a"
grep -q 'slide-01' "$c" && a=ok || a=no
assert "the photo-only post carries its slides" ok "$a"
FXT="$tmp/fxt-true-none.json"
echo '{"code":200,"tweet":{"text":"plain words","media":{}}}' > "$FXT"
PT="$tmp/vault-true-none"; make_x_vault "$PT" 2802 ""
X_TEST_FXT_JSON="$FXT" X_TEST_FXT_COUNT="$tmp/fxt-t.count" HOME="$H2" run_tool "$PT" >"$tmp/tn.out" 2>"$tmp/tn.err"
grep -q '^media_probe_result: no-video$' "$PT/Clippings/clip.md" && a=ok || a=no
assert "control: a post with no media is stamped no-video" ok "$a"
grep -q '^media_enriched_at:' "$PT/Clippings/clip.md" && a=present || a=absent
assert "control: a post with no media is not enriched" absent "$a"

echo "Test 29: --reprobe-no-video backfill (dry-run changes nothing; live re-stamps only the wrongly stamped)"
cat > "$tmp/bin/fxt-by-id" <<'STUB'
#!/usr/bin/env bash
echo x >> "${X_TEST_FXT_COUNT:-/dev/null}"
cat "$X_TEST_FXT_DIR/${1##*/}.json"
STUB
chmod +x "$tmp/bin/fxt-by-id"
FXD="$tmp/fxt-dir"; mkdir -p "$FXD"
cp "$FXP" "$FXD/2901.json"; cp "$FXT" "$FXD/2902.json"; cp "$FXT" "$FXD/2903.json"; cp "$FXP" "$FXD/2904.json"
BF="$tmp/vault-backfill"; mkdir -p "$BF/Clippings"
bf_clip() {
  local name="$1" id="$2" stamp="$3"
  cat > "$BF/Clippings/$name.md" <<EOF
---
title: "$name"
source: "https://x.com/someuser/status/$id"
type: tweet
$stamp
---
# Tweet by @someuser

Some tweet text.
EOF
}
bf_clip wrong 2901 $'media_probe_at: 2026-11-01\nmedia_probe_result: no-video'
bf_clip real 2902 $'media_probe_at: 2026-11-01\nmedia_probe_result: no-video'
bf_clip fresh 2903 ''
bf_clip video 2904 $'media_probe_at: 2026-11-01\nmedia_probe_result: video'
snap() { (cd "$BF" && sha256sum Clippings/*.md | sha256sum | cut -d' ' -f1); }
bf_before="$(snap)"
: > "$tmp/fxt-bf.count"
X_MEDIA_FXT_CMD="$tmp/bin/fxt-by-id" X_TEST_FXT_DIR="$FXD" X_TEST_FXT_COUNT="$tmp/fxt-bf.count" HOME="$H2" run_tool "$BF" --reprobe-no-video --dry-run >"$tmp/bf-dry.out" 2>"$tmp/bf-dry.err"
assert "backfill dry-run exits 0" 0 "$?"
grep -qF '2 clip(s) stamped no-video would be re-probed' "$tmp/bf-dry.out" && a=ok || a="$(cat "$tmp/bf-dry.out")"
assert "backfill dry-run prints how many it would re-probe" ok "$a"
assert "backfill dry-run changes no file" "$bf_before" "$(snap)"
[ ! -s "$tmp/fxt-bf.count" ] && a=ok || a=no
assert "backfill dry-run makes no fxtwitter call" ok "$a"
X_MEDIA_FXT_CMD="$tmp/bin/fxt-by-id" X_TEST_FXT_DIR="$FXD" HOME="$H2" run_tool "$BF" --reprobe-no-video --dry-run --limit 1 >"$tmp/bf-dry1.out" 2>&1
grep -qF '1 clip(s) stamped no-video would be re-probed' "$tmp/bf-dry1.out" && a=ok || a="$(cat "$tmp/bf-dry1.out")"
assert "backfill dry-run counts only what --limit would probe" ok "$a"
: > "$tmp/fxt-bare.count"
X_MEDIA_FXT_CMD="$tmp/bin/fxt-by-id" X_TEST_FXT_DIR="$FXD" X_TEST_FXT_COUNT="$tmp/fxt-bare.count" HOME="$H2" run_tool "$BF" --reprobe-no-video --limit 0 >"$tmp/bf-bare.out" 2>&1
assert "a bare --reprobe-no-video exits 0" 0 "$?"
assert "a bare --reprobe-no-video changes no file" "$bf_before" "$(snap)"
[ ! -s "$tmp/fxt-bare.count" ] && a=ok || a=no
assert "a bare --reprobe-no-video makes no fxtwitter call" ok "$a"
grep -qF '2 clip(s) stamped no-video would be re-probed' "$tmp/bf-bare.out" && a=ok || a="$(cat "$tmp/bf-bare.out")"
assert "a bare --reprobe-no-video prints how many it would re-probe" ok "$a"
X_MEDIA_FXT_CMD="$tmp/bin/fxt-by-id" X_TEST_FXT_DIR="$FXD" X_TEST_FXT_COUNT="$tmp/fxt-bf.count" HOME="$H2" run_tool "$BF" --reprobe-no-video --live --limit 0 >"$tmp/bf-live.out" 2>"$tmp/bf-live.err"
assert "backfill live run exits 0" 0 "$?"
grep -q '^media_probe_result: photo$' "$BF/Clippings/wrong.md" && a=ok || a=no
assert "a wrongly stamped photo-only clip is re-stamped photo" ok "$a"
grep -q '^media_probe_result: no-video$' "$BF/Clippings/real.md" && a=ok || a=no
assert "a clip with really no media keeps its no-video stamp" ok "$a"
grep -q '^media_probe_at: 2026-11-01$' "$BF/Clippings/real.md" && a=ok || a=no
assert "a clip left as no-video is not rewritten" ok "$a"
grep -q '^media_probe_at' "$BF/Clippings/fresh.md" && a=stamped || a=untouched
assert "an unprobed clip is not touched by the backfill" untouched "$a"
grep -q '^media_probe_result: video$' "$BF/Clippings/video.md" && a=ok || a=no
assert "a clip stamped video is not touched by the backfill" ok "$a"
[ "$(wc -l < "$tmp/fxt-bf.count" | tr -d ' ')" = 2 ] && a=ok || a=no
assert "the live backfill re-probes exactly the two no-video clips" ok "$a"
grep -qF '2 re-probed, 1 re-stamped as media, 1 left as no-video' "$tmp/bf-live.out" && a=ok || a="$(cat "$tmp/bf-live.out")"
assert "the live backfill prints its before/after counts" ok "$a"
X_MEDIA_FXT_CMD="$tmp/bin/fxt-by-id" X_TEST_FXT_DIR="$FXD" HOME="$H2" run_tool "$BF" --dry-run >"$tmp/bf-plan.out" 2>&1
grep -q 'PLAN Clippings/wrong.md' "$tmp/bf-plan.out" && a=ok || a=no
assert "the re-stamped clip is now planned for the normal media fetch" ok "$a"

echo "Test 30: every probe and every stamp or skip decision leaves one append-only log line"
python3 -I - "$HIMMEL_X_MEDIA_PROBE_LOG" > "$tmp/log-check.out" 2>&1 <<'PY'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
probes = [r for r in rows if r.get("kind") == "probe"]
decisions = [r for r in rows if r.get("kind") == "decision"]
p = [r for r in probes if r.get("clip") == "2801"]
ok = bool(p) and p[0].get("result") == "photo" and p[0].get("videos") == 0 and p[0].get("photos") == 2
ok = ok and "api.fxtwitter.com/someuser/status/2801" in p[0].get("url", "")
print("probe-fields", "ok" if ok else f"bad {p}")
d = [r for r in decisions if r.get("clip") == "2801"]
print("stamp-decision", "ok" if d and d[0].get("action") == "stamp" and d[0].get("reason") else f"bad {d}")
s = [r for r in decisions if r.get("clip") == "2902"]
print("skip-decision", "ok" if s and s[-1].get("action") == "skip" and s[-1].get("reason") == "still-no-video" else f"bad {s}")
print("ts", "ok" if all(r.get("ts") for r in rows) else "bad")
env = all(r.get("v") == 1 and r.get("host") == "api.fxtwitter.com" and r.get("source") == "x-media-fetch" and r.get("kind") in ("probe", "decision") for r in rows)
print("envelope", "ok" if rows and env else "bad")
PY
for k in probe-fields stamp-decision skip-decision ts envelope; do
  grep -q "^$k ok$" "$tmp/log-check.out" && a=ok || a="$(grep "^$k" "$tmp/log-check.out")"
  assert "probe log row: $k" ok "$a"
done
grep -qF 'SECRET-TWEET-TEXT' "$HIMMEL_X_MEDIA_PROBE_LOG" && a=leaked || a=absent
assert "the probe log never carries tweet text" absent "$a"
n1="$(wc -l < "$HIMMEL_X_MEDIA_PROBE_LOG" | tr -d ' ')"
X_MEDIA_FXT_CMD="$tmp/bin/fxt-by-id" X_TEST_FXT_DIR="$FXD" HOME="$H2" run_tool "$BF" --reprobe-no-video --live --limit 0 >/dev/null 2>&1
n2="$(wc -l < "$HIMMEL_X_MEDIA_PROBE_LOG" | tr -d ' ')"
[ "$n2" -gt "$n1" ] && a=ok || a="$n1 -> $n2"
assert "the log only appends (a second run adds lines)" ok "$a"
: > "$tmp/log-blocker"
PU="$tmp/vault-unwritable-log"; make_x_vault "$PU" 3001 ""
HIMMEL_X_MEDIA_PROBE_LOG="$tmp/log-blocker/x.jsonl" X_TEST_FXT_JSON="$FXP" X_TEST_FXT_COUNT="$tmp/fxt-u.count" X_TEST_YT_MODE=none HOME="$H2" run_tool "$PU" >"$tmp/unw.out" 2>"$tmp/unw.err"
assert "an unwritable probe log does not fail the run" 0 "$?"
grep -q '^media_probe_result: photo$' "$PU/Clippings/clip.md" && a=ok || a=no
assert "an unwritable probe log still lets the probe stamp the clip" ok "$a"
grep -qF 'probe log not written' "$tmp/unw.err" && a=ok || a="$(cat "$tmp/unw.err")"
assert "an unwritable probe log leaves a stderr note" ok "$a"
unset HIMMEL_X_MEDIA_PROBE_LOG

echo "Test: X Article media in the fxtwitter probe"
cat >"$tmp/probe.py" <<'PY'
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("xm", sys.argv[1])
xm = importlib.util.module_from_spec(spec); spec.loader.exec_module(xm)
full = json.load(open(sys.argv[2]))
art = full["tweet"]["article"]
ents = art["media_entities"]
def run(name, cover, entities, media=None):
    doc = {"code": 200, "tweet": {"article": {"cover_media": cover, "media_entities": entities}, "media": media}}
    path = os.path.join(sys.argv[3], "p.json")
    json.dump(doc, open(path, "w"))
    os.environ["X_TEST_FXT_JSON"] = path
    r, d, c = xm.fxt_probe({"shortcode": "1", "url": "https://x.com/u/status/1"})
    print(f"{name} {r} {d} {c[0]} {c[1]}")
run("cover", art["cover_media"], [])
run("charts", art["cover_media"], ents[:1])
run("video", None, ents[1:2])
run("gif", None, ents[2:])
run("mixed", art["cover_media"], ents)
run("text", None, [])
run("dup", art["cover_media"], [art["cover_media"]])
run("bad", None, "nope")
PY
python3 "$tmp/probe.py" "$TOOL" "$SCRIPT_DIR/fixtures/x-article/article.json" "$tmp" >"$tmp/probe.out" 2>&1
for want in "cover photo None 0 1" "charts photo None 0 2" "video video 45 1 0" "gif video None 1 0" \
            "mixed video+media 45 2 2" "text no-video None 0 0" "dup photo None 0 1" "bad error None 0 0"; do
  k="${want%% *}"
  assert "article probe: $k" "$want" "$(grep "^$k " "$tmp/probe.out")"
done

echo "Test: --backfill-articles over active, _evidence and _done"
BA="$tmp/vault-backfill"
art_clip() {
  local f="$1" id="$2" extra="$3"
  mkdir -p "$(dirname "$f")"
  printf -- '---\nsource: "https://x.com/synth/status/%s"\nprocessed: true\ntweet_is_article: true\n%s\n---\n# t\n\n## Source\n[l](https://x.com/synth/status/%s)\n' "$id" "$extra" "$id" >"$f"
}
art_clip "$BA/Clippings/a.md" 11 "media_probe_result: no-video"
art_clip "$BA/Clippings/_evidence/b.md" 12 "media_probe_result: no-video"
art_clip "$BA/Clippings/_done/2026-05/c.md" 13 "media_probe_result: no-video"
art_clip "$BA/Clippings/enriched.md" 14 "media_enriched_at: 2026-09-01"
printf -- '---\nsource: "https://x.com/synth/status/15"\nmedia_probe_result: no-video\n---\n# plain tweet\n' >"$BA/Clippings/plain.md"
ba_sums() { find "$BA/Clippings" -name '*.md' -exec sha256sum {} + | sort | sha256sum | cut -d' ' -f1; }
keep_sums() { sha256sum "$BA/Clippings/enriched.md" "$BA/Clippings/plain.md" | sha256sum; }
ba_before="$(ba_sums)"; keep="$(keep_sums)"
: >"$tmp/ba-fxt.count"
X_TEST_FXT_COUNT="$tmp/ba-fxt.count" run_tool "$BA" --backfill-articles >"$tmp/ba-dry.out" 2>&1
assert "backfill dry run exit 0" 0 "$?"
assert "backfill dry run writes nothing" "$ba_before" "$(ba_sums)"
assert "backfill dry run calls nothing" 0 "$(wc -l <"$tmp/ba-fxt.count" | tr -d ' ')"
grep -qF 'backfill-articles: 3 to re-probe, 0 to enrich, 1 already enriched' "$tmp/ba-dry.out" && a=ok || a="$(cat "$tmp/ba-dry.out")"
assert "backfill dry run inventory" ok "$a"
emit_gallery_dl 1.jpg 2.jpg
FXT_FIXTURE="$SCRIPT_DIR/fixtures/x-article/article.json" X_TEST_FXT_JSON="$SCRIPT_DIR/fixtures/x-article/article.json" \
  X_TEST_NO_AUDIO=1 run_tool "$BA" --backfill-articles --apply --limit 0 >"$tmp/ba-apply.out" 2>&1
assert "backfill apply exit 0" 0 "$?"
n=0; for f in a.md _evidence/b.md _done/2026-05/c.md; do
  grep -q '^media_enriched_at:' "$BA/Clippings/$f" && grep -q '^media_probe_result: video+media$' "$BA/Clippings/$f" && n=$((n+1))
done
[ "$n" = 3 ] || cat "$tmp/ba-apply.out"
assert "backfill apply enriches all three pools" 3 "$n"
assert "backfill apply leaves enriched and non-article clips alone" "$keep" "$(keep_sums)"
after="$(ba_sums)"; : >"$tmp/ba-fxt.count"
X_TEST_FXT_COUNT="$tmp/ba-fxt.count" X_TEST_FXT_JSON="$SCRIPT_DIR/fixtures/x-article/article.json" \
  run_tool "$BA" --backfill-articles --apply --limit 0 >"$tmp/ba-apply2.out" 2>&1
assert "backfill re-apply changes nothing" "$after" "$(ba_sums)"
assert "backfill re-apply probes nothing" 0 "$(wc -l <"$tmp/ba-fxt.count" | tr -d ' ')"
BT="$tmp/vault-backfill-text"
art_clip "$BT/Clippings/t.md" 16 "media_probe_result: no-video"
printf '%s' '{"code":200,"tweet":{"article":{"title":"t","content":{"blocks":[],"entityMap":[]},"media_entities":[]}}}' >"$tmp/text-art.json"
X_TEST_FXT_JSON="$tmp/text-art.json" run_tool "$BT" --backfill-articles --apply >"$tmp/bt.out" 2>&1
: >"$tmp/ba-fxt.count"
X_TEST_FXT_COUNT="$tmp/ba-fxt.count" X_TEST_FXT_JSON="$tmp/text-art.json" run_tool "$BT" --backfill-articles --apply >"$tmp/bt2.out" 2>&1
assert "backfill re-probes a text-only article once" 0 "$(wc -l <"$tmp/ba-fxt.count" | tr -d ' ')"

echo "Test: --backfill-articles re-probes inside X_MEDIA_BUDGET_S and resumes"
cat > "$tmp/bin/fxt-text-slow" <<'STUB'
#!/usr/bin/env bash
sleep "${X_TEST_FXT_SLEEP:-0}"
echo "$1" >>"$X_TEST_FXT_URLS"
cat "$X_TEST_FXT_JSON"
STUB
chmod +x "$tmp/bin/fxt-text-slow"
BB="$tmp/vault-backfill-budget"
for n in 21 22 23 24; do art_clip "$BB/Clippings/b$n.md" "$n" $'media_probe_at: 2026-01-01\nmedia_probe_result: no-video'; done
: >"$tmp/bb.urls"
bb_run() {
  X_MEDIA_FXT_CMD="$tmp/bin/fxt-text-slow" X_TEST_FXT_URLS="$tmp/bb.urls" X_TEST_FXT_JSON="$tmp/text-art.json" \
    run_tool "$BB" --backfill-articles --apply --limit 0
}
X_TEST_FXT_SLEEP=2 X_MEDIA_BUDGET_S=3 bb_run >"$tmp/bb1.out" 2>&1
assert "a budget-stopped backfill exits 0" 0 "$?"
first="$(wc -l <"$tmp/bb.urls" | tr -d ' ')"
[ "$first" -ge 1 ] && [ "$first" -lt 4 ] && a=ok || a="probed $first"
assert "the re-probe stops partway at the budget" ok "$a"
grep -qF "$((4 - first)) not re-probed (budget 3s spent" "$tmp/bb1.out" && a=ok || a="$(cat "$tmp/bb1.out")"
assert "it reports how many were not re-probed" ok "$a"
bb_run >"$tmp/bb2.out" 2>&1
assert "the second run probes only the rest" "4 4" \
  "$(wc -l <"$tmp/bb.urls" | tr -d ' ') $(sort -u "$tmp/bb.urls" | wc -l | tr -d ' ')"

BS="$tmp/vault-backfill-shared"
art_clip "$BS/Clippings/n.md" 25 $'media_probe_at: 2026-01-01\nmedia_probe_result: no-video'
art_clip "$BS/Clippings/m.md" 26 "media_probe_result: photo"
emit_gallery_dl 1.jpg
X_TEST_FXT_JSON="$tmp/text-art.json" X_MEDIA_BUDGET_S=20 run_tool "$BS" --backfill-articles --apply --limit 0 >"$tmp/bs.out" 2>&1
grep -qF '1 not started (budget 20s spent' "$tmp/bs.out" && a=ok || a="$(cat "$tmp/bs.out")"
assert "after a re-probe, the first clip needs room for a fetch too" ok "$a"

echo "Test: fxtwitter probes pace at 1 s; the page fetch keeps its 10 s wait"
cat > "$tmp/bin/fxt-clock" <<'STUB'
#!/usr/bin/env bash
python3 -c 'import time; print(time.time())' >>"$X_TEST_FXT_URLS"
cat "$X_TEST_FXT_JSON"
STUB
chmod +x "$tmp/bin/fxt-clock"
BP="$tmp/vault-backfill-pace"
for n in 31 32; do art_clip "$BP/Clippings/p$n.md" "$n" "media_probe_result: no-video"; done
: >"$tmp/bp.times"
X_MEDIA_NO_SLEEP='' X_MEDIA_FXT_CMD="$tmp/bin/fxt-clock" X_TEST_FXT_URLS="$tmp/bp.times" X_TEST_FXT_JSON="$tmp/text-art.json" \
  run_tool "$BP" --backfill-articles --apply --limit 0 >"$tmp/bp.out" 2>&1
gap="$(awk 'NR==1{a=$1} NR==2{printf "%.1f", $1-a}' "$tmp/bp.times")"
awk -v g="${gap:-0}" 'BEGIN{exit !(g >= 0.9 && g < 5)}' && a=ok || a="gap ${gap}s"
assert "two re-probes are about 1 s apart" ok "$a"
VPW="$tmp/vault-page-wait"; make_x_vault "$VPW" 977 "$VIDEO_MEDIA"
t0=$SECONDS
X_MEDIA_NO_SLEEP='' run_tool "$VPW" >"$tmp/pw.out" 2>&1
took=$((SECONDS - t0))
[ "$took" -ge 9 ] && a=ok || a="took ${took}s"
assert "a page fetch still waits 10 s first" ok "$a"

echo "Test: a multi-chart X Article keeps more slides than the tweet cap"
# shellcheck disable=SC2046  # one word per generated name
emit_gallery_dl $(seq -f '%g.jpg' 25)
CAP="$tmp/vault-cap"
art_clip "$CAP/Clippings/many.md" 17 "media_probe_result: photo"
run_tool "$CAP" >"$tmp/cap.out" 2>&1
assert "article with 25 images embeds all 25" 25 "$(grep -c '^!\[\[Clippings/_media/' "$CAP/Clippings/many.md")"

echo "Test: fxtwitter probe timeout and per-clip rate-limit wait stay inside X_MEDIA_BUDGET_S"
cat > "$tmp/bin/fxt-hang" <<'STUB'
#!/usr/bin/env bash
exec python3 -c 'import signal; signal.pause()'
STUB
chmod +x "$tmp/bin/fxt-hang"
VPT="$tmp/vault-probe-timeout"; mkdir -p "$VPT/Clippings"
printf -- '---\ntitle: "hang"\nsource: "https://x.com/u/status/978"\ntype: tweet\n---\n# hang\ntext only\n' > "$VPT/Clippings/hang.md"
t0=$SECONDS
X_MEDIA_FXT_CMD="$tmp/bin/fxt-hang" X_MEDIA_BUDGET_S=2 X_TEST_GDL_SLEEP=0 run_tool "$VPT" >"$tmp/pt.out" 2>"$tmp/pt.err"
rc=$?
took=$((SECONDS - t0))
assert "probe cut by budget exits 0" 0 "$rc"
[ "$took" -lt 5 ] && a=ok || a="took ${took}s"
assert "probe timeout is cut at the remaining budget" ok "$a"
grep -qF 'x-media-fetch: 1 not started (budget 2s spent' "$tmp/pt.out" && a=ok || a="$(cat "$tmp/pt.out")"
assert "probe cut by budget counts the clip as not started" ok "$a"
grep -q '^media_enrich' "$VPT/Clippings/hang.md" && a=enriched || a=not-enriched
assert "probe cut by budget leaves clip unenriched" not-enriched "$a"

VRL="$tmp/vault-rate-limit-budget"; mkdir -p "$VRL/Clippings"
for n in 1 2; do
  printf -- '---\ntitle: "rl%s"\nsource: "https://x.com/u/status/98%s"\ntype: tweet\n---\n# rl%s\n%s\n' \
    "$n" "$n" "$n" "$VIDEO_MEDIA" > "$VRL/Clippings/rl$n.md"
done
t0=$SECONDS
X_MEDIA_NO_SLEEP='' X_MEDIA_BUDGET_S=2 X_TEST_GDL_SLEEP=0 run_tool "$VRL" >"$tmp/rl.out" 2>"$tmp/rl.err"
rc=$?
took=$((SECONDS - t0))
assert "rate-limit wait cut by budget exits 0" 0 "$rc"
[ "$took" -lt 5 ] && a=ok || a="took ${took}s"
assert "per-clip rate-limit wait is cut at the remaining budget" ok "$a"
grep -qF 'x-media-fetch: 0 selected, 0 enriched, 0 partial, 0 failed' "$tmp/rl.out" && a=ok || a="$(cat "$tmp/rl.out")"
assert "per-clip wait that spends the budget starts no clip" ok "$a"
grep -qF 'x-media-fetch: 2 not started (budget 2s spent' "$tmp/rl.out" && a=ok || a="$(cat "$tmp/rl.out")"
assert "per-clip wait that spends the budget counts all clips as not started" ok "$a"
grep -q '^media_enriched_at:' "$VRL/Clippings/rl1.md" && a=enriched || a=not-enriched
assert "first clip stays unenriched after spent per-clip wait" not-enriched "$a"

echo ""
echo "x-media-enrich tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
