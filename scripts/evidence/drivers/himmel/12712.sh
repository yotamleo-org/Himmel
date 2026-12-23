#!/usr/bin/env bash
# evidence: when the translated English caption track is refused (HTTP 429), the harvest's YouTube helper still returns the original-language transcript.
# not-shown: a live YouTube call and the telegram-3728 video itself (the refusal is played by a stub yt-dlp)
# not-shown: speech-to-text, and macOS
set -u

root=marketplace/plugins
root="$root/obsidian-triage"
helper="$root/tools/yt-scrapling-meta.py"
fix="$root/tests/fixtures/yt-scrapling"
subs="$(find "$fix" -name '*.en.json3' 2>/dev/null | head -n 1)"
vid="${subs##*/}"
vid="${vid%.en.json3}"
if [ ! -f "$helper" ] || [ ! -f "$fix/watch.html" ] || [ -z "$vid" ]; then
    echo "EVIDENCE-CLAIM fails: the helper or its fixture is absent at this commit"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-captions.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/home" || { echo "EVIDENCE-CLAIM fails: no scratch home"; exit 1; }

cat > "$w/bin/yt-dlp" <<'STUB'
#!/usr/bin/env bash
langs="" tmpl=""
while [ $# -gt 0 ]; do
    case "$1" in --sub-langs) shift; langs="$1" ;; -o) shift; tmpl="$1" ;; esac
    shift
done
echo "$langs" >> "$STUB_LOG"
case ",$langs" in *,en*) [ "$REFUSE_TRANSLATED" = 0 ] || { echo refused >> "$STUB_LOG.refused"; exit 1; } ;; esac
case "$langs" in *-orig*) cp "$STUB_SUBS" "$(dirname "$tmpl")/$STUB_VID.iw-orig.json3" ;; esac
STUB
chmod +x "$w/bin/yt-dlp"

run() {
    : > "$w/runs"
    PATH="$w/bin:$PATH" HOME="$w/home" HARVEST_SCRAPE_DENY="" STUB_LOG="$w/runs" STUB_SUBS="$PWD/$subs" STUB_VID="$vid" \
        REFUSE_TRANSLATED="$1" python3 "$helper" --video-id "$vid" --from-html "$fix/watch.html" > "$w/out.json" 2> "$w/err" || { tail -n 1 "$w/err"; return 1; }
    sed 's/^/   requested: --sub-langs /' "$w/runs"
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(len(d["transcript"]), d["transcript_lang"], d["transcript_error"])' "$w/out.json"
}

bad=""
n=0
for refuse in 0 1; do
    n=$((n + 1))
    echo "$n. helper run, translated track refused: $refuse"
    out="$(run "$refuse")" || out="helper-failed"
    result="$(printf '%s\n' "$out" | tail -n 1)"
    printf '%s\n' "$out" | sed '$d'
    echo "   transcript lines, language, error: $result"
    [ "$result" = "20 iw None" ] || bad="$bad refused-$refuse-got-[$result]"
    if [ "$refuse" = 1 ]; then
        if [ -s "$w/runs.refused" ]; then echo "   a translated-track request was refused: yes"; else bad="$bad no-request-was-refused"; fi
    fi
done

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
