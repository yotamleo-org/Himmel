#!/usr/bin/env bash
# usage: observe.sh --repo-dir D --read-ok 0|1 --limit N --tick-elapsed S --mono0 UPTIME --doc DOC --grace MIN --tick-unowned LIST --owner-keys LIST --cloud-tsv PATH [--ingest-now]
# Platform guard: Linux only (/proc/uptime, flock, GNU stat).
set -uo pipefail
export LC_ALL=C TZ=UTC
umask 077

final_rc=0
trap 'exit "$final_rc"' EXIT

ingest_now=0
repo_dir="" read_ok=0 limit=200 tick_elapsed=0 mono0_raw="" doc_arg="" grace=10 tick_unowned="" owner_keys="" cloud_tsv=""
while [ $# -gt 0 ]; do
    case "$1" in
        --ingest-now) ingest_now=1; shift ;;
        --repo-dir) repo_dir="${2-}"; shift 2 ;;
        --read-ok) read_ok="${2-}"; shift 2 ;;
        --limit) limit="${2-}"; shift 2 ;;
        --tick-elapsed) tick_elapsed="${2-}"; shift 2 ;;
        --mono0) mono0_raw="${2-}"; shift 2 ;;
        --doc) doc_arg="${2-}"; shift 2 ;;
        --grace) grace="${2-}"; shift 2 ;;
        --tick-unowned) tick_unowned="${2-}"; shift 2 ;;
        --owner-keys) owner_keys="${2-}"; shift 2 ;;
        --cloud-tsv) cloud_tsv="${2-}"; shift 2 ;;
        *) shift ;;
    esac
done

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 0
anchor="${HERE%/scripts/state}"

seams_ok=0
wall_off=0
real_ms() {
    if [ -n "${EPOCHREALTIME:-}" ]; then
        local us="${EPOCHREALTIME/./}"
        real_now_ms="${us%???}"
    else
        real_now_ms="$(date +%s%3N)"
    fi
}
wall_ms() { real_ms; wall_now_ms=$((real_now_ms + wall_off)); }
uptime_cs() {
    local _u
    { read -r _u _ </proc/uptime; } 2>/dev/null || _u=""
    case "$_u" in *[!0-9.]* | '' | .* | *.) printf -v "$1" '%s' ''; return 1 ;; esac
    case "$_u" in *.??) ;; *) printf -v "$1" '%s' ''; return 1 ;; esac
    _u="${_u/./}"
    printf -v "$1" '%s' "$((10#$_u))"
}
iso_ms() {
    local ms="$1" s frac
    s=$((ms / 1000)); frac=$((ms % 1000))
    printf -v iso '%(%Y-%m-%dT%H:%M:%S)T.%03dZ' "$s" "$frac"
}

seam() {
    [ "$seams_ok" = 1 ] || return 0
    local f="${HIMMEL_STATE_TEST_FAULT:-}" p="${HIMMEL_STATE_TEST_PAUSE:-}" rel
    if [ "$f" = "$1" ]; then kill -KILL "$$"; sleep 5; fi
    if [ "$p" = "$1" ]; then
        rel="$root/test-release/$1"
        : >"$rel.paused" 2>/dev/null
        until [ -e "$rel" ]; do sleep 0.01; done
        rm -f -- "$rel" "$rel.paused"
    fi
    return 0
}

json_str() {
    local s="$1"
    case "$s" in *[[:cntrl:]]*)
        local rest="${s//$'\t'/}"; rest="${rest//$'\n'/}"; rest="${rest//$'\r'/}"
        case "$rest" in *[[:cntrl:]]*) return 1 ;; esac ;;
    esac
    s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\t'/\\t}"; s="${s//$'\n'/\\n}"; s="${s//$'\r'/\\r}"
    jstr="\"$s\""
}
json_unstr() {
    local s="$1"
    s="${s//\\\\/$'\001'}"; s="${s//\\\"/\"}"; s="${s//\\t/$'\t'}"; s="${s//\\n/$'\n'}"; s="${s//\\r/$'\r'}"; s="${s//$'\001'/\\}"
    ustr="$s"
}

home=""
root=""
norm_path() {
    local p="$1" part out="" IFS=/ ; local -a parts=() stack=()
    case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
    read -r -a parts <<<"${p//\/\//\/}" 2>/dev/null || true
    for part in "${parts[@]}"; do
        case "$part" in '' | .) ;; ..) [ "${#stack[@]}" -eq 0 ] || unset 'stack[${#stack[@]}-1]' ;; *) stack+=("$part") ;; esac
    done
    out=""
    for part in "${stack[@]}"; do out="$out/$part"; done
    npath="${out:-/}"
}
within() { case "$1" in "$2" | "$2"/*) return 0 ;; esac; return 1; }
no_git() {
    local d="$1"
    while :; do
        if [ -e "$d/.git" ] || [ -L "$d/.git" ]; then return 1; fi
        [ "$d" != / ] || return 0
        d="${d%/*}"; [ -n "$d" ] || d=/
    done
}
check_chain() {
    local base="$1" target="$2" rel cur i=0 name type uid mode exact=" ${*:3} "
    local -a comps=("$base")
    cur="$base"; rel="${target#"$base"}"
    local IFS=/ part; local -a ps=()
    read -r -a ps <<<"$rel" 2>/dev/null || true
    for part in "${ps[@]}"; do [ -n "$part" ] || continue; cur="$cur/$part"; comps+=("$cur"); done
    while IFS='|' read -r name type uid mode; do
        [ -n "$name" ] || continue
        [ "$type" = directory ] || return 1
        [ "$uid" = "$UID" ] || return 1
        if [ "$i" -gt 0 ] && [ $((8#$mode & 8#022)) -ne 0 ]; then return 1; fi
        case "$exact" in *" $name "*) [ "$mode" = 700 ] || return 1 ;; esac
        i=$((i + 1))
    done < <(stat -c '%n|%F|%u|%a' -- "${comps[@]}" 2>/dev/null)  # gnu-ok: the state DB hook is Linux-only (flock, /proc)
    [ "$i" -eq "${#comps[@]}" ] || return 1
}
resolve_root() {
    local pw ov scratch real envhome f
    pw="$(getent passwd "$(id -un)" 2>/dev/null)" || return 1
    IFS=: read -r _ _ _ _ _ home _ <<<"$pw"
    case "$home" in /*) ;; *) return 1 ;; esac
    ov="${HIMMEL_STATE_DB_DIR:-}"
    if [ -n "$ov" ]; then
        case "$ov" in /*) ;; *) return 1 ;; esac
        scratch="${HIMMEL_TMP_ROOT:-$home/himmel_tmp}"
        norm_path "$scratch"; scratch="$npath"
        real="$(realpath -m -- "$scratch" 2>/dev/null)" || return 1  # prim-ok: Linux-only hook; the path may not exist yet, which canon_path refuses
        [ "$real" = "$scratch" ] || return 1
        norm_path "$ov"; root="$npath"
        real="$(realpath -m -- "$root" 2>/dev/null)" || return 1  # prim-ok: Linux-only hook; the path may not exist yet, which canon_path refuses
        [ "$real" = "$root" ] || return 1
        [ "$root" != "$scratch" ] && within "$root" "$scratch" || return 1
        if within "$root" "$home/.himmel" || within "$home/.himmel" "$root"; then return 1; fi
        no_git "$root" || return 1
        envhome="${HOME:-}"
        case "$envhome" in /*) ;; *) return 1 ;; esac
        [ "$envhome" != "$scratch" ] || return 1
        real="$(realpath -m -- "$envhome" 2>/dev/null)" || return 1  # prim-ok: Linux-only hook; the path may not exist yet, which canon_path refuses
        within "$real" "$scratch" || return 1
        if within "$scratch" "$home"; then check_chain "$home" "$scratch" || return 1; else check_chain "$scratch" "$scratch" || return 1; fi
        check_chain "$scratch" "$root" "$root" || return 1
        seams_ok=1
    else
        [ "${HOME:-}" = "$home" ] || return 1
        root="$home/.himmel/state/db"
        no_git "$root" || return 1
        check_chain "$home" "$root" "$root" || return 1
    fi
    [ -d "$root" ] || return 1
    local -a kids=()
    for f in himmel-state.db himmel-state.db-wal himmel-state.db-shm active spool.lock drain.lock ingest.lock ingest.err ingest.err.1; do
        if [ -e "$root/$f" ] || [ -L "$root/$f" ]; then kids+=("$root/$f"); fi
    done
    if [ "${#kids[@]}" -gt 0 ]; then
        local name type uid mode
        while IFS='|' read -r name type uid mode; do
            [ "$type" = 'regular file' ] || [ "$type" = 'regular empty file' ] || return 1
            [ "$uid" = "$UID" ] && [ "$mode" = 600 ] || return 1
        done < <(stat -c '%n|%F|%u|%a' -- "${kids[@]}" 2>/dev/null)  # gnu-ok: the state DB hook is Linux-only (flock, /proc)
    fi
    for f in spool snap test-release; do
        if [ -e "$root/$f" ] || [ -L "$root/$f" ]; then check_chain "$root" "$root/$f" "$root/$f" || return 1; fi
    done
    [ -d "$root/spool" ] || return 1
    return 0
}

parse_repo() {
    local t="$1" rest
    repo_parsed=""
    t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"
    rest=""
    case "$t" in
        https://github.com/*) rest="${t#https://github.com/}" ;;
        ssh://git@github.com/*) rest="${t#ssh://git@github.com/}" ;;
        git@github.com:*) rest="${t#git@github.com:}" ;;
        github.com/*) rest="${t#github.com/}" ;;
        *) rest="$t" ;;
    esac
    rest="${rest%/}"; rest="${rest%.git}"
    [[ "$rest" =~ ^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$ ]] || return 1
    repo_parsed="$(printf '%s' "${BASH_REMATCH[1]}/${BASH_REMATCH[2]}" | tr '[:upper:]' '[:lower:]')"
}
repo_identity() {
    local id="" resolved first k v name real
    if [ -n "${GH_REPO:-}" ]; then
        parse_repo "$GH_REPO" && id="$repo_parsed"
    else
        resolved="$(git -C "$repo_dir" config --get-regexp '^remote\..*\.gh-resolved$' 2>/dev/null | sort)" || resolved=""
        if [ -n "$resolved" ]; then
            first="${resolved%%$'\n'*}"
            k="${first%% *}"; v="${first#* }"
            name="${k#remote.}"; name="${name%.gh-resolved}"
            if [ "$v" = base ]; then
                parse_repo "$(git -C "$repo_dir" config --get "remote.$name.url" 2>/dev/null)" && id="$repo_parsed"
            else
                parse_repo "$v" && id="$repo_parsed"
            fi
        else
            parse_repo "$(git -C "$repo_dir" config --get remote.origin.url 2>/dev/null)" && id="$repo_parsed"
        fi
    fi
    if [ -z "$id" ]; then
        real="$(realpath -- "$repo_dir" 2>/dev/null)" || real="$repo_dir"  # prim-ok: Linux-only hook; the path may not exist yet, which canon_path refuses
        id="unknown:$(printf '%s' "$real" | sha256sum | cut -c1-12)"
    fi
    repo_id="$id"
}

rand8() { local h; h="$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"; [ -n "$h" ] || h="$(printf '%08x' $((RANDOM * 32768 + RANDOM)))"; rand_hex="$h"; }
spool_count() {
    local -a e=() d=()
    shopt -s nullglob
    e=("$spool"/*.obs "$spool"/*.tmp)
    d=("$spool"/*.drop "$spool"/.*.drop.tmp)
    shopt -u nullglob
    n_entries="${#e[@]}"; n_drops="${#d[@]}"
    entry_bytes=0
    if [ "$n_entries" -gt 0 ]; then
        entry_bytes="$(find "${e[@]}" -type f -printf '%s\n' 2>/dev/null | awk '{ s += $1 } END { print s + 0 }')"
    fi
}
make_overflow() { ( set -C; : >"$spool/overflow" ) 2>/dev/null || true; }
write_drop() {
    local stem="$1" reason="$2" at_ms up boot_now tmp scopes="" s first=1 body
    shift 2
    spool_count
    if [ "$n_drops" -ge 500 ]; then make_overflow; return 0; fi
    wall_ms; at_ms="$wall_now_ms"; iso_ms "$at_ms"
    uptime_cs up || { make_overflow; return 0; }
    boot_now="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" || boot_now=""
    [ -n "$boot_now" ] || { make_overflow; return 0; }
    for s in "$@"; do
        json_str "$s" || continue
        if [ "$first" = 1 ]; then scopes="$jstr"; first=0; else scopes="$scopes,$jstr"; fi
    done
    json_str "$reason" || jstr='"drop"'
    body="{\"generation\":$generation,\"at\":\"$iso\",\"boot\":\"$boot_now\",\"mono\":$up,\"reason\":$jstr,\"scopes\":[$scopes]}"
    tmp="$spool/.$stem.drop.tmp"
    if printf '%s' "$body" >"$tmp" 2>/dev/null && mv -f -- "$tmp" "$spool/$stem.drop" 2>/dev/null; then :; else rm -f -- "$tmp"; make_overflow; fi
}
staged_scopes() {
    local meta repo doc
    sscopes=""
    meta="$(head -c 65536 -- "$1" 2>/dev/null)" || return 0  # read-sink-ok: callers pass only paths enumerated under the private spool dir
    repo="$(printf '%s' "$meta" | sed -n 's/.*"repo_id":"\([^"\\]*\)".*/\1/p')"
    doc="$(printf '%s' "$meta" | sed -n 's/.*"doc":"\(\([^"\\]\|\\.\)*\)".*/\1/p')"
    [ -z "$repo" ] || sscopes="prs:$repo"
    if [ -n "$doc" ]; then json_unstr "$doc"; sscopes="${sscopes:+$sscopes$'\n'}queue:$ustr"; fi
}
expire_tmp() {
    local name mtime now_s p stem sc
    local -a olds=() cand=()
    shopt -s nullglob
    cand=("$spool"/*.tmp "$spool"/.*.drop.tmp)
    shopt -u nullglob
    [ "${#cand[@]}" -gt 0 ] || return 0
    wall_ms; now_s=$((wall_now_ms / 1000))
    while IFS='|' read -r name mtime; do
        [ -n "$name" ] || continue
        [ $((now_s - mtime)) -gt 600 ] && olds+=("$name")
    done < <(stat -c '%n|%Y' -- "${cand[@]}" 2>/dev/null)  # gnu-ok: the state DB hook is Linux-only (flock, /proc)
    for p in "${olds[@]}"; do
        stem="${p##*/}"
        case "$stem" in
            .*.drop.tmp) stem="${stem#.}"; stem="${stem%.drop.tmp}"; rm -f -- "$p"; write_drop "$stem" tmp-expired ;;
            *.tmp)
                stem="${stem%.tmp}"
                staged_scopes "$p/meta.json"
                rm -rf -- "$p"
                if [ -n "$sscopes" ]; then
                    local -a scs=(); while IFS= read -r sc; do scs+=("$sc"); done <<<"$sscopes"
                    write_drop "$stem" tmp-expired "${scs[@]}"
                else
                    make_overflow
                fi ;;
        esac
    done
}

# shellcheck disable=SC2016  # the scripts are single-quoted on purpose: they run in their own shells
WRAPPER='
root="$1"; anchor="$2"; seams="$3"
umask 077
spool="$root/spool"
launches=0
while :; do
    flock -n -E 75 "$root/drain.lock" bash -c "$DRAIN" _ "$root" "$anchor" "$seams"  # prim-ok: a nonblocking lock on the state root, not with_lock
    rc=$?
    if [ "$rc" -eq 75 ]; then
        i=0
        while [ "$i" -lt 100 ]; do
            if ( set -C; : >"$spool/skip.$i" ) 2>/dev/null; then break; fi
            i=$((i + 1))
        done
        break
    fi
    shopt -s nullglob; left=("$spool"/*.obs "$spool"/*.drop); shopt -u nullglob
    [ -e "$spool/overflow" ] && left+=(overflow)
    [ "${#left[@]}" -gt 0 ] || break
    launches=$((launches + 1))
    [ "$launches" -le 3 ] || break
done
'
# shellcheck disable=SC2016  # the drain body is a bash -c script, deliberately unexpanded here
DRAIN='
root="$1"; anchor="$2"; seams="$3"
spool="$root/spool"
pass=0
while [ "$pass" -lt 3 ]; do
    pass=$((pass + 1))
    timeout -k 10 300 node "$anchor/scripts/state/himmel-state.mjs" ingest </dev/null >/dev/null 2>&1 || break
    shopt -s nullglob; left=("$spool"/*.obs); shopt -u nullglob
    [ "${#left[@]}" -gt 0 ] || break
done
if [ "$seams" = 1 ] && [ "${HIMMEL_STATE_TEST_PAUSE:-}" = after-final-check ]; then
    rel="$root/test-release/after-final-check"
    : >"$rel.paused" 2>/dev/null
    waited=0
    until [ -e "$rel" ] || [ "$waited" -ge 6000 ]; do sleep 0.01; waited=$((waited + 1)); done
    rm -f -- "$rel" "$rel.paused"
fi
exit 0
'
launch_drain() {
    exec 9<&-
    if [ -n "${INVOCATION_ID:-}" ]; then
        local -a senv=(--setenv=DRAIN --setenv=PATH --setenv=HOME)
        local v esc="${WRAPPER//\$/\$\$}" eroot="${root//\$/\$\$}" eanchor="${anchor//\$/\$\$}"
        for v in $(compgen -v HIMMEL_STATE_) HIMMEL_TMP_ROOT GH_REPO JIRA_PROJECT_KEY TICKET_STATUS_STATE_DIR HIMMEL_JIRA_MIRROR; do
            [ -z "${!v+x}" ] || senv+=("--setenv=$v")
        done
        if DRAIN="$DRAIN" systemd-run --user --collect --quiet --unit="himmel-state-drain-$$-${EPOCHSECONDS:-0}-$RANDOM" "${senv[@]}" bash -c "$esc" _ "$eroot" "$eanchor" "$seams_ok"</dev/null >/dev/null 2>&1; then
            return 0
        fi
        echo "observe.sh: systemd-run --user failed; draining detached" >&2
    fi
    DRAIN="$DRAIN" setsid nohup bash -c "$WRAPPER" _ "$root" "$anchor" "$seams_ok" </dev/null >/dev/null 2>&1 &  # t13b-ok: the bounded drain wrapper exits after three passes and holds drain.lock
    disown 2>/dev/null || true
}

epilogue() {
    exec 9<&-
    if [ "$ingest_now" = 1 ]; then
        timeout -k 10 300 node "$anchor/scripts/state/himmel-state.mjs" ingest
        final_rc=$?
        return 0
    fi
    launch_drain
}

main() {
    local hi mono1 mono2 boot lo pr_in="" pr_rows rows=0
    local active doc="" doc_read=none queue_line="" dtype duid dsize st cloud_out=""
    local obs stem entry_size staged up_now
    wall_ms; hi="$wall_now_ms"
    uptime_cs mono1 || return 0
    boot="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" || return 0
    [ -n "$boot" ] || return 0
    case "$mono0_raw" in [0-9]*.[0-9][0-9]) ;; *) return 0 ;; esac
    local mono0="${mono0_raw/./}"
    case "$mono0" in *[!0-9]*) return 0 ;; esac
    mono0=$((10#$mono0))
    [ "$mono1" -ge "$mono0" ] || return 0

    resolve_root || return 0
    spool="$root/spool"
    if [ -n "${HIMMEL_STATE_NOW:-}" ] && [ "$seams_ok" = 1 ]; then
        case "$HIMMEL_STATE_NOW" in
            [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z | [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9].[0-9]Z | [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9].[0-9][0-9]Z | [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9].[0-9][0-9][0-9]Z)
                local want
                want="$(date -u -d "$HIMMEL_STATE_NOW" +%s%3N 2>/dev/null)" && wall_off=$((want - hi)) ;;
        esac
        hi=$((hi + wall_off))
    fi
    IFS= read -r active <"$root/active" 2>/dev/null || return 0
    [[ "$active" =~ ^([0-9]+)\ ([0-9]+)$ ]] || return 0
    generation="${BASH_REMATCH[1]}"

    case "$read_ok" in 1) ;; *) read_ok=0 ;; esac
    case "$limit" in '' | *[!0-9]*) limit=200 ;; esac
    case "$tick_elapsed" in '' | *[!0-9]*) tick_elapsed=0 ;; esac
    case "$grace" in '' | *[!0-9]*) grace=10 ;; esac
    [ "${#limit}" -le 9 ] || limit=200
    [ "${#tick_elapsed}" -le 9 ] || tick_elapsed=0
    [ "${#grace}" -le 9 ] || grace=10
    limit=$((10#$limit)); tick_elapsed=$((10#$tick_elapsed)); grace=$((10#$grace))
    if [ ! -t 0 ]; then pr_in="$(cat)"; fi
    pr_rows=""
    if [ -n "$pr_in" ]; then
        pr_rows="$(printf '%s\n' "$pr_in" | awk -F'\t' -v OFS='\t' 'NF == 10 { $10 = "" } { print }')" || pr_rows=""
        rows="$(printf '%s\n' "$pr_in" | awk 'END { print NR }')"
    fi
    repo_identity
    if [ -n "$doc_arg" ]; then
        norm_path "$doc_arg"; doc="$npath"
        doc_read=error
        if st="$(stat -c '%F|%u|%s' -- "$doc" 2>/dev/null)"; then  # gnu-ok: the state DB hook is Linux-only (flock, /proc)
            IFS='|' read -r dtype duid dsize <<<"$st"
            if [ "$dtype" = 'regular file' ] || [ "$dtype" = 'regular empty file' ]; then
                if [ "$duid" = "$UID" ] && [ "$dsize" -le 4194304 ]; then
                    if queue_line="$(awk '$0 == "## Live state" { s = 1; next } s && /^## / { exit } s && index($0, "queue:") == 1 { print; exit }' <"$doc" 2>/dev/null)"; then
                        if [ "${#queue_line}" -le 16383 ]; then doc_read=ok; else queue_line=""; fi
                    else
                        queue_line=""
                    fi
                fi
            fi
        elif [ ! -e "$doc" ] && [ ! -L "$doc" ]; then
            doc_read=absent
        fi
    fi
    if [ -n "$cloud_tsv" ]; then
        local real_tsv tt tu ts
        if real_tsv="$(realpath -e -- "$cloud_tsv" 2>/dev/null)" && [ ! -L "$real_tsv" ]; then  # prim-ok: Linux-only hook; the path may not exist yet, which canon_path refuses
            if st="$(stat -c '%F|%u|%s' -- "$real_tsv" 2>/dev/null)"; then  # gnu-ok: the state DB hook is Linux-only (flock, /proc)
                IFS='|' read -r tt tu ts <<<"$st"
                if { [ "$tt" = 'regular file' ] || [ "$tt" = 'regular empty file' ]; } && [ "$tu" = "$UID" ] && [ "$ts" -le 262144 ]; then
                    cloud_out="$(awk -F'\t' '$2 ~ /^[A-Z][A-Z0-9]*-[0-9]+$/ { printf "%s ", $2 }' <"$real_tsv" 2>/dev/null)" || cloud_out=""
                fi
            fi
        fi
    fi
    uptime_cs mono2 || return 0
    [ "$mono2" -ge "$mono1" ] || return 0

    lo=$((hi - (mono1 - mono0) * 10 - 1000))
    [ "$lo" -gt 0 ] || return 0
    rand8
    obs="$generation-$lo-$$-$rand_hex"
    stem="$generation-$obs"
    local jrepo jdoc jdir
    json_str "$repo_id" && jrepo="$jstr" || return 0
    json_str "$repo_dir" && jdir="$jstr" || return 0
    json_str "$doc" && jdoc="$jstr" || return 0
    local meta
    meta="{\"generation\":$generation,\"obs\":\"$obs\",\"lo\":$lo,\"hi\":$hi,\"boot\":\"$boot\",\"mono0\":$mono0,\"mono1\":$mono1,\"mono2\":$mono2,\"elapsed\":$tick_elapsed,\"repo_id\":$jrepo,\"repo_dir\":$jdir,\"read_ok\":$read_ok,\"limit\":$limit,\"rows\":$rows,\"grace\":$grace,\"doc\":$jdoc,\"doc_read\":\"$doc_read\"}"
    local prs_body="" qbody="" okeys="$owner_keys" tunowned="$tick_unowned"
    [ -z "$pr_rows" ] || prs_body="$pr_rows"$'\n'
    [ -z "$queue_line" ] || qbody="$queue_line"$'\n'
    entry_size=$(( ${#meta} + ${#prs_body} + ${#qbody} + ${#okeys} + ${#cloud_out} + ${#tunowned} ))
    local -a scopes=("prs:$repo_id")
    [ -z "$doc" ] || scopes+=("queue:$doc")

    seam before-tmp

    { exec 9<>"$root/spool.lock"; } 2>/dev/null || { make_overflow; epilogue; return 0; }
    if ! flock -w 1 9; then  # prim-ok: a bounded lock on the state root, not with_lock
        make_overflow
        epilogue
        return 0
    fi
    expire_tmp
    spool_count
    if [ "$entry_size" -gt 524288 ]; then
        write_drop "$stem" size "${scopes[@]}"
    elif [ $((n_entries + 1)) -gt 50 ] || [ $((entry_bytes + entry_size)) -gt 16777216 ]; then
        write_drop "$stem" full "${scopes[@]}"
    else
        staged="$spool/$stem.tmp"
        if mkdir -m 700 -- "$staged" 2>/dev/null; then
            if ! {
                printf '%s' "$meta" >"$staged/meta.json" &&
                    printf '%s' "$prs_body" >"$staged/prs.tsv" &&
                    printf '%s' "$qbody" >"$staged/queue.line" &&
                    printf '%s' "$okeys" >"$staged/owner_keys" &&
                    printf '%s' "$cloud_out" >"$staged/cloud_keys" &&
                    printf '%s' "$tunowned" >"$staged/tick_unowned"
            } 2>/dev/null; then
                rm -rf -- "$staged"
                make_overflow
                epilogue
                return 0
            fi
            seam before-rename
            local s_hi s_mono1
            s_hi="$(sed -n 's/.*"hi":\([0-9]*\),.*/\1/p' "$staged/meta.json" 2>/dev/null)"
            s_mono1="$(sed -n 's/.*"mono1":\([0-9]*\),.*/\1/p' "$staged/meta.json" 2>/dev/null)"
            wall_ms; uptime_cs up_now || up_now=""
            if [ -z "$s_hi" ] || [ -z "$s_mono1" ] || [ -z "$up_now" ]; then
                rm -rf -- "$staged"; write_drop "$stem" clock "${scopes[@]}"
            else
                local d_wall d_up diff
                d_wall=$((wall_now_ms - s_hi)); d_up=$(((up_now - s_mono1) * 10)); diff=$((d_wall - d_up))
                [ "$diff" -ge 0 ] || diff=$((-diff))
                if [ "$diff" -gt 250 ]; then
                    rm -rf -- "$staged"; write_drop "$stem" clock "${scopes[@]}"
                else
                    mv -T -- "$staged" "$spool/$stem.obs" 2>/dev/null || { rm -rf -- "$staged"; make_overflow; }
                fi
            fi
        else
            make_overflow
        fi
    fi
    epilogue
    return 0
}

main
exit "$final_rc"
