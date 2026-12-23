#!/usr/bin/env bash
# judge-heredoc.sh - judge_heredoc_write_ok <command>: 0 only for one `cat > <judge scratch>.md|.txt <<'TAG'` heredoc
# and nothing else, the evidence-write shape the Bash text guards let through unscanned. bash 3.2+, sourceable.

if ! { [ -r "${BASH_SOURCE[0]%/*}/himmel-tmp.sh" ] && . "${BASH_SOURCE[0]%/*}/himmel-tmp.sh"; } 2>/dev/null; then
    himmel_judge_scratch_root() { return 1; }
    himmel_judge_scratch_legacy_root() { return 1; }
fi

judge_heredoc_write_ok() {
    local LC_ALL=C cmd="${1:-}" first rest path tag line seen=0 uid cand rcand dir rdir links under=0
    local tag_re="'([A-Za-z_][A-Za-z0-9_]*)'"
    local path_re='(/[A-Za-z0-9_./+-]+)'
    local open_re="^cat[[:blank:]]+>[[:blank:]]*${path_re}[[:blank:]]+<<[[:blank:]]*${tag_re}[[:blank:]]*\$"
    local open2_re="^cat[[:blank:]]+<<[[:blank:]]*${tag_re}[[:blank:]]+>[[:blank:]]*${path_re}[[:blank:]]*\$"
    case "$cmd" in *$'\r'*) return 1 ;; *$'\n'*) ;; *) return 1 ;; esac
    first=${cmd%%$'\n'*}
    rest=${cmd#*$'\n'}
    if [[ $first =~ $open_re ]]; then
        path=${BASH_REMATCH[1]} tag=${BASH_REMATCH[2]}
    elif [[ $first =~ $open2_re ]]; then
        tag=${BASH_REMATCH[1]} path=${BASH_REMATCH[2]}
    else
        return 1
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        if [ "$seen" = 1 ]; then
            [ -z "$line" ] || return 1
        elif [ "$line" = "$tag" ]; then
            seen=1
        fi
    done <<<"$rest"
    [ "$seen" = 1 ] || return 1

    [[ $path =~ \.(md|txt)$ ]] || return 1
    case "$path/" in */./* | */../* | *//*) return 1 ;; esac
    uid=$(id -u 2>/dev/null) || return 1
    case "$uid" in '' | *[!0-9]*) return 1 ;; esac
    dir=${path%/*}
    [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
    rdir=$(cd -P "$dir" 2>/dev/null && pwd -P) || return 1
    for cand in "$(himmel_judge_scratch_root "$uid")" "$(himmel_judge_scratch_legacy_root "$uid")"; do
        case "$cand" in /?*) ;; *) continue ;; esac
        case "$path" in "$cand"/?*) ;; *) continue ;; esac
        [ -d "$cand" ] && [ ! -L "$cand" ] && [ -O "$cand" ] || continue
        rcand=$(cd -P "$cand" 2>/dev/null && pwd -P) || continue
        case "$rdir/" in "$rcand"/*) under=1; break ;; esac
    done
    [ "$under" = 1 ] || return 1
    [ ! -L "$path" ] || return 1
    if [ -e "$path" ]; then
        [ -f "$path" ] || return 1
        links=$(stat -c %h "$path" 2>/dev/null) || links=$(stat -f %l "$path" 2>/dev/null) || links=""
        [ "$links" = 1 ] || return 1
    fi
    return 0
}
