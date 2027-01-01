#!/usr/bin/env bash
# block-whole-disk-search.sh: PreToolUse Bash guard, refuses an unbounded recursive search or size walk of the whole disk,
# the home folder or a huge tree in it; only the registered chief passes. A shell fed a heredoc or here-string has that text judged too.
#
# Refused: find, gfind, bfs, fd, fdfind, rg, grep/egrep/fgrep/ugrep/ug with -r or -R, rgrep, du, ls -R and tree whose root
# is /, $HOME, ~/.claude, ~/.cache, ~/himmel_tmp, ~/.t3, ~/.local/share, ~/.local/state or a folder above one of them,
# and that carry no depth bound of 2 or less. du and ls -R are refused at any depth: du reads the whole tree to add it up.
# Passed: a root deeper than those trees, a depth bound of 2 or less, git grep, qmd.
# Chief: the hook input's session is the T3 thread of the active chief registered for this checkout's repo, with one
# agent above the hook (t3m_caller_is_chief, chief_nearest_ok). A subagent call (agent_id) never is, and no per-call
# variable moves it; like guard-chief-ctl-role.sh it trusts the chief registry and the T3 database.
# A workflow guard: input it cannot parse is allowed. Exit 0 allows, exit 2 denies. bash 3.2-safe.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
export LC_ALL=C

HOOK_SELF=${BASH_SOURCE[0]}
HERE=${HOOK_SELF%/*}
[ "$HERE" != "$HOOK_SELF" ] || HERE=.

input=""
IFS= read -r -d '' input 2>/dev/null || true  # swallow-ok: read -d '' returns 1 at EOF on every input; empty input is allowed below
[ -n "$input" ] || exit 0
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-whole-disk-search.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
fields=$(jq -r '(.tool_name // "" | tostring) + "\n" + (.session_id // "" | tostring | gsub("\n"; " ")) + "\n" + (has("agent_id") | tostring) + "\n" + (.tool_input.workdir // .cwd // "" | tostring | gsub("\n"; " ")) + "\n" + (.tool_input.command // "" | tostring)' <<<"$input" 2>/dev/null) || exit 0  # swallow-ok: a workflow guard allows a call it cannot parse
tool=${fields%%$'\n'*}; fields=${fields#*$'\n'}
sid=${fields%%$'\n'*}; fields=${fields#*$'\n'}
subagent=${fields%%$'\n'*}; fields=${fields#*$'\n'}
call_cwd=${fields%%$'\n'*}
cmd=${fields#*$'\n'}

[ "$tool" = Bash ] || exit 0
[ -n "$cmd" ] || exit 0
[ -n "${HOME:-}" ] || exit 0
[ -n "$call_cwd" ] && [ -d "$call_cwd" ] || call_cwd=$PWD
cwd_given=0
if [ "${GUARD_UNWRAP_DEPTH:-0}" -gt 0 ] && [ -n "${GUARD_DISK_CWD:-}" ]; then
    call_cwd=$GUARD_DISK_CWD cwd_given=1
fi

HOME_N=${HOME%/}
too_wide() {
    local t
    [ "$1" = / ] && return 0
    for t in "$HOME_N" "$HOME_N/.claude" "$HOME_N/.cache" "$HOME_N/himmel_tmp" "$HOME_N/.t3" "$HOME_N/.local/share" "$HOME_N/.local/state"; do
        case "$t/" in "$1"/*) return 0 ;; esac
    done
    return 1
}

TOOL_RE='(^|[^A-Za-z0-9_.-])(find|gfind|bfs|fd|fdfind|rg|grep|egrep|fgrep|rgrep|ugrep|ug|du|ls|tree)([^A-Za-z0-9_.-]|$)'
[[ $cmd =~ $TOOL_RE ]] || exit 0
case $cmd in
    */* | *'~'* | *HOME* | *..*) ;;
    *) too_wide "$call_cwd" || exit 0 ;;
esac

# shellcheck source=lib/guard-unwrap.sh
{ [ -r "$HERE/lib/guard-unwrap.sh" ] && . "$HERE/lib/guard-unwrap.sh"; } 2>/dev/null || { echo "block-whole-disk-search: lib/guard-unwrap.sh missing; the guard did not run" >&2; exit 0; }
# The tokenizer reads each heredoc body but keeps only its delimiter. This wrapper keeps the bodies as well, in the
# order the heredocs open: DG_HDB[n] is the body of the n-th heredoc of the command tokenized last.
DG_HDB=()
# shellcheck disable=SC2154,SC2329 # s, i and hd_* are locals of st_tokenize, which calls both functions
if declare -F st_tokenize >/dev/null && declare -F _st_heredocs >/dev/null; then
    eval "_dg_tokenize() $(declare -f st_tokenize | sed 1d)"
    eval "_dg_heredocs() $(declare -f _st_heredocs | sed 1d)"
    st_tokenize() { DG_HDB=(); _dg_tokenize "$@"; }
    _st_heredocs() {
        local dg_from=$i dg_j=$hd_i dg_part dg_line dg_b=''
        _dg_heredocs
        dg_part=${s:dg_from:i-dg_from}
        while [ "$dg_j" -lt "$hd_n" ] && [ -n "$dg_part" ]; do
            dg_line=${dg_part%%$'\n'*}
            case $dg_part in *$'\n'*) dg_part=${dg_part#*$'\n'} ;; *) dg_part='' ;; esac
            [ "${hd_t[dg_j]}" != 1 ] || dg_line=${dg_line#"${dg_line%%[!$'\t']*}"}
            if [ "$dg_line" = "${hd_d[dg_j]}" ]; then
                DG_HDB[dg_j]=$dg_b dg_b='' dg_j=$((dg_j + 1))
            else
                dg_b+=$dg_line$'\n'
            fi
        done
        [ "$dg_j" -ge "$hd_n" ] || DG_HDB[dg_j]=$dg_b
    }
fi
if [[ $cmd == *rtk* ]]; then guard_drop_rtk "$cmd"; cmd=$GU_NO_RTK; fi

NP="" NL=$'\n' GLOBBED="" PIPED=0
# shellcheck disable=SC2016,SC2088 # matches the literal ~ and $HOME words of the command text
norm_path() {
    local w=$1 out="" part
    local -a parts
    case $w in
        '~' | '~/'*) w=$HOME_N${w#\~} ;;
        '$HOME' | '$HOME/'*) w=$HOME_N${w#\$HOME} ;;
        '${HOME}' | '${HOME}/'*) w=$HOME_N${w#\$\{HOME\}} ;;
    esac
    case $w in *'$'* | *'`'* | '~'*) return 1 ;; esac
    case "$NL$GLOBBED" in *"$NL$1$NL"*) ;; *) w=${w//[*?[{]/_} ;; esac
    case $w in *['*?[{']*) w=${w%%['*?[{']*}; case $w in */*) w=${w%/*}; w=${w:-/} ;; *) w=. ;; esac ;; esac
    case $w in
        /*) ;;
        *) [ -n "$base" ] || return 1; w=$base/$w ;;
    esac
    IFS=/ read -r -a parts <<<"$w"
    for part in "${parts[@]+"${parts[@]}"}"; do
        case $part in '' | .) ;; ..) out=${out%/*} ;; *) out=$out/$part ;; esac
    done
    NP=${out:-/}
}

VALUE="" NEEDS=0 SHORT=""
short_opt() {
    local l=${1#-} vs=$2 j=0 c
    VALUE="" NEEDS=0 SHORT=""
    while [ "$j" -lt "${#l}" ]; do
        c=${l:j:1}
        case $vs in
            *"$c"*)
                SHORT=$c
                if [ "$((j + 1))" -lt "${#l}" ]; then VALUE=${l:j+1}; else NEEDS=1; fi
                return 0 ;;
        esac
        j=$((j + 1))
    done
    return 1
}

long_of() { [ "${#1}" -ge 5 ] && case $2 in "$1"*) return 0 ;; esac; return 1; }

shallow() { case $1 in '' | *[!0-9]*) return 1 ;; esac; [ "$((10#$1))" -le 2 ]; }

hit=""
check_tool() {
    local prog=$1 i=0 n a depth="" recur=1 bounded_ok=1 named=0 v fdbase=""
    shift
    local -a args=("$@") pos=() roots=()
    n=${#args[@]}
    case $prog in
        find | gfind | bfs)
            while [ "$i" -lt "$n" ]; do
                case ${args[i]} in -H | -L | -P | -O*) i=$((i + 1)) ;; -D) i=$((i + 2)) ;; --) i=$((i + 1)); break ;; *) break ;; esac
            done
            while [ "$i" -lt "$n" ]; do
                case ${args[i]} in -* | '(' | '!' | ')' | ',') break ;; esac
                roots[${#roots[@]}]=${args[i]}; i=$((i + 1))
            done
            while [ "$i" -lt "$n" ]; do
                case ${args[i]} in
                    -maxdepth) depth=${args[i + 1]:-} ;;
                    -exec | -execdir | -ok | -okdir)
                        while [ "$i" -lt "$n" ] && [ "${args[i]}" != ';' ] && { [ "${args[i]}" != + ] || [ "${args[i - 1]}" != '{}' ]; }; do i=$((i + 1)); done ;;
                esac
                i=$((i + 1))
            done
            [ "${#roots[@]}" -gt 0 ] || roots=(.) ;;
        fd | fdfind)
            while [ "$i" -lt "$n" ]; do
                a=${args[i]}
                case $a in
                    -x | -X | --exec | --exec-batch) break ;;
                    --) pos+=("${args[@]:i+1}"); break ;;
                    --max-depth=* | --maxdepth=* | --exact-depth=*) depth=${a#*=} ;;
                    --max-depth | --maxdepth | --exact-depth) depth=${args[i + 1]:-}; i=$((i + 1)) ;;
                    --search-path=*) roots[${#roots[@]}]=${a#*=}; named=1 ;;
                    --search-path) roots[${#roots[@]}]=${args[i + 1]:-}; named=1; i=$((i + 1)) ;;
                    --base-directory=*) fdbase=${a#*=} ;;
                    --base-directory) fdbase=${args[i + 1]:-}; i=$((i + 1)) ;;
                    --*=*) ;;
                    --extension | --type | --exclude | --size | --threads | --color | --owner | --changed-within | --changed-before | --change-newer-than | --change-older-than | --newer | --older | --ignore-file | --max-results | --batch-size | --path-separator | --format | --min-depth | --and | --hyperlink) i=$((i + 1)) ;;
                    --*) ;;
                    -?*)
                        if short_opt "$a" etESjcdoC; then
                            v=$VALUE
                            if [ "$NEEDS" = 1 ]; then v=${args[i + 1]:-}; i=$((i + 1)); fi
                            case $SHORT in d) depth=$v ;; C) fdbase=$v ;; esac
                        fi ;;
                    *) pos[${#pos[@]}]=$a ;;
                esac
                i=$((i + 1))
            done
            [ "${#pos[@]}" -le 1 ] || roots+=("${pos[@]:1}")
            [ "${#roots[@]}" -gt 0 ] || [ "$named" = 1 ] || roots=(.)
            if [ -n "$fdbase" ]; then
                for i in "${!roots[@]}"; do
                    # shellcheck disable=SC2016 # literal $HOME words of the command text
                    case ${roots[i]} in /* | '~'* | '$HOME'* | '${HOME}'*) ;; *) roots[i]=$fdbase/${roots[i]} ;; esac
                done
            fi ;;
        rg)
            local given=0 files=0
            while [ "$i" -lt "$n" ]; do
                a=${args[i]}
                case $a in
                    --) pos+=("${args[@]:i+1}"); break ;;
                    --type-list | --version | --help | -h | -V) return 0 ;;
                    --files) files=1 ;;
                    --max-depth=* | --maxdepth=*) depth=${a#*=} ;;
                    --max-depth | --maxdepth) depth=${args[i + 1]:-}; i=$((i + 1)) ;;
                    --regexp=* | --file=*) given=1 ;;
                    --regexp | --file) given=1; i=$((i + 1)) ;;
                    --*=*) ;;
                    --glob | --iglob | --type | --type-not | --context | --after-context | --before-context | --max-count | --threads | --max-columns | --encoding | --replace | --max-filesize | --sort | --sortr | --type-add | --type-clear | --pre | --pre-glob | --colors | --color | --path-separator | --engine | --dfa-size-limit | --regex-size-limit | --context-separator | --field-match-separator | --field-context-separator | --hostname-bin | --hyperlink-format | --ignore-file) i=$((i + 1)) ;;
                    --*) ;;
                    -?*)
                        if short_opt "$a" efgtTABCmjMErd; then
                            v=$VALUE
                            if [ "$NEEDS" = 1 ]; then v=${args[i + 1]:-}; i=$((i + 1)); fi
                            case $SHORT in e | f) given=1 ;; d) depth=$v ;; esac
                        fi ;;
                    *) pos[${#pos[@]}]=$a ;;
                esac
                i=$((i + 1))
            done
            if [ "$given" = 1 ] || [ "$files" = 1 ]; then roots=("${pos[@]+"${pos[@]}"}"); elif [ "${#pos[@]}" -gt 1 ]; then roots=("${pos[@]:1}"); fi
            if [ "${#roots[@]}" = 0 ]; then
                [ "$files" = 1 ] || [ "$PIPED" = 0 ] || return 0
                roots=(.)
            fi ;;
        grep | egrep | fgrep | rgrep | ugrep | ug)
            local given=0
            [ "$prog" = rgrep ] || recur=0
            while [ "$i" -lt "$n" ]; do
                a=${args[i]}
                case $a in
                    --) pos+=("${args[@]:i+1}"); break ;;
                    --directories=recurse) recur=1 ;;
                    --max-depth=* | --depth=*) depth=${a#*=}; depth=${depth##*,} ;;
                    --max-depth | --depth) depth=${args[i + 1]:-}; depth=${depth##*,}; i=$((i + 1)) ;;
                    --regexp=* | --file=*) given=1 ;;
                    --regexp | --file) given=1; i=$((i + 1)) ;;
                    --*=*) ;;
                    --directories) [ "${args[i + 1]:-}" != recurse ] || recur=1; i=$((i + 1)) ;;
                    --rec* | --der*) if long_of "$a" --recursive || long_of "$a" --dereference-recursive; then recur=1; fi ;;
                    --max-count | --after-context | --before-context | --context | --devices | --include | --exclude | --exclude-dir | --include-dir | --exclude-from | --label | --color | --colour | --glob | --iglob | --file-type | --file-extension | --file-magic) i=$((i + 1)) ;;
                    --*) ;;
                    -[0-9] | -[0-9][0-9])
                        case $prog in ugrep | ug) depth=${a#-} ;; esac ;;
                    -?*)
                        v=${a#-}
                        if short_opt "$a" efmABCdDgtOMKNJ; then v=${v%%"$SHORT"*}; fi
                        case $v in *[rR]*) recur=1 ;; esac
                        if [ -n "$SHORT" ]; then
                            [ "$NEEDS" = 0 ] || { VALUE=${args[i + 1]:-}; i=$((i + 1)); }
                            case $SHORT in e | f) given=1 ;; d) [ "$VALUE" != recurse ] || recur=1 ;; esac
                        fi ;;
                    *) pos[${#pos[@]}]=$a ;;
                esac
                i=$((i + 1))
            done
            [ "$recur" = 1 ] || return 0
            if [ "$given" = 1 ]; then roots=("${pos[@]+"${pos[@]}"}"); elif [ "${#pos[@]}" -gt 1 ]; then roots=("${pos[@]:1}"); fi
            [ "${#roots[@]}" -gt 0 ] || roots=(.) ;;
        du | ls)
            bounded_ok=0
            [ "$prog" = du ] || recur=0
            while [ "$i" -lt "$n" ]; do
                a=${args[i]}
                case $a in
                    --) pos+=("${args[@]:i+1}"); break ;;
                    --rec*) if long_of "$a" --recursive; then recur=1; fi ;;
                    --*=*) ;;
                    --max-depth | --block-size | --threshold | --exclude | --exclude-from | --time-style | --files0-from | --ignore | --width | --tabsize | --format | --sort | --time | --color | --hide | --quoting-style | --indicator-style) i=$((i + 1)) ;;
                    --*) ;;
                    -?*)
                        v=${a#-}
                        if [ "$prog" = du ]; then
                            short_opt "$a" dBtX && [ "$NEEDS" = 1 ] && i=$((i + 1))
                        else
                            if short_opt "$a" IwT; then v=${v%%"$SHORT"*}; [ "$NEEDS" = 0 ] || i=$((i + 1)); fi
                            case $v in *R*) recur=1 ;; esac
                        fi ;;
                    *) pos[${#pos[@]}]=$a ;;
                esac
                i=$((i + 1))
            done
            [ "$recur" = 1 ] || return 0
            roots=("${pos[@]+"${pos[@]}"}")
            [ "${#roots[@]}" -gt 0 ] || roots=(.) ;;
        tree)
            while [ "$i" -lt "$n" ]; do
                a=${args[i]}
                case $a in
                    --) pos+=("${args[@]:i+1}"); break ;;
                    --*=*) ;;
                    --filelimit | --charset | --sort | --timefmt | --hintro | --houtro) i=$((i + 1)) ;;
                    --*) ;;
                    -?*)
                        if short_opt "$a" LPIoHT; then
                            v=$VALUE
                            if [ "$NEEDS" = 1 ]; then v=${args[i + 1]:-}; i=$((i + 1)); fi
                            [ "$SHORT" != L ] || depth=$v
                        fi ;;
                    *) pos[${#pos[@]}]=$a ;;
                esac
                i=$((i + 1))
            done
            roots=("${pos[@]+"${pos[@]}"}")
            [ "${#roots[@]}" -gt 0 ] || roots=(.) ;;
        *) return 0 ;;
    esac
    if [ "$bounded_ok" = 1 ] && shallow "$depth"; then return 0; fi
    for a in "${roots[@]+"${roots[@]}"}"; do
        norm_path "$a" || continue
        if too_wide "$NP"; then
            hit="$prog $a"
            return 1
        fi
    done
    return 0
}

# stdin_script ARGS... : 0 when a shell given these arguments reads its script from standard input (no -c, no script file, or -s).
stdin_script() {
    local a skip=0 ended=0
    for a in "$@"; do
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        if [ "$ended" = 1 ]; then return 1; fi
        case $a in
            -- | -) ended=1 ;;
            --rcfile | --init-file | -o | +o | -O | +O) skip=1 ;;
            --*) ;;
            -*c*) return 1 ;;
            -*s*) return 0 ;;
            -* | +*) ;;
            *) return 1 ;;
        esac
    done
    return 0
}

base=$call_cwd SEG_CMDS=() SEG_BASES=() IN_BODIES=() IN_BASES=()
case $HOOK_SELF in /*) ;; *) HOOK_SELF=$PWD/$HOOK_SELF; HERE=${HOOK_SELF%/*} ;; esac
cd "$call_cwd" 2>/dev/null || true
MARK="block-whole-disk-search: refused ("
cwd_known=1
[ "${GUARD_UNWRAP_DEPTH:-0}" = 0 ] || [ "$cwd_given" = 1 ] || [ "${GUARD_UNWRAP_CWD:-}" != unknown ] || cwd_known=0
MOVE_RE='(^|[^A-Za-z0-9_-])(cd|pushd|popd)([[:space:]]|$)|[[:space:]]-[A-Za-z]*[CD]|--chdir'
if [ "$cwd_known" = 1 ] && ! [[ $cmd =~ $MOVE_RE ]]; then export GUARD_DISK_CWD=$call_cwd; else export GUARD_DISK_CWD=""; fi
errf=$(mktemp "${TMPDIR:-/tmp}/whole-disk-search.XXXXXX" 2>/dev/null) || errf=/dev/null
[ "$errf" = /dev/null ] || trap 'rm -f "$errf"' EXIT
if ! guard_unwrap "$HOOK_SELF" "$cmd" 2>"$errf" && [ "$errf" != /dev/null ]; then
    err=$(cat "$errf")
    case $err in *"$MARK"*) hit=${err#*"$MARK"}; hit=${hit%%)*} ;; esac
fi
CD_RE='(^|[^A-Za-z0-9_-])(cd|pushd)([[:space:]]|$)'
if [ "$GU_CWD_UNKNOWN" = 1 ] && [ "$cwd_given" = 0 ] && ! [[ $cmd =~ $CD_RE ]]; then base=""; fi

if [ -z "$hit" ] && [ "$GU_TOKENIZED" = 1 ]; then
    HD_ORD=() o=0 k=0
    while [ "$k" -lt "$ST_N" ]; do
        case ${ST_RO[k]:-} in '<<' | '<<-' | [0-9]'<<' | [0-9]'<<-') HD_ORD[k]=$o o=$((o + 1)) ;; esac
        k=$((k + 1))
    done
    s=0 kept=()
    while [ "$s" -lt "$ST_NSEG" ]; do
        [ "$s" = 0 ] || case ${ST_SEP[s - 1]} in
            '(' | \$\( | '<(' | '>(') kept[${#kept[@]}]=$base ;;
            ')') [ "${#kept[@]}" = 0 ] || { base=${kept[${#kept[@]} - 1]}; unset 'kept[${#kept[@]}-1]'; } ;;
        esac
        idx=()
        read -r -a idx <<<"${GU_SW[s]:-}"
        core=${GU_CORE[s]:-0}
        if [ "${GU_LOOKUP[s]:-0}" = 0 ] && [ "${#idx[@]}" -gt "$core" ] && [[ ${ST_W[idx[core]]} =~ ^(cd|pushd)$ ]]; then
            a=${ST_W[idx[core + 1]]:-}
            [ "$a" != -- ] || a=${ST_W[idx[core + 2]]:-}
            case $a in
                '') base=$HOME_N ;;
                -*) base="" ;;
                *) if norm_path "$a"; then base=$NP; else base=""; fi ;;
            esac
        elif [ "${GU_LOOKUP[s]:-0}" = 0 ] && [ "${#idx[@]}" -gt "$core" ]; then
            words=() GLOBBED=""
            for k in "${idx[@]:core}"; do
                words[${#words[@]}]=${ST_W[k]}
                [ "${ST_G[k]}" != 1 ] || GLOBBED="$GLOBBED${ST_W[k]}$NL"
            done
            PIPED=0
            [ "$s" = 0 ] || case ${ST_SEP[s - 1]} in '|' | '|&') PIPED=1 ;; esac
            for k in ${GU_SR[s]:-}; do case ${ST_RO[k]} in '<' | '0<' | '<<' | '<<-' | '<<<' | '<>') PIPED=1 ;; esac; done
            check_tool "${words[0]##*/}" "${words[@]:1}" || break
            if [ "$GU_CWD_UNKNOWN" = 1 ] && [ -n "$base" ] && [[ $cmd =~ $CD_RE ]]; then
                SEG_CMDS[${#SEG_CMDS[@]}]=$(printf '%q ' "${words[@]}") SEG_BASES[${#SEG_BASES[@]}]=$base
            fi
            if [[ ${words[0]##*/} =~ ^(bash|sh|zsh|dash|ksh)$ ]] && stdin_script "${words[@]:1}"; then
                last=""
                for k in ${GU_SR[s]:-}; do
                    case ${ST_RO[k]}${ST_W[k]} in '<&0' | '0<&0') continue ;; esac
                    case ${ST_RO[k]} in '<' | '0<' | '<&' | '0<&' | '<>' | '0<>' | '<<' | '<<-' | '0<<' | '0<<-' | '<<<' | '0<<<') last=$k ;; esac
                done
                [ -z "$last" ] || case ${ST_RO[last]} in
                    *'<<<') IN_BODIES[${#IN_BODIES[@]}]=${ST_W[last]} IN_BASES[${#IN_BASES[@]}]=$base ;;
                    *'<<' | *'<<-') IN_BODIES[${#IN_BODIES[@]}]=${DG_HDB[HD_ORD[last]]:-} IN_BASES[${#IN_BASES[@]}]=$base ;;
                esac
            fi
        fi
        s=$((s + 1))
    done
fi
s=0
while [ -z "$hit" ] && [ "$errf" != /dev/null ] && [ "$s" -lt "${#SEG_CMDS[@]}" ]; do
    if ! GUARD_DISK_CWD=${SEG_BASES[s]} guard_unwrap "$HOOK_SELF" "${SEG_CMDS[s]}" 2>"$errf"; then
        err=$(cat "$errf")
        case $err in *"$MARK"*) hit=${err#*"$MARK"}; hit=${hit%%)*} ;; esac
    fi
    s=$((s + 1))
done

judge_stdin() {
    local err uc=""
    [ -n "$1" ] || return 0
    [ -n "$2" ] || uc=unknown
    err=$(jq -cn --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}' | GUARD_UNWRAP_DEPTH=$((${GUARD_UNWRAP_DEPTH:-0} + 1)) GUARD_UNWRAP_CWD=$uc GUARD_DISK_CWD=$2 "${BASH:-bash}" "$HOOK_SELF" 2>&1 >/dev/null)
    case $err in *"$MARK"*) hit=${err#*"$MARK"}; hit=${hit%%)*}; return 1 ;; esac
    return 0
}
s=0
while [ -z "$hit" ] && [ "${GUARD_UNWRAP_DEPTH:-0}" -lt 8 ] && [ "$s" -lt "${#IN_BODIES[@]}" ]; do
    judge_stdin "${IN_BODIES[s]}" "${IN_BASES[s]}"
    s=$((s + 1))
done

[ -n "$hit" ] || exit 0
if [ "${GUARD_UNWRAP_DEPTH:-0}" != 0 ]; then printf '%s%s)\n' "$MARK" "$hit" >&2; exit 2; fi

is_chief() {
    [ -n "$sid" ] && [ "$subagent" = false ] || return 1
    { [ -r "$HERE/../lib/go-gate.sh" ] && . "$HERE/../lib/go-gate.sh"; } 2>/dev/null || return 1
    { [ -r "$HERE/t3-maintainer-lib.sh" ] && . "$HERE/t3-maintainer-lib.sh"; } 2>/dev/null || return 1
    declare -F chief_nearest_ok >/dev/null 2>&1 && declare -F t3m_caller_is_chief >/dev/null 2>&1 || return 1
    t3m_caller_is_chief "$(chief_nearest_ok)" "$sid" "$HERE/../.."
}
is_chief && exit 0

reason="$MARK$hit). An unbounded recursive search or size walk of the whole disk, the home folder or a huge tree in it (~/.claude, ~/.cache, ~/himmel_tmp, ~/.t3, ~/.local/share, ~/.local/state) runs for minutes at full CPU and slows every session. Instead: git grep in a checkout; qmd for notes (bash scripts/lib/qmd-bounded.sh query -c <name> \"<question>\"); -maxdepth 2 or less (fd or rg --max-depth 2, tree -L 2); a narrower folder, such as one worktree; to find who writes the disk, /proc/<pid>/io. du and ls -R walk the whole tree at any depth, so give them a narrower folder. Only the registered chief may run such a walk: a worker that truly needs one asks its chief."
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$(jq -Rn --arg r "$reason" '$r')"
printf '%s\n' "$reason" >&2
exit 2
