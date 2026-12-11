# shellcheck shell=bash
# runtime-preflight.sh — the ONE place himmel states its runtime policy, and the
# check every supported production/test entry point runs before it commits to a
# long or unattended piece of work (RAM program P1-5).

_runtime_preflight_dir() {
    cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd
}

_runtime_preflight_major() {
    printf '%s' "$1" \
        | sed -n 's/^[[:space:]]*[vV]\{0,1\}\([0-9][0-9]*\)\(\.[0-9][0-9]*\)\{0,2\}[[:space:]]*$/\1/p'
}

_runtime_preflight_nvmrc() {
    printf '%s' "${RUNTIME_PREFLIGHT_NVMRC:-$(_runtime_preflight_dir)/../../.nvmrc}"
}

runtime_preflight_pin() {
    local nvmrc
    nvmrc="$(_runtime_preflight_nvmrc)"
    [ -f "$nvmrc" ] || return 0
    _runtime_preflight_major "$(sed -n '1p' "$nvmrc" | tr -d '\r')"
}

runtime_preflight_scan() {
    local drift=0 pin cur cur_major node_bin bun_ver

    node_bin="$(command -v node 2>/dev/null || true)"
    pin="$(runtime_preflight_pin)"
    if [ -z "$node_bin" ]; then
        echo "RUNTIME-DRIFT node-missing"
        drift=1
    elif [ -z "$pin" ] && [ -f "$(_runtime_preflight_nvmrc)" ]; then
        echo "RUNTIME-DRIFT pin-unreadable $(_runtime_preflight_nvmrc)"
        drift=1
    elif [ -n "$pin" ]; then
        cur="$("$node_bin" --version 2>/dev/null | tr -d '\r')"
        cur_major="$(_runtime_preflight_major "$cur")"
        if [ -z "$cur_major" ]; then
            echo "RUNTIME-DRIFT node-unreadable ${cur:-<no output>}"
            drift=1
        elif [ "$cur_major" != "$pin" ]; then
            echo "RUNTIME-DRIFT node-major $cur $pin"
            drift=1
            if ! command -v nvm >/dev/null 2>&1 && ! command -v volta >/dev/null 2>&1 \
                && ! command -v fnm >/dev/null 2>&1 && [ ! -d "${NVM_DIR:-${HOME:-}/.nvm}" ]; then
                echo "RUNTIME-GUIDANCE nvm-absent"
            fi
        fi
    fi

    # shellcheck source=preflight-adopter.sh
    # shellcheck disable=SC1091
    . "$(_runtime_preflight_dir)/preflight-adopter.sh" 2>/dev/null || true
    if ! declare -F preflight_check_npm_invocable >/dev/null 2>&1; then
        echo "RUNTIME-DRIFT npm-uncheckable $(_runtime_preflight_dir)/preflight-adopter.sh"
        drift=1
    elif ! preflight_check_npm_invocable 2>/dev/null; then
        echo "RUNTIME-DRIFT npm-missing"
        drift=1
    fi

    if command -v bun >/dev/null 2>&1; then
        bun_ver="$( { bun --revision 2>/dev/null || bun --version 2>/dev/null; } | head -1 | tr -d '\r')"
        case "$bun_ver" in
            *canary*|*CANARY*) echo "RUNTIME-DRIFT bun-canary $bun_ver"; drift=1 ;;
            *)
                if [ -z "$(_runtime_preflight_major "${bun_ver%%+*}")" ]; then
                    echo "RUNTIME-DRIFT bun-unreadable ${bun_ver:-<no output>}"
                    drift=1
                fi ;;
        esac
    fi

    [ "$drift" -eq 0 ]
}

runtime_preflight() {
    local label="${1:-himmel}" mode findings
    mode="${HIMMEL_RUNTIME_PREFLIGHT:-advisory}"
    [ "$mode" = "0" ] && return 0

    findings="$(runtime_preflight_scan)" && return 0

    {
        printf '\n'
        printf '=== runtime preflight: %s ===\n' "$label"
        printf '%s\n' "$findings" | while IFS=' ' read -r _kind _what _rest; do
            case "$_what" in
                node-major)    printf '  node %s is running, .nvmrc pins %s — hooks, the Jira CLI and the lane suites all run UNPINNED here\n' "${_rest%% *}" "${_rest##* }" ;;
                node-missing)  printf '  no node on PATH — every node-backed hook and CLI in this repo is inert\n' ;;
                node-unreadable) printf '  node is on PATH but node --version answered %s — nothing can be compared to the pin\n' "$_rest" ;;
                pin-unreadable) printf '  %s does not name a numeric major, so the node rule cannot be enforced — aliases like lts/iron are not resolvable here; write the major\n' "$_rest" ;;
                npm-missing)   printf '  node is present but npm is not — lockfile/audit gates and dist builds cannot run\n' ;;
                npm-uncheckable) printf '  the npm rule could not be evaluated: %s is missing or unreadable\n' "$_rest" ;;
                bun-canary)    printf '  bun %s is a canary build — not reproducible, and not what any lockfile was validated against\n' "$_rest" ;;
                bun-unreadable) printf '  bun answered %s — not a version this policy can confirm as a release build\n' "$_rest" ;;
                nvm-absent)    printf '  no nvm/volta/fnm on this box — install one to align in place, or bump the pin after a suite pass\n' ;;
                *)             printf '  %s %s %s\n' "$_kind" "$_what" "$_rest" ;;
            esac
        done
        printf '  fix the runtime, or set HIMMEL_RUNTIME_PREFLIGHT=0 to silence this.\n'
        if [ "$mode" = "strict" ]; then
            printf '  HIMMEL_RUNTIME_PREFLIGHT=strict — REFUSING to run %s on a drifted runtime.\n' "$label"
        fi
        printf '\n'
    } >&2

    [ "$mode" = "strict" ] && return 1
    return 0
}

if [ "${BASH_SOURCE[0]:-}" = "${0:-}" ]; then
    runtime_preflight "${1:-manual}"
    exit $?
fi
