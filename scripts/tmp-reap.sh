#!/usr/bin/env bash
# scripts/tmp-reap.sh - preserve-then-reap for the /tmp tmpfs.
#
#   tmp-reap.sh            dry-run (default): print the KEEP / REAP list with sizes
# shellcheck disable=SC2086  # word-splitting a /proc line and a jq row into positionals is the point
set -u

usage() { echo "usage: tmp-reap.sh [--dry-run|--apply|--allow|--allowed] [--max-reap <N>] [--judge <pr-number>] [--session <uuid>]" ; }
GO_FILE="${TMP_REAP_GO_FILE:-${HOME:-}/.himmel/state/tmp-reap.go}"
PASS_FILE="${GO_FILE%.go}.passes"; ASIDE_PASSES=10; ASIDE_MAX=10; ASIDE=0
passes_done() { local n; n="$(cat "$PASS_FILE" 2>/dev/null)"; case "$n" in ''|*[!0-9]*|???*) n=0 ;; esac; printf '%d' "$((10#$n))"; }
machine_number() {
    local id=""
    if [ -n "${TMP_REAP_MACHINE_ID+set}" ]; then id="$TMP_REAP_MACHINE_ID"
    elif [ "$(uname -s 2>/dev/null)" = Darwin ]; then id="$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/IOPlatformUUID/ { print $4 }')"
    else id="$(cat /etc/machine-id 2>/dev/null)"; fi
    [ "$id" = uninitialized ] || printf '%s' "$id" | tr -cd 'A-Za-z0-9-'
}
allowed() { local id; id="$(machine_number)"; [ -n "$id" ] && [ -f "$GO_FILE" ] && [ "$(cat "$GO_FILE" 2>/dev/null)" = "$id" ]; }
APPLY=0; SCOPE_JUDGE=""; SCOPE_SESSION=""; MAX_REAP=""; HELD=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) ;;
        --apply) APPLY=1 ;;
        --allowed) allowed; exit ;;
        --allow) id="$(machine_number)"
                 [ -n "$id" ] || { echo "tmp-reap: this computer's own number cannot be read, so the clean-up stays off" >&2; exit 2; }
                 [ -t 0 ] || { echo "tmp-reap: only a person at a terminal can allow the clean-up, so it stays off" >&2; exit 2; }
                 printf 'Let the clean-up delete old temporary files on this computer? Type yes: '
                 IFS= read -r answer || answer=""
                 [ "$answer" = yes ] || { echo; echo "tmp-reap: not allowed, the clean-up stays off" >&2; exit 1; }
                 if ! { mkdir -p "$(dirname "$GO_FILE")" && rm -f "$PASS_FILE" && printf '%s\n' "$id" > "$GO_FILE"; }; then echo "tmp-reap: cannot write $GO_FILE" >&2; exit 2; fi
                 echo "tmp-reap: this computer now allows the clean-up; the first $ASIDE_PASSES passes only move entries aside; to take the permission back, remove $GO_FILE"
                 exit 0 ;;
        --max-reap) shift; MAX_REAP="${1:-}"
                   case "$MAX_REAP" in ''|*[!0-9]*) usage >&2; exit 2 ;; esac
                   [ "${#MAX_REAP}" -le 9 ] || { usage >&2; exit 2; }
                   MAX_REAP=$((10#$MAX_REAP)) ;;
        -h|--help) usage; exit 0 ;;
        --judge)   shift; SCOPE_JUDGE="${1:-}"
                   case "$SCOPE_JUDGE" in ''|*[!0-9]*) usage >&2; exit 2 ;; esac ;;
        --session) shift; SCOPE_SESSION="${1:-}"
                   grep -qE '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' <<< "$SCOPE_SESSION" || { usage >&2; exit 2; } ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done
SCOPED=0; [ -n "$SCOPE_JUDGE$SCOPE_SESSION" ] && SCOPED=1
if [ "$APPLY" = 1 ] && [ "$SCOPED" = 0 ] && ! allowed; then
    APPLY=0; HELD=1
    echo "tmp-reap: nobody has allowed the clean-up on this computer yet, so nothing is deleted. The list is what it would remove."
    echo "tmp-reap: to let it start, a person runs: bash $(cd "$(dirname "$0")" && pwd)/tmp-reap.sh --allow"
fi
if [ "$APPLY" = 1 ] && [ "$SCOPED" = 0 ] && [ "$(passes_done)" -lt "$ASIDE_PASSES" ]; then
    ASIDE=1
    { [ -n "$MAX_REAP" ] && [ "$MAX_REAP" -lt "$ASIDE_MAX" ]; } || MAX_REAP="$ASIDE_MAX"
    echo "tmp-reap: move-aside pass $(($(passes_done) + 1)) of $ASIDE_PASSES: nothing is deleted, at most $ASIDE_MAX entries are moved into a tmp-reap-aside folder"
fi
command -v jq >/dev/null 2>&1 || { echo "tmp-reap: jq is required" >&2; exit 2; }
DARWIN=0; case "${TMP_REAP_PLATFORM:-$(uname -s 2>/dev/null)}" in Darwin|darwin) DARWIN=1 ;; esac
if [ "$APPLY" = 1 ] && [ "$DARWIN" = 0 ] && [ ! -r /proc/self/stat ]; then echo "tmp-reap: /proc is unreadable, refusing --apply" >&2; exit 2; fi

TMP_ROOT="${TMP_REAP_TMP_ROOT:-/tmp}"
CLAUDE_ROOT="$TMP_ROOT/claude-$(id -u)"
DISK_ROOT=""; DISK_ALIAS=""
# shellcheck source=lib/himmel-tmp.sh
# shellcheck disable=SC1091
if . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/himmel-tmp.sh" 2>/dev/null; then
    DISK_ROOT="$(himmel_tmp_root)" || DISK_ROOT=""
fi
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/prim.sh" 2>/dev/null || { echo "tmp-reap: scripts/lib/prim.sh is required" >&2; exit 2; }
DISK_ALIAS="$DISK_ROOT"
if [ -n "$DISK_ROOT" ] && [ -d "$DISK_ROOT" ]; then DISK_ROOT="$(cd "$DISK_ROOT" && pwd -P)" || DISK_ROOT=""; fi
[ "$DISK_ROOT" != "$TMP_ROOT" ] || DISK_ROOT=""
case "$DISK_ROOT/" in */session.t3-*/*) DISK_ROOT="" ;; esac
ARCHIVE="${TMP_REAP_ARCHIVE_ROOT:-$HOME/.himmel/eval/archive}"
SESSIONS="${TMP_REAP_SESSIONS_DIR:-$HOME/.claude/sessions}"
MANIFEST="$ARCHIVE/MANIFEST.jsonl"
JUDGE_AGE=21600
FIXTURE_AGE=7200
SESSION_AGE=3600
BROKEN_AGE=86400
MAX_BYTES=5242880
NOW="$(date +%s)"
MONTH="$(date +%Y-%m)"
FAMILIES="mog-run.* mog-home.* himmel-git-empty-template.* himmel-fixture.* himmel-prov.* capguard-* poller-* cr-floor-probe-* clean-sandbox.* rt-tarball-out.* chief-route-* release-engine-* quiet-run-* jira-test-* release-cli-* arm-resume-cache.* himmel-inject-initiative-* gh-read.* cgroup-gate-* cgroup-check-* cgroup-print-* cgroup-precheck-* reply-chat-* warden-* bridge-persist-* prim.* t4-recheck-* cgroup-sampler-* cgroup-order-* cgroup-host-* cgroup-reset-* telegram-bus-* legacy-conf-* session-status-* ts-d5d.* status-drift-state.* jira-nudge-payload.* telegram-session-end-payload.* plugin-profiles-cachebust-*"
DISK_AGE_MIN=120
DISK_SESSION_IDLE_MIN=1440
if [ "$SCOPED" = 1 ]; then FAMILIES=""; SESSION_AGE=0; fi
HERE_REAP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="${TMP_REAP_REPO:-$HERE_REAP/..}"
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GH_REPO GH_HOST
PILE_MAX="${TMP_REAP_PILE_MAX:-5000}"
case "$PILE_MAX" in *[!0-9]*|??????????*) PILE_MAX=5000 ;; esac
STATUS_FILE="${TMP_REAP_STATUS_FILE:-$HOME/.himmel/state/tmp-reap-last.json}"
T3_BIN="${TMP_REAP_T3_BIN:-$HOME/.t3/bin/t3}"
USED=0; REMAINING=0; KEPT=0; STUCK=0
budget() { [ -z "$MAX_REAP" ] || [ "$USED" -lt "$MAX_REAP" ]; }

mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo "$NOW"; }
sha() {
    local s
    s="$(sha256sum "$1" 2>/dev/null)" || s="$(shasum -a 256 "$1" 2>/dev/null)" || return 1
    printf '%s\n' "${s%% *}"
}
owner() { stat -c %u "$1" 2>/dev/null || stat -f %u "$1" 2>/dev/null; }
size_kb() { du -sk "$1" 2>/dev/null | cut -f1; }

proc_start() {
    local s
    s="$(cat "/proc/$1/stat" 2>/dev/null)" || return 1
    s="${s##*) }"
    set -f; set -- $s; set +f
    [ "$#" -ge 20 ] || return 1
    shift 19
    echo "$1"
}

LIVE_IDS=""; LIVE_PIDS=""; DEAD_START_MIN=""; UNREAD_IDS=""; UNREAD_ALL=0; UNREAD_REF=""
unread_files=(); unread_times=(); SEEN_RECORDS=""
record_time() {
    local t
    t="$(mtime "$1")" || return 1
    case "$t" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s\n' "$t"
}
started_after() {
    local e
    e="$(ps -o etime= -p "$1" 2>/dev/null | awk -F'[-:]' 'NF > 1 && NF < 5 { s = $NF + 60 * $(NF-1); if (NF > 2) s += 3600 * $(NF-2); if (NF > 3) s += 86400 * $1; print s }')"
    [ -n "$e" ] && [ "$((NOW - e))" -gt "$(($2 + 2))" ]
}
if [ -d "$SESSIONS" ]; then
    for f in "$SESSIONS"/*.json; do
        [ -f "$f" ] || continue
        SEEN_RECORDS="$SEEN_RECORDS
$f $(record_time "$f")"
        row="$(jq -r '[.sessionId // "", (.pid // "" | tostring), (.procStart // "" | tostring)] | join(" ")' "$f" 2>/dev/null)" || row=""
        sid="${row%% *}"; row="${row#* }"; spid="${row%% *}"; sstart="${row#* }"
        [[ "$sid" =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || sid=""
        case "$spid" in *[!0-9]*) spid="" ;; esac
        [ "$DARWIN" = 1 ] || case "$sstart" in *[!0-9]*) sstart="" ;; esac
        if [ -z "$sid" ]; then
            fpid="${f##*/}"; fpid="${fpid%.json}"
            case "$fpid" in *[!0-9]*) ;; *) kill -0 "$fpid" 2>/dev/null || continue ;; esac
            if ! stamp="$(record_time "$f")" || [ "$stamp" -gt "$((NOW - BROKEN_AGE))" ]; then
                UNREAD_ALL=1
                echo "tmp-reap: session record $f cannot be read, every session folder is kept while it is under $((BROKEN_AGE / 3600))h old"
            else
                case "$fpid" in
                    *[!0-9]*)
                        unread_files+=("$f"); unread_times+=("$stamp")
                        { [ -n "$UNREAD_REF" ] && [ ! "$UNREAD_REF" -nt "$f" ]; } || UNREAD_REF="$f"
                        echo "tmp-reap: session record $f cannot be read and is over $((BROKEN_AGE / 3600))h old, only session folders changed since it was written are kept" ;;
                    *)
                        started_after "$fpid" "$stamp" && continue
                        UNREAD_ALL=1
                        echo "tmp-reap: session record $f cannot be read and its process runs, every session folder is kept" ;;
                esac
            fi
            continue
        fi
        if [ -z "$spid" ] || { [ "$DARWIN" = 0 ] && [ -z "$sstart" ] && [ -d "/proc/$spid" ]; }; then
            UNREAD_IDS="$UNREAD_IDS
$sid"; continue
        fi
        set -- "$sid" "$spid" "$sstart"
        if { [ "$DARWIN" = 1 ] && kill -0 "$2" 2>/dev/null; } || { [ "$DARWIN" = 0 ] && [ -d "/proc/$2" ] && [ "$(proc_start "$2")" = "$3" ]; }; then
            LIVE_IDS="$LIVE_IDS
$1"; LIVE_PIDS="$LIVE_PIDS $2"; continue
        fi
        case "$3" in ''|*[!0-9]*) continue ;; esac
        set -- "$1" "$2" "$3" "$CLAUDE_ROOT"/-*/"$1"
        [ -d "$4" ] && { [ -z "$DEAD_START_MIN" ] || [ "$3" -lt "$DEAD_START_MIN" ]; } && DEAD_START_MIN="$3"
    done
fi
session_live() { case "$LIVE_IDS
" in *"
$1
"*) return 0 ;; esac; return 1; }
session_unread() { [ "$UNREAD_ALL" = 0 ] || return 0; case "$UNREAD_IDS
" in *"
$1
"*) return 0 ;; esac; [ -n "$UNREAD_REF" ] && changed_since "$2" "$UNREAD_REF"; }
late_record() {
    local f t s
    for f in "$SESSIONS"/*.json; do
        [ -f "$f" ] || continue
        t="$(record_time "$f")" || return 0
        case "$SEEN_RECORDS
" in *"
$f $t
"*) continue ;; esac
        s="$(jq -r '.sessionId // ""' "$f" 2>/dev/null)" || return 0
        [ -n "$s" ] && [ "$s" != "$1" ] || return 0
    done
    return 1
}
changed_since() {
    local o i t
    o="$(set -o pipefail; find "$1" -newer "$2" -print 2>/dev/null | sed -n '1{p;q;}')" || return 0
    [ -z "$o" ] || return 0
    for i in "${!unread_files[@]}"; do
        t="$(record_time "${unread_files[i]}")" || return 0
        [ "$t" = "${unread_times[i]}" ] || return 0
    done
    return 1
}

CENSUS_WARNED=0
detached() {
    local pid="$1" hops=0 s st
    if [ -n "$DEAD_START_MIN" ]; then
        s="$(cat "${TMP_REAP_PROC:-/proc}/$pid/stat" 2>/dev/null)" || return 1
        s="${s##*) }"
        set -f; set -- $s; set +f
        [ "$#" -ge 20 ] || return 1
        shift 19; st="$1"
        case "$st" in ''|*[!0-9]*) return 1 ;; esac
        if [ "$st" -ge "$DEAD_START_MIN" ]; then
            local q="$pid" ok=0 pr="${TMP_REAP_PROC:-/proc}"
            hops=0
            while [ "$hops" -lt 64 ]; do
                s="$(cat "$pr/$q/stat" 2>/dev/null)" || return 1
                s="${s##*) }"
                set -f; set -- $s; set +f
                [ "$#" -ge 2 ] || return 1
                q="$2"
                case "$q" in ''|0|1|*[!0-9]*) return 1 ;; esac
                case " $LIVE_PIDS " in *" $q "*) return 1 ;; esac
                [ -r "$pr/$q/status" ] || return 1
                if [ -e "$pr/$q/cwd" ]; then
                    s="$(cat "$pr/$q/stat" 2>/dev/null)" || return 1
                    s="${s##*) }"
                    set -f; set -- $s; set +f
                    [ "$#" -ge 20 ] || return 1
                    shift 19; st="$1"
                    case "$st" in ''|*[!0-9]*) return 1 ;; esac
                    [ "$st" -lt "$DEAD_START_MIN" ] || return 1
                    ok=1; break
                fi
                hops=$((hops+1))
            done
            [ "$ok" = 1 ] || return 1
            hops=0
        fi
    fi
    while [ "$hops" -lt 64 ]; do
        case " $LIVE_PIDS " in *" $pid "*) return 1 ;; esac
        [ "$pid" = 1 ] && return 0
        s="$(cat "${TMP_REAP_PROC:-/proc}/$pid/stat" 2>/dev/null)" || return 1
        s="${s##*) }"
        set -f; set -- $s; set +f
        [ "$#" -ge 2 ] || return 1
        pid="$2"
        case "$pid" in ''|0|*[!0-9]*) return 1 ;; esac
        hops=$((hops+1))
    done
    return 1
}
ENV_GREP='^(TMPDIR|HIMMEL_[A-Z0-9_]*_DIR)='
census_darwin_raw() {
    local me="${TMP_REAP_UID:-$(id -u)}" psout lsout p
    psout="$(ps eww -ax -o command= 2>/dev/null)" || psout=""
    lsout="$(lsof -n -P -u "$me" -Fn 2>/dev/null)"
    if [ -z "$psout" ] || [ -z "$lsout" ]; then
        echo "tmp-reap: ps eww / lsof read no process (or ps failed); refusing --apply" >&2
        [ "$APPLY" = 1 ] && exit 2
        return 0
    fi
    printf '%s\n' "$psout" | sed 's/^/@@ps /'
    printf '%s\n' "$psout" | tr ' ' '\n'
    printf '%s\n' "$lsout" | sed -n 's/^n//p' | while IFS= read -r p; do
        printf '%s\n' "$p"
        case "$p" in /private/*) printf '%s\n' "${p#/private}" ;; esac
    done
    printf '%s\n' "$psout" | tr ' ' '\n' | grep -E "$ENV_GREP" | sed 's/^[^=]*=/@@env /'
}
census() {
    local proc="${TMP_REAP_PROC:-/proc}" me="${TMP_REAP_UID:-$(id -u)}" raw same other det o st fl
    if [ "$DARWIN" = 1 ]; then
        raw="$(census_darwin_raw)" || exit 2
        census_finish "$raw"
        return 0
    fi
    if [ ! -d "$proc" ]; then
        echo "tmp-reap: census root $proc is not a directory; refusing" >&2
        [ "$APPLY" = 1 ] && exit 2
    fi
    set -- "$proc"/[0-9]*
    if [ -d "$proc" ] && { [ ! -r "$proc" ] || [ ! -x "$proc" ] || [ ! -e "$1" ]; }; then
        echo "tmp-reap: census root $proc lists no process (unreadable or empty); refusing" >&2
        [ "$APPLY" = 1 ] && exit 2
    fi
    raw="$(
        for p in "$proc"/[0-9]*; do
            if ! readlink "$p/cwd" 2>/dev/null; then
                [ -d "$p" ] || continue
                st="$(cat "$p/stat" 2>/dev/null)"; st="${st##*) }"
                case "$st" in ("Z "*) continue ;; esac
                read -r _ _ _ _ _ _ fl _ <<< "$st"
                case "$fl" in (''|*[!0-9]*) ;; (*) [ $((fl & 4)) -eq 0 ] || continue ;; esac
                o="$(owner "$p")"
                [ -n "$o" ] || [ -d "$p" ] || continue
                case "$o" in (''|*[!0-9]*) o="$me" ;; esac
                if [ "$o" != "$me" ]; then echo '@@unread other'
                elif detached "${p##*/}"; then echo '@@unread detached'
                else echo '@@unread same'; fi
            fi
            printf '%s\0' "$p"/fd/* | xargs -0 readlink 2>/dev/null
        done
        cat "$proc"/[0-9]*/cmdline 2>/dev/null | tr '\0' '\n'
        cat "$proc"/[0-9]*/cmdline 2>/dev/null | tr '\0' '\n' | sed 's/^/@@ps /'
        for p in "$proc"/[0-9]*; do
            [ -r "$p/environ" ] && { tr '\0' '\n' < "$p/environ"; } 2>/dev/null | grep -E "$ENV_GREP" | sed 's/^[^=]*=/@@env /'
        done
    )"
    census_finish "$raw"
}
census_finish() {
    local raw="$1" same other det
    same="$(printf '%s\n' "$raw" | grep -c '^@@unread same$')"
    other="$(printf '%s\n' "$raw" | grep -c '^@@unread other$')"
    det="$(printf '%s\n' "$raw" | grep -c '^@@unread detached$')"
    OPEN_PATHS="$(printf '%s\n' "$raw" | grep -v '^@@' | grep -F -e "$TMP_ROOT/" ${DISK_ROOT:+-e "$DISK_ROOT/"} ${DISK_ALIAS:+-e "$DISK_ALIAS/"} | sort -u)"
    PS_TEXT="$(printf '%s\n' "$raw" | sed -n 's/^@@ps //p' | grep -F -e "$TMP_ROOT/" ${DISK_ROOT:+-e "$DISK_ROOT/"} ${DISK_ALIAS:+-e "$DISK_ALIAS/"})"
    ENV_ROOTS="$(printf '%s\n' "$raw" | sed -n 's/^@@env //p' | sed 's#/*$##' | grep -F -e "$TMP_ROOT/" ${DISK_ROOT:+-e "$DISK_ROOT/"} ${DISK_ALIAS:+-e "$DISK_ALIAS/"} | sort -u)"
    if [ "$other" -gt 0 ] && [ "$CENSUS_WARNED" = 0 ]; then
        echo "WARN tmp-reap: $other other-uid /proc entries unreadable (expected on a multi-user host; not checked)" >&2
    fi
    if [ "$det" -gt 0 ] && [ "$CENSUS_WARNED" = 0 ]; then
        echo "WARN tmp-reap: $det same-uid non-dumpable /proc entr(ies) detached from every live session (not checked)" >&2
    fi
    if [ "$same" -gt 0 ]; then
        if [ "$APPLY" = 1 ]; then
            echo "tmp-reap: $same same-uid /proc entr(ies) unreadable: a live dir could be held by one; refusing --apply" >&2
            exit 2
        fi
        [ "$CENSUS_WARNED" = 1 ] || echo "WARN tmp-reap: $same same-uid /proc entr(ies) unreadable; --apply would refuse" >&2
    fi
    CENSUS_WARNED=1
}
census
env_named() {
    local a="$1"
    [ -n "$ENV_ROOTS" ] || return 1
    case "
$ENV_ROOTS
" in *"
$1
"*|*"
$1/"*) return 0 ;; esac
    while [ -n "$a" ] && [ "$a" != "${a%/*}" ]; do
        a="${a%/*}"
        case "$a" in "$TMP_ROOT"|"$DISK_ROOT"|"$DISK_ALIAS"|"$CLAUDE_ROOT") continue ;; esac
        case "
$ENV_ROOTS
" in *"
$a
"*) return 0 ;; esac
    done
    return 1
}
in_use() {
    env_named "$1" && return 0
    [ -z "$PS_TEXT" ] || case "$PS_TEXT" in *"$1"*) return 0 ;; esac
    [ -n "$OPEN_PATHS" ] || return 1
    case "
$OPEN_PATHS
" in *"
$1
"*|*"
$1/"*) return 0 ;; esac
    return 1
}

T3_READ=0; T3_STATE=absent; T3_HASHES=""
t3_read() {
    local list ids id h
    T3_READ=1
    [ -x "$T3_BIN" ] || return 0
    T3_STATE=unknown
    list="$("$T3_BIN" thread list --json --project "$REPO" 2>/dev/null)" || return 0
    printf '%s' "$list" | jq -e 'type == "array" and all(.[]; (.threadId | type) == "string")' >/dev/null 2>&1 || return 0
    ids="$(printf '%s' "$list" | jq -r '.[] | select(.settled != true) | .threadId' 2>/dev/null)" || return 0
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        h="$(printf '%s' "$id" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null; } | cut -c1-16)"
        [ "${#h}" -eq 16 ] || return 0
        T3_HASHES="$T3_HASHES
$h"
    done <<EOF
$ids
EOF
    T3_STATE=ok
}
t3_unsettled() {
    [ "$T3_READ" = 1 ] || t3_read
    case "$T3_STATE" in
        absent) return 1 ;;
        ok) case "$T3_HASHES
" in *"
${1##*-}
"*) return 0 ;; esac; return 1 ;;
    esac
    return 0
}

WT_READ=0; WT_PATHS=""; WT_UNKNOWN=0
wt_protected() {
    local out w c
    if [ "$WT_READ" = 0 ]; then
        WT_READ=1
        if out="$(git -C "$REPO" worktree list --porcelain 2>/dev/null)"; then
            WT_PATHS="$(printf '%s\n' "$out" | sed -n 's/^worktree //p' | while IFS= read -r w; do
                printf '%s\n' "$w"
                (cd "$w" 2>/dev/null && pwd -P) || :
            done)"
        else
            WT_UNKNOWN=1
        fi
    fi
    [ "$WT_UNKNOWN" = 0 ] || return 0
    [ -n "$WT_PATHS" ] || return 1
    c="$(cd "$1" 2>/dev/null && pwd -P)" || c="$1"
    while IFS= read -r w; do
        case "$w" in "$1"|"$1"/*|"$c"|"$c"/*) return 0 ;; esac
        case "$1" in "$w"/*) return 0 ;; esac
        case "$c" in "$w"/*) return 0 ;; esac
    done <<EOF
$WT_PATHS
EOF
    return 1
}

TICKETS_READ=0; TICKETS_UNKNOWN=1; TICKET_REFS=""
tickets_read() {
    local tmo remote origin repo prs
    TICKETS_READ=1
    tmo="$(command -v timeout)" || tmo="$HERE_REAP/lib/shims/timeout"
    origin="$(git -C "$REPO" remote get-url origin 2>/dev/null)" && [ -n "$origin" ] || return 0
    remote="$(GIT_TERMINAL_PROMPT=0 "$tmo" 60 git -C "$REPO" ls-remote --heads origin 2>/dev/null </dev/null)" && [ -n "$remote" ] || return 0
    TICKET_REFS="$(printf '%s\n' "$remote" | cut -f2)"
    for repo in "" "$origin"; do
        prs="$(cd "$REPO" && GH_PROMPT_DISABLED=1 "$tmo" 60 gh pr list ${repo:+-R "$repo"} --state open --limit 1000 --json title,headRefName 2>/dev/null </dev/null)" && [ -n "$prs" ] || return 0
        printf '%s' "$prs" | jq -e 'type == "array" and length < 1000 and all(.[]; (.title | type) == "string" and (.headRefName | type) == "string")' >/dev/null 2>&1 || return 0
        prs="$(printf '%s' "$prs" | jq -r '.[] | .title, .headRefName')" || return 0
        TICKET_REFS="$TICKET_REFS
$prs"
    done
    TICKETS_UNKNOWN=0
}
ticket_held() {
    local rest="${1##*/}" n refs
    case "$rest" in HIMMEL-[0-9]*) ;; HIMMEL-*) return 0 ;; *) return 1 ;; esac
    [ "$TICKETS_READ" = 1 ] || tickets_read
    [ "$TICKETS_UNKNOWN" = 0 ] && [ -n "$WT_PATHS" ] || return 0
    refs="$(git -C "$REPO" for-each-ref --format='%(refname)' refs/heads refs/remotes 2>/dev/null)" && [ -n "$refs" ] || return 0
    while :; do
        case "$rest" in *HIMMEL-*) rest="${rest#*HIMMEL-}" ;; *) return 1 ;; esac
        n="${rest%%[!0-9]*}"
        [ -n "$n" ] || continue
        case "
$refs
$TICKET_REFS
$WT_PATHS
" in *[!0-9]"$n"[!0-9]*) return 0 ;; esac
    done
}

judge_holder() {
    local h pid st cur
    h="$(cat "$1/.holder" 2>/dev/null)" || { echo unknown; return; }
    set -f; set -- $h; set +f
    [ "$#" -eq 2 ] || { echo unknown; return; }
    case "$1$2" in ''|*[!0-9]*) echo unknown; return ;; esac
    pid="$1"; st="$2"
    [ -r /proc/self/stat ] || { echo unknown; return; }
    if [ ! -d "/proc/$pid" ]; then echo dead; return; fi
    cur="$(proc_start "$pid")" || { echo unknown; return; }
    if [ "$cur" = "$st" ]; then echo live; else echo dead; fi
}

file_kind() {
    case "$1" in
        suite-verdicts.txt|commit.txt|pr-title.txt|pr-body.md) echo pr-verdicts ;;
        corpus*.jsonl|res-*.jsonl|hist.jsonl|adv*.jsonl|all.jsonl|rec-*.log|diff-suite.txt|f[0-9]*.out) echo judge-corpus ;;
    esac
}

whitelist_files() {
    find "$1" \( -type d \( -name base -o -name head -o -name fx -o -name tree -o -name stub -o -name exp \
        -o -name probe -o -name cwd -o -name home -o -name hh -o -name fxrepo -o -name .git -o -name node_modules \) -prune \) \
        -o -type f -size -$((MAX_BYTES / 1024))k -print 2>/dev/null
}

manifest_row() {
    jq -cn --arg src "$1" --arg dest "$2" --arg sha "$3" --argjson bytes "$4" --arg id "$5" --arg kind "$6" \
        --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{src:$src,dest:$dest,sha256:$sha,bytes:$bytes,id:$id,kind:$kind,archived_at:$at}' >> "$MANIFEST"
}

preserve() {
    local dir="$1" id="$2" f rel k dest sum n=0 files
    mkdir -p "$ARCHIVE" 2>/dev/null && : >> "$MANIFEST" 2>/dev/null || return 1
    files="$(whitelist_files "$dir")" || return 1
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        k="$(file_kind "${f##*/}")"; [ -n "$k" ] || continue
        rel="${f#"$dir"/}"
        dest="$ARCHIVE/$MONTH/$k/$id/$rel"
        if [ -e "$dest" ] && ! cmp -s "$f" "$dest"; then return 1; fi
        mkdir -p "${dest%/*}" && cp -p "$f" "$dest" && cmp -s "$f" "$dest" || return 1
        sum="$(sha "$dest")" && [ -n "$sum" ] || return 1
        manifest_row "$f" "$dest" "$sum" "$(wc -c < "$dest" | tr -d ' ')" "$id" "$k" || return 1
        n=$((n+1))
    done <<EOF
$files
EOF
    [ "$n" -gt 0 ] || manifest_row "$dir" "" "" 0 "$id" none || return 1
    grep -qF "\"id\":\"$id\"" "$MANIFEST"
}

ASIDE_STAMP="$(date +%Y%m%dT%H%M%S)-$$"
discard() {
    local base hold dest
    [ "$ASIDE" = 1 ] || { rm -rf -- "$1"; return; }
    case "$1" in
        "${DISK_ROOT:-/nonexistent}"/*) base="$DISK_ROOT" ;;
        "$TMP_ROOT"/*) base="$TMP_ROOT" ;;
        *) return 1 ;;
    esac
    hold="$base/tmp-reap-aside-$(id -u)"
    [ -d "$hold" ] || mkdir -m 700 -- "$hold" || return 1
    [ ! -L "$hold" ] && [ "$(owner "$hold")" = "$(id -u)" ] || return 1
    dest="$hold/$ASIDE_STAMP/${1#"$base"/}"
    [ ! -e "$dest" ] && [ ! -L "$dest" ] || return 1
    mkdir -p -- "${dest%/*}" && mv -- "$1" "$dest" && printf 'MOVED %s -> %s\n' "$1" "$dest"
}
discard_list() {
    [ "$ASIDE" = 1 ] || { printf '%s' "$1" | tr '\n' '\0' | xargs -0 rm -rf --; return; }
    local p rc=0
    while IFS= read -r p; do [ -z "$p" ] || discard "$p" || rc=1; done <<EOF
$1
EOF
    return "$rc"
}

CANDS=""
note_keep() { KEPT=$((KEPT+1)); printf 'KEEP %-8s %9s %s (%s)\n' "$1" "-" "$2" "$3"; }
add_reap() { CANDS="$CANDS
$1 $2 $3 $4 $5"; }
consider() {
    local tier="$1" kind="$2" id="$3" path="$4" min_age="$5" live="$6" age
    [ -d "$path" ] && [ ! -L "$path" ] || return 0
    if [ "$live" = 1 ]; then
        if [ "$kind" = judge ]; then note_keep "$kind" "$path" "live judge holder"; else note_keep "$kind" "$path" "live session"; fi
        return 0
    fi
    if [ "$live" = 2 ]; then note_keep "$kind" "$path" "unsettled T3 thread"; return 0; fi
    if [ "$live" = 3 ]; then note_keep "$kind" "$path" "session record cannot be read"; return 0; fi
    if in_use "$path"; then note_keep "$kind" "$path" "process cwd/fd under it"; return 0; fi
    age=$((NOW - $(mtime "$path")))
    if [ "$age" -lt "$min_age" ]; then note_keep "$kind" "$path" "younger than ${min_age}s"; return 0; fi
    add_reap "$tier" "$(size_kb "$path")" "$kind" "$id" "$path"
}

if [ -d "$CLAUDE_ROOT" ]; then
    for d in "$CLAUDE_ROOT"/-*/*; do
        [ -d "$d" ] || continue
        id="${d##*/}"
        grep -qE '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' <<< "$id" || continue
        [ "$SCOPED" = 0 ] || [ "$id" = "$SCOPE_SESSION" ] || continue
        live=0
        if session_live "$id"; then live=1; elif session_unread "$id" "$d"; then live=3; fi
        consider 3 session "$id" "$d" "$SESSION_AGE" "$live"
    done
fi
young() {
    local o
    o="$(find "$1" -mmin -"$2" -print -quit 2>/dev/null)" || return 0
    [ -n "$o" ]
}
JSEEN=""
for JROOT in "$CLAUDE_ROOT" ${DISK_ROOT:+"$DISK_ROOT/claude-$(id -u)"}; do
    [ -d "$JROOT" ] && [ ! -L "$JROOT" ] || continue
    case "$JSEEN" in *"|$JROOT|"*) continue ;; esac
    JSEEN="$JSEEN|$JROOT|"
    if [ "$SCOPED" = 0 ]; then set -- "$JROOT"/j[0-9]* "$JROOT"/t3-* "$JROOT"/b-*
    elif [ -n "$SCOPE_JUDGE" ]; then set -- "$JROOT/j$SCOPE_JUDGE" "$JROOT/j$SCOPE_JUDGE"[a-z]
    else set --; fi
    for d in "$@"; do
        [ -d "$d" ] || continue
        jlive=0; jage="$JUDGE_AGE"
        case "$(judge_holder "$d")" in live) jlive=1 ;; dead) jage=0 ;; esac
        case "${d##*/}" in t3-*) [ "$jlive" = 1 ] || ! t3_unsettled "$d" || jlive=2 ;; esac
        if [ -f "$d/.verdict-written" ] && [ ! -L "$d/.verdict-written" ]; then jlive=0; jage=0; fi
        consider 2 judge "${d##*/}" "$d" "$jage" "$jlive"
    done
done
[ "$APPLY" = 1 ] && census
fix_total=0; fix_reaped=0; fix_failed=0
set -f
for fam in $FAMILIES; do
    list=""; n=0; all=0; over=0
    while IFS= read -r -d '' d; do
        case "$d" in *$'\n'*) continue ;; esac
        all=$((all + 1))
        if [ -n "$MAX_REAP" ] && [ "$n" -ge $((MAX_REAP - USED)) ]; then over=$((over + 1)); continue; fi
        [ $((NOW - $(mtime "$d"))) -ge "$FIXTURE_AGE" ] || continue
        in_use "$d" && continue
        young "$d" $((FIXTURE_AGE / 60)) && continue
        list="$list$d
"
        n=$((n+1))
    done < <(find "$TMP_ROOT" -mindepth 1 -maxdepth 1 \( -type d -o -type f \) -name "$fam" -user "$(id -u)" -print0 2>/dev/null)
    kept=$((all - n - over))
    REMAINING=$((REMAINING + over))
    KEPT=$((KEPT + kept))
    if [ "$n" -eq 0 ]; then
        [ "$kept" -eq 0 ] || printf 'KEEP fixture  %s: %d kept (young or in use)\n' "$fam" "$kept"
        continue
    fi
    USED=$((USED + n))
    kb="$(printf '%s' "$list" | tr '\n' '\0' | LC_ALL=C xargs -0 du -sck 2>/dev/null | awk -F'\t' '$2 == "total" { s += $1 } END { print s + 0 }')"
    fix_total=$((fix_total + ${kb:-0}))
    if [ "$APPLY" = 1 ]; then
        if discard_list "$list"; then
            fix_reaped=$((fix_reaped + n))
            printf 'REAP fixture  %s: %d entr(ies), %sK; %d kept\n' "$fam" "$n" "${kb:-0}" "$kept"
        else
            fix_failed=$((fix_failed + 1))
            while IFS= read -r d; do
                [ -z "$d" ] || { [ ! -e "$d" ] && [ ! -L "$d" ]; } || STUCK=$((STUCK + 1))
            done <<EOF
$list
EOF
            printf 'SKIP fixture  %s: rm failed for some of %d entr(ies), not counted as reaped\n' "$fam" "$n"
        fi
    else
        printf 'REAP fixture  %s: %d entr(ies), %sK; %d kept (dry-run)\n' "$fam" "$n" "${kb:-0}" "$kept"
    fi
done
set +f

SORTED="$(printf '%s\n' "$CANDS" | grep -v '^$' | sort -k1,1n -k2,2nr)"
[ "$APPLY" = 1 ] && census
total=$fix_total; reaped=$fix_reaped; failed=$fix_failed

DISK_REFS=""; DISK_REFS_UNKNOWN=0; DISK_REFS_READ=0
disk_refs_read() {
    local cr="${TMP_REAP_CRONTAB:-crontab}" aq="${TMP_REAP_ATQ:-atq}" at="${TMP_REAP_AT:-at}" jobs j out
    DISK_REFS_READ=1
    if command -v "$cr" >/dev/null 2>&1; then
        if out="$("$cr" -l 2>&1)"; then DISK_REFS="$out"
        else case "$out" in *"no crontab"*) ;; *) DISK_REFS_UNKNOWN=1 ;; esac
        fi
    fi
    disk_unit_files_read
    command -v "$aq" >/dev/null 2>&1 || return 0
    jobs="$("$aq" 2>/dev/null)" || { DISK_REFS_UNKNOWN=1; return 0; }
    for j in $(printf '%s\n' "$jobs" | awk '{print $1}'); do
        DISK_REFS="$DISK_REFS
$("$at" -c "$j" 2>/dev/null)" || DISK_REFS_UNKNOWN=1
    done
}
disk_unit_files_read() {
    local h="${TMP_REAP_HOME:-$HOME}" f files=""
    local x="${XDG_CONFIG_HOME:-$h/.config}"
    local d="${XDG_DATA_HOME:-$h/.local/share}"
    for f in "$h"/.config/systemd/user/*.service "$h"/.config/systemd/user/*.d/*.conf "$x"/systemd/user/*.service "$x"/systemd/user/*.d/*.conf "$h"/.local/share/systemd/user/*.service "$h"/.local/share/systemd/user/*.d/*.conf "$d"/systemd/user/*.service "$d"/systemd/user/*.d/*.conf "$h"/.claude/pipeline-cadence/*.sh "$h"/Library/LaunchAgents/*.plist; do
        [ -f "$f" ] || continue
        case "$files" in *"
$f
"*|"$f
"*) continue ;; esac
        files="$files$f
"
    done
    [ -n "$files" ] || return 0
    local body
    body="$(printf '%s' "$files" | tr '\n' '\0' | xargs -0 cat -- 2>/dev/null)" || DISK_REFS_UNKNOWN=1
    body=${body//'%h'/"$h"}; body=${body//"\${HOME}"/"$h"}; body=${body//"\$HOME"/"$h"}
    DISK_REFS="$DISK_REFS
$body"
}
disk_named() {
    [ "$DISK_REFS_READ" = 1 ] || disk_refs_read
    [ "$DISK_REFS_UNKNOWN" = 0 ] || return 0
    case "$DISK_REFS" in *"$1"*|*"$DISK_ALIAS${1#"$DISK_ROOT"}"*) return 0 ;; esac
    return 1
}
disk_named_known() {
    [ "$DISK_REFS_READ" = 1 ] || disk_refs_read
    case "$DISK_REFS" in *"$1"*|*"$DISK_ALIAS${1#"$DISK_ROOT"}"*) return 0 ;; esac
    return 1
}
disk_named_dir() {
    local p
    [ "$DISK_REFS_READ" = 1 ] || disk_refs_read
    for p in "$1" "$DISK_ALIAS${1#"$DISK_ROOT"}"; do
        case "$DISK_REFS" in
            *"$p"|*"$p/"|*"$p/."|*"$p"[!A-Za-z0-9._@+/-]*|*"$p/"[!A-Za-z0-9._@+-]*|*"$p/."[!A-Za-z0-9._@+-]*) return 0 ;;
        esac
    done
    return 1
}
disk_in_use() { in_use "$1" || in_use "$DISK_ALIAS${1#"$DISK_ROOT"}"; }
disk_reap() {
    if ! budget; then REMAINING=$((REMAINING+1)); return 0; fi
    USED=$((USED+1))
    if [ "$APPLY" = 0 ]; then printf 'REAP temp-root %s (%s, dry-run)\n' "$1" "$2"; return 0; fi
    if [ "$ASIDE" = 1 ] && [ "${3:-}" = empty ] && [ -n "$(ls -A "$1" 2>/dev/null)" ]; then KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (no longer empty)\n' "$1"; return 0; fi
    if [ "${3:-}" = empty ] && [ "$ASIDE" = 0 ]; then
        if rmdir -- "$1" 2>/dev/null; then printf 'REAP temp-root %s\n' "$1"; reaped=$((reaped+1))
        elif [ ! -e "$1" ]; then printf 'REAP temp-root %s (already gone)\n' "$1"
        elif [ -n "$(ls -A "$1" 2>/dev/null)" ]; then KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (no longer empty)\n' "$1"
        else printf 'SKIP temp-root %s (rmdir failed)\n' "$1"; failed=$((failed+1)); STUCK=$((STUCK+1)); fi
    elif discard "$1"; then printf 'REAP temp-root %s\n' "$1"; reaped=$((reaped+1))
    else printf 'SKIP temp-root %s (rm failed)\n' "$1"; failed=$((failed+1)); STUCK=$((STUCK+1)); fi
}
disk_entry() {
    local idle_min="${2:-$DISK_AGE_MIN}"
    if ! budget; then REMAINING=$((REMAINING+1)); return 0; fi
    if [ "${3:-}" = family ] && wt_protected "$1"; then KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (registered git worktree, or the worktree list is unreadable)\n' "$1"; return 0; fi
    if [ "${3:-}" = family ] && ticket_held "$1"; then KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (a branch, worktree or open PR has its ticket number, or that cannot be read)\n' "$1"; return 0; fi
    if disk_in_use "$1"; then KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (process cwd/fd/argv under it)\n' "$1"; return 0; fi
    if disk_named_known "$1"; then KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (named by a scheduled job, unit or runner)\n' "$1"; return 0; fi
    if young "$1" "$idle_min"; then KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (changed in the last %d min)\n' "$1" "$idle_min"; return 0; fi
    disk_reap "$1" "unused $idle_min min"
}
disk_family_entry() { disk_entry "$1" "${2:-$DISK_AGE_MIN}" family; }
shim_dead() { [ -d "$1" ] && [ ! -L "$1" ] && [ "$(ls -A "$1" 2>/dev/null)" = codex ] && [ -L "$1/codex" ] && [ ! -e "$1/codex" ]; }
made_by_mktemp() {
    local LC_ALL=C r="${1##*[.-]}"
    [ "${#r}" -eq 6 ] || return 1
    case "$r" in *[!A-Za-z0-9]*) return 1 ;; *[A-Z]*) ;; *) return 1 ;; esac
    local word='^[A-Z]?[a-z]+([A-Z][a-z]+)?[0-9]*$'
    if [[ "$r" =~ $word ]]; then return 1; fi
    case "$r" in *[a-z]*) return 0 ;; esac
    return 1
}
worktree_from_outside() {
    local list f l d
    list="$(find "$1" -name .git \( -type f -o -type l \) 2>/dev/null)" || return 0
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        [ ! -L "$f" ] || return 0
        l="$(cat "$f" 2>/dev/null)" || return 0
        l="${l%%$'\n'*}"
        case "$l" in 'gitdir: '*) ;; *) continue ;; esac
        d="$(unset CDPATH; cd "${f%/*}" 2>/dev/null && cd "${l#gitdir: }" 2>/dev/null && pwd -P)" || return 0
        case "$d" in "$1"/*) ;; *) return 0 ;; esac
    done <<EOF
$list
EOF
    return 1
}
DISK_FAMS=()
set -f
for fam in $FAMILIES; do DISK_FAMS+=(-o -name "$fam"); done
set +f
disk_sweep() {
    [ "$SCOPED" = 0 ] && [ -n "$DISK_ROOT" ] && [ -d "$DISK_ROOT" ] || return 0
    while IFS= read -r -d '' e; do
        if ! budget; then REMAINING=$((REMAINING+1)); continue; fi
        case "$e" in *$'\n'*) continue ;; esac
        [ -e "$e" ] || [ -L "$e" ] || continue
        case "${e##*/}" in
            session.*)
                [ -d "$e" ] && [ ! -L "$e" ] || continue
                case "${e##*/}" in session.t3-*) KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (a shared session folder, nothing in it is removed)\n' "$e"; continue ;; esac
                idle="$DISK_SESSION_IDLE_MIN"; how=""
                kids=("$e"/* "$e"/.[!.]* "$e"/..?*)
                held=0
                for k in "${kids[@]}"; do
                    if [ -e "$k" ] || [ -L "$k" ]; then held=1; break; fi
                done
                if [ "$held" = 0 ]; then idle="$DISK_AGE_MIN"; how=empty; fi
                if ! disk_in_use "$e" && ! disk_named "$e" && ! young "$e" "$idle"; then
                    disk_reap "$e" "idle $idle min" "$how"; continue
                fi
                if disk_named_dir "$e"; then KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (named by a scheduled job, unit or runner)\n' "$e"; continue; fi
                for k in "${kids[@]}"; do
                    [ -e "$k" ] || [ -L "$k" ] || continue
                    disk_entry "$k"
                done
                ;;
            run.*|quiet-run-*.log|gh-read.*|jira-nudge-payload.*|telegram-session-end-payload.*) disk_entry "$e" ;;
            impacted-suites.*) disk_family_entry "$e" "$DISK_SESSION_IDLE_MIN" ;;
            fast-local|tree-logs)
                [ -d "$e" ] && [ ! -L "$e" ] || continue
                if [ "${e##*/}" = tree-logs ]; then kids=("$e"/*); else kids=("$e"/*/*); fi
                for k in "${kids[@]}"; do
                    [ -d "$k" ] && [ ! -L "$k" ] && [ ! -L "${k%/*}" ] || continue
                    disk_family_entry "$k" "$DISK_SESSION_IDLE_MIN"
                done
                ;;
            codex-shim-*)
                case "${e##*/codex-shim-}" in ''|*[!0-9]*) continue ;; esac
                if shim_dead "$e"; then disk_family_entry "$e"
                else KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (its codex link works, or it holds something else)\n' "$e"; fi
                ;;
            himmel-inject-initiative-*|chief-route.*|chief-route-*|poller.*|poller-*|codex-shim.*|trace-lint.*|HIMMEL-*) disk_family_entry "$e" ;;
            *)
                made_by_mktemp "$e" || continue
                if worktree_from_outside "$e"; then KEPT=$((KEPT+1)); printf 'KEEP temp-root %s (a linked worktree of a repository outside it, or that cannot be read)\n' "$e"; continue; fi
                disk_family_entry "$e" "$DISK_SESSION_IDLE_MIN"
                ;;
        esac
    done < <(find -H "$DISK_ROOT" -mindepth 1 -maxdepth 1 -user "$(id -u)" \( -name 'run.*' -o -name 'quiet-run-*.log' -o -name 'session.*' \
             -o -type f \( -name 'gh-read.*' -o -name 'jira-nudge-payload.*' -o -name 'telegram-session-end-payload.*' \) \
             -o -type d -name 'himmel-inject-initiative-*' -o -name 'chief-route.*' -o -name 'chief-route-*' -o -name 'poller.*' -o -name 'poller-*' \
             -o -name 'codex-shim.*' -o -name 'codex-shim-*' -o -name 'trace-lint.*' -o -name 'HIMMEL-*' \
             -o -name 'impacted-suites.*' -o -name 'fast-local' -o -name 'tree-logs' \
             -o -type d \( -perm 700 -o -perm 2700 \) \( -false ${DISK_FAMS[@]+"${DISK_FAMS[@]}"} \) \) -print0 2>/dev/null)
}

while read -r tier kb kind id path; do
    [ -n "$path" ] || continue
    if ! budget; then REMAINING=$((REMAINING+1)); continue; fi
    USED=$((USED+1))
    total=$((total + kb))
    if [ "$APPLY" = 0 ]; then
        printf 'REAP %-8s %8sK %s (dry-run)\n' "$kind" "$kb" "$path"
        continue
    fi
    if in_use "$path"; then
        printf 'SKIP %-8s %8sK %s (became active, kept)\n' "$kind" "$kb" "$path"
        STUCK=$((STUCK+1)); continue
    fi
    if [ "$kind" != fixture ] && ! preserve "$path" "$id"; then
        printf 'SKIP %-8s %8sK %s (preserve failed, not reaped)\n' "$kind" "$kb" "$path"
        failed=$((failed+1)); STUCK=$((STUCK+1)); continue
    fi
    why=""
    if [ "$kind" = session ]; then
        if session_unread "$id" "$path"; then why="session record cannot be read"
        elif late_record "$id"; then why="session record written during this run"
        fi
    fi
    if [ -n "$why" ]; then
        note_keep "$kind" "$path" "$why"
        continue
    fi
    if discard "$path"; then
        printf 'REAP %-8s %8sK %s\n' "$kind" "$kb" "$path"; reaped=$((reaped+1))
    else
        printf 'SKIP %-8s %8sK %s (rm failed)\n' "$kind" "$kb" "$path"; failed=$((failed+1)); STUCK=$((STUCK+1))
    fi
done <<EOF
$SORTED
EOF
disk_sweep

if [ "$APPLY" = 1 ] && [ "$SCOPED" = 0 ] && [ -d "$CLAUDE_ROOT" ]; then
    for f in "$CLAUDE_ROOT"/cache-break-state-*.json; do
        [ -f "$f" ] || continue
        id="${f##*/cache-break-state-}"; id="${id%.json}"
        dest="$ARCHIVE/$MONTH/cache-break/$id/${f##*/}"
        [ -f "$dest" ] && continue
        if ! { mkdir -p "${dest%/*}" 2>/dev/null && cp -p "$f" "$dest" 2>/dev/null && sum="$(sha "$dest")" && [ -n "$sum" ] \
                && manifest_row "$f" "$dest" "$sum" "$(wc -c < "$dest" | tr -d ' ')" "$id" cache-break; }; then
            rm -f "$dest" 2>/dev/null
            printf 'SKIP cache-break %s (archive failed)\n' "$f"; failed=$((failed+1))
        fi
    done
fi

write_status() {
    local prev="" drained="" now_iso left=$((KEPT + REMAINING + STUCK)) before="" alert=false
    [ -f "$STATUS_FILE" ] && before="$(jq -r '.left // (.kept + .remaining) | numbers | floor' "$STATUS_FILE" 2>/dev/null)"
    if [ "$left" -gt "$PILE_MAX" ] && [ -n "$before" ] && [ "$left" -gt "$before" ]; then
        alert=true
        echo "WARN tmp-reap: $left entries left, over the limit of $PILE_MAX and more than the $before of the run before" >&2
    fi
    now_iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    [ -f "$STATUS_FILE" ] && drained="$(jq -r '.last_drained_at // empty' "$STATUS_FILE" 2>/dev/null)"
    [ "$REMAINING" -ne 0 ] || [ "$failed" -ne 0 ] || drained="$now_iso"
    prev="$(jq -cn --arg at "$now_iso" --argjson epoch "$NOW" --arg drained "$drained" --arg max "$MAX_REAP" \
        --argjson reaped "$reaped" --argjson failed "$failed" --argjson kept "$KEPT" --argjson remaining "$REMAINING" \
        --argjson left "$left" --argjson alert "$alert" \
        '{last_run_at:$at, last_run_epoch:$epoch, last_drained_at:(if $drained == "" then null else $drained end),
          max_reap:(if $max == "" then null else ($max | tonumber) end), reaped:$reaped, failed:$failed, kept:$kept, remaining:$remaining, left:$left, pile_alert:$alert}')" || return 1
    mkdir -p "${STATUS_FILE%/*}" && printf '%s\n' "$prev" | atomic_write "$STATUS_FILE"
}
if [ "$APPLY" = 1 ]; then
    if [ "$SCOPED" != 1 ]; then
        _reaper="${TMP_REAP_SCOPE_REAPER:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/station-ops/reap-orphan-scopes.sh}"
        _tmo="$(command -v timeout || true)"
        if [ -n "$_tmo" ]; then "$_tmo" 20 bash "$_reaper" >/dev/null 2>&1 || true; else bash "$_reaper" >/dev/null 2>&1 || true; fi
    fi
    if [ "$ASIDE" = 1 ] && [ "$reaped" -gt 0 ] && [ "$failed" -eq 0 ]; then
        printf '%s\n' "$(($(passes_done) + 1))" | atomic_write "$PASS_FILE" || echo "WARN tmp-reap: could not write $PASS_FILE, the next pass moves aside again" >&2
    fi
    verb=reaped; [ "$ASIDE" = 0 ] || verb="moved aside"
    printf 'tmp-reap: %s %d dir(s), %d skipped, %dK considered, %d kept, %d remaining\n' "$verb" "$reaped" "$failed" "$total" "$KEPT" "$REMAINING"
    if [ "$SCOPED" = 0 ] && ! write_status; then
        echo "WARN tmp-reap: could not write $STATUS_FILE" >&2
    fi
    [ "$failed" -eq 0 ]
else
    if [ "$HELD" = 1 ]; then
        printf 'tmp-reap: dry-run, %dK reapable, %d kept, %d beyond --max-reap (held until a person runs --allow)\n' "$total" "$KEPT" "$REMAINING"
    else
        printf 'tmp-reap: dry-run, %dK reapable, %d kept, %d beyond --max-reap (re-run with --apply to archive then reap)\n' "$total" "$KEPT" "$REMAINING"
    fi
fi
