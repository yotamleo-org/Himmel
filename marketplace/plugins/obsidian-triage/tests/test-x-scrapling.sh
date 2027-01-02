#!/usr/bin/env bash
# Hermetic tests for x-scrapling-media.py and its wiring into x-media-fetch.py as the only backend.
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_DIR="$(cd "$SCRIPT_DIR/../tools" && pwd)"
HELPER="$TOOLS_DIR/x-scrapling-media.py"
TOOL="$TOOLS_DIR/x-media-fetch.py"
FIX="$SCRIPT_DIR/fixtures/x-scrapling"

pass=0; fail=0
assert() {
  local desc="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then echo "  PASS  $desc"; pass=$((pass+1));
  else echo "  FAIL  $desc"; echo "         expected: $expected"; echo "         actual:   $actual"; fail=$((fail+1)); fi
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/x-scrapling.XXXXXX")" || exit 1; [ -n "${KEEP_TMP:-}" ] || trap 'rm -rf "$tmp"' EXIT; echo "tmp=$tmp"
HOME="$tmp/home"; mkdir -p "$HOME/.luna/cookies"; export HOME
export X_MEDIA_NO_SLEEP=1
export HIMMEL_MEDIA_COOKIES=on
unset X_SCRAPLING_PYTHON HARVEST_SCRAPE_DENY

jq_py() {
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2"
}

echo "Test 1: extract direct mp4 status"
python3 "$HELPER" --from-html "$FIX/direct-mp4.html" --status-id 2100888166219886818 >"$tmp/direct.json"
assert "direct exit 0" 0 "$?"
assert "direct status ok" ok "$(jq_py "$tmp/direct.json" 'd["status"]')"
assert "22 images and four videos, in article order" \
  "$(printf 'image %.0s' $(seq 20))video video video image video image" \
  "$(jq_py "$tmp/direct.json" '" ".join(i["kind"] for i in d["items"])')"
assert "image normalised to name=large" "https://pbs.twimg.com/media/HSfaimhaIAAoFk6?format=jpg&name=large" \
  "$(jq_py "$tmp/direct.json" 'd["items"][0]["url"]')"
assert "an extension-form body image normalised to name=large" "https://pbs.twimg.com/media/HSfOUZDaAAAnYeX?format=jpg&name=large" \
  "$(jq_py "$tmp/direct.json" 'd["items"][1]["url"]')"
assert "videos are direct video.twimg.com mp4s" "True" \
  "$(jq_py "$tmp/direct.json" 'all(i["url"].startswith("https://video.twimg.com/") and ".mp4" in i["url"] and not i["hls"] for i in d["items"] if i["kind"] == "video")')"

echo "Test 2: extract HLS status with a quoted post"
python3 "$HELPER" --from-html "$FIX/hls-quote.html" --net-log "$FIX/hls-quote.netlog" \
  --status-id 2106396375269134597 >"$tmp/hls.json"
assert "hls exit 0" 0 "$?"
assert "one HLS video item" "1 video True" \
  "$(jq_py "$tmp/hls.json" 'str(len(d["items"]))+" "+d["items"][0]["kind"]+" "+str(d["items"][0]["hls"])')"
assert "master playlist chosen, not a variant" \
  "https://video.twimg.com/amplify_video/2106366034596839426/pl/P7vFEoCnfC8F3GGY.m3u8?tag=29&v=cfc" \
  "$(jq_py "$tmp/hls.json" 'd["items"][0]["url"]')"
python3 "$HELPER" --from-html "$FIX/hls-quote.html" --net-log "$FIX/hls-quote.netlog" \
  --status-id 2105643919119696297 >"$tmp/quoted.json"
assert "quoted status yields only its own media" "image" \
  "$(jq_py "$tmp/quoted.json" '" ".join(i["kind"] for i in d["items"])')"
sed 's#/status/2106396375269134597/video/1#/i/videos/1#g' "$FIX/hls-quote.html" >"$tmp/trailing.html"
python3 "$HELPER" --from-html "$tmp/trailing.html" --net-log "$FIX/hls-quote.netlog" \
  --status-id 2106396375269134597 >"$tmp/trailing.json"
assert "trailing permalink identifies the status" "ok 1" \
  "$(jq_py "$tmp/trailing.json" 'd["status"]+" "+str(len(d.get("items", [])))')"

python3 - "$FIX/hls-quote.html" "$tmp/after.html" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
q = s.index("</article>") + len("</article>")
img = '<img src="https://pbs.twimg.com/media/AFTERQUOTE1?format=jpg&amp;name=small">'
open(sys.argv[2], "w", encoding="utf-8").write(s[:q] + img + s[q:])
PY
grep -q AFTERQUOTE1 "$tmp/after.html"
assert "after-quote control: the image was planted" 0 "$?"
python3 "$HELPER" --from-html "$tmp/after.html" --net-log "$FIX/hls-quote.netlog" \
  --status-id 2106396375269134597 >"$tmp/after.json"
assert "focal media after the quote kept, quote media excluded" "video https://pbs.twimg.com/media/AFTERQUOTE1?format=jpg&name=large" \
  "$(jq_py "$tmp/after.json" '" ".join(i["kind"] if i["kind"] == "video" else i["url"] for i in d["items"])')"
python3 "$HELPER" --from-html "$tmp/after.html" --net-log "$FIX/hls-quote.netlog" \
  --status-id 2105643919119696297 >"$tmp/after-quoted.json"
assert "quoted status still yields only its own media" "image" \
  "$(jq_py "$tmp/after-quoted.json" '" ".join(i["kind"] for i in d["items"])')"

echo "Test 3: HLS without a network log"
python3 "$HELPER" --from-html "$FIX/hls-quote.html" --status-id 2106396375269134597 >"$tmp/nolog.json"
assert "no playlist exit 6" 6 "$?"
assert "no playlist status error" error "$(jq_py "$tmp/nolog.json" 'd["status"]')"

echo "Test 4: login wall / no media / host allowlist"
python3 "$HELPER" --from-html "$FIX/hls-quote.html" --status-id 2106396375269134597 \
  --final-url "https://x.com/i/flow/login?redirect_after_login=%2Fx" >"$tmp/login.json"
assert "login wall exit 4" 4 "$?"
assert "login wall status" login_wall "$(jq_py "$tmp/login.json" 'd["status"]')"
python3 "$HELPER" --from-html "$FIX/direct-mp4.html" --status-id 1 >"$tmp/none.json"
assert "unknown status exit 4" 4 "$?"
assert "unknown status no_media" no_media "$(jq_py "$tmp/none.json" 'd["status"]')"
sed 's#https://video.twimg.com/#https://video.twimg.com.evil.example/#g' "$FIX/direct-mp4.html" >"$tmp/evil.html"
python3 "$HELPER" --from-html "$tmp/evil.html" --status-id 2100888166219886818 >"$tmp/evil.json"
grep -q evil.example "$tmp/evil.html"
assert "leak matcher control: finds the planted host" 0 "$?"
grep -q evil.example "$tmp/evil.json"
assert "off-host video URL never returned (grep rc 1, not an error)" 1 "$?"
python3 "$HELPER" --from-html "$FIX/direct-mp4.html" --status-id 210088816621988681 >"$tmp/prefix.json"
assert "a status id that only prefixes another is not that status" no_media "$(jq_py "$tmp/prefix.json" 'd["status"]')"
python3 "$HELPER" --status-id abc --from-html "$FIX/direct-mp4.html" >/dev/null 2>&1
assert "non-numeric status id refused" 2 "$?"

echo "Test 4b: extension-bearing image URL"
cat >"$tmp/ext.html" <<'EOF'
<article><a href="/u/status/42">t</a><img src="https://pbs.twimg.com/media/ExtId_1.jpg"><img src="https://pbs.twimg.com/media/ExtId_2.png?name=small"><img src="https://pbs.twimg.com/media/ExtId_3.exe"></article>
EOF
python3 "$HELPER" --from-html "$tmp/ext.html" --status-id 42 >"$tmp/ext.json"
assert "extension-bearing media URLs normalised, an unknown extension dropped" \
  "https://pbs.twimg.com/media/ExtId_1?format=jpg&name=large https://pbs.twimg.com/media/ExtId_2?format=jpg&name=large" \
  "$(jq_py "$tmp/ext.json" '" ".join(i["url"] for i in d.get("items", []))')"

echo "Test 4c: X Article DOM with embedded images, a video and a GIF"
cat >"$tmp/art.html" <<'EOF'
<article><a href="/u/status/43">t</a><div data-testid="twitterArticleReadView">
<img src="https://pbs.twimg.com/media/ArtCover?format=jpg&amp;name=small">
<h2>Heading</h2><img src="https://pbs.twimg.com/media/ArtChart?format=png&amp;name=medium">
<video poster="https://pbs.twimg.com/amplify_video_thumb/102/img/p.jpg" src="blob:https://x.com/abc"></video>
<video poster="https://pbs.twimg.com/tweet_video_thumb/G103.jpg" src="https://video.twimg.com/tweet_video/G103.mp4"></video>
</div></article>
EOF
echo "https://video.twimg.com/amplify_video/102/pl/Master1.m3u8" >"$tmp/art.netlog"
python3 "$HELPER" --from-html "$tmp/art.html" --net-log "$tmp/art.netlog" --status-id 43 >"$tmp/art.json"
assert "article images, streamed video and GIF extracted in order" \
  "image:False image:False video:True video:False" \
  "$(jq_py "$tmp/art.json" '" ".join(i["kind"]+":"+str(i["hls"]) for i in d.get("items", []))')"

echo "Test 4c2: a playlist under /pu/pl/, and a video with a cover picture of its own"
V=https://video.twimg.com
own() { echo "<video poster=\"https://pbs.twimg.com/media/$1?format=jpg&amp;name=medium\" src=\"blob:https://x.com/$1\"></video>"; }
named() { echo "<video poster=\"https://pbs.twimg.com/$1_thumb/$2/pu/img/p.jpg\" src=\"blob:https://x.com/$2\"></video>"; }
shape() {
  printf '<article><a href="/u/status/44">t</a>%s</article>\n<article><a href="/u/status/45">t</a>%s</article>\n' "$2" "$3" >"$tmp/$1.html"
  python3 "$HELPER" --from-html "$tmp/$1.html" --net-log "$tmp/shape.netlog" --status-id 44 >"$tmp/$1.json"
  jq_py "$tmp/$1.json" 'd["status"]+" "+" ".join(i["url"] for i in d.get("items", []))'
}
printf '%s\n' "$V/ext_tw_video/201/pu/pl/Reply.m3u8?tag=12" "$V/ext_tw_video/201/pu/pl/avc1/480x270/Variant.m3u8" \
  "$V/amplify_video/202/pl/Own.m3u8?tag=29" "$V/amplify_video/202/pl/avc1/480x270/Variant.m3u8" >"$tmp/shape.netlog"
assert "a playlist under /pu/pl/ is taken" "ok $V/ext_tw_video/201/pu/pl/Reply.m3u8?tag=12" \
  "$(shape pu "$(named ext_tw_video 201)" "")"
assert "an own cover: the one playlist no cover names, not the reply's" "ok $V/amplify_video/202/pl/Own.m3u8?tag=29" \
  "$(shape own "$(own Cover1)" "$(named ext_tw_video 201)")"
assert "two videos with own covers: an error, never a guess" "error " \
  "$(shape two "$(own Cover1)" "$(named ext_tw_video 201)$(own Cover2)")"
assert "two playlists no cover names: an error, never a guess" "error " \
  "$(shape left "$(own Cover1)" "")"

echo "Test 4d: the live fetch waits for the article, never for network idle"
mkdir -p "$tmp/stub/scrapling"
: >"$tmp/stub/scrapling/__init__.py"
cat >"$tmp/stub/scrapling/fetchers.py" <<'PY'
import json, os


class _Page:
    def __init__(self):
        self.calls = []
        self.context = self

    def route(self, *a, **k):
        pass

    def route_web_socket(self, *a, **k):
        pass

    def on(self, *a, **k):
        pass

    def send(self, *a, **k):
        pass

    def new_cdp_session(self, page):
        return self

    def wait_for_selector(self, selector, **k):
        self.calls.append(["selector", selector, k])
        if os.environ.get("STUB_NO_ARTICLE"):
            raise TimeoutError("no article")

    def wait_for_load_state(self, state, **k):
        self.calls.append(["load", state, k])
        raise TimeoutError("never idle")


class _Result:
    url = "https://x.com/u/status/42"
    status = 200
    html_content = '<article><a href="/u/status/42">t</a><img src="https://pbs.twimg.com/media/Stub1.jpg"></article>'


class StealthyFetcher:
    @staticmethod
    def fetch(url, **kw):
        page = _Page()
        kw["page_setup"](page)
        kw["page_action"](page)
        with open(os.environ["STUB_SEEN"], "w") as f:
            json.dump({"network_idle": kw["network_idle"], "calls": page.calls}, f)
        return _Result()
PY
live() {
  PYTHONPATH="$tmp/stub" STUB_SEEN="$tmp/seen.json" \
    python3 "$HELPER" --url https://x.com/u/status/42 --status-id 42 >"$tmp/live.json"
}
live
assert "a settle wait that times out does not fail the fetch" "0 ok" "$? $(jq_py "$tmp/live.json" 'd["status"]')"
assert "network_idle is off" False "$(jq_py "$tmp/seen.json" 'd["network_idle"]')"
assert "waits for the article, then a bounded settle" \
  "selector:article:15000 load:networkidle:8000" \
  "$(jq_py "$tmp/seen.json" '" ".join(":".join([c[0], c[1], str(c[2]["timeout"])]) for c in d["calls"])')"
STUB_NO_ARTICLE=1 X_MEDIA_ARTICLE_WAIT_MS=200 X_MEDIA_SETTLE_MS=0 live
assert "a page without an article still settles and is extracted" "0 2" "$? $(jq_py "$tmp/seen.json" 'len(d["calls"])')"
assert "waits come from the environment; 0 falls back to the default" "200 8000" \
  "$(jq_py "$tmp/seen.json" '" ".join(str(c[2]["timeout"]) for c in d["calls"])')"

mkdir -p "$tmp/bin"
cat > "$tmp/scrapling-python" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_CALLS"
cat "$STUB_JSON"
exit "${STUB_RC:-0}"
STUB
chmod +x "$tmp/scrapling-python"
cat > "$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_CALLS"
out=""; n=0; max=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) shift; out="$1" ;;
    --max-filesize) shift; max="$1" ;;
    https://*|http://*)
      [ -n "$out" ] || exit 2
      echo "curl-get $1" >> "$STUB_CALLS"; n=$((n+1))
      path="${1%%\?*}"
      case "$path" in
        *.m3u8) [ -f "${STUB_HLS:-/nonexistent}/${path##*/}" ] || exit 22
                cat "$STUB_HLS/${path##*/}" > "$out" ;;
        *) if [ -n "${STUB_SEG_BYTES:-}" ]; then
             [ -z "$max" ] || [ "$STUB_SEG_BYTES" -le "$max" ] || exit 63
             python3 -c 'import sys; open(sys.argv[1], "wb").truncate(int(sys.argv[2]))' "$out" "$STUB_SEG_BYTES"
           else
             echo "fake media" > "$out"
           fi ;;
      esac
      out="" ;;
  esac
  shift
done
[ "$n" -gt 0 ] || exit 2
STUB
cat > "$tmp/bin/ffmpeg" <<'STUB'
#!/usr/bin/env bash
echo "ffmpeg $*" >> "$STUB_CALLS"
for last in "$@"; do :; done
[ "$last" = "-" ] || echo "fake media" > "$last"
# FAKE_FFMPEG_FULL: -fs stopped the copy at the cap (a sparse file that size).
if [ -n "${FAKE_FFMPEG_FULL:-}" ]; then
  cap=""; while [ $# -gt 0 ]; do [ "$1" = "-fs" ] && cap="$2"; shift; done
  [ -z "$cap" ] || python3 -c 'import sys; open(sys.argv[1], "r+b").truncate(int(sys.argv[2]))' "$last" "$cap"
fi
STUB
cat > "$tmp/gallery-dl" <<'STUB'
#!/usr/bin/env bash
dest=""
while [ $# -gt 0 ]; do case "$1" in -D) shift; dest="$1" ;; esac; shift; done
mkdir -p "$dest"; echo one > "$dest/1.jpg"; echo gdl >> "$STUB_CALLS"
STUB
chmod +x "$tmp/bin/curl" "$tmp/bin/ffmpeg" "$tmp/gallery-dl"
mkdir -p "$tmp/sys"
for t in python3 bash env cat mkdir rm cp sed grep sort tr; do ln -s "$(command -v "$t")" "$tmp/sys/$t"; done
export PATH="$tmp/bin:$tmp/sys" STUB_CALLS="$tmp/calls"
cat > "$tmp/ok.json" <<'EOF'
{"status": "ok", "items": [
 {"kind": "image", "url": "https://pbs.twimg.com/media/AAAA?format=jpg&name=large", "hls": false},
 {"kind": "image", "url": "https://pbs.twimg.com/media/BBBB?format=png&name=large", "hls": false}]}
EOF
echo '{"status": "login_wall", "detail": "/i/flow/login"}' >"$tmp/wall.json"
echo '{"status": "ok", "items": [{"kind": "video", "url": "https://video.twimg.com/amplify_video/9/pl/M.m3u8?tag=1", "hls": true}]}' >"$tmp/hls-ok.json"
echo '{"status": "ok", "items": [{"kind": "image", "url": "https://pbs.twimg.com.evil.example/media/A.jpg", "hls": false}]}' >"$tmp/evil-ok.json"
mkdir -p "$tmp/hls-good"
cat >"$tmp/hls-good/M.m3u8" <<'EOF'
#EXTM3U
#EXT-X-INDEPENDENT-SEGMENTS
#EXT-X-MEDIA:NAME="Audio",TYPE=AUDIO,GROUP-ID="audio-64000",AUTOSELECT=YES,URI="/amplify_video/9/pl/mp4a/64000/A.m3u8"
#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=200000,BANDWIDTH=300000,RESOLUTION=320x320,CODECS="mp4a.40.2,avc1.4d001e",AUDIO="audio-64000"
/amplify_video/9/pl/avc1/320x320/V1.m3u8
#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=900000,BANDWIDTH=1200000,RESOLUTION=720x720,CODECS="mp4a.40.2,avc1.4d001f",AUDIO="audio-64000"
/amplify_video/9/pl/avc1/720x720/V2.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=9000000,CODECS="mp4a.40.2",AUDIO="audio-64000"
/amplify_video/9/pl/mp4a/64000/V3.m3u8
EOF
for kind in V2:vid/avc1/720x720 A:aud/mp4a/64000; do
  cat >"$tmp/hls-good/${kind%%:*}.m3u8" <<EOF
#EXTM3U
#EXT-X-VERSION:6
#EXT-X-TARGETDURATION:3
#EXT-X-PLAYLIST-TYPE:VOD
#EXT-X-MAP:URI="/amplify_video/9/${kind#*:}/init.mp4"
#EXTINF:3.000,
/amplify_video/9/${kind#*:}/s1.m4s
#EXTINF:3.000,
/amplify_video/9/${kind#*:}/s2.m4s
#EXT-X-ENDLIST
EOF
done
export STUB_HLS="$tmp/hls-good"

make_vault() {
  mkdir -p "$1/Clippings"
  cat > "$1/Clippings/clip.md" <<EOF
---
title: "x clip"
source: "https://x.com/someuser/status/$2"
type: tweet
harvest_skill: clip-body
---
# Tweet by @someuser

Some tweet text.

![Image](https://pbs.twimg.com/media/HJLs0KcaIAAdStu?format=jpg&name=large)
EOF
}
run_tool() { python3 "$TOOL" "$@"; }

echo "Test 5: scrapling primary, cookieless"
: >"$tmp/calls"; export X_SCRAPLING_PYTHON="$tmp/scrapling-python" STUB_JSON="$tmp/ok.json" STUB_RC=0
make_vault "$tmp/v5" 5005
run_tool "$tmp/v5" >"$tmp/v5.out" 2>"$tmp/v5.err"
assert "scrapling run exit 0" 0 "$?"
grep -qF "Clippings/clip.md: 2 slides + 0 transcript [scrapling]" "$tmp/v5.out" && a=ok || a=no
assert "outcome line names the scrapling backend" ok "$a"
grep -q '^media_enrichment_status: ok$' "$tmp/v5/Clippings/clip.md" && a=ok || a=no
assert "clip enriched ok" ok "$a"
grep -q -- '--status-id 5005' "$tmp/calls" && a=ok || a=no
assert "helper called with the status id" ok "$a"
grep -q -- '^curl .*--max-redirs 0 --proto =https' "$tmp/calls" && a=ok || a=no
assert "curl follows no redirect and only https" ok "$a"

echo "Test 6: HLS item via ffmpeg"
: >"$tmp/calls"; export STUB_JSON="$tmp/hls-ok.json"
make_vault "$tmp/v6" 6006
run_tool "$tmp/v6" >"$tmp/v6.out" 2>"$tmp/v6.err"
grep -q '^ffmpeg -nostdin -hide_banner -loglevel error -protocol_whitelist file -i [^ ]*/master\.m3u8 -c copy' "$tmp/calls" && a=ok || a=no
assert "ffmpeg stream-copies a LOCAL pre-resolved playlist, file protocol only" ok "$a"
net=$(grep '^ffmpeg ' "$tmp/calls" | grep 'https\?:'); [ -n "$net" ] && a=net || a=local
assert "ffmpeg is never handed a network URL" local "$a"
grep '^curl-get ' "$tmp/calls" | sed 's/^curl-get //' >"$tmp/v6.got"
printf '%s\n' \
  'https://video.twimg.com/amplify_video/9/pl/M.m3u8?tag=1' \
  'https://video.twimg.com/amplify_video/9/pl/avc1/720x720/V2.m3u8' \
  'https://video.twimg.com/amplify_video/9/pl/mp4a/64000/A.m3u8' \
  'https://video.twimg.com/amplify_video/9/vid/avc1/720x720/init.mp4' \
  'https://video.twimg.com/amplify_video/9/vid/avc1/720x720/s1.m4s' \
  'https://video.twimg.com/amplify_video/9/vid/avc1/720x720/s2.m4s' \
  'https://video.twimg.com/amplify_video/9/aud/mp4a/64000/init.mp4' \
  'https://video.twimg.com/amplify_video/9/aud/mp4a/64000/s1.m4s' \
  'https://video.twimg.com/amplify_video/9/aud/mp4a/64000/s2.m4s' >"$tmp/v6.want"
assert "only the best variant, its audio rendition and their segments are fetched" \
  "$(sort "$tmp/v6.want" | tr '\n' ' ')" "$(sort "$tmp/v6.got" | tr '\n' ' ')"
loose=$(grep '^curl ' "$tmp/calls" | grep -v -- '--max-redirs 0 --proto =https'); [ -n "$loose" ] && a=loose || a=strict
assert "every HLS fetch follows no redirect and only https" strict "$a"
grep -q -- '^curl .*--max-filesize 4194304 .*-o [^ ]*/src\.m3u8 https://video\.twimg\.com/amplify_video/9/pl/M\.m3u8' "$tmp/calls" && a=ok || a=no
assert "a playlist fetch is capped far below the media cap" ok "$a"
grep -q '^media_last_error: no_media_content$' "$tmp/v6/Clippings/clip.md" && a=ok || a=no
assert "the HLS download succeeds (the clip fails later, on the stub's empty media)" ok "$a"
: >"$tmp/calls"; make_vault "$tmp/v6b" 6016
FAKE_FFMPEG_FULL=1 run_tool "$tmp/v6b" >"$tmp/v6b.out" 2>"$tmp/v6b.err"
assert "an HLS copy stopped at the size cap is refused, never processed" 1 "$(grep -c '^ffmpeg ' "$tmp/calls")"
grep -q '^x_media_pending: true$' "$tmp/v6b/Clippings/clip.md" && a=ok || a=no
assert "the capped clip stays pending" ok "$a"
: >"$tmp/calls"; make_vault "$tmp/v6c" 6026
STUB_SEG_BYTES=209715200 run_tool "$tmp/v6c" >"$tmp/v6c.out" 2>"$tmp/v6c.err"
assert "segment fetches stop once the aggregate budget is spent" 3 \
  "$(grep '^curl-get ' "$tmp/calls" | grep -vc '\.m3u8')"
grep -q '^ffmpeg ' "$tmp/calls" && a=ran || a=skipped
assert "over-budget HLS never reaches ffmpeg" skipped "$a"
grep -q '^media_last_error: scrapling:download_error$' "$tmp/v6c/Clippings/clip.md" && a=ok || a=no
assert "the over-budget clip is a deferred scrapling:download_error" ok "$a"
assert "no HLS workdir is left behind" 0 \
  "$(python3 -c 'import sys, pathlib; print(len(list(pathlib.Path(sys.argv[1]).rglob("*.hls"))))' "$tmp/v6c")"

echo "Test 7: media host allowlist in the fetcher"
: >"$tmp/calls"; export STUB_JSON="$tmp/evil-ok.json"
make_vault "$tmp/v7" 7007
run_tool "$tmp/v7" >"$tmp/v7.out" 2>"$tmp/v7.err"
grep -q '^curl ' "$tmp/calls" && a=fetched || a=refused
assert "off-host URL never fetched" refused "$a"
grep -q '^x_media_pending: true$' "$tmp/v7/Clippings/clip.md" && a=ok || a=no
assert "clip stays pending (retryable)" ok "$a"

echo "Test 7b: HLS playlist entries pass the media-host guard"
export STUB_JSON="$tmp/hls-ok.json"
hls_case() {
  rm -rf "$tmp/hls-$1"; cp -R "$tmp/hls-good" "$tmp/hls-$1"
  sed "$3" "$tmp/hls-good/$2" >"$tmp/hls-$1/$2"
  grep -q "$4" "$tmp/hls-$1/$2" || { echo "  FAIL  control: $1 planted nothing"; fail=$((fail+1)); return; }
  : >"$tmp/calls"; make_vault "$tmp/v7-$1" 7070
  STUB_HLS="$tmp/hls-$1" run_tool "$tmp/v7-$1" >"$tmp/v7-$1.out" 2>"$tmp/v7-$1.err"
  grep -q "^curl-get .*$4" "$tmp/calls" && a=fetched || a=refused
  assert "$1: the planted host is never fetched" refused "$a"
  grep -q '^ffmpeg ' "$tmp/calls" && a=ran || a=skipped
  assert "$1: ffmpeg never runs" skipped "$a"
  grep -q '^media_last_error: scrapling:download_error$' "$tmp/v7-$1/Clippings/clip.md" && a=ok || a=no
  assert "$1: the download is refused (scrapling:download_error, deferred)" ok "$a"
}
hls_case private-segment V2.m3u8 's#^/amplify_video/9/vid/avc1/720x720/s2.m4s$#https://10.0.0.1/s2.m4s#' '10\.0\.0\.1' # leak-allow: private-lan-ip SSRF test fixture, never fetched
hls_case metadata-variant M.m3u8 's#^/amplify_video/9/pl/avc1/720x720/V2.m3u8$#https://169.254.169.254/V2.m3u8#' '169\.254\.169\.254'
hls_case http-segment V2.m3u8 's#^/amplify_video/9/vid/avc1/720x720/s1.m4s$#http://video.twimg.com/s1.m4s#' 'http://video'
hls_case offhost-map V2.m3u8 's#URI="/amplify_video/9/vid/avc1/720x720/init.mp4"#URI="https://video.twimg.com.evil.example/init.mp4"#' 'evil\.example'
hls_case userinfo-audio M.m3u8 's#URI="/amplify_video/9/pl/mp4a/64000/A.m3u8"#URI="https://video.twimg.com@127.0.0.1/A.m3u8"#' '127\.0\.0\.1'
nl=$'\n'
hls_case nested-stream-inf V2.m3u8 "s#^/amplify_video/9/vid/avc1/720x720/s2.m4s\$#\\#EXT-X-STREAM-INF:BANDWIDTH=1\\${nl}/amplify_video/9/nested/N.m4s#" 'nested/N'
hls_case nested-iframe-inf V2.m3u8 "s#^\#EXT-X-ENDLIST\$#\\#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,URI=\"/amplify_video/9/nested/I.m4s\"\\${nl}\\#EXT-X-ENDLIST#" 'nested/I'
hls_case private-audio-seg A.m3u8 's#^/amplify_video/9/aud/mp4a/64000/s1.m4s$#https://192.168.1.1/s1.m4s#' '192\.168\.1\.1' # leak-allow: private-lan-ip SSRF test fixture, never fetched
hls_case encrypted V2.m3u8 's#^\#EXT-X-MAP#\#EXT-X-KEY:METHOD=AES-128,URI="https://10.9.9.9/k"\n\#EXT-X-MAP#' '10\.9\.9\.9' # leak-allow: private-lan-ip SSRF test fixture, never fetched
hls_case dup-uri-map V2.m3u8 's#^\(\#EXT-X-MAP:.*\)$#\1,URI="/etc/passwd"#' '/etc/passwd'
hls_case dup-uri-audio M.m3u8 's#^\(\#EXT-X-MEDIA:.*\)$#\1,URI="/etc/hostname"#' '/etc/hostname'
hls_case unquoted-uri-tag V2.m3u8 's#^\#EXT-X-MAP#\#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="g",URI=/etc/passwd\n\#EXT-X-MAP#' 'URI=/etc/passwd'

echo "Test 8: scrapling login wall defers, no cookie fallback"
: >"$tmp/calls"; export STUB_JSON="$tmp/wall.json" STUB_RC=4
cp "$tmp/gallery-dl" "$tmp/bin/gallery-dl"; echo DUMMY >"$HOME/.luna/cookies/twitter.txt"
make_vault "$tmp/v8" 8008
run_tool "$tmp/v8" >"$tmp/v8.out" 2>"$tmp/v8.err"
assert "login-wall run exit 0" 0 "$?"
grep -q -- '--status-id' "$tmp/calls" && a=ok || a=no
assert "scrapling tried" ok "$a"
grep -q '^gdl$' "$tmp/calls" && a=called || a=skipped
assert "gallery-dl never called, even with the old switch on" skipped "$a"
grep -q '^media_enrichment_status: deferred$' "$tmp/v8/Clippings/clip.md" && a=ok || a=no
assert "clip recorded deferred" ok "$a"
grep -q '^media_last_error: scrapling:login_wall$' "$tmp/v8/Clippings/clip.md" && a=ok || a=no
assert "error names the scrapling backend" ok "$a"
grep -q '^x_media_pending: true$' "$tmp/v8/Clippings/clip.md" && a=ok || a=no
assert "deferred clip stays pending" ok "$a"

echo "Test 9: scrapling interpreter missing"
: >"$tmp/calls"
make_vault "$tmp/v9" 9009
X_SCRAPLING_PYTHON="$tmp/no-such-python" run_tool "$tmp/v9" >"$tmp/v9.out" 2>"$tmp/v9.err"
assert "missing-interpreter run exit 0" 0 "$?"
grep -q '^gdl$' "$tmp/calls" && a=called || a=skipped
assert "gallery-dl never called" skipped "$a"
grep -q '^x_media_pending: true$' "$tmp/v9/Clippings/clip.md" && a=ok || a=no
assert "clip stays pending (retryable)" ok "$a"

echo "Test 11: HARVEST_SCRAPE_DENY kill switch"
: >"$tmp/calls"; export STUB_JSON="$tmp/ok.json" STUB_RC=0
make_vault "$tmp/v11" 1111
HARVEST_SCRAPE_DENY=local-headless run_tool "$tmp/v11" >"$tmp/v11.out" 2>"$tmp/v11.err"
assert "kill-switch run exit 2 (no backend left)" 2 "$?"
grep -q -- '--status-id' "$tmp/calls" && a=called || a=skipped
assert "scrapling not called under the kill switch" skipped "$a"
grep -q '^gdl$' "$tmp/calls" && a=called || a=skipped
assert "gallery-dl not called on the preflight stop" skipped "$a"

echo "Test 12: .harvest-backends route"
: >"$tmp/calls"
make_vault "$tmp/v12" 1212
echo "x.com skip=local-headless" >"$tmp/v12/.harvest-backends"
run_tool "$tmp/v12" >"$tmp/v12.out" 2>"$tmp/v12.err"
assert "route-skip run exit 2 (no backend left)" 2 "$?"
grep -q -- '--status-id' "$tmp/calls" && a=called || a=skipped
assert "scrapling not called when the route skips it" skipped "$a"
grep -q '^gdl$' "$tmp/calls" && a=called || a=skipped
assert "gallery-dl not called on the preflight stop" skipped "$a"

echo "Test 13: preflight"
make_vault "$tmp/v13" 1313
unset X_SCRAPLING_PYTHON
: >"$tmp/calls"
run_tool "$tmp/v13" >"$tmp/v13.out" 2>"$tmp/v13.err"
assert "no scrapling venv -> exit 2 (gallery-dl present is no help)" 2 "$?"
grep -q "scrapling-venv" "$tmp/v13.err" && a=ok || a=no
assert "preflight names the scrapling venv install" ok "$a"
grep -q '^gdl$' "$tmp/calls" && a=called || a=skipped
assert "gallery-dl not called on the preflight stop" skipped "$a"
grep -q "HIMMEL_MEDIA_COOKIES" "$tmp/v13.err" && a=named || a=absent
assert "preflight no longer names the removed switch" absent "$a"

echo ""
echo "x-scrapling tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
