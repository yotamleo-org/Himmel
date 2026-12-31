#!/usr/bin/env bash
# user-slug.sh — resolver for the operator's user slug.
# Exit: 0 slug printed, 2 could not resolve.
_USER_SLUG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=forge.sh
# shellcheck disable=SC1091
. "$_USER_SLUG_DIR/forge.sh"

_user_slug_slugify() {
    printf '%s' "$1" \
        | tr '[:upper:]' '[:lower:]' \
        | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' \
        | cut -c1-30 \
        | sed -E 's/-+$//'
}

user_slug() {
    if [ -n "${USER_SLUG:-}" ]; then
        printf '%s' "$USER_SLUG"
        return 0
    fi
    local forgelogin gslug
    if forgelogin=$(forge_user_slug 2>/dev/null); then
        if [ -n "$forgelogin" ] && [ "$forgelogin" != "null" ]; then
            gslug=$(_user_slug_slugify "$forgelogin")
            if [ -n "$gslug" ]; then
                printf '%s' "$gslug"
                return 0
            fi
        fi
    fi
    local gname slug
    if gname=$(git config user.name 2>/dev/null); then
        if [ -n "$gname" ]; then
            slug=$(_user_slug_slugify "$gname")
            if [ -n "$slug" ]; then
                printf '%s' "$slug"
                return 0
            fi
        fi
    fi
    return 2
}

user_slug_verify() {
    local _sev="${1:-ERR}"
    local slug
    if slug=$(user_slug); then
        local _forge_kind
        if [ -n "${USER_SLUG:-}" ]; then
            echo "user-slug: '$slug' (source: \$USER_SLUG env)" >&2
        elif _forge_kind=$(forge_detect 2>/dev/null) && [ -n "$(forge_user_slug 2>/dev/null)" ]; then
            echo "user-slug: '$slug' (source: forge username via $_forge_kind CLI)" >&2
        else
            echo "user-slug: '$slug' (source: git config user.name, slugified)" >&2
        fi
        printf '%s' "$slug"
        return 0
    fi
    printf '%s user-slug: cannot resolve USER_SLUG.\n' "$_sev" >&2
    cat >&2 <<'EOF'

Tried (in order):
  1. $USER_SLUG env var: unset or empty.
  2. Forge username (GitHub login / Bitbucket nickname): forge undetermined
     (no origin), forge CLI unavailable/unauthenticated, or no login.
  3. git config user.name: missing or empty.

Fix one of these:
  - Set USER_SLUG=<your-kebab-slug> in the shell that launches Claude
    (and persist to .env / your dotfiles).
  - Authenticate your forge CLI (`gh auth login`, or set BITBUCKET_* env) —
    the slug becomes your forge username.
  - Set a git identity: `git config --global user.name "Your Name"`
    (gets slugified to lowercase + dashes automatically).

See `.env.example` + docs/setup/new-machine.md for the recommended
shell setup.
EOF
    return 2
}
