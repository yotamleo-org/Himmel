# Fixture root for suites whose fixtures must sit outside every temp path.
# SOURCED, not a suite (no test- prefix). The FIXTURE RULE
# (test-block-write-into-main-checkout.sh) roots fixtures under the real home
# because is_temp_or_devnull exempts the real temp roots. $HOME is not
# always that home: home-canary.sh points it at a mktemp -d sandbox, and every
# DENY row then allows for the wrong reason. So a temp-shaped $HOME, or one under
# the passwd home's himmel_tmp, falls back to that passwd home, which no HOME override changes.
#   fixture_root  -> prints a non-temp-shaped directory, or fails (rc 1)
# shellcheck shell=bash
# sourced-lib

# Same roots as is_temp_or_devnull, matched case-insensitively as it is.
_fixture_root_temp_shaped() {
    case "$(printf '%s/' "$1" | tr '[:upper:]' '[:lower:]')" in
        /|/tmp/*|/var/tmp/*|/private/tmp/*|/private/var/tmp/*|/var/folders/*|/private/var/folders/*|*appdata/local/temp/*) return 0 ;;
        *) return 1 ;;
    esac
}

_fixture_root_disk_tmp() {
    [ -n "$2" ] || return 1
    case "$1/" in "${2%/}"/himmel_tmp/*) return 0 ;; esac
    return 1
}

fixture_root() {
    local root="${HOME:-}" user pw=""
    user="$(id -un 2>/dev/null)" || user=""  # swallow-ok: empty user reaches the fail-closed abort below
    [ -n "$user" ] && pw="$(getent passwd "$user" 2>/dev/null | cut -d: -f6)"  # swallow-ok: empty root falls through to the abort
    [ -z "$pw" ] && [ -n "$user" ] && pw="$(dscl . -read "/Users/$user" NFSHomeDirectory 2>/dev/null | sed 's/^NFSHomeDirectory: //')"  # swallow-ok: empty root falls through to the abort
    if [ -z "$root" ] || _fixture_root_temp_shaped "$root" || _fixture_root_disk_tmp "$root" "$pw"; then
        root="$pw"
    fi
    if [ -z "$root" ] || [ ! -d "$root" ] || _fixture_root_temp_shaped "$root"; then
        echo "FIXTURE ROOT: no non-temp home for fixtures (HOME=${HOME:-}) — aborting rather than run vacuous rows" >&2
        return 1
    fi
    printf '%s\n' "$root"
}
