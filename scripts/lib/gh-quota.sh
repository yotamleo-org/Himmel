#!/usr/bin/env bash
# gh-quota.sh — one quota gate for every GitHub caller, one floor per bucket. Sourced, never executed.
# bash 3.2-safe: no mapfile, readarray, associative arrays, flock, or GNU-only date.
#
# Three classes of caller:
#   scan   ghq_scan_gate before spending; paused = nothing spent, no fallback to main
#   gate   never pauses before its first call; reads quota.tsv only to word a refusal it got,
#          and, once a read token was refused, to keep a REST-core read off a main token whose
#          core row is under the floor (gh-read.sh exits 75 with the QUOTA-PAUSE line)
#   write  never pauses
#
#   ghq_is_rate_limited <stderr text>   rc 0 = a rate limit. Give it STDERR only:
#                                       stdout is PR bodies, which can carry the phrase
#   ghq_bucket_of <gh args...>          prints graphql or core
#   ghq_refresh                         probes each token's GraphQL and core buckets
#                                       and rewrites quota.tsv; a no-op under 170 s old.
#                                       Stops at the first timed-out probe (the rest are
#                                       marked timed-out) and after 20 s in all
#   ghq_read <token> <bucket>           no network; sets GHQ_REMAINING GHQ_LIMIT GHQ_RESET
#                                       GHQ_OBSERVED GHQ_STATE; rc 1 = no such row
#   ghq_low <bucket> [<floor>]          rc 0 when the last ghq_read row is refused, or ok with no number or under <floor> (ghq_floor)
#   ghq_scan_gate <token> <bucket> <caller>
#                                       rc 0 proceed; rc 75 paused, the line printed on stdout
#   ghq_line <token> <bucket> <caller> rate-limit [<refused-at epoch>]
#   ghq_line <token> <bucket> <caller> stall [<seconds>]
#                                       the one line a caller prints. A gate's line names
#                                       remaining and reset only from a row observed at or
#                                       after the refusal, and never a floor
#   ghq_mark_blocked <key> <ref> <caller> <bucket> <reason>
#                                       blocked/<key>.<ref> for the waiter; keeps first_epoch,
#                                       unions buckets and routes, stores / as %2F, and
#                                       never fails the caller
#   ghq_routes <caller>                 the tokens a caller's reads ride: read,main or main
#   ghq_scan_token <caller>             the token a scan gates on: read when its reads ride
#                                       the read token and one is configured, else main
#   ghq_scan_gate_routed <token> <bucket> <caller>
#                                       ghq_scan_gate on <token>; for read, also on main
#                                       unless the read row is ok, since a refused read
#                                       token (a 401) is retried on main
#   ghq_row_ok <token> <bucket>         rc 0 when quota.tsv holds an ok row for it
#   ghq_wait_core <max_wait_s> [sleep] [main]
#                                       probe the core bucket of read, read2 and main (only
#                                       main when named), write their rows, and sleep to the
#                                       earliest reset when all are under the core floor
#   ghq_core_low                        rc 0 when every live core row is under the core floor
#
# Tokens in quota.tsv: main, read (himmel_github_token_vm2), read2 (himmel_github_token_vm).
#
# Floors (ghq_floor): a scan pauses, a gate waits and cr-thread-recorder.sh parks a token under the same
# number for a bucket. A value that is not a whole number reads as 500, never as the other variable.
#   graphql  500   GHQ_SCAN_FLOOR moves it; GH_BUDGET_FLOOR overrides that
#   core     500   GHQ_SCAN_FLOOR moves it; gh-read.sh parks a token under it and ghq_wait_core waits under it
# Not floors of this gate: CHECK_CI_API_FLOOR (300, gh-ci-cache.sh: which API check-ci reads and when it refuses
# the other; its waits use ghq_floor), and 1500 in ci-guardrail.sh (CIGUARD_MIN_REMAINING) and gh-graphql-callers.sh.
#
# Env: HIMMEL_QUOTA_DIR (default ~/.himmel/state/quota), GH_BUDGET_FLOOR, GHQ_SCAN_FLOOR, GHQ_PROBE_TIMEOUT (10),
# GHQ_GH_CMD (gh), GHQ_REPO (owner/name for a marker; default from the origin remote).
#
# quota.tsv rows, tab-separated: token bucket remaining limit reset observed state
# (state: ok, refused, timed-out, unreadable; - for an unknown field). Probes
# never go through the router (gh-read.sh), which would fall back to main and
# report main's number under the read token's name. Never `gh api rate_limit`:
# it reports the REST core bucket, not GraphQL.

_GHQ_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/timeout-bin.sh
. "$_GHQ_HERE/timeout-bin.sh" 2>/dev/null
# shellcheck source=scripts/lib/prim.sh
declare -F atomic_write >/dev/null 2>&1 || . "$_GHQ_HERE/prim.sh"

# shellcheck disable=SC2034  # GHQ_* are the caller-facing results of ghq_read
GHQ_REMAINING=""; GHQ_LIMIT=""; GHQ_RESET=""; GHQ_OBSERVED=""; GHQ_STATE=""
# shellcheck disable=SC2034  # GHB_* are the caller-facing results of the probe and the wait
GHB_REMAINING=""; GHB_RESET=""; GHB_LIMIT=""; GHB_STATE=""; GHB_WAITED=0

_ghq_dir() { printf '%s' "${HIMMEL_QUOTA_DIR:-$HOME/.himmel/state/quota}"; }

ghq_floor() {
    local v="${GHQ_SCAN_FLOOR:-500}"
    [ "${1:-}" != graphql ] || v="${GH_BUDGET_FLOOR:-$v}"
    case "$v" in ''|*[!0-9]*) v=500 ;; esac
    printf '%s' "$v"
}

_ghb_bounded() {
    local t="$1" tok="$2"
    export -n tok
    shift 2
    if [ -n "$tok" ]; then
        GH_TOKEN="$tok" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" --foreground "$t"} "${GHQ_GH_CMD:-gh}" "$@"
    else
        ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" --foreground "$t"} "${GHQ_GH_CMD:-gh}" "$@"
    fi
}

_ghb_read_token() {
    if declare -F _ghr_load >/dev/null 2>&1; then
        _ghr_load
        printf '%s' "$_GHR_TOK"
        return 0
    fi
    (
        # shellcheck source=scripts/lib/gh-read.sh
        . "$_GHQ_HERE/gh-read.sh" 2>/dev/null || exit 0
        _ghr_load
        printf '%s' "$_GHR_TOK"
    )
}

_ghb_read_token2() {
    if declare -F _ghr_load >/dev/null 2>&1; then
        _ghr_load
        # shellcheck disable=SC2031  # read here in the caller's shell, set by _ghr_load there
        printf '%s' "$_GHR_TOK2"
        return 0
    fi
    (
        # shellcheck source=scripts/lib/gh-read.sh
        . "$_GHQ_HERE/gh-read.sh" 2>/dev/null || exit 0
        _ghr_load
        printf '%s' "$_GHR_TOK2"
    )
}

ghq_fingerprint() {
    { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null; } | cut -c1-16
}

ghq_main_fingerprint() {
    local t="${GH_TOKEN:-${GITHUB_TOKEN:-}}" f="${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}/hosts.yml"
    export -n t
    if [ -n "$t" ]; then printf '%s' "$t" | ghq_fingerprint; return 0; fi
    { echo stored; stat -Lc '%i %s %y' "$f" 2>/dev/null || stat -Lf '%i %z %Fm' "$f" 2>/dev/null; } | ghq_fingerprint  # gnu-ok: GNU stat first, BSD stat -f fallback
}

_ghq_account_in() {
    printf '%s\n' "${1:-}" | grep -oE '"id": *[0-9]+' | head -n 1 | tr -dc '0-9'
}

ghq_slot_replaced() {
    awk -F'\t' -v n="$1" -v p="$2" 'NF == 4 && $1 == n && n != "main" { old = $2 } END { exit !(old != "" && old != p) }' "$(_ghq_dir)/accounts.tsv" 2>/dev/null
}

_ghq_drop_rows() {
    [ ! -s "$1" ] || awk -F'\t' -v t="$2" '$1 != t' "$1" 2>/dev/null | atomic_write "$1" 2>/dev/null
}

ghq_account_put() {
    local f
    f="$(_ghq_dir)/accounts.tsv"
    [ -n "$2" ] || return 0
    mkdir -p "${f%/*}" 2>/dev/null || return 0
    if ghq_slot_replaced "$1" "$2"; then with_lock "${f%/*}/.lock" _ghq_drop_rows "${f%/*}/quota.tsv" "$1" >/dev/null 2>&1 || return 0; fi
    {
        [ ! -f "$f" ] || awk -F'\t' -v n="$1" -v p="$2" 'NF == 4 && !($1 == n && (n != "main" || $2 == p))' "$f" | tail -n 9
        printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$(date +%s)"
    } 2>/dev/null | atomic_write "$f" 2>/dev/null
    return 0
}

ghq_account_known() {
    awk -F'\t' -v p="$1" -v now="$(date +%s)" \
        'NF == 4 && $2 == p && ($3 != "-" || now - $4 < 600) { a = $3 } END { if (a != "") print a }' "$(_ghq_dir)/accounts.tsv" 2>/dev/null
}

ghq_account() {
    local name="$1" fp="$2" tok="${3:-}" dir acct t="${GH_READ_TIMEOUT:-5}"
    export -n tok
    dir=$(_ghq_dir)
    [ -n "$fp" ] || { echo -; return 0; }
    acct=$(ghq_account_known "$fp")
    if [ -n "$acct" ]; then
        if ghq_slot_replaced "$name" "$fp"; then ghq_account_put "$name" "$fp" "$acct"; fi
        echo "$acct"
        return 0
    fi
    { mkdir -p "$dir" && [ -w "$dir" ]; } 2>/dev/null || { printf '%s\n' -new; return 0; }
    case "$t" in ''|*[!0-9]*|0) t=5 ;; esac
    [ "$t" -le 5 ] || t=5
    acct=$(_ghb_bounded "$t" "$tok" api -i user 2>/dev/null </dev/null) || acct=""
    acct=$(_ghq_account_in "$acct")
    ghq_account_put "$name" "$fp" "${acct:--}"
    printf '%s\n' "${acct:--new}"
}

_ghb_probe() {
    local who="$1" out rc t tok="" now ra acct=""
    shift
    GHB_REMAINING=""; GHB_RESET=""; GHB_LIMIT=""; GHB_STATE=unreadable
    t="${GHQ_PROBE_TIMEOUT:-10}"
    case "$t" in ''|*[!0-9]*) t=10 ;; esac
    case "$who" in
        read|read2)
            if [ "$who" = read2 ]; then tok=$(_ghb_read_token2); else tok=$(_ghb_read_token); fi
            export -n tok
            if [ -z "$tok" ]; then GHB_STATE=none; return 1; fi
            out=$(_ghb_bounded "$t" "$tok" "$@" 2>&1); rc=$? ;;
        main)
            out=$(_ghb_bounded "$t" "" "$@" 2>&1); rc=$? ;;
        *)
            if declare -F gh_read >/dev/null 2>&1; then
                out=$(GH_READ_QUIET=1 GH_READ_TIMEOUT="$t" bash "$_GHQ_HERE/gh-read.sh" "$@" 2>&1); rc=$?
            else
                out=$(_ghb_bounded "$t" "" "$@" 2>&1); rc=$?
            fi ;;
    esac
    out=$(printf '%s\n' "$out" | tr -d '\r')
    [ "$rc" -ne 0 ] || acct=$(_ghq_account_in "$out")
    if [ -n "$acct" ]; then
        case "$who" in
            read|read2) ghq_account_put "$who" "$(printf '%s' "$tok" | ghq_fingerprint)" "$acct" ;;
            main) ghq_account_put main "$(ghq_main_fingerprint)" "$acct" ;;
        esac
    fi
    GHB_REMAINING=$(printf '%s\n' "$out" | awk -F': *' 'tolower($1)=="x-ratelimit-remaining" {print $2; exit}')
    GHB_RESET=$(printf '%s\n' "$out" | awk -F': *' 'tolower($1)=="x-ratelimit-reset" {print $2; exit}')
    GHB_LIMIT=$(printf '%s\n' "$out" | awk -F': *' 'tolower($1)=="x-ratelimit-limit" {print $2; exit}')
    ra=$(printf '%s\n' "$out" | awk -F': *' 'tolower($1)=="retry-after" {print $2; exit}')
    case "$GHB_LIMIT" in *[!0-9]*) GHB_LIMIT="" ;; esac
    case "$GHB_REMAINING" in
        ''|*[!0-9]*)
            GHB_REMAINING=""; GHB_RESET=""; GHB_LIMIT=""
            case "$rc" in 124|137) GHB_STATE=timed-out ;; esac
            return 1 ;;
    esac
    case "$GHB_RESET" in *[!0-9]*) GHB_RESET="" ;; esac
    case "$ra" in
        ''|*[!0-9]*) ;;
        *) now=$(date +%s); GHB_RESET=$((now + ra)) ;;
    esac
    GHB_STATE=ok
    if [ "$GHB_REMAINING" -eq 0 ] || { [ "$rc" -ne 0 ] && [ -n "$ra" ]; }; then GHB_STATE=refused; fi
    return 0
}

ghq_probe_graphql() {
    _ghb_probe "${1:-}" api -i graphql -f query='{rateLimit{remaining}}'
}

ghq_reset_sane() {
    local now
    case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
    now=$(date +%s)
    [ $(($1 - now)) -le 3700 ]
}

ghq_is_rate_limited() {
    printf '%s' "${1:-}" | grep -i -E 'rate limit|rate_limit|abuse detection|secondary rate' >/dev/null 2>&1
}

ghq_bucket_of() {
    local a a1="" a2="" graphql=0
    for a in "$@"; do
        [ "$a" = graphql ] && graphql=1
        case "$a" in -*) continue ;; esac
        if [ -z "$a1" ]; then a1="$a"; elif [ -z "$a2" ]; then a2="$a"; fi
    done
    case "$a1" in
        api) [ "$graphql" = 1 ] && { echo graphql; return 0; } ;;
        pr) [ "$a2" = diff ] || { echo graphql; return 0; } ;;
        issue|repo|project|label) echo graphql; return 0 ;;
    esac
    echo core
}

ghq_routes() {
    case "${1##*/}" in
        ready-check|ready-check.sh|check-ci|check-ci.sh|go|go.sh|tick|tick.sh|ready-go|ready-go.sh|shepherd|shepherd.sh) echo read,main ;;
        cr-disposition|cr-disposition.sh|next-dispatchable|next-dispatchable.sh|ticket-status|ticket-status.sh) echo read,main ;;
        *) echo main ;;
    esac
}

ghq_scan_token() {
    case ",$(ghq_routes "${1:-}")," in
        *,read,*) [ -z "$(_ghb_read_token)" ] || { echo read; return 0; } ;;
    esac
    echo main
}

ghq_scan_gate_routed() {
    local tok="${1:-}" bucket="${2:-}" caller="${3:-}"
    if [ "$tok" = read ]; then
        ghq_scan_gate read "$bucket" "$caller" || return $?
        ghq_row_ok read "$bucket" && return 0
    fi
    ghq_scan_gate main "$bucket" "$caller"
}

ghq_row_ok() {
    ghq_read "${1:-}" "${2:-}" && [ "$GHQ_STATE" = ok ]
}

_ghq_observed() {
    [ -s "$1" ] || return 0
    awk -F'\t' '
        NF != 7 || $6 !~ /^[0-9]+$/ { bad = 1; exit }
        { if (!n++ || $6 < lo) lo = $6 }
        END { if (!bad && n) print lo }
    ' "$1" 2>/dev/null
}

_ghq_row() {
    local st="${GHB_STATE:-unreadable}"
    case "$st" in ok|refused|timed-out) ;; *) st=unreadable ;; esac
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "${GHB_REMAINING:--}" "${GHB_LIMIT:--}" \
        "${GHB_RESET:--}" "$(date +%s)" "$st"
}

ghq_refresh() {
    local dir f obs now start tok bucket stop=0 rows="" probe_t left budget=20
    dir=$(_ghq_dir)
    f="$dir/quota.tsv"
    now=$(date +%s)
    obs=$(_ghq_observed "$f")
    if [ -n "$obs" ] && [ $((now - obs)) -ge 0 ] && [ $((now - obs)) -lt 170 ]; then return 0; fi
    probe_t="${GHQ_PROBE_TIMEOUT:-10}"
    case "$probe_t" in ''|*[!0-9]*) probe_t=10 ;; esac
    start=$SECONDS
    for tok in main read read2; do
        if [ "$tok" = read ] && [ -z "$(_ghb_read_token)" ]; then break; fi
        if [ "$tok" = read2 ] && [ -z "$(_ghb_read_token2)" ]; then break; fi
        for bucket in graphql core; do
            left=$((budget - (SECONDS - start)))
            [ "$left" -lt "$probe_t" ] || left="$probe_t"
            if [ "$stop" -eq 1 ] || [ "$left" -le 0 ]; then
                GHB_REMAINING=""; GHB_LIMIT=""; GHB_RESET=""; GHB_STATE=timed-out
            elif [ "$bucket" = graphql ]; then
                GHQ_PROBE_TIMEOUT="$left" ghq_probe_graphql "$tok"
            else
                GHQ_PROBE_TIMEOUT="$left" _ghb_probe "$tok" api -i user
            fi
            [ "$GHB_STATE" = timed-out ] && stop=1
            rows="$rows$(_ghq_row "$tok" "$bucket")
"
        done
    done
    { mkdir -p "$dir" && printf '%s' "$rows" | atomic_write "$f"; } 2>/dev/null
    return 0
}

ghq_read() {
    local line row_tok row_bucket
    GHQ_REMAINING=""; GHQ_LIMIT=""; GHQ_RESET=""; GHQ_OBSERVED=""; GHQ_STATE=""
    line=$(awk -F'\t' -v t="${1:-}" -v b="${2:-}" 'NF == 7 && $1 == t && $2 == b { print; exit }' "$(_ghq_dir)/quota.tsv" 2>/dev/null)
    [ -n "$line" ] || return 1
    # shellcheck disable=SC2034
    IFS="$(printf '\t')" read -r row_tok row_bucket GHQ_REMAINING GHQ_LIMIT GHQ_RESET GHQ_OBSERVED GHQ_STATE <<EOF
$line
EOF
    case "$GHQ_OBSERVED" in ''|*[!0-9]*) GHQ_STATE=""; return 1 ;; esac
    case "$GHQ_STATE" in ok|refused|timed-out|unreadable) ;; *) GHQ_STATE=""; return 1 ;; esac
    case "$GHQ_REMAINING" in ''|-|*[!0-9]*) GHQ_REMAINING="" ;; esac
    case "$GHQ_LIMIT" in ''|-|*[!0-9]*) GHQ_LIMIT="" ;; esac
    case "$GHQ_RESET" in ''|-|*[!0-9]*) GHQ_RESET="" ;; esac
    return 0
}

_ghq_reset_words() {
    local r="${1:-}" now when
    now=$(date +%s)
    if [ -z "$r" ] || ! ghq_reset_sane "$r" || [ "$r" -le "$now" ]; then
        printf 'unknown'
        return 0
    fi
    when=$(date -u -d "@$r" +%H:%M:%SZ 2>/dev/null || date -u -r "$r" +%H:%M:%SZ 2>/dev/null) || when=""
    if [ -n "$when" ]; then printf '%s (in %ss)' "$when" "$((r - now))"; else printf 'unknown'; fi
}

ghq_line() {
    local tok="${1:-}" bucket="${2:-}" caller="${3:-}" reason="${4:-}" extra="${5:-}" s detail=""
    caller="${caller##*/}"
    if [ "$reason" = stall ]; then
        s="$extra"
        case "$s" in ''|*[!0-9]*) s="${GH_READ_TIMEOUT:-120}" ;; esac
        printf 'GH-STALL github read timed out after %ss token=%s caller=%s nothing-was-judged\n' "$s" "$tok" "$caller"
        return 0
    fi
    case "$extra" in ''|*[!0-9]*) extra=$(date +%s) ;; esac
    if ghq_read "$tok" "$bucket" && [ "$GHQ_OBSERVED" -ge "$extra" ]; then
        [ -z "$GHQ_REMAINING" ] || detail=" remaining=$GHQ_REMAINING"
        detail="$detail reset=$(_ghq_reset_words "$GHQ_RESET")"
    fi
    printf 'QUOTA-PAUSE github %s token=%s%s caller=%s nothing-was-judged\n' "$bucket" "$tok" "$detail" "$caller"
}

ghq_scan_gate() {
    local tok="${1:-}" bucket="${2:-}" caller="${3:-}" floor
    floor=$(ghq_floor "$bucket")
    caller="${caller##*/}"
    ghq_refresh
    ghq_read "$tok" "$bucket" || return 0
    case "$GHQ_STATE" in
        timed-out)
            ghq_line "$tok" "$bucket" "$caller" stall "${GHQ_PROBE_TIMEOUT:-10}"
            return 75 ;;
        unreadable) return 0 ;;
    esac
    if ghq_low "$bucket" "$floor"; then
        printf 'QUOTA-PAUSE github %s token=%s remaining=%s floor=%s reset=%s caller=%s nothing-was-judged\n' \
            "$bucket" "$tok" "${GHQ_REMAINING:-unknown}" "$floor" "$(_ghq_reset_words "$GHQ_RESET")" "$caller"
        return 75
    fi
    return 0
}

ghq_low() {
    case "$GHQ_STATE" in
        refused) return 0 ;;
        ok) [ -z "$GHQ_REMAINING" ] || [ "$GHQ_REMAINING" -lt "${2-$(ghq_floor "${1:-}")}" ] ;;
        *) return 1 ;;
    esac
}

_ghq_put_row_locked() {
    local f="$1" t="$2" b="$3" row="$4"
    {
        [ ! -f "$f" ] || awk -F'\t' -v t="$t" -v b="$b" '!($1 == t && $2 == b)' "$f"
        printf '%s\n' "$row"
    } 2>/dev/null | atomic_write "$f" 2>/dev/null
}

_ghq_put_row() {
    local dir row
    dir=$(_ghq_dir)
    mkdir -p "$dir" 2>/dev/null || return 0
    row=$(_ghq_row "$1" "$2")
    with_lock "$dir/.lock" _ghq_put_row_locked "$dir/quota.tsv" "$1" "$2" "$row" >/dev/null 2>&1
    return 0
}

ghq_wait_graphql() {
    local max_wait="${1:-0}" sleep_cmd="${2:-sleep}"
    local floor jmax="${GH_BUDGET_JITTER_MAX:-15}"
    local now wait_s jitter human
    GHB_WAITED=0
    [ "${GH_BUDGET_PREFLIGHT:-1}" = 0 ] && return 0
    case "$max_wait" in ''|*[!0-9]*) max_wait=0 ;; esac
    floor=$(ghq_floor graphql)
    case "$jmax" in ''|*[!0-9]*) jmax=15 ;; esac

    ghq_probe_graphql || return 0
    [ "$GHB_REMAINING" -ge "$floor" ] && return 0

    now=$(date +%s)
    if [ -n "$GHB_RESET" ] && ghq_reset_sane "$GHB_RESET"; then
        wait_s=$((GHB_RESET - now + 2))
    else
        GHB_RESET=""
        wait_s=60
    fi
    [ "$wait_s" -lt 2 ] && wait_s=2

    human=$(date -d "@${GHB_RESET:-$((now + wait_s))}" +%H:%M:%S 2>/dev/null || date -r "${GHB_RESET:-$((now + wait_s))}" +%H:%M:%S 2>/dev/null || echo "epoch ${GHB_RESET:-?}")
    if [ "$max_wait" -gt 0 ] && [ "$wait_s" -gt "$max_wait" ]; then
        echo "gh-budget: GitHub GraphQL budget exhausted (remaining=$GHB_REMAINING, floor=$floor), resets at $human (in ${wait_s}s) — longer than the ${max_wait}s bound; not waiting" >&2
        return 1
    fi

    jitter=0
    [ "$jmax" -gt 0 ] && jitter=$((RANDOM % (jmax + 1)))
    if [ "$max_wait" -gt 0 ] && [ $((wait_s + jitter)) -gt "$max_wait" ]; then
        jitter=$((max_wait - wait_s))
    fi

    echo "gh-budget: GitHub GraphQL budget exhausted (remaining=$GHB_REMAINING, floor=$floor); sleeping ${wait_s}s + ${jitter}s jitter until the reset at $human" >&2
    "$sleep_cmd" "$wait_s"
    [ "$jitter" -gt 0 ] && "$sleep_cmd" "$jitter"
    # shellcheck disable=SC2034  # read by the ghb_* callers
    GHB_WAITED=1
    return 0
}

# shellcheck disable=SC2034  # GHQ_CORE_* are the caller-facing results of ghq_wait_core
GHQ_CORE_WAITED=0
GHQ_CORE_EXHAUSTED=0
# shellcheck disable=SC2034  # as above
ghq_wait_core() {
    local max_wait="${1:-0}" sleep_cmd="${2:-sleep}" only="${3:-}" floor jmax="${GH_BUDGET_JITTER_MAX:-15}"
    local who tok answered=0 unknown=0 best="" now wait_s jitter human
    GHQ_CORE_WAITED=0; GHQ_CORE_EXHAUSTED=0
    [ "${GH_BUDGET_PREFLIGHT:-1}" != 0 ] || return 0
    case "$max_wait" in ''|*[!0-9]*) max_wait=0 ;; esac
    floor=$(ghq_floor core)
    case "$jmax" in ''|*[!0-9]*) jmax=15 ;; esac
    for who in read read2 main; do
        [ -z "$only" ] || [ "$who" = "$only" ] || continue
        case "$who" in
            read) tok=""; [ -z "$(_ghb_read_token)" ] || tok="read" ;;
            read2) tok=""; [ -z "$(_ghb_read_token2)" ] || tok="read2" ;;
            *) tok=main ;;
        esac
        [ -n "$tok" ] || continue
        _ghb_probe "$who" api -i user || { unknown=1; continue; }
        _ghq_put_row "$who" core
        [ "$GHB_REMAINING" -lt "$floor" ] || return 0
        answered=1
        if [ -n "$GHB_RESET" ] && ghq_reset_sane "$GHB_RESET" && { [ -z "$best" ] || [ "$GHB_RESET" -lt "$best" ]; }; then best="$GHB_RESET"; fi
    done
    [ "$answered" -eq 1 ] && [ "$unknown" -eq 0 ] || return 0
    now=$(date +%s)
    if [ -n "$best" ]; then wait_s=$((best - now + 2)); else wait_s=60; fi
    [ "$wait_s" -ge 2 ] || wait_s=2
    human=$(date -d "@$((now + wait_s))" +%H:%M:%S 2>/dev/null || date -r "$((now + wait_s))" +%H:%M:%S 2>/dev/null || echo "in ${wait_s}s")
    if [ "$max_wait" -gt 0 ] && [ "$wait_s" -gt "$max_wait" ]; then
        echo "gh-budget: GitHub REST core budget exhausted on every token (floor=$floor), resets at $human (in ${wait_s}s) — longer than the ${max_wait}s bound; not waiting" >&2
        GHQ_CORE_EXHAUSTED=1
        return 1
    fi
    jitter=0
    [ "$jmax" -le 0 ] || jitter=$((RANDOM % (jmax + 1)))
    if [ "$max_wait" -gt 0 ] && [ $((wait_s + jitter)) -gt "$max_wait" ]; then jitter=$((max_wait - wait_s)); fi
    echo "gh-budget: GitHub REST core budget exhausted on every token (floor=$floor); sleeping ${wait_s}s + ${jitter}s jitter until the reset at $human" >&2
    "$sleep_cmd" "$wait_s"
    [ "$jitter" -le 0 ] || "$sleep_cmd" "$jitter"
    GHQ_CORE_WAITED=1
    return 0
}

ghq_core_low() {
    local floor now t seen=0
    floor=$(ghq_floor core)
    now=$(date +%s)
    for t in main read read2; do
        ghq_read "$t" core || continue
        case "$GHQ_STATE" in ok|refused) ;; *) continue ;; esac
        if [ -n "$GHQ_RESET" ] && [ "$GHQ_RESET" -le "$now" ]; then continue; fi
        if [ "$GHQ_STATE" = ok ] && { [ -z "$GHQ_REMAINING" ] || [ "$GHQ_REMAINING" -ge "$floor" ]; }; then return 1; fi
        seen=1
    done
    [ "$seen" -eq 1 ]
}

_ghq_union() {
    printf '%s,%s' "${1:-}" "${2:-}" | tr ',' '\n' | grep . | sort -u | paste -sd, -
}

_ghq_field() {
    sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1
}

_ghq_mark_merge() {
    local f="$1" caller="$2" bucket="$3" reason="$4" repo="$5" first buckets routes old
    first=$(date +%s) buckets="$bucket" routes="$(_ghq_union "" "$(ghq_routes "$caller")")"
    if [ -f "$f" ]; then
        old=$(_ghq_field "$f" first_epoch)
        case "$old" in ''|*[!0-9]*) ;; *) first="$old" ;; esac
        buckets=$(_ghq_union "$(_ghq_field "$f" buckets)" "$buckets")
        routes=$(_ghq_union "$(_ghq_field "$f" routes)" "$routes")
        [ "$(_ghq_field "$f" reason)" = rate-limit ] && reason=rate-limit
    fi
    printf 'repo=%s\ncaller=%s\nbuckets=%s\nroutes=%s\nreason=%s\nfirst_epoch=%s\n' \
        "$repo" "$caller" "$buckets" "$routes" "$reason" "$first" | atomic_write "$f"
}

ghq_mark_blocked() {
    (
        key="${1:-}" ref="${2:-}" caller="${3:-}" bucket="${4:-}" reason="${5:-}"
        case "$reason" in rate-limit|stall) ;; *) exit 0 ;; esac
        case "$bucket" in graphql|core) ;; *) exit 0 ;; esac
        [ -n "$key" ] || exit 0
        caller="${caller##*/}"
        dir="$(_ghq_dir)/blocked"
        mkdir -p "$dir" || exit 0
        key=$(printf '%s' "$key" | sed 's#/#%2F#g')
        ref=$(printf '%s' "${ref:-unknown}" | sed 's#/#%2F#g')
        repo="${GHQ_REPO:-}"
        if [ -z "$repo" ]; then
            repo=$(git config --get remote.origin.url 2>/dev/null | sed -E 's#^.*github\.com[:/]##; s#\.git$##')
        fi
        with_lock "$dir/.lock" _ghq_mark_merge "$dir/$key.$ref" "$caller" "$bucket" "$reason" "$repo"
    ) >/dev/null 2>&1
    return 0
}

# shellcheck source=scripts/lib/gh-graphql-budget.sh
declare -F ghb_read >/dev/null 2>&1 || [ ! -f "$_GHQ_HERE/gh-graphql-budget.sh" ] || . "$_GHQ_HERE/gh-graphql-budget.sh"
