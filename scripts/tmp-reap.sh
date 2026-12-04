#!/usr/bin/env bash
# scripts/tmp-reap.sh - preserve-then-reap for the /tmp tmpfs.
#
#   tmp-reap.sh            dry-run (default): print the KEEP / REAP list with sizes
#   tmp-reap.sh --apply    archive what is worth keeping, then reap
#
# Scanned (TMP_REAP_TMP_ROOT, default /tmp; judge dirs also under the disk temp root below):
#   <root>/claude-<uid>/<project>/<session-uuid>   per-session scratch
#   <root>/claude-<uid>/j<NNNN>[a-z]               judge dirs
#   <root>/<fixture family>.*                      leaked test fixtures
# and the disk temp root (HIMMEL_TMP_ROOT, default ~/himmel_tmp; scripts/lib/himmel-tmp.sh):
#   run.*, quiet-run-*.log, session.*/<entry>     unused for 2 h
#   session.*                                      whole, idle 14 d and named by no at/cron job
# Overrides (tests use them and never touch the real paths):
#   HIMMEL_TMP_ROOT, TMP_REAP_CRONTAB / TMP_REAP_ATQ / TMP_REAP_AT (default crontab, atq, at),
#   TMP_REAP_TMP_ROOT, TMP_REAP_ARCHIVE_ROOT (default ~/.himmel/eval/archive),
#   TMP_REAP_SESSIONS_DIR (default ~/.claude/sessions),
#   TMP_REAP_PROC (default /proc, the census walk root),
#   TMP_REAP_UID (default $(id -u), the uid census compares /proc owners against).
#
# Preserve first: a whitelist copy (self-eval corpora and per-PR verdicts, under
# 5 MB, never a checkout dir) into <archive>/<YYYY-MM>/<kind>/<id>/ plus one
# MANIFEST.jsonl row per file. A session/judge dir whose preserve pass wrote no
# manifest row is never reaped. Never guess: when unsure, keep.
# Delete order: fixtures, then judge dirs, then dead-session scratch by size.
#
# shellcheck disable=SC2086  # word-splitting a /proc line and a jq row into positionals is the point
set -u

usage() { echo "usage: tmp-reap.sh [--dry-run|--apply] [--judge <pr-number>] [--session <uuid>]" ; }
APPLY=0; SCOPE_JUDGE=""; SCOPE_SESSION=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) ;;
        --apply) APPLY=1 ;;
        -h|--help) usage; exit 0 ;;
        --judge)   shift; SCOPE_JUDGE="${1:-}"
                   case "$SCOPE_JUDGE" in ''|*[!0-9]*) usage >&2; exit 2 ;; esac ;;
        --session) shift; SCOPE_SESSION="${1:-}"
                   printf '%s\n' "$SCOPE_SESSION" | grep -qE '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' || { usage >&2; exit 2; } ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done
# Scoped: only the judged PR's judge dirs (j<N>, j<N>[a-z]) and the one
# session dir; no fixtures, no cache-break copy, the same 6 h floor on judge dirs as the unscoped sweep, none on the session
# (liveness and the census still apply). Never a fleet-wide sweep. A judge dir's .holder
# (judge_holder, below) overrides the floor: a live holder is always kept, a dead one reaped at once.
SCOPED=0; [ -n "$SCOPE_JUDGE$SCOPE_SESSION" ] && SCOPED=1
command -v jq >/dev/null 2>&1 || { echo "tmp-reap: jq is required" >&2; exit 2; }
# liveness is read from /proc: without it nothing can be proven dead, so never apply
if [ "$APPLY" = 1 ] && [ ! -r /proc/self/stat ]; then echo "tmp-reap: /proc is unreadable, refusing --apply" >&2; exit 2; fi

TMP_ROOT="${TMP_REAP_TMP_ROOT:-/tmp}"
CLAUDE_ROOT="$TMP_ROOT/claude-$(id -u)"
DISK_ROOT=""; DISK_ALIAS=""
# shellcheck source=lib/himmel-tmp.sh
# shellcheck disable=SC1091
if . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/himmel-tmp.sh" 2>/dev/null; then
    DISK_ROOT="$(himmel_tmp_root)" || DISK_ROOT=""
fi
DISK_ALIAS="$DISK_ROOT"
if [ -n "$DISK_ROOT" ] && [ -d "$DISK_ROOT" ]; then DISK_ROOT="$(cd "$DISK_ROOT" && pwd -P)" || DISK_ROOT=""; fi
[ "$DISK_ROOT" != "$TMP_ROOT" ] || DISK_ROOT=""
ARCHIVE="${TMP_REAP_ARCHIVE_ROOT:-$HOME/.himmel/eval/archive}"
SESSIONS="${TMP_REAP_SESSIONS_DIR:-$HOME/.claude/sessions}"
MANIFEST="$ARCHIVE/MANIFEST.jsonl"
JUDGE_AGE=21600     # 6 h
FIXTURE_AGE=3600    # 1 h
SESSION_AGE=3600    # 1 h floor on a dead session dir: a just-created dir may predate its sessions file
MAX_BYTES=5242880
NOW="$(date +%s)"
MONTH="$(date +%Y-%m)"
FAMILIES="mog-run.* mog-home.* himmel-git-empty-template.* himmel-fixture.* himmel-prov.* capguard-* poller-* cr-floor-probe-* clean-sandbox.* rt-tarball-out.* chief-route-* release-engine-* quiet-run-* jira-test-* release-cli-*"
DISK_AGE_MIN=120
DISK_SESSION_IDLE_MIN=20160
if [ "$SCOPED" = 1 ]; then FAMILIES=""; SESSION_AGE=0; fi   # judge floor stays 6 h unless the dir's .holder proves its judge dead (judge_holder)

mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo "$NOW"; }
sha() { # sha256 hex of a file, non-zero when neither tool can read it
    local s
    s="$(sha256sum "$1" 2>/dev/null)" || s="$(shasum -a 256 "$1" 2>/dev/null)" || return 1
    printf '%s\n' "${s%% *}"
}
owner() { stat -c %u "$1" 2>/dev/null || stat -f %u "$1" 2>/dev/null; }
size_kb() { du -sk "$1" 2>/dev/null | cut -f1; }

# /proc/<pid>/stat field 22 (starttime), taken after the last ')' so a comm with spaces cannot shift it.
proc_start() {
    local s
    s="$(cat "/proc/$1/stat" 2>/dev/null)" || return 1
    s="${s##*) }"
    set -f; set -- $s; set +f
    [ "$#" -ge 20 ] || return 1
    shift 19
    echo "$1"
}

# Session ids whose pid is alive AND whose start time matches procStart (guards pid reuse).
LIVE_IDS=""; LIVE_PIDS=""; DEAD_START_MIN=""
if [ -d "$SESSIONS" ]; then
    for f in "$SESSIONS"/*.json; do
        [ -f "$f" ] || continue
        row="$(jq -r '[.sessionId // "", (.pid // "" | tostring), (.procStart // "" | tostring)] | join(" ")' "$f" 2>/dev/null)" || continue
        set -f; set -- $row; set +f
        [ "$#" -eq 3 ] || continue
        if [ -d "/proc/$2" ] && [ "$(proc_start "$2")" = "$3" ]; then
            LIVE_IDS="$LIVE_IDS
$1"; LIVE_PIDS="$LIVE_PIDS $2"; continue
        fi
        # a dead session with a dir on disk: keep the oldest start (see detached())
        case "$3" in ''|*[!0-9]*) continue ;; esac
        set -- "$1" "$2" "$3" "$CLAUDE_ROOT"/-*/"$1"
        [ -d "$4" ] && { [ -z "$DEAD_START_MIN" ] || [ "$3" -lt "$DEAD_START_MIN" ]; } && DEAD_START_MIN="$3"
    done
fi
session_live() { case "$LIVE_IDS
" in *"
$1
"*) return 0 ;; esac; return 1; }

# Every cwd / open-fd path of a process, filtered to the scanned roots once. A pid
# whose cwd cannot be read is counted by owner: an unreadable same-uid entry could
# hide a live dir, so --apply refuses; other-uid ones only warn. A zombie holds no cwd.
CENSUS_WARNED=0
# A non-dumpable same-uid process (desktop daemons with file caps or setgid) always has an unreadable
# cwd. It is detached when its ppid chain reads cleanly to pid 1 and crosses no live session pid: it
# cannot then be a descendant of a session, so it holds no session's scratch. Unknown = not detached.
# a child a DEAD session spawned also reaches pid 1 yet can hold that session's scratch, so a
# process that started at or after the oldest dead session dir's procStart (same clock ticks) is not detached;
# an unknown start time is not detached either.
detached() { # <pid>
    local pid="$1" hops=0 s st
    if [ -n "$DEAD_START_MIN" ]; then
        s="$(cat "${TMP_REAP_PROC:-/proc}/$pid/stat" 2>/dev/null)" || return 1
        s="${s##*) }"
        set -f; set -- $s; set +f
        [ "$#" -ge 20 ] || return 1
        shift 19; st="$1"
        case "$st" in ''|*[!0-9]*) return 1 ;; esac
        [ "$st" -lt "$DEAD_START_MIN" ] || return 1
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
census() {
    local proc="${TMP_REAP_PROC:-/proc}" me="${TMP_REAP_UID:-$(id -u)}" raw same other det o st
    if [ ! -d "$proc" ]; then   # no census root = no liveness snapshot at all
        echo "tmp-reap: census root $proc is not a directory; refusing" >&2
        [ "$APPLY" = 1 ] && exit 2
    fi
    set -- "$proc"/[0-9]*   # census takes no arguments; reuse the positionals
    if [ -d "$proc" ] && { [ ! -r "$proc" ] || [ ! -x "$proc" ] || [ ! -e "$1" ]; }; then
        echo "tmp-reap: census root $proc lists no process (unreadable or empty); refusing" >&2
        [ "$APPLY" = 1 ] && exit 2
    fi
    raw="$(
        for p in "$proc"/[0-9]*; do
            if ! readlink "$p/cwd" 2>/dev/null; then
                [ -d "$p" ] || continue   # exited mid-walk
                st="$(cat "$p/stat" 2>/dev/null)"; st="${st##*) }"   # state follows the LAST ')' (a comm may hold ') Z ')
                case "$st" in ("Z "*) continue ;; esac
                o="$(owner "$p")"   # an unknown owner counts as same-uid: unknown is never safe
                [ -n "$o" ] || [ -d "$p" ] || continue   # exited between the checks: not unknown, just gone
                case "$o" in (''|*[!0-9]*) o="$me" ;; esac   # non-numeric (the fs report of a stat -f fallback) is unknown too
                if [ "$o" != "$me" ]; then echo '@@unread other'
                elif detached "${p##*/}"; then echo '@@unread detached'
                else echo '@@unread same'; fi
            fi
            for fd in "$p"/fd/*; do [ -e "$fd" ] && readlink "$fd" 2>/dev/null; done
        done
        cat "$proc"/[0-9]*/cmdline 2>/dev/null | tr '\0' '\n'
    )"
    same="$(printf '%s\n' "$raw" | grep -c '^@@unread same$')"
    other="$(printf '%s\n' "$raw" | grep -c '^@@unread other$')"
    det="$(printf '%s\n' "$raw" | grep -c '^@@unread detached$')"
    OPEN_PATHS="$(printf '%s\n' "$raw" | grep -v '^@@unread ' | grep -F -e "$TMP_ROOT/" ${DISK_ROOT:+-e "$DISK_ROOT/"} ${DISK_ALIAS:+-e "$DISK_ALIAS/"} | sort -u)"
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
in_use() { # a process cwd or open fd at or under $1
    local p
    [ -n "$OPEN_PATHS" ] || return 1
    while IFS= read -r p; do
        case "$p" in "$1"|"$1"/*) return 0 ;; esac
    done <<EOF
$OPEN_PATHS
EOF
    return 1
}

# Judge holder: scripts/judge-dir.sh writes <dir>/.holder = "<pid> <starttime>"
# (starttime = /proc/<pid>/stat field 22; the pid is the judge's nearest claude-session ancestor).
# live = pid alive with the SAME start time; dead = pid gone or a different start time (pid reuse);
# unknown = no/garbled holder, no starttime recorded ("-", a platform without /proc), or an unreadable
# /proc: unknown is never dead, it takes the 6 h-floor path. An in-process console-judge shares its
# parent's claude process, so its dir reads live until that session exits: fails safe, toward keep.
judge_holder() { # <dir>: live | dead | unknown
    local h pid st cur
    h="$(cat "$1/.holder" 2>/dev/null)" || { echo unknown; return; }
    set -f; set -- $h; set +f
    [ "$#" -eq 2 ] || { echo unknown; return; }
    case "$1$2" in ''|*[!0-9]*) echo unknown; return ;; esac
    pid="$1"; st="$2"
    [ -r /proc/self/stat ] || { echo unknown; return; }
    if [ ! -d "/proc/$pid" ]; then echo dead; return; fi
    cur="$(proc_start "$pid")" || { echo unknown; return; }   # alive but unreadable: not provably dead
    if [ "$cur" = "$st" ]; then echo live; else echo dead; fi
}

# kind of a whitelisted file name, or empty
file_kind() {
    case "$1" in
        suite-verdicts.txt|commit.txt|pr-title.txt|pr-body.md) echo pr-verdicts ;;
        corpus*.jsonl|res-*.jsonl|hist.jsonl|adv*.jsonl|all.jsonl|rec-*.log|diff-suite.txt|f[0-9]*.out) echo judge-corpus ;;
    esac
}

whitelist_files() { # <dir>: files worth keeping, never inside a checkout/fixture dir
    find "$1" \( -type d \( -name base -o -name head -o -name fx -o -name tree -o -name stub -o -name exp \
        -o -name probe -o -name cwd -o -name home -o -name hh -o -name fxrepo -o -name .git -o -name node_modules \) -prune \) \
        -o -type f -size -$((MAX_BYTES / 1024))k -print 2>/dev/null
}

manifest_row() { # src dest sha bytes id kind
    jq -cn --arg src "$1" --arg dest "$2" --arg sha "$3" --argjson bytes "$4" --arg id "$5" --arg kind "$6" \
        --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{src:$src,dest:$dest,sha256:$sha,bytes:$bytes,id:$id,kind:$kind,archived_at:$at}' >> "$MANIFEST"
}

preserve() { # <dir> <id>; 0 only when every copy verified and a manifest row exists for <id>
    local dir="$1" id="$2" f rel k dest sum n=0 files
    mkdir -p "$ARCHIVE" 2>/dev/null && : >> "$MANIFEST" 2>/dev/null || return 1
    # a failed or partial scan must not read as "nothing left to keep"
    files="$(whitelist_files "$dir")" || return 1
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        k="$(file_kind "${f##*/}")"; [ -n "$k" ] || continue
        rel="${f#"$dir"/}"
        dest="$ARCHIVE/$MONTH/$k/$id/$rel"
        # never overwrite an earlier, different copy (a reused judge id): refuse, so the dir is kept
        if [ -e "$dest" ] && ! cmp -s "$f" "$dest"; then return 1; fi
        mkdir -p "${dest%/*}" && cp -p "$f" "$dest" && cmp -s "$f" "$dest" || return 1
        sum="$(sha "$dest")" && [ -n "$sum" ] || return 1
        manifest_row "$f" "$dest" "$sum" "$(wc -c < "$dest" | tr -d ' ')" "$id" "$k" || return 1
        n=$((n+1))
    done <<EOF
$files
EOF
    # nothing worth keeping is still a completed preserve pass: record it, so the refusal rule has a row to check
    [ "$n" -gt 0 ] || manifest_row "$dir" "" "" 0 "$id" none || return 1
    grep -qF "\"id\":\"$id\"" "$MANIFEST"
}

# --- classify -----------------------------------------------------------------
CANDS=""   # "<tier> <size_kb> <kind> <id> <path>" for every dir that is reapable
note_keep() { printf 'KEEP %-8s %8sK %s (%s)\n' "$1" "$2" "$3" "$4"; }
add_reap() { CANDS="$CANDS
$1 $2 $3 $4 $5"; }
consider() { # <tier> <kind> <id> <path> <min_age_s> <live:0|1>
    local tier="$1" kind="$2" id="$3" path="$4" min_age="$5" live="$6" kb age
    [ -d "$path" ] && [ ! -L "$path" ] || return 0
    kb="$(size_kb "$path")"
    if [ "$live" = 1 ]; then
        if [ "$kind" = judge ]; then note_keep "$kind" "$kb" "$path" "live judge holder"; else note_keep "$kind" "$kb" "$path" "live session"; fi
        return 0
    fi
    if in_use "$path"; then note_keep "$kind" "$kb" "$path" "process cwd/fd under it"; return 0; fi
    age=$((NOW - $(mtime "$path")))
    if [ "$age" -lt "$min_age" ]; then note_keep "$kind" "$kb" "$path" "younger than ${min_age}s"; return 0; fi
    add_reap "$tier" "$kb" "$kind" "$id" "$path"
}

if [ -d "$CLAUDE_ROOT" ]; then
    for d in "$CLAUDE_ROOT"/-*/*; do
        # only <project>/<uuid>; judge dirs, bash-edit-diff/ and s/ are not sessions
        [ -d "$d" ] || continue
        id="${d##*/}"
        printf '%s\n' "$id" | grep -qE '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' || continue
        [ "$SCOPED" = 0 ] || [ "$id" = "$SCOPE_SESSION" ] || continue
        live=0; session_live "$id" && live=1
        consider 3 session "$id" "$d" "$SESSION_AGE" "$live"
    done
fi
JSEEN=""
for JROOT in "$CLAUDE_ROOT" ${DISK_ROOT:+"$DISK_ROOT/claude-$(id -u)"}; do
    [ -d "$JROOT" ] && [ ! -L "$JROOT" ] || continue
    case "$JSEEN" in *"|$JROOT|"*) continue ;; esac
    JSEEN="$JSEEN|$JROOT|"
    if [ "$SCOPED" = 0 ]; then set -- "$JROOT"/j[0-9]* "$JROOT"/t3-*
    elif [ -n "$SCOPE_JUDGE" ]; then set -- "$JROOT/j$SCOPE_JUDGE" "$JROOT/j$SCOPE_JUDGE"[a-z]
    else set --; fi
    for d in "$@"; do
        jlive=0; jage="$JUDGE_AGE"
        case "$(judge_holder "$d")" in live) jlive=1 ;; dead) jage=0 ;; esac
        # a verdict written from this dir (write-verdict.sh drops .verdict-written) means
        # the judge is finished with it, so a live holder (an in-process judge shares its chief's
        # long-lived pid) no longer keeps it. A regular file only; the in_use and preserve checks still apply.
        if [ -f "$d/.verdict-written" ] && [ ! -L "$d/.verdict-written" ]; then jlive=0; jage=0; fi
        consider 2 judge "${d##*/}" "$d" "$jage" "$jlive"
    done
done
# Fixtures: one find per family (no per-dir process) and one batched du. An old
# fixture with a process cwd/fd under it is kept.
[ "$APPLY" = 1 ] && census   # fresh view: session classification above may have taken a while
fix_total=0; fix_reaped=0; fix_failed=0
# no pathname expansion: a family like mog-run.* must not glob against the caller's cwd
set -f
for fam in $FAMILIES; do
    list=""; n=0
    # shellcheck disable=SC2044  # mktemp family names carry no whitespace (see ponytail above)
    for d in $(find "$TMP_ROOT" -maxdepth 1 -type d -name "$fam" -user "$(id -un)" -mmin +$((FIXTURE_AGE / 60)) 2>/dev/null); do
        in_use "$d" && continue
        list="$list$d
"
        n=$((n+1))
    done
    all="$(find "$TMP_ROOT" -maxdepth 1 -type d -name "$fam" -user "$(id -un)" 2>/dev/null | wc -l | tr -d ' ')"
    kept=$((all - n))
    if [ "$n" -eq 0 ]; then
        [ "$kept" -eq 0 ] || printf 'KEEP fixture  %s: %d kept (young or in use)\n' "$fam" "$kept"
        continue
    fi
    # xargs may split the list into several du batches, each ending in its own total line: sum them all
    kb="$(printf '%s' "$list" | tr '\n' '\0' | LC_ALL=C xargs -0 du -sck 2>/dev/null | awk -F'\t' '$2 == "total" { s += $1 } END { print s + 0 }')"
    fix_total=$((fix_total + ${kb:-0}))
    if [ "$APPLY" = 1 ]; then
        if printf '%s' "$list" | tr '\n' '\0' | xargs -0 rm -rf --; then
            fix_reaped=$((fix_reaped + n))
            printf 'REAP fixture  %s: %d dir(s), %sK; %d kept\n' "$fam" "$n" "${kb:-0}" "$kept"
        else
            fix_failed=$((fix_failed + 1))
            printf 'SKIP fixture  %s: rm failed for some of %d dir(s), not counted as reaped\n' "$fam" "$n"
        fi
    else
        printf 'REAP fixture  %s: %d dir(s), %sK; %d kept (dry-run)\n' "$fam" "$n" "${kb:-0}" "$kept"
    fi
done
set +f

# fixtures, then judge dirs, then session scratch; biggest first inside a tier
SORTED="$(printf '%s\n' "$CANDS" | grep -v '^$' | sort -k1,1n -k2,2nr)"
# classification took minutes on a big /tmp: re-take the cwd/fd view once before deleting.
[ "$APPLY" = 1 ] && census
total=$fix_total; reaped=$fix_reaped; failed=$fix_failed

young() {
    local o
    o="$(find "$1" -mmin -"$2" -print -quit 2>/dev/null)" || return 0
    [ -n "$o" ]
}
DISK_REFS=""; DISK_REFS_UNKNOWN=0; DISK_REFS_READ=0
disk_refs_read() {
    local cr="${TMP_REAP_CRONTAB:-crontab}" aq="${TMP_REAP_ATQ:-atq}" at="${TMP_REAP_AT:-at}" jobs j out
    DISK_REFS_READ=1
    if command -v "$cr" >/dev/null 2>&1; then
        if out="$("$cr" -l 2>&1)"; then DISK_REFS="$out"
        else case "$out" in *"no crontab"*) ;; *) DISK_REFS_UNKNOWN=1 ;; esac
        fi
    fi
    command -v "$aq" >/dev/null 2>&1 || return 0
    jobs="$("$aq" 2>/dev/null)" || { DISK_REFS_UNKNOWN=1; return 0; }
    for j in $(printf '%s\n' "$jobs" | awk '{print $1}'); do
        DISK_REFS="$DISK_REFS
$("$at" -c "$j" 2>/dev/null)" || DISK_REFS_UNKNOWN=1
    done
}
disk_named() {
    [ "$DISK_REFS_READ" = 1 ] || disk_refs_read
    [ "$DISK_REFS_UNKNOWN" = 0 ] || return 0
    case "$DISK_REFS" in *"$1"*|*"$(disk_alias "$1")"*) return 0 ;; esac
    return 1
}
disk_alias() { printf '%s\n' "$DISK_ALIAS${1#"$DISK_ROOT"}"; }
disk_in_use() { in_use "$1" || in_use "$(disk_alias "$1")"; }
disk_reap() {
    if [ "$APPLY" = 0 ]; then printf 'REAP temp-root %s (%s, dry-run)\n' "$1" "$2"; return 0; fi
    if rm -rf -- "$1"; then printf 'REAP temp-root %s\n' "$1"; reaped=$((reaped+1))
    else printf 'SKIP temp-root %s (rm failed)\n' "$1"; failed=$((failed+1)); fi
}
disk_entry() {
    if disk_in_use "$1"; then printf 'KEEP temp-root %s (process cwd/fd/argv under it)\n' "$1"; return 0; fi
    if young "$1" "$DISK_AGE_MIN"; then printf 'KEEP temp-root %s (changed in the last %d min)\n' "$1" "$DISK_AGE_MIN"; return 0; fi
    disk_reap "$1" "unused ${DISK_AGE_MIN} min"
}
if [ "$SCOPED" = 0 ] && [ -n "$DISK_ROOT" ] && [ -d "$DISK_ROOT" ]; then
    me_uid="$(id -u)"
    for e in "$DISK_ROOT"/run.* "$DISK_ROOT"/quiet-run-*.log "$DISK_ROOT"/session.*; do
        [ -e "$e" ] || [ -L "$e" ] || continue
        [ "$(owner "$e")" = "$me_uid" ] || continue
        case "${e##*/}" in
            session.*)
                [ -d "$e" ] && [ ! -L "$e" ] || continue
                if ! young "$e" "$DISK_SESSION_IDLE_MIN" && ! disk_in_use "$e" && ! disk_named "$e"; then
                    disk_reap "$e" "idle ${DISK_SESSION_IDLE_MIN} min"; continue
                fi
                for k in "$e"/* "$e"/.[!.]* "$e"/..?*; do
                    [ -e "$k" ] || [ -L "$k" ] || continue
                    disk_entry "$k"
                done
                ;;
            *) disk_entry "$e" ;;
        esac
    done
fi

while read -r tier kb kind id path; do
    [ -n "$path" ] || continue
    total=$((total + kb))
    if [ "$APPLY" = 0 ]; then
        printf 'REAP %-8s %8sK %s (dry-run)\n' "$kind" "$kb" "$path"
        continue
    fi
    if in_use "$path"; then
        printf 'SKIP %-8s %8sK %s (became active, kept)\n' "$kind" "$kb" "$path"
        continue
    fi
    if [ "$kind" != fixture ] && ! preserve "$path" "$id"; then
        printf 'SKIP %-8s %8sK %s (preserve failed, not reaped)\n' "$kind" "$kb" "$path"
        failed=$((failed+1)); continue
    fi
    if rm -rf -- "$path"; then
        printf 'REAP %-8s %8sK %s\n' "$kind" "$kb" "$path"; reaped=$((reaped+1))
    else
        printf 'SKIP %-8s %8sK %s (rm failed)\n' "$kind" "$kb" "$path"; failed=$((failed+1))
    fi
done <<EOF
$SORTED
EOF

# cache-break state is tiny and has no uuid dir: copy-only, never reaped
if [ "$APPLY" = 1 ] && [ "$SCOPED" = 0 ] && [ -d "$CLAUDE_ROOT" ]; then
    for f in "$CLAUDE_ROOT"/cache-break-state-*.json; do
        [ -f "$f" ] || continue
        id="${f##*/cache-break-state-}"; id="${id%.json}"
        dest="$ARCHIVE/$MONTH/cache-break/$id/${f##*/}"
        [ -f "$dest" ] && continue
        # a copy without a verified sha and a manifest row is removed, so the next run retries it
        if ! { mkdir -p "${dest%/*}" 2>/dev/null && cp -p "$f" "$dest" 2>/dev/null && sum="$(sha "$dest")" && [ -n "$sum" ] \
                && manifest_row "$f" "$dest" "$sum" "$(wc -c < "$dest" | tr -d ' ')" "$id" cache-break; }; then
            rm -f "$dest" 2>/dev/null
            printf 'SKIP cache-break %s (archive failed)\n' "$f"; failed=$((failed+1))
        fi
    done
fi

if [ "$APPLY" = 1 ]; then
    printf 'tmp-reap: reaped %d dir(s), %d skipped, %dK considered\n' "$reaped" "$failed" "$total"
    [ "$failed" -eq 0 ]
else
    printf 'tmp-reap: dry-run, %dK reapable (re-run with --apply to archive then reap)\n' "$total"
fi
