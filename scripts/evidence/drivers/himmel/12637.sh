#!/usr/bin/env bash
# evidence: the /pr-check step-0 precheck fence spells its path list once, stays under 4096 bytes and parses with guard-pr-check-literal's tokenizer.
# not-shown: the fence's output against a branch diff (test-pr-check-pair.sh row xii) and the full PreToolUse hook chain (test-documented-commands.sh row F08)
# not-shown: the Codex skill copy of the fence, the suite pins and macOS
set -u

SRC="scripts/cr/pr-check-ref/10-step0.md"
TOK="scripts/hooks/lib/shell-tokenize.sh"
fence="$(awk '/^[[:space:]]*if mb=\$\(git merge-base HEAD/ { g = 1 } g { sub(/^   /, ""); print } g && /^[[:space:]]*fi[[:space:]]*$/ { exit }' "$SRC")"
if [ "$(printf '%s\n' "$fence" | tail -n 1)" != "fi" ]; then
    echo "EVIDENCE-CLAIM fails: no step-0 precheck fence closed by fi in $SRC"
    exit 1
fi

bad=""
lists=$(($(printf '%s\n' "$fence" | grep -o -F 'origin/main:scripts/lib/review-paths.tsv' | wc -l)))
bytes=$(($(printf '%s\n' "$fence" | wc -c)))
echo "1. $SRC, step-0 precheck fence"
echo "   path list spelled $lists time(s) (want 1)"
echo "   fence size $bytes bytes (want under 4096; the tokenizer refuses over 8192)"
[ "$lists" -eq 1 ] || bad="$bad path-list-repeated"
[ "$bytes" -lt 4096 ] || bad="$bad over-4096-bytes"

echo "2. $TOK, st_tokenize on that fence"
# shellcheck source=/dev/null
. "$TOK"
if st_tokenize "$fence"; then
    echo "   parsed: $ST_N words, $ST_NSEG segments"
else
    echo "   refused to parse"
    bad="$bad tokenizer-refused"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
