#!/usr/bin/env bash
# Validate the root instruction files in the staged index (Himmel only).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh"; } 2>/dev/null; then
    echo "→ agents-md-fresh: cannot source guardrails/lib.sh — fail-closed" >&2; exit 2
fi
rc=0; is_himmel_dev_repo || rc=$?
[ "$rc" -eq 2 ] && { echo "→ agents-md-fresh: cannot resolve repo root — fail-closed" >&2; exit 2; }
[ "$rc" -eq 1 ] && exit 0   # not a himmel-dev checkout → no-op (mirrors doc-guard)

staged=$(git diff --cached --name-only -- ':(top,literal)AGENTS.md' ':(top,literal)CLAUDE.md' ':(top,literal)GEMINI.md' ':(top,literal).agents/rules/himmel-lane.md') || exit 2
[ -n "$staged" ] || exit 0

for file in AGENTS.md CLAUDE.md GEMINI.md; do
    bytes=$(git cat-file -s ":$file") || { echo "Stage the repository's $file." >&2; exit 1; }
    [ "$bytes" -gt 0 ] || { echo "$file is empty in the index." >&2; exit 1; }
    if [ "$file" = AGENTS.md ] && [ "$bytes" -ge 5800 ] && [ "${AGENTS_MD_OK:-0}" != 1 ]; then
        echo "AGENTS.md is $bytes bytes. Keep the root instructions under 5800 bytes." >&2
        exit 1
    fi
    if [ "$file" = GEMINI.md ] && [ "$bytes" -ge 2048 ]; then
        echo "Keep the staged GEMINI.md under 2048 bytes." >&2
        exit 1
    fi
done
START='<!-- shared-rules:start -->'
END='<!-- shared-rules:end -->'
rule_lines() {
    git show ":$1" | awk -v s="$START" -v e="$END" -v want="$2" -v file="$1" '
        $0 == s { starts++; inside = 1; next }
        $0 == e { ends++; if (!inside) bad = 1; inside = 0; next }
        !inside && /^##? / { graph = (file == "CLAUDE.md" &&$0 == "## graphify") }
        (want == "shared" && inside) || (want == "own" && !inside && !graph) { print }
        END { if (starts != 1 || ends != 1 || inside || bad) exit 3 }
    '
}
claude_block=''
for file in CLAUDE.md AGENTS.md; do
    block=$(rule_lines "$file" shared) || { echo "$file needs one '$START' line and one '$END' line after it." >&2; exit 1; }
    [ -n "$block" ] || { echo "The shared rules in $file are empty." >&2; exit 1; }
    if [ "$file" = CLAUDE.md ]; then claude_block=$block; limit=850; else limit=1600; fi
    if [ "$block" != "$claude_block" ]; then
        echo "The shared rules differ. Make the block in CLAUDE.md and AGENTS.md one text. First difference:" >&2
        diff <(printf '%s\n' "$claude_block") <(printf '%s\n' "$block") | awk '/^[<>]/ { print; exit }' >&2
        exit 1
    fi
    own=$(rule_lines "$file" own | wc -c)
    if [ "$own" -ge "$limit" ]; then
        echo "$file has $((own)) bytes outside the shared block (limit $limit). A rule for every program goes inside it." >&2
        exit 1
    fi
done
if word=$(grep -Eo "\`Agent\`|\`fork\`|/pr-check|himmel-ops:|invoke_subagent|thought_level" <<< "$claude_block"); then
    echo "The shared rules name something only one program has: ${word%%$'\n'*}. Move it outside the block." >&2
    exit 1
fi

gemini_text=$(git show :GEMINI.md) || exit 2
grep -Fq "In standalone Gemini CLI, read the repository’s root \`AGENTS.md\` before starting" <<< "$gemini_text" || { echo "GEMINI.md must send the reader to AGENTS.md." >&2; exit 1; }
if grep -Eq '(^|[[:space:]])@[^[:space:]]+' <<< "$gemini_text"; then
    echo "Keep GEMINI.md additive. Remove the context import before staging." >&2
    exit 1
fi
old_lane=$(git ls-files -- ':(top,literal).agents/rules/himmel-lane.md') || exit 2
if [ -n "$old_lane" ]; then
    echo "Keep the Gemini project rules in GEMINI.md only. Remove the retired lane rule." >&2
    exit 1
fi
