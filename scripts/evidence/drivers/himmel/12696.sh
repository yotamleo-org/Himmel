#!/usr/bin/env bash
# evidence: a clip written into a scratch vault is found by the overlay lookup in under 5 s with its enrichment state, a stub is never labelled enriched, and the Tier-1 run hands the queued clips to qmd and moves the watermark past them.
# not-shown: the real qmd and its indexing time (the sandbox has none, a stand-in records the call)
# not-shown: the live luna vault, the luna-mcp HTTP path (covered by its own suite) and the cron arming
set -u

T1="scripts/luna/qmd-luna-tier1.sh"
tools="marketplace/plugins/obsidian-triage/tools"
CLI="$tools/clip-lookup-cli.mjs"
for f in "$T1" "$CLI" "$tools/lib/enrichment-state.mjs"; do
    if [ ! -f "$f" ]; then
        echo "EVIDENCE-CLAIM fails: $f is absent at this commit"
        exit 1
    fi
done

w="$(mktemp -d "${TMPDIR:?}/ev-12696.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
clips="$w/vault/Clippings"
mkdir -p "$w/vault/.obsidian" "$clips" "$w/state"
export LUNA_STATE_DIR="$w/state" OBSIDIAN_VAULT_PATH="$w/vault"
printf '#!/usr/bin/env bash\necho "$*" >> "%s"\n' "$w/calls" > "$w/qmd"
chmod +x "$w/qmd"
bad=""
now() { date +%s.%N; }
secs() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.2f", b - a }'; }
hits() { node "$CLI" --vault "$w/vault" --newer | jq 'if .hits then (.hits | length) else "error" end'; }

echo "1. clip two notes: one with captured text and a pending thread, one bare stub"
t0="$(now)"
printf -- '---\ntitle: Fresh quokka\nsource: "https://example.com/quokka"\nneeds_thread: true\n---\n# Fresh quokka\n\n## Summary\nThe quokka paragraph holds real captured text about a small marsupial and its habitat.\n' > "$clips/fresh-quokka.md"
printf -- '---\ntitle: Bare wombat\nsource: "https://example.com/wombat"\n---\n# Bare wombat\n\n## Summary\n' > "$clips/bare-wombat.md"
bash "$T1" enqueue "$clips/fresh-quokka.md" --state-dir "$w/state"
bash "$T1" enqueue "$clips/bare-wombat.md" --state-dir "$w/state"

echo "2. the overlay lookup finds both before any index run, each with its state"
ov="$(node "$CLI" --vault "$w/vault" --newer)"
el="$(secs "$t0" "$(now)")"
echo "   $(printf '%s' "$ov" | jq -c '[.hits[] | {file: (.path | split("/") | last), enrichment_state, pending_stages}]')"
echo "   elapsed since clip: ${el}s"
printf '%s' "$ov" | jq -e '(.hits | map(select(.path | endswith("fresh-quokka.md")) | .enrichment_state) == ["text_ready"]) and (.hits | map(select(.path | endswith("bare-wombat.md")) | .enrichment_state) == ["stub"])' >/dev/null || bad="$bad overlay-states"
awk -v e="$el" 'BEGIN { exit !(e < 5) }' || bad="$bad overlay-over-5s"

echo "3. RED control: with the watermark newer than the notes, the overlay returns nothing"
mkdir -p "$w/state-red"
printf '{"schema":1,"watermark_ts":"%s"}\n' "$(date -u -d '+1 hour' +%Y-%m-%dT%H:%M:%SZ)" > "$w/state-red/qmd-luna-watermark.json"
red="$(LUNA_STATE_DIR="$w/state-red" hits)"
echo "   hits: $red"
[ "$red" = "0" ] || bad="$bad red-control"

echo "4. one Tier-1 run: qmd is told to update, the watermark moves, the overlay empties"
bash "$T1" tier1 --vault "$w/vault" --state-dir "$w/state" --qmd-bin "$w/qmd"
call="$(head -n 1 "$w/calls" 2>/dev/null)"
echo "   qmd call: $call"
[ "$call" = "update -c luna" ] || bad="$bad tier1-call"
after="$(hits)"
echo "   overlay hits: $after"
[ "$after" = "0" ] || bad="$bad watermark-moved"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
