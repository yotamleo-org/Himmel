#!/usr/bin/env bash
# migrate-plugin-to-himmel.sh — switch installed plugins from an external marketplace to @himmel and remove unused external marketplaces.
set -euo pipefail

usage() {
    cat <<'EOF'
migrate-plugin-to-himmel.sh — switch a plugin's install source from an external
marketplace to himmel's SHA-pinned @himmel entry and remove the source
marketplace (kept when jq and the registry show other plugins still use it; if
either is missing, removal is still attempted).

WARNING: Run operator-present in a fresh session (not inside an agent session
editing plugins). With --apply, mutates settings.json via `claude plugin`
(uninstall/install/marketplace remove) and backs up + prunes orphaned
project-scope records in installed_plugins.json. Default is dry-run (prints
commands, changes nothing).

Usage:
  migrate-plugin-to-himmel.sh [--apply] [--target <name>] <name@market> ...

Options:
  --apply          Run the uninstall, install, prune, and marketplace-remove steps
                   (default: dry-run)
  --target <name>  Destination marketplace name (default: himmel)
  -h, --help       Show this help and exit 0

Config preservation:
  `claude plugin install <name>@<target>` re-creates the enabledPlugins entry;
  plugin-specific state (vault paths, .env, etc.) is not touched by this script.
  Existing projects use scoped uninstall when supported; orphaned project-scope
  records are pruned after a timestamped backup.

Environment:
  HIMMEL_INSTALLED_PLUGINS_JSON  Registry path (default:
                                 $HOME/.claude/plugins/installed_plugins.json)

Exit codes:
  0  ok or dry-run (failed uninstalls, project-scope installs, and marketplace
     removals are logged and ignored, so apply can still exit 0 and print
     "migration applied")
  1  claude CLI missing, missing --target value, concurrent registry edit, or a
     prune step failed
  2  usage error (missing/invalid spec, unknown flag) or prim.sh missing
  other  a user-scope install failed: the claude CLI's own exit code
EOF
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
esac

# shellcheck source=../lib/prim.sh
. "$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/prim.sh" || { echo "migrate-plugin-to-himmel: cannot load scripts/lib/prim.sh" >&2; exit 2; }

TARGET="himmel"
APPLY=0
SPECS=()
INSTALLED_JSON="${HIMMEL_INSTALLED_PLUGINS_JSON:-$HOME/.claude/plugins/installed_plugins.json}"
REGISTRY_BACKUP=""

while [ $# -gt 0 ]; do
    case "$1" in
        --apply)  APPLY=1; shift ;;
        --target) TARGET="${2:?--target needs a value}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "ERROR: unknown flag: $1" >&2; exit 2 ;;
        *)  SPECS+=("$1"); shift ;;
    esac
done

[ "${#SPECS[@]}" -gt 0 ] || { echo "ERROR: no <name@market> specs given (see --help)" >&2; exit 2; }
command -v claude >/dev/null 2>&1 || { echo "ERROR: claude CLI required on PATH" >&2; exit 1; }

run() {
    if [ "$APPLY" -eq 1 ]; then
        echo "RUN: $*"
        "$@"
    else
        echo "DRY: $*"
    fi
}

SOURCES=()
for spec in "${SPECS[@]}"; do
    case "$spec" in
        *@*) ;;
        *) echo "ERROR: spec must be name@market: '$spec'" >&2; exit 2 ;;
    esac
    name="${spec%@*}"
    src="${spec#*@}"
    if [ "$src" = "$TARGET" ]; then
        echo "skip: $spec is already @$TARGET"
        continue
    fi
    echo "──── migrate $name: @$src → @$TARGET ────"
    if command -v jq >/dev/null 2>&1 && [ -f "$INSTALLED_JSON" ]; then
        project_paths=$(jq -r --arg spec "$spec" \
            '.plugins[$spec][]? | select(.scope == "project") | .projectPath // empty' \
            "$INSTALLED_JSON" | tr -d '\r')
        while IFS= read -r project_path; do
            [ -z "$project_path" ] && continue
            if [ ! -e "$project_path" ]; then
                a=$project_path
                while [ "$a" != / ] && [ "${a%/}" != "$a" ]; do a=${a%/}; done
                while [ ! -e "$a" ] && [ "$a" != / ] && [ "$a" != . ]; do
                    [ -L "$a" ] && break
                    a=$(dirname "$a")
                done
                if [ ! -r "$a" ] || [ ! -x "$a" ] || { [ -L "$a" ] && [ ! -d "$a" ]; }; then
                    echo "keep: $spec project-scope record kept — cannot verify $project_path (ancestor $a not accessible)"
                    continue
                fi
                if [ "$APPLY" -eq 0 ]; then
                    echo "DRY: drop orphaned project-scope record $spec (projectPath gone: $project_path)"
                    continue
                fi
                if [ -z "$REGISTRY_BACKUP" ]; then
                    REGISTRY_BACKUP=$(mktemp "$INSTALLED_JSON.bak-$(date +%Y%m%d-%H%M%S).XXXXXX")
                    cp -p "$INSTALLED_JSON" "$REGISTRY_BACKUP"
                fi
                registry_sum=$(cksum < "$INSTALLED_JSON")
                if registry_new=$(jq --arg spec "$spec" --arg path "$project_path" '
                    .plugins[$spec] |= map(select(.scope != "project" or .projectPath != $path))
                    | if .plugins[$spec] == [] then del(.plugins[$spec]) else . end
                ' "$INSTALLED_JSON"); then
                    if [ "$(cksum < "$INSTALLED_JSON")" != "$registry_sum" ]; then
                        echo "ERROR: $INSTALLED_JSON changed during prune (concurrent write); aborting so it is not overwritten. Registry left as the other writer wrote it; backup kept at $REGISTRY_BACKUP" >&2
                        exit 1
                    fi
                    printf '%s\n' "$registry_new" | atomic_write "$INSTALLED_JSON"
                else
                    exit 1
                fi
                echo "RUN: drop orphaned project-scope record $spec (projectPath gone: $project_path)"
            else
                uninstall_help=$(claude plugin uninstall --help 2>/dev/null | tr -d '\r' || true)
                if grep -Eq -- '(^|[[:space:],])--scope([[:space:]=,]|$)' <<< "$uninstall_help"; then
                    (cd "$project_path" &&
                        if run claude plugin install "$name@$TARGET" --scope project; then
                            run claude plugin uninstall "$spec" --scope project
                        else
                            echo "keep: $spec still installed at project scope in $project_path — project install failed"
                        fi) \
                        || echo "  (project uninstall non-zero in $project_path; continuing)"
                else
                    echo "keep: $spec still installed at project scope in $project_path — uninstall it from that project"
                fi
            fi
        done <<EOF_PROJECTS
$project_paths
EOF_PROJECTS
    fi
    run claude plugin uninstall "$name@$src" || echo "  (uninstall non-zero — not installed from @$src? continuing)"
    run claude plugin install "$name@$TARGET"
    SOURCES+=("$src")
done

if [ "${#SOURCES[@]}" -gt 0 ]; then
    echo "──── orphaned-marketplace cleanup ────"
    UNIQ=$(printf '%s\n' "${SOURCES[@]}" | sort -u)
    while IFS= read -r src; do
        [ -z "$src" ] && continue
        if [ "$APPLY" -eq 1 ] && command -v jq >/dev/null 2>&1 && [ -f "$INSTALLED_JSON" ]; then
            specs_now=$(jq -r '.plugins | keys[]' "$INSTALLED_JSON" 2>/dev/null | tr -d '\r' || true)
            remaining=0
            while IFS= read -r s; do
                [ -z "$s" ] && continue
                [ "${s##*@}" = "$src" ] && remaining=$((remaining + 1))
            done <<EOF2
$specs_now
EOF2
            if [ "$remaining" -gt 0 ]; then
                echo "  keep: marketplace '$src' still serves $remaining installed plugin(s)."
                continue
            fi
        fi
        run claude plugin marketplace remove "$src" || echo "  (marketplace remove non-zero — already gone? continuing)"
    done <<EOF
$UNIQ
EOF
fi

echo ""
if [ "$APPLY" -eq 1 ]; then
    echo "==> migration applied. RESTART the session to load the @$TARGET copies."
else
    echo "==> dry-run only. Re-run with --apply to execute (operator-present)."
fi
