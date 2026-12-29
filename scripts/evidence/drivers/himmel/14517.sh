#!/usr/bin/env bash
# evidence: The drift check reports an unused public fork as one to archive and a public fork with no row as unregistered.
# verify: fix
# tools: jq, python3, git
# not-shown: The live GitHub fork list, the drift issue, merged upstream pull requests and hold dates.
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

work="${TMPDIR:?}/fork-coverage"
mkdir -p "$work/bin" "$work/scripts/lib" "$work/scripts/upstreams" "$work/plugins" || exit 2
cp scripts/check-plugin-drift.sh "$work/scripts/" || exit 2
cp scripts/lib/vm-mode.sh "$work/scripts/lib/" || exit 2
cp scripts/upstreams/pin-scan.py "$work/scripts/upstreams/" || exit 2
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
  'auth status') ;;
  'repo list '*) echo '[{"nameWithOwner":"o/unused"},{"nameWithOwner":"o/norow"}]' ;;
  'api search/issues?'*) echo '{"total_count":0,"items":[]}' ;;
  'api repos/o/'*) printf '{"default_branch":"main","parent":{"full_name":"u/%s"}}\n' "${2##*/}" ;;
  'api repos/u/'*/compare/*) echo '{"behind_by":0,"ahead_by":0}' ;;
  'api repos/u/'*) echo '{"default_branch":"main"}' ;;
  *) exit 1 ;;
esac
GH
chmod +x "$work/bin/gh" || exit 2
echo '{"plugins":[]}' > "$work/market.json"
echo '{}' > "$work/upstreams.json"
echo '[]' > "$work/adapters.json"
echo '{"entries":[],"forks":[{"fork_repo":"o/unused","role":"dormant"}]}' > "$work/registry.json"

report=$(PATH="$work/bin:$PATH" DRIFT_MJSON="$work/market.json" DRIFT_UPSTREAMS="$work/upstreams.json" \
  DRIFT_REGISTRY="$work/registry.json" DRIFT_ADAPTERS="$work/adapters.json" DRIFT_KNOWN_MARKETPLACES="/dev/null" \
  DRIFT_PLUGINS_DIR="$work/plugins" DRIFT_HARNESS_DIR="$work/plugins" DRIFT_PIN_ROOT="$work/plugins" \
  bash "$work/scripts/check-plugin-drift.sh" 2>&1)
rows=$(printf '%s\n' "$report" | grep -E '^  o/')
printf '%s\n' "$rows"
grep -q 'o/unused@main: ARCHIVE IT' <<<"$rows" || fail "an unused fork is not named for archiving"
grep -q 'o/norow: UNREGISTERED' <<<"$rows" || fail "a fork with no row is not reported"
echo "EVIDENCE-CLAIM holds"
