#!/usr/bin/env bash
# Tests: marketplace/plugins/obsidian-triage/tools/lib/clip_body_repos.py
# Promise: clip body GitHub repo extraction ranks missing repos, resolves redirects without false stem matches, defers truncated or unresolved stamps, and updates frontmatter cleanly.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TOOL="$HERE/../tools/harvest-clip-body-batch.py"
TMP="$(mktemp -d "${TMPDIR:?}/clip-body-repos-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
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

cat >"$VAULT/Tech/dotfiles.md" <<'EOF'
---
source: https://github.com/alice/dotfiles
---
# Alice dotfiles
EOF

cat >"$VAULT/Clippings/x-post-1.md" <<'EOF'
---
source: https://x.com/alice/status/111
author: alice
harvest_verdict: promote
body_repos_extracted: false
body_repos:
  - old/placeholder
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
Another vote for https://github.com/old-acme/hot-tool.git and https://github.com/solo/one-mention.
EOF

cat >"$VAULT/Clippings/no-fm.md" <<'EOF'
Plain clip without frontmatter linking https://github.com/bob/dotfiles.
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
  repos/old-acme/hot-tool)      echo '{"full_name":"acme/hot-tool","stars":1200}'; exit 0 ;;
  repos/solo/one-mention)       echo '{"full_name":"solo/one-mention","stars":50}'; exit 0 ;;
  repos/org/existing-by-slug)   echo '{"full_name":"org/existing-by-slug","stars":10}'; exit 0 ;;
  repos/bob/dotfiles)           echo '{"full_name":"bob/dotfiles","stars":300}'; exit 0 ;;
  *)                            exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/gh"

out_dry="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 10 --limit 1 --dry-run 2>&1)"
rc_dry=$?
check "dry-run exits 0" "$rc_dry" "0"
check "skips already-extracted clip" "$(jq -r '.skipped_already_extracted' <<<"$out_dry")" "1"
check "scans the 4 unextracted clips" "$(jq -r '.scanned_clips' <<<"$out_dry")" "4"
check "reports rename all-hands-ai/openhands -> openhands/openhands matched to Tech/OpenHands.md" \
    "$(jq -r '.renamed[] | select(.mentioned == "all-hands-ai/openhands") | "\(.canonical)|\(.existing_note)"' <<<"$out_dry")" \
    "openhands/openhands|Tech/OpenHands.md"
check "matches existing note by filename slug when note has no github source" \
    "$(jq -r '.existing[] | select(.mentioned == "org/existing-by-slug") | .existing_note' <<<"$out_dry")" \
    "Tech/existing-by-slug.md"
check "merges redirected old-acme/hot-tool into acme/hot-tool before ranking and --limit 1" \
    "$(jq -r '.missing | length' <<<"$out_dry")|$(jq -r '.missing[0].repo' <<<"$out_dry")|$(jq -r '.missing[0].mentions' <<<"$out_dry")|$(jq -r '.truncated_by_limit' <<<"$out_dry")" \
    "1|acme/hot-tool|2|true"
check "dry-run does not stamp frontmatter" "$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/x-post-1.md")" "0"

out_cap="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 10 --limit 1 2>&1)"
rc_cap=$?
check "capped apply exits 0" "$rc_cap" "0"
check "capped apply stamps fully-emitted clips and defers truncated clips" \
    "$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/x-post-1.md")|$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/x-post-2.md")|$(jq -r '.deferred_stamp_clips' <<<"$out_cap")" \
    "1|0|2"
check "updating existing body_repos_extracted: false writes no duplicate key" \
    "$(grep -c '^body_repos_extracted:' "$VAULT/Clippings/x-post-1.md")|$(grep -c '^body_repos:' "$VAULT/Clippings/x-post-1.md")|$(grep -c 'old/placeholder' "$VAULT/Clippings/x-post-1.md")" \
    "1|1|0"

cat >"$TMP/bin/gh-fail" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$TMP/bin/gh-fail"
out_fail="$(GH_BIN="$TMP/bin/gh-fail" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 10 --limit 10 2>&1)"
check "failed gh api under --resolve-redirects leaves clips unstamped for retry" \
    "$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/x-post-2.md")|$(jq -r '.unresolved_slugs | length > 0' <<<"$out_fail")" \
    "0|true"

out_apply="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 10 --limit 10 2>&1)"
rc_apply=$?
check "uncapped apply exits 0" "$rc_apply" "0"
check "does not falsely match bob/dotfiles to Tech/dotfiles.md (source alice/dotfiles)" \
    "$(jq -r '[.missing[].repo] | index("bob/dotfiles") != null' <<<"$out_apply")|$(jq -r '[.existing[].mentioned] | index("bob/dotfiles") == null' <<<"$out_apply")" \
    "true|true"
check "excludes non-repo github paths, own source repo, and already-extracted clips on uncapped run" \
    "$(jq -r '[.missing[].repo, .existing[].mentioned] | map(select(. == "settings/profile" or . == "direct/own-repo" or . == "stale/ignored-repo")) | length' <<<"$out_apply")" \
    "0"
check "stamps clip without frontmatter by prepending minimal frontmatter" \
    "$(head -n 1 "$VAULT/Clippings/no-fm.md")|$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/no-fm.md")" \
    "---|1"

out_rerun="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --dry-run 2>&1)"
check "rerun skips all 5 clips and re-proposes nothing" \
    "$(jq -r '"\(.scanned_clips)|\(.skipped_already_extracted)|\(.missing | length)"' <<<"$out_rerun")" \
    "0|5|0"

echo "test-clip-body-repos: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
