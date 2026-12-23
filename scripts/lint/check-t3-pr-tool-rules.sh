#!/usr/bin/env bash
# Platform guard: any POSIX bash 3.2+.
# check-t3-pr-tool-rules.sh [<root>] — the PR-tool section of docs/internals/t3-tool-call-rules.md exists, names only live T3 PR tools, and the retired names appear nowhere else.
# Exit: 0 clean · 1 findings (file:line: text) · 2 cannot evaluate (fail-closed)

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
ROOT="${1:-$(cd "$SELF_DIR/../.." && pwd)}"

DOC="docs/internals/t3-tool-call-rules.md"
HEADING="## PR reads, watches and CI logs"
# shellcheck disable=SC2016
EXEMPT_LINE='There is no `pull_request_get`, `pull_request_checks` or `pull_request_status` tool: read a PR with `pull_request_read`, list with `pull_request_list`, or use `gh pr view` and `gh pr checks`.'
ALLOWED_SOURCE="the mcp__t3-code__* tool list of a T3 Code session on 2026-12-10"
ALLOWED=" pull_request_read pull_request_list pull_request_create pull_request_update pull_request_respond pull_request_review pull_request_merge watch_pull_request unwatch_pull_request link_pull_request link_pull_requests unlink_pull_request unlink_pull_requests ci_logs ci_rerun read_pull_request_guide write_pull_request_guides "

[ -f "$ROOT/$DOC" ] || { echo "check-t3-pr-tool-rules: no such file: $ROOT/$DOC" >&2; exit 2; }
git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "check-t3-pr-tool-rules: not a git work tree: $ROOT" >&2; exit 2; }

fail=0
finding() { printf '%s\n' "$1"; fail=1; }

start="$(grep -n -x -F -- "$HEADING" "$ROOT/$DOC" | head -n 1 | cut -d: -f1)"
end=0
if [ -z "$start" ]; then
    finding "$DOC:1: missing section heading: $HEADING"
else
    total="$(wc -l < "$ROOT/$DOC")"
    rel="$(tail -n +"$((start + 1))" "$ROOT/$DOC" | grep -n '^## ' | head -n 1 | cut -d: -f1)"
    if [ -n "$rel" ]; then end="$((start + rel - 1))"; else end="$((total + 1))"; fi
    names="$(sed -n "$((start + 1)),${end}p" "$ROOT/$DOC" | grep -v -x -F -- "$EXEMPT_LINE" \
        | sed -E 's/mcp__[a-z0-9-]+__//g' | grep -o -E '[a-z0-9_]+' \
        | grep -E 'pull_request[a-z0-9_]*[a-z0-9]$|^(unwatch_|watch_|ci_)[a-z0-9_]*[a-z0-9]$' | sort -u)"
    for n in $names; do
        case "$ALLOWED" in *" $n "*) ;; *) finding "$DOC:$start: section names $n, which is not in the live tool list ($ALLOWED_SOURCE)" ;; esac
    done
fi

hits="$(git -C "$ROOT" grep -n -I -E 'pull_request_(get|checks|status)([^a-z0-9_]|$)' -- \
    docs 'marketplace/plugins/*/skills/*' '.agents/skills/*' '.claude/skills/*' \
    'marketplace/plugins/*/agents/*' 'marketplace/plugins/*/commands/*' '.claude/agents/*' '.claude/commands/*' \
    CLAUDE.md AGENTS.md GEMINI.md 2>/dev/null)"
rc=$?
[ "$rc" -le 1 ] || { echo "check-t3-pr-tool-rules: git grep failed ($rc)" >&2; exit 2; }
exempt_used=0
if [ -n "$hits" ]; then
    while IFS= read -r h; do
        file="${h%%:*}"; rest="${h#*:}"; lineno="${rest%%:*}"; text="${rest#*:}"
        if [ "$file" = "$DOC" ] && [ "$text" = "$EXEMPT_LINE" ] && [ -n "$start" ] \
            && [ "$lineno" -gt "$start" ] && [ "$lineno" -le "$end" ] && [ "$exempt_used" -eq 0 ]; then
            exempt_used=1
            continue
        fi
        finding "$file:$lineno: retired T3 PR tool name (only the one exact sentence under \"$HEADING\" may name it): $(printf '%s' "$text" | cut -c1-160)"
    done <<EOF
$hits
EOF
fi

exit "$fail"
