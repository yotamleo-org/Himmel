#!/usr/bin/env bash
# Replace the pipeline-owned "## Pipeline Digest" section of <vault>/hot.md.
#
# usage: hot-digest.sh <vault-dir> <digest-body-file> [YYYY-MM-DD]
#
# hot.md has two owners. Agents own "## Active Context" and anything else
# outside the digest; the clip pipeline (/triage-clips, /archive-clips,
# /synthesize-clips) owns only the "## Pipeline Digest" section: the heading
# line through the line before the next "## " heading (or EOF). Every byte
# outside that range stays as it was, apart from the frontmatter `updated:`
# line when a date is given. A hot.md without the digest heading gets the
# section appended. No hot.md: nothing is created (exit 0).
set -uo pipefail

vault="${1:-}"; body="${2:-}"; today="${3:-}"
if [ -z "$vault" ] || [ ! -f "$body" ]; then
    echo "usage: hot-digest.sh <vault-dir> <digest-body-file> [YYYY-MM-DD]" >&2
    exit 2
fi
hot="$vault/hot.md"
[ -f "$hot" ] || exit 0

tmp="$(mktemp "$hot.digest-tmp.XXXXXX")" || exit 1
trap 'rm -f "$tmp"' EXIT

awk -v bodyfile="$body" -v today="$today" '
function emit_digest(   line) {
    print "## Pipeline Digest"
    print "<!-- pipeline-owned: replaced on every pipeline run; agent notes go in Active Context -->"
    while ((getline line < bodyfile) > 0) print line
    close(bodyfile)
}
NR == 1 && $0 == "---" { fm = 1; print; next }
fm && $0 == "---" { fm = 0; print; next }
fm && today != "" && /^updated:/ { print "updated: " today; next }
fm { print; next }
$0 == "## Pipeline Digest" && !done { emit_digest(); done = 1; skipping = 1; next }
skipping && /^## / { skipping = 0; print ""; print; next }
skipping { next }
{ print }
END {
    if (!done) {
        print ""
        emit_digest()
    }
}
' "$hot" > "$tmp" || exit 1

cmp -s "$tmp" "$hot" || cat "$tmp" > "$hot"
