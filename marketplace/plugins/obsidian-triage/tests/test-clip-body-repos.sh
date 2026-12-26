#!/usr/bin/env bash
# Tests: marketplace/plugins/obsidian-triage/tools/lib/clip_body_repos.py
# Promise: clip body GitHub repo extraction scans Clippings including _done and _evidence for harvested clips only, resolves redirects and 404s without false non-tool stem matches, ranks by distinct authors/mentions/stars/verdict preserving prior mentions, stamps under clip lock only with --resolve-redirects up to --stamp-limit, and defers truncated or transiently failed clips.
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
mkdir -p "$VAULT/Clippings/_done/2026-12" "$VAULT/Clippings/_evidence" "$VAULT/Clippings/_synthesis" "$VAULT/Tech" "$VAULT/Notes" "$TMP/bin"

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

cat >"$VAULT/Notes/skills.md" <<'EOF'
---
type: note
---
# General note on skills (not a tool note)
EOF

cat >"$VAULT/Clippings/x-post-1.md" <<'EOF'
---
source: https://x.com/alice/status/111
author: alice
harvested_at: 2026-12-01
harvest_verdict: promote
body_repos_extracted: false
body_repos:
  - old/placeholder
---
Check out https://github.com/acme/hot-tool and https://github.com/all-hands-ai/openhands!
Also see https://github.com/settings/profile and https://github.com/org/existing-by-slug.
EOF

cat >"$VAULT/Clippings/_done/2026-12/x-post-2.md" <<'EOF'
---
source: https://x.com/bob/status/222
author: bob
harvested_at: 2026-12-02
---
Another vote for github.com/old-acme/hot-tool.git and https://github.com/solo/one-mention.
EOF

cat >"$VAULT/Clippings/_evidence/x-ev-1.md" <<'EOF'
---
source: https://x.com/dan/status/444
author: dan
harvested_at: 2026-12-03
---
Check out github.com/acme/skills and https://github.com/bob/dotfiles.
EOF

cat >"$VAULT/Clippings/_done/2026-12/dead-only.md" <<'EOF'
---
source: https://x.com/eve/status/555
author: eve
harvested_at: 2026-12-04
---
Dead repo https://github.com/ghost/vanished-repo should not block future runs.
EOF

cat >"$VAULT/Clippings/no-links.md" <<'EOF'
---
source: https://x.com/frank/status/666
harvested_at: 2026-12-05
---
A harvested clip with no repository links at all.
EOF

cat >"$VAULT/Clippings/unharvested.md" <<'EOF'
---
source: https://x.com/grace/status/777
---
Unharvested stub mentioning https://github.com/unharvested/later-repo.
EOF

cat >"$VAULT/Clippings/direct-gh.md" <<'EOF'
---
source: https://github.com/direct/own-repo
harvested_at: 2026-12-06
---
Own repo link https://github.com/direct/own-repo should not be re-proposed as body mention.
EOF

cat >"$VAULT/Clippings/_done/2026-12/already-done.md" <<'EOF'
---
source: https://x.com/carol/status/333
author: carol
harvested_at: 2026-12-01
body_repos_extracted: true
body_repos:
  - acme/hot-tool
  - stale/ignored-repo
---
Already extracted https://github.com/stale/ignored-repo and https://github.com/acme/hot-tool.
EOF

cat >"$VAULT/Clippings/_synthesis/weekly.md" <<'EOF'
---
harvested_at: 2026-12-06
---
Synthesis page mentioning https://github.com/synth/excluded-repo must be ignored.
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
  repos/acme/skills)            echo '{"full_name":"acme/skills","stars":400}'; exit 0 ;;
  repos/ghost/vanished-repo)    echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
  *)                            echo 'gh: HTTP 500 Internal Server Error' >&2; exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/gh"

out_dry="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 20 --limit 1 --dry-run 2>&1)"
rc_dry=$?
check "dry-run exits 0" "$rc_dry" "0"
check "skips already-extracted and unharvested clips, includes _done and _evidence, ignores _synthesis" \
    "$(jq -r '"\(.scanned_clips)|\(.skipped_already_extracted)|\(.skipped_unharvested)"' <<<"$out_dry")" \
    "6|1|1"
check "reports rename all-hands-ai/openhands -> openhands/openhands matched to Tech/OpenHands.md" \
    "$(jq -r '.renamed[] | select(.mentioned == "all-hands-ai/openhands") | "\(.canonical)|\(.existing_note)"' <<<"$out_dry")" \
    "openhands/openhands|Tech/OpenHands.md"
check "matches existing tool note by filename slug when note has no github source" \
    "$(jq -r '.existing[] | select(.mentioned == "org/existing-by-slug") | .existing_note' <<<"$out_dry")" \
    "Tech/existing-by-slug.md"
check "merges redirected bare github.com/old-acme/hot-tool with acme/hot-tool and preserves prior already-done author mention (3 authors/3 mentions)" \
    "$(jq -r '.missing | length' <<<"$out_dry")|$(jq -r '.missing[0].repo' <<<"$out_dry")|$(jq -r '.missing[0].mentions' <<<"$out_dry")|$(jq -r '.missing[0].distinct_authors' <<<"$out_dry")|$(jq -r '.truncated_by_limit' <<<"$out_dry")" \
    "1|acme/hot-tool|3|3|true"
check "records 404 repo in not_found and never in unresolved_slugs" \
    "$(jq -r '(.not_found | join(",")) + "|" + (.unresolved_slugs | join(","))' <<<"$out_dry")" \
    "ghost/vanished-repo|"
check "dry-run does not stamp frontmatter" "$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/x-post-1.md")" "0"

out_nores="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --limit 10 2>&1)"
check "without --resolve-redirects no clips are stamped" \
    "$(jq -r '"\(.stamped_clips)|\(.stamping_skipped_reason)"' <<<"$out_nores")|$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/x-post-1.md")" \
    "0|resolve-redirects-off|0"

out_cap="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 20 --limit 1 --stamp-limit 2 2>&1)"
rc_cap=$?
check "capped apply exits 0, stamps eligible clips up to --stamp-limit 2, defers --limit 1 truncated clips, leaves linkless untouched" \
    "$rc_cap|$(jq -r '.stamped_clips' <<<"$out_cap")|$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/x-post-1.md")|$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/_done/2026-12/x-post-2.md")|$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/no-links.md")" \
    "0|2|1|0|0"
check "updating existing body_repos_extracted: false writes no duplicate key" \
    "$(grep -c '^body_repos_extracted:' "$VAULT/Clippings/x-post-1.md")|$(grep -c '^body_repos:' "$VAULT/Clippings/x-post-1.md")|$(grep -c 'old/placeholder' "$VAULT/Clippings/x-post-1.md")" \
    "1|1|0"

cat >"$TMP/bin/gh-fail" <<'EOF'
#!/usr/bin/env bash
echo 'gh: HTTP 429 rate limit exceeded' >&2
exit 1
EOF
chmod +x "$TMP/bin/gh-fail"
out_fail="$(GH_BIN="$TMP/bin/gh-fail" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 2>&1)"
check "transient gh api failure leaves clips unstamped for retry and records unresolved_slugs" \
    "$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/_done/2026-12/x-post-2.md")|$(jq -r '.unresolved_slugs | length > 0' <<<"$out_fail")|$(jq -r '.not_found | length' <<<"$out_fail")" \
    "0|true|0"

out_sl1="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 1 2>&1)"
check "--stamp-limit 1 caps writes to 1 clip and defers the remaining clip" \
    "$(jq -r '"\(.stamped_clips)|\(.deferred_stamp_clips)"' <<<"$out_sl1")" \
    "1|1"

out_apply="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 50 2>&1)"
rc_apply=$?
check "uncapped apply exits 0" "$rc_apply" "0"
check "does not falsely match bob/dotfiles to Tech/dotfiles.md (source alice/dotfiles) or acme/skills to Notes/skills.md (non-tool note)" \
    "$(jq -r '[.missing[].repo] | (index("bob/dotfiles") != null) and (index("acme/skills") != null)' <<<"$out_apply")|$(jq -r '[.existing[].mentioned] | (index("bob/dotfiles") == null) and (index("acme/skills") == null)' <<<"$out_apply")" \
    "true|true"
check "excludes non-repo github paths, own source repo, unharvested clips, synthesis, and stale-only extracted repos" \
    "$(jq -r '[.missing[].repo, .existing[].mentioned] | map(select(. == "settings/profile" or . == "direct/own-repo" or . == "stale/ignored-repo" or . == "unharvested/later-repo" or . == "synth/excluded-repo")) | length' <<<"$out_apply")" \
    "0"
check "stamps dead-only clip so 404 repo never blocks future runs, leaves linkless and unharvested clips untouched" \
    "$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/_done/2026-12/dead-only.md")|$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/no-links.md")|$(grep -c '^body_repos_extracted: true$' "$VAULT/Clippings/unharvested.md")" \
    "1|0|0"

out_rerun="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$VAULT" --extract-body-repos --resolve-redirects --dry-run 2>&1)"
check "rerun skips all 5 stamped clips, re-queries 0 api calls, and re-proposes nothing" \
    "$(jq -r '"\(.skipped_already_extracted)|\(.api_calls_used)|\(.missing | length)|\(.not_found | length)"' <<<"$out_rerun")" \
    "5|0|0|0"

CRLF_VAULT="$TMP/vault-crlf"
mkdir -p "$CRLF_VAULT/Clippings"
CRLF_CLIP="$CRLF_VAULT/Clippings/crlf-post.md"
python3 -I - "$CRLF_CLIP" "$TMP/crlf-body.orig" <<'PY'
import sys
from pathlib import Path

front = (
    b"---\r\n"
    b"source: https://x.com/zoe/status/999\r\n"
    b"author: zoe\r\n"
    b"harvested_at: 2026-12-07\r\n"
    b"---\r\n"
)
body = (
    b"Windows line one with https://github.com/acme/hot-tool.\r\n"
    b"Windows line two with utf8 \xc3\xa9 and trailing spaces   \r\n"
)
Path(sys.argv[1]).write_bytes(front + body)
Path(sys.argv[2]).write_bytes(body)
PY

out_crlf1="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$CRLF_VAULT" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 10 2>&1)"
rc_crlf1=$?
check "CRLF clip stamps cleanly with exit 0 and no stamp errors" \
    "$rc_crlf1|$(jq -r '"\(.stamped_clips)|\(.stamp_errors | length)|\(.missing | length)|\(.missing[0].repo // "")"' <<<"$out_crlf1")" \
    "0|1|0|1|acme/hot-tool"

crlf_verify="$(python3 -I - "$CRLF_CLIP" "$TMP/crlf-body.orig" <<'PY'
import sys
from pathlib import Path

raw = Path(sys.argv[1]).read_bytes()
orig_body = Path(sys.argv[2]).read_bytes()
crlf_count = raw.count(b"\r\n")
lf_count = raw.count(b"\n")
cr_count = raw.count(b"\r")
all_crlf = crlf_count >= 6 and crlf_count == lf_count == cr_count
marker = b"\r\n---\r\n"
first = raw.find(b"---\r\n")
close = raw.find(marker, 5)
fm_ok = (
    first == 0
    and close > 0
    and b"source: https://x.com/zoe/status/999\r\n" in raw[:close + 2]
    and b"author: zoe\r\n" in raw[:close + 2]
    and b"harvested_at: 2026-12-07\r\n" in raw[:close + 2]
    and b"body_repos_extracted: true\r\n" in raw[:close + 2]
    and b"body_repos:\r\n  - acme/hot-tool\r\n" in raw[:close + 2]
)
body_ok = close > 0 and raw[close + len(marker):] == orig_body
print(f"{all_crlf}|{fm_ok}|{body_ok}")
PY
)"
check "CRLF clip keeps CRLF line endings everywhere and identical body bytes after stamp" \
    "$crlf_verify" \
    "True|True|True"

cp "$CRLF_CLIP" "$TMP/crlf-stamped.after1"
out_crlf2="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$CRLF_VAULT" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 10 2>&1)"
rc_crlf2=$?
cmp -s "$CRLF_CLIP" "$TMP/crlf-stamped.after1"
crlf_same=$?
check "second run on stamped CRLF clip changes nothing and makes 0 api calls" \
    "$rc_crlf2|$(jq -r '"\(.stamped_clips)|\(.skipped_already_extracted)|\(.api_calls_used)|\(.missing | length)|\(.stamp_errors | length)"' <<<"$out_crlf2")|$crlf_same" \
    "0|0|1|0|0|0|0"

echo "test-clip-body-repos: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
