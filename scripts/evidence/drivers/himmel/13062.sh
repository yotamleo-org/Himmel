#!/usr/bin/env bash
# evidence: An X article backfill's re-probe pass now stops when the run budget is spent, says how many clips it did not re-probe, and the next run probes only those.
# verify: fix
# mutate: marketplace/plugins/obsidian-triage/tools/x-media-fetch.py::RUN_DEADLINE = started_at + BUDGET_S if args.apply
set -u
# not-shown: the live API at https://api.fxtwitter.com and the 1 s probe pacing; the probe here is a slow stub.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool="$PWD/marketplace/plugins/obsidian-triage/tools/x-media-fetch.py"
[ -f "$tool" ] || fail "no x-media-fetch at this ref"

. scripts/lib/prim.sh || fail "no prim.sh"
tmp="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/vault/Clippings" "$tmp/home"
export HOME="$tmp/home"
unset HARVEST_SCRAPE_DENY

cat >"$tmp/fxt" <<'STUB'
#!/usr/bin/env bash
echo "$1" >>"$FXT_URLS"
sleep "${FXT_SLEEP:-0}"
echo '{"code":200,"tweet":{"article":{"title":"t","content":{"blocks":[],"entityMap":[]},"media_entities":[]}}}'
STUB
chmod +x "$tmp/fxt"
for n in 1 2 3 4; do
  printf -- '---\nsource: "https://x.com/synth/status/%s"\ntweet_is_article: true\nmedia_probe_at: 2026-01-01\nmedia_probe_result: no-video\n---\n# t%s\n' \
    "$n" "$n" >"$tmp/vault/Clippings/c$n.md"
done
: >"$tmp/urls"
run() {
  X_MEDIA_FXT_CMD="$tmp/fxt" FXT_URLS="$tmp/urls" X_MEDIA_NO_SLEEP=1 \
    python3 "$tool" "$tmp/vault" --backfill-articles --apply --limit 0 2>&1
}
probes() { wc -l <"$tmp/urls" | tr -d ' '; }

echo "1. four article clips, each probe takes 2 s, 3 s budget"
out="$(FXT_SLEEP=2 X_MEDIA_BUDGET_S=3 run)" || fail "the first run failed: $out"
echo "$out"
first="$(probes)"
echo "probes made: $first of 4"
{ [ "$first" -ge 1 ] && [ "$first" -lt 4 ]; } || fail "the re-probe ignored the budget"
done_n="$(sed -n 's/.*reprobe-no-video: \([0-9]*\) re-probed.*/\1/p' <<<"$out")"
{ [ -n "$done_n" ] && [ "$done_n" -lt 4 ]; } || fail "the first run reports no clip left"
grep -qF "$((4 - done_n)) not re-probed (budget 3s spent" <<<"$out" || fail "no count of the clips left"

echo "2. run again with the default budget"
out="$(run)" || fail "the second run failed: $out"
echo "$out"
echo "probes made in both runs: $(probes), distinct: $(sort -u "$tmp/urls" | wc -l | tr -d ' ')"
[ "$(probes)" = "$((first + 4 - done_n))" ] || fail "the second run did not probe exactly the rest"
[ "$(sort -u "$tmp/urls" | wc -l | tr -d ' ')" = 4 ] || fail "a clip was probed twice"

echo "EVIDENCE-CLAIM holds"
