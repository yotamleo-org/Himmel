#!/usr/bin/env bash
# Resolver for the project's handover directory.
#
# Source this file and call `handover_root` (PURE, no fs mutation) or
# `handover_root_ensure` (creates the Mode A inline dir on demand).
#
# Resolution order:
#   1. $HANDOVER_DIR — explicit override. Must resolve to an existing
#      directory; otherwise the resolver fails-closed (rc=2) rather than
#      silently falling back, so a typo or unmounted external repo gets
#      caught immediately instead of writing to the wrong location.
#   2. <repo-root>/handovers — inline default. Used when HANDOVER_DIR is
#      unset.
#
# Mode names (used by /handover-link diagnostics):
#   A — inline:   HANDOVER_DIR unset, content under <repo>/handovers
#   B — external: HANDOVER_DIR set, content under that path
#
# Return codes:
#   0 — printed an absolute path to stdout
#   2 — HANDOVER_DIR was set but did not resolve to a directory, OR
#       Mode A inline path does not yet exist (pure `handover_root` only —
#       use `handover_root_ensure` if you need the dir created)
#
# Pure / side-effecting split (back-port from luna-brain):
#   - `handover_root` is now PURE — never mkdirs. Status/doctor/read-only
#     callers cannot trigger filesystem mutation as a side effect of a
#     read. Returns rc=2 with diagnostic when the Mode A inline dir is
#     missing.
#   - `handover_root_ensure` mkdirs the Mode A inline dir if missing, then
#     delegates to `handover_root`. Direct callers in himmel:
#     `scripts/handover/auto-commit.sh`,
#     `scripts/afk/morning-report.sh` and
#     `scripts/handover/generate-morning-briefing.sh` — write-op sites that
#     legitimately need the dir to exist. (setup.sh + flush.sh do NOT call
#     _ensure directly: setup.sh shells out to handover-link.sh doctor
#     which uses pure; flush.sh refuses Mode A explicitly and only runs
#     in Mode B where pure and _ensure behave identically.)
#
# Deployment guidance:
#   Mode A (inline <repo>/handovers/) is the default and works out of the
#   box. To centralize handover state in a separate repo (Mode B) — so
#   handover commits don't land on your feature branches — run
#   `/handover-setup`: it prompts for the location and writes HANDOVER_DIR
#   into <repo>/.env. The shell loader scripts/lib/load-dotenv.sh feeds
#   that value to handover scripts; you can also export it directly:
#
#       export HANDOVER_DIR="/abs/path/to/your-state-repo/handovers"
#
#   The bucket-layout layer (shipped 2026-05-25) splits
#   <state-root>/ into per-repo subfolders
#   (`cross/`, `himmel/`, `luna/`, `luna_brain/`). The v2 handover skill
#   auto-detects the layer when any bucket dir exists. This resolver
#   stays single-root; the bucket layer is applied by callers (skill +
#   handover/*.sh) on top of the resolved root.
#
# Sub-folders of a bucket: scripts/lib/handover-layout.tsv (`kind<TAB>folder`)
# names each once. Every writer and reader asks these PURE helpers (or the CLI
# form) and none names a folder literally; a caller that writes runs `mkdir -p`
# on the result.
#   handover_subdir <bucket> <kind>      -> <bucket>/<folder>; rc 2 on an unknown
#                                           kind or an unreadable table
#   handover_launcher <bucket> <label>   -> the launch/ file if present, else the
#                                           legacy top-level file if present, else
#                                           the launch/ path
#   handover_cloud_brief <bucket> <key>  -> the cloud-briefs/ file if present, else
#                                           the legacy top-level file, else the
#                                           cloud-briefs/ path
# CLI form, run only when the file is executed rather than sourced:
#   bash handover-path.sh subdir <bucket> <kind>
#   bash handover-path.sh launcher <bucket> <label>
#   bash handover-path.sh cloud-brief <bucket> <key>
# Seam: HANDOVER_LAYOUT_TABLE names another table file (tests).

# PURE resolver. No filesystem mutation. Returns rc=2 if Mode A inline
# dir doesn't yet exist — callers that legitimately need the dir
# created (bootstrap, write ops) should use `handover_root_ensure`.
handover_root() {
    if [ -n "${HANDOVER_DIR:-}" ]; then
        if [ -d "$HANDOVER_DIR" ]; then
            ( cd "$HANDOVER_DIR" && pwd )
            return 0
        fi
        echo "handover-path: HANDOVER_DIR is set but is not a directory" >&2
        return 2
    fi

    local repo_root
    if ! repo_root=$(git rev-parse --show-toplevel 2>/dev/null); then
        echo "handover-path: not inside a git repository and HANDOVER_DIR is unset" >&2
        return 2
    fi

    local inline="$repo_root/handovers"
    if [ ! -d "$inline" ]; then
        echo "handover-path: inline default '$inline' does not exist (call handover_root_ensure to create)" >&2
        return 2
    fi
    ( cd "$inline" && pwd )
}

handover_root_ensure() {
    if [ -z "${HANDOVER_DIR:-}" ]; then
        local repo_root
        if ! repo_root=$(git rev-parse --show-toplevel 2>/dev/null); then
            echo "handover-path: not inside a git repository and HANDOVER_DIR is unset" >&2
            return 2
        fi
        mkdir -p "$repo_root/handovers"
    fi
    handover_root
}

handover_mode() {
    if [ -n "${HANDOVER_DIR:-}" ]; then
        echo "B"
    else
        echo "A"
    fi
}

_hp_layout_table() {
    if [ -n "${HANDOVER_LAYOUT_TABLE:-}" ]; then
        printf '%s' "$HANDOVER_LAYOUT_TABLE"
        return 0
    fi
    case "${BASH_SOURCE[0]}" in
        */*) printf '%s/handover-layout.tsv' "${BASH_SOURCE[0]%/*}" ;;
        *) printf './handover-layout.tsv' ;;
    esac
}

handover_subdir() {
    local _hs_bucket="${1:-}" _hs_kind="${2:-}" _hs_table _hs_k _hs_f
    if [ -z "$_hs_bucket" ] || [ -z "$_hs_kind" ]; then
        echo "handover-path: usage: handover_subdir <bucket> <kind>" >&2
        return 2
    fi
    _hs_table="$(_hp_layout_table)"
    if [ ! -r "$_hs_table" ]; then
        echo "handover-path: layout table '$_hs_table' is not readable" >&2
        return 2
    fi
    while IFS=$'\t' read -r _hs_k _hs_f || [ -n "$_hs_k" ]; do
        case "$_hs_k" in ''|'#'*) continue ;; esac
        if [ "$_hs_k" = "$_hs_kind" ] && [ -n "$_hs_f" ]; then
            case "/$_hs_f/" in
                /./*|*/../*|//*)
                    echo "handover-path: layout folder '$_hs_f' must be a relative name inside the bucket" >&2
                    return 2 ;;
            esac
            printf '%s/%s\n' "${_hs_bucket%/}" "$_hs_f"
            return 0
        fi
    done < "$_hs_table"
    echo "handover-path: unknown sub-folder kind '$_hs_kind'" >&2
    return 2
}

handover_launcher() {
    local _hl_bucket="${1:-}" _hl_label="${2:-}" _hl_dir
    if [ -z "$_hl_label" ]; then
        echo "handover-path: usage: handover_launcher <bucket> <label>" >&2
        return 2
    fi
    _hl_dir="$(handover_subdir "$_hl_bucket" launch)" || return 2
    if [ -f "$_hl_dir/launch-$_hl_label.sh" ]; then
        printf '%s\n' "$_hl_dir/launch-$_hl_label.sh"
    elif [ -f "${_hl_bucket%/}/launch-$_hl_label.sh" ]; then
        printf '%s\n' "${_hl_bucket%/}/launch-$_hl_label.sh"
    else
        printf '%s\n' "$_hl_dir/launch-$_hl_label.sh"
    fi
}

handover_cloud_brief() {
    local _hc_bucket="${1:-}" _hc_key="${2:-}" _hc_dir
    if [ -z "$_hc_key" ]; then
        echo "handover-path: usage: handover_cloud_brief <bucket> <key>" >&2
        return 2
    fi
    _hc_dir="$(handover_subdir "$_hc_bucket" cloud-brief)" || return 2
    if [ -f "$_hc_dir/cloud-brief-$_hc_key.md" ]; then
        printf '%s\n' "$_hc_dir/cloud-brief-$_hc_key.md"
    elif [ -f "${_hc_bucket%/}/cloud-brief-$_hc_key.md" ]; then
        printf '%s\n' "${_hc_bucket%/}/cloud-brief-$_hc_key.md"
    else
        printf '%s\n' "$_hc_dir/cloud-brief-$_hc_key.md"
    fi
}

_arm_realpath_walk() {
    local _in="$1" _cur="" _seg _rest _phys
    [ -n "$_in" ] || return 1
    case "$_in" in /*) ;; *) _in="$PWD/$_in" ;; esac
    _rest="${_in#/}"
    while [ -n "$_rest" ]; do
        case "$_rest" in
            */*) _seg="${_rest%%/*}"; _rest="${_rest#*/}" ;;
            *) _seg="$_rest"; _rest="" ;;
        esac
        case "$_seg" in
            ""|.) continue ;;
            ..) _cur="${_cur%/*}"; continue ;;
        esac
        if [ -d "$_cur/$_seg" ] && _phys=$(cd -P "$_cur/$_seg" 2>/dev/null && pwd -P); then
            _cur="${_phys%/}"
        else
            _cur="$_cur/$_seg"
        fi
    done
    printf '%s\n' "${_cur:-/}"
}

_arm_realpath() {
    local _p=""
    # prim-ok: on the hook hot path, where sourcing prim.sh adds a process to every hook; canon_path also needs an existing path and this one tolerates a missing one (realpath -m)
    _p=$(realpath -m "$1" 2>/dev/null) || _p=""
    if [ -z "$_p" ] && command -v py_armor_capture >/dev/null 2>&1; then
        if py_armor_capture -c 'import sys,pathlib;print(pathlib.Path(sys.argv[1]).resolve(strict=False))' "$1" 2>/dev/null; then
            _p="$PY_ARMOR_OUT"
        fi
    fi
    [ -n "$_p" ] || _p=$(_arm_realpath_walk "$1") || _p=""
    [ -n "$_p" ] || _p="$1"
    printf '%s\n' "$_p"
}

_HP_LOWER=""
_hp_ascii_lower() {
    local _hp_s="$1" _hp_i=0 _hp_ch _hp_prefix
    local _hp_upper=ABCDEFGHIJKLMNOPQRSTUVWXYZ _hp_lower=abcdefghijklmnopqrstuvwxyz
    _HP_LOWER=""
    while [ "$_hp_i" -lt "${#_hp_s}" ]; do
        _hp_ch="${_hp_s:$_hp_i:1}"
        case "$_hp_ch" in
            [ABCDEFGHIJKLMNOPQRSTUVWXYZ])
                _hp_prefix="${_hp_upper%%"$_hp_ch"*}"
                _hp_ch="${_hp_lower:${#_hp_prefix}:1}"
                ;;
        esac
        _HP_LOWER="$_HP_LOWER$_hp_ch"
        _hp_i=$((_hp_i + 1))
    done
}

_arm_cache_dir_gc() {
    local _stale _entry _looks_ours _aged
    _aged=$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'arm-resume-cache.*' -type d -mmin +1440 2>/dev/null) || _aged=""
    [ -n "$_aged" ] || return 0
    while IFS= read -r _stale; do
        [ -n "$_stale" ] || continue
        [ -d "$_stale" ] || continue
        [ -O "$_stale" ] || continue
        _looks_ours=1
        for _entry in "$_stale"/* "$_stale"/.[!.]* "$_stale"/..?*; do
            [ -e "$_entry" ] || continue
            if [ -f "$_entry" ]; then
                case "${_entry##*/}" in
                    identity|cygpath-avail) ;;
                    *) _looks_ours=0 ;;
                esac
            else
                _looks_ours=0
            fi
        done
        [ "$_looks_ours" -eq 1 ] || continue
        case "$_stale" in
            "${TMPDIR:-/tmp}"/arm-resume-cache.*) ;;
            *) continue ;;
        esac
        [ -n "$(find "$_stale" -maxdepth 0 -mmin +1440 2>/dev/null)" ] || continue
        rm -rf "$_stale" 2>/dev/null || true
    done <<< "$_aged"
}
_arm_cache_dir_usable() {
    [ -n "${_ARM_CACHE_DIR:-}" ] && [ -d "$_ARM_CACHE_DIR" ] && [ -w "$_ARM_CACHE_DIR" ] && [ -O "$_ARM_CACHE_DIR" ]
}

_arm_cache_dir_gc_rate_limited() {
    local _st _stamp _tmp _last="" _mt _age
    _tmp="${TMPDIR:-/tmp}"
    [ -n "${HOME:-}" ] || { _arm_cache_dir_gc || true; return 0; }
    _st="${HOME:-}/.himmel/state"
    _stamp="$_st/arm-resume-cache-gc.stamp"
    [ -d "$_st" ] || { _arm_cache_dir_gc || true; return 0; }
    if [ -L "$_stamp" ] || { [ -e "$_stamp" ] && { [ ! -f "$_stamp" ] || [ ! -O "$_stamp" ]; }; }; then
        _arm_cache_dir_gc || true
        return 0
    fi
    if [ -e "$_stamp" ]; then
        IFS= read -r _last 2>/dev/null <"$_stamp" || true
        if [ "$_last" = "$_tmp" ]; then
            _mt=$(stat -c %Y "$_stamp" 2>/dev/null || stat -f %m "$_stamp" 2>/dev/null) || _mt=""
            case "$_mt" in
                ''|*[!0-9]*) ;;
                *)
                    _age=$(( $(date +%s) - _mt ))
                    if [ "$_age" -ge 0 ] && [ "$_age" -lt 3600 ]; then return 0; fi
                    ;;
            esac
        fi
    fi
    printf '%s\n' "$_tmp" 2>/dev/null >"$_stamp" || true
    _arm_cache_dir_gc || true
    return 0
}

_arm_cache_dir_ensure() {
    _arm_cache_dir_usable && return 0
    [ "${BASH_SUBSHELL:-0}" -eq 0 ] || return 0
    _arm_cache_dir_gc_rate_limited || true
    if [ -n "${TMPDIR:-}" ]; then
        # prim-ok: on the hook hot path, where sourcing prim.sh would add a process to every hook; the arm-resume-cache. prefix is reaped by _arm_cache_dir_gc
        _ARM_CACHE_DIR=$(mktemp -d "${TMPDIR%/}/arm-resume-cache.XXXXXX" 2>/dev/null) || _ARM_CACHE_DIR=""
    else
        # prim-ok: on the hook hot path, where sourcing prim.sh would add a process to every hook; the arm-resume-cache. prefix is reaped by _arm_cache_dir_gc
        _ARM_CACHE_DIR=$(mktemp -d -t arm-resume-cache.XXXXXX 2>/dev/null) || _ARM_CACHE_DIR=""
    fi
    export _ARM_CACHE_DIR
    return 0
}

_arm_identity_path() {
    local _p _platform="${PLATFORM:-}" _os _key_path _key_plat _key_os _key_cwd _val _cf=""
    _arm_cache_dir_usable && _cf="$_ARM_CACHE_DIR/identity"
    if [ -n "$_cf" ] && [ -r "$_cf" ]; then
        while IFS=$'\037' read -r _key_path _key_plat _key_os _key_cwd _val; do
            if [ "$_key_path" = "$1" ] && [ "$_key_plat" = "$_platform" ] \
               && [ "$_key_os" = "${OSTYPE:-}" ] && [ "$_key_cwd" = "$PWD" ]; then
                printf '%s' "$_val"
                return 0
            fi
        done < "$_cf"
    fi
    _p=$(_arm_realpath "$1")
    if [ -z "$_platform" ]; then
        _os="${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}"
        case "$_os" in
            linux*|Linux*)   _platform=linux ;;
            darwin*|Darwin*) _platform=macos ;;
        esac
    fi
    if [ "$_platform" = macos ]; then
        _hp_ascii_lower "$_p"
        if [ "$_HP_LOWER" != "$_p" ] && [ -e "$_HP_LOWER" ] && [ "$_HP_LOWER" -ef "$_p" ]; then
            _p="$_HP_LOWER"
        fi
    fi
    [ -n "$_cf" ] && { printf '%s\037%s\037%s\037%s\037%s\n' "$1" "${PLATFORM:-}" "${OSTYPE:-}" "$PWD" "$_p" 2>/dev/null >> "$_cf" || true; }
    printf '%s' "$_p"
}

_arm_registry_identity_root() {
    _arm_identity_path "$1"
}

_arm_registry_identity_from_canonical() {
    local _ho="$1" _root="$2" _key
    case "$_ho" in
        "$_root"/*)
            _key="root-relative:${_ho#"$_root"/}"
            _hp_ascii_lower "$_key"
            printf '%s' "$_HP_LOWER"
            ;;
        *)
            printf 'absolute:%s' "$_ho"
            ;;
    esac
}

_arm_registry_identity_path_from_root() {
    local _ho
    _ho=$(_arm_identity_path "$1")
    _arm_registry_identity_from_canonical "$_ho" "$2"
}

_arm_registry_identity_path() {
    local _root
    _root=$(_arm_registry_identity_root "$2")
    _arm_registry_identity_path_from_root "$1" "$_root"
}

_HP_ESC=""
_hp_json_escape() {
    _HP_ESC="${1//\\/\\\\}"
    _HP_ESC="${_HP_ESC//\"/\\\"}"
}

_HP_FIELD=""
_hp_json_field() {
    local _hp_rest _hp_chunk _hp_bs
    _HP_FIELD=""
    case "$1" in
        *"\"$2\":\""*) ;;
        *) return 0 ;;
    esac
    _hp_rest="${1#*"\"$2\":\""}"
    while :; do
        _hp_chunk="${_hp_rest%%\"*}"
        if [ "$_hp_chunk" = "$_hp_rest" ]; then
            _HP_FIELD=""
            return 0
        fi
        _HP_FIELD="$_HP_FIELD$_hp_chunk"
        _hp_rest="${_hp_rest#*\"}"
        _hp_bs="${_hp_chunk##*[!\\]}"
        if [ $(( ${#_hp_bs} % 2 )) -eq 0 ]; then
            return 0
        fi
        _HP_FIELD="$_HP_FIELD\""
    done
}

_HP_UNESC=""
_HP_UNESC_OK=1
_hp_json_unescape() {
    local _hp_s="$1" _hp_i=0 _hp_ch _hp_hex _hp_num _hp_oct
    _HP_UNESC=""
    _HP_UNESC_OK=1
    while [ "$_hp_i" -lt "${#_hp_s}" ]; do
        _hp_ch="${_hp_s:$_hp_i:1}"
        if [ "$_hp_ch" = "\\" ]; then
            _hp_i=$((_hp_i + 1))
            _hp_ch="${_hp_s:$_hp_i:1}"
            case "$_hp_ch" in
                '/'|'"'|"\\") ;;
                b) _hp_ch=$'\b' ;;
                f) _hp_ch=$'\f' ;;
                n) _hp_ch=$'\n' ;;
                r) _hp_ch=$'\r' ;;
                t) _hp_ch=$'\t' ;;
                u)
                    _hp_hex="${_hp_s:$((_hp_i + 1)):4}"
                    case "$_hp_hex" in
                        [0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F])
                            _hp_num=$((16#$_hp_hex))
                            if [ "$_hp_num" -gt 0 ] && [ "$_hp_num" -le 127 ]; then
                                printf -v _hp_oct '%03o' "$_hp_num"
                                printf -v _hp_ch '%b' "\\$_hp_oct"
                                _hp_i=$((_hp_i + 4))
                            else
                                _HP_UNESC_OK=0
                            fi ;;
                        *) _HP_UNESC_OK=0 ;;
                    esac ;;
                *) _HP_UNESC_OK=0 ;;
            esac
        fi
        if [ "$_HP_UNESC_OK" -eq 0 ]; then
            _HP_UNESC=""
            return 0
        fi
        _HP_UNESC="$_HP_UNESC$_hp_ch"
        _hp_i=$((_hp_i + 1))
    done
}

_HP_PATH_NORM=""
_hp_path_quick_normalize() {
    _HP_PATH_NORM="$1"
    if [ "$2" -eq 1 ]; then
        _hp_ascii_lower "$_HP_PATH_NORM"; _HP_PATH_NORM="$_HP_LOWER"
    fi
}

_HP_ARMS_MATCH=0
_hp_arms_record_matches_path() {
    local _hp_line="$1" _hp_raw="$2" _hp_key="$3" _hp_root="$4"
    local _hp_stored_key _hp_stored_raw _hp_key_esc _hp_raw_esc _hp_legacy_key
    local _hp_stored_norm _hp_raw_norm _hp_stored_leaf _hp_raw_leaf
    local _hp_fold=0
    _HP_ARMS_MATCH=0

    _hp_json_escape "$_hp_key"; _hp_key_esc="$_HP_ESC"
    _hp_json_field "$_hp_line" handover-key; _hp_stored_key="$_HP_FIELD"
    if [ -n "$_hp_stored_key" ] && [ "$_hp_stored_key" = "$_hp_key_esc" ]; then
        _HP_ARMS_MATCH=1
        return 0
    fi

    _hp_json_field "$_hp_line" handover; _hp_stored_raw="$_HP_FIELD"
    [ -n "$_hp_stored_raw" ] || return 0
    _hp_json_escape "$_hp_raw"; _hp_raw_esc="$_HP_ESC"
    if [ "$_hp_stored_raw" = "$_hp_raw_esc" ]; then
        _HP_ARMS_MATCH=1
        return 0
    fi

    _hp_json_unescape "$_hp_stored_raw"
    [ "$_HP_UNESC_OK" -eq 1 ] || return 0
    case "$_hp_key" in
        root-relative:*) _hp_fold=1 ;;
    esac
    _hp_path_quick_normalize "$_HP_UNESC" "$_hp_fold"
    _hp_stored_norm="$_HP_PATH_NORM"
    _hp_path_quick_normalize "$_hp_raw" "$_hp_fold"
    _hp_raw_norm="$_HP_PATH_NORM"
    if [ "$_hp_stored_norm" = "$_hp_raw_norm" ]; then
        _HP_ARMS_MATCH=1
        return 0
    fi

    _hp_stored_leaf="${_hp_stored_norm##*/}"
    _hp_raw_leaf="${_hp_raw_norm##*/}"
    if [ "$_hp_stored_leaf" != "$_hp_raw_leaf" ] \
        && [ ! -L "$_HP_UNESC" ] && [ ! -L "$_hp_raw" ]; then
        return 0
    fi
    _hp_legacy_key=$(_arm_registry_identity_path_from_root "$_HP_UNESC" "$_hp_root")
    [ "$_hp_legacy_key" = "$_hp_key" ] && _HP_ARMS_MATCH=1
    return 0
}

_HP_STEM=""
_HP_NUM=""
_hp_session_stem_num() {
    _HP_STEM=""
    _HP_NUM=""
    if [[ "$1" =~ ^(.+)-([0-9]+)\.md$ ]]; then
        _HP_STEM="${BASH_REMATCH[1]}"
        _HP_NUM="${BASH_REMATCH[2]}"
        if [[ "$_HP_STEM" =~ ^[A-Z][A-Z0-9]*$ ]]; then
            _HP_STEM=""; _HP_NUM=""; return 1
        fi
        return 0
    fi
    if [[ "$1" =~ ^(.+)\.md$ ]]; then
        _HP_STEM="${BASH_REMATCH[1]}"
        _HP_NUM="1"
        if [[ "$_HP_STEM" =~ ^[A-Z][A-Z0-9]*$ ]]; then
            _HP_STEM=""; _HP_NUM=""; return 1
        fi
        return 0
    fi
    return 1
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        subdir) shift; handover_subdir "$@"; exit $? ;;
        launcher) shift; handover_launcher "$@"; exit $? ;;
        cloud-brief) shift; handover_cloud_brief "$@"; exit $? ;;
        *) echo "usage: handover-path.sh subdir <bucket> <kind> | launcher <bucket> <label> | cloud-brief <bucket> <key>" >&2; exit 2 ;;
    esac
fi
