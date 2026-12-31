#!/usr/bin/env bash
# Platform guard: Git Bash on Windows / any POSIX bash 3.2+.
# check-rule-tags.sh — every rule line of the always-loaded prose says whether the harness enforces it.
# Exit: 0 clean, 1 findings, 2 usage or cannot evaluate.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
check-rule-tags.sh - every top-level bullet of the rule pages must end with
[enforced: <name>] or [prose]. <name> is a row of
scripts/lint/list-enforced-rules.sh --names.

Usage: check-rule-tags.sh [--staged] [--enforced-list <file>] [<file>...]
  --staged                pass at once when files are staged but none of them can
                          change the result
  --enforced-list <file>  read the allowed names from <file>, one per line
  no files                CLAUDE.md, docs/handover/worker-preface.md,
                          docs/handover/worker-preface-native.md and
                          docs/handover/chief-template.md
Code fences and the "## graphify" section are skipped.
Exit: 0 clean; 1 findings (file:line: text); 2 usage error or cannot evaluate.
EOF
        exit 0 ;;
esac

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/../.." && pwd)"
LIST=""
FILES=()
STAGED=0

while [ $# -gt 0 ]; do
    case "$1" in
        --enforced-list) [ $# -ge 2 ] || { echo "check-rule-tags: --enforced-list needs a file" >&2; exit 2; }; LIST="$2"; shift 2 ;;
        --staged) STAGED=1; shift ;;
        -*) echo "usage: check-rule-tags.sh [--staged] [--enforced-list <file>] [<file>...]" >&2; exit 2 ;;
        *) FILES+=("$1"); shift ;;
    esac
done

if [ "$STAGED" = 1 ] \
    && _staged_names=$(git -c core.quotePath=false diff --cached --name-only --no-renames) \
    && [ -n "$_staged_names" ] && ! grep -Eq '^"|^(CLAUDE\.md$|docs/handover/(worker-preface(-native)?|chief-template)\.md$|\.claude/settings\.json$|marketplace/plugins/himmel-ops/hooks/hooks\.json$|\.pre-commit-config\.yaml$|scripts/lint/(check-rule-tags|list-enforced-rules)\.sh$)' <<< "$_staged_names"; then
    exit 0
fi

if [ "${#FILES[@]}" -eq 0 ]; then
    FILES=("$REPO_ROOT/CLAUDE.md" "$REPO_ROOT/docs/handover/worker-preface.md" "$REPO_ROOT/docs/handover/worker-preface-native.md" "$REPO_ROOT/docs/handover/chief-template.md")
fi
for f in "${FILES[@]}"; do
    [ -f "$f" ] || { echo "check-rule-tags: no such file: $f" >&2; exit 2; }
done

names="$(mktemp "${TMPDIR:-/tmp}/rule-tags-names.XXXXXX")" || { echo "check-rule-tags: mktemp failed" >&2; exit 2; }
trap 'rm -f "$names"' EXIT
if [ -n "$LIST" ]; then
    [ -f "$LIST" ] || { echo "check-rule-tags: no such file: $LIST" >&2; exit 2; }
    cp "$LIST" "$names"
else
    bash "$SELF_DIR/list-enforced-rules.sh" --names > "$names" || { echo "check-rule-tags: cannot generate the enforced list" >&2; exit 2; }
fi

fail=0
for f in "${FILES[@]}"; do
    out="$(LC_ALL=C awk -v file="$f" -v namesfile="$names" '
        BEGIN { while ((getline n < namesfile) > 0) known[n] = 1 }
        function check() {
            if (start == 0) return
            if (last !~ /\[(prose|enforced:[^]]*)\][[:space:]]*$/) {
                printf "%s:%d: rule line has no [enforced: <name>] or [prose] tag: %s\n", file, start, first; bad = 1
            }
            start = 0
        }
        function tokens(line,   rest, tag, body, n, parts, i, name, pos, len) {
            rest = line
            while (match(rest, /\[enforced:[^]]*\]/)) {
                pos = RSTART; len = RLENGTH
                tag = substr(rest, pos, len); body = tag
                sub(/^\[enforced:[[:space:]]*/, "", body); sub(/[[:space:]]*\]$/, "", body)
                if (body == "") { printf "%s:%d: empty [enforced: ] tag\n", file, NR; bad = 1 }
                n = split(body, parts, ",")
                for (i = 1; i <= n; i++) {
                    name = parts[i]; sub(/^[[:space:]]+/, "", name); sub(/[[:space:]]+$/, "", name)
                    if (name == "") { printf "%s:%d: empty name in %s\n", file, NR, tag; bad = 1 }
                    else if (!(name in known)) { printf "%s:%d: [enforced: %s] is not a row of the enforced-rule table\n", file, NR, name; bad = 1 }
                }
                rest = substr(rest, pos + len)
            }
        }
        /^```/ { check(); fence = !fence; next }
        fence { next }
        /^#+[[:space:]]/ {
            check()
            skip = ($0 ~ /^[[:space:]]*## graphify[[:space:]]*$/) ? 1 : (skip && $0 !~ /^## /) ? skip : 0
            next
        }
        skip { next }
        { tokens($0) }
        /^[[:space:]]*$/ { check(); next }
        /^[-*][[:space:]]/ { check(); start = NR; first = substr($0, 1, 70); last = $0; next }
        start { last = $0 }
        END { check(); exit bad }
    ' "$f")" || fail=1
    [ -z "$out" ] || printf '%s\n' "$out"
done

exit "$fail"
