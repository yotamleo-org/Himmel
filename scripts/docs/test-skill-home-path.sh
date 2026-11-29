#!/usr/bin/env bash
# selector: tree-scan
# Platform guard (posix-bash): pure POSIX bash 3.2+ plus git/grep/awk/sed.
#
# Tripwire for one literal: a skill or command file naming the author's home
# checkout path. It does not parse shell, so other spellings are out of reach
# by design. A hit passes only when its trimmed line text equals a row of
# skill-home-path-allow.tsv for the same path.
#
# Usage: bash scripts/docs/test-skill-home-path.sh
# Exit:  0 = no unallowed hit, 1 = at least one FAIL line.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
ALLOW="scripts/docs/skill-home-path-allow.tsv"
LITERAL='Documents/github/himmel'
MINERVA="marketplace/plugins/himmel-ops/skills/minerva/SKILL.md"
FLOOR=150

under_vendored() {
    local d
    d="$(dirname "$1")"
    while [ "$d" != "." ] && [ "$d" != "/" ]; do
        [ -f "$d/VENDORED.md" ] && return 0
        d="$(dirname "$d")"
    done
    return 1
}

allowed() {
    awk -F'\t' -v p="$1" -v t="$2" '$1 == p && $2 == t { f = 1 } END { exit !f }' "$ALLOW"
}

scanned=0
seen_minerva=0
fails=0
files="$(git ls-files -- '*/skills/*.md' '*/commands/*.md' 'skills/*.md' 'commands/*.md')"
while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
        */fixtures/* | archive/* | */archive/*) continue ;;
    esac
    under_vendored "$f" && continue
    scanned=$((scanned + 1))
    [ "$f" = "$MINERVA" ] && seen_minerva=1
    while IFS= read -r hit; do
        [ -n "$hit" ] || continue
        n="${hit%%:*}"
        text="$(printf '%s' "${hit#*:}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        if ! allowed "$f" "$text"; then
            echo "FAIL $f:$n: $text"
            fails=$((fails + 1))
        fi
    done < <(grep -n -i -F -- "$LITERAL" "$f")
done <<EOF
$files
EOF

echo "scanned=$scanned"
if [ "$scanned" -lt "$FLOOR" ]; then
    echo "FAIL scanned $scanned files, under the floor of $FLOOR" >&2
    fails=$((fails + 1))
fi
if [ "$seen_minerva" -ne 1 ]; then
    echo "FAIL $MINERVA was not scanned" >&2
    fails=$((fails + 1))
fi

if [ "$fails" -gt 0 ]; then
    exit 1
fi
echo ok
