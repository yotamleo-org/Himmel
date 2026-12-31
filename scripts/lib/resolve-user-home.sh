#!/usr/bin/env bash
# resolve-user-home.sh — cross-platform user-home and default-vault resolution.
resolve_user_home() {
    printf '%s' "${HOME:-/tmp}"
}

default_vault() {
    local v="${LUNA_VAULT_PATH:-}" lib
    lib="$(dirname "${BASH_SOURCE[0]}")/load-dotenv.sh"
    if [ -z "$v" ] && [ -f "$lib" ]; then
        # shellcheck source=load-dotenv.sh
        v=$(. "$lib" && load_dotenv --no-env LUNA_VAULT_PATH && printf '%s' "${LUNA_VAULT_PATH:-}") || v=""
    fi
    if [ -n "$v" ]; then
        printf '%s' "$v"
        return
    fi
    printf '%s/Documents/luna' "$(resolve_user_home)"
}
