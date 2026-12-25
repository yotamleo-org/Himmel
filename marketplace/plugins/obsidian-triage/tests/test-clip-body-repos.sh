#!/usr/bin/env bash
# Tests: marketplace/plugins/obsidian-triage/tools/lib/clip_body_repos.py
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TOOL="$HERE/../tools/harvest-clip-body-batch.py"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/clip-body-repos-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
check() {
    if [ "$2" = "$3" ]; then
        echo "PASS $1"
        PASS=$((PASS + 1))
    else
        echo "FAIL $1: got [$2] want [$3]"
        FAIL=$((FAIL + 1))
    fi
}

VAULT="$TMP/vault"
mkdir -p "$VAULT/Clippings" "$VAULT/Tech" "$TMP/bin"

cat >"$VAULT/Tech/OpenHands.md" <<'EOF'
---
source: https://github.com/OpenHands/OpenHands
---
# OpenHands
EOF

cat >"$VAULT/Tech/existing-by-slug.md" <<'EOF'
---
type: tech
---
# Existing by slug
EOF

cat >"$VAULT/Clippings/x-post-1.md" <<'EOF'
---
source: https://x.com/alice/status/111
author: alice
harvest_verdict: promote
---
Check out https://github.com/acme/hot-tool and https://github.com/all-hands-ai/openhands!
Also see https://github.com/settings/profile and https://github.com/org/existing-by-slug.
EOF

cat >"$VAULT/Clippings/x-post-2.md" <<'EOF'
---
source: https://x.com/bob/status/222
author: bob
harvest_verdict: keep
---
Another vote for https://github.com/acme/hot-tool.git and https://github.com/solo/one-mention.
EOF

cat >"$VAULT/Clippings/direct-gh.md" <<'EOF'
---
source: https://github.com/direct/own-repo
---
Own repo link https://github.com/direct/own-repo should not be re-proposed as body mention.
EOF

cat >"$VAULT/Clippings/already-done.md" <<'EOF'
---
source: https://x.com/carol/status/333
body_repos_extracted: true
---
Already extracted https://github.com/stale/ignored-repo.
EOF

cat >"$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$2" in
  repos/all-hands-ai/openhands) echo '{"full_name":"OpenHands/OpenHands","stars":45000}'; exit 0 ;;
  repos/acme/hot-tool)          echo '{"full_name":"acme/hot-tool","stars":1200}'; exit 0 ;;
  repos/solo/one-mention)       echo '{"full_name":"solo/one-mention","stars":50}'; exit 0 ;;
  *)                            exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/gh"

out_dry="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 10 --limit 1 --dry-run 2>&1)"
rc_dry=$?
check "dry-run exits 0" "$rc_dry" "0"
check "skips already-extracted clip" "$(jq -r '.skipped_already_extracted' <<<"$out_dry")" "1"
check "scans the 3 unextracted clips" "$(jq -r '.scanned_clips' <<<"$out_dry")" "3"
check "reports rename all-hands-ai/openhands -> openhands/openhands matched to Tech/OpenHands.md" \
    "$(jq -r '.renamed[] | select(.mentioned == "all-hands-ai/openhands") | "\(.canonical)|\(.existing_note)"' <<<"$out_dry")" \
    "openhands/openhands|Tech/OpenHands.md"
check "matches existing note by filename slug" \
    "$(jq -r '.existing[] | select(.mentioned == "org/existing-by-slug") | .existing_note' <<<"$out_dry")" \
    "Tech/existing-by-slug.md"
check "ranks multi-mention acme/hot-tool first and respects --limit 1" \
    "$(jq -r '.missing | length' <<<"$out_dry")|$(jq -r '.missing[0].repo' <<<"$out_dry")|$(jq -r '.truncated_by_limit' <<<"$out_dry")" \
    "1|acme/hot-tool|true"
check "excludes non-repo github paths, own source repo, and already-extracted clips" \
    "$(jq -r '[.missing[].repo, .existing[].mentioned] | map(select(. == "settings/profile" or . == "direct/own-repo" or . == "stale/ignored-repo")) | length' <<<"$out_dry")" \
    "0"
check "dry-run does not stamp frontmatter" "$(grep -c 'body_repos_extracted: true' "$VAULT/Clippings/x-post-1.md")" "0"

out_apply="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 10 --limit 5 2>&1)"
rc_apply=$?
check "apply run exits 0" "$rc_apply" "0"
check "apply reports both missing repos under --limit 5" "$(jq -r '.missing | length' <<<"$out_apply")" "2"
check "apply stamps body_repos_extracted on processed clips" "$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/x-post-1.md")" "1"

out_rerun="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --dry-run 2>&1)"
check "rerun skips all 4 clips and re-proposes nothing" \
    "$(jq -r '"\(.scanned_clips)|\(.skipped_already_extracted)|\(.missing | length)"' <<<"$out_rerun")" \
    "0|4|0"

echo "test-clip-body-repos: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
