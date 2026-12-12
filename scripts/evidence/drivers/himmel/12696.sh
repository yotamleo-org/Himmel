#!/usr/bin/env bash
# evidence: a clip written into a scratch vault is found by the overlay lookup in under 5 s with its enrichment state and by the real qmd within 120 s of the Tier-1 run, and a stub is never labelled enriched.
# not-shown: the live luna vault and its 77k-document index, the luna-mcp HTTP path (covered by its own suite) and the cron arming
set -u

T1=scripts/luna/qmd-luna-tier1.sh
CLI=marketplace/plugins/obsidian-triage/tools/clip-lookup-cli.mjs
for f in "$T1" "$CLI" marketplace/plugins/obsidian-triage/tools/lib/enrichment-state.mjs; do
    if [ ! -f "$f" ]; then
        echo "EVIDENCE-CLAIM fails: $f is absent at this commit"
        exit 1
    fi
done
if ! command -v qmd >/dev/null 2>&1; then
    echo "EVIDENCE-CLAIM fails: qmd is not installed"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-12696.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/vault/.obsidian" "$w/vault/Clippings" "$w/cfg" "$w/state"
export INDEX_PATH="$w/index.sqlite" XDG_CONFIG_HOME="$w/cfg" LUNA_STATE_DIR="$w/state" OBSIDIAN_VAULT_PATH="$w/vault"
bad=""
now() { date +%s.%N; }
secs() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.2f", b - a }'; }
find_in_qmd() { bash scripts/lib/qmd-bounded.sh search -c luna "$1" 2>&1; }
tier1() { bash "$T1" tier1 --vault "$w/vault" --state-dir "$w/state" --qmd-bin "$(command -v qmd)"; }

printf -- '---\ntitle: Seed\n---\n# Seed\nzebrafish seed note long enough to be a real captured paragraph of text.\n' > "$w/vault/Clippings/seed.md"
qmd collection add "$w/vault" --name luna >/dev/null 2>&1
bash "$T1" enqueue "$w/vault/Clippings/seed.md" --state-dir "$w/state"
tier1 >/dev/null
sleep 1

echo "1. clip two notes at T0: one with captured text and a pending thread, one bare stub"
t0="$(now)"
printf -- '---\ntitle: Fresh quokka\nsource: "https://example.com/quokka"\nneeds_thread: true\n---\n# Fresh quokka\n\n## Summary\nThe quokka paragraph holds real captured text about a small marsupial and its habitat.\n' > "$w/vault/Clippings/fresh-quokka.md"
printf -- '---\ntitle: Bare wombat\nsource: "https://example.com/wombat"\n---\n# Bare wombat\n\n## Summary\n' > "$w/vault/Clippings/bare-wombat.md"
bash "$T1" enqueue "$w/vault/Clippings/fresh-quokka.md" --state-dir "$w/state"
bash "$T1" enqueue "$w/vault/Clippings/bare-wombat.md" --state-dir "$w/state"

echo "2. Before: qmd alone cannot find the new clip yet"
if find_in_qmd quokka | grep -qi "fresh-quokka"; then
    echo "   qmd already returns it"
    bad="$bad qmd-before"
else
    echo "   qmd: no result"
fi

echo "3. After: the overlay lookup finds both at once, each with its state"
o1="$(now)"
ov="$(node "$CLI" --vault "$w/vault" --newer)"
o2="$(now)"
el="$(secs "$t0" "$o2")"
echo "   $(printf '%s' "$ov" | jq -c '[.hits[] | {file: (.path | split("/") | last), enrichment_state, pending_stages}]')"
echo "   elapsed since clip: ${el}s (lookup alone $(secs "$o1" "$o2")s)"
printf '%s' "$ov" | jq -e '(.hits | map(select(.path | endswith("fresh-quokka.md")) | .enrichment_state) == ["text_ready"]) and (.hits | map(select(.path | endswith("bare-wombat.md")) | .enrichment_state) == ["stub"])' >/dev/null || bad="$bad overlay-states"
awk -v e="$el" 'BEGIN { exit !(e < 5) }' || bad="$bad overlay-over-5s"

echo "4. RED control: with the watermark newer than the notes, the overlay returns nothing"
future="$(date -u -d '+1 hour' +%Y-%m-%dT%H:%M:%SZ)"
mkdir -p "$w/state-red"
printf '{"schema":1,"watermark_ts":"%s"}\n' "$future" > "$w/state-red/qmd-luna-watermark.json"
red="$(LUNA_STATE_DIR="$w/state-red" node "$CLI" --vault "$w/vault" --newer | jq 'if .hits then (.hits | length) else "error" end')"
echo "   hits: $red"
[ "$red" = "0" ] || bad="$bad red-control"

echo "5. the 2-minute Tier-1 run indexes the queued clips"
tier1
t1="$(now)"
if find_in_qmd quokka | grep -qi "fresh-quokka"; then
    echo "   qmd finds it $(secs "$t0" "$t1")s after the clip"
else
    bad="$bad qmd-after"
fi
awk -v e="$(secs "$t0" "$t1")" 'BEGIN { exit !(e < 120) }' || bad="$bad qmd-over-120s"

echo "6. the watermark moved past the clips, so the overlay is empty again"
after="$(node "$CLI" --vault "$w/vault" --newer | jq 'if .hits then (.hits | length) else "error" end')"
echo "   overlay hits: $after, watermark $(jq -r .watermark_ts "$w/state/qmd-luna-watermark.json")"
[ "$after" = "0" ] || bad="$bad watermark-moved"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
