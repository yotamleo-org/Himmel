#!/usr/bin/env bash
# evidence: a model id new to a registry, or a changed guide page, is one drift finding that lists the family's wording sites, and an unlisted behaviour sentence fails the lint.
# verify: feature
# mutate: scripts/check-plugin-drift.sh::new.setdefault(found, set()).add(rel)
# not-shown: the live guide pages (a stub curl stands in for https://platform.claude.com/docs/en/models/overview.md), the nightly workflow and the tracking issue
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo=$PWD
w="$(mktemp -d "${TMPDIR:?}/ev11814.XXXXXX")" || { echo "setup: mktemp failed"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/root/scripts/lanes/lib" "$w/root/scripts/handover" "$w/root/scripts/models" "$w/lint/docs" || { echo "setup: mkdir failed"; exit 2; }
for f in scripts/lanes/lanes.json scripts/handover/critics.json scripts/lanes/lib/model-prices.tsv scripts/models/wording-sites.json; do
  cp "$f" "$w/root/$f" || { echo "setup: copy of $f failed"; exit 2; }
done
cp "$(node scripts/lib/supported-models.cjs path)" "$w/root/scripts/models/" || { echo "setup: copy of the model list failed"; exit 2; }
cat > "$w/bin/curl" <<'SH'
#!/usr/bin/env bash
out=''
while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done
cat "$STUB_PAGE" > "$out"
printf 'text/markdown 200'
SH
chmod +x "$w/bin/curl"
printf 'guide v1\n' > "$w/page"
sum="$(sha256sum "$w/page" | cut -d' ' -f1)"
jq --arg s "$sum" '{entries: [], model_wording: (.model_wording // {} | .pages = [{name: "opus-guide", url: "https://example.invalid/opus.md", sha256: $s, families: ["opus"]}])}' \
  scripts/upstreams.json > "$w/reg.json" || { echo "setup: registry fixture failed"; exit 2; }

drift() {
  STUB_PAGE="$w/page" PATH="$w/bin:$PATH" DRIFT_REGISTRY="$w/reg.json" DRIFT_WORDING_ROOT="$w/root" \
    bash "$repo/scripts/check-plugin-drift.sh" --model-wording 2>&1
}

one_finding() {
  local rc
  out="$(drift)"; rc=$?
  printf '%s\n' "$out" | head -4 | cut -c1-150
  [ "$rc" -eq 2 ] || fail "expected drift, got exit $rc"
  [ "$(grep -c ': DRIFT ' <<< "$out")" -eq 1 ] || fail "expected exactly one drift finding"
}

echo "1. a new id in a model list"
printf 'claude-opus-9-9\t1\t2\t3\t4\t5\n' >> "$w/root/scripts/lanes/lib/model-prices.tsv"
one_finding
grep -q '^  claude-opus-9-9: DRIFT ' <<< "$out" || fail "no drift finding for a new model id"
grep -q -- '- floor-opus5-literal ' <<< "$out" || fail "the finding does not list the opus wording sites"

echo "2. a changed guide page"
cp scripts/lanes/lib/model-prices.tsv "$w/root/scripts/lanes/lib/model-prices.tsv"
printf 'guide v2\n' > "$w/page"
one_finding
grep -q '^  opus-guide: DRIFT ' <<< "$out" || fail "no drift finding for a changed page"
grep -q -- '- floor-opus5-literal ' <<< "$out" || fail "the page finding does not list the opus wording sites"

echo "3. the sentence lint"
printf 'Opus 5.6 tends to pad a report by default.\n' > "$w/lint/docs/page.md"
printf '{"sites":[],"not_claims":[]}\n' > "$w/inv.json"
out="$(bash scripts/models/check-wording-sites.sh --root "$w/lint" --inventory "$w/inv.json" 2>&1)"; rc=$?
printf '%s\n' "$out" | head -3
[ "$rc" -eq 1 ] || fail "an unlisted behaviour sentence gave exit $rc"
printf '{"sites":[{"file":"docs/page.md","anchor":"tends to pad a report"}]}\n' > "$w/inv.json"
bash scripts/models/check-wording-sites.sh --root "$w/lint" --inventory "$w/inv.json" || fail "a listed sentence still fails"

echo 'EVIDENCE-CLAIM holds'
