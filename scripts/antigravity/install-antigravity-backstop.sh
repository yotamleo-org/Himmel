#!/usr/bin/env bash
# Test seam HIMMEL_PRIMARY_ROOT (the checkout whose hook adapter goes into hooks.json),
# registered in scripts/chokepoints.json: on the anchor checkout a value that differs from the Claude
# session's launch environment exits 96 (scripts/lib/chokepoint-seam-guard.sh).
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "install-antigravity-backstop.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/antigravity/install-antigravity-backstop.sh || exit 96

DRY_RUN=0
GLOBAL=0
ENABLE=0
DISABLE=0
HOMES=()
usage() {
    printf 'usage: install-antigravity-backstop.sh [--check|--dry-run] [--home <dir>]... [--global | --enable-global | --disable-global]\n'
    printf '  --home <dir>      wire <dir>/config/hooks.json (a Himmel profile home); always allowed\n'
    printf '  --global          this run only: also wire ~/.gemini and every provider home\n'
    printf '  --enable-global   record the opt-in marker, then wire the global scope; later plain runs keep it wired\n'
    printf '  --disable-global  drop the marker and remove only the Himmel entry from ~/.gemini and every non-profile provider home (registry profile homes stay wired)\n'
    printf 'with none of the global flags, no marker and no Himmel entry in ~/.gemini, a plain run writes nothing global;\n'
    printf 'it refreshes the registry profile homes that exist. A computer or provider home that already has the entry keeps it refreshed\n'
}
while [ $# -gt 0 ]; do
    case "$1" in
        --check|--dry-run) DRY_RUN=1 ;;
        --global) GLOBAL=1 ;;
        --enable-global) ENABLE=1; GLOBAL=1 ;;
        --disable-global) DISABLE=1 ;;
        --home)
            [ $# -ge 2 ] && [ -n "$2" ] && [ "${2#-}" = "$2" ] || { printf 'install-antigravity-backstop: --home needs a directory\n' >&2; exit 2; }
            HOMES+=("$2")
            shift
            ;;
        -h|--help) usage; exit 0 ;;
        *)
            printf 'install-antigravity-backstop: unknown argument: %s\n' "$1" >&2
            exit 2
            ;;
    esac
    shift
done
if [ "$DISABLE" -eq 1 ] && { [ "$GLOBAL" -eq 1 ] || [ "${#HOMES[@]}" -gt 0 ]; }; then
    printf 'install-antigravity-backstop: --disable-global takes no other scope flag\n' >&2
    exit 2
fi

command -v jq >/dev/null 2>&1 || { printf 'install-antigravity-backstop: jq required\n' >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/prim.sh" || { printf 'install-antigravity-backstop: cannot load prim.sh\n' >&2; exit 1; }

resolve_primary_root() {
    local common="" root=""
    if [ -n "${HIMMEL_PRIMARY_ROOT:-}" ] && [ -d "${HIMMEL_PRIMARY_ROOT}" ]; then
        (cd -P "$HIMMEL_PRIMARY_ROOT" && pwd -P)
        return 0
    fi
    if command -v git >/dev/null 2>&1; then
        if common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && [ -n "$common" ] && [ -d "$common" ]; then
            root="$(dirname "$common")"
            if [ -f "$root/scripts/hooks/antigravity-hook-adapter.sh" ]; then
                printf '%s' "$root"
                return 0
            fi
        fi
    fi
    (cd -P "$SCRIPT_DIR/../.." && pwd -P)
}

PRIMARY_ROOT="$(resolve_primary_root)"
ADAPTER="$PRIMARY_ROOT/scripts/hooks/antigravity-hook-adapter.sh"
[ -f "$ADAPTER" ] || { printf 'install-antigravity-backstop: adapter missing at %s\n' "$ADAPTER" >&2; exit 1; }

case "$ADAPTER" in
    *"'"*|*$'\n'*)
        printf 'install-antigravity-backstop: unsafe adapter path: %s\n' "$ADAPTER" >&2
        exit 1
        ;;
esac

SPEC_JSON="$(jq -n --arg a "$ADAPTER" '{
    "himmel-antigravity-backstop": {
        "SessionStart": [
            {"type": "command", "command": ("exec bash \u0027" + $a + "\u0027 --event SessionStart"), "timeout": 60}
        ],
        "PreToolUse": [
            {
                "matcher": "*",
                "hooks": [
                    {"type": "command", "command": ("exec bash \u0027" + $a + "\u0027 --event PreToolUse"), "timeout": 60}
                ]
            }
        ],
        "PostToolUse": [
            {
                "matcher": "*",
                "hooks": [
                    {"type": "command", "command": ("exec bash \u0027" + $a + "\u0027 --event PostToolUse"), "timeout": 30}
                ]
            }
        ],
        "Stop": [
            {"type": "command", "command": ("exec bash \u0027" + $a + "\u0027 --event Stop"), "timeout": 15}
        ]
    }
}')"

install_target() {
    local target="$1"
    local dir parent
    dir="$(dirname "$target")"
    parent="$(dirname "$dir")"

    if [ -L "$target" ] || [ -L "$dir" ] || [ -L "$parent" ]; then
        printf 'install-antigravity-backstop: refusing symlink target or ancestor at %s\n' "$target" >&2
        return 1
    fi

    local merged=""
    if [ -f "$target" ]; then
        if ! jq -e 'type == "object"' "$target" >/dev/null 2>&1; then
            printf 'install-antigravity-backstop: malformed JSON object in %s\n' "$target" >&2
            return 1
        fi
        merged="$(jq -S --argjson spec "$SPEC_JSON" '. * $spec' "$target")"
        local current
        current="$(jq -S '.' "$target")"
        if [ "$merged" = "$current" ]; then
            printf 'UNCHANGED   : %s\n' "$target"
            return 0
        fi
    else
        merged="$(printf '%s\n' "$SPEC_JSON" | jq -S '.')"
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        printf 'WOULD UPDATE: %s\n' "$target"
        return 0
    fi

    mkdir -p "$dir" || return 1
    printf '%s\n' "$merged" | atomic_write "$target" || return 1
    printf 'CHANGED     : %s\n' "$target"
    return 0
}

remove_target() {
    local target="$1"
    local dir parent rest seen try
    dir="$(dirname "$target")"
    parent="$(dirname "$dir")"

    if [ -L "$target" ] || [ -L "$dir" ] || [ -L "$parent" ]; then
        printf 'install-antigravity-backstop: refusing symlink target or ancestor at %s\n' "$target" >&2
        return 1
    fi
    for try in 1 2 3; do
        if [ ! -f "$target" ]; then
            printf 'ABSENT      : %s\n' "$target"
            return 0
        fi
        seen="$(cat "$target")" || return 1 # read-sink-ok: the hooks file this installer manages, symlinks refused above; only its own key is removed
        if ! jq -e 'type == "object"' <<<"$seen" >/dev/null 2>&1; then
            printf 'install-antigravity-backstop: malformed JSON object in %s\n' "$target" >&2
            return 1
        fi
        if ! jq -e --arg k "$BACKSTOP_KEY" 'has($k)' <<<"$seen" >/dev/null 2>&1; then
            printf 'UNCHANGED   : %s\n' "$target"
            return 0
        fi
        if [ "$DRY_RUN" -eq 1 ]; then
            printf 'WOULD REMOVE: %s\n' "$target"
            return 0
        fi
        rest="$(jq --arg k "$BACKSTOP_KEY" 'del(.[$k])' <<<"$seen")" || return 1
        [ "$(cat "$target" 2>/dev/null)" = "$seen" ] || continue # read-sink-ok: the same file, compared only
        if [ "$rest" = "{}" ]; then
            rm -f "$target" || return 1
        else
            printf '%s\n' "$rest" | atomic_write "$target" || return 1
        fi
        printf 'REMOVED     : %s\n' "$target"
        return 0
    done
    printf 'install-antigravity-backstop: %s kept changing over %s tries; left as it is, run --disable-global again\n' "$target" "$try" >&2
    return 1
}

BACKSTOP_KEY="himmel-antigravity-backstop"
CONF_DIR="${HIMMEL_CONFIG_DIR:-$HOME/.himmel}"
MARKER="$CONF_DIR/agy-global-backstop"
T3_HOME="${T3CODE_HOME:-$HOME/.t3}"
AGY_PROVIDERS_DIR="$T3_HOME/userdata/providers/antigravity"
rc=0

lock_global() {
    [ "$DRY_RUN" -eq 0 ] || return 0
    # shellcheck source=../lib/flock.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/flock.sh" || return 1
    [ -n "$HIMMEL_FLOCK_BIN" ] || return 0
    # shellcheck disable=SC2174 # only the leaf config dir needs 0700
    [ -d "$CONF_DIR" ] || mkdir -p -m 700 "$CONF_DIR" || return 1
    exec 9>>"$CONF_DIR/agy-global-backstop.lock" && himmel_flock 9
}

load_profile_homes() {
    local registry="$PRIMARY_ROOT/scripts/t3/antigravity-profiles.json" names pname phex
    # shellcheck source=../lib/sha256-bin.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/sha256-bin.sh" 2>/dev/null
    [ -n "${_SHA256_CMD:-}" ] || { printf 'install-antigravity-backstop: no sha256 tool on PATH\n' >&2; return 1; }
    names="$(jq -r '.profiles | objects | keys_unsorted[]' "$registry" 2>/dev/null)" || names=""
    [ -n "$names" ] || { printf 'install-antigravity-backstop: refuses: profile registry %s is missing, unreadable or lists no profiles; no provider home was touched\n' "$registry" >&2; return 1; }
    profile_hexes=" "
    while IFS= read -r pname; do
        [ -n "$pname" ] || continue
        phex="$(printf '%s' "antigravity_$pname" | sha256_hex)" || return 1
        profile_hexes="$profile_hexes$phex "
    done <<< "$names"
}

is_profile_home() {
    case "$profile_hexes" in *" ${1##*/} "*) return 0 ;; esac
    return 1
}

has_backstop() {
    jq -e --arg k "$BACKSTOP_KEY" 'type == "object" and has($k)' "$1" >/dev/null 2>&1
}

keep_wired_home() {
    [ -f "$1" ] || return 0
    if ! jq -e 'type == "object"' "$1" >/dev/null 2>&1; then
        printf 'install-antigravity-backstop: cannot read %s; not touched, so a %s entry in it was not refreshed\n' "$1" "$BACKSTOP_KEY" >&2
        return 1
    fi
    has_backstop "$1" || return 0
    install_target "$1"
}

if [ "$DISABLE" -eq 1 ]; then
    load_profile_homes || exit 1
    lock_global || exit 1
    remove_target "$HOME/.gemini/config/hooks.json" || rc=1
    if [ -d "$AGY_PROVIDERS_DIR" ]; then
        shopt -s nullglob
        for hdir in "$AGY_PROVIDERS_DIR"/*; do
            [ -d "$hdir" ] || continue
            ! is_profile_home "$hdir" || continue
            if [ -L "$AGY_PROVIDERS_DIR" ] || [ -L "$hdir" ]; then
                [ -f "$hdir/config/hooks.json" ] || continue
                if ! jq -e 'type == "object"' "$hdir/config/hooks.json" >/dev/null 2>&1; then
                    printf 'install-antigravity-backstop: cannot read %s (reached through a link); its %s key may still be there\n' "$hdir/config/hooks.json" "$BACKSTOP_KEY" >&2
                    rc=1
                    continue
                fi
                has_backstop "$hdir/config/hooks.json" || continue
                printf 'STILL WIRED : %s (reached through a link, not touched); remove the link, or remove the %s key by hand unless this is a Himmel profile home, which needs it\n' "$hdir/config/hooks.json" "$BACKSTOP_KEY"
                rc=1
                continue
            fi
            remove_target "$hdir/config/hooks.json" || rc=1
        done
        shopt -u nullglob
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        if [ -L "$MARKER" ]; then
            printf 'install-antigravity-backstop: refusing symlink marker at %s\n' "$MARKER" >&2
            rc=1
        elif [ -e "$MARKER" ]; then
            printf 'WOULD REMOVE: %s\n' "$MARKER"
        fi
    elif [ -L "$MARKER" ]; then
        printf 'install-antigravity-backstop: refusing symlink marker at %s\n' "$MARKER" >&2
        rc=1
    elif [ -e "$MARKER" ]; then
        if rm -f "$MARKER"; then printf 'REMOVED     : %s\n' "$MARKER"; else rc=1; fi
    fi
    exit "$rc"
fi

if [ "$ENABLE" -eq 1 ] && [ "$DRY_RUN" -eq 0 ]; then
    if [ -L "$MARKER" ] || [ -L "$CONF_DIR" ]; then
        printf 'install-antigravity-backstop: refusing symlink marker or config dir at %s\n' "$MARKER" >&2
        exit 1
    fi
    # shellcheck disable=SC2174 # only the leaf config dir needs 0700
    mkdir -p -m 700 "$CONF_DIR" && lock_global && : > "$MARKER" || exit 1
    printf 'CHANGED     : %s\n' "$MARKER"
elif [ "$GLOBAL" -eq 1 ] || { [ "${#HOMES[@]}" -eq 0 ] && { [ -f "$MARKER" ] || has_backstop "$HOME/.gemini/config/hooks.json"; }; }; then
    lock_global || exit 1
fi
if [ "${#HOMES[@]}" -eq 0 ] && { { [ -f "$MARKER" ] && [ ! -L "$MARKER" ]; } || has_backstop "$HOME/.gemini/config/hooks.json"; }; then GLOBAL=1; fi

for hdir in ${HOMES[@]+"${HOMES[@]}"}; do
    install_target "$hdir/config/hooks.json" || rc=1
done

if [ "$GLOBAL" -eq 0 ]; then
    [ "${#HOMES[@]}" -eq 0 ] || exit "$rc"
    if [ -d "$AGY_PROVIDERS_DIR" ] && [ ! -L "$AGY_PROVIDERS_DIR" ]; then
        load_profile_homes || exit 1
        lock_global || exit 1
        shopt -s nullglob
        for hdir in "$AGY_PROVIDERS_DIR"/*; do
            [ -d "$hdir" ] && [ ! -L "$hdir" ] || continue
            if is_profile_home "$hdir"; then
                install_target "$hdir/config/hooks.json" || rc=1
            else
                keep_wired_home "$hdir/config/hooks.json" || rc=1
            fi
        done
        shopt -u nullglob
    fi
    printf 'SKIPPED     : the global Antigravity backstop is opt-in; run with --enable-global to wire ~/.gemini and the provider homes; until then a luna or medical vault and an adopted repo have no Antigravity hooks outside a Himmel Antigravity profile or an account folder that already holds them\n'
    exit "$rc"
fi

if [ -d "$AGY_PROVIDERS_DIR" ] && [ ! -L "$AGY_PROVIDERS_DIR" ]; then
    shopt -s nullglob
    for hdir in "$AGY_PROVIDERS_DIR"/*; do
        [ -d "$hdir" ] && [ ! -L "$hdir" ] || continue
        install_target "$hdir/config/hooks.json" || rc=1
    done
    shopt -u nullglob
fi

install_target "$HOME/.gemini/config/hooks.json" || rc=1

exit "$rc"
