#!/usr/bin/env bash
# scripts/cr/pr-check-env.sh - resolve /pr-check's CR_* / HIMMEL_DOC_FRESHNESS
# flags for the orchestrating session.
# Exit: 0 resolved, 2 bad variable name or a refused anchor hand-off.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HIMMEL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

anchor="${HIMMEL_REPO:-}"
if [ -z "$anchor" ]; then
    echo "pr-check-env: HIMMEL_REPO is unset or empty - refusing to let this copy ($SCRIPT_DIR) decide; adopt/setup wires it into settings.json env, or export it non-empty in the launching shell, then re-run" >&2
    exit 2
fi
if ! [ "$HIMMEL_ROOT" -ef "$anchor" ]; then
    if [ ! -f "$anchor/scripts/cr/pr-check-env.sh" ]; then
        echo "pr-check-env: entered through a non-anchor copy ($SCRIPT_DIR) and the anchor carries no scripts/cr/pr-check-env.sh ($anchor) - refusing to let this copy decide; fix HIMMEL_REPO, then re-run" >&2
        exit 2
    fi
    if [ -n "${PR_CHECK_ENV_HANDED_OFF:-}" ]; then
        echo "pr-check-env: already handed off once and still not the anchor's copy ($SCRIPT_DIR vs $anchor) - refusing rather than hand off in a loop" >&2
        exit 2
    fi
    export PR_CHECK_ENV_HANDED_OFF=1
    echo "pr-check-env: entered through a non-anchor copy ($SCRIPT_DIR) - handing off to the anchor's copy ($anchor/scripts/cr/pr-check-env.sh)" >&2
    exec bash "$anchor/scripts/cr/pr-check-env.sh" "$@"
fi

usage() {
    cat <<'EOF'
Usage: pr-check-env.sh [VAR ...]

Resolves /pr-check's CR_* / HIMMEL_DOC_FRESHNESS flags via load-dotenv.sh,
pinned to the primary checkout's .env. Prints one
"pr-check-env: NAME=value" line per requested variable, in order. No args =
the runbook's default set (CR_PROFILE CR_CLAUDE_AGENTS CR_REQUIRE_CROSS_MODEL
HIMMEL_DOC_FRESHNESS). A value already in the environment wins over .env.
With CR_REQUIRE_CROSS_MODEL a CR_REQUIRE_CROSS_MODEL_NORMALISED=<0|1> line follows.
Exit: 0 resolved (also when unset), 2 bad variable name or a refused anchor hand-off.
EOF
}

if [ $# -gt 0 ] && { [ "$1" = "-h" ] || [ "$1" = "--help" ]; }; then
    usage
    exit 0
fi

VARS=("$@")
if [ "${#VARS[@]}" -eq 0 ]; then
    VARS=(CR_PROFILE CR_CLAUDE_AGENTS CR_REQUIRE_CROSS_MODEL HIMMEL_DOC_FRESHNESS)
fi

for v in "${VARS[@]}"; do
    case "$v" in
        CR_PROFILE|CR_CLAUDE_AGENTS|CR_REQUIRE_CROSS_MODEL|CR_FLOOR_FALLBACK|CR_SINGLE_FAMILY|CR_IMPL_FAMILY_SINCE|HIMMEL_DOC_FRESHNESS) : ;;
        *) echo "pr-check-env: variable is not in the policy allowlist" >&2; exit 2 ;;
    esac
    case "$v" in
        [A-Za-z_]*) : ;;
        *) echo "pr-check-env: not a plausible env var name: '$v'" >&2; exit 2 ;;
    esac
    case "$v" in
        *[!A-Za-z0-9_]*) echo "pr-check-env: not a plausible env var name: '$v'" >&2; exit 2 ;;
        *) : ;;
    esac
done

# shellcheck source=../lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/load-dotenv.sh"
DOTENV_VARS=()
POLICY_VARS=()
for v in "${VARS[@]}"; do
    case "$v" in
        CR_SINGLE_FAMILY) : ;;
        CR_IMPL_FAMILY_SINCE) POLICY_VARS[${#POLICY_VARS[@]}]="$v" ;;
        *) DOTENV_VARS[${#DOTENV_VARS[@]}]="$v" ;;
    esac
done
[ "${#DOTENV_VARS[@]}" -eq 0 ] || load_dotenv --root "$(_load_dotenv_primary_for "$HIMMEL_ROOT")" "${DOTENV_VARS[@]}" || echo "pr-check-env: load_dotenv failed; its values stay unset" >&2
[ "${#POLICY_VARS[@]}" -eq 0 ] || load_policy --root "$(_load_dotenv_primary_for "$HIMMEL_ROOT")" "${POLICY_VARS[@]}" || echo "pr-check-env: the policy config is unreadable; its values stay unset" >&2
sf_line=$(bash "$SCRIPT_DIR/single-family.sh") || sf_line="mode=none family=none"
sf_mode="${sf_line#mode=}"; sf_mode="${sf_mode%% *}"; sf_family="${sf_line##*family=}"

_pce_unset_text() {
    case "$1" in
        CR_CLAUDE_AGENTS) printf '%s' '<unset: inline adjudication, no Claude reviewer agents>' ;;
        *) printf '%s' '' ;;
    esac
}

for v in "${VARS[@]}"; do
    val="${!v:-}"
    if [ "$v" = "CR_SINGLE_FAMILY" ]; then
        val=""
        [ "$sf_mode" != declared ] || val="$sf_family"
    fi
    if [ -z "$val" ]; then
        val="$(_pce_unset_text "$v")"
    fi
    echo "pr-check-env: $v=$val"

    if [ "$v" = "CR_SINGLE_FAMILY" ]; then
        echo "pr-check-env: CR_SINGLE_FAMILY_MODE=$sf_mode"
    fi

    if [ "$v" = "CR_REQUIRE_CROSS_MODEL" ]; then
        norm="$(printf '%s' "${CR_REQUIRE_CROSS_MODEL:-}" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        case "$norm" in
            1|true|on|yes) normalised=1 ;;
            *) normalised=0 ;;
        esac
        echo "pr-check-env: CR_REQUIRE_CROSS_MODEL_NORMALISED=$normalised"
    fi
done

exit 0
