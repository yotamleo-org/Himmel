#!/usr/bin/env bash
# user-slug.sh — source it and call `user_slug` for the operator slug used in handover buckets, registry entries and scratch dirs.
# Order: $USER_SLUG, then `git config user.name` slugified (kebab, lowercase, 30 chars), else rc=2 pointing at .env.example. Pure, no side effects.
# `user_slug_verify [severity]` prints slug + source to stderr (rc=0) or a diagnostic labelled by severity (rc=2); setup.sh uses it via check-user-slug.sh.

user_slug() {
    if [ -n "${USER_SLUG:-}" ]; then
        printf '%s' "$USER_SLUG"
        return 0
    fi
    local gname
    if gname=$(git config user.name 2>/dev/null); then
        if [ -n "$gname" ]; then
            local slug
            slug=$(printf '%s' "$gname" \
                | tr '[:upper:]' '[:lower:]' \
                | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' \
                | cut -c1-30 \
                | sed -E 's/-+$//')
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
        if [ -n "${USER_SLUG:-}" ]; then
            echo "user-slug: '$slug' (source: \$USER_SLUG env)" >&2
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
  2. git config user.name: missing or empty.

Fix one of these:
  - Set USER_SLUG=<your-kebab-slug> in the shell that launches Claude
    (and persist to .env / your dotfiles).
  - Set a git identity: `git config --global user.name "Your Name"`
    (gets slugified to lowercase + dashes automatically).

See .env.example for the recommended shell setup.
EOF
    return 2
}
