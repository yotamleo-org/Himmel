#!/usr/bin/env bash
# scripts/lib/interaction-call.sh - the one bounded, validated call every himmel main merge attempt makes to the interaction gate.
# interaction_phase, interaction_target_state, interaction_reason_category, interaction_call, interaction_tip_check, interaction_receipt, interaction_confirm.
# Sourced, never run; never classifies, reads a log or writes refs. Platform guard: POSIX bash 3.2+.

# shellcheck disable=SC2034,SC2016,SC2030,SC2031  # IC_ outputs are read by the sourcing merge paths; the shim text expands in the shim, not here
_IC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=himmel-tmp.sh
. "$_IC_DIR/himmel-tmp.sh" || return 2
# shellcheck source=handover-path.sh
. "$_IC_DIR/handover-path.sh" || return 2

IC_PHASE="" IC_TARGET="" IC_RESULT="" IC_REASON="" IC_CATEGORY="" IC_AUDIT="" IC_NEXT="" IC_LIVE="" IC_EVAL=""
_IC_EVAL_RUN="" _IC_EVAL_N=0 _IC_VIA="" _IC_RUN="" _IC_TEND=0 _IC_B=0 _IC_V="" _IC_RC=0
_IC_OUT="" _IC_ERR=""
_IC_TAB=$'\t'
_IC_NL=$'\n'

_ic_warn() { printf 'interaction-call: warning: %s\n' "$1" >&2; }
_ic_now() { local n; n=$(date +%s 2> /dev/null) || n=0; case "$n" in ''|*[!0-9]*) n=0 ;; esac; printf '%s' "$n"; }
_ic_clean() { local v="${1:-}"; v=${v//$'\t'/ }; v=${v//$'\n'/ }; v=${v//$'\r'/ }; if [ -n "$v" ]; then printf '%s' "$v"; else printf -- '-'; fi; }
_ic_dash() { if [ -n "${1:-}" ]; then printf '%s' "$1"; else printf -- '-'; fi; }
_ic_kv() {
    local rest="$2$_IC_NL" l
    _IC_V=""
    while [ -n "$rest" ]; do
        l=${rest%%"$_IC_NL"*}
        rest=${rest#*"$_IC_NL"}
        case "$l" in "$1="*) _IC_V=${l#*=}; return 0 ;; esac
    done
    return 1
}
_ic_budget() {
    local left
    left=$((_IC_TEND - $(_ic_now) - $2))
    _IC_B=$1
    if [ "$left" -lt "$1" ]; then _IC_B=$left; fi
    if [ "$_IC_B" -lt 0 ]; then _IC_B=0; fi
}
_ic_sha256() {
    if command -v sha256sum > /dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi
}
_ic_stall() {
    if [ "${HIMMEL_TEST:-}" = 1 ] && [ "${INTERACTION_TEST_STALL:-}" = "$1" ]; then trap '' TERM; sleep 60; fi
    return 0
}
_ic_seam_pgid() {
    if [ "${HIMMEL_TEST:-}" = 1 ] && [ -n "${INTERACTION_TEST_PGID_FILE:-}" ]; then
        printf '%s %s %s\n' "$1" "$2" "$(ps -o pgid= -p "$2" 2> /dev/null | tr -d ' ')" >> "$INTERACTION_TEST_PGID_FILE"
    fi
    return 0
}

_ic_launch() {
    if [ -n "$_IC_OUT" ]; then
        "$@" >> "$_IC_OUT" 2>> "${_IC_ERR:-/dev/null}" < /dev/null &
    else
        "$@" 2>> "${_IC_ERR:-/dev/null}" < /dev/null &
    fi
}

_ic_group_run() {
    local term_at="$1" kill_at="$2"
    shift 2
    (
        local pid rc=124 n=0
        set -m
        export IC_GROUP=1
        _ic_launch "$@"
        pid=$!
        _ic_seam_pgid group "$pid"
        while kill -0 "$pid" 2> /dev/null; do
            [ "$n" -lt "$term_at" ] || break
            sleep 0.1
            n=$((n + 1))
        done
        if ! kill -0 "$pid" 2> /dev/null; then
            kill -KILL -- "-$pid" 2> /dev/null
            { wait "$pid"; } 2> /dev/null
            exit $?
        fi
        kill -TERM -- "-$pid" 2> /dev/null
        while kill -0 -- "-$pid" 2> /dev/null; do
            if [ "$n" -ge "$kill_at" ]; then rc=137; break; fi
            sleep 0.1
            n=$((n + 1))
        done
        kill -KILL -- "-$pid" 2> /dev/null
        { wait "$pid"; } 2> /dev/null
        exit "$rc"
    ) 2> /dev/null
}

_ic_inline_run() {
    local term_at="$1" kill_at="$2" pid rc n=0 termed=0
    shift 2
    _ic_launch "$@"
    pid=$!
    _ic_seam_pgid inline "$pid"
    while kill -0 "$pid" 2> /dev/null; do
        if [ "$n" -ge "$kill_at" ]; then
            kill -KILL "$pid" 2> /dev/null
            { wait "$pid"; } 2> /dev/null
            return 137
        fi
        if [ "$termed" -eq 0 ] && [ "$n" -ge "$term_at" ]; then kill -TERM "$pid" 2> /dev/null; termed=1; fi
        sleep 0.1
        n=$((n + 1))
    done
    { wait "$pid"; } 2> /dev/null
    rc=$?
    if [ "$termed" -eq 1 ] && [ "$rc" -ne 0 ]; then rc=124; fi
    return "$rc"
}

_ic_bounded() {
    local budget="$1" grace=1 bt gt
    shift
    case "${1:-}" in ''|*[!0-9]*) ;; *) grace="$1"; shift ;; esac
    bt=$((budget * 10))
    gt=$((grace * 10))
    if [ "$gt" -ge "$bt" ]; then gt=$((bt / 2)); fi
    if [ -z "${IC_GROUP:-}" ]; then
        _ic_group_run $((bt - gt)) "$bt" "$@"
    else
        _ic_inline_run $((bt - gt)) "$bt" "$@"
    fi
}

interaction_phase() {
    local f="${1:-$_IC_DIR/interaction-gate.sh}" l n=0 v=""
    [ -r "$f" ] || { printf 'unknown'; return 0; }
    while :; do
        IFS= read -r l || { [ -n "$l" ] || break; }
        case "$l" in
            INTERACTION_GATE=*) n=$((n + 1)); v=${l#INTERACTION_GATE=} ;;
        esac
    done < "$f"
    if [ "$n" -eq 1 ] && { [ "$v" = shadow ] || [ "$v" = enforce ]; }; then printf '%s' "$v"; else printf 'unknown'; fi
}

_ic_anchor() {
    if [ -n "${HIMMEL_INTERACTION_ANCHOR:-}" ]; then printf '%s' "$HIMMEL_INTERACTION_ANCHOR"; return; fi
    (cd "$_IC_DIR/../.." && pwd -P)
}
_ic_git() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "$(_ic_anchor)" "$@"; }

_ic_url_nwo() {
    local url="${1%/}"
    url=${url%.git}
    case "$url" in
        https://github.com/*) url=${url#https://github.com/} ;;
        ssh://git@github.com/*) url=${url#ssh://git@github.com/} ;;
        git@github.com:*) url=${url#git@github.com:} ;;
        *) return 1 ;;
    esac
    case "$url" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*) ;; *) return 1 ;; esac
    printf '%s' "$url" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

_ic_valid_ref() {
    case "$1" in
        ''|-*|/*|*/|*//*|*..*|*[!A-Za-z0-9._/-]*|*.lock|*.) return 1 ;;
    esac
    return 0
}

interaction_target_state() {
    local nwo="${1:-}" pr="${2:-}" base="${3:-}" url="" onwo="" head="" have_head=0 lnwo
    IC_TARGET=unknown
    case "$nwo" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 0 ;; esac
    case "$nwo" in */*) ;; *) return 0 ;; esac
    case "$nwo" in /*|*/) return 0 ;; esac
    if [ ! -e "$(_ic_anchor)/scripts/handover/chief-kit/go.sh" ]; then IC_TARGET=no; return 0; fi
    lnwo=$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    url=$(_ic_git config --local --get remote.origin.url 2> /dev/null) || url=""
    if [ -n "$url" ] && onwo=$(_ic_url_nwo "$url"); then
        if [ "$onwo" != "$lnwo" ]; then IC_TARGET=no; return 0; fi
    else
        onwo=""
    fi
    case "$pr" in ''|0*|*[!0-9]*) return 0 ;; esac
    _ic_valid_ref "$base" || return 0
    if head=$(_ic_git symbolic-ref -q --short refs/remotes/origin/HEAD 2> /dev/null) && [ -n "$head" ]; then
        have_head=1
        head=${head#origin/}
        if [ "$base" != "$head" ]; then IC_TARGET=no; return 0; fi
    fi
    [ -n "$onwo" ] || return 0
    if [ "$have_head" -eq 1 ]; then IC_TARGET=yes; return 0; fi
    if [ "$base" = main ]; then IC_TARGET=yes; fi
    return 0
}

interaction_reason_category() {
    local result="${1:-}" reason="${2:-}" k
    case "$result" in
        pass|skip|merged) printf 'pass'; return 0 ;;
        moved) printf 'moved'; return 0 ;;
        not-merged|unconfirmed) printf 'outcome'; return 0 ;;
    esac
    case "$reason" in
        gate-unavailable) printf 'unavailable' ;;
        blocked-retry|blocked-retry:*|main-moving|main-moved-at-merge|no-validated-tip) printf 're-run' ;;
        needs-proof|interaction|proof|fail|conflict|unproven:*) printf 'merge-or-proof' ;;
        blocked-*)
            k=${reason#blocked-}
            case "$k" in
                ''|retry|retry:*) printf 'unrecognized' ;;
                *) printf 'merge-or-proof' ;;
            esac ;;
        *) printf 'unrecognized' ;;
    esac
}

interaction_cmd_verdict() {
    local rc="${1:-1}" out="${2:-}"
    if [ "$rc" != 0 ]; then
        case "$out" in
            *"base branch policy prohibits the merge"*|*"equired status check"*|*"Repository rule violations"*|*"approving review is required"*|*"Head branch was modified"*|*"Pull request is not mergeable"*)
                printf 'rejected'; return 0 ;;
        esac
    fi
    printf 'uncertain'
}

_ic_step_preflight() {
    printf 'phase=%s\n' "$(interaction_phase)"
    interaction_target_state "$1" "$2" "$3"
    printf 'target=%s\n' "$IC_TARGET"
    [ "$IC_TARGET" != no ] || return 0
    # shellcheck source=timeout-bin.sh
    . "$_IC_DIR/timeout-bin.sh" 2> /dev/null || true
    printf 'tbin=%s\n' "${_TIMEOUT_BIN:-}"
}

_ic_step_phase_tool() {
    printf 'phase=%s\n' "$(interaction_phase)"
    # shellcheck source=timeout-bin.sh
    . "$_IC_DIR/timeout-bin.sh" 2> /dev/null || true
    printf 'tbin=%s\n' "${_TIMEOUT_BIN:-}"
}

_ic_step_mkcall() {
    local dir t real="$1"
    dir=$(himmel_tmp_mkdir ic-call) || return 1
    mkdir "$dir/bin" || return 1
    if [ -n "$real" ]; then
        for t in timeout gtimeout; do
            printf '#!/bin/sh\nif [ "${1:-}" = --version ]; then exec %q "$@"; fi\nexec %q --foreground -k 2 "$@"\n' "$real" "$real" > "$dir/bin/$t" || return 1
            chmod +x "$dir/bin/$t" || return 1
        done
    fi
    : > "$dir/cap" || return 1
    printf '%s\n' "$dir"
}

_ic_step_child() {
    local dir="$1" n="${GIT_CONFIG_COUNT:-0}"
    case "$n" in ''|*[!0-9]*) n=0 ;; esac
    export PATH="$dir/bin:$PATH" HIMMEL_TMP_ROOT="$dir" INTERACTION_VIA="$2" INTERACTION_EVAL="$3" INTERACTION_EVIDENCE_FD=3
    export "GIT_CONFIG_KEY_$n=gc.auto" "GIT_CONFIG_VALUE_$n=0"
    export "GIT_CONFIG_KEY_$((n + 1))=gc.autoDetach" "GIT_CONFIG_VALUE_$((n + 1))=false"
    export "GIT_CONFIG_KEY_$((n + 2))=maintenance.auto" "GIT_CONFIG_VALUE_$((n + 2))=false"
    export GIT_CONFIG_COUNT=$((n + 3))
    bash -c '. "$1" || exit 3
interaction_gate "$2" "$3" "$4" "$5"
rc=$?
printf "phase=%s\nrc=%s\naudit=%s\nreason=%s\nnext=%s\nend=1\n" "$INTERACTION_GATE" "$rc" "$INTERACTION_AUDIT" "$INTERACTION_REASON" "$INTERACTION_NEXT"' _ "$_IC_DIR/interaction-gate.sh" "$4" "$5" "$6" "$7" >> "$dir/cap" 3>> "$dir/cap"
}

_ic_step_capread() {
    local sz ln
    case "$1" in "$_IC_DIRPATH"/*) ;; *) return 1 ;; esac
    sz=$(wc -c < "$1") || return 1
    ln=$(wc -l < "$1") || return 1
    sz=${sz//[!0-9]/} ln=${ln//[!0-9]/}
    if [ "${sz:-0}" -gt 1048576 ] || [ "${ln:-0}" -gt 256 ]; then printf 'size' > "$3"; return 0; fi
    case "$1" in "$_IC_DIRPATH"/*) ;; *) return 1 ;; esac
    cat "$1" > "$2" || return 1
    printf 'ok' > "$3"
}

_ic_step_cleanup() {
    local dir="$1"
    case "${dir##*/}" in ic-call.*) ;; *) return 1 ;; esac
    rm -rf "$dir" || return 1
    find "${dir%/*}" -maxdepth 1 -type d -name 'ic-call.*' -mmin +60 -exec rm -rf {} + 2> /dev/null
    return 0
}

_ic_step_tip() {
    local br tip
    br=$(_ic_git symbolic-ref -q --short refs/remotes/origin/HEAD 2> /dev/null) || br=""
    br=${br#origin/}
    [ -n "$br" ] || br=main
    tip=$(GIT_TERMINAL_PROMPT=0 _ic_git ls-remote origin "refs/heads/$br") || return 1
    printf '%s\n' "$tip" > "$1"
}

_ic_step_gh() {
    GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 gh pr view "$2" --repo "$1" --json state,headRefOid,baseRefName --jq '[.state,.headRefOid,.baseRefName]|join(" ")'
}

_ic_lock_stale() {
    local now mt
    now=$(date +%s)
    if [ "${HIMMEL_TEST:-}" = 1 ] && [ -n "${INTERACTION_TEST_NOW:-}" ]; then now="$INTERACTION_TEST_NOW"; fi
    mt=$(stat -c %Y "$1" 2> /dev/null) || mt=$(stat -f %m "$1" 2> /dev/null) || return 1
    case "$mt$now" in ''|*[!0-9]*) return 1 ;; esac
    [ $((now - mt)) -gt 330 ]
}

_ic_step_log() {
    local line="$1" floors="$2" root dir logf lk nx have=0 n=0 stale=0 sz stamp gen lines sha e fs fl
    root=$(handover_root 2> /dev/null) || return 5
    dir="$root/.locks/interaction"
    logf="$dir/gate.log" lk="$dir/gate.log.lock" nx="$dir/gate.log.next"
    if ! mkdir -p "$dir" || [ ! -w "$dir" ]; then return 1; fi
    if [ -n "$floors" ]; then
        while IFS= read -r e; do
            fs=${e%%"$_IC_TAB"*}
            fl=${e#*"$_IC_TAB"}
            [ -n "$fs" ] && [ ! -f "$dir/floors/$fs" ] || continue
            mkdir -p "$dir/floors" && printf '%s\n' "${fl//,/$_IC_NL}" > "$dir/floors/$fs.tmp.$$" && mv "$dir/floors/$fs.tmp.$$" "$dir/floors/$fs"
        done <<EOF
$floors
EOF
    fi
    trap 'if [ "$have" = 1 ]; then rmdir "$lk"; fi; exit 143' TERM
    while ! mkdir "$lk" 2> /dev/null; do
        if [ "$stale" -eq 0 ]; then
            stale=1
            if _ic_lock_stale "$lk"; then
                if _ic_lock_stale "$lk.rec"; then rmdir "$lk.rec" 2> /dev/null; fi
                if mkdir "$lk.rec" 2> /dev/null; then
                    if _ic_lock_stale "$lk"; then rmdir "$lk" 2> /dev/null; fi
                    rmdir "$lk.rec" 2> /dev/null
                    continue
                fi
            fi
        fi
        n=$((n + 1))
        if [ "$n" -gt 25 ]; then return 2; fi
        sleep 0.02
    done
    have=1
    _ic_stall gate-log-hold
    if [ ! -e "$logf" ] && [ -e "$nx" ]; then
        mv "$nx" "$logf" || { rmdir "$lk"; return 3; }
    elif [ -e "$logf" ] && [ -e "$nx" ]; then
        rm -f "$nx"
    fi
    if [ -f "$logf" ] && [ ! -L "$logf" ]; then
        sz=$(wc -c < "$logf" | tr -d ' ')
        stamp=$(date -u +%Y%m%dT%H%M%SZ)
        gen="$logf.$stamp"
        if [ "$sz" -gt 5242880 ] && [ ! -e "$gen" ]; then
            lines=$(wc -l < "$logf" | tr -d ' ')
            sha=$(_ic_sha256 < "$logf")
            case "$sha" in *[!0-9a-f]*) rmdir "$lk"; return 3 ;; esac
            [ "${#sha}" -eq 64 ] || { rmdir "$lk"; return 3; }
            printf '# prev=%s lines=%s sha256=%s\n' "gate.log.$stamp" "$lines" "$sha" > "$nx" || { rmdir "$lk"; return 3; }
            _ic_stall rotate-1
            mv "$logf" "$gen" || { rmdir "$lk"; return 3; }
            _ic_stall rotate-2
            mv "$nx" "$logf" || { rmdir "$lk"; return 3; }
        fi
    fi
    if ! printf '%s\n' "$line" >> "$logf"; then rmdir "$lk"; return 4; fi
    rmdir "$lk"
    have=0
    return 0
}

_ic_write_log() {
    local line="$1" floors="$2" tail=2 rc=0 why
    [ -z "${_IC_DIRPATH:-}" ] || tail=3
    _ic_budget 2 "$tail"
    if [ "$_IC_B" -lt 1 ]; then _ic_warn "gate log not written (no time left)"; return 0; fi
    _IC_OUT="" _ic_bounded "$_IC_B" 1 _ic_step_log "$line" "$floors" || rc=$?
    [ "$rc" -eq 0 ] && return 0
    case "$rc" in
        1) why="log directory not writable" ;;
        2) why="log lock busy" ;;
        3) why="log rotation incomplete" ;;
        4) why="log append failed" ;;
        5) why="no handover root" ;;
        *) why="timeout" ;;
    esac
    _ic_warn "gate log not written ($why)"
    return 0
}

_ic_cleanup() {
    local rc=0
    [ -n "${_IC_DIRPATH:-}" ] || return 0
    _ic_budget 1 2
    if [ "$_IC_B" -lt 1 ]; then _ic_warn "per-call directory left at $_IC_DIRPATH"; _IC_DIRPATH=""; return 0; fi
    _IC_OUT="" _ic_bounded "$_IC_B" 1 _ic_step_cleanup "$_IC_DIRPATH" || rc=$?
    [ "$rc" -eq 0 ] || _ic_warn "per-call directory left at $_IC_DIRPATH"
    _IC_DIRPATH=""
    return 0
}

_ic_mkcall() {
    local real="$1" out
    _IC_DIRPATH=""
    _ic_budget 1 "$2"
    [ "$_IC_B" -ge 1 ] || return 1
    out=$(_IC_OUT="" _ic_bounded "$_IC_B" 1 _ic_step_mkcall "$real") || true
    out=${out%%"$_IC_NL"*}
    case "$out" in
        /*/ic-call.*) [ -d "$out" ] || return 1 ;;
        *) return 1 ;;
    esac
    _IC_DIRPATH="$out"
}

_ic_next_eval() {
    local run="$1"
    if [ "$_IC_EVAL_RUN" != "$run" ]; then _IC_EVAL_RUN="$run"; _IC_EVAL_N=0; fi
    _IC_EVAL_N=$((_IC_EVAL_N + 1))
    IC_EVAL="$run.$_IC_EVAL_N"
}

_ic_logline() {
    local eval="$IC_EVAL" live="$IC_LIVE" sb="${INTERACTION_STATIC_BASE:-}" dry=0
    case "$sb" in *[!0-9a-f]*) sb="" ;; esac
    [ "${#sb}" -eq 40 ] || sb=""
    [ "${INTERACTION_CALL_DRY:-}" != 1 ] || dry=1
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(_ic_clean "$_IC_VIA")" "$(_ic_clean "$_IC_RUN")" "$(_ic_dash "$eval")" "$(_ic_clean "$_IC_CHECK")" \
        "$(_ic_clean "$_IC_PR")" "$(_ic_clean "$_IC_HEAD")" "$(_ic_dash "$IC_PHASE")" "$(_ic_dash "$IC_TARGET")" "$IC_RESULT" "$(_ic_dash "$IC_REASON")" "$IC_CATEGORY" \
        "$(_ic_dash "$live")" "$(_ic_dash "$sb")" "$(_ic_dash "$_IC_CLASS")" "$(_ic_dash "$_IC_DISP")" "$(_ic_dash "$_IC_FSHA")" "$(_ic_dash "$_IC_SIDS")" \
        "$(_ic_dash "$_IC_EVID")" "$dry" "$1"
}

_ic_decide() {
    IC_REASON="$1"
    if [ "$1" = gate-unavailable ]; then IC_RESULT=refuse _IC_RC=30
    elif [ "$IC_PHASE" = enforce ]; then IC_RESULT=refuse _IC_RC=30
    else IC_RESULT=would-refuse _IC_RC=0
    fi
    case "$IC_PHASE" in
        enforce) IC_AUDIT="INTERACTION refused reason=$1" ;;
        shadow) IC_AUDIT="INTERACTION shadow reason=$1" ;;
        *) IC_AUDIT="" ;;
    esac
}

_ic_reset() {
    IC_PHASE="" IC_TARGET="" IC_RESULT="" IC_REASON="" IC_CATEGORY="" IC_AUDIT="" IC_NEXT="" IC_LIVE="" IC_EVAL=""
    _IC_RC=0 _IC_CLASS="" _IC_DISP="" _IC_FSHA="" _IC_SIDS="" _IC_EVID="-" _IC_DIRPATH="" _IC_FLOORS=""
}

_ic_split() {
    local s="$1$_IC_TAB"
    _FN=0
    _F=()
    while [ -n "$s" ]; do
        _F[_FN]=${s%%"$_IC_TAB"*}
        s=${s#*"$_IC_TAB"}
        _FN=$((_FN + 1))
    done
}

_ic_floor_hash() {
    printf '%s\n' "${1//,/$_IC_NL}" | _ic_sha256
}

_ic_ev_find() {
    local i=0
    _IC_EVI=-1
    while [ "$i" -lt "$_IC_NS" ]; do
        if [ "${_S_sid[$i]}" = "$1" ]; then _IC_EVI=$i; return 0; fi
        i=$((i + 1))
    done
    return 1
}

_ic_ev_line() {
    local l="$1" kind body sid i cls fsha flo re_sid='^[0-9]+\.[0-9]+\.[0-9a-f]{8}$' re_h='^[0-9a-f]{64}$' re_l='^[0-9a-f]{40}$'
    case "$l" in
        evidence-start=*) kind=start body=${l#evidence-start=} ;;
        evidence-classify=*) kind=classify body=${l#evidence-classify=} ;;
        evidence-class=*) kind=class body=${l#evidence-class=} ;;
        *) kind=end body=${l#evidence=} ;;
    esac
    case "$body" in *"$_IC_TAB$_IC_TAB"*|*"$_IC_TAB"|"$_IC_TAB"*) return 1 ;; esac
    _ic_split "$body"
    sid=${_F[0]:-}
    [[ $sid =~ $re_sid ]] || return 1
    case "$kind" in
        start|classify) [ "$_FN" -eq 1 ] || return 1 ;;
        class)
            [ "$_FN" -eq 4 ] || return 1
            cls=${_F[1]} fsha=${_F[2]} flo=${_F[3]}
            case "$cls" in NONE|DISJOINT|INTERACTION|CONFLICT|UNKNOWN) ;; *) return 1 ;; esac
            if [ "$fsha" = - ]; then
                [ "$flo" = - ] || return 1
            else
                [[ $fsha =~ $re_h ]] || return 1
                [ "$(_ic_floor_hash "$flo")" = "$fsha" ] || return 1
                if [ "$cls" = INTERACTION ]; then _IC_FLOORS="$_IC_FLOORS$fsha$_IC_TAB$flo$_IC_NL"; fi
            fi ;;
        end)
            [ "$_FN" -eq 8 ] || return 1
            case "${_F[1]}" in NONE|DISJOINT|INTERACTION|CONFLICT|UNKNOWN|-) ;; *) return 1 ;; esac
            [ "${_F[3]}" = - ] || [[ ${_F[3]} =~ $re_h ]] || return 1
            [ "${_F[4]}" = - ] || [[ ${_F[4]} =~ $re_l ]] || return 1
            case "${_F[6]}" in *[!0-9]*) return 1 ;; esac ;;
    esac
    if ! _ic_ev_find "$sid"; then
        [ "$kind" = start ] || return 1
        i=$_IC_NS
        _IC_NS=$((_IC_NS + 1))
        _S_sid[i]=$sid _S_cls[i]=0 _S_class[i]=0 _S_end[i]=0
        _S_c[i]="" _S_f[i]="" _S_ec[i]="" _S_ef[i]="" _S_el[i]="" _S_ep[i]="" _S_ex[i]="" _S_er[i]=""
        return 0
    fi
    i=$_IC_EVI
    case "$kind" in
        start) return 1 ;;
        classify)
            [ "${_S_cls[$i]}" = 0 ] && [ "${_S_class[$i]}" = 0 ] && [ "${_S_end[$i]}" = 0 ] || return 1
            _S_cls[i]=1 ;;
        class)
            [ "${_S_cls[$i]}" = 1 ] && [ "${_S_class[$i]}" = 0 ] && [ "${_S_end[$i]}" = 0 ] || return 1
            _S_class[i]=1
            _S_c[i]=${_F[1]}
            _S_f[i]=${_F[2]} ;;
        end)
            [ "${_S_end[$i]}" = 0 ] || return 1
            if [ "${_S_cls[$i]}" = 1 ]; then
                [ "${_S_class[$i]}" = 1 ] || return 1
                [ "${_F[1]}" = "${_S_c[$i]}" ] && [ "${_F[3]}" = "${_S_f[$i]}" ] || return 1
            else
                [ "${_F[1]}" = - ] && [ "${_F[2]}" = - ] && [ "${_F[3]}" = - ] || return 1
            fi
            _S_end[i]=1
            _S_ec[i]=${_F[1]}
            _S_ed[i]=${_F[2]}
            _S_ef[i]=${_F[3]}
            _S_el[i]=${_F[4]}
            _S_ep[i]=${_F[5]}
            _S_ex[i]=${_F[6]}
            _S_er[i]=${_F[7]}
            _IC_ENDED="$_IC_ENDED$i " ;;
    esac
    return 0
}

_ic_evidence() {
    local i=0 l wf=1 e ended="" cl="" cls="" st=""
    _IC_NS=0 _IC_ENDED="" _IC_FLOORS="" _IC_WF=1 _IC_SIDS="" _IC_NENDED=0 _IC_NCLASSIFYING=0 _IC_NSTARTED=0 _IC_NCLASSIFIED=0 _IC_DECIDE=-1
    _S_sid=() _S_cls=() _S_class=() _S_end=() _S_c=() _S_f=() _S_ec=() _S_ed=() _S_ef=() _S_el=() _S_ep=() _S_ex=() _S_er=()
    [ "$_IC_CAPOK" -eq 1 ] || { _IC_WF=0; return 0; }
    while [ "$i" -lt "$_IC_NCAP" ]; do
        l=${_CAPL[$i]}
        case "$l" in
            evidence-start=*|evidence-classify=*|evidence-class=*|evidence=*) _ic_ev_line "$l" || wf=0 ;;
        esac
        i=$((i + 1))
    done
    [ "$_IC_UNTERM" -eq 0 ] || wf=0
    if [ "$wf" -eq 0 ]; then _IC_WF=0; return 0; fi
    for e in $_IC_ENDED; do
        _IC_NENDED=$((_IC_NENDED + 1))
        _IC_DECIDE=$e
        if [ "${_S_cls[$e]}" = 1 ]; then ended="$ended${ended:+,}${_S_sid[$e]}/${_S_ec[$e]}/${_S_ef[$e]}"; else ended="$ended${ended:+,}=${_S_sid[$e]}"; fi
    done
    i=0
    while [ "$i" -lt "$_IC_NS" ]; do
        if [ "${_S_end[$i]}" = 0 ]; then
            if [ "${_S_class[$i]}" = 1 ]; then
                cl="$cl${cl:+,}~${_S_sid[$i]}/${_S_c[$i]}/${_S_f[$i]}"
                _IC_NCLASSIFIED=$((_IC_NCLASSIFIED + 1))
            elif [ "${_S_cls[$i]}" = 1 ]; then
                cls="$cls${cls:+,}?${_S_sid[$i]}"
                _IC_NCLASSIFYING=$((_IC_NCLASSIFYING + 1))
            else
                st="$st${st:+,}!${_S_sid[$i]}"
                _IC_NSTARTED=$((_IC_NSTARTED + 1))
            fi
        fi
        i=$((i + 1))
    done
    for e in "$ended" "$cl" "$cls" "$st"; do
        [ -z "$e" ] || _IC_SIDS="$_IC_SIDS${_IC_SIDS:+,}$e"
    done
    return 0
}

_ic_consistent() {
    local e=$_IC_DECIDE r="$IC_REASON" k
    [ "$e" -ge 0 ] || return 1
    if [ "$IC_RESULT" = pass ]; then
        [ "${_S_class[$e]}" = 1 ] && [ "${_S_ex[$e]}" = 0 ] && [ "${_S_ec[$e]}" = "$_E_class" ] && [ "${_S_el[$e]}" = "$_E_live" ] && [ "${_S_ep[$e]}" = "$_E_proof" ]
        return
    fi
    case "$r" in
        blocked-retry:fetch)
            if [ "${_S_class[$e]}" = 0 ]; then
                [ "${_S_ex[$e]}" = 2 ] && [ "${_S_er[$e]}" = "$r" ]
            else
                [ "${_S_ex[$e]}" = 0 ] || { [ "${_S_ex[$e]}" = 2 ] && [ "${_S_ec[$e]}" = UNKNOWN ] && [ "${_S_ef[$e]}" = - ] && [ "${_S_er[$e]}" = "$r" ]; }
            fi ;;
        main-moving)
            [ "$_IC_NENDED" -eq 2 ] && [ "$_IC_NS" -eq 2 ] || return 1
            for k in $_IC_ENDED; do [ "${_S_class[$k]}" = 1 ] && [ "${_S_ex[$k]}" = 0 ] || return 1; done
            return 0 ;;
        blocked-retry:status-*)
            k=${r#blocked-retry:status-}
            [ "${_S_class[$e]}" = 1 ] && [ "${_S_ex[$e]}" = "$k" ] ;;
        *)
            [ "${_S_class[$e]}" = 1 ] && [ "${_S_ex[$e]}" != 0 ] && [ "${_S_er[$e]}" = "$r" ] ;;
    esac
}

_ic_evidence_field() {
    _IC_EVID=none _IC_SIDS=""
    if [ "$_IC_GRP" = U0 ]; then _IC_SIDS=""; return 0; fi
    _ic_evidence
    if [ "$_IC_WF" -eq 0 ]; then _IC_EVID=missing _IC_SIDS=""; return 0; fi
    if [ "$_IC_NCLASSIFYING" -gt 0 ]; then _IC_EVID=missing; return 0; fi
    if [ "$_IC_GRP" != S ] && [ "$_IC_NS" -eq 0 ]; then _IC_EVID=none; return 0; fi
    if [ "$_IC_GRP" = U1 ]; then _IC_EVID=partial; return 0; fi
    if [ "$_IC_GRP" = S ] && [ "$_IC_NS" -ge 1 ] && [ "$_IC_NCLASSIFIED" -eq 0 ] && [ "$_IC_NSTARTED" -eq 0 ] && [ "$_IC_NENDED" -ge 1 ]; then
        if _ic_consistent; then
            _IC_EVID=ok
            _IC_CLASS=${_S_ec[$_IC_DECIDE]} _IC_DISP=${_S_ed[$_IC_DECIDE]} _IC_FSHA=${_S_ef[$_IC_DECIDE]}
        else
            _IC_EVID=mismatch
        fi
        return 0
    fi
    _IC_EVID=missing
}

_ic_capture_load() {
    local f="$1"
    _CAPL=()
    _IC_NCAP=0 _IC_UNTERM=0
    case "$f" in "$_IC_DIRPATH"/*) ;; *) return 1 ;; esac
    _ic_capture_lines < "$f"
}

_ic_capture_lines() {
    local l n=0 rc
    while :; do
        IFS= read -r l
        rc=$?
        if [ "$rc" -ne 0 ]; then
            if [ -n "$l" ]; then _CAPL[n]=$l; n=$((n + 1)); _IC_UNTERM=1; fi
            break
        fi
        _CAPL[n]=$l
        n=$((n + 1))
    done
    _IC_NCAP=$n
}

_ic_pass_audit() {
    local rest="$1 " w ncls=0 nlive=0 nproof=0 other=0 cls="" live="" proof="" re_h='^[0-9a-f]{64}$' re_l='^[0-9a-f]{40}$'
    while [ -n "$rest" ]; do
        w=${rest%% *}
        rest=${rest#* }
        case "$w" in
            class=*) ncls=$((ncls + 1)); cls=${w#class=} ;;
            live=*) nlive=$((nlive + 1)); live=${w#live=} ;;
            proof=*) nproof=$((nproof + 1)); proof=${w#proof=} ;;
            *) other=1 ;;
        esac
    done
    if [ "$other" -eq 1 ] || [ "$ncls" -ne 1 ]; then _IC_FAIL=audit-shape; return 1; fi
    case "$cls" in NONE|DISJOINT|INTERACTION) ;; *) _IC_FAIL=class; return 1 ;; esac
    if [ "$nlive" -ne 1 ] || ! [[ $live =~ $re_l ]]; then _IC_FAIL=live; return 1; fi
    if [ "$nproof" -ne 1 ] || { [ "$proof" != - ] && ! [[ $proof =~ $re_h ]]; }; then _IC_FAIL=proof; return 1; fi
    if { [ "$cls" = INTERACTION ] && [ "$proof" = - ]; } || { [ "$cls" != INTERACTION ] && [ "$proof" != - ]; }; then _IC_FAIL=class-proof; return 1; fi
    _E_class=$cls _E_live=$live _E_proof=$proof
    return 0
}

_ic_envelope() {
    local i=0 nev=0 nend=0 l
    _IC_FAIL="" _E_kind="" _E_class="" _E_live="" _E_proof=""
    if [ "$_IC_NCAP" -eq 0 ]; then _IC_FAIL=framing; return 1; fi
    if [ "${_CAPL[$((_IC_NCAP - 1))]}" != "end=1" ] || [ "$_IC_UNTERM" -eq 1 ]; then _IC_FAIL=no-end; return 1; fi
    while [ "$i" -lt "$_IC_NCAP" ]; do
        l=${_CAPL[$i]}
        case "$l" in
            evidence=*) nend=$((nend + 1)); nev=$((nev + 1)) ;;
            evidence-start=*|evidence-classify=*|evidence-class=*) nev=$((nev + 1)) ;;
            *) break ;;
        esac
        i=$((i + 1))
    done
    if [ "$nend" -gt 2 ] || [ "$nev" -gt 8 ] || [ "$_IC_NCAP" -ne $((i + 6)) ]; then _IC_FAIL=framing; return 1; fi
    case "${_CAPL[$i]}" in phase=*) ;; *) _IC_FAIL=framing; return 1 ;; esac
    case "${_CAPL[$((i + 1))]}" in rc=*) ;; *) _IC_FAIL=framing; return 1 ;; esac
    case "${_CAPL[$((i + 2))]}" in audit=*) ;; *) _IC_FAIL=framing; return 1 ;; esac
    case "${_CAPL[$((i + 3))]}" in reason=*) ;; *) _IC_FAIL=framing; return 1 ;; esac
    case "${_CAPL[$((i + 4))]}" in next=*) ;; *) _IC_FAIL=framing; return 1 ;; esac
    _E_phase=${_CAPL[$i]#phase=}
    _E_rc=${_CAPL[$((i + 1))]#rc=}
    _E_audit=${_CAPL[$((i + 2))]#audit=}
    _E_reason=${_CAPL[$((i + 3))]#reason=}
    _E_next=${_CAPL[$((i + 4))]#next=}
    if [ "$_E_phase" != "$IC_PHASE" ]; then _IC_FAIL=phase-mismatch; return 1; fi
    case "$_E_rc" in 0|30) ;; *) _IC_FAIL="rc-value"; return 1 ;; esac
    if [ "$_E_rc" = 0 ]; then
        case "$_E_audit" in
            "") _IC_FAIL=target-disagreement; return 1 ;;
            "INTERACTION carry"*) _IC_FAIL=unexpected-carry; return 1 ;;
            "INTERACTION ok "*)
                _ic_pass_audit "${_E_audit#INTERACTION ok }" || return 1
                if [ -n "$_E_reason" ]; then _IC_FAIL="reason-mismatch"; return 1; fi
                _E_kind=pass ;;
            "INTERACTION shadow reason="*)
                if [ "$IC_PHASE" != shadow ]; then _IC_FAIL=audit-shape; return 1; fi
                if [ -z "$_E_reason" ] || [ "${_E_audit#INTERACTION shadow reason=}" != "$_E_reason" ]; then _IC_FAIL="reason-mismatch"; return 1; fi
                _E_kind=would-refuse ;;
            *) _IC_FAIL=audit-shape; return 1 ;;
        esac
    else
        case "$_E_audit" in
            "INTERACTION refused reason="*)
                if [ "$IC_PHASE" != enforce ]; then _IC_FAIL=audit-shape; return 1; fi
                if [ -z "$_E_reason" ] || [ "${_E_audit#INTERACTION refused reason=}" != "$_E_reason" ]; then _IC_FAIL="reason-mismatch"; return 1; fi
                _E_kind=refuse ;;
            *) _IC_FAIL=audit-shape; return 1 ;;
        esac
    fi
    return 0
}

_ic_finish() {
    local secs
    IC_CATEGORY=$(interaction_reason_category "$IC_RESULT" "$IC_REASON")
    secs=$(($(_ic_now) - $1))
    [ "$secs" -ge 0 ] || secs=0
    _ic_write_log "$(_ic_logline "$secs")" "$_IC_FLOORS"
    _ic_cleanup
    return "$_IC_RC"
}

_ic_dec() {
    local v="$1"
    case "$v" in ''|*[!0-9]*) return 1 ;; esac
    while [ "${#v}" -gt 1 ] && [ "${v#0}" != "$v" ]; do v=${v#0}; done
    [ "${#v}" -le 6 ] || return 1
    printf '%s' "$v"
}

_ic_bound() {
    local b
    b=$(_ic_dec "${1:-}") || b=300
    [ "$b" -ge 1 ] && [ "$b" -le 300 ] || b=300
    printf '%s' "$b"
}

interaction_call() {
    local nwo="${4:-}" base_ref="${7:-}" bound b start out tbin="" crc=0 started=0 st="" v t
    _ic_reset
    _IC_VIA="${1:-}" _IC_RUN="${2:-}" _IC_CHECK="${3:-}" _IC_PR="${5:-}" _IC_HEAD="${6:-}" _IC_EVID=none
    _ic_next_eval "$_IC_RUN"
    bound=$(_ic_bound "${8:-}")
    b=$bound
    if t=$(_ic_dec "${INTERACTION_CALL_TIMEOUT:-}"); then [ "$t" -eq 0 ] || [ "$t" -ge "$b" ] || b=$t; fi
    start=$(_ic_now)
    _IC_TEND=$((start + bound + 15))
    IC_PHASE=unknown IC_TARGET=unknown _IC_GRP=U0
    _ic_budget 3 $((b + 12))
    if [ "$_IC_B" -ge 1 ]; then
        _IC_OUT=""
        out=$(_ic_bounded "$_IC_B" 0 _ic_step_preflight "$nwo" "$_IC_PR" "$base_ref")
        if _ic_kv phase "$out"; then case "$_IC_V" in shadow|enforce) IC_PHASE=$_IC_V ;; esac; fi
        if _ic_kv target "$out"; then case "$_IC_V" in yes|no) IC_TARGET=$_IC_V ;; esac; fi
        if _ic_kv tbin "$out"; then case "$_IC_V" in /*) tbin=$_IC_V ;; esac; fi
    fi
    if [ "$IC_TARGET" = no ]; then
        IC_PHASE=- IC_RESULT=skip IC_REASON="" _IC_RC=0
        _ic_finish "$start"
        return
    fi
    if [ "$IC_PHASE" = unknown ]; then _ic_decide gate-unavailable; _ic_finish "$start"; return; fi
    if [ "$IC_TARGET" = unknown ]; then _ic_decide blocked-retry:target-unknown; _ic_finish "$start"; return; fi
    if [ -z "$tbin" ]; then _ic_decide blocked-retry:timeout-tool-missing; _ic_finish "$start"; return; fi
    if ! _ic_mkcall "$tbin" $((b + 11)); then _ic_decide blocked-retry:gate-abnormal:capture; _ic_finish "$start"; return; fi
    _ic_budget $((b + 5)) 6
    if [ "$_IC_B" -ge 1 ]; then
        started=1
        _IC_OUT=""
        _ic_bounded "$_IC_B" 5 _ic_step_child "$_IC_DIRPATH" "$_IC_VIA" "$IC_EVAL" "$nwo" "$_IC_PR" "$_IC_HEAD" "$base_ref" || crc=$?
    else
        crc=124
    fi
    _IC_NCAP=0 _IC_UNTERM=0 _IC_CAPOK=0 _CAPL=()
    if [ "$started" -eq 1 ]; then
        _ic_budget 1 5
        if [ "$_IC_B" -ge 1 ]; then
            _IC_OUT=""
            _ic_bounded "$_IC_B" 1 _ic_step_capread "$_IC_DIRPATH/cap" "$_IC_DIRPATH/cap.copy" "$_IC_DIRPATH/cap.state" || true
            if [ -f "$_IC_DIRPATH/cap.state" ]; then read -r st < "$_IC_DIRPATH/cap.state" || true; fi
            if [ "$st" = ok ]; then _IC_CAPOK=1; _ic_capture_load "$_IC_DIRPATH/cap.copy"; fi
        fi
    fi
    case "$crc" in
        3) _ic_decide gate-unavailable; _IC_GRP=U1 ;;
        124|137) _ic_decide blocked-retry:gate-timeout; _IC_GRP=U1; [ "$started" -eq 1 ] || _IC_GRP=U0 ;;
        0)
            _IC_GRP=U1
            if [ "$st" = size ]; then _ic_decide blocked-retry:gate-abnormal:capture-size
            elif [ "$_IC_CAPOK" -ne 1 ]; then _ic_decide blocked-retry:gate-abnormal:capture-read
            elif ! _ic_envelope; then _ic_decide "blocked-retry:gate-abnormal:$_IC_FAIL"
            else
                _IC_GRP=S
                IC_AUDIT=$_E_audit IC_NEXT=$_E_next
                case "$_E_kind" in
                    pass) IC_RESULT=pass IC_REASON="" IC_LIVE=$_E_live _IC_RC=0 ;;
                    would-refuse) IC_RESULT=would-refuse IC_REASON=$_E_reason _IC_RC=0 ;;
                    refuse) IC_RESULT=refuse IC_REASON=$_E_reason _IC_RC=30 ;;
                esac
                [ "$IC_REASON" != blocked-retry:helper-missing ] || _IC_GRP=G
            fi ;;
        *) _ic_decide "blocked-retry:gate-abnormal:child-exit-$crc"; _IC_GRP=U1 ;;
    esac
    _ic_evidence_field
    v=$_IC_FLOORS
    : "$v"
    _ic_finish "$start"
}

interaction_tip_check() {
    local pr="${4:-}" expected="${6:-}" bound tb start out tbin="" tip="" late=0 live="" rc=0 re_l='^[0-9a-f]{40}$'
    _ic_reset
    _IC_VIA="${1:-}" _IC_RUN="${2:-}" _IC_CHECK="${3:-}" _IC_PR="$pr" _IC_HEAD="${5:-}"
    IC_TARGET=yes IC_PHASE=unknown _IC_GRP=U0
    case "$_IC_CHECK" in late-tip|retry-late-tip) late=1 ;; esac
    bound=$(_ic_bound "${7:-}")
    tb=$bound
    [ "$tb" -le 10 ] || tb=10
    start=$(_ic_now)
    _IC_TEND=$((start + tb + 12))
    _ic_budget 3 $((tb + 8))
    if [ "$_IC_B" -ge 1 ]; then
        _IC_OUT=""
        out=$(_ic_bounded "$_IC_B" 0 _ic_step_phase_tool)
        if _ic_kv phase "$out"; then case "$_IC_V" in shadow|enforce) IC_PHASE=$_IC_V ;; esac; fi
        if _ic_kv tbin "$out"; then case "$_IC_V" in /*) tbin=$_IC_V ;; esac; fi
    fi
    if [ "$IC_PHASE" = unknown ]; then _ic_decide gate-unavailable; _ic_finish "$start"; return; fi
    if [ -z "$tbin" ]; then
        if [ "$late" -eq 1 ]; then IC_RESULT=moved IC_REASON="" _IC_RC=1; else _ic_decide blocked-retry:timeout-tool-missing; fi
        _ic_finish "$start"; return
    fi
    if [ "$late" -eq 0 ] && ! [[ $expected =~ $re_l ]]; then _ic_decide no-validated-tip; _ic_finish "$start"; return; fi
    if _ic_mkcall "" $((tb + 5)); then
        _ic_budget $((tb + 2)) 5
        if [ "$_IC_B" -ge 1 ]; then
            _IC_OUT=""
            _ic_bounded "$_IC_B" 2 _ic_step_tip "$_IC_DIRPATH/tip" || rc=$?
            if [ "$rc" -eq 0 ] && [ -f "$_IC_DIRPATH/tip" ]; then
                read -r live _ < "$_IC_DIRPATH/tip" || true
                if [[ $live =~ $re_l ]]; then tip=$live; fi
            fi
        fi
    fi
    IC_LIVE=$tip
    if [ -n "$tip" ] && [ "$tip" = "$expected" ]; then
        IC_RESULT=pass IC_REASON="" _IC_RC=0
    elif [ "$late" -eq 1 ]; then
        IC_RESULT=moved IC_REASON="" _IC_RC=1
    elif [ -z "$tip" ]; then
        _ic_decide blocked-retry:tip-unreadable
    else
        _ic_decide main-moved-at-merge
    fi
    _ic_finish "$start"
}

interaction_receipt() {
    local via="${1:-}" run="${2:-}" pr="${3:-}" head="${4:-}" verdicts="${5:-}" result="${6:-}" reason="${7:-}" merged="${8:-}"
    _ic_reset
    _IC_VIA=$via _IC_RUN=$run _IC_CHECK=outcome _IC_PR=$pr _IC_HEAD=$head
    case "$result" in merged|not-merged|unconfirmed) ;; *) result=unconfirmed reason=${reason:-bad-result} ;; esac
    IC_PHASE=- IC_TARGET=yes IC_RESULT=$result IC_REASON=$reason IC_LIVE=$merged _IC_SIDS=$verdicts _IC_EVID=-
    [ "$result" != merged ] || IC_REASON=""
    IC_CATEGORY=$(interaction_reason_category "$IC_RESULT" "$IC_REASON")
    _IC_TEND=$(($(_ic_now) + 100))
    _ic_write_log "$(_ic_logline 0)" ""
    return 0
}

interaction_confirm() {
    local nwo="${1:-}" pr="${2:-}" head="${3:-}" base="${4:-}" verdicts="${5:-}" reason="${6:-refused}" via run
    local i=1 st="" hd="" bs="" x ok=0 anyopen=0 final="" entry rest uncertain=0 result res_reason="" merged="" dir=""
    local re_l='^[0-9a-f]{40}$' gap=2
    if [ "${HIMMEL_TEST:-}" = 1 ]; then case "${INTERACTION_TEST_CONFIRM_GAP:-}" in ''|*[!0-9.]*) ;; *) gap=$INTERACTION_TEST_CONFIRM_GAP ;; esac; fi
    via="${INTERACTION_VIA:-$_IC_VIA}"
    run="${INTERACTION_RUN:-$_IC_RUN}"
    _IC_TEND=$(($(_ic_now) + 100))
    rest="$verdicts,"
    while [ -n "$rest" ]; do
        entry=${rest%%,*}
        rest=${rest#*,}
        [ "${entry%%@*}" != uncertain ] || uncertain=1
    done
    if _ic_mkcall "" 4; then
        dir=$_IC_DIRPATH
        while [ "$i" -le 3 ]; do
            _ic_budget 12 4
            [ "$_IC_B" -ge 1 ] || break
            _IC_OUT="$dir/gh.$i"
            _ic_bounded "$_IC_B" 1 _ic_step_gh "$nwo" "$pr" || true
            _IC_OUT=""
            st="" hd="" bs="" x=""
            if [ -f "$dir/gh.$i" ]; then IFS=' ' read -r st hd bs x < "$dir/gh.$i" || true; fi
            if [ -z "$x" ] && [ -n "$bs" ] && [[ $hd =~ $re_l ]]; then
                case "$st" in
                    MERGED|CLOSED) ok=1; final="$st $hd $bs"; break ;;
                    OPEN) ok=1; anyopen=1 ;;
                esac
            fi
            if [ "$i" -lt 3 ]; then sleep "$gap"; fi
            i=$((i + 1))
        done
        _ic_cleanup
    fi
    if [ -n "$final" ]; then
        st=${final%% *}
        rest=${final#* }
        hd=${rest%% *}
        bs=${rest#* }
        case "$st" in
            CLOSED) result=not-merged res_reason=closed ;;
            *)
                if [ "$hd" != "$head" ]; then result=not-merged res_reason=head-mismatch merged=$hd
                elif [ "$bs" != "$base" ]; then result=not-merged res_reason=base-mismatch
                else result=merged merged=$hd
                fi ;;
        esac
    elif [ "$ok" -eq 0 ]; then
        result=unconfirmed res_reason=state-unreadable
    elif [ "$uncertain" -eq 1 ]; then
        result=unconfirmed res_reason=open
    else
        result=not-merged res_reason=$reason
    fi
    : "$anyopen"
    interaction_receipt "$via" "$run" "$pr" "$head" "${verdicts:--}" "$result" "$res_reason" "$merged"
}
