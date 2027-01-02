#!/usr/bin/env bash
# remove-retired-plugin.sh — remove the retired plugins nobody has switched on, and offer to remove the other plugins himmel once installed and no longer ships.
# Usage: bash remove-retired-plugin.sh [--advisory-only | --obsidian-only]
set -uo pipefail
# shellcheck source=scripts/lib/settings-write.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/settings-write.sh" || exit 1

ADVISORY_ONLY=0
[ "${1:-}" = "--advisory-only" ] && ADVISORY_ONLY=1

CLAUDE_BIN="${HIMMEL_UPDATE_CLAUDE_BIN:-claude}"
SETTINGS="${CLAUDE_USER_SETTINGS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json}"

ID_BOUND='[^A-Za-z0-9_@.-]'
bounded_match() {
    grep -Eq "(^|$ID_BOUND)$1($ID_BOUND|\$)" <<< "$2"
}

detect() {
    local out list_rc=0
    SPEC_PRESENT=0
    MARKET_PRESENT=0
    SPEC_UNKNOWN=0
    if [ -z "$MARKETPLACE" ]; then
        "$CLAUDE_BIN" plugin list --json 2>/dev/null \
            | jq -e --arg s "$SPEC" 'any(.[]; .id == $s and .scope == "user")' >/dev/null 2>&1
        return
    fi
    if command -v "$CLAUDE_BIN" >/dev/null 2>&1; then
        out="$("$CLAUDE_BIN" plugin list 2>/dev/null)" || list_rc=$?
        if [ "$list_rc" -ne 0 ]; then
            SPEC_UNKNOWN=1
        else
            bounded_match "$SPEC" "$out" && SPEC_PRESENT=1
        fi
        out="$("$CLAUDE_BIN" plugin marketplace list 2>/dev/null || true)"
        bounded_match "$MARKETPLACE" "$out" && MARKET_PRESENT=1
    fi
    if command -v jq >/dev/null 2>&1 && [ -f "$SETTINGS" ]; then
        jq -e --arg s "$SPEC" '(.enabledPlugins // {}) | has($s)' "$SETTINGS" >/dev/null 2>&1 \
            && SPEC_PRESENT=1
        jq -e --arg m "$MARKETPLACE" '(.extraKnownMarketplaces // {}) | has($m)' "$SETTINGS" >/dev/null 2>&1 \
            && MARKET_PRESENT=1
    fi
    [ "$SPEC_PRESENT" = 1 ] || [ "$MARKET_PRESENT" = 1 ]
}

interactive=0
if [ "${HIMMEL_RETIRED_PLUGIN_ASSUME_TTY:-}" = 1 ]; then
    interactive=1
elif [ -t 0 ] && [ -t 1 ]; then
    interactive=1
fi

offer() {
    SPEC="$1" MARKETPLACE="$2"
    detect || return 0

    echo ""
    echo "==> retired plugin still installed"
    echo "    $SPEC is installed but is no longer part of himmel;"
    if [ -n "$MARKETPLACE" ]; then
        echo "    himmel recommends removing it."
    else
        echo "    it gets no updates. You can keep it.$3"
    fi

    if [ "$ADVISORY_ONLY" -eq 1 ] || [ "$interactive" -eq 0 ]; then
        echo "    non-interactive: nothing was removed. To remove it yourself:"
        if [ -n "$MARKETPLACE" ]; then
            echo "      claude plugin uninstall $SPEC"
            echo "      claude plugin marketplace remove $MARKETPLACE"
        else
            echo "      claude plugin uninstall --scope user --keep-data $SPEC"
        fi
        return 0
    fi

    local ans='' choice='[Y/n]'
    [ -n "$MARKETPLACE" ] || choice='[y/N]'
    printf '    Remove now? %s ' "$choice"
    if ! IFS= read -r ans; then
        echo ""
        echo "    kept — no answer was read (EOF); nothing was removed."
        return 0
    fi
    [ -n "$ans" ] || [ -z "$MARKETPLACE" ] || ans=y
    case "$ans" in
        [Yy] | [Yy][Ee][Ss]) ;;
        *)
            echo "    kept — $SPEC left installed (answer was not y/yes)."
            return 0
            ;;
    esac

    if ! command -v "$CLAUDE_BIN" >/dev/null 2>&1; then
        echo "    warn: claude CLI not on PATH — nothing removed." >&2
        return 0
    fi

    if [ "$SPEC_UNKNOWN" = 1 ]; then
        echo "    'claude plugin list' failed, so whether $SPEC is installed is UNKNOWN." >&2
        echo "    Refusing to remove the marketplace on a guess — that would orphan the" >&2
        echo "    plugin if it is in fact installed. Fix the CLI, then re-run." >&2
        return 0
    fi
    if [ -z "$MARKETPLACE" ]; then
        "$CLAUDE_BIN" plugin uninstall --scope user --keep-data "$SPEC" </dev/null \
            || echo "    warn: 'claude plugin uninstall $SPEC' failed (non-fatal)." >&2
        return 0
    fi
    local uninstall_ok=1
    if [ "$SPEC_PRESENT" = 1 ]; then
        "$CLAUDE_BIN" plugin uninstall "$SPEC" \
            || { uninstall_ok=0; echo "    warn: 'claude plugin uninstall $SPEC' failed (non-fatal)." >&2; }
    fi
    if [ "$uninstall_ok" = 0 ]; then
        echo "    skipping the marketplace removal: $SPEC is still installed, and removing" >&2
        echo "    its marketplace now would orphan it. Fix the uninstall, then re-run." >&2
        return 0
    fi
    if [ "$MARKET_PRESENT" = 1 ]; then
        "$CLAUDE_BIN" plugin marketplace remove "$MARKETPLACE" \
            || echo "    warn: 'claude plugin marketplace remove $MARKETPLACE' failed (non-fatal)." >&2
    fi
    return 0
}

drop_settings_key() {
    local file="$SETTINGS" to
    while [ -L "$file" ]; do
        to="$(readlink "$file")" || return 1
        case "$to" in /*) file="$to" ;; *) file="$(dirname "$file")/$to" ;; esac
    done
    jq --arg s "$1" 'del(.enabledPlugins[$s])' "$file" | atomic_settings_write "$file"
}

remove_own() {
    local spec="$1" list installed=0 state="${XDG_STATE_HOME:-}"
    has_key() { jq -e --arg s "$spec" '(.enabledPlugins // {}) | has($s)' "$SETTINGS" >/dev/null 2>&1; }

    if list="$("$CLAUDE_BIN" plugin list --json 2>/dev/null)"; then
        ! jq -e --arg s "$spec" 'any(.[]; .id == $s and .scope == "user")' <<< "$list" >/dev/null 2>&1 || installed=1
    elif jq -e --arg s "$spec" 'any(.plugins[$s][]?; .scope == "user")' "${SETTINGS%/*}/plugins/installed_plugins.json" >/dev/null 2>&1; then
        installed=1
    fi
    [ "$installed" = 1 ] || has_key || return 0

    echo ""
    echo "==> retired plugin: $spec is no longer part of himmel, and nothing uses it"
    if [ "$ADVISORY_ONLY" -eq 1 ]; then
        echo "    the next 'himmel update' removes it. To remove it yourself: claude plugin uninstall --scope user --keep-data $spec"
        return 0
    fi
    if [ "$installed" = 1 ] && ! "$CLAUDE_BIN" plugin uninstall --scope user --keep-data "$spec" </dev/null >/dev/null 2>&1; then
        echo "    warn: 'claude plugin uninstall --scope user --keep-data $spec' failed (non-fatal); the next update tries again." >&2
        return 0
    fi
    if [ -f "$SETTINGS" ] && ! jq -e . "$SETTINGS" >/dev/null 2>&1; then
        echo "    warn: $SETTINGS cannot be read as JSON; it is left as it is." >&2
    elif has_key && ! drop_settings_key "$spec"; then
        echo "    warn: the $spec row in $SETTINGS could not be taken out (non-fatal)." >&2
        return 0
    fi
    echo "    removed."
    case "$state" in /*) ;; *) state="$HOME/.local/state" ;; esac
    [ "$spec" != himmel-bus@himmel ] || [ ! -d "$state/himmel/bus" ] || echo "    its message log stays in $state/himmel/bus"
    return 0
}

remove_unless_on() {
    if "$CLAUDE_BIN" plugin list --json 2>/dev/null \
            | jq -e --arg s "$1" 'any(.[]; .id == $s and .scope == "user" and .enabled == true)' >/dev/null 2>&1 \
        || jq -e --arg s "$1" '.enabledPlugins[$s] == true' "$SETTINGS" >/dev/null 2>&1; then
        offer "$1" '' ''
    else
        remove_own "$1"
    fi
}

remove_own himmel-bus@himmel
for spec in popular-web-designs design-md hermes-artifact-design; do
    remove_unless_on "$spec@himmel"
done
[ "${1:-}" = "--obsidian-only" ] || offer caveman@caveman caveman
obsidian=' Your Obsidian app and your vaults stay as they are.'
offer claude-obsidian@himmel '' "$obsidian"
offer obsidian-second-brain@himmel '' "$obsidian"
exit 0
