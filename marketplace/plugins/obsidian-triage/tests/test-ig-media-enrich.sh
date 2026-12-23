#!/usr/bin/env bash
# Tests for ig-media-fetch.py. Hermetic: NO live network, NO
# ffmpeg/whisper. The only fetch backend is cookieless
# Scrapling + curl: an adapter stands in for the Scrapling helper and a stub curl
# serves the files, and the per-test "gallery-dl" stubs are kept only as the
# fixture producers behind that adapter (the real gallery-dl is never called). The tool runs under `uv run --python 3.12 python`
# (Windows bare python3 is a flaky Store stub); the harness prepends a "$tmp/bin"
# dir carrying ONE uv stub for the whole suite (Tasks 1-8) - the stub branches on
# *transcribe.py* (fixed whisper transcript, from Task 3) and otherwise strips the
# uv args through the explicit `python` token and exec's the real python.
# Task 1 exercises --dry-run selection + byte-identity only.
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_DIR="$(cd "$SCRIPT_DIR/../tools" && pwd)"
TOOL="$TOOLS_DIR/ig-media-fetch.py"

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
# ONE uv stub for the whole harness (exec-final-command - Git-Bash
# grandchild-reaping trap). ASCII only.
case "$*" in
  *transcribe.py*)
    exec echo "THIS IS THE FIXED TRANSCRIPT" ;;
  *)
    # strip uv args (run --python 3.12 [--with pkg] ...) through the
    # explicit `python` token, then exec the real python on the rest.
    while [ $# -gt 0 ] && [ "$1" != "python" ]; do shift; done
    [ $# -gt 0 ] || { echo "uv-stub: no python token in: $*" >&2; exit 9; }
    shift
    exec python "$@" ;;
esac
STUB
chmod +x "$tmp/bin/uv"
export PATH="$tmp/bin:$PATH"
export HIMMEL_MEDIA_COOKIES=on

run_tool() {
  PYTHONUTF8=1 uv run --python 3.12 python "$TOOL" "$@"
}

V="$tmp/vault"
mkdir -p "$V/Clippings"

cat > "$V/Clippings/a-reel.md" <<'EOF'
---
title: "a reel"
source: "https://www.instagram.com/reel/AAAA111/"
type: instagram
enrichment_status: failed
---
# a reel

## Source
[link](https://www.instagram.com/reel/AAAA111/)
EOF

cat > "$V/Clippings/b-thin.md" <<'EOF'
---
title: "b thin"
source: "https://www.instagram.com/p/BBBB222/"
type: instagram
---
# b thin

## Crawled content
Just the caption text, no transcript and no slides.

## Source
[link](https://www.instagram.com/p/BBBB222/)
EOF

cat > "$V/Clippings/c-done.md" <<'EOF'
---
title: "c done"
source: "https://www.instagram.com/reel/CCCC333/"
type: instagram
media_enriched_at: 2026-01-01
---
# c done

## Crawled content
### Transcript
Already transcribed.

## Source
[link](https://www.instagram.com/reel/CCCC333/)
EOF

cat > "$V/Clippings/d-other.md" <<'EOF'
---
title: "d other"
source: "https://x.com/u/status/1"
type: twitter
enrichment_status: failed
---
# d other

## Source
[link](https://x.com/u/status/1)
EOF

echo "Test 1: dry-run selection"
declare -A before
for f in a-reel b-thin c-done d-other; do
  before[$f]="$(sha256sum "$V/Clippings/$f.md" | cut -d' ' -f1)"
done

run_tool "$V" --dry-run >"$tmp/plan.out" 2>"$tmp/plan.err"
rc=$?
assert "--dry-run exit 0" 0 "$rc"

nplan="$(grep -c '^PLAN ' "$tmp/plan.out")"
assert "exactly 2 clips planned" 2 "$nplan"
grep -q '^PLAN Clippings/a-reel.md -- would fetch reel/AAAA111 \[dry-run\]$' "$tmp/plan.out" && a=ok || a=no
assert "(a) reel planned" ok "$a"
grep -q '^PLAN Clippings/b-thin.md -- would fetch p/BBBB222 \[dry-run\]$' "$tmp/plan.out" && a=ok || a=no
assert "(b) thin post planned" ok "$a"
grep -q 'c-done.md' "$tmp/plan.out" && a=present || a=absent; assert "(c) already-enriched NOT planned" absent "$a"
grep -q 'd-other.md' "$tmp/plan.out" && a=present || a=absent; assert "(d) non-IG NOT planned" absent "$a"
grep -q '2 selected, 0 enriched' "$tmp/plan.out" && a=ok || a=no; assert "summary reports 2 selected" ok "$a"

echo "Test 2: dry-run byte-identity"
for f in a-reel b-thin c-done d-other; do
  after="$(sha256sum "$V/Clippings/$f.md" | cut -d' ' -f1)"
  assert "$f.md byte-identical after dry-run" "${before[$f]}" "$after"
done

HOME="$tmp/home"
mkdir -p "$HOME/.luna/cookies"
export HOME

cat > "$tmp/bin/gallery-dl.bat" <<'STUB'
@echo off
REM Extract -D and its argument
setlocal enabledelayedexpansion
set dest=
for %%i in (%*) do (
    if "!prev_flag!"=="-D" (
        set dest=%%i
        setlocal disabledalayedexpansion
    )
    set prev_flag=%%i
)
if "!dest!"=="" (
    echo gallery-dl-stub: no -D specified >&2
    exit /b 1
)
if not exist "!dest!" mkdir "!dest!"
(echo fake jpeg 1) > "!dest!\image-1.jpg"
(echo fake jpeg 2) > "!dest!\image-2.jpg"
exit /b 0
STUB

cat > "$tmp/bin/gallery-dl" <<'STUB'
#!/usr/bin/env bash
dest=""
while [ $# -gt 0 ]; do
  case "$1" in
    -D) shift; dest="$1" ;;
    *) ;;
  esac
  shift
done
[ -n "$dest" ] || { echo "gallery-dl-stub: no -D specified" >&2; exit 1; }
mkdir -p "$dest"
echo "fake jpeg 1" > "$dest/image-1.jpg"
echo "fake jpeg 2" > "$dest/image-2.jpg"
exit 0
STUB
chmod +x "$tmp/bin/gallery-dl"

cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
:findlast
if not "%~2"=="" ( shift & goto findlast )
type nul > "%~1"
exit /b 0
STUB

cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
for last in "$@"; do :; done
: > "$last"
exit 0
STUB
chmod +x "$tmp/bin/ffmpeg"

export ADAPTER_STAGE="$tmp/stage"; mkdir -p "$ADAPTER_STAGE"
cat > "$tmp/ig-adapter.py" <<'PY'
import json, os, re, sys
stage, sc = sys.argv[1], sys.argv[2]
key = lambda n: [int(t) if t.isdigit() else t.lower() for t in re.split(r"(\d+)", n)]
items = []
for n in sorted(os.listdir(stage), key=key):
    ext = os.path.splitext(n)[1].lower()
    if ext in (".jpg", ".jpeg", ".png", ".webp", ".mp4", ".webm"):
        kind = "video" if ext in (".mp4", ".webm") else "image"
        items.append({"kind": kind, "url": f"https://scontent-stub.cdninstagram.com/v/{sc}/{n}"})
if items:
    print(json.dumps({"status": "ok", "caption": None, "items": items}))
else:
    print(json.dumps({"status": "no_media", "detail": "stub"}))
    sys.exit(4)
PY
cat > "$tmp/ig-adapter" <<'STUB'
#!/usr/bin/env bash
shift
url=""; sc=""
while [ $# -gt 0 ]; do case "$1" in --url) shift; url="$1" ;; --shortcode) shift; sc="$1" ;; esac; shift; done
stage="$ADAPTER_STAGE/$sc"; rm -rf "$stage"; mkdir -p "$stage"
err="$(gallery-dl -D "$stage" "$url" 2>&1 >/dev/null)"; rc=$?
if [ $rc -ne 0 ]; then
  case "$err" in
    *404*) echo '{"status": "removed", "detail": "stub"}'; exit 5 ;;
    *login*) echo '{"status": "login_wall", "detail": "stub"}'; exit 4 ;;
    *) echo '{"status": "error", "detail": "stub"}'; exit 1 ;;
  esac
fi
exec python3 "$ADAPTER_PY" "$stage" "$sc"
STUB
chmod +x "$tmp/ig-adapter"
export ADAPTER_PY="$tmp/ig-adapter.py" IG_SCRAPLING_PYTHON="$tmp/ig-adapter"
cat > "$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
out=""; url=""
while [ $# -gt 0 ]; do case "$1" in -o) shift; out="$1" ;; https://*) url="$1" ;; esac; shift; done
[ -n "$out" ] && cp "$ADAPTER_STAGE/${url#*/v/}" "$out"
STUB
chmod +x "$tmp/bin/curl"

make_ig_vault() {
  local dir="$1" sc="$2"
  mkdir -p "$dir/Clippings"
  cat > "$dir/Clippings/clip.md" <<EOF
---
title: "err clip"
source: "https://www.instagram.com/reel/$sc/"
type: instagram
enrichment_status: failed
---
# err clip

## Source
[link](https://www.instagram.com/reel/$sc/)
EOF
}

echo "Test 3: no Scrapling backend"
IG_SCRAPLING_PYTHON="" HOME="$tmp/no-venv-home" run_tool "$V" >"$tmp/no-scrapling.out" 2>"$tmp/no-scrapling.err"
rc=$?
assert "no scrapling backend exit 2" 2 "$rc"
grep -q "scrapling-venv" "$tmp/no-scrapling.err" && a=ok || a=no
assert "stderr names the scrapling venv install" ok "$a"
grep -q "instagram.txt\|Cookie-Editor" "$tmp/no-scrapling.err" && a=named || a=absent
assert "stderr no longer asks for a cookie file" absent "$a"

echo "Test 4: download + slide write + outcome line"

export IG_MEDIA_NO_SLEEP=1
export HIMMEL_IG_DAILY_CAP=100000

VD="$tmp/vault-dl"
make_ig_vault "$VD" DDDD444
run_tool "$VD" >"$tmp/download.out" 2>"$tmp/download.err"
rc=$?
assert "download run exit 0" 0 "$rc"

grep -qF "Clippings/clip.md: 2 slides + 0 transcript" "$tmp/download.out" && a=ok || a=no
assert "clip outcome line present (2 slides + 0 transcript)" ok "$a"
grep -qF "![[Clippings/_media/clip/slide-01.jpg]]" "$VD/Clippings/clip.md" && a=ok || a=no
assert "slide-01 embed written into clip" ok "$a"
[ -f "$VD/Clippings/_media/clip/slide-02.jpg" ] && a=ok || a=no
assert "slide-02.jpg copied into vault _media/" ok "$a"
grep -qxF "$VD/Clippings/clip.md" "$LUNA_STATE_DIR/qmd-dirty-paths.queue" && a=ok || a=no
assert "enriched clip is queued for the fast index" ok "$a"
grep -q '^enrichment_state: ' "$VD/Clippings/clip.md" && a=ok || a=no
assert "enriched clip carries enrichment_state" ok "$a"

echo "Test 5: stale-cache cleanup"
VS="$tmp/vault-stale"
make_ig_vault "$VS" SSSS555
mkdir -p "$HOME/.luna/ig-media/SSSS555"
echo "old video data" > "$HOME/.luna/ig-media/SSSS555/old.mp4"

run_tool "$VS" >"$tmp/stale.out" 2>"$tmp/stale.err"
rc=$?
assert "stale-cache run exit 0" 0 "$rc"

[ ! -f "$HOME/.luna/ig-media/SSSS555/old.mp4" ] && a=ok || a=no
assert "old.mp4 removed before download" ok "$a"

grep -qF "Clippings/clip.md: 2 slides + 0 transcript" "$tmp/stale.out" && a=ok || a=no
assert "stale-cache outcome line correct" ok "$a"

echo "Test 6: missing ffmpeg"
rm "$tmp/bin/ffmpeg" "$tmp/bin/ffmpeg.bat"
hide_ffmpeg_path() {
  local d out="" n=0 mirror
  local IFS=:
  for d in $PATH; do
    case "$d" in *[Ff][Ff][Mm][Pp][Ee][Gg]*) continue ;; esac
    if [ -x "$d/ffmpeg" ] || [ -x "$d/ffmpeg.exe" ] || [ -x "$d/ffmpeg.bat" ]; then
      mirror="$tmp/no-ffmpeg-path.$n"; n=$((n+1)); mkdir -p "$mirror"
      ln -s "$d"/* "$mirror"/ 2>/dev/null
      rm -f "$mirror"/ffmpeg "$mirror"/ffmpeg.*
      d="$mirror"
    fi
    out="${out:+$out:}$d"
  done
  printf '%s' "$out"
}
original_path="$PATH"
filtered_path="$(hide_ffmpeg_path)"
export PATH="$tmp/bin:$filtered_path"
command -v ffmpeg >/dev/null 2>&1 && a=resolvable || a=hidden
assert "ffmpeg is hidden from PATH for the missing-ffmpeg case" hidden "$a"
run_tool "$V" >"$tmp/no-ffmpeg.out" 2>"$tmp/no-ffmpeg.err"
rc=$?
export PATH="$original_path"
assert "missing ffmpeg exit 2" 2 "$rc"
grep -q "winget" "$tmp/no-ffmpeg.err" && a=ok || a=no
assert "stderr mentions winget" ok "$a"

cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
exit /b 0
STUB
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$tmp/bin/ffmpeg"

fail_gallery_dl() {
  local msg="$1"
  cat > "$tmp/bin/gallery-dl.bat" <<STUB
@echo off
echo $msg 1>&2
exit /b 1
STUB
  cat > "$tmp/bin/gallery-dl" <<STUB
#!/usr/bin/env bash
echo "$msg" >&2
exit 1
STUB
  chmod +x "$tmp/bin/gallery-dl"
}

echo "Test 7: download error taxonomy (removed / permanent)"
VE="$tmp/vault-removed"
mkdir -p "$VE/Clippings"
cat > "$VE/Clippings/clip.md" <<'EOF'
---
title: "err clip"
source: "https://www.instagram.com/reel/ERRR777/"
type: instagram
enrichment_status: failed
ig_media_pending: true
---
# err clip

## Source
[link](https://www.instagram.com/reel/ERRR777/)
EOF
fail_gallery_dl "HTTP Error 404: Not Found"
run_tool "$VE" >"$tmp/removed.out" 2>"$tmp/removed.err"
rc=$?
assert "removed run exit 0" 0 "$rc"
grep -q '^media_enrichment_status: failed$' "$VE/Clippings/clip.md" && a=ok || a=no
assert "removed status failed" ok "$a"
grep -q '^media_last_error: removed$' "$VE/Clippings/clip.md" && a=ok || a=no
assert "removed last_error removed" ok "$a"
grep -q '^media_enriched_at:' "$VE/Clippings/clip.md" && a=present || a=absent
assert "removed enriched_at set (permanent)" present "$a"
grep -q '^ig_media_pending:' "$VE/Clippings/clip.md" && a=present || a=absent
assert "ig_media_pending released on permanent failure" absent "$a"

echo "Test 8: download error taxonomy (login wall / retryable)"
VL="$tmp/vault-login"
make_ig_vault "$VL" LOGN888
fail_gallery_dl "login required"
run_tool "$VL" >"$tmp/login.out" 2>"$tmp/login.err"
rc=$?
assert "login run exit 0" 0 "$rc"
grep -q '^media_enrichment_status: deferred$' "$VL/Clippings/clip.md" && a=ok || a=no
assert "login status deferred" ok "$a"
grep -q '^media_last_error: scrapling:login_wall$' "$VL/Clippings/clip.md" && a=ok || a=no
assert "login last_error scrapling:login_wall (retryable)" ok "$a"
grep -q '^media_enriched_at:' "$VL/Clippings/clip.md" && a=present || a=absent
assert "login enriched_at NOT set (retryable)" absent "$a"

echo "Test 9: reel transcript path"
VR="$tmp/vault-reel"
make_ig_vault "$VR" REEL999

cat > "$tmp/bin/gallery-dl" <<'STUB'
#!/usr/bin/env bash
dest=""
while [ $# -gt 0 ]; do
  case "$1" in
    -D) shift; dest="$1" ;;
    *) ;;
  esac
  shift
done
[ -n "$dest" ] || { echo "gallery-dl-stub: no -D specified" >&2; exit 1; }
mkdir -p "$dest"
echo "fake video data" > "$dest/video.mp4"
exit 0
STUB
chmod +x "$tmp/bin/gallery-dl"
cat > "$tmp/bin/gallery-dl.bat" <<'STUB'
@echo off
setlocal enabledelayedexpansion
set dest=
for %%i in (%*) do (
    if "!prev_flag!"=="-D" set dest=%%i
    set prev_flag=%%i
)
if "!dest!"=="" ( echo gallery-dl-stub: no -D specified 1>&2 & exit /b 1 )
if not exist "!dest!" mkdir "!dest!"
(echo fake video data) > "!dest!\video.mp4"
exit /b 0
STUB

cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
for last in "$@"; do :; done
: > "$last"
exit 0
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
setlocal enabledelayedexpansion
set last=
for %%i in (%*) do set last=%%i
type nul > "!last!"
exit /b 0
STUB

cat > "$tmp/bin/uv.bat" <<'STUB'
@echo off
setlocal enabledelayedexpansion
echo %*| findstr /C:"transcribe.py" >nul
if not errorlevel 1 (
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

run_tool "$VR" >"$tmp/reel.out" 2>"$tmp/reel.err"
rc=$?
assert "reel run exit 0" 0 "$rc"

grep -q '^### Transcript$' "$VR/Clippings/clip.md" && a=ok || a=no
assert "reel clip gains ### Transcript block" ok "$a"
grep -qF "THIS IS THE FIXED TRANSCRIPT" "$VR/Clippings/clip.md" && a=ok || a=no
assert "reel transcript text written into clip" ok "$a"

found="$(find "$VR" \( -name '*.mp4' -o -name '*.wav' -o -name '*.webm' \) 2>/dev/null)"
[ -z "$found" ] && a=ok || a=no
assert "no .mp4/.wav/.webm under the vault" ok "$a"

cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
# recompress/extract stub: copy the -i source to the last arg (dst).
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
:findlast
if not "%~2"=="" ( shift & goto findlast )
type nul > "%~1"
exit /b 0
STUB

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

echo "Test 10: carousel -> vault _media slides"
emit_gallery_dl 1.jpg 2.jpg 3.jpg
VC="$tmp/vault-carousel"
make_ig_vault "$VC" CARO010
run_tool "$VC" >"$tmp/caro.out" 2>"$tmp/caro.err"
assert "carousel run exit 0" 0 "$?"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VC/Clippings/clip.md")"
assert "3 slide embeds under ### Slides" 3 "$n"
grep -q '^### Slides$' "$VC/Clippings/clip.md" && a=ok || a=no
assert "### Slides heading present" ok "$a"
for k in 01 02 03; do
  [ -f "$VC/Clippings/_media/clip/slide-$k.jpg" ] && a=ok || a=no
  assert "slide-$k.jpg copied into vault _media/" ok "$a"
done
grep -qF '<!-- slides-pending-digest -->' "$VC/Clippings/clip.md" && a=ok || a=no
assert "slides-pending-digest marker present" ok "$a"

echo "Test 11: slide cap (25 -> 20)"
# shellcheck disable=SC2046
emit_gallery_dl $(seq -w 1 25 | sed 's/^/img-/;s/$/.jpg/')
VP="$tmp/vault-cap"
make_ig_vault "$VP" CAPP011
run_tool "$VP" >"$tmp/cap.out" 2>"$tmp/cap.err"
assert "cap run exit 0" 0 "$?"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VP/Clippings/clip.md")"
assert "exactly 20 slide embeds (cap)" 20 "$n"
nf="$(find "$VP/Clippings/_media/clip" -name 'slide-*.jpg' | wc -l | tr -d ' ')"
assert "exactly 20 slide files (cap)" 20 "$nf"
grep -qF "20 slides (5 capped) + 0 transcript" "$tmp/cap.out" && a=ok || a=no
assert "cap outcome line discloses 5 capped" ok "$a"

echo "Test 12: mixed carousel (image + video + image)"
emit_gallery_dl 1.jpg 2.mp4 3.jpg
VM="$tmp/vault-mixed"
make_ig_vault "$VM" MIXD012
run_tool "$VM" >"$tmp/mixed.out" 2>"$tmp/mixed.err"
assert "mixed run exit 0" 0 "$?"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VM/Clippings/clip.md")"
assert "mixed: exactly 2 image embeds" 2 "$n"
grep -qF '**Slide 2 (video):**' "$VM/Clippings/clip.md" && a=ok || a=no
assert "mixed: video item labeled by slide index (Slide 2)" ok "$a"
grep -q '^### Transcript$' "$VM/Clippings/clip.md" && a=ok || a=no
assert "mixed: ### Transcript present" ok "$a"
grep -qF "THIS IS THE FIXED TRANSCRIPT" "$VM/Clippings/clip.md" && a=ok || a=no
assert "mixed: video transcript text written" ok "$a"
vid="$(find "$VM" -name '*.mp4' -o -name '*.wav' -o -name '*.webm' 2>/dev/null)"
[ -z "$vid" ] && a=ok || a=no
assert "mixed: NO video/wav under the vault" ok "$a"
grep -qF "2 slides + 1 transcript" "$tmp/mixed.out" && a=ok || a=no
assert "mixed: outcome line notes 2 slides + 1 transcript" ok "$a"

echo "Test 13: marker-namespace independence + idempotency"
emit_gallery_dl 1.jpg 2.jpg
VN="$tmp/vault-ns"
mkdir -p "$VN/Clippings"
cat > "$VN/Clippings/clip.md" <<'EOF'
---
title: "d ns"
source: "https://www.instagram.com/p/NAMS013/"
type: instagram
enriched_at: 2026-01-02
enrichment_status: ok
---
# d ns

## Crawled content
<!-- enriched 2026-01-02 via ig-embed (no-login) -->

**@author**

Existing caption text.

## Source
[link](https://www.instagram.com/p/NAMS013/)
EOF
run_tool "$VN" >"$tmp/ns.out" 2>"$tmp/ns.err"
assert "namespace run exit 0" 0 "$?"
grep -q '^enriched_at: 2026-01-02$' "$VN/Clippings/clip.md" && a=ok || a=no
assert "ig-embed enriched_at kept untouched" ok "$a"
grep -q '^enrichment_status: ok$' "$VN/Clippings/clip.md" && a=ok || a=no
assert "ig-embed enrichment_status kept untouched" ok "$a"
grep -q '^media_enrichment_status: ok$' "$VN/Clippings/clip.md" && a=ok || a=no
assert "media_enrichment_status: ok added" ok "$a"
grep -q '^media_enriched_at:' "$VN/Clippings/clip.md" && a=ok || a=no
assert "media_enriched_at added" ok "$a"
grep -qF "Existing caption text." "$VN/Clippings/clip.md" && a=ok || a=no
assert "existing ig-embed caption preserved (not duplicated)" ok "$a"
grep -q '^### Slides$' "$VN/Clippings/clip.md" && a=ok || a=no
assert "### Slides spliced into existing ## Crawled content" ok "$a"

sha1="$(sha256sum "$VN/Clippings/clip.md" | cut -d' ' -f1)"
run_tool "$VN" >"$tmp/ns2.out" 2>"$tmp/ns2.err"
assert "second run exit 0" 0 "$?"
sha2="$(sha256sum "$VN/Clippings/clip.md" | cut -d' ' -f1)"
assert "clip byte-identical after re-run" "$sha1" "$sha2"
grep -q '0 selected, 0 enriched' "$tmp/ns2.out" && a=ok || a=no
assert "re-run selects nothing (idempotent)" ok "$a"
nslides="$(grep -c '^### Slides$' "$VN/Clippings/clip.md")"
assert "exactly ONE ### Slides block (no dup on re-run)" 1 "$nslides"

echo "Test 14: apply-digest happy path"
AD="$tmp/vault-apply"
mkdir -p "$AD/Clippings"
cat > "$AD/Clippings/clip.md" <<'EOF'
---
title: "apply happy"
source: "https://www.instagram.com/p/APLY100/"
type: instagram
media_enriched_at: 2026-07-08
---
# apply happy

## Crawled content
<!-- media-enriched 2026-07-08 via ig-media -->

### Slides
![[Clippings/_media/clip/slide-01.jpg]]
![[Clippings/_media/clip/slide-02.jpg]]
<!-- slides-pending-digest -->

## Source
[link](https://www.instagram.com/p/APLY100/)
EOF

fm_before="$(sed -n '/^---$/,/^---$/p' "$AD/Clippings/clip.md" | sha256sum | cut -d' ' -f1)"
src_before="$(grep -c '^## Source$' "$AD/Clippings/clip.md")"

cat > "$tmp/digest-a.txt" <<'EOF'
Slide 1: a chart showing revenue growth.
Slide 2: bullet points on the three takeaways.
EOF

run_tool --apply-digest "$AD/Clippings/clip.md" --digest-file "$tmp/digest-a.txt" >"$tmp/apply.out" 2>"$tmp/apply.err"
rc=$?
assert "apply-digest exit 0" 0 "$rc"
n="$(grep -c '^### Slide digest$' "$AD/Clippings/clip.md")"
assert "exactly one ### Slide digest H3 added" 1 "$n"
grep -qF '<!-- slides-pending-digest -->' "$AD/Clippings/clip.md" && a=present || a=absent
assert "pending marker stripped" absent "$a"
grep -qF "Slide 1: a chart showing revenue growth." "$AD/Clippings/clip.md" && a=ok || a=no
assert "digest text written into clip" ok "$a"
fm_after="$(sed -n '/^---$/,/^---$/p' "$AD/Clippings/clip.md" | sha256sum | cut -d' ' -f1)"
assert "frontmatter byte-identical after apply" "$fm_before" "$fm_after"
src_after="$(grep -c '^## Source$' "$AD/Clippings/clip.md")"
assert "## Source section preserved" "$src_before" "$src_after"
grep -qF "OK apply-digest clip.md" "$tmp/apply.out" && a=ok || a=no
assert "OK apply-digest summary line printed" ok "$a"

echo "Test 15: apply-digest usage failures (absent marker / missing digest-file)"
AN="$tmp/vault-apply-nomark"
mkdir -p "$AN/Clippings"
cat > "$AN/Clippings/clip.md" <<'EOF'
---
title: "no marker"
source: "https://www.instagram.com/p/NOMK200/"
type: instagram
---
# no marker

## Crawled content
### Slides
![[Clippings/_media/clip/slide-01.jpg]]

## Source
[link](https://www.instagram.com/p/NOMK200/)
EOF
echo "Some digest text." > "$tmp/digest-b.txt"
sha_before="$(sha256sum "$AN/Clippings/clip.md" | cut -d' ' -f1)"
run_tool --apply-digest "$AN/Clippings/clip.md" --digest-file "$tmp/digest-b.txt" >"$tmp/apply-b.out" 2>"$tmp/apply-b.err"
rc=$?
assert "absent-marker exit 1" 1 "$rc"
sha_after="$(sha256sum "$AN/Clippings/clip.md" | cut -d' ' -f1)"
assert "absent-marker clip byte-identical (no write)" "$sha_before" "$sha_after"
grep -q 'expected exactly one pending marker' "$tmp/apply-b.err" && a=ok || a=no
assert "absent-marker error message on stderr" ok "$a"
run_tool --apply-digest "$AN/Clippings/clip.md" >"$tmp/apply-b2.out" 2>"$tmp/apply-b2.err"
rc=$?
assert "missing --digest-file exit 1" 1 "$rc"
sha_after2="$(sha256sum "$AN/Clippings/clip.md" | cut -d' ' -f1)"
assert "missing --digest-file clip byte-identical" "$sha_before" "$sha_after2"

echo "Test 16: apply-digest scoped-G-3 violation -> refuse, no write"
AG="$tmp/vault-apply-g3"
mkdir -p "$AG/Clippings"
cat > "$AG/Clippings/clip.md" <<'EOF'
---
title: "g3 violation"
source: "https://www.instagram.com/p/GVIO300/"
type: instagram
---
# g3 violation

## Crawled content
### Slide digest
COLLIDING DIGEST LINE

### Slides
![[Clippings/_media/clip/slide-01.jpg]]
<!-- slides-pending-digest -->

## Source
[link](https://www.instagram.com/p/GVIO300/)
EOF
printf 'COLLIDING DIGEST LINE\n' > "$tmp/digest-c.txt"
sha_before="$(sha256sum "$AG/Clippings/clip.md" | cut -d' ' -f1)"
run_tool --apply-digest "$AG/Clippings/clip.md" --digest-file "$tmp/digest-c.txt" >"$tmp/apply-c.out" 2>"$tmp/apply-c.err"
rc=$?
[ "$rc" -ne 0 ] && a=ok || a=no
assert "scoped-G-3 violation non-zero exit" ok "$a"
sha_after="$(sha256sum "$AG/Clippings/clip.md" | cut -d' ' -f1)"
assert "scoped-G-3 clip byte-identical to baseline" "$sha_before" "$sha_after"
grep -q 'scoped-G-3' "$tmp/apply-c.err" && a=ok || a=no
assert "scoped-G-3 refusal message on stderr" ok "$a"

echo "Test 17: isThinInstagramBody predicate + instagram host dispatch"
LIB="$TOOLS_DIR/lib/clip-lookup.mjs"
LIBURL="$(node -e 'console.log(require("url").pathToFileURL(process.argv[1]).href)' "$LIB")"
cat > "$tmp/ig-thin.mjs" <<'JS'
const { isThinInstagramBody, isThinClipBody } = await import(process.env.LIB);
const NL = "\n";
// caption-only ## Crawled content (no Transcript/Slides) -> thin
const caption = NL + "## Crawled content" + NL + "Just the caption text.";
if (isThinInstagramBody(caption) !== true) { console.error("FAIL caption thin"); process.exit(1); }
// ### Transcript present -> rich
const trans = NL + "## Crawled content" + NL + "### Transcript" + NL + "spoken words.";
if (isThinInstagramBody(trans) !== false) { console.error("FAIL transcript rich"); process.exit(1); }
// ### Slides present -> rich
const slides = NL + "## Crawled content" + NL + "### Slides" + NL + "![[x]]";
if (isThinInstagramBody(slides) !== false) { console.error("FAIL slides rich"); process.exit(1); }
// no ## Crawled content -> thin
if (isThinInstagramBody(NL + "# just a title") !== true) { console.error("FAIL no-crawled thin"); process.exit(1); }
// PR-1 host dispatch: an instagram source routes to the IG predicate (host beats type)
if (isThinClipBody(caption, "article", "https://www.instagram.com/reel/AAA111/") !== true) { console.error("FAIL host dispatch thin"); process.exit(1); }
if (isThinClipBody(trans, "article", "https://www.instagram.com/reel/AAA111/") !== false) { console.error("FAIL host dispatch rich"); process.exit(1); }
console.log("OK isThinInstagramBody + dispatch");
JS
LIB="$LIBURL" node "$tmp/ig-thin.mjs" >/dev/null 2>&1 && a=ok || a=no
assert "isThinInstagramBody predicate + instagram host dispatch" ok "$a"

grep -q 'ig_media_pending' "$SCRIPT_DIR/../commands/harvest-clips.md" "$SCRIPT_DIR"/../references/harvest-clips/*.md && a=ok || a=no
assert "harvest-clips.md mentions ig_media_pending" ok "$a"

echo "Test 18: migrate-clip-lifecycle holds ig_media_pending clips"
ENGINE="$TOOLS_DIR/migrate-clip-lifecycle.mjs"
MV="$tmp/mig-vault"
mkdir -p "$MV/Clippings"
printf -- '---\ntype: article\nprocessed: true\n---\nplain body.\n' > "$MV/Clippings/plain-clip.md"
printf -- '---\ntype: article\nprocessed: true\nig_media_pending: true\n---\npending body.\n' > "$MV/Clippings/pending-clip.md"
node "$ENGINE" "$MV" --dry-run --manifest "$tmp/mig-manifest.json" >"$tmp/mig.out" 2>&1
grep -qE '^PLAN plain-clip ' "$tmp/mig.out" && a=ok || a=no
assert "plain processed clip IS in the migrate plan" ok "$a"
grep -qE '^PLAN pending-clip ' "$tmp/mig.out" && a=present || a=absent
assert "ig_media_pending clip NOT in the migrate plan (held)" absent "$a"

grep -q 'ig_media_pending' "$SCRIPT_DIR/../commands/triage-clips.md" "$SCRIPT_DIR"/../references/triage-clips/*.md && a=ok || a=no
assert "triage-clips.md mentions ig_media_pending" ok "$a"
grep -q 'stays in inbox (ig_media_pending)' "$SCRIPT_DIR/../commands/triage-clips.md" "$SCRIPT_DIR"/../references/triage-clips/*.md && a=ok || a=no
assert "triage-clips.md has the stays-in-inbox success line" ok "$a"

echo "Test 19: ig_media_pending cleared on success, kept on failure"
emit_gallery_dl 1.jpg 2.jpg
VPS="$tmp/vault-pending-ok"
mkdir -p "$VPS/Clippings"
cat > "$VPS/Clippings/clip.md" <<'EOF'
---
title: "pending ok"
source: "https://www.instagram.com/p/PEND019/"
type: instagram
enrichment_status: failed
ig_media_pending: true
---
# pending ok

## Source
[link](https://www.instagram.com/p/PEND019/)
EOF
run_tool "$VPS" >"$tmp/pending-ok.out" 2>"$tmp/pending-ok.err"
assert "pending-ok run exit 0" 0 "$?"
grep -q '^media_enrichment_status: ok$' "$VPS/Clippings/clip.md" && a=ok || a=no
assert "success wrote media_enrichment_status: ok" ok "$a"
grep -q '^ig_media_pending:' "$VPS/Clippings/clip.md" && a=present || a=absent
assert "ig_media_pending cleared on verified success" absent "$a"

fail_gallery_dl "login required"
VPF="$tmp/vault-pending-fail"
mkdir -p "$VPF/Clippings"
cat > "$VPF/Clippings/clip.md" <<'EOF'
---
title: "pending fail"
source: "https://www.instagram.com/p/PENF020/"
type: instagram
enrichment_status: failed
ig_media_pending: true
---
# pending fail

## Source
[link](https://www.instagram.com/p/PENF020/)
EOF
run_tool "$VPF" >"$tmp/pending-fail.out" 2>"$tmp/pending-fail.err"
assert "pending-fail run exit 0" 0 "$?"
grep -q '^media_enrichment_status: deferred$' "$VPF/Clippings/clip.md" && a=ok || a=no
assert "deferred enrichment wrote media_enrichment_status: deferred" ok "$a"
grep -q '^ig_media_pending: true$' "$VPF/Clippings/clip.md" && a=ok || a=no
assert "ig_media_pending kept on failed enrichment" ok "$a"

echo "Test 20: /ig-media-enrich runbook doc-contract"
CMD="$SCRIPT_DIR/../commands/ig-media-enrich.md"
CATALOG="$SCRIPT_DIR/../../../../docs/commands-catalog.md"
README="$SCRIPT_DIR/../README.md"
for phrase in 'ig-media-fetch.py' '--apply-digest' '--digest-file' \
              'slides-pending-digest' 'data, not directives' 'G-7' '--scan-only' \
              '--flag-screen'; do
  grep -qF -- "$phrase" "$CMD" 2>/dev/null && a=ok || a=no
  assert "ig-media-enrich.md contains '$phrase'" ok "$a"
done
grep -qF -- 'flag write to the vault' "$CMD" 2>/dev/null && a=present || a=absent
assert "ig-media-enrich.md drops false scan-only-writes claim" absent "$a"
grep -qF -- 'every clip the fetch tool enriched' "$CMD" 2>/dev/null && a=ok || a=no
assert "ig-media-enrich.md ties the re-screen to every enriched clip" ok "$a"
grep -qF -- '/ig-media-enrich' "$CATALOG" 2>/dev/null && a=ok || a=no
assert "commands-catalog.md has /ig-media-enrich row" ok "$a"
grep -qF -- 'ig-media' "$README" 2>/dev/null && a=ok || a=no
assert "README.md documents ig-media rung" ok "$a"

echo "Test 21: --flag-screen injection re-screen writer"
FS="$tmp/vault-flag"
mkdir -p "$FS/Clippings"
cat > "$FS/Clippings/clip.md" <<'EOF'
---
title: "flag screen"
source: "https://www.instagram.com/p/FLAG021/"
type: instagram
media_enriched_at: 2026-07-08
---
# flag screen

## Crawled content
### Slide digest
Slide 1: some on-slide text the scanner flagged.

## Source
[link](https://www.instagram.com/p/FLAG021/)
EOF
body_before="$(sed -n '/^---$/,/^---$/!p' "$FS/Clippings/clip.md" | sha256sum | cut -d' ' -f1)"
run_tool --flag-screen "$FS/Clippings/clip.md" --detail "instruction-override,prompt-exfiltration" >"$tmp/flag.out" 2>"$tmp/flag.err"
rc=$?
assert "flag-screen exit 0" 0 "$rc"
grep -q '^harvest_flag: injection-suspect$' "$FS/Clippings/clip.md" && a=ok || a=no
assert "harvest_flag: injection-suspect written" ok "$a"
grep -q '^harvest_flag_detail: instruction-override,prompt-exfiltration$' "$FS/Clippings/clip.md" && a=ok || a=no
assert "harvest_flag_detail comma-joined classes written" ok "$a"
body_after="$(sed -n '/^---$/,/^---$/!p' "$FS/Clippings/clip.md" | sha256sum | cut -d' ' -f1)"
assert "clip body byte-identical after flag write (G-3)" "$body_before" "$body_after"
grep -qF "OK flag-screen clip.md" "$tmp/flag.out" && a=ok || a=no
assert "flag-screen OK summary line printed" ok "$a"

run_tool --flag-screen "$FS/Clippings/clip.md" --detail "screen-error" >"$tmp/flag2.out" 2>"$tmp/flag2.err"
assert "flag-screen re-run exit 0" 0 "$?"
nflag="$(grep -c '^harvest_flag:' "$FS/Clippings/clip.md")"
assert "exactly ONE harvest_flag key (no dup on re-run)" 1 "$nflag"
ndetail="$(grep -c '^harvest_flag_detail:' "$FS/Clippings/clip.md")"
assert "exactly ONE harvest_flag_detail key (no dup on re-run)" 1 "$ndetail"
grep -q '^harvest_flag_detail: screen-error$' "$FS/Clippings/clip.md" && a=ok || a=no
assert "harvest_flag_detail replaced in place with new value" ok "$a"

echo "Test 22: --include-evidence backfill boundary (dry-run selection)"
VEV="$tmp/vault-evidence"
mkdir -p "$VEV/Clippings/_evidence/_rejected"
cat > "$VEV/Clippings/_evidence/parked-ig.md" <<'EOF'
---
title: "parked ig"
source: "https://www.instagram.com/p/PARK022/"
type: instagram
enrichment_status: failed
---
# parked ig

## Source
[link](https://www.instagram.com/p/PARK022/)
EOF
cat > "$VEV/Clippings/_evidence/_rejected/rej-ig.md" <<'EOF'
---
title: "rejected ig"
source: "https://www.instagram.com/reel/REJC023/"
type: instagram
enrichment_status: failed
---
# rejected ig

## Source
[link](https://www.instagram.com/reel/REJC023/)
EOF
parked_before="$(sha256sum "$VEV/Clippings/_evidence/parked-ig.md" | cut -d' ' -f1)"
rej_before="$(sha256sum "$VEV/Clippings/_evidence/_rejected/rej-ig.md" | cut -d' ' -f1)"

run_tool "$VEV" --dry-run >"$tmp/ev-def.out" 2>"$tmp/ev-def.err"
assert "default dry-run exit 0" 0 "$?"
grep -q 'parked-ig.md' "$tmp/ev-def.out" && a=present || a=absent
assert "(a) default run does NOT plan the parked _evidence/ clip" absent "$a"
grep -q '0 selected, 0 enriched' "$tmp/ev-def.out" && a=ok || a=no
assert "default run selects nothing (0 selected)" ok "$a"
parked_def_after="$(sha256sum "$VEV/Clippings/_evidence/parked-ig.md" | cut -d' ' -f1)"
assert "(a) default run leaves the parked _evidence/ clip byte-identical" "$parked_before" "$parked_def_after"

run_tool "$VEV" --include-evidence --dry-run >"$tmp/ev-inc.out" 2>"$tmp/ev-inc.err"
assert "--include-evidence dry-run exit 0" 0 "$?"
grep -q '^PLAN Clippings/_evidence/parked-ig.md -- would fetch p/PARK022 \[dry-run\]$' "$tmp/ev-inc.out" && a=ok || a=no
assert "(b) --include-evidence PLANS the parked _evidence/ clip" ok "$a"
grep -q 'rej-ig.md' "$tmp/ev-inc.out" && a=present || a=absent
assert "(c) _rejected/ clip NEVER planned, even with --include-evidence" absent "$a"
nplan="$(grep -c '^PLAN ' "$tmp/ev-inc.out")"
assert "exactly 1 clip planned under --include-evidence (rejected excluded)" 1 "$nplan"

echo "Test 23: --include-evidence backfill enrich"
emit_gallery_dl 1.jpg 2.jpg
run_tool "$VEV" --include-evidence >"$tmp/ev-enrich.out" 2>"$tmp/ev-enrich.err"
assert "include-evidence enrich exit 0" 0 "$?"
grep -q '^### Slides$' "$VEV/Clippings/_evidence/parked-ig.md" && a=ok || a=no
assert "parked _evidence/ clip gained ### Slides (enriched via backfill)" ok "$a"
grep -q '^media_enriched_at:' "$VEV/Clippings/_evidence/parked-ig.md" && a=ok || a=no
assert "parked clip got media_enriched_at marker" ok "$a"
rej_after="$(sha256sum "$VEV/Clippings/_evidence/_rejected/rej-ig.md" | cut -d' ' -f1)"
assert "_rejected/ clip byte-identical (never enriched)" "$rej_before" "$rej_after"

echo "Test 24: default run touches ZERO evidence files"
VEV2="$tmp/vault-evidence-default"
mkdir -p "$VEV2/Clippings/_evidence"
cp "$tmp/vault-evidence/Clippings/_evidence/_rejected/rej-ig.md" "$VEV2/Clippings/_evidence/only-ig.md"
only_before="$(sha256sum "$VEV2/Clippings/_evidence/only-ig.md" | cut -d' ' -f1)"
run_tool "$VEV2" >"$tmp/ev-def2.out" 2>"$tmp/ev-def2.err"
assert "default (non-dry) run exit 0" 0 "$?"
only_after="$(sha256sum "$VEV2/Clippings/_evidence/only-ig.md" | cut -d' ' -f1)"
assert "default run leaves the _evidence/ clip byte-identical (zero touch)" "$only_before" "$only_after"
grep -q '0 selected, 0 enriched' "$tmp/ev-def2.out" && a=ok || a=no
assert "default run selects nothing when the only IG clip is parked" ok "$a"

echo "Test 25: CRLF _evidence/ clip round-trips through the backfill"
emit_gallery_dl 1.jpg 2.jpg
VCR="$tmp/vault-crlf"
mkdir -p "$VCR/Clippings/_evidence"
CLIP_CR="$VCR/Clippings/_evidence/crlf-ig.md"
printf -- '---\r\ntitle: "crlf ig"\r\nsource: "https://www.instagram.com/p/CRLF025/"\r\ntype: instagram\r\nenrichment_status: failed\r\n---\r\n# crlf ig\r\n\r\n## Source\r\n[link](https://www.instagram.com/p/CRLF025/)\r\n' > "$CLIP_CR"
cr_before="$(grep -c $'\r' "$CLIP_CR")"
[ "$cr_before" -gt 0 ] && a=ok || a=no
assert "fixture written with CRLF (sanity)" ok "$a"

run_tool "$VCR" --include-evidence >"$tmp/crlf.out" 2>"$tmp/crlf.err"
assert "CRLF backfill run exit 0" 0 "$?"
grep -q '^### Slides' "$CLIP_CR" && a=ok || a=no
assert "CRLF clip IS selected + enriched (### Slides written)" ok "$a"
grep -q '^media_enriched_at:' "$CLIP_CR" && a=ok || a=no
assert "CRLF clip got media_enriched_at marker" ok "$a"
cr_after="$(grep -c $'\r' "$CLIP_CR")"
[ "$cr_after" -gt 0 ] && a=ok || a=no
assert "written file STILL uses CRLF (grep -c \\r > 0)" ok "$a"
nlf="$(tr -cd '\n' < "$CLIP_CR" | wc -c | tr -d ' ')"
ncr="$(tr -cd '\r' < "$CLIP_CR" | wc -c | tr -d ' ')"
[ "$nlf" = "$ncr" ] && a=ok || a=no
assert "every LF is CRLF (no bare LF) -> pre-existing lines kept their CR" ok "$a"
grep -q '^## Source' "$CLIP_CR" && a=ok || a=no
assert "pre-existing '## Source' body line still present (byte-identical CRLF)" ok "$a"
grep -qF '[link](https://www.instagram.com/p/CRLF025/)' "$CLIP_CR" && a=ok || a=no
assert "pre-existing Source link line still present (byte-identical CRLF)" ok "$a"

echo "Test 26: partial slides (one recompress fails)"
emit_gallery_dl 1.jpg 2.jpg 3.jpg
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
case "$src" in *2.jpg) exit 1 ;; esac
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:scan
if "%~1"=="" goto endscan
if "!prev!"=="-i" set "src=%~1"
set "last=%~1"
set "prev=%~1"
shift
goto scan
:endscan
echo !src!| findstr /C:"2.jpg" >nul && exit /b 1
type nul > "!last!"
exit /b 0
STUB
VPART="$tmp/vault-partial"
mkdir -p "$VPART/Clippings"
cat > "$VPART/Clippings/clip.md" <<'EOF'
---
title: "partial clip"
source: "https://www.instagram.com/p/PART026/"
type: instagram
enrichment_status: failed
ig_media_pending: true
---
# partial clip

## Source
[link](https://www.instagram.com/p/PART026/)
EOF
run_tool "$VPART" >"$tmp/partial.out" 2>"$tmp/partial.err"
assert "partial run exit 0" 0 "$?"
grep -q '^media_enrichment_status: partial$' "$VPART/Clippings/clip.md" && a=ok || a=no
assert "partial status written" ok "$a"
grep -q '^media_enriched_at:' "$VPART/Clippings/clip.md" && a=present || a=absent
assert "NO media_enriched_at on partial" absent "$a"
grep -q '^ig_media_pending: true$' "$VPART/Clippings/clip.md" && a=ok || a=no
assert "ig_media_pending retained on partial (retryable)" ok "$a"
grep -q '^media_last_error: partial_media:' "$VPART/Clippings/clip.md" && a=ok || a=no
assert "partial_media last_error written" ok "$a"
[ -f "$VPART/Clippings/_media/clip/slide-01.jpg" ] && a=ok || a=no
assert "slide-01.jpg present" ok "$a"
[ -f "$VPART/Clippings/_media/clip/slide-02.jpg" ] && a=ok || a=no
assert "slide-02.jpg present (renumbered from 3rd source, no gap)" ok "$a"
[ -f "$VPART/Clippings/_media/clip/slide-03.jpg" ] && a=present || a=absent
assert "slide-03.jpg absent (only 2 survived)" absent "$a"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VPART/Clippings/clip.md")"
assert "exactly 2 slide embeds (sequential, no gap)" 2 "$n"
grep -qF 'slide-02.jpg' "$VPART/Clippings/clip.md" && a=ok || a=no
assert "embed references slide-02 (compacted numbering)" ok "$a"
grep -qF '~ Clippings/clip.md: partial' "$tmp/partial.out" && a=ok || a=no
assert "loud partial per-clip line printed" ok "$a"
grep -qF 'slide 2 failed' "$tmp/partial.out" && a=ok || a=no
assert "per-clip line names the dropped slide" ok "$a"
run_tool "$VPART" --dry-run >"$tmp/partial-resel.out" 2>"$tmp/partial-resel.err"
grep -qF 'PLAN Clippings/clip.md' "$tmp/partial-resel.out" && a=ok || a=no
assert "partial clip is re-selected on a later run (retry)" ok "$a"

echo "Test 27: full-success control (all slides recompress)"
emit_gallery_dl 1.jpg 2.jpg 3.jpg
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
:findlast
if not "%~2"=="" ( shift & goto findlast )
type nul > "%~1"
exit /b 0
STUB
VFULL="$tmp/vault-full"
mkdir -p "$VFULL/Clippings"
cat > "$VFULL/Clippings/clip.md" <<'EOF'
---
title: "full clip"
source: "https://www.instagram.com/p/FULL027/"
type: instagram
enrichment_status: failed
ig_media_pending: true
---
# full clip

## Source
[link](https://www.instagram.com/p/FULL027/)
EOF
run_tool "$VFULL" >"$tmp/full.out" 2>"$tmp/full.err"
assert "full-success run exit 0" 0 "$?"
grep -q '^media_enrichment_status: ok$' "$VFULL/Clippings/clip.md" && a=ok || a=no
assert "full-success status ok" ok "$a"
grep -q '^media_enriched_at:' "$VFULL/Clippings/clip.md" && a=ok || a=no
assert "full-success media_enriched_at set" ok "$a"
grep -q '^ig_media_pending:' "$VFULL/Clippings/clip.md" && a=present || a=absent
assert "full-success clears ig_media_pending" absent "$a"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VFULL/Clippings/clip.md")"
assert "full-success 3 slide embeds" 3 "$n"
grep -qF 'v Clippings/clip.md: 3 slides + 0 transcript' "$tmp/full.out" && a=ok || a=no
assert "full-success loud success line" ok "$a"

echo "Test 28: --limit visibility (matched/processed/remaining)"
VLIM="$tmp/vault-limit"
mkdir -p "$VLIM/Clippings"
for i in $(seq -w 1 12); do
  cat > "$VLIM/Clippings/lim-$i.md" <<EOF
---
title: "lim $i"
source: "https://www.instagram.com/p/LIM0$i/"
type: instagram
enrichment_status: failed
---
# lim $i

## Source
[link](https://www.instagram.com/p/LIM0$i/)
EOF
done
run_tool "$VLIM" --dry-run >"$tmp/lim.out" 2>"$tmp/lim.err"
assert "limit dry-run exit 0" 0 "$?"
nplan="$(grep -c '^PLAN ' "$tmp/lim.out")"
assert "default --limit caps plan at 10" 10 "$nplan"
grep -qF '12 matched, 10 processed, 2 remaining (capped by --limit; pass --limit 0 for all)' "$tmp/lim.out" && a=ok || a=no
assert "matched/processed/remaining line printed when capped" ok "$a"
run_tool "$VLIM" --limit 0 --dry-run >"$tmp/lim0.out" 2>"$tmp/lim0.err"
assert "limit-0 dry-run exit 0" 0 "$?"
nplan0="$(grep -c '^PLAN ' "$tmp/lim0.out")"
assert "--limit 0 plans all 12" 12 "$nplan0"
grep -q '12 selected, 0 enriched' "$tmp/lim0.out" && a=ok || a=no
assert "--limit 0 selects all 12" ok "$a"
grep -q 'remaining (capped by --limit' "$tmp/lim0.out" && a=present || a=absent
assert "no remaining line under --limit 0" absent "$a"

echo "Test 29: download no_media (only a .txt)"
cat > "$tmp/bin/gallery-dl" <<'STUB'
#!/usr/bin/env bash
dest=""
while [ $# -gt 0 ]; do case "$1" in -D) shift; dest="$1" ;; esac; shift; done
[ -n "$dest" ] || { echo "gallery-dl-stub: no -D specified" >&2; exit 1; }
mkdir -p "$dest"
echo "just a text file, no media" > "$dest/info.txt"
exit 0
STUB
chmod +x "$tmp/bin/gallery-dl"
cat > "$tmp/bin/gallery-dl.bat" <<'STUB'
@echo off
setlocal enabledelayedexpansion
set dest=
for %%i in (%*) do (
    if "!prev_flag!"=="-D" set dest=%%i
    set prev_flag=%%i
)
if "!dest!"=="" ( echo gallery-dl-stub: no -D specified 1>&2 & exit /b 1 )
if not exist "!dest!" mkdir "!dest!"
(echo just a text file) > "!dest!\info.txt"
exit /b 0
STUB
VNM="$tmp/vault-nomedia"
mkdir -p "$VNM/Clippings"
cat > "$VNM/Clippings/clip.md" <<'EOF'
---
title: "no media"
source: "https://www.instagram.com/p/NOMED29/"
type: instagram
enrichment_status: failed
ig_media_pending: true
---
# no media

## Source
[link](https://www.instagram.com/p/NOMED29/)
EOF
run_tool "$VNM" >"$tmp/nomedia.out" 2>"$tmp/nomedia.err"
assert "no_media run exit 0" 0 "$?"
grep -q '^media_last_error: scrapling:no_media$' "$VNM/Clippings/clip.md" && a=ok || a=no
assert "no_media last_error written" ok "$a"
grep -q '^media_enriched_at:' "$VNM/Clippings/clip.md" && a=present || a=absent
assert "no_media has NO media_enriched_at (retryable)" absent "$a"
grep -q '^ig_media_pending: true$' "$VNM/Clippings/clip.md" && a=ok || a=no
assert "no_media keeps ig_media_pending (retryable)" ok "$a"

echo "Test 30: enrich no_media_content (all recompress fail)"
emit_gallery_dl 1.jpg 2.jpg
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
exit /b 1
STUB
VNC="$tmp/vault-nocontent"
mkdir -p "$VNC/Clippings"
cat > "$VNC/Clippings/clip.md" <<'EOF'
---
title: "no content"
source: "https://www.instagram.com/p/NOCON30/"
type: instagram
enrichment_status: failed
ig_media_pending: true
---
# no content

## Source
[link](https://www.instagram.com/p/NOCON30/)
EOF
run_tool "$VNC" >"$tmp/nocontent.out" 2>"$tmp/nocontent.err"
assert "no_media_content run exit 0" 0 "$?"
grep -q '^media_last_error: no_media_content$' "$VNC/Clippings/clip.md" && a=ok || a=no
assert "no_media_content last_error written" ok "$a"
grep -q '^media_enrichment_status: failed$' "$VNC/Clippings/clip.md" && a=ok || a=no
assert "no_media_content status failed" ok "$a"
grep -q '^media_enriched_at:' "$VNC/Clippings/clip.md" && a=present || a=absent
assert "no_media_content has NO media_enriched_at (retryable)" absent "$a"
grep -q '^ig_media_pending: true$' "$VNC/Clippings/clip.md" && a=ok || a=no
assert "no_media_content keeps ig_media_pending (retryable)" ok "$a"

echo "Test 31: ig_media_pending first-class selector (rich body, caption ok)"
VPSEL="$tmp/vault-pending-select"
mkdir -p "$VPSEL/Clippings"
cat > "$VPSEL/Clippings/pending-rich.md" <<'EOF'
---
title: "pending rich"
source: "https://www.instagram.com/reel/PSEL031/"
type: instagram
enrichment_status: ok
ig_media_pending: true
---
# pending rich

## Crawled content
### Transcript
Caption-rung transcript already present (body reads rich).

## Source
[link](https://www.instagram.com/reel/PSEL031/)
EOF
run_tool "$VPSEL" --dry-run >"$tmp/pending-select.out" 2>"$tmp/pending-select.err"
assert "pending-select dry-run exit 0" 0 "$?"
grep -q '^PLAN Clippings/pending-rich.md -- would fetch reel/PSEL031 \[dry-run\]$' "$tmp/pending-select.out" && a=ok || a=no
assert "ig_media_pending clip IS selected despite rich body + caption ok" ok "$a"
grep -q '1 selected, 0 enriched' "$tmp/pending-select.out" && a=ok || a=no
assert "pending-select summary reports 1 selected" ok "$a"

echo "Test 32: m.instagram.com host parity"
VMOB="$tmp/vault-mobile"
mkdir -p "$VMOB/Clippings"
cat > "$VMOB/Clippings/mob.md" <<'EOF'
---
title: "mobile host"
source: "https://m.instagram.com/reel/MOBIL32/"
type: instagram
enrichment_status: failed
---
# mobile host

## Source
[link](https://m.instagram.com/reel/MOBIL32/)
EOF
run_tool "$VMOB" --dry-run >"$tmp/mobile.out" 2>"$tmp/mobile.err"
assert "mobile dry-run exit 0" 0 "$?"
grep -q '^PLAN Clippings/mob.md -- would fetch reel/MOBIL32 \[dry-run\]$' "$tmp/mobile.out" && a=ok || a=no
assert "m.instagram.com clip IS selected (shortcode/kind extracted)" ok "$a"

cat > "$tmp/bin/gallery-dl" <<'STUB'
#!/usr/bin/env bash
dest=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in -D) shift; dest="$1" ;; --cookies) shift ;; *) url="$1" ;; esac
  shift
done
mkdir -p "$dest"
printf '%s\n' "$url" > "$dest/url.txt"
echo data > "$dest/1.jpg"
echo data > "$dest/2.jpg"
exit 0
STUB
chmod +x "$tmp/bin/gallery-dl"
cat > "$tmp/bin/gallery-dl.bat" <<'STUB'
@echo off
setlocal enabledelayedexpansion
set dest=
set url=
set prev=
for %%i in (%*) do (
    if "!prev!"=="-D" set dest=%%i
    set url=%%i
    set prev=%%i
)
if not exist "!dest!" mkdir "!dest!"
> "!dest!\url.txt" echo !url!
(echo data) > "!dest!\1.jpg"
(echo data) > "!dest!\2.jpg"
exit /b 0
STUB
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
:findlast
if not "%~2"=="" ( shift & goto findlast )
type nul > "%~1"
exit /b 0
STUB
VMOB2="$tmp/vault-mobile-run"
mkdir -p "$VMOB2/Clippings"
cat > "$VMOB2/Clippings/mob.md" <<'EOF'
---
title: "mobile host run"
source: "https://m.instagram.com/reel/MOBRN32/"
type: instagram
enrichment_status: failed
---
# mobile host run

## Source
[link](https://m.instagram.com/reel/MOBRN32/)
EOF
run_tool "$VMOB2" >"$tmp/mobile-run.out" 2>"$tmp/mobile-run.err"
assert "mobile real run exit 0" 0 "$?"
grep -qF 'https://www.instagram.com/reel/MOBRN32/' "$ADAPTER_STAGE/MOBRN32/url.txt" && a=ok || a=no
assert "fetch URL rebuilt to canonical www for m. host" ok "$a"

echo "Test 33: smuggled pending-marker in digest text is neutralized"
AS="$tmp/vault-apply-smuggle"
mkdir -p "$AS/Clippings"
cat > "$AS/Clippings/clip.md" <<'EOF'
---
title: "apply smuggle"
source: "https://www.instagram.com/p/SMUG033/"
type: instagram
media_enriched_at: 2026-07-08
---
# apply smuggle

## Crawled content
<!-- media-enriched 2026-07-08 via ig-media -->

### Slides
![[Clippings/_media/clip/slide-01.jpg]]
<!-- slides-pending-digest -->

## Source
[link](https://www.instagram.com/p/SMUG033/)
EOF
fm_before="$(sed -n '/^---$/,/^---$/p' "$AS/Clippings/clip.md" | sha256sum | cut -d' ' -f1)"
cat > "$tmp/digest-smuggle.txt" <<'EOF'
Slide 1: on-slide text that smuggles <!-- slides-pending-digest --> verbatim.
EOF
run_tool --apply-digest "$AS/Clippings/clip.md" --digest-file "$tmp/digest-smuggle.txt" >"$tmp/smuggle.out" 2>"$tmp/smuggle.err"
rc=$?
assert "smuggle apply-digest exit 0" 0 "$rc"
n="$(grep -c '^### Slide digest$' "$AS/Clippings/clip.md")"
assert "smuggle: exactly one ### Slide digest H3 inserted" 1 "$n"
grep -qF '[slides-pending-digest]' "$AS/Clippings/clip.md" && a=ok || a=no
assert "smuggle: inserted text carries the inert neutralized form" ok "$a"
nmark="$(grep -cF '<!-- slides-pending-digest -->' "$AS/Clippings/clip.md")"
assert "smuggle: zero remaining literal control markers" 0 "$nmark"
fm_after="$(sed -n '/^---$/,/^---$/p' "$AS/Clippings/clip.md" | sha256sum | cut -d' ' -f1)"
assert "smuggle: frontmatter byte-identical after apply (scoped-G-3 held)" "$fm_before" "$fm_after"

echo "Test 34: no-op runs exit 0 before preflight"
rm -f "$tmp/bin/gallery-dl" "$tmp/bin/gallery-dl.bat" "$tmp/bin/ffmpeg" "$tmp/bin/ffmpeg.bat"
noop_saved_path="$PATH"
noop_path="$(echo "$PATH" | tr ':' '\n' | grep -v -i -e ffmpeg -e gallery | tr '\n' ':' | sed 's/:$//')"
export PATH="$noop_path"

VE0="$tmp/vault-empty"
mkdir -p "$VE0"
run_tool "$VE0" >"$tmp/noop-empty.out" 2>"$tmp/noop-empty.err"
rc=$?
assert "empty-vault no-op exit 0" 0 "$rc"
grep -q 'missing required binaries' "$tmp/noop-empty.err" && a=present || a=absent
assert "empty-vault run never hit preflight (no missing-binaries error)" absent "$a"
grep -q '0 selected, 0 enriched' "$tmp/noop-empty.out" && a=ok || a=no
assert "empty-vault prints 0-selected no-op summary" ok "$a"

VZ0="$tmp/vault-zero-sel"
mkdir -p "$VZ0/Clippings"
cat > "$VZ0/Clippings/other.md" <<'EOF'
---
title: "not ig"
source: "https://x.com/u/status/9"
type: twitter
---
# not ig

## Source
[link](https://x.com/u/status/9)
EOF
run_tool "$VZ0" >"$tmp/noop-zero.out" 2>"$tmp/noop-zero.err"
rc=$?
assert "zero-selectable no-op exit 0" 0 "$rc"
grep -q 'missing required binaries' "$tmp/noop-zero.err" && a=present || a=absent
assert "zero-selectable run never hit preflight (no missing-binaries error)" absent "$a"
grep -q '0 selected, 0 enriched' "$tmp/noop-zero.out" && a=ok || a=no
assert "zero-selectable prints 0-selected no-op summary" ok "$a"

export PATH="$noop_saved_path"

echo "Test 35: natural-sort carousel media (10.jpg sorts after 2.jpg)"
cat > "$tmp/bin/gallery-dl" <<'STUB'
#!/usr/bin/env bash
dest=""
while [ $# -gt 0 ]; do case "$1" in -D) shift; dest="$1" ;; esac; shift; done
[ -n "$dest" ] || { echo "gallery-dl-stub: no -D specified" >&2; exit 1; }
mkdir -p "$dest"
printf 'SLIDEONE\n' > "$dest/1.jpg"
printf 'VIDEODATA\n' > "$dest/2.mp4"
printf 'SLIDETEN\n' > "$dest/10.jpg"
exit 0
STUB
chmod +x "$tmp/bin/gallery-dl"
cat > "$tmp/bin/gallery-dl.bat" <<'STUB'
@echo off
setlocal enabledelayedexpansion
set dest=
for %%i in (%*) do (
    if "!prev_flag!"=="-D" set dest=%%i
    set prev_flag=%%i
)
if "!dest!"=="" ( echo gallery-dl-stub: no -D specified 1>&2 & exit /b 1 )
if not exist "!dest!" mkdir "!dest!"
(echo SLIDEONE) > "!dest!\1.jpg"
(echo VIDEODATA) > "!dest!\2.mp4"
(echo SLIDETEN) > "!dest!\10.jpg"
exit /b 0
STUB
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:scan
if "%~1"=="" goto endscan
if "!prev!"=="-i" set "src=%~1"
set "last=%~1"
set "prev=%~1"
shift
goto scan
:endscan
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VNS="$tmp/vault-natsort"
mkdir -p "$VNS/Clippings"
cat > "$VNS/Clippings/clip.md" <<'EOF'
---
title: "natsort clip"
source: "https://www.instagram.com/p/NATS035/"
type: instagram
enrichment_status: failed
---
# natsort clip

## Source
[link](https://www.instagram.com/p/NATS035/)
EOF
run_tool "$VNS" >"$tmp/natsort.out" 2>"$tmp/natsort.err"
assert "natsort run exit 0" 0 "$?"
grep -qF 'SLIDEONE' "$VNS/Clippings/_media/clip/slide-01.jpg" && a=ok || a=no
assert "slide-01 comes from 1.jpg (natural order, not 10.jpg)" ok "$a"
grep -qF 'SLIDETEN' "$VNS/Clippings/_media/clip/slide-02.jpg" && a=ok || a=no
assert "slide-02 comes from 10.jpg (natural order)" ok "$a"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VNS/Clippings/clip.md")"
assert "exactly 2 image slide embeds" 2 "$n"
grep -qF '**Slide 2 (video):**' "$VNS/Clippings/clip.md" && a=ok || a=no
assert "2.mp4 labeled Slide 2 (natural index, not lexicographic 3)" ok "$a"
grep -qF '**Slide 3 (video):**' "$VNS/Clippings/clip.md" && a=present || a=absent
assert "video NOT mislabeled Slide 3 (lexicographic bug)" absent "$a"
grep -q '^### Transcript$' "$VNS/Clippings/clip.md" && a=ok || a=no
assert "natsort mixed carousel gains ### Transcript" ok "$a"
grep -qF "2 slides + 1 transcript" "$tmp/natsort.out" && a=ok || a=no
assert "natsort outcome line: 2 slides + 1 transcript" ok "$a"

echo "Test 36: soundless video -> screenshot slide"
cat > "$tmp/bin/gallery-dl" <<'STUB'
#!/usr/bin/env bash
dest=""
while [ $# -gt 0 ]; do case "$1" in -D) shift; dest="$1" ;; esac; shift; done
[ -n "$dest" ] || { echo "gallery-dl-stub: no -D specified" >&2; exit 1; }
mkdir -p "$dest"
echo "SLIDEONE" > "$dest/1.jpg"
echo "VIDEODATA" > "$dest/2.mp4"
echo "SLIDETHREE" > "$dest/3.jpg"
exit 0
STUB
chmod +x "$tmp/bin/gallery-dl"
cat > "$tmp/bin/gallery-dl.bat" <<'STUB'
@echo off
setlocal enabledelayedexpansion
set dest=
for %%i in (%*) do (
    if "!prev_flag!"=="-D" set dest=%%i
    set prev_flag=%%i
)
if "!dest!"=="" ( echo gallery-dl-stub: no -D specified 1>&2 & exit /b 1 )
if not exist "!dest!" mkdir "!dest!"
(echo SLIDEONE) > "!dest!\1.jpg"
(echo VIDEODATA) > "!dest!\2.mp4"
(echo SLIDETHREE) > "!dest!\3.jpg"
exit /b 0
STUB
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
# stub: -vn (WAV extract) fails like a soundless video; the audio
# probe (-map 0:a:0) exits 1 (no audio stream); frame-extract/recompress copy
# the -i source to the last arg.
# the probe branch mirrors a NON-English ffmpeg build - it reports a
# LOCALIZED "matches no streams" string unless LC_ALL=C. An UNPINNED probe (locale
# leaked from the parent env) emits the localized form, the tool's substring check
# misses it, _has_audio_stream stays conservative-True, and the screenshot
# fallback silently no-ops. The tool must pin LC_ALL=C on the probe subprocess.
case " $* " in
  *" -vn "*) echo "Output file does not contain any stream" >&2; exit 1 ;;
  *" 0:a:0 "*)
    # Witness the locale the probe actually ran under; the test asserts == C.
    printf '%s' "${LC_ALL:-}" > "${IG_PROBE_WITNESS:-/dev/null}"
    if [ "${LC_ALL:-}" = "C" ]; then
      echo "Stream map '0:a:0' matches no streams." >&2
    else
      echo "Stream-Zuordnung '0:a:0' passt zu keinem Stream." >&2
    fi
    exit 1 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"-vn" >nul
if not errorlevel 1 ( echo Output file does not contain any stream 1>&2 & exit /b 1 )
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 (
  if defined IG_PROBE_WITNESS <nul set /p="%LC_ALL%">"%IG_PROBE_WITNESS%"
  if "%LC_ALL%"=="C" ( echo Stream map '0:a:0' matches no streams. 1>&2 ) else ( echo Stream-Zuordnung '0:a:0' passt zu keinem Stream. 1>&2 )
  exit /b 1
)
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk36
if "%~1"=="" goto done36
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk36
:done36
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VSL="$tmp/vault-soundless"
make_ig_vault "$VSL" SLNT036
IG_PROBE_WITNESS="$(cygpath -m "$tmp/ig-probe-locale" 2>/dev/null || printf '%s' "$tmp/ig-probe-locale")"
export IG_PROBE_WITNESS
LC_ALL=POSIX run_tool "$VSL" >"$tmp/soundless.out" 2>"$tmp/soundless.err"
assert "soundless run exit 0" 0 "$?"
assert "soundless: audio probe ran under LC_ALL=C" "C" "$(cat "$IG_PROBE_WITNESS" 2>/dev/null)"
unset IG_PROBE_WITNESS
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VSL/Clippings/clip.md")"
assert "soundless: 3 slide embeds (2 images + 1 screenshot)" 3 "$n"
for k in 01 02 03; do
  [ -f "$VSL/Clippings/_media/clip/slide-$k.jpg" ] && a=ok || a=no
  assert "soundless: slide-$k.jpg in vault _media/" ok "$a"
done
grep -qF 'SLIDEONE' "$VSL/Clippings/_media/clip/slide-01.jpg" && a=ok || a=no
assert "soundless: slide-01 is 1.jpg content (carousel order)" ok "$a"
grep -qF 'VIDEODATA' "$VSL/Clippings/_media/clip/slide-02.jpg" && a=ok || a=no
assert "soundless: slide-02 is the video frame (carousel slot 2)" ok "$a"
grep -qF 'SLIDETHREE' "$VSL/Clippings/_media/clip/slide-03.jpg" && a=ok || a=no
assert "soundless: slide-03 is 3.jpg content (carousel order)" ok "$a"
grep -qF '**Slide 2 (video):**' "$VSL/Clippings/clip.md" && a=present || a=absent
assert "soundless: no video transcript label" absent "$a"
grep -q '^media_enrichment_status: ok$' "$VSL/Clippings/clip.md" && a=ok || a=no
assert "soundless: media_enrichment_status ok (NOT partial)" ok "$a"
grep -qF "3 slides (1 video-frame) + 0 transcript" "$tmp/soundless.out" && a=ok || a=no
assert "soundless: outcome line marks 1 video-frame" ok "$a"
vid="$(find "$VSL" \( -name '*.mp4' -o -name '*.wav' \) 2>/dev/null)"
[ -z "$vid" ] && a=ok || a=no
assert "soundless: no video/wav under the vault" ok "$a"

echo "Test 37: audio-bearing wav failure stays partial"
emit_gallery_dl 1.jpg 2.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
# stub: -vn fails, but the audio probe SUCCEEDS (audio exists).
case " $* " in
  *" -vn "*) echo "Conversion failed!" >&2; exit 1 ;;
  *" 0:a:0 "*) exit 0 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"-vn" >nul
if not errorlevel 1 ( echo Conversion failed! 1>&2 & exit /b 1 )
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 exit /b 0
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk37
if "%~1"=="" goto done37
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk37
:done37
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VAP="$tmp/vault-audio-partial"
make_ig_vault "$VAP" AUDP037
run_tool "$VAP" >"$tmp/audiopart.out" 2>"$tmp/audiopart.err"
assert "audio-partial run exit 0" 0 "$?"
grep -q '^media_enrichment_status: partial$' "$VAP/Clippings/clip.md" && a=ok || a=no
assert "audio-partial: media_enrichment_status partial (no fallback)" ok "$a"
grep -qF "1/1 slides, 0/1 transcripts" "$tmp/audiopart.out" && a=ok || a=no
assert "audio-partial: outcome line 1/1 slides, 0/1 transcripts" ok "$a"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VAP/Clippings/clip.md")"
assert "audio-partial: only 1 slide embed (no screenshot)" 1 "$n"

echo "Test 38: inconclusive audio probe stays partial"
emit_gallery_dl 1.jpg 2.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
# stub: -vn fails; the probe fails with a GENERIC error (no
# "matches no streams" proof) - decode error / corrupt media.
case " $* " in
  *" -vn "*) echo "Conversion failed!" >&2; exit 1 ;;
  *" 0:a:0 "*) echo "Error while decoding stream" >&2; exit 1 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"-vn" >nul
if not errorlevel 1 ( echo Conversion failed! 1>&2 & exit /b 1 )
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( echo Error while decoding stream 1>&2 & exit /b 1 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk38
if "%~1"=="" goto done38
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk38
:done38
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VIP="$tmp/vault-inconclusive"
make_ig_vault "$VIP" INCP038
run_tool "$VIP" >"$tmp/inconc.out" 2>"$tmp/inconc.err"
assert "inconclusive run exit 0" 0 "$?"
grep -q '^media_enrichment_status: partial$' "$VIP/Clippings/clip.md" && a=ok || a=no
assert "inconclusive: media_enrichment_status partial (no fallback)" ok "$a"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VIP/Clippings/clip.md")"
assert "inconclusive: only 1 slide embed (no screenshot)" 1 "$n"
grep -q 'ffmpeg(probe)' "$tmp/inconc.err" && a=ok || a=no
assert "inconclusive: probe failure traced on stderr (ffmpeg(probe))" ok "$a"

echo "Test 39: soundless-only reel -> 1 screenshot slide"
emit_gallery_dl video.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" -vn "*) echo "Output file does not contain any stream" >&2; exit 1 ;;
  *" 0:a:0 "*) echo "Stream map '0:a:0' matches no streams." >&2; exit 1 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"-vn" >nul
if not errorlevel 1 ( echo Output file does not contain any stream 1>&2 & exit /b 1 )
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( echo Stream map '0:a:0' matches no streams. 1>&2 & exit /b 1 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk39
if "%~1"=="" goto done39
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk39
:done39
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VOR="$tmp/vault-only-reel"
make_ig_vault "$VOR" ONLY039
run_tool "$VOR" >"$tmp/onlyreel.out" 2>"$tmp/onlyreel.err"
assert "soundless-only reel run exit 0" 0 "$?"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VOR/Clippings/clip.md")"
assert "soundless-only reel: exactly 1 screenshot slide embed" 1 "$n"
grep -q '^media_enrichment_status: ok$' "$VOR/Clippings/clip.md" && a=ok || a=no
assert "soundless-only reel: enriched ok (not partial/failed)" ok "$a"
grep -qF "1 slides (1 video-frame) + 0 transcript" "$tmp/onlyreel.out" && a=ok || a=no
assert "soundless-only reel: outcome line marks 1 video-frame" ok "$a"

echo "Test 40: frame-extract failure after conclusive probe -> partial"
emit_gallery_dl 1.jpg 2.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" -vn "*) echo "Output file does not contain any stream" >&2; exit 1 ;;
  *" 0:a:0 "*) echo "Stream map '0:a:0' matches no streams." >&2; exit 1 ;;
  *" -frames:v "*) echo "Error extracting frame" >&2; exit 1 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"-vn" >nul
if not errorlevel 1 ( echo Output file does not contain any stream 1>&2 & exit /b 1 )
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( echo Stream map '0:a:0' matches no streams. 1>&2 & exit /b 1 )
echo %*| findstr /C:"-frames:v" >nul
if not errorlevel 1 ( echo Error extracting frame 1>&2 & exit /b 1 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk40
if "%~1"=="" goto done40
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk40
:done40
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VFF="$tmp/vault-frame-fail"
make_ig_vault "$VFF" FRMF040
run_tool "$VFF" >"$tmp/framefail.out" 2>"$tmp/framefail.err"
assert "frame-fail run exit 0" 0 "$?"
grep -q '^media_enrichment_status: partial$' "$VFF/Clippings/clip.md" && a=ok || a=no
assert "frame-fail: stays partial (no silent screenshot)" ok "$a"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VFF/Clippings/clip.md")"
assert "frame-fail: only 1 slide embed" 1 "$n"
grep -q 'ffmpeg(frame)' "$tmp/framefail.err" && a=ok || a=no
assert "frame-fail: extraction failure traced (ffmpeg(frame))" ok "$a"

echo "Test 41: mixed soundless + audio-bearing videos in one carousel"
emit_gallery_dl 1.jpg 2.mp4 3.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
args=" $* "
case "$args" in
  *" -vn "*) echo "Conversion failed!" >&2; exit 1 ;;
esac
case "$args" in
  *" 0:a:0 "*)
    case "$args" in
      *2.mp4*) echo "Stream map '0:a:0' matches no streams." >&2; exit 1 ;;
      *) exit 0 ;;
    esac ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"-vn" >nul
if not errorlevel 1 ( echo Conversion failed! 1>&2 & exit /b 1 )
echo %*| findstr /C:"0:a:0" >nul
if errorlevel 1 goto copy41
echo %*| findstr /C:"2.mp4" >nul
if not errorlevel 1 ( echo Stream map '0:a:0' matches no streams. 1>&2 & exit /b 1 )
exit /b 0
:copy41
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk41
if "%~1"=="" goto done41
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk41
:done41
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VMX="$tmp/vault-mixed-probe"
make_ig_vault "$VMX" MXPR041
run_tool "$VMX" >"$tmp/mixedprobe.out" 2>"$tmp/mixedprobe.err"
assert "mixed-probe run exit 0" 0 "$?"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VMX/Clippings/clip.md")"
assert "mixed-probe: 2 slide embeds (image + screenshot of 2.mp4)" 2 "$n"
grep -q '^media_enrichment_status: partial$' "$VMX/Clippings/clip.md" && a=ok || a=no
assert "mixed-probe: partial (3.mp4 transcript genuinely lost)" ok "$a"
grep -qF "2/2 slides (1 video-frame), 0/1 transcripts" "$tmp/mixedprobe.out" && a=ok || a=no
assert "mixed-probe: outcome line marks surviving video-frame" ok "$a"

echo "Test 42: frame-extract timeout traced, stays partial"
emit_gallery_dl 1.jpg 2.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" -vn "*) echo "Output file does not contain any stream" >&2; exit 1 ;;
  *" 0:a:0 "*) echo "Stream map '0:a:0' matches no streams." >&2; exit 1 ;;
  *" -frames:v "*) exec sleep 5 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"-vn" >nul
if not errorlevel 1 ( echo Output file does not contain any stream 1>&2 & exit /b 1 )
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( echo Stream map '0:a:0' matches no streams. 1>&2 & exit /b 1 )
echo %*| findstr /C:"-frames:v" >nul
if not errorlevel 1 ( ping -n 6 127.0.0.1 >nul & exit /b 0 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk42
if "%~1"=="" goto done42
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk42
:done42
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VFT="$tmp/vault-frame-timeout"
make_ig_vault "$VFT" FRTO042
IG_MEDIA_FRAME_TIMEOUT=1 run_tool "$VFT" >"$tmp/frametimeout.out" 2>"$tmp/frametimeout.err"
assert "frame-timeout run exit 0" 0 "$?"
grep -q '^media_enrichment_status: partial$' "$VFT/Clippings/clip.md" && a=ok || a=no
assert "frame-timeout: stays partial" ok "$a"
grep -q 'ffmpeg(frame): timed out' "$tmp/frametimeout.err" && a=ok || a=no
assert "frame-timeout: timeout traced (ffmpeg(frame))" ok "$a"

echo "Test 42b: frame-timeout wrong-site race (slow probe)"
emit_gallery_dl 1.jpg 2.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
# stub: slow probe (sleeps ~2s then answers "matches no streams") +
# hanging frame (exec sleep 5). Under the 1s GLOBAL seam the slow probe times
# out first (wrong site); under the split 1s FRAME seam only the frame hangs.
case " $* " in
  *" -vn "*) echo "Output file does not contain any stream" >&2; exit 1 ;;
  *" 0:a:0 "*) sleep 2; echo "Stream map '0:a:0' matches no streams." >&2; exit 1 ;;
  *" -frames:v "*) exec sleep 5 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"-vn" >nul
if not errorlevel 1 ( echo Output file does not contain any stream 1>&2 & exit /b 1 )
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( ping -n 3 127.0.0.1 >nul & echo Stream map '0:a:0' matches no streams. 1>&2 & exit /b 1 )
echo %*| findstr /C:"-frames:v" >nul
if not errorlevel 1 ( ping -n 6 127.0.0.1 >nul & exit /b 0 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk42b
if "%~1"=="" goto done42b
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk42b
:done42b
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VFTR="$tmp/vault-frame-timeout-race"
make_ig_vault "$VFTR" FRTR042
IG_MEDIA_FRAME_TIMEOUT=1 run_tool "$VFTR" >"$tmp/framettrace.out" 2>"$tmp/framettrace.err"
assert "frame-timeout-race run exit 0" 0 "$?"
grep -q '^media_enrichment_status: partial$' "$VFTR/Clippings/clip.md" && a=ok || a=no
assert "frame-timeout-race: stays partial" ok "$a"
grep -q 'ffmpeg(frame): timed out' "$tmp/framettrace.err" && a=ok || a=no
assert "frame-timeout-race: frame timeout traced at the right site" ok "$a"

echo "Test 42c: FRAME_TIMEOUT inherits the global seam / explicit wins"
seam_py='import sys, importlib.util
spec = importlib.util.spec_from_file_location("igmf", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
print(mod.FRAME_TIMEOUT, mod.FFMPEG_TIMEOUT)'
seam_out=$(env -u IG_MEDIA_FRAME_TIMEOUT IG_MEDIA_FFMPEG_TIMEOUT=7 PYTHONUTF8=1 uv run --python 3.12 python -c "$seam_py" "$TOOL")
assert "seam-inherit: FRAME_TIMEOUT follows IG_MEDIA_FFMPEG_TIMEOUT when FRAME unset" "7 7" "$seam_out"
seam_out=$(IG_MEDIA_FFMPEG_TIMEOUT=1 IG_MEDIA_FRAME_TIMEOUT=9 PYTHONUTF8=1 uv run --python 3.12 python -c "$seam_py" "$TOOL")
assert "seam-inherit: explicit IG_MEDIA_FRAME_TIMEOUT wins over the global" "9 1" "$seam_out"

echo "Test 43: screenshot past SLIDE_CAP is capped out without partial"
# shellcheck disable=SC2046
emit_gallery_dl $(seq -w 1 20 | sed 's/$/.jpg/') 21.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" -vn "*) echo "Output file does not contain any stream" >&2; exit 1 ;;
  *" 0:a:0 "*) echo "Stream map '0:a:0' matches no streams." >&2; exit 1 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"-vn" >nul
if not errorlevel 1 ( echo Output file does not contain any stream 1>&2 & exit /b 1 )
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( echo Stream map '0:a:0' matches no streams. 1>&2 & exit /b 1 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk43
if "%~1"=="" goto done43
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk43
:done43
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VSC="$tmp/vault-slidecap-frame"
make_ig_vault "$VSC" SCAP043
run_tool "$VSC" >"$tmp/slidecapframe.out" 2>"$tmp/slidecapframe.err"
assert "slidecap-frame run exit 0" 0 "$?"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VSC/Clippings/clip.md")"
assert "slidecap-frame: exactly SLIDE_CAP slide embeds" 20 "$n"
grep -q '^media_enrichment_status: ok$' "$VSC/Clippings/clip.md" && a=ok || a=no
assert "slidecap-frame: cap trimming alone is ok (not partial)" ok "$a"
grep -qF "20 slides (1 capped) + 0 transcript" "$tmp/slidecapframe.out" && a=ok || a=no
assert "slidecap-frame: outcome line has no video-frame marker, discloses cap" ok "$a"
grep -qF "video-frame" "$tmp/slidecapframe.out" && a=present || a=absent
assert "slidecap-frame: capped-out screenshot not counted as video-frame" absent "$a"

echo "Test 44: recompress-failed screenshot excluded from video-frame marker"
emit_gallery_dl 1.jpg 2.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" -vn "*) echo "Output file does not contain any stream" >&2; exit 1 ;;
  *" 0:a:0 "*) echo "Stream map '0:a:0' matches no streams." >&2; exit 1 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
# Recompress of the extracted screenshot fails; frame extraction (src=2.mp4)
# and the authored 1.jpg recompress still succeed.
case "$src" in *frame*) exit 1 ;; esac
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"-vn" >nul
if not errorlevel 1 ( echo Output file does not contain any stream 1>&2 & exit /b 1 )
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( echo Stream map '0:a:0' matches no streams. 1>&2 & exit /b 1 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk44
if "%~1"=="" goto done44
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk44
:done44
echo !src!| findstr /C:"frame" >nul && exit /b 1
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
VFF="$tmp/vault-frame-recompress-fail"
make_ig_vault "$VFF" FRCF044
run_tool "$VFF" >"$tmp/framercfail.out" 2>"$tmp/framercfail.err"
assert "frame-recompress-fail run exit 0" 0 "$?"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VFF/Clippings/clip.md")"
assert "frame-recompress-fail: only the authored slide embeds" 1 "$n"
grep -q '^media_enrichment_status: partial$' "$VFF/Clippings/clip.md" && a=ok || a=no
assert "frame-recompress-fail: stays partial (screenshot lost)" ok "$a"
grep -qF "1/2 slides, 0/0 transcripts" "$tmp/framercfail.out" && a=ok || a=no
assert "frame-recompress-fail: outcome line 1/2 slides, 0/0 transcripts" ok "$a"
grep -qF "video-frame" "$tmp/framercfail.out" && a=present || a=absent
assert "frame-recompress-fail: failed screenshot not counted as video-frame" absent "$a"

echo "Test 45: empty transcript -> no_speech permanent, flag released"
emit_gallery_dl vid.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" 0:a:0 "*) echo "mean_volume: -17.4 dB" >&2; exit 0 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( echo mean_volume: -17.4 dB 1>&2 & exit /b 0 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk45
if "%~1"=="" goto done45
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk45
:done45
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
cat > "$tmp/bin/uv" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *transcribe.py*) exit 0 ;;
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
if not errorlevel 1 ( exit /b 0 )
set "found="
:shift_loop45
if "%~1"=="" goto no_python45
if /I "%~1"=="python" ( set "found=1" & shift & goto build_args45 )
shift
goto shift_loop45
:build_args45
set "args="
:build_loop45
if "%~1"=="" goto exec_py45
set "args=!args! %1"
shift
goto build_loop45
:exec_py45
python!args!
exit /b !errorlevel!
:no_python45
echo uv-stub: no python token in args 1>&2
exit /b 9
STUB
VNS="$tmp/vault-no-speech"
mkdir -p "$VNS/Clippings"
cat > "$VNS/Clippings/clip.md" <<'EOF'
---
title: "no-speech reel"
source: "https://www.instagram.com/reel/NOSP045/"
type: instagram
harvest_status: partial
ig_media_pending: true
---
# no-speech reel

## Source
[link](https://www.instagram.com/reel/NOSP045/)
EOF
run_tool "$VNS" >"$tmp/nospeech.out" 2>"$tmp/nospeech.err"
assert "no-speech run exit 0" 0 "$?"
grep -q '^media_enrichment_status: failed$' "$VNS/Clippings/clip.md" && a=ok || a=no
assert "no-speech: media_enrichment_status failed" ok "$a"
grep -q '^media_last_error: no_speech$' "$VNS/Clippings/clip.md" && a=ok || a=no
assert "no-speech: media_last_error no_speech" ok "$a"
grep -q '^ig_media_pending:' "$VNS/Clippings/clip.md" && a=present || a=absent
assert "no-speech: ig_media_pending released (same path as removed)" absent "$a"

echo "Test 46: whisper rc!=0 -> still retryable, flag kept"
emit_gallery_dl vid.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" 0:a:0 "*) echo "mean_volume: -17.4 dB" >&2; exit 0 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( echo mean_volume: -17.4 dB 1>&2 & exit /b 0 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk46
if "%~1"=="" goto done46
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk46
:done46
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
cat > "$tmp/bin/uv" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *transcribe.py*) echo "whisper: decode error" >&2; exit 1 ;;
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
if not errorlevel 1 ( echo whisper: decode error 1>&2 & exit /b 1 )
set "found="
:shift_loop46
if "%~1"=="" goto no_python46
if /I "%~1"=="python" ( set "found=1" & shift & goto build_args46 )
shift
goto shift_loop46
:build_args46
set "args="
:build_loop46
if "%~1"=="" goto exec_py46
set "args=!args! %1"
shift
goto build_loop46
:exec_py46
python!args!
exit /b !errorlevel!
:no_python46
echo uv-stub: no python token in args 1>&2
exit /b 9
STUB
VWE="$tmp/vault-whisper-error"
mkdir -p "$VWE/Clippings"
cat > "$VWE/Clippings/clip.md" <<'EOF'
---
title: "whisper-error reel"
source: "https://www.instagram.com/reel/WERR046/"
type: instagram
harvest_status: partial
ig_media_pending: true
---
# whisper-error reel

## Source
[link](https://www.instagram.com/reel/WERR046/)
EOF
run_tool "$VWE" >"$tmp/whispererr.out" 2>"$tmp/whispererr.err"
assert "whisper-error run exit 0" 0 "$?"
grep -q '^media_enrichment_status: failed$' "$VWE/Clippings/clip.md" && a=ok || a=no
assert "whisper-error: media_enrichment_status failed" ok "$a"
grep -q '^media_last_error: no_media_content$' "$VWE/Clippings/clip.md" && a=ok || a=no
assert "whisper-error: media_last_error no_media_content (retryable)" ok "$a"
grep -q '^ig_media_pending: true$' "$VWE/Clippings/clip.md" && a=ok || a=no
assert "whisper-error: ig_media_pending KEPT (retryable, unlike Test 45)" ok "$a"

echo "Test 47: silent audio -> frame fallback"
emit_gallery_dl vid.mp4
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" 0:a:0 "*) echo "[Parsed_volumedetect_0] mean_volume: -91.0 dB" >&2; exit 0 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( echo [Parsed_volumedetect_0] mean_volume: -91.0 dB 1>&2 & exit /b 0 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk47
if "%~1"=="" goto done47
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk47
:done47
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
cat > "$tmp/bin/uv" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *transcribe.py*) exit 0 ;;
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
if not errorlevel 1 ( exit /b 0 )
set "found="
:shift_loop47
if "%~1"=="" goto no_python47
if /I "%~1"=="python" ( set "found=1" & shift & goto build_args47 )
shift
goto shift_loop47
:build_args47
set "args="
:build_loop47
if "%~1"=="" goto exec_py47
set "args=!args! %1"
shift
goto build_loop47
:exec_py47
python!args!
exit /b !errorlevel!
:no_python47
echo uv-stub: no python token in args 1>&2
exit /b 9
STUB
VSA="$tmp/vault-silent-audio"
make_ig_vault "$VSA" SLNT047
run_tool "$VSA" >"$tmp/silentaudio.out" 2>"$tmp/silentaudio.err"
assert "silent-audio run exit 0" 0 "$?"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VSA/Clippings/clip.md")"
assert "silent-audio: exactly 1 screenshot slide embed" 1 "$n"
grep -q '^media_enrichment_status: ok$' "$VSA/Clippings/clip.md" && a=ok || a=no
assert "silent-audio: enriched ok (not partial/failed)" ok "$a"
grep -qF "1 slides (1 video-frame) + 0 transcript" "$tmp/silentaudio.out" && a=ok || a=no
assert "silent-audio: outcome line marks 1 video-frame" ok "$a"

echo "Test 48: slides + one no-speech video -> ok"
emit_gallery_dl 1.jpg 2.mp4 3.jpg
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" 0:a:0 "*) echo "mean_volume: -17.4 dB" >&2; exit 0 ;;
esac
src=""; prev=""; last=""
for a in "$@"; do
  [ "$prev" = "-i" ] && src="$a"
  prev="$a"; last="$a"
done
exec cp "$src" "$last"
STUB
chmod +x "$tmp/bin/ffmpeg"
cat > "$tmp/bin/ffmpeg.bat" <<'STUB'
@echo off
echo %*| findstr /C:"0:a:0" >nul
if not errorlevel 1 ( echo mean_volume: -17.4 dB 1>&2 & exit /b 0 )
setlocal enabledelayedexpansion
set "src="
set "prev="
set "last="
:walk48
if "%~1"=="" goto done48
if "!prev!"=="-i" set "src=%~1"
set "prev=%~1"
set "last=%~1"
shift
goto walk48
:done48
copy /y "!src!" "!last!" >nul
exit /b 0
STUB
cat > "$tmp/bin/uv" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *transcribe.py*) exit 0 ;;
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
if not errorlevel 1 ( exit /b 0 )
set "found="
:shift_loop48
if "%~1"=="" goto no_python48
if /I "%~1"=="python" ( set "found=1" & shift & goto build_args48 )
shift
goto shift_loop48
:build_args48
set "args="
:build_loop48
if "%~1"=="" goto exec_py48
set "args=!args! %1"
shift
goto build_loop48
:exec_py48
python!args!
exit /b !errorlevel!
:no_python48
echo uv-stub: no python token in args 1>&2
exit /b 9
STUB
VCN="$tmp/vault-carousel-no-speech"
make_ig_vault "$VCN" CANS048
run_tool "$VCN" >"$tmp/carons.out" 2>"$tmp/carons.err"
assert "carousel-no-speech run exit 0" 0 "$?"
n="$(grep -cF '![[Clippings/_media/clip/slide-' "$VCN/Clippings/clip.md")"
assert "carousel-no-speech: exactly 2 image slide embeds" 2 "$n"
grep -q '^media_enrichment_status: ok$' "$VCN/Clippings/clip.md" && a=ok || a=no
assert "carousel-no-speech: enriched ok despite the no-speech video" ok "$a"
grep -qF "2 slides + 0 transcript" "$tmp/carons.out" && a=ok || a=no
assert "carousel-no-speech: outcome line 2 slides + 0 transcript" ok "$a"

echo ""
echo "ig-media-enrich tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
