#!/usr/bin/env bash
set -u
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../../.." && pwd)"
agent="$here/../agents/comment-review.md"
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: [$2]!=[$3]"; fi; }

SICKO_BLOB=5dd65ad35a4c5bc5c9eeaa8545d3ec73b8f2387c
NOCOMMENTS_BLOB=2ed6b726db340ed9abf6bf755789cdca2f4f5615

[ -f "$agent" ] || { bad "agents/comment-review.md exists"; echo "$fails failed"; exit 1; }

front="$(awk 'NR == 1 && $0 == "---" { f = 1; next } f && $0 == "---" { exit } f { print }' "$agent")"
body="$(awk 'NR == 1 && $0 == "---" { f = 1; next } f && $0 == "---" { f = 0; next } !f { print }' "$agent")"

check "tools are exactly Read, WebFetch, WebSearch" "$(printf '%s\n' "$front" | sed -n 's/^tools: *//p')" "Read, WebFetch, WebSearch"
check "model is haiku" "$(printf '%s\n' "$front" | sed -n 's/^model: *//p')" "haiku"
check "effort is medium" "$(printf '%s\n' "$front" | sed -n 's/^effort: *//p')" "medium"
case "$body" in *"Keep working until everything asked for is done; stop to ask only when you cannot go on."*) ok "the body carries the keep-working paragraph" ;; *) bad "the body must carry the keep-working paragraph" ;; esac
check "name is comment-review" "$(printf '%s\n' "$front" | sed -n 's/^name: *//p')" "comment-review"

case "$body" in *"report-only rule overrides"*) ok "the body names the report-only override" ;; *) bad "the body must name the report-only override" ;; esac
case "$body" in *".claude/agents/comment-sicko.md"*) ok "the body points at the charter the dispatch names" ;; *) bad "the body must name the charter path" ;; esac
case "$body" in *"COMMENT-REVIEW <n>"*) ok "the body ends with the COMMENT-REVIEW line" ;; *) bad "the body must define the COMMENT-REVIEW last line" ;; esac
case "$body" in *"[comment-sicko-N]"*) ok "the body defines the finding line" ;; *) bad "the body must define the [comment-sicko-N] line" ;; esac

check "comment-sicko.md is byte-identical to its vendored blob" "$(git hash-object "$root/.claude/agents/comment-sicko.md")" "$SICKO_BLOB"
check "no-comments/SKILL.md is byte-identical to its vendored blob" "$(git hash-object "$root/.claude/skills/no-comments/SKILL.md")" "$NOCOMMENTS_BLOB"

if [ "$fails" -eq 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
