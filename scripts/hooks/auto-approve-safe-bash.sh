#!/usr/bin/env bash
# PreToolUse Bash auto-approve gateway.
#
# WHY: Claude Code's static permission matcher REFUSES to consult the
# `allow` list whenever a Bash command contains shell variable expansion
# (`$t`), command substitution `$(…)`, backticks, or compound operators
# (`| && || ; &` / redirects) — surfaced as "Contains simple_expansion".
# So even a fully-allow-listed binary (`node *`, `grep *`) prompts the
# moment it is wrapped in a loop or pipe. Interactive that just nags; in
# headless/auto it HANGS then aborts → needs an operator. No amount of
# allow-list tuning fixes it: the matcher bails BEFORE reading the rules.
#
# This hook reads the FULL literal command and returns an explicit
# permissionDecision:"allow" for a curated set of read-only / inspection
# commands — which works DESPITE expansion because the hook sees the text
# and decides itself, bypassing the matcher's bail-out.
#
# CONTRACT — inverted vs the block-* hooks; read carefully:
#   * NEVER blocks (exit-2). ALMOST NEVER denies — the one carve-out below
#     emits an explicit permissionDecision:"deny", never an exit-2 block, and
#     even that is a single narrow shape. Otherwise it stays silent and the
#     command falls through to the normal permission flow (prompt in
#     interactive, abort in headless) — identical to this hook not
#     existing. It therefore FAILS OPEN: missing jq, unparseable input,
#     anything-not-provably-safe → silent `exit 0`, no decision emitted.
#   * It only ever EMITS "allow" — with exactly ONE documented DENY
#     carve-out: a root-anchored `find` with no `-maxdepth`
#     anywhere in its segment (e.g. `find / -iname x`, `find C:\ -name x`,
#     `find $HOME -name x`). WHY a deny and not silence: this hook exists
#     because the fall-through prompt is unattended in headless/cadence
#     sessions — but that only makes the walker WORSE, not safer, since an
#     orphaned whole-disk `find` outlives its dead parent (specimen: 20+ min,
#     pinned a saturated spawn path). The shape is never legitimate without
#     `-maxdepth`, so it is denied outright rather than left to a prompt
#     nobody is there to answer. Single-run bypass: `FIND_ROOTWALK_OK=1` set
#     in the LAUNCHING shell (see segment_is_rootwalk_find below).
#   * The existing destructive deny-list and the block-* deny hooks remain
#     the hard backstop: per CC docs a deny rule and an exit-2 hook WIN over
#     a hook "allow". So auto-approving `cat *`/`grep *` here cannot defeat
#     block-read-secrets (that hook exits 2 on a secret read; its decision
#     takes precedence).
#
# SAFETY MODEL — a command is auto-approved ONLY when ALL hold:
#   1. No command/process substitution: no `$(`  `` ` ``  `<(`  `>(`.
#   2. No interpreter shell-out tell: no `system(` `popen(` `exec(`.
#   3. No output redirect to a real file (`>`/`>>`); only `>/dev/null`
#      and fd-dups (`2>&1`) are tolerated. (We never auto-approve writing
#      a file. Reading via `<` is fine.)
#   4. Every sub-command (split on | && || ; & / newline) resolves — after
#      skipping shell keywords, redirects and leading VAR=val assignments —
#      to a binary that is either in the read-only safe set below, or
#      `git <read-subcommand>`, `gh <read-subcommand>`, or the dogfooded
#      Jira CLI (`node …/scripts/jira/dist/index.js …`, operator
#      allow-listed in .claude/settings.json). The jira CLI alone may also
#      carry a bare literal `JIRA_PROJECT_KEY=<KEY>` prefix.
#   The ONE non-read exception: a lone `queue-lock.sh` lock verb
#   (`[HANDOVER_DIR=<root>] bash scripts/handover/queue-lock.sh <verb> …`,
#   literal args) is approved ONLY as the whole command — see
#   segment_is_queue_lock. It is never one segment of a compound.
#   The second: /pr-check step 3.6's `impacted-suites.sh`
#   literal, whole command only and only on the anchor's bytes — see
#   cmd_is_impacted_suites.
#   Variable expansion in ARGUMENTS (`cat $f`, `… get $t`) is fine — the
#   binary (argv[0]) is still a literal so we know what runs. If the binary
#   ITSELF is a variable (`$cmd …`) it is not in the safe set → falls
#   through. That is the simple_expansion case we deliberately approve:
#   the risk is the binary, not the loop variable. EXCEPTION:
#   for the six write-guarded verbs (find, sort, xxd, tree, base64, file),
#   an unquoted brace/parameter expansion OR an unquoted glob (`*`, `?`,
#   `[`) anywhere in the segment falls through instead — any of those could
#   hide the write/delete/exec flag the guard is checking argv words for.
#   a brace expansion (unquoted `{a,b}` / `{a..b}`) in ANY word
#   of ANY segment falls through for every binary — one central refusal
#   before all allow arms (see word_has_brace_expansion).
#
# Known residual (accepted; gate targets accidental hangs, not a determined
# attacker — the deny-list + block-* hooks are the security backstop):
#   * Quoted operators (`grep "a|b" f`) over-split into segments and may
#     fall through to a prompt. That errs SAFE (prompt), never toward a
#     wrong approval.
#
# No bypass env var for the ALLOW side — there is nothing to bypass (grants
# only). The one DENY carve-out (above) has its own bypass:
# FIND_ROOTWALK_OK=1 in the launching shell.
# To DISABLE the hook entirely, comment it out in .claude/settings.json.
#
# bash 3.2-compatible (no mapfile / associative arrays).
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -uo pipefail

export LC_COLLATE=C
[ -z "${LC_ALL+x}" ] || export LC_ALL=C

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "auto-approve-safe-bash.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
is_safe_bin() {
    case "$1" in
        cat|tac|head|tail|nl|fold|column|less|more|most) return 0 ;;
        grep|egrep|fgrep|rg|ripgrep|ag)                  return 0 ;;
        cut|tr|sort|uniq|comm|join|paste|wc)             return 0 ;;
        jq)                                              return 0 ;;
        xxd|od|hexdump|strings|file|base64)              return 0 ;;
        ls|find|tree|stat|du|df|realpath|readlink|basename|dirname|pwd) return 0 ;;
        cd|pushd|popd)                                   return 0 ;;
        echo|printf|date|seq|true|false|test|'['|read|:) return 0 ;;
        diff|cmp|cksum|md5sum|sha1sum|sha256sum)         return 0 ;;
        which|type|printenv)                             return 0 ;;
    esac
    return 1
}

cook_argv_words() {
    local w i=0
    CW=()
    CW_GLOB=0
    CW_FIRST_GLOB=999999
    for w in "$@"; do
        shell_word_value "$w" || return 1
        case "$w" in '*'*|'?'*|'['*) return 1 ;; esac
        if [ "$SW_HAS_UNQUOTED_GLOB" = 1 ]; then
            [ "$CW_GLOB" = 1 ] || CW_FIRST_GLOB=$i
            CW_GLOB=1
            case "$SW_VALUE" in '-'*|'*'*|'?'*|'['*) return 1 ;; esac
        fi
        i=$((i + 1))
        CW+=("$SW_VALUE")
    done
    return 0
}

git_subcmd_is_read() {
    local -a g=("$@")
    local n=${#g[@]} j=1 t
    cook_argv_words "$@" || return 1
    while [ "$j" -lt "$n" ]; do
        t="${g[$j]}"
        case "${CW[$j]}" in
            -c|--config-env|--config-env=*|--exec-path|--exec-path=*) return 1 ;;
            -*) [ "$t" = "${CW[$j]}" ] || return 1 ;;
        esac
        case "$t" in
            --git-dir=*|--work-tree=*|--namespace=*) j=$((j + 1)); continue ;;
            -C|--git-dir|--work-tree|--namespace) j=$((j + 2)); continue ;;
            -p|--paginate|-P|--no-pager|--bare|--no-replace-objects|--no-lazy-fetch|--no-optional-locks|--no-advice|--literal-pathspecs|--glob-pathspecs|--noglob-pathspecs|--icase-pathspecs) j=$((j + 1)); continue ;;
            -*) return 1 ;;
            *) break ;;
        esac
    done
    [ "$j" -ge "$n" ] && return 1
    [ "$CW_FIRST_GLOB" -le "$j" ] && return 1
    case "${g[$j]}" in
        status|log|diff|show|rev-parse|rev-list|describe|blame|annotate|shortlog|\
        ls-files|ls-tree|cat-file|for-each-ref|symbolic-ref|name-rev|\
        merge-base|whatchanged|grep|count-objects|var|show-ref|show-branch|\
        cherry|verify-commit|verify-tag|version) ;;
        *) return 1 ;;
    esac
    if [ "${g[$j]}" = "symbolic-ref" ]; then
        [ "$CW_GLOB" = 1 ] && return 1
        local sj=$((j + 1)) ops=0 w
        while [ "$sj" -lt "$n" ]; do
            w="${CW[$sj]}"
            case "$w" in
                --*) guard_is_long_abbrev "delete" "$w" && return 1 ;;
                -*) case "${w#-}" in *d*) return 1 ;; esac ;;
                *) ops=$((ops + 1)) ;;
            esac
            sj=$((sj + 1))
        done
        [ "$ops" -ge 2 ] && return 1
    fi
    local f
    for f in "${CW[@]}"; do
        case "$f" in
            --text) ;;
            --*)
                guard_is_long_abbrev "output" "$f" && return 1
                guard_is_long_abbrev "open-files-in-pager" "$f" && return 1
                guard_is_long_abbrev "ext-diff" "$f" && return 1
                guard_is_long_abbrev "textconv" "$f" && return 1
                guard_is_long_abbrev "filters" "$f" && return 1 ;;
            -*)
                case "${f#-}" in *O*) return 1 ;; esac ;;
        esac
    done
    return 0
}

git_push_force_with_lease_is_safe() {
    local -a g=("$@")
    local n=${#g[@]} j=1 t
    cook_argv_words "$@" || return 1
    [ "$CW_GLOB" = 1 ] && return 1
    while [ "$j" -lt "$n" ]; do
        t="${g[$j]}"
        case "${CW[$j]}" in
            -c|--config-env|--config-env=*|--exec-path|--exec-path=*) return 1 ;;
            -*) [ "$t" = "${CW[$j]}" ] || return 1 ;;
        esac
        case "$t" in
            --git-dir=*|--work-tree=*|--namespace=*) j=$((j + 1)); continue ;;
            -C|--git-dir|--work-tree|--namespace) j=$((j + 2)); continue ;;
            -p|--paginate|-P|--no-pager|--bare|--no-replace-objects|--no-lazy-fetch|--no-optional-locks|--no-advice|--literal-pathspecs|--glob-pathspecs|--noglob-pathspecs|--icase-pathspecs) j=$((j + 1)); continue ;;
            -*) return 1 ;;
            *) break ;;
        esac
    done
    [ "$j" -ge "$n" ] && return 1
    [ "${g[$j]}" = "push" ] || return 1
    local has_lease=0 has_bare_force=0 targets_main=0 k m=$((j + 1))
    while [ "$m" -lt "$n" ]; do
        case "${g[$m]}" in
            --force-with-lease|--force-with-lease=*) has_lease=1 ;;
        esac
        k="${CW[$m]}"
        m=$((m + 1))
        case "$k" in
            --force-with-lease|--force-with-lease=*) ;;
            --*) guard_is_long_abbrev "force" "$k" && has_bare_force=1 ;;
            -*)  case "${k#-}" in *f*) has_bare_force=1 ;; esac ;;
        esac
        case "$k" in
            main|+main|origin/main|+origin/main|refs/heads/main|+refs/heads/main|\
            *:main|*:refs/heads/main|main:*|\
            master|+master|origin/master|+origin/master|refs/heads/master|+refs/heads/master|\
            *:master|*:refs/heads/master|master:*) targets_main=1 ;;
        esac
    done
    [ "$has_lease" -eq 1 ]      || return 1
    [ "$has_bare_force" -eq 1 ] && return 1
    [ "$targets_main" -eq 1 ]   && return 1
    local br
    br=$(git rev-parse --abbrev-ref HEAD 2>/dev/null) || return 1
    case "$br" in
        ''|HEAD|main|master) return 1 ;;
    esac
    return 0
}

gh_subcmd_is_read() {
    local -a g=("$@")
    local n=${#g[@]} j=1 k
    cook_argv_words "$@" || return 1
    for k in "${CW[@]}"; do
        case "$k" in
            --*) guard_is_long_abbrev "web" "$k" && return 1 ;;
            -*)  case "${k#-}" in *w*) return 1 ;; esac ;;
        esac
    done
    local grp="${g[$j]:-}"
    case "$grp" in -*) return 1 ;; esac
    k=$((j + 1))
    case "${g[$k]:-}" in -*) return 1 ;; esac
    local verb="${g[$k]:-}"
    case "$grp" in
        pr)       case "$verb" in view|list|diff|checks|status) return 0 ;; esac ;;
        issue)    case "$verb" in view|list|status) return 0 ;; esac ;;
        repo)     case "$verb" in view|list) return 0 ;; esac ;;
        release)  case "$verb" in view|list) return 0 ;; esac ;;
        run)      case "$verb" in view|list) return 0 ;; esac ;;
        workflow) case "$verb" in view|list) return 0 ;; esac ;;
        label)    case "$verb" in list) return 0 ;; esac ;;
        auth)     case "$verb" in status) return 0 ;; esac ;;
    esac
    return 1
}

split_bytes() {
    local c k=0
    SC=()
    while [ "$k" -lt "$2" ] && IFS= read -r -d '' -n1 c; do
        SC[k]=$c; k=$((k + 1))
    done <<<"$1"
}

tokenize_seg_words() {
    local s="$1" n i c nx st word have LC_ALL=C
    local -a SC
    n=${#s}; i=0; st=0; word=""; have=0; RB_TOKENS=()
    split_bytes "$s" "$n"
    while [ "$i" -lt "$n" ]; do
        c="${SC[i]-}"
        if [ "$st" = 1 ]; then
            word+="$c"; have=1
            [ "$c" = "'" ] && st=0
            i=$((i + 1)); continue
        fi
        if [ "$st" = 2 ]; then
            if [ "$c" = "\\" ]; then
                nx="${SC[i + 1]-}"
                word+="$c$nx"; have=1; i=$((i + 2)); continue
            fi
            word+="$c"; have=1
            [ "$c" = '"' ] && st=0
            i=$((i + 1)); continue
        fi
        case "$c" in
            "'") st=1; word+="$c"; have=1 ;;
            '"') st=2; word+="$c"; have=1 ;;
            "\\")
                nx="${SC[i + 1]-}"
                case "$nx" in " "|$'\t'|$'\n'|$'\r') word+="$c"; have=1; i=$((i + 1)); continue ;; esac
                word+="$c$nx"; have=1; i=$((i + 2)); continue ;;
            $'\r')
                if [ "${TOK_CR_WORD:-0}" = 1 ]; then
                    word+="$c"; have=1
                elif [ "$have" -eq 1 ]; then
                    RB_TOKENS+=("$word"); word=""; have=0
                fi ;;
            " "|$'\t'|$'\n')
                if [ "$have" -eq 1 ]; then
                    RB_TOKENS+=("$word"); word=""; have=0
                fi ;;
            *) word+="$c"; have=1 ;;
        esac
        i=$((i + 1))
    done
    [ "$st" = 0 ] || return 1
    [ "$have" -eq 0 ] || RB_TOKENS+=("$word")
    return 0
}

# shellcheck disable=SC2016 # every variable spelling below is inspected literally; nothing is expanded
shell_word_value() {
    local s="$1" n i c nx st=0 bd=0 bf=0 LC_ALL=C
    local -a SC
    n=${#s}; i=0; SW_VALUE=""; SW_EXPANDS_HOME=0; SW_EXPANDS_TILDE=0; SW_HAS_UNQUOTED_GLOB=0
    split_bytes "$s" "$n"
    while [ "$i" -lt "$n" ]; do
        c="${SC[i]-}"
        if [ "$st" = 1 ]; then
            if [ "$c" = "'" ]; then st=0; else SW_VALUE+="$c"; fi
            i=$((i + 1)); continue
        fi
        if [ "$st" = 0 ] && [ "$c" = '$' ]; then
            nx="${SC[i + 1]-}"
            case "$nx" in "'"|'"') return 1 ;; esac
        fi
        case "$c" in
            "'")
                [ "$st" = 0 ] && { st=1; i=$((i + 1)); continue; } ;;
            '"')
                if [ "$st" = 2 ]; then st=0; else st=2; fi
                i=$((i + 1)); continue ;;
            "\\")
                nx="${SC[i + 1]-}"
                if [ "$st" = 0 ]; then
                    if [ -z "$nx" ]; then
                        SW_VALUE+="$c"; i=$((i + 1)); continue
                    fi
                    SW_VALUE+="$nx"; i=$((i + 2)); continue
                fi
                case "$nx" in
                    '$'|'`'|'"'|"\\") SW_VALUE+="$nx"; i=$((i + 2)); continue ;;
                esac ;;
        esac
        if [ "$st" = 0 ]; then
            case "$c" in
                '{') bd=$((bd + 1)) ;;
                '}')
                    if [ "$bd" -gt 0 ]; then
                        bd=$((bd - 1))
                        [ "$bf" = 1 ] && return 1
                    fi ;;
                ',') [ "$bd" -gt 0 ] && bf=1 ;;
                '.') [ "$bd" -gt 0 ] && [ "${SC[i + 1]-}" = '.' ] && bf=1 ;;
                '*'|'?'|'[') SW_HAS_UNQUOTED_GLOB=1 ;;
            esac
        fi
        if [ "$c" = '~' ] && [ "$st" = 0 ] && [ "$i" -eq 0 ]; then
            case "${SC[i + 1]-}" in ''|'/'|"'"|'"') SW_EXPANDS_TILDE=1 ;; esac
        fi
        if [ "$c" = '$' ]; then
            nx="${SC[i + 1]-}"
            if [ "$nx" = '(' ]; then
                SW_VALUE+="$c"; i=$((i + 1)); continue
            fi
            if [ "${s:$i:14}" = '${USERPROFILE}' ]; then
                SW_VALUE+=""'${USERPROFILE}'; SW_EXPANDS_HOME=1
                i=$((i + 14)); continue
            fi
            if [ "${s:$i:12}" = '$USERPROFILE' ]; then
                case "${SC[i + 12]-}" in
                    [A-Za-z0-9_]) ;;
                    *)
                        SW_VALUE+=""'$USERPROFILE'; SW_EXPANDS_HOME=1
                        i=$((i + 12)); continue ;;
                esac
            fi
            if [ "${s:$i:7}" = '${HOME}' ]; then
                SW_VALUE+=""'${HOME}'; SW_EXPANDS_HOME=1
                i=$((i + 7)); continue
            fi
            if [ "${s:$i:5}" = '$HOME' ]; then
                case "${SC[i + 5]-}" in
                    [A-Za-z0-9_]) ;;
                    *)
                        SW_VALUE+=""'$HOME'; SW_EXPANDS_HOME=1
                        i=$((i + 5)); continue ;;
                esac
            fi
            return 1
        fi
        SW_VALUE+="$c"; i=$((i + 1))
    done
    [ "$st" = 0 ]
}

word_has_brace_expansion() {
    local s="$1" n i=0 c st=0 bd=0 bf=0 LC_ALL=C
    local -a SC
    n=${#s}
    split_bytes "$s" "$n"
    while [ "$i" -lt "$n" ]; do
        c="${SC[i]-}"
        if [ "$st" = 1 ]; then
            [ "$c" = "'" ] && st=0
            i=$((i + 1)); continue
        fi
        if [ "$st" = 2 ]; then
            case "$c" in
                "\\") i=$((i + 2)); continue ;;
                '"') st=0 ;;
            esac
            i=$((i + 1)); continue
        fi
        case "$c" in
            "'") st=1 ;;
            '"') st=2 ;;
            "\\") i=$((i + 2)); continue ;;
            ' '|$'\t'|$'\n') bd=0; bf=0 ;;
            '{') bd=$((bd + 1)) ;;
            '}')
                if [ "$bd" -gt 0 ]; then
                    bd=$((bd - 1))
                    [ "$bf" = 1 ] && return 0
                fi ;;
            ',') [ "$bd" -gt 0 ] && bf=1 ;;
            '.') [ "$bd" -gt 0 ] && [ "${SC[i + 1]-}" = '.' ] && bf=1 ;;
        esac
        i=$((i + 1))
    done
    return 1
}

resolve_seg_binary() {
    tokenize_seg_words "$1" || { RB_TOKENS=(); RB_BIN=""; RB_IDX=-1; RB_JIRA_KEY=0; RB_STATUS=unsafe; return 0; }
    local -a a=("${RB_TOKENS[@]}")
    RB_BIN=""; RB_IDX=-1; RB_JIRA_KEY=0
    local n=${#a[@]}
    if [ "$n" -eq 0 ]; then RB_STATUS=empty; return 0; fi
    local i=0 t
    while [ "$i" -lt "$n" ]; do
        t="${a[$i]}"
        case "$t" in
            ''|'('|')'|'{'|'}'|'!'|do|then|else|elif|done|fi|'esac'|';;')
                i=$((i + 1)); continue ;;
            if|while|until)
                i=$((i + 1)); continue ;;
            for|select)
                RB_STATUS=safe; return 0 ;;
            case)
                RB_STATUS=unsafe; return 0 ;;
            '<'|'>'|'>>'|'<<'|'<<<'|'&>'|'&>>'|'2>'|'1>'|'2>>'|'<&'|'>&')
                i=$((i + 2)); continue ;;
            [0-9]'>'*|[0-9]'<'*|'>'*|'<'*|'&>'*)
                i=$((i + 1)); continue ;;
            [A-Za-z_]*=*)
                case "$t" in
                    LANG=*|LANGUAGE=*|LC_[A-Z]*=*|TZ=*) i=$((i + 1)); continue ;;
                esac
                if [[ "$t" =~ ^JIRA_PROJECT_KEY=[A-Z][A-Z0-9_]*$ ]]; then
                    RB_JIRA_KEY=1; i=$((i + 1)); continue
                fi
                RB_STATUS=unsafe; return 0 ;;
            *) break ;;
        esac
    done
    if [ "$i" -ge "$n" ]; then RB_STATUS=safe; return 0; fi
    local bin="${a[$i]}"
    bin="${bin#(}"; bin="${bin#\{}"
    shell_word_value "$bin" || { RB_STATUS=unsafe; return 0; }
    bin="$SW_VALUE"
    if [ -z "$bin" ]; then RB_STATUS=safe; return 0; fi
    RB_STATUS=bin; RB_BIN="$bin"; RB_IDX="$i"
}

is_root_anchor() {
    local u expands_home expands_tilde
    shell_word_value "$1" || return 1
    u="$SW_VALUE"; expands_home="$SW_EXPANDS_HOME"; expands_tilde="$SW_EXPANDS_TILDE"
    u=$(printf '%s' "$u" | sed -E 's@/+@/@g; s@/\.(/)?$@/@; s@\\+@\\@g')
    # shellcheck disable=SC2016,SC2088 # literal match patterns (this segment's
    case "$u" in
        /|//)                     return 0 ;;
        /[A-Za-z]|/[A-Za-z]/)     return 0 ;;
        [A-Za-z]:|[A-Za-z]:\\|[A-Za-z]:/) return 0 ;;
        '%USERPROFILE%'|"%USERPROFILE%\\"|'%USERPROFILE%/') return 0 ;;
    esac
    if [ "$expands_tilde" -eq 1 ]; then
        # shellcheck disable=SC2088 # literal cooked forms, expansion was tracked from the raw word
        case "$u" in '~'|'~/') return 0 ;; esac
    fi
    if [ "$expands_home" -eq 1 ]; then
        # shellcheck disable=SC2016 # literal raw expansion forms, never this hook's environment
        case "$u" in
            '$HOME'|'${HOME}'|'$HOME/'|'${HOME}/'|\
            '$USERPROFILE'|'${USERPROFILE}'|'$USERPROFILE/'|'${USERPROFILE}/'|\
            "\$USERPROFILE\\"|"\${USERPROFILE}\\") return 0 ;;
        esac
    fi
    return 1
}

path_textually_resolves_to_root() {
    local path="$1" part idx
    local -a parts stack=()
    case "$path" in /*) ;; *) return 1 ;; esac
    IFS='/' read -ra parts <<< "$path"
    for part in "${parts[@]}"; do
        case "$part" in
            ''|'.') ;;
            '..')
                if [ "${#stack[@]}" -gt 0 ]; then
                    idx=$((${#stack[@]} - 1)); unset "stack[$idx]"
                fi ;;
            *) stack+=("$part") ;;
        esac
    done
    [ "${#stack[@]}" -eq 0 ]
}

brace_word_is_rootwalk() {
    local w="$1" inner part
    case "$w" in '{'*'}') ;; *) return 1 ;; esac
    inner="${w#\{}"; inner="${inner%\}}"
    case "$inner" in *'{'*|*'}'*) return 1 ;; esac
    local IFS=',' norm
    for part in $inner; do
        case "$part" in
            '') ;;
            *[!/]*)
                norm=$(printf '%s' "$part" | sed -E 's@/+@/@g; s@/\.(/)?$@/@')
                [ "$norm" = / ] && return 0
                ;;
            *) return 0 ;;
        esac
    done
    return 1
}

segment_is_rootwalk_find() {
    TOK_CR_WORD=1; resolve_seg_binary "$1"; TOK_CR_WORD=0
    [ "$RB_STATUS" = bin ] || return 1
    case "$RB_BIN" in
        find|find.exe|*/find|*/find.exe) ;;
        *) return 1 ;;
    esac
    local -a a=("${RB_TOKENS[@]}")
    local total=${#a[@]} j tok val cooked has_root=0 has_maxdepth=0

    j=$((RB_IDX + 1))
    while [ "$j" -lt "$total" ]; do
        if ! shell_word_value "${a[$j]}"; then
            j=$((j + 1)); continue
        fi
        tok="$SW_VALUE"
        case "$tok" in
            -exec|-execdir|-ok|-okdir)
                j=$((j + 1))
                while [ "$j" -lt "$total" ]; do
                    if ! shell_word_value "${a[$j]}"; then
                        j=$((j + 1)); continue
                    fi
                    case "$SW_VALUE" in
                        ';'|'\;'|'+') j=$((j + 1)); break ;;
                        *) j=$((j + 1)) ;;
                    esac
                done
                continue ;;
        esac
        if [ "$tok" = "-maxdepth" ]; then
            if shell_word_value "${a[$((j + 1))]:-}"; then
                val="$SW_VALUE"
                case "$val" in
                    ''|*[!0-9]*) : ;;
                    *) has_maxdepth=1 ;;
                esac
            fi
        fi
        j=$((j + 1))
    done

    j=$((RB_IDX + 1))
    while [ "$j" -lt "$total" ]; do
        if ! shell_word_value "${a[$j]}"; then
            break
        fi
        tok="$SW_VALUE"
        case "$tok" in
            -H|-L|-P) j=$((j + 1)); continue ;;
            -D)       j=$((j + 2)); continue ;;
            -O*)      j=$((j + 1)); continue ;;
            --)       j=$((j + 1)); continue ;;
            *)        break ;;
        esac
    done
    for tok in "${a[@]:$j}"; do
        if ! shell_word_value "$tok"; then
            brace_word_is_rootwalk "$tok" && has_root=1
            continue
        fi
        cooked="$SW_VALUE"
        case "$cooked" in
            -*|'('|'!') break ;;
        esac
        is_root_anchor "$tok" && has_root=1
        path_textually_resolves_to_root "$cooked" && has_root=1
    done

    [ "$has_root" -eq 1 ] && [ "$has_maxdepth" -eq 0 ]
}

is_redirect_word() {
    [ "$1" = "$2" ] || return 1
    case "$2" in *'<'*|*'>'*) ;; *) return 1 ;; esac
    local pre="${2%%[<>]*}"
    [[ "$pre" =~ ^([0-9]*|&)$ ]]
}

SW_REC=0 SW_UNK=0
SW_CD_UNPROVEN=0 SW_PHYS='' SW_CHAIN_PLAIN=1 SW_SEEN_NONCD=0

sw_note_cd() {
    local t="" tok n=0 phys et=0
    [ "$SW_CHAIN_PLAIN" = 1 ] && [ "$SW_SEEN_NONCD" = 0 ] || { SW_CD_UNPROVEN=1; return 0; }
    for tok in "$@"; do
        case "$tok" in ''|*[!A-Za-z0-9._/~+-]*) SW_CD_UNPROVEN=1; return 0 ;; esac
        case "${tok#\~}" in *'~'*) SW_CD_UNPROVEN=1; return 0 ;; esac
        case "/$tok/" in */../*) SW_CD_UNPROVEN=1; return 0 ;; esac
        shell_word_value "$tok" || { SW_CD_UNPROVEN=1; return 0; }
        case "$tok" in '~'*[\'\"\\]*) SW_CD_UNPROVEN=1; return 0 ;; esac
        case "$SW_VALUE" in -*) SW_CD_UNPROVEN=1; return 0 ;; esac
        t="$SW_VALUE"; n=$((n + 1)); et="$SW_EXPANDS_TILDE"
    done
    [ "$n" -eq 1 ] || { SW_CD_UNPROVEN=1; return 0; }
    [ "$SW_HAS_UNQUOTED_GLOB" = 1 ] && { SW_CD_UNPROVEN=1; return 0; }
    case "$t" in
        '') return 0 ;;
        *..*|-*|*'$'*|'%'*) SW_CD_UNPROVEN=1; return 0 ;;
    esac
    # shellcheck disable=SC2088 # literal `~`, expanded here by hand
    case "$t" in
        '~'|'~/'*) [ "$et" = 1 ] || { SW_CD_UNPROVEN=1; return 0; }
                   t="${HOME:-/nonexistent}${t#\~}" ;;
        '~'*) SW_CD_UNPROVEN=1; return 0 ;;
    esac
    case "$t" in
        *[!./]*) ;;
        *) case "$t" in /*) ;; *) return 0 ;; esac ;;
    esac
    case "$t" in
        /*) if path_textually_resolves_to_root "$t" || is_root_anchor "$t"; then SW_CD_UNPROVEN=1; return 0; fi ;;
    esac
    phys=$(cd -P -- "${SW_PHYS:-${sw_cwd:-.}}" >/dev/null 2>&1 && cd -P -- "$t" >/dev/null 2>&1 && pwd -P) || return 0
    [ -n "$phys" ] || return 0
    SW_PHYS="$phys"
    [ "$phys" = / ] && SW_CD_UNPROVEN=1
    return 0
}

sw_find_walks_unproven_cwd() {
    local -a a=("${RB_TOKENS[@]}")
    local total=${#a[@]} j=$((RB_IDX + 1)) n=0 fraw
    while [ "$j" -lt "$total" ]; do
        shell_word_value "${a[$j]}" || return 0
        case "$SW_VALUE" in
            -H|-L|-P|--|-O*) j=$((j + 1)) ;;
            -D)              j=$((j + 2)) ;;
            *)               break ;;
        esac
    done
    for ((; j < total; j++)); do
        shell_word_value "${a[$j]}" || return 0
        fraw="${a[$j]}"
        case "$SW_VALUE" in -*|'('|'!') break ;; esac
        n=$((n + 1))
        case "/$SW_VALUE/" in */../*) return 0 ;; esac
        [ "$SW_CD_UNPROVEN" = 1 ] || continue
        # shellcheck disable=SC2088 # literal `~`, never expanded here
        case "$SW_VALUE" in /*) ;; *) case "$fraw" in '~'|'~/'*) ;; *) return 0 ;; esac ;; esac
    done
    [ "$SW_CD_UNPROVEN" = 1 ] && [ "$n" -eq 0 ]
}

sw_apply_val() {
    case "$1" in
        d) case "$2" in recurse) SW_REC=1 ;; read|skip) ;; *) SW_UNK=1 ;; esac ;;
        D) case "$2" in read|skip) ;; *) SW_UNK=1 ;; esac ;;
        n) case "$2" in ''|*[!0-9]*) SW_UNK=1 ;; esac ;;
    esac
}

segment_walks_root() {
    local base j total tok raw opt k c rest kind vkind=x nov val rl have_e=0 dd=0 vskip=0
    local -a a ops opr
    TOK_CR_WORD=1; resolve_seg_binary "$1"; TOK_CR_WORD=0
    [ "$RB_STATUS" = bin ] || return 1
    base="${RB_BIN##*/}"
    SW_REC=0; SW_UNK=0
    case "$base" in
        du)               SW_REC=1; nov='shckmbxaSlHLPAz0'; val='dBtX'; rl='' ;;
        rg|ripgrep)       SW_REC=1; nov='iSsnNuvwxcHIlLFpaoqzP0b'; val='efgtTmABCjdEMr'; rl='' ;;
        ag)               SW_REC=1; nov='iSsnNuvwxcHlLFQaozfrABCD'; val='gGpmW'; rl='' ;;
        tree)             SW_REC=1; nov='adlfiqNQpugshDFvrtcnCxA'; val='LIPoHT'; rl='' ;;
        ls)               nov='aAcCdFfgGhHiklLmnoprsStuUvxX1'; val=''; rl='R' ;;
        grep|egrep|fgrep) nov='iInvwxcLlqsHhoaEFGPzZbTUV0123456789'; val='efmABCdD'; rl='rR' ;;
        find|find.exe)    sw_find_walks_unproven_cwd; return ;;
        *) return 1 ;;
    esac
    a=("${RB_TOKENS[@]}"); total=${#a[@]}; ops=(); opr=()
    for ((j = RB_IDX + 1; j < total; j++)); do
        raw="${a[$j]}"
        shell_word_value "$raw" || { SW_UNK=1; continue; }
        tok="$SW_VALUE"
        tok="${tok%$'\r'}"
        case "$tok" in *$'\r'*) SW_UNK=1 ;; esac
        if [ "$vskip" -eq 1 ]; then
            vskip=0; sw_apply_val "$vkind" "$tok"
            continue
        fi
        if [ "$dd" -eq 1 ]; then
            is_redirect_word "$raw" "$tok" || { ops+=("$tok"); opr+=("$raw"); }
            continue
        fi
        case "$tok" in
            --) dd=1 ;;
            --*)
                case "$base" in
                    ls) case "$tok" in
                            --recursive) SW_REC=1 ;;
                            --all|--almost-all|--human-readable|--classify|--directory|--reverse|--size|--inode|--dereference|--group-directories-first|--numeric-uid-gid|--color|--color=*|--sort=*|--time-style=*|--format=*|--width=*) ;;
                            *) SW_UNK=1 ;;
                        esac ;;
                    grep|egrep|fgrep) case "$tok" in
                            --recursive|--dereference-recursive|--directories=recurse) SW_REC=1 ;;
                            --directories=read|--directories=skip) ;;
                            --directories) vskip=1; vkind=d ;;
                            --regexp|--file) have_e=1; vskip=1; vkind=x ;;
                            --regexp=*|--file=*) have_e=1 ;;
                            --ignore-case|--no-ignore-case|--invert-match|--word-regexp|--line-regexp|--count|--files-with-matches|--files-without-match|--line-number|--no-messages|--with-filename|--no-filename|--quiet|--silent|--only-matching|--text|--extended-regexp|--fixed-strings|--basic-regexp|--perl-regexp|--null|--color|--color=*|--include=*|--exclude=*|--exclude-dir=*|--max-count=*|--binary-files=*|--after-context=*|--before-context=*|--context=*) ;;
                            *) SW_UNK=1 ;;
                        esac ;;
                    ag) case "$tok" in
                            --depth|--max-count|--width|--workers|--ignore|--ignore-dir|--path-to-ignore|--file-search-regex) vskip=1; vkind=x ;;
                            --depth=*|--max-count=*|--width=*|--workers=*|--ignore=*|--ignore-dir=*|--path-to-ignore=*|--file-search-regex=*|--context=*|--after=*|--before=*) ;;
                            --context|--after|--before|--hidden|--unrestricted|--ignore-case|--smart-case|--case-sensitive|--fixed-strings|--literal|--word-regexp|--invert-match|--count|--files-with-matches|--files-without-matches|--line-numbers|--numbers|--no-numbers|--column|--nocolumn|--color|--nocolor|--heading|--noheading|--stats|--follow|--nofollow|--search-binary|--skip-vcs-ignores|--all-text|--null|--silent|--vimgrep|--debug) ;;
                            *) SW_UNK=1 ;;
                        esac ;;
                    rg|ripgrep) case "$tok" in
                            --files|--type-list) have_e=1 ;;
                            --regexp|--file) have_e=1; vskip=1; vkind=x ;;
                            --regexp=*|--file=*) have_e=1 ;;
                            --glob|--iglob|--type|--type-not|--max-depth|--max-count|--after-context|--before-context|--context|--threads|--replace|--max-filesize|--depth) vskip=1; vkind=x ;;
                            --glob=*|--iglob=*|--type=*|--type-not=*|--max-depth=*|--max-count=*|--after-context=*|--before-context=*|--context=*|--threads=*|--replace=*|--max-filesize=*|--depth=*) ;;
                            --hidden|--no-ignore|--no-ignore-vcs|--ignore-case|--smart-case|--case-sensitive|--line-number|--no-line-number|--count|--files-with-matches|--files-without-match|--fixed-strings|--word-regexp|--invert-match|--no-heading|--heading|--color|--color=*|--no-messages|--follow|--text|--column|--vimgrep|--json|--stats|--quiet|--unrestricted|--only-matching|--null) ;;
                            *) SW_UNK=1 ;;
                        esac ;;
                    tree) case "$tok" in
                            --dirsfirst|--noreport|--prune|--du|--inodes|--device|--gitignore|--matchdirs|--nolinks) ;;
                            --charset|--filelimit|--timefmt|--sort) vskip=1; vkind=x ;;
                            --charset=*|--filelimit=*|--timefmt=*|--sort=*) ;;
                            *) SW_UNK=1 ;;
                        esac ;;
                    du) case "$tok" in
                            --summarize|--human-readable|--total|--apparent-size|--one-file-system|--dereference|--si|--all|--count-links|--separate-dirs|--bytes|--time|--max-depth=*|--block-size=*|--exclude=*|--time=*) ;;
                            *) SW_UNK=1 ;;
                        esac ;;
                esac ;;
            -*)
                opt="${tok#-}"; k=0
                while [ "$k" -lt "${#opt}" ]; do
                    c="${opt:$k:1}"; k=$((k + 1))
                    if [ -n "$rl" ]; then
                        case "$rl" in *"$c"*) SW_REC=1; continue ;; esac
                    fi
                    case "$nov" in *"$c"*) continue ;; esac
                    case "$val" in
                        *"$c"*)
                            kind=x
                            case "$base:$c" in
                                grep:[ef]|egrep:[ef]|fgrep:[ef]|rg:[ef]|ripgrep:[ef]|ag:g) have_e=1 ;;
                                grep:d|egrep:d|fgrep:d) kind=d ;;
                                grep:D|egrep:D|fgrep:D) kind=D ;;
                                grep:[mABC]|egrep:[mABC]|fgrep:[mABC]) kind=n ;;
                            esac
                            rest="${opt:$k}"
                            if [ -n "$rest" ]; then sw_apply_val "$kind" "$rest"; else vskip=1; vkind="$kind"; fi
                            break ;;
                    esac
                    SW_UNK=1; break
                done ;;
            *) is_redirect_word "$raw" "$tok" || { ops+=("$tok"); opr+=("$raw"); } ;;
        esac
    done
    case "$base" in
        grep|egrep|fgrep|rg|ripgrep|ag)
            if [ "$have_e" -eq 0 ] && [ "${#ops[@]}" -gt 0 ]; then
                ops=("${ops[@]:1}"); opr=("${opr[@]:1}")
            fi ;;
    esac
    [ "$SW_UNK" -eq 1 ] && return 0
    [ "$SW_REC" -eq 1 ] || return 1
    [ "$SW_CD_UNPROVEN" = 1 ] && [ "${#ops[@]}" -eq 0 ] && return 0
    for ((j = 0; j < ${#ops[@]}; j++)); do
        tok="${ops[$j]}"; raw="${opr[$j]}"
        case "$raw" in *'*'*|*'?'*|*'['*|*'{'*) return 0 ;; esac
        case "$tok" in *..*) return 0 ;; esac
        # shellcheck disable=SC2088 # a literal ~, never expanded
        case "$raw" in
            '~'|'~/'*) continue ;;
        esac
        case "$tok" in
            '~'*|'$'*|'%'*) return 0 ;;
        esac
        if [ "$SW_CD_UNPROVEN" = 1 ]; then case "$tok" in /*) ;; *) return 0 ;; esac; fi
        path_textually_resolves_to_root "$tok" && return 0
        is_root_anchor "$tok" && return 0
    done
    return 1
}

segment_is_safe() {
    resolve_seg_binary "$1"
    case "$RB_STATUS:$RB_BIN" in bin:cd) ;; *) SW_SEEN_NONCD=1 ;; esac
    if [ "$RB_JIRA_KEY" = 1 ] && { [ "$RB_STATUS" != bin ] || [ "$RB_BIN" != node ]; }; then
        return 1
    fi
    case "$RB_STATUS" in
        empty|safe) return 0 ;;
        unsafe)     return 1 ;;
    esac
    local -a a=("${RB_TOKENS[@]}")
    local n=${#a[@]} i="$RB_IDX" bin="$RB_BIN"

    if segment_walks_root "$1"; then return 1; fi

    local fk
    for fk in "${a[@]:$((i + 1))}"; do
        if shell_word_value "$fk"; then
            case "$SW_VALUE" in *files0-from*|*files-from*) return 1 ;; esac
            case "$bin:$SW_VALUE" in
                du:--?*|wc:--?*|sort:--?*) guard_is_long_abbrev "files0-from" "$SW_VALUE" && return 1 ;;
            esac
        else
            case "$fk" in *files0*|*files-from*) return 1 ;; esac
        fi
    done

    case "$bin" in
        cd)
            case "$1" in *[[:cntrl:]]*) SW_CD_UNPROVEN=1 ;; *) sw_note_cd "${a[@]:$((i + 1))}" ;; esac ;;
        pushd|popd) SW_CD_UNPROVEN=1 ;;
        xxd|uniq)
            TOK_CR_WORD=1; resolve_seg_binary "$1"; TOK_CR_WORD=0
            a=("${RB_TOKENS[@]}"); n=${#a[@]}; i="$RB_IDX"
            for fk in "${a[@]:$((i + 1))}"; do
                case "$fk" in *$'\r'*) return 1 ;; esac
            done ;;
    esac

    if is_safe_bin "$bin"; then
        local k
        case "$bin" in
            find)
                for k in "${a[@]}"; do
                    shell_word_value "$k" || return 1
                    [ "$SW_HAS_UNQUOTED_GLOB" = 1 ] && return 1
                    case "$SW_VALUE" in
                        -exec|-execdir|-ok|-okdir|-delete|-fprint|-fprintf|-fprint0|-fls)
                            return 1 ;;
                    esac
                done ;;
            sort)
                local sdd=0 sskip=0 ssv sln ssc srt=0 ssd0 ssk0 sre='^([0-9]*|&)[<>]+&?$'
                for k in "${a[@]}"; do
                    shell_word_value "$k" || return 1
                    [ "$SW_HAS_UNQUOTED_GLOB" = 1 ] && return 1
                    case "$k" in *'<<'*) return 1 ;; esac
                    case "$k" in *'<'*|*'>'*) is_redirect_word "$k" "$SW_VALUE" || return 1 ;; esac
                    [ "$sdd" = 1 ] && continue
                    ssd0=$sdd ssk0=$sskip
                    ssv=$sskip; sskip=0
                    case "$SW_VALUE" in
                        --) [ "$ssv" = 1 ] || sdd=1 ;;
                        -[!-]*)
                            case "${SW_VALUE#-}" in *o*) return 1 ;; esac
                            ssc=${SW_VALUE#-}
                            while [ -n "$ssc" ]; do
                                case "${ssc:0:1}" in
                                    [kSTty]) [ "${#ssc}" = 1 ] && sskip=1; break ;;
                                esac
                                ssc=${ssc:1}
                            done ;;
                        --*)
                            guard_is_long_abbrev "output" "$SW_VALUE" && return 1
                            guard_is_long_abbrev "compress-program" "$SW_VALUE" && return 1
                            case "$SW_VALUE" in
                                *=*) ;;
                                *) for sln in temporary-directory random-source buffer-size key field-separator files0-from batch-size parallel sort; do
                                       guard_is_long_abbrev "$sln" "$SW_VALUE" && sskip=1
                                   done ;;
                            esac ;;
                    esac
                    if [ "$srt" = 1 ]; then
                        sdd=$ssd0 sskip=$ssk0 srt=0
                    elif is_redirect_word "$k" "$SW_VALUE"; then
                        sdd=$ssd0 sskip=$ssk0
                        [[ "$SW_VALUE" =~ $sre ]] && srt=1
                    fi
                done ;;
            xxd)
                local xops=0
                for k in "${a[@]:$((i + 1))}"; do
                    shell_word_value "$k" || return 1
                    [ "$SW_HAS_UNQUOTED_GLOB" = 1 ] && return 1
                    case "$SW_VALUE" in
                        -*r*) return 1 ;;
                        -*) ;;
                        *) is_redirect_word "$k" "$SW_VALUE" || xops=$((xops + 1)) ;;
                    esac
                done
                [ "$xops" -ge 2 ] && return 1 ;;
            uniq)
                local uops=0 uskip=0 udd=0
                for k in "${a[@]:$((i + 1))}"; do
                    shell_word_value "$k" || return 1
                    [ "$SW_HAS_UNQUOTED_GLOB" = 1 ] && return 1
                    if [ "$uskip" = 1 ]; then uskip=0; continue; fi
                    if [ "$udd" = 1 ]; then uops=$((uops + 1)); continue; fi
                    is_redirect_word "$k" "$SW_VALUE" && continue
                    case "$SW_VALUE" in
                        --) udd=1 ;;
                        --*=*) ;;
                        --*) guard_is_long_abbrev "skip-fields" "$SW_VALUE" && uskip=1
                             guard_is_long_abbrev "skip-chars" "$SW_VALUE" && uskip=1
                             guard_is_long_abbrev "check-chars" "$SW_VALUE" && uskip=1 ;;
                        -?*)
                            case "${SW_VALUE#-}" in
                                *[fsw]) uskip=1 ;;
                            esac ;;
                        *) uops=$((uops + 1)) ;;
                    esac
                done
                [ "$uops" -ge 2 ] && return 1 ;;
            rg|ripgrep|ag)
                local zc zi zv='gGpmW'
                case "$bin" in rg|ripgrep) zv='efgtTmABCjdEMr' ;; esac
                for k in "${a[@]}"; do
                    shell_word_value "$k" || return 1
                    [ "$SW_HAS_UNQUOTED_GLOB" = 1 ] && return 1
                    case "$k" in *'<'*|*'>'*) is_redirect_word "$k" "$SW_VALUE" || return 1 ;; esac
                    case "$SW_VALUE" in
                        --*)
                            guard_is_long_abbrev "pre-glob" "$SW_VALUE" && return 1
                            guard_is_long_abbrev "hostname-bin" "$SW_VALUE" && return 1
                            guard_is_long_abbrev "search-zip" "$SW_VALUE" && return 1
                            guard_is_long_abbrev "pager" "$SW_VALUE" && return 1 ;;
                        -[!-]*)
                            zi=1
                            while [ "$zi" -lt "${#SW_VALUE}" ]; do
                                zc="${SW_VALUE:$zi:1}"; zi=$((zi + 1))
                                [ "$zc" = z ] && return 1
                                case "$zv" in *"$zc"*) break ;; esac
                            done ;;
                    esac
                done ;;
            tree)
                for k in "${a[@]}"; do
                    shell_word_value "$k" || return 1
                    [ "$SW_HAS_UNQUOTED_GLOB" = 1 ] && return 1
                    case "$SW_VALUE" in
                        --*) guard_is_long_abbrev "output" "$SW_VALUE" && return 1 ;;
                        -*) case "${SW_VALUE#-}" in *o*) return 1 ;; esac ;;
                    esac
                done ;;
            base64)
                for k in "${a[@]}"; do
                    shell_word_value "$k" || return 1
                    [ "$SW_HAS_UNQUOTED_GLOB" = 1 ] && return 1
                    case "$SW_VALUE" in
                        --*) guard_is_long_abbrev "output" "$SW_VALUE" && return 1 ;;
                        -*) case "${SW_VALUE#-}" in *o*) return 1 ;; esac ;;
                    esac
                done ;;
            file)
                for k in "${a[@]}"; do
                    shell_word_value "$k" || return 1
                    [ "$SW_HAS_UNQUOTED_GLOB" = 1 ] && return 1
                    case "$SW_VALUE" in
                        --*) guard_is_long_abbrev "compile" "$SW_VALUE" && return 1 ;;
                        -*) case "${SW_VALUE#-}" in *C*) return 1 ;; esac ;;
                    esac
                done ;;
        esac
        return 0
    fi

    case "$bin" in
        git)
            git_subcmd_is_read "${a[@]:$i}" && return 0
            git_push_force_with_lease_is_safe "${a[@]:$i}"; return $? ;;
        /usr/bin/git) git_subcmd_is_read "${a[@]:$i}"; return $? ;;
        gh)  gh_subcmd_is_read "${a[@]:$i}"; return $? ;;
        node)
            local k=$((i + 1)) scr=""
            while [ "$k" -lt "$n" ]; do
                case "${a[$k]}" in
                    --no-warnings|--no-deprecation|--trace-warnings|\
                    --trace-deprecation|--enable-source-maps) k=$((k + 1)) ;;
                    -*) return 1 ;;
                    *) scr="${a[$k]}"; break ;;
                esac
            done
            case "$scr" in
                scripts/jira/dist/index.js|*/scripts/jira/dist/index.js) return 0 ;;
            esac
            return 1 ;;
    esac
    return 1
}

scan_cmd() {
    local s="$1" n i c nx p ppe st seg NL cm aws pesc LC_ALL=C
    local -a SC
    NL=$'\n'
    n=${#s}; i=0; st=0; cm=0; aws=1; seg=""; SCAN_SEGS=""; SCAN_MASK=""; SCAN_ESC_AMP=0; pesc=0
    split_bytes "$s" "$n"
    while [ "$i" -lt "$n" ]; do
        c="${SC[i]-}"
        ppe="$pesc"; pesc=0
        if [ "$st" = 1 ]; then
            seg+="${c/"$NL"/ }"; SCAN_MASK+=" "
            [ "$c" = "'" ] && st=0
            aws=0
            i=$((i + 1)); continue
        fi
        if [ "$st" = 2 ]; then
            if [ "$c" = "\\" ]; then
                nx="${SC[i + 1]-}"
                if [ "$nx" = "$NL" ]; then
                    SCAN_MASK+="  "; i=$((i + 2)); continue
                fi
                seg+="${c/"$NL"/ }${nx/"$NL"/ }"; SCAN_MASK+="  "
                aws=0; pesc=1; i=$((i + 2)); continue
            fi
            seg+="${c/"$NL"/ }"; SCAN_MASK+=" "
            [ "$c" = '"' ] && st=0
            aws=0
            i=$((i + 1)); continue
        fi
        nx="${SC[i + 1]-}"
        if [ "$cm" = 1 ] && [ "$c" = "$NL" ]; then
            cm=0
            SCAN_SEGS+="$seg$NL"; seg=""
            SCAN_MASK+="$c"; aws=1; i=$((i + 1)); continue
        fi
        case "$c" in
            "'")
                if [ "$cm" = 1 ]; then
                    seg+="$c"; SCAN_MASK+="$c"; aws=0; i=$((i + 1)); continue
                fi
                st=1; seg+="$c"; SCAN_MASK+=" "; aws=0; i=$((i + 1)); continue ;;
            '"')
                if [ "$cm" = 1 ]; then
                    seg+="$c"; SCAN_MASK+="$c"; aws=0; i=$((i + 1)); continue
                fi
                st=2; seg+="$c"; SCAN_MASK+=" "; aws=0; i=$((i + 1)); continue ;;
            '#')
                [ "$aws" = 1 ] && cm=1
                seg+="$c"; SCAN_MASK+="$c"; aws=0; i=$((i + 1)); continue ;;
            "\\")
                if [ "$cm" = 1 ]; then
                    seg+="$c"; SCAN_MASK+="$c"; aws=0; i=$((i + 1)); continue
                fi
                if [ "$nx" = "$NL" ]; then
                    SCAN_MASK+="  "; i=$((i + 2)); continue
                fi
                [ "$nx" = '&' ] && SCAN_ESC_AMP=1
                seg+="${c/"$NL"/ }${nx/"$NL"/ }"; SCAN_MASK+="\\ "; aws=0; pesc=1; i=$((i + 2)); continue ;;
            ';'|"$NL")
                SCAN_SEGS+="$seg$NL"; seg=""
                SCAN_MASK+="$c"; aws=1; i=$((i + 1)); continue ;;
            '|')
                SCAN_SEGS+="$seg$NL"; seg=""
                SCAN_MASK+="|"; aws=1
                if [ "$nx" = '|' ]; then SCAN_MASK+="|"; i=$((i + 2)); else i=$((i + 1)); fi
                continue ;;
            '&')
                if [ "$nx" = '&' ]; then
                    SCAN_SEGS+="$seg$NL"; seg=""
                    SCAN_MASK+="&&"; aws=1; i=$((i + 2)); continue
                fi
                if [ "$nx" = '>' ]; then
                    seg+="$c"; SCAN_MASK+="&"; aws=0; i=$((i + 1)); continue
                fi
                p=""; [ "$i" -gt 0 ] && p="${SC[i - 1]-}"
                if [ "$ppe" != 1 ]; then
                    case "$p" in
                        '>'|'<'|'&') seg+="$c"; SCAN_MASK+="&"; aws=0; i=$((i + 1)); continue ;;
                    esac
                fi
                SCAN_SEGS+="$seg$NL"; seg=""
                SCAN_MASK+="&"; aws=1; i=$((i + 1)); continue ;;
        esac
        seg+="$c"; SCAN_MASK+="$c"
        case "$c" in
            ' '|$'\t'|'('|')'|'<'|'>') aws=1 ;;
            *) aws=0 ;;
        esac
        i=$((i + 1))
    done
    [ "$st" = 0 ] || return 1
    SCAN_SEGS+="$seg"
    return 0
}

ql_word_literal() {
    case "$1" in *'$'*) return 1 ;; esac
    shell_word_value "$1" || return 1
    QW="$SW_VALUE"
    case "$QW" in
        *'~'*|*'*'*|*'?'*|*'['*|*']'*|*'{'*|*'}'*|*'!'*|*';'*|*'&'*|*'|'*|*'<'*|*'>'*|*'('*|*')'*|*'`'*|*' '*) return 1 ;;
        ..|../*|*/..|*/../*) return 1 ;;
    esac
    [ -n "$QW" ]
}

ql_abs_path() {
    local p="$1" d
    case "$p" in
        [A-Za-z]:[/\\]*)
            p=$(printf '%s' "$p" | tr "\\\\" '/')
            d=$(printf '%s' "${p%%:*}" | tr '[:upper:]' '[:lower:]')
            QC="$p"; QN="/$d${p#?:}" ;;
        //*) return 1 ;;
        /*)
            case "$p" in *"\\"*) return 1 ;; esac
            QC="$p"; QN="$p" ;;
        *) return 1 ;;
    esac
    case "$QN" in */..|*/../*) return 1 ;; esac
    return 0
}

ql_root_is_own_checkout() {
    local real here wt wts
    real=$(cd "$1" 2>/dev/null && pwd -P) || return 1
    [ -f "$real/scripts/handover/queue-lock.sh" ] || return 1
    here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd -P) || return 1
    ql_abs_path "$real" || return 1; real="$QN"
    ql_abs_path "$here" || return 1; here="$QN"
    [ "$real" = "$here" ] && return 0
    wts=$(git -C "$here" worktree list --porcelain 2>/dev/null) || return 1
    while IFS= read -r wt; do
        case "$wt" in "worktree "*) ;; *) continue ;; esac
        wt=$(cd "${wt#worktree }" 2>/dev/null && pwd -P) || continue
        ql_abs_path "$wt" || continue
        [ "$QN" = "$real" ] && return 0
    done <<EOF
$wts
EOF
    return 1
}

segment_is_queue_lock() {
    tokenize_seg_words "$1" || return 1
    local -a a=("${RB_TOKENS[@]}")
    local n=${#a[@]} i=0 hd="" hr verb doc ql_cwd
    [ "$n" -ge 3 ] || return 1
    case "${a[0]}" in
        HANDOVER_DIR=*)
            ql_word_literal "${a[0]#HANDOVER_DIR=}" || return 1
            ql_abs_path "$QW" || return 1
            hr="$QN"; while [ "${hr%/}" != "$hr" ]; do hr="${hr%/}"; done
            case "$hr" in ""|/[A-Za-z]|*/.|*/./*) return 1 ;; esac
            hd="${QN%/}"
            i=1 ;;
    esac
    [ "${a[$i]:-}" = "bash" ] || return 1
    case "${a[$((i + 1))]:-}" in *\\*|*\'*) return 1 ;; esac
    ql_word_literal "${a[$((i + 1))]:-}" || return 1
    case "$QW" in
        scripts/handover/queue-lock.sh)
            ql_cwd=$(jq -r '.cwd // ""' <<<"$input" 2>/dev/null) || return 1
            case "$ql_cwd" in /*) ;; *) return 1 ;; esac
            ql_root_is_own_checkout "$ql_cwd" || return 1 ;;
        /*)
            ql_abs_path "$QW" || return 1
            case "$QN" in /*/scripts/handover/queue-lock.sh) ;; *) return 1 ;; esac
            ql_root_is_own_checkout "${QC%/scripts/handover/queue-lock.sh}" || return 1 ;;
        *) return 1 ;;
    esac
    verb="${a[$((i + 2))]:-}"
    i=$((i + 3))
    local rest=$((n - i))
    if [ "$verb" = "status" ] && [ "${a[$i]:-}" = "--sweep" ]; then
        [ "$rest" -le 2 ] || return 1
        if [ "$rest" -eq 2 ]; then
            ql_word_literal "${a[$((i + 1))]}" || return 1
            ql_abs_path "$QW" || return 1
        fi
        return 0
    fi
    [ "$rest" -ge 1 ] || return 1
    ql_word_literal "${a[$i]}" || return 1
    ql_abs_path "$QW" || return 1
    doc="$QN"
    case "$doc" in *.md) ;; *) return 1 ;; esac
    [ -z "$hd" ] || case "$doc" in "$hd"/*) ;; *) return 1 ;; esac
    case "$verb" in
        acquire|status) [ "$rest" -eq 1 ] ;;
        release|heartbeat)
            [ "$rest" -le 2 ] || return 1
            [ "$rest" -eq 1 ] && return 0
            ql_word_literal "${a[$((i + 1))]}" || return 1
            case "$QW" in *[!A-Za-z0-9._-]*) return 1 ;; esac ;;
        *) return 1 ;;
    esac
}

IS_LINE1_RE="^bash +(\"[^\"]*\"|[^ \"]+) +(--check +)?[0-9a-f]{40}\\.\\.[0-9a-f]{40}( +<<'IMPACTED_EOF')? *\$"
cmd_is_impacted_suites() {
    local c="${1%$'\n'}" l1 body word root
    case "$c" in *$'\r'*) return 1 ;; esac
    l1="${c%%$'\n'*}"
    case "$l1" in *[[:cntrl:]]*) return 1 ;; esac
    [[ "$l1" =~ $IS_LINE1_RE ]] || return 1
    word="${BASH_REMATCH[1]}"
    if [ -n "${BASH_REMATCH[3]}" ]; then
        [ -n "${BASH_REMATCH[2]}" ] || return 1
        body="${c#*$'\n'}"
        [ "$body" != "$c" ] || return 1
        case "$body" in IMPACTED_EOF) body="" ;; *$'\n'IMPACTED_EOF) body="${body%$'\n'IMPACTED_EOF}" ;; *) return 1 ;; esac
        [ -z "$body" ] || while IFS= read -r l; do
            case "$l" in 'SUITE '*) ;; *) return 1 ;; esac
            case "$l" in *[[:cntrl:]]*) return 1 ;; esac
        done <<EOF
$body
EOF
        [ -z "$body" ] || case "$body" in *$'\n'IMPACTED_EOF|*$'\n'IMPACTED_EOF$'\n'*) return 1 ;; esac
    else
        case "$c" in *$'\n'*) return 1 ;; esac
    fi
    case "$word" in *\\*|*\'*) return 1 ;; esac
    ql_word_literal "$word" || return 1
    case "$QW" in
        scripts/cr/impacted-suites.sh)
            root=$(jq -r '.cwd // ""' <<<"$input" 2>/dev/null) || return 1
            case "$root" in /*) ;; *) return 1 ;; esac ;;
        /*)
            ql_abs_path "$QW" || return 1
            case "$QN" in /*/scripts/cr/impacted-suites.sh) ;; *) return 1 ;; esac
            root="${QC%/scripts/cr/impacted-suites.sh}" ;;
        *) return 1 ;;
    esac
    impacted_suites_is_anchored "$root"
}

impacted_suites_is_anchored() {
    (
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_REPLACE_REF_BASE
        g() { git --no-replace-objects -c core.fsmonitor=false -c core.untrackedCache=false "$@" 2>/dev/null; }
        repo="${HIMMEL_REPO:-}"; repo="${repo%/}"
        [ -n "$repo" ] || exit 1
        anchor_git=$(cd -P "$repo/.git" 2>/dev/null && pwd -P) || exit 1
        root=$(cd -P "$1" 2>/dev/null && pwd -P) || exit 1
        shift
        [ "$#" -gt 0 ] || set -- scripts/cr/impacted-suites.sh
        common=$(g -C "$root" rev-parse --path-format=absolute --git-common-dir) || exit 1
        common=$(cd -P "$common" 2>/dev/null && pwd -P) || exit 1
        [ "$common" = "$anchor_git" ] || exit 1
        prefix=$(g -C "$root" rev-parse --show-prefix) || exit 1
        [ -z "$prefix" ] || exit 1
        [ "$(g -C "$repo" symbolic-ref -q HEAD)" = refs/heads/main ] || exit 1
        for f in "$@"; do
            [ -f "$root/$f" ] && [ ! -L "$root/$f" ] && [ -f "$repo/$f" ] && [ ! -L "$repo/$f" ] || exit 1
            want=$(g -C "$repo" rev-parse --verify -q "refs/heads/main:$f") || exit 1
            [ -n "$want" ] || exit 1
            [ "$(g -C "$repo" hash-object --no-filters -- "$f")" = "$want" ] || exit 1
            [ "$(g -C "$root" hash-object --no-filters -- "$f")" = "$want" ] || exit 1
        done
    )
}

SR_RE='^bash scripts/quiet-run\.sh shell-unit -- bash scripts/ci/run-shell-tests\.sh( [-A-Za-z0-9_][-A-Za-z0-9_.=,:/@+]*)*$'
cmd_is_shell_unit_runner() {
    local LC_ALL=C c="${1%$'\n'}" root
    case "$c" in *$'\n'*|*$'\r'*|*..*) return 1 ;; esac
    [[ "$c" =~ $SR_RE ]] || return 1
    root=$(jq -r '.cwd // ""' <<<"$input" 2>/dev/null) || return 1  # swallow-ok: an unreadable cwd is refused, never allowed
    case "$root" in /*) ;; *) return 1 ;; esac
    impacted_suites_is_anchored "$root" scripts/quiet-run.sh scripts/ci/run-shell-tests.sh
}

PJ_SUITE_RE='^scripts\/[a-z0-9_/.-]{1,120}\.sh$'
PJ_PEER_RE='^[a-z0-9][a-z0-9-]{0,31}$'
PJ_SHA_RE='^[0-9a-f]{40}$'
PJ_JOB_RE='^J[0-9]{1,9}$'
PJ_PATH_RE='^/[A-Za-z0-9._/+-]+$'
segment_is_peer_jobs() {
    local LC_ALL=C c="$1" n i want cwd repo f
    case "$c" in *[![:print:]]*|' '*|*' '|*'  '*) return 1 ;; esac
    local -a a
    read -r -a a <<<"$c"
    n=${#a[@]}
    [ "$n" -ge 3 ] || return 1
    case "${a[2]}" in
        request)
            [ "$n" -ge 9 ] && [ "$n" -le 27 ] && [ $(((n - 7) % 2)) -eq 0 ] || return 1
            [[ "${a[3]}" =~ $PJ_PEER_RE ]] && [ "${a[4]}" = run-suite ] && [ "${a[5]}" = --sha ] && [[ "${a[6]}" =~ $PJ_SHA_RE ]] || return 1
            i=7
            while [ "$i" -lt "$n" ]; do
                [ "${a[$i]}" = --suite ] && [[ "${a[$((i + 1))]}" =~ $PJ_SUITE_RE ]] || return 1
                case "${a[$((i + 1))]}" in *..*) return 1 ;; esac
                i=$((i + 2))
            done ;;
        capacity|halt) [ "$n" -eq 4 ] && [[ "${a[3]}" =~ $PJ_PEER_RE ]] || return 1 ;;
        cancel|show) [ "$n" -eq 4 ] && [[ "${a[3]}" =~ $PJ_JOB_RE ]] || return 1 ;;
        list) [ "$n" -eq 3 ] || { [ "$n" -eq 5 ] && [ "${a[3]}" = --peer ] && [[ "${a[4]}" =~ $PJ_PEER_RE ]]; } || return 1 ;;
        *) return 1 ;;
    esac
    [[ "${a[0]}" =~ $PJ_PATH_RE ]] && [[ "${a[1]}" =~ $PJ_PATH_RE ]] || return 1
    case "${a[0]}/" in */bun/) ;; *) return 1 ;; esac
    for f in "${a[0]}/" "${a[1]}/"; do
        case "$f" in *//*|*/./*|*/../*) return 1 ;; esac
    done
    want=$(command -v bun) || return 1
    [ -f "${a[0]}" ] && [ -x "${a[0]}" ] && [ "${a[0]}" -ef "$want" ] || return 1
    repo="${HIMMEL_REPO:-}"; repo="${repo%/}"
    case "$repo" in /*) ;; *) return 1 ;; esac
    [ "${a[1]}" = "$repo/scripts/peer-bridge/jobs.ts" ] || return 1
    cwd=$(jq -r '.cwd // ""' <<<"$input") || return 1
    case "$cwd" in /*) ;; *) return 1 ;; esac
    [ -d "$cwd" ] || return 1
    for f in "$cwd"/.env*; do
        [ -e "$f" ] || [ -L "$f" ] && return 1
    done
    if [ -e "$cwd/bunfig.toml" ] || [ -L "$cwd/bunfig.toml" ]; then
        [ -f "$cwd/bunfig.toml" ] && [ ! -L "$cwd/bunfig.toml" ] && [ -f "$repo/bunfig.toml" ] && [ ! -L "$repo/bunfig.toml" ] || return 1
        cmp -s "$cwd/bunfig.toml" "$repo/bunfig.toml" || return 1
    fi
    (
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_REPLACE_REF_BASE
        g() { git --no-replace-objects -c core.fsmonitor=false -c core.untrackedCache=false -C "$repo" "$@" 2>/dev/null; }
        [ "$(g rev-parse --show-toplevel)" -ef "$repo" ] || exit 1
        [ "$(g symbolic-ref -q HEAD)" = refs/heads/main ] || exit 1
        g diff --quiet refs/heads/main || exit 1
        others=$(g ls-files --others -- scripts/peer-bridge scripts/telegram) || exit 1
        [ -z "$others" ]
    )
}

emit_allow() {
    local reason
    reason=$(jq -n --arg r "auto-approve-safe-bash: $1" '$r' 2>/dev/null) || reason='"safe read-only command"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":%s}}\n' "$reason"
    exit 0
}

emit_deny() {
    local reason
    reason=$(jq -n --arg r "auto-approve-safe-bash: $1" '$r' 2>/dev/null) || reason='"denied: root-anchored find with no -maxdepth"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    exit 0
}

command -v jq >/dev/null 2>&1 || exit 0
guard_long_opt_name() {
    local tok="$1" rest
    rest="${tok#--}"
    # shellcheck disable=SC2034 # GUARD_LOPT_VAL/GUARD_LOPT_HAS_EQ kept for parity with lib.sh's real guard_long_opt_name; this file's caller only needs GUARD_LOPT_NAME
    case "$rest" in
        *=*) GUARD_LOPT_NAME="${rest%%=*}"; GUARD_LOPT_VAL="${rest#*=}"; GUARD_LOPT_HAS_EQ=1 ;;
        *)   GUARD_LOPT_NAME="$rest"; GUARD_LOPT_VAL=""; GUARD_LOPT_HAS_EQ=0 ;;
    esac
}
guard_is_long_abbrev() {
    local full="$1" tok="$2"
    guard_long_opt_name "$tok"
    [ -n "$GUARD_LOPT_NAME" ] || return 1
    case "$full" in
        "$GUARD_LOPT_NAME"*) return 0 ;;
        *) return 1 ;;
    esac
}
fold_backslash_newline() {
    local s="$1" out="" i=0 n c j run k nc in_sq=0 in_dq=0 in_cm=0 aws=1 bs=$'\\' LC_ALL=C
    local -a SC
    n=${#s}
    split_bytes "$s" "$n"
    while [ "$i" -lt "$n" ]; do
        c="${SC[i]-}"
        if [ "$in_cm" = 1 ]; then
            out+="$c"
            if [ "$c" = $'\n' ]; then
                in_cm=0
                aws=1
            fi
            i=$((i + 1))
            continue
        fi
        if [ "$in_sq" = 1 ]; then
            out+="$c"
            [ "$c" = "'" ] && in_sq=0
            aws=0
            i=$((i + 1))
            continue
        fi
        if [ "$c" = "'" ] && [ "$in_dq" = 0 ]; then
            in_sq=1
            out+="$c"
            aws=0
            i=$((i + 1))
            continue
        fi
        if [ "$c" = '"' ]; then
            [ "$in_dq" = 0 ] && in_dq=1 || in_dq=0
            out+="$c"
            aws=0
            i=$((i + 1))
            continue
        fi
        if [ "$c" = '#' ] && [ "$in_dq" = 0 ] && [ "$aws" = 1 ]; then
            in_cm=1
            out+="$c"
            i=$((i + 1))
            continue
        fi
        if [ "$c" = "$bs" ]; then
            run=0
            j=$i
            while [ "${SC[j]-}" = "$bs" ]; do
                run=$((run + 1))
                j=$((j + 1))
            done
            if [ "${SC[j]-}" = $'\n' ] && [ $((run % 2)) -eq 1 ]; then
                k=0
                while [ "$k" -lt "$((run - 1))" ]; do
                    out+="\\"
                    k=$((k + 1))
                done
                [ "$run" -gt 1 ] && aws=0
                i=$((j + 1))
                continue
            fi
            nc="${SC[j]-}"
            if [ $((run % 2)) -eq 1 ] && { [ "$nc" = "'" ] || [ "$nc" = '"' ]; }; then
                k=0
                while [ "$k" -lt "$((run - 1))" ]; do
                    out+="\\"
                    k=$((k + 1))
                done
                out+="\\$nc"
                aws=0
                i=$((j + 1))
                continue
            fi
            k=0
            while [ "$k" -lt "$run" ]; do
                out+="\\"
                k=$((k + 1))
            done
            aws=0
            i=$j
            continue
        fi
        out+="$c"
        case "$c" in
            ' '|$'\t'|$'\n'|';'|'|'|'&'|'('|')'|'<'|'>') aws=1 ;;
            *) aws=0 ;;
        esac
        i=$((i + 1))
    done
    printf '%s' "$out"
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
[ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh" 2>/dev/null
input=""
IFS= read -r -d '' input 2>/dev/null || true
[ -n "$input" ] || exit 0
result=$(jq -r '(.tool_name // "") + "\n" + (.tool_input.command // "")' <<<"$input" 2>/dev/null) || exit 0
tool="${result%%$'\n'*}"
case "$tool" in
    *$'\r') win_crlf=1 ;;
    *) win_crlf=0 ;;
esac
tool="${tool%$'\r'}"
cmd="${result#*$'\n'}"
[ "$win_crlf" = 1 ] && cmd="${cmd%$'\r'}"
case "$cmd" in
    *$'\r'*)
        if [ "$win_crlf" = 1 ]; then
            cmd="${cmd//$'\r\n'/$'\n'}"
        fi
        ;;
esac
abstain=0
case "$cmd" in
    *[$'\f\v']*) abstain=1 ;;
esac
case "$cmd" in
    *$'\xe2\x80\xa8'*) abstain=1 ;;
esac
cmd="$(fold_backslash_newline "$cmd")"
[ "$tool" = "Bash" ] || exit 0
[ -n "$cmd" ] || exit 0

case "$cmd" in
    bash*impacted-suites.sh*)
        [ "$abstain" = 0 ] && cmd_is_impacted_suites "${result#*$'\n'}" && emit_allow "pr-check impacted-suites literal: ${cmd%%$'\n'*}" ;;
esac
case "$cmd" in
    "bash scripts/quiet-run.sh shell-unit -- "*)
        [ "$abstain" = 0 ] && cmd_is_shell_unit_runner "${result#*$'\n'}" && emit_allow "shell-unit runner literal: $cmd" ;;
esac
case "$cmd" in
    /*"/bun /"*"/scripts/peer-bridge/jobs.ts "*)
        [ "$abstain" = 0 ] && segment_is_peer_jobs "${result#*$'\n'}" && emit_allow "peer jobs CLI literal: $cmd" ;;
esac

scan_cmd "$cmd" || exit 0

case "$cmd" in *'$"'*|*"$'"*) exit 0 ;; esac

case "${FIND_ROOTWALK_OK:-}" in
    1|true|yes|on) ;;
    *)
        while IFS= read -r seg; do
            seg="${seg#"${seg%%[! $'\t']*}"}"
            [ -z "$seg" ] && continue
            if segment_is_rootwalk_find "$seg"; then
                emit_deny "a root-anchored find with no -maxdepth walks the WHOLE disk and can outlive its parent for 20+ minutes in headless/cadence sessions, where the fall-through prompt is unattended. List files with git ls-files, or scope it to a repo-rooted directory: find <dir> ... -maxdepth N. One-run bypass: set FIND_ROOTWALK_OK=1 in the LAUNCHING shell."
            fi
        done <<EOF
$SCAN_SEGS
EOF
        ;;
esac

[ "$abstain" = 1 ] && exit 0

# shellcheck disable=SC2016 # the single-quoted $( etc. are literal match patterns, not expansions
case "$cmd" in
    *'$('*|*'`'*|*'<('*|*'>('*)        exit 0 ;;
    *'system('*|*'popen('*|*'exec('*)  exit 0 ;;
esac

# shellcheck disable=SC2016 # literal raw-text match patterns, nothing expanded
case "$cmd" in
    *'${('*|*'$='*|*'${='*)  exit 0 ;;
esac

# shellcheck disable=SC2016 # literal match patterns, not expansions
paren_mask="$SCAN_MASK"
paren_mask="${paren_mask//"\$(("/}"
paren_mask="${paren_mask//"\$("/}"
paren_mask="${paren_mask//"<("/}"
paren_mask="${paren_mask//">("/}"
case "$paren_mask" in *'('*) exit 0 ;; esac

rd=$(printf '%s' "$SCAN_MASK" | sed -E \
    -e 's@&?>>?[[:space:]]*/dev/null([[:space:]]|$)@ @g' \
    -e 's@[0-9]*>>?[[:space:]]*/dev/null([[:space:]]|$)@ @g' \
    -e 's@[0-9]*>&[0-9]([[:blank:];|&]|$)@ @g')
case "$rd" in *'>'*) exit 0 ;; esac

[ "$SCAN_ESC_AMP" = 1 ] && exit 0

while IFS= read -r seg; do
    word_has_brace_expansion "$seg" && exit 0
done <<EOF
$SCAN_SEGS
EOF

ql_unquoted_sep=0
case "$SCAN_MASK" in *';'*|*'|'*|*'&'*|*$'\n'*) ql_unquoted_sep=1 ;; esac
ql_segs=0; ql_only=""
while IFS= read -r seg; do
    seg="${seg#"${seg%%[! $'\t']*}"}"
    [ -z "$seg" ] && continue
    ql_segs=$((ql_segs + 1)); ql_only="$seg"
done <<EOF
$SCAN_SEGS
EOF
if [ "$ql_unquoted_sep" -eq 0 ] && [ "$ql_segs" -eq 1 ] && segment_is_queue_lock "$ql_only"; then
    emit_allow "queue-lock.sh lock verb: $cmd"
fi

sw_cwd=$(jq -r '.cwd // ""' <<<"$input" 2>/dev/null) || sw_cwd=""
case "$sw_cwd" in /*) ;; *) sw_cwd=$(pwd -P 2>/dev/null) || sw_cwd="" ;; esac
case "$sw_cwd" in
    /*)
        if path_textually_resolves_to_root "$sw_cwd"; then
            SW_CD_UNPROVEN=1
        else
            sw_phys=$(cd -P -- "$sw_cwd" >/dev/null 2>&1 && pwd -P) || sw_phys=""
            [ "$sw_phys" = / ] && SW_CD_UNPROVEN=1
        fi ;;
esac

sw_chain=$(printf '%s' "$SCAN_MASK" | sed -E -e 's@&&@@g' -e 's@[0-9]*>&[0-9-]?@@g' -e 's@&>>?@@g' -e 's@[0-9]*[<>]+@@g')
case "$sw_chain" in
    *'|'*|*'&'*|*';'*|*$'\n'*|*'('*|*')'*|*'{'*|*'}'*|*'`'*|*'$'*) SW_CHAIN_PLAIN=0 ;;
esac
if grep -qE '(^|[;&|[:space:](])(if|then|elif|else|while|until|do|case|select|for)([[:space:]]|$)' < <(printf '%s' "$SCAN_MASK"); then
    SW_CHAIN_PLAIN=0
fi

all_safe=1
while IFS= read -r seg; do
    seg="${seg#"${seg%%[! $'\t']*}"}"
    [ -z "$seg" ] && continue
    if ! segment_is_safe "$seg"; then all_safe=0; break; fi
done <<EOF
$SCAN_SEGS
EOF

[ "$all_safe" = "1" ] && emit_allow "$cmd"
exit 0
