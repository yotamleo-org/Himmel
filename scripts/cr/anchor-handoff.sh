#!/usr/bin/env bash
# scripts/cr/anchor-handoff.sh - hand a relative-entry gate writer off to the
# anchor's copy (at any depth under the repo root).

_ah_self="${BASH_SOURCE[1]:-$0}"
case "$_ah_self" in
    /* | [A-Za-z]:[\\/]*) ;;
    *)
        _ah_bin() {
            local _d
            for _d in /usr/bin /bin /usr/local/bin; do
                if [ -x "$_d/$1" ]; then printf '%s' "$_d/$1"; return 0; fi
            done
            printf '%s' "$1"
        }
        _ah_git="$(_ah_bin git)"
        _ah_env="$(_ah_bin env)"
        _ah_cmp="$(_ah_bin cmp)"
        unset -f _ah_bin
        _ah_name="${_ah_self##*/}"
        case "$_ah_self" in */*) _ah_dir="$(cd "${_ah_self%/*}" && pwd)" ;; *) _ah_dir="$(pwd)" ;; esac
        _ah_anchor="${HIMMEL_REPO:-}"
        if [ -n "$_ah_anchor" ]; then
            case "$_ah_anchor" in
                /* | [A-Za-z]:[\\/]*) ;;
                *)
                    echo "$_ah_name: HIMMEL_REPO ($_ah_anchor) is not an absolute path - refusing to let a relative anchor decide" >&2
                    exit 2
                    ;;
            esac
        fi
        _ah_root="$(cd "$_ah_dir" && "$_ah_env" -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX -u GIT_IMPLICIT_WORK_TREE -u GIT_GRAFT_FILE -u GIT_REPLACE_REF_BASE -u GIT_SHALLOW_FILE -u GIT_CONFIG -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT "$_ah_git" rev-parse --show-toplevel 2>/dev/null)"
        _ah_prefix=""
        _ah_via_git=0
        if [ -n "$_ah_root" ]; then
            _ah_prefix="$(cd "$_ah_dir" && "$_ah_env" -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX -u GIT_IMPLICIT_WORK_TREE -u GIT_GRAFT_FILE -u GIT_REPLACE_REF_BASE -u GIT_SHALLOW_FILE -u GIT_CONFIG -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT "$_ah_git" rev-parse --show-prefix 2>/dev/null)"
            if ! [ "$_ah_dir" -ef "$_ah_root/$_ah_prefix" ]; then
                _ah_root=""
            else
                _ah_via_git=1
            fi
        fi
        if [ -z "$_ah_root" ] && [ -n "$_ah_anchor" ]; then
            _ah_walk="$_ah_dir"
            while :; do
                if [ -e "$_ah_walk/.git" ]; then
                    break
                fi
                if [ "$_ah_walk" -ef "$_ah_anchor" ]; then
                    _ah_root="$_ah_anchor"
                    break
                fi
                _ah_parent="${_ah_walk%/*}"
                [ -n "$_ah_parent" ] || _ah_parent=/
                [ "$_ah_parent" = "$_ah_walk" ] && break
                _ah_walk="$_ah_parent"
            done
            unset _ah_walk _ah_parent
        fi
        if [ -z "$_ah_root" ]; then
            echo "$_ah_name: cannot resolve this copy's own repo root (git rev-parse --show-toplevel failed under $_ah_dir) - refusing to let it decide" >&2
            exit 2
        fi
        _ah_rel="${_ah_prefix}$_ah_name"
        if [ -z "$_ah_anchor" ]; then
            echo "$_ah_name: HIMMEL_REPO is unset or empty - refusing to let this relative-entry copy ($_ah_root) decide; export it non-empty (adopt/setup wires it into settings.json env), or run the anchored \"<himmel_dir>/$_ah_rel\" spelling" >&2
            exit 2
        fi
        _ah_anchor_common=""
        if [ -d "$_ah_anchor" ]; then
            _ah_anchor_common="$(cd "$_ah_anchor" && "$_ah_env" -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX -u GIT_IMPLICIT_WORK_TREE -u GIT_GRAFT_FILE -u GIT_REPLACE_REF_BASE -u GIT_SHALLOW_FILE -u GIT_CONFIG -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT "$_ah_git" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
        fi
        if [ -n "$_ah_anchor_common" ] && ! [ "$_ah_anchor_common" -ef "$_ah_anchor/.git" ]; then
            echo "$_ah_name: HIMMEL_REPO ($_ah_anchor) is not the anchor's own checkout - its git-common-dir ($_ah_anchor_common) is not $_ah_anchor/.git, so it is a linked worktree, not the primary anchor - refusing" >&2
            exit 2
        fi
        if [ -z "$_ah_anchor_common" ] && [ -e "$_ah_anchor/.git" ]; then
            echo "$_ah_name: HIMMEL_REPO ($_ah_anchor) has a .git entry but its git-common-dir could not be resolved - refusing rather than assume it is the primary anchor" >&2
            exit 2
        fi
        unset _ah_anchor_common
        _ah_is_anchor=0
        if [ "$_ah_root" -ef "$_ah_anchor" ]; then
            if [ "$_ah_via_git" -eq 1 ]; then
                "$_ah_env" -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX -u GIT_IMPLICIT_WORK_TREE -u GIT_GRAFT_FILE -u GIT_REPLACE_REF_BASE -u GIT_SHALLOW_FILE -u GIT_CONFIG -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT "$_ah_git" -C "$_ah_anchor" ls-files --error-unmatch -- "$_ah_rel" >/dev/null 2>&1 && _ah_is_anchor=1
            else
                _ah_is_anchor=1
            fi
        fi
        if [ "$_ah_is_anchor" -eq 0 ]; then
            if [ ! -f "$_ah_anchor/$_ah_rel" ]; then
                echo "$_ah_name: entered through a non-anchor copy ($_ah_root) and the anchor carries no $_ah_rel ($_ah_anchor) - refusing to let this copy decide; fix HIMMEL_REPO, then re-run" >&2
                exit 2
            fi
            if [ -n "${CR_ANCHOR_HANDED_OFF:-}" ]; then
                echo "$_ah_name: already handed off once and still not the anchor's copy ($_ah_root vs $_ah_anchor) - refusing rather than hand off in a loop" >&2
                exit 2
            fi
            if [ "$_ah_anchor/$_ah_rel" -ef "$_ah_dir/$_ah_name" ]; then
                echo "$_ah_name: hand-off target ($_ah_anchor/$_ah_rel) is this same file - refusing rather than re-run it unchecked as an absolute entry" >&2
                exit 2
            fi
            case "${BASH_SOURCE[0]}" in */*) _ah_self_dir="$(cd "${BASH_SOURCE[0]%/*}" && pwd)" ;; *) _ah_self_dir="$(pwd)" ;; esac
            if _ah_self_prefix="$(cd "$_ah_self_dir" && "$_ah_env" -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX -u GIT_IMPLICIT_WORK_TREE -u GIT_GRAFT_FILE -u GIT_REPLACE_REF_BASE -u GIT_SHALLOW_FILE -u GIT_CONFIG -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT "$_ah_git" rev-parse --show-prefix 2>/dev/null)"; then
                _ah_self_rel="${_ah_self_prefix}${BASH_SOURCE[0]##*/}"
            else
                _ah_self_rel=""
            fi
            unset _ah_self_prefix
            if [ -z "$_ah_self_rel" ]; then
                echo "$_ah_name: cannot resolve this file's own root-relative path under $_ah_root - refusing rather than skip the self-compare" >&2
                exit 2
            fi
            for _ah_dep in "$_ah_self_rel" scripts/guardrails/lib.sh scripts/lib/load-dotenv.sh; do
                _ah_dep_local="$_ah_root/$_ah_dep"
                _ah_dep_anchor="$_ah_anchor/$_ah_dep"
                if [ -f "$_ah_dep_local" ]; then
                    if [ ! -f "$_ah_dep_anchor" ] || ! "$_ah_cmp" -s "$_ah_dep_local" "$_ah_dep_anchor"; then
                        echo "$_ah_name: this tree's $_ah_dep differs from the anchor's ($_ah_anchor) - refusing to hand off; run the anchored \"<himmel_dir>/$_ah_rel\" spelling instead" >&2
                        exit 2
                    fi
                fi
            done
            unset _ah_dep _ah_dep_local _ah_dep_anchor _ah_self_dir _ah_self_rel
            export CR_ANCHOR_HANDED_OFF=1
            echo "$_ah_name: entered through a non-anchor copy ($_ah_root) - handing off to the anchor's copy ($_ah_anchor/$_ah_rel)" >&2
            exec "$BASH" "$_ah_anchor/$_ah_rel" "$@"
        fi
        unset _ah_git _ah_env _ah_cmp _ah_name _ah_dir _ah_root _ah_rel _ah_anchor _ah_prefix _ah_is_anchor _ah_via_git
        ;;
esac
unset _ah_self _ah_d
