#!/usr/bin/env bash
# Tests: marketplace/plugins/obsidian-triage/tools/lib/clip_body_repos.py, marketplace/plugins/obsidian-triage/tools/ingest-clip-repos.py
# Promise: clip body GitHub repo extraction scans Clippings including _done and _evidence for harvested clips only, resolves redirects and 404s without false non-tool stem matches, ranks by distinct authors/mentions/stars/verdict preserving prior mentions, stamps under clip lock only with --resolve-redirects up to --stamp-limit, and defers truncated or transiently failed clips.
set -uo pipefail
export HARVEST_PAGE_LOOK=off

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
  repos/fixture/bad-response)   echo '{"full_name":"a/b --deep"}'; exit 0 ;;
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
    b"CRLF line one with https://github.com/acme/hot-tool.\r\n"
    b"CRLF line two with utf8 \xc3\xa9 and trailing spaces   \r\n"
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

V1="$TMP/vault-p1"
mkdir -p "$V1/Clippings"
cat >"$V1/Clippings/keyed.md" <<'EOF'
---
source: https://x.com/p1a/status/1
author: alice
harvested_at: 2026-12-01
body_repos_extracted: false
body_repos:
- old/placeholder
# a comment
- old/other
---
Check https://github.com/acme/hot-tool here.
EOF
cp "$V1/Clippings/keyed.md" "$TMP/keyed.orig"
cat >"$V1/Clippings/unindented-prior.md" <<'EOF'
---
source: https://x.com/p1b/status/2
author: bob
harvested_at: 2026-12-02
body_repos_extracted: true
body_repos:

- acme/hot-tool
---
Already extracted.
EOF
out_p1="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$V1" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 10 2>&1)"
rc_p1=$?
cmp -s "$V1/Clippings/keyed.md" "$TMP/keyed.orig"
p1_same=$?
check "a clip that already has a body_repos key stays byte for byte and is reported in stamp_errors" \
    "$rc_p1|$p1_same|$(jq -r '"\(.stamped_clips)|\(.stamp_errors | length)"' <<<"$out_p1")" \
    "4|0|0|1"
check "stamped clip with unindented body_repos list after empty line still counts as mention and author" \
    "$(jq -r '"\(.missing[0].mentions)|\(.missing[0].distinct_authors)"' <<<"$out_p1")" \
    "2|2"

V2="$TMP/vault-p2"
mkdir -p "$V2/Clippings"
cat >"$V2/Clippings/sl0.md" <<'EOF'
---
source: https://x.com/p2/status/1
author: alice
harvested_at: 2026-12-01
---
Check https://github.com/acme/hot-tool here.
EOF
cp "$V2/Clippings/sl0.md" "$TMP/sl0.orig"
out_p2="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$V2" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 0 2>&1)"
rc_p2=$?
cmp -s "$V2/Clippings/sl0.md" "$TMP/sl0.orig"
p2_same=$?
check "--stamp-limit 0 stamps nothing and leaves clip byte-identical" \
    "$rc_p2|$(jq -r '"\(.stamped_clips)|\(.deferred_stamp_clips)"' <<<"$out_p2")|$p2_same" \
    "0|0|1|0"

V3="$TMP/vault-p3"
mkdir -p "$V3/Clippings"
python3 -I - "$V3/Clippings/h-null.md" <<'PY'
import sys
from pathlib import Path

Path(sys.argv[1]).write_bytes(
    b"---\r\n"
    b"source: https://x.com/p3/status/1\r\n"
    b"author: alice\r\n"
    b"harvested_at: null # later\r\n"
    b"---\r\n"
    b"Check https://github.com/acme/hot-tool here.\r\n"
)
PY
cat >"$V3/Clippings/h-empty.md" <<'EOF'
---
source: https://x.com/p3/status/2
author: bob
harvested_at: ""
---
Check https://github.com/acme/hot-tool here.
EOF
cat >"$V3/Clippings/h-comment.md" <<'EOF'
---
source: https://x.com/p3/status/3
author: carol
harvested_at: # later
---
Check https://github.com/acme/hot-tool here.
EOF
out_p3="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$V3" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 10 2>&1)"
rc_p3=$?
check "harvested_at null, empty quotes, and comment-only are skipped as unharvested and not stamped" \
    "$rc_p3|$(jq -r '"\(.scanned_clips)|\(.skipped_unharvested)|\(.stamped_clips)"' <<<"$out_p3")|$(grep -c '^body_repos_extracted: true' "$V3/Clippings/h-null.md")|$(grep -c '^body_repos_extracted: true' "$V3/Clippings/h-empty.md")|$(grep -c '^body_repos_extracted: true' "$V3/Clippings/h-comment.md")" \
    "0|0|3|0|0|0|0"

V4="$TMP/vault-p4"
mkdir -p "$V4/Clippings"
cat >"$V4/Clippings/stamped-unharvested.md" <<'EOF'
---
source: https://x.com/p4a/status/1
author: alice
body_repos_extracted: true
body_repos:
  - acme/hot-tool
---
Stamped without harvested_at.
EOF
cat >"$V4/Clippings/harvested-live.md" <<'EOF'
---
source: https://x.com/p4b/status/2
author: bob
harvested_at: 2026-12-01
---
Check https://github.com/acme/hot-tool here.
EOF
out_p4="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$V4" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --dry-run 2>&1)"
rc_p4=$?
check "stamped clip without harvested_at counts in skipped_unharvested and adds no mention or author" \
    "$rc_p4|$(jq -r '"\(.skipped_unharvested)|\(.skipped_already_extracted)|\(.missing[0].mentions)|\(.missing[0].distinct_authors)"' <<<"$out_p4")" \
    "0|1|0|1|1"

V5="$TMP/vault-p5"
mkdir -p "$V5/Clippings" "$V5/Tech"
cat >"$V5/Tech/OldName.md" <<'EOF'
---
source: https://github.com/old/name
---
# OldName
EOF
cat >"$V5/Tech/GoneRepo.md" <<'EOF'
---
source: https://github.com/gone/noted
---
# GoneRepo
EOF
cat >"$V5/Clippings/rename-both.md" <<'EOF'
---
source: https://x.com/p5/status/1
author: alice
harvested_at: 2026-12-01
---
Check https://github.com/old/name and https://github.com/newer/name and https://github.com/gone/noted here.
EOF
cat >"$TMP/bin/gh-p5" <<'EOF'
#!/usr/bin/env bash
case "$2" in
  repos/old/name)   echo '{"full_name":"newer/name","stars":500}'; exit 0 ;;
  repos/newer/name) echo '{"full_name":"newer/name","stars":500}'; exit 0 ;;
  repos/gone/noted) echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
  *)                echo 'gh: HTTP 500 Internal Server Error' >&2; exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/gh-p5"
out_p5="$(GH_BIN="$TMP/bin/gh-p5" python3 -I "$TOOL" "$V5" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --dry-run 2>&1)"
rc_p5=$?
check "noted repo resolves rename so old and new share existing bucket, and 404 for noted repo stays existing" \
    "$rc_p5|$(jq -r '(.missing | length | tostring) + "|" + (.not_found | length | tostring) + "|" + ([.existing | sort_by(.mentioned)[] | "\(.mentioned)->\(.canonical):\(.existing_note)"] | join(","))' <<<"$out_p5")" \
    "0|0|0|gone/noted->gone/noted:Tech/GoneRepo.md,newer/name->newer/name:Tech/OldName.md,old/name->newer/name:Tech/OldName.md"

V6="$TMP/vault-p6"
mkdir -p "$V6/Clippings"
cat >"$V6/Clippings/proxy-err.md" <<'EOF'
---
source: https://x.com/p6/status/1
author: alice
harvested_at: 2026-12-01
---
Check https://github.com/acme/proxy-wait here.
EOF
cat >"$TMP/bin/gh-proxy" <<'EOF'
#!/usr/bin/env bash
echo 'proxy host not found' >&2
exit 1
EOF
chmod +x "$TMP/bin/gh-proxy"
out_p6="$(GH_BIN="$TMP/bin/gh-proxy" python3 -I "$TOOL" "$V6" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 10 2>&1)"
rc_p6=$?
check "proxy host not found is unresolved error, not not_found, and leaves clip unstamped" \
    "$rc_p6|$(jq -r '(.unresolved_slugs | join(",")) + "|" + (.not_found | join(",")) + "|" + (.stamped_clips | tostring)' <<<"$out_p6")|$(grep -c '^body_repos_extracted: true' "$V6/Clippings/proxy-err.md")" \
    "0|acme/proxy-wait||0|0"

V7="$TMP/vault-p7"
mkdir -p "$V7/Clippings"
cat >"$V7/Clippings/md-emphasis.md" <<'EOF'
---
source: https://x.com/p7/status/1
author: alice
harvested_at: 2026-12-01
---
Try **github.com/acme/tool** and _github.com/acme/other_ and github.com/acme/keep_ today.
EOF
out_p7="$(python3 -I "$TOOL" "$V7" --extract-body-repos --limit 10 --dry-run 2>&1)"
rc_p7=$?
check "bare github.com links after * and _ are extracted and only _-prefixed trailing _ is stripped" \
    "$rc_p7|$(jq -r '[.missing[].repo] | sort | join(",")' <<<"$out_p7")" \
    "0|acme/keep_,acme/other,acme/tool"

V8="$TMP/vault-p8"
mkdir -p "$V8/Clippings"
cat >"$V8/Clippings/clip-a.md" <<'EOF'
---
source: https://x.com/p8a/status/1
author: alice
harvested_at: 2026-12-01
---
Check https://github.com/a/one here.
EOF
cat >"$V8/Clippings/clip-z.md" <<'EOF'
---
source: https://x.com/p8z/status/2
author: bob
harvested_at: 2026-12-02
---
Check https://github.com/z/two here.
EOF
cat >"$V8/Clippings/prior-z.md" <<'EOF'
---
source: https://x.com/p8p/status/3
author: carol
harvested_at: 2026-12-01
body_repos_extracted: true
body_repos:
  - z/two
---
Earlier mention of z/two.
EOF
cat >"$TMP/bin/gh-p8" <<'EOF'
#!/usr/bin/env bash
case "$2" in
  repos/a/one) echo '{"full_name":"a/one","stars":10}'; exit 0 ;;
  repos/z/two) echo '{"full_name":"z/two","stars":10}'; exit 0 ;;
  *)           echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/gh-p8"
out_p8="$(GH_BIN="$TMP/bin/gh-p8" python3 -I "$TOOL" "$V8" --extract-body-repos --resolve-redirects --api-budget 1 --limit 1 --stamp-limit 10 2>&1)"
rc_p8=$?
check "lookup order counts prior mentions so --api-budget 1 --limit 1 stamps z/two on the first run" \
    "$rc_p8|$(jq -r '"\(.stamped_clips)|\(.missing[0].repo // "")|\(.unresolved_slugs | join(","))"' <<<"$out_p8")|$(grep -c '^body_repos_extracted: true' "$V8/Clippings/clip-z.md")|$(grep -c '^body_repos_extracted: true' "$V8/Clippings/clip-a.md")" \
    "0|1|z/two|a/one|1|0"

V9="$TMP/vault-p9"
mkdir -p "$V9/Clippings"
cat >"$V9/Clippings/race.md" <<'EOF'
---
source: https://x.com/p9/status/1
author: alice
harvested_at: 2026-12-01
---
Check https://github.com/acme/hot-tool here.
EOF
cat >"$TMP/bin/gh-mutate" <<'EOF'
#!/usr/bin/env bash
printf 'concurrent edit\n' >>"$MUTATE_TARGET"
echo '{"full_name":"acme/hot-tool","stars":1200}'
exit 0
EOF
chmod +x "$TMP/bin/gh-mutate"
out_p9="$(MUTATE_TARGET="$V9/Clippings/race.md" GH_BIN="$TMP/bin/gh-mutate" python3 -I "$TOOL" "$V9" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 10 2>&1)"
rc_p9=$?
check "clip edited during run is not stamped, keeps added line, records one stamp_error, and exits 4" \
    "$rc_p9|$(jq -r '"\(.stamped_clips)|\(.stamp_errors | length)"' <<<"$out_p9")|$(grep -c '^body_repos_extracted: true' "$V9/Clippings/race.md")|$(grep -c '^concurrent edit$' "$V9/Clippings/race.md")" \
    "4|0|1|0|1"

one_clip() {
    mkdir -p "$(dirname "$1")"
    printf -- '---\nsource: https://x.com/q/status/1\nauthor: q\nharvested_at: 2026-12-01\n---\nSee https://github.com/%s now.\n' "$2" >"$1"
}
stamped() { grep -c '^body_repos_extracted: true$' "$1"; }
mark() { GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$1" --extract-body-repos --resolve-redirects 2>/dev/null; }

L="$TMP/vault-list"
one_clip "$L/Clippings/a.md" acme/hot-tool
mkdir "$L/.harvest-body-repos.jsonl"
mark "$L" >/dev/null
rc_l1=$?
l_before="$(stamped "$L/Clippings/a.md")"
rmdir "$L/.harvest-body-repos.jsonl"
mark "$L" >/dev/null
check "the list is in the vault before a clip is marked, and no clip is marked when it cannot be written" \
    "$([ "$rc_l1" -ne 0 ] && echo stopped)|$l_before|$(jq -r '[.[].repo] | join(",")' "$L/.harvest-body-repos.jsonl")|$(stamped "$L/Clippings/a.md")" \
    "stopped|0|acme/hot-tool|1"

S="$TMP/vault-link"
mkdir -p "$S/Clippings"
one_clip "$S/Elsewhere/target.md" acme/hot-tool
cp "$S/Elsewhere/target.md" "$TMP/target.orig"
ln -s ../Elsewhere/target.md "$S/Clippings/linked.md"
mark "$S" >/dev/null
check "a linked clip is skipped: the link stays a link and its target is unchanged" \
    "$([ -L "$S/Clippings/linked.md" ] && echo link)|$(cmp -s "$S/Elsewhere/target.md" "$TMP/target.orig" && echo same)" \
    "link|same"

N="$TMP/vault-long"
long="$N/Clippings/$(printf 'a%.0s' {1..247}).md"
one_clip "$long" acme/hot-tool
mark "$N" >/dev/null
check "a clip with a 250 byte name is marked" "$?|$(stamped "$long")" "0|1"

H="$TMP/vault-host"
one_clip "$H/Clippings/a.md" acme/hot-tool
cat >"$TMP/bin/gh-host" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *"--hostname github.com"*) echo '{"full_name":"acme/hot-tool","stars":1}' ;;
  *) echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/gh-host"
out_h="$(GH_BIN="$TMP/bin/gh-host" python3 -I "$TOOL" "$H" --extract-body-repos --resolve-redirects --dry-run 2>&1)"
check "lookups name github.com, whatever host gh defaults to" \
    "$(jq -r '"\([.missing[].repo] | join(","))|\(.not_found | length)"' <<<"$out_h")" \
    "acme/hot-tool|0"

C="$TMP/vault-comment"
one_clip "$C/Clippings/a.md" acme/hot-tool
mkdir -p "$C/Tech"
printf -- '---\nsource: https://github.com/acme/hot-tool # upstream\n---\n' >"$C/Tech/note.md"
out_c="$(GH_BIN="$TMP/bin/gh" python3 -I "$TOOL" "$C" --extract-body-repos --dry-run 2>&1)"
check "a comment after a note's source address does not hide the note" \
    "$(jq -r '"\(.missing | length)|\(.existing[0].existing_note)"' <<<"$out_c")" \
    "0|Tech/note.md"

B="$TMP/ingest"
mkdir -p "$B/.obsidian" "$B/Tech"
batch() {
    GH_BIN="$TMP/bin/gh" python3 -IB "$HERE/../tools/ingest-clip-repos.py" "$B" "$@"
}
check "no saved harvest is an empty batch" \
    "$(batch | jq -c '[.lookups,.urls]')" '[0,[]]'
cat >"$B/.harvest-body-repos.jsonl" <<'EOF'
[{"repo":"org/existing-by-slug"},{"repo":"old-acme/hot-tool"},{"repo":"solo/one-mention"}]
[{"repo":"ACME/hot-tool"},{"repo":"acme/skills"}]
EOF
touch "$B/Tech/existing-by-slug.md"
check "zero budget performs no lookups" \
    "$(batch --api-budget 0 | jq -c '[.lookups,.urls]')" '[0,[]]'
check "one lookup selects the first missing project under its canonical name" \
    "$(batch --api-budget 1 | jq -c '[.lookups,.urls]')" '[1,["https://github.com/acme/hot-tool"]]'
check "the batch deduplicates redirects and repeated extractions in rank order" \
    "$(batch | jq -r '.urls | join(",")')" \
    'https://github.com/acme/hot-tool,https://github.com/solo/one-mention,https://github.com/acme/skills'
check "preview does not create notes or dismissals" \
    "$(find "$B" -type f | wc -l | tr -d '[:space:]')" '2'
printf -- '---\nsource: https://github.com/acme/hot-tool\n---\n' >"$B/Tech/new.md"
batch --dismiss Solo/One-Mention
check "a rerun skips the new note and a dismissed target" \
    "$(batch | jq -r '.urls | join(",")')" 'https://github.com/acme/skills'
batch --dismiss acme/hot-tool
mv "$B/Tech/new.md" "$TMP/previous-ingest.md"
check "a saved alias cannot bring back a dismissed canonical target" \
    "$(batch | jq -r '.urls | join(",")')" 'https://github.com/acme/skills'
printf '%s\n' '[{"repo":"../bad"},{"repo":"a/b --deep"},{"repo":"ghost/vanished-repo"},{"repo":"fixture/bad-response"},{"repo":"acme/skills"}]' >"$B/.harvest-body-repos.jsonl"
check "invalid paths never reach the resolver and invalid replies stop selection" \
    "$(batch | jq -c '[.lookups,.urls,.not_found,.unresolved]')" \
    '[2,[],["ghost/vanished-repo"],["fixture/bad-response"]]'
B="$TMP/next-batch"
mkdir -p "$B/.obsidian"
one_clip "$B/Clippings/a.md" acme/skills
mark "$B" >/dev/null
check "the saved harvest feeds the ingest command" \
    "$(batch | jq -c .urls)" '["https://github.com/acme/skills"]'
printf '%s\n' '[{"repo":"org/existing-by-slug"},{"repo":"acme/hot-tool"},{"repo":"bob/dotfiles"},{"repo":"solo/one-mention"}]' >>"$B/.harvest-body-repos.jsonl"
check "a larger lookup budget still sends only one batch" \
    "$(batch --api-budget 100 | jq -c '[.lookups, (.urls | length)]')" '[4,4]'
ln -s "$TMP/target.orig" "$B/.harvest-body-repos.dismissed"
batch --dismiss acme/skills 2>/dev/null
check "a linked dismissal file cannot be appended to" "$?" "2"
check "the command passes one reference to the ingest skill" \
    "$(grep -Fc 'skill: "obsidian-triage:luna-ingest", args: "<url> --vault \"<vault>\" --limit 1"' "$HERE/../commands/ingest-clip-repos.md")" "1"

echo "test-clip-body-repos: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
