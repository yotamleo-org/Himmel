#!/usr/bin/env bash
# Platform guard: Git Bash on Windows / any POSIX bash 3.2+ with jq.
#
# list-enforced-rules.sh — print the enforced-rule table: every hook the project
# hook config wires (name, event, matcher) and every pre-commit gate (id, stage).
# Read-only. A rule line tagged `[enforced: <name>]` must name a row of this table
# (scripts/lint/check-rule-tags.sh), so the table is the one list of what the
# harness enforces and the prose carries only the rules it does not.
#
# A hook "name" is the basename, without extension, of each script under scripts/
# that a hook command runs; the dispatcher and node launcher are plumbing, not rules.
# The plugin hook config (marketplace/plugins/himmel-ops/hooks/hooks.json) also runs
# plugin-local scripts as ${CLAUDE_PLUGIN_ROOT}/hooks/<name>.sh, so there a script
# under hooks/ counts too.
#
# Usage:
#   list-enforced-rules.sh [--settings <file>] [--plugin-hooks <file>] [--precommit <file>] [--names]
#     --names   print only the distinct names, one per line (the lint's input)
# Exit: 0 ok · 2 cannot evaluate (missing or malformed config; fail-closed)

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/../.." && pwd)"
SETTINGS="$REPO_ROOT/.claude/settings"".json"
PLUGIN_HOOKS="$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/hooks.json"
PRECOMMIT="$REPO_ROOT/.pre-commit-config.yaml"
NAMES_ONLY=0

while [ $# -gt 0 ]; do
    case "$1" in
        --settings)  [ $# -ge 2 ] || { echo "list-enforced-rules: --settings needs a file" >&2; exit 2; }; SETTINGS="$2"; shift 2 ;;
        --plugin-hooks) [ $# -ge 2 ] || { echo "list-enforced-rules: --plugin-hooks needs a file" >&2; exit 2; }; PLUGIN_HOOKS="$2"; shift 2 ;;
        --precommit) [ $# -ge 2 ] || { echo "list-enforced-rules: --precommit needs a file" >&2; exit 2; }; PRECOMMIT="$2"; shift 2 ;;
        --names)     NAMES_ONLY=1; shift ;;
        *) echo "usage: list-enforced-rules.sh [--settings <file>] [--plugin-hooks <file>] [--precommit <file>] [--names]" >&2; exit 2 ;;
    esac
done

[ -f "$SETTINGS" ] || { echo "list-enforced-rules: no such file: $SETTINGS" >&2; exit 2; }
[ -f "$PLUGIN_HOOKS" ] || { echo "list-enforced-rules: no such file: $PLUGIN_HOOKS" >&2; exit 2; }
[ -f "$PRECOMMIT" ] || { echo "list-enforced-rules: no such file: $PRECOMMIT" >&2; exit 2; }

hook_rows_of() {
    jq -r --arg re "$2" '
        (.hooks // {}) | to_entries[] | .key as $ev
        | .value[] | (.matcher // "*") as $m
        | .hooks[] | if .type == "command" or has("command") then .command else "" end
        | [scan($re)]
        | map(select(test("(run-node\\.sh|run-hook-with-bash\\.js)$") | not))
        | .[]
        | sub("^.*/"; "") | sub("\\.[a-z]+$"; "")
        | [., $ev, $m] | @tsv' "$1" 2>/dev/null
}
expanded="$(node "$REPO_ROOT/scripts/hooks/wire-hook-bash.mjs" --expand "$SETTINGS")" \
    || { echo "list-enforced-rules: cannot expand the chain launchers in $SETTINGS" >&2; exit 2; }
hook_rows="$(hook_rows_of <(printf '%s' "$expanded") 'scripts/[A-Za-z0-9_./-]+\.(?:sh|mjs|ts)')" \
    || { echo "list-enforced-rules: cannot parse $SETTINGS" >&2; exit 2; }
plugin_rows="$(hook_rows_of "$PLUGIN_HOOKS" '(?:scripts|hooks)/[A-Za-z0-9_./-]+\.(?:sh|mjs|ts|js)')" \
    || { echo "list-enforced-rules: cannot parse $PLUGIN_HOOKS" >&2; exit 2; }
hook_rows="$(printf '%s\n%s\n' "$hook_rows" "$plugin_rows" | awk 'NF && !seen[$0]++')"

gate_rows="$(LC_ALL=C awk '
    function flush(   n, i, parts) {
        if (id == "") return
        n = split(stages, parts, /[ ,]+/)
        for (i = 1; i <= n; i++) if (parts[i] != "") print id "\t" parts[i] "\t-"
        id = ""
    }
    /^[[:space:]]*-[[:space:]]+id:[[:space:]]*/ {
        flush(); id = $0; sub(/^[[:space:]]*-[[:space:]]+id:[[:space:]]*/, "", id); sub(/[[:space:]]+$/, "", id)
        stages = "pre-commit"; next
    }
    id != "" && /^[[:space:]]+stages:[[:space:]]*\[/ {
        s = $0; sub(/^[^[]*\[/, "", s); sub(/\].*$/, "", s); stages = s
    }
    END { flush() }' "$PRECOMMIT")" \
    || { echo "list-enforced-rules: cannot parse $PRECOMMIT" >&2; exit 2; }

rows="$(printf '%s\n%s\n' "$hook_rows" "$gate_rows" | awk 'NF')"

if [ "$NAMES_ONLY" -eq 1 ]; then
    printf '%s\n' "$rows" | cut -f1 | awk '!seen[$0]++'
    exit 0
fi

echo '| name | event | matcher |'
echo '|---|---|---|'
printf '%s\n' "$rows" | awk -F'\t' '{ printf "| %s | %s | %s |\n", $1, $2, $3 }'
