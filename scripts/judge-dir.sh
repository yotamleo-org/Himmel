#!/usr/bin/env bash
# scripts/judge-dir.sh <PR> [suffix] - create a judge scratch dir
# <disk temp root>/claude-<uid>/j<PR>[a-z] (scripts/lib/himmel-tmp.sh) and write its holder file, so tmp-reap.sh can tell a
# live judge from a dead one. Prints the dir on stdout; on ANY failure prints
# nothing on stdout, a reason on stderr, and exits non-zero.
# scripts/judge-dir.sh --t3 <thread-id> - create a collision-resistant T3 judge
# scratch dir <disk temp root>/claude-<uid>/t3-<prefix16>-<sha256-16> under the
# same uid-owned 0700 scratch root, with T3-aware .holder tracking.
#   .holder = "<pid> <starttime>": pid = the nearest ancestor with a
#   ~/.claude/sessions/<pid>.json or a T3/provider process (t3code, agy, codex,
#   copilot, cursor, grok; none found: "-", unknown),
#   starttime = /proc/<pid>/stat field 22, or "-" when /proc is
#   unreadable (macOS): tmp-reap reads that as unknown, never as dead.
# Overrides (tests): TMP_REAP_TMP_ROOT (replaces the disk temp root), HIMMEL_TMP_ROOT, TMP_REAP_SESSIONS_DIR,
# JUDGE_DIR_TEST_SLEEP (seconds to sleep between the holder check and the holder write,
# to force the interleave deterministically).
# Platform guard: POSIX bash 3.2+.
# shellcheck disable=SC2015,SC2086  # A && B || C guards; positional split of /proc stat
set -uo pipefail

die() { echo "judge-dir: $*" >&2; exit "${2:-1}"; }
T3_THREAD=""
if [ "${1:-}" = "--t3" ]; then
    [ "$#" -eq 2 ] || die "usage: judge-dir.sh --t3 <thread-id>" 2
    T3_THREAD="$2"
    case "$T3_THREAD" in
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._:-]*|*..*) die "T3 thread id must start with an alphanumeric character, be 1-128 chars of [A-Za-z0-9._:-] and contain no '..', got [$T3_THREAD]" 2 ;;
    esac
    [ "${#T3_THREAD}" -le 128 ] || die "T3 thread id exceeds 128 chars" 2
    PR="" SUF=""
else
    [ "$#" -ge 1 ] && [ "$#" -le 2 ] || die "usage: judge-dir.sh <PR-number> [suffix a-z] | --t3 <thread-id>" 2
    PR="$1"; SUF="${2:-}"
    case "$PR" in ''|*[!0-9]*) die "PR must be a number, got [$PR]" 2 ;; esac
    case "$SUF" in ''|[a-z]) ;; *) die "suffix must be one letter a-z, got [$SUF]" 2 ;; esac
fi

SESSIONS="${TMP_REAP_SESSIONS_DIR:-$HOME/.claude/sessions}"
if [ -n "${TMP_REAP_TMP_ROOT:-}" ]; then
    SCRATCH_ROOT="$TMP_REAP_TMP_ROOT/claude-$(id -u)"
else
    # shellcheck source=lib/himmel-tmp.sh
    # shellcheck disable=SC1091
    { [ -r "${BASH_SOURCE[0]%/*}/lib/himmel-tmp.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/himmel-tmp.sh"; } 2>/dev/null \
        || die "cannot read lib/himmel-tmp.sh"
    SCRATCH_ROOT="$(himmel_judge_scratch_root)" || die "no disk temp root: scripts/lib/himmel-tmp.sh refused it (a RAM-backed or unreadable-type filesystem, or a HIMMEL_TMP_ROOT that is not an absolute plain disk path); set HIMMEL_TMP_ROOT to a directory on disk and run judge-dir.sh again"
fi
if [ -n "$T3_THREAD" ]; then
    t3_hash="$(printf '%s' "$T3_THREAD" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null; } | cut -d' ' -f1 | cut -c1-16)"
    [ "${#t3_hash}" -eq 16 ] || die "cannot hash T3 thread id (sha256sum/shasum missing)" 1
    t3_pre="$(printf '%s' "$T3_THREAD" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9' '-' | sed -E 's/^-+//; s/-+$//; s/-+/-/g' | cut -c1-16)"
    t3_pre="${t3_pre%-}"
    [ -n "$t3_pre" ] || t3_pre="thread"
    DIR="$SCRATCH_ROOT/t3-${t3_pre}-${t3_hash}"
else
    DIR="$SCRATCH_ROOT/j$PR$SUF"
fi

# /proc/<pid>/stat field 22 (after the last ')'), empty when unreadable
pstart() {
    local s
    s="$(cat "/proc/$1/stat" 2>/dev/null)" || return 1
    s="${s##*) }"
    set -f; set -- $s; set +f
    [ "$#" -ge 20 ] || return 1
    shift 19
    echo "$1"
}
ppid_of() { # parent pid, empty when unreadable
    local s
    s="$(cat "/proc/$1/stat" 2>/dev/null)" || return 1
    s="${s##*) }"
    set -f; set -- $s; set +f
    [ "$#" -ge 2 ] || return 1
    echo "$2"
}

pcomm_of() {
    local c
    c="$(ps -o comm= -p "$1" 2>/dev/null | tr -d '[:space:]')" || return 1
    printf '%s\n' "${c##*/}"
}

# nearest ancestor that is a registered claude session (or, for --t3, a T3/provider process); else "-"
holder=""; p="$PPID"; n=0
while [ -n "$p" ] && [ "$p" -gt 1 ] && [ "$n" -lt 32 ]; do
    if [ -f "$SESSIONS/$p.json" ]; then holder="$p"; break; fi
    if [ -n "$T3_THREAD" ]; then
        case "$(pcomm_of "$p" 2>/dev/null || true)" in
            agy|codex|copilot|cursor|grok|t3code) holder="$p"; break ;;
        esac
    fi
    p="$(ppid_of "$p")" || break
    n=$((n+1))
done
[ -n "$holder" ] || holder="-"   # no session ancestor: unknown (kept by the 6 h floor), never the short-lived parent shell
start="$(pstart "$holder")" || start="-"
[ -n "$start" ] || start="-"

if [ ! -e "$SCRATCH_ROOT" ] && [ ! -L "$SCRATCH_ROOT" ]; then
    { (umask 077; mkdir -p "${SCRATCH_ROOT%/*}") && { { mkdir -m 700 "$SCRATCH_ROOT" && chmod g-s "$SCRATCH_ROOT"; } || [ -d "$SCRATCH_ROOT" ]; }; } 2>/dev/null || die "cannot create $SCRATCH_ROOT"
fi
root_mode="$(stat -c %a "$SCRATCH_ROOT" 2>/dev/null || stat -f %Lp "$SCRATCH_ROOT" 2>/dev/null)" || root_mode=""  # swallow-ok: an unread mode is not 700, so the root is refused below
[ -d "$SCRATCH_ROOT" ] && [ ! -L "$SCRATCH_ROOT" ] && [ -O "$SCRATCH_ROOT" ] && [ "$root_mode" = 700 ] || die "refusing $SCRATCH_ROOT: not a 0700 directory this uid owns"
if [ ! -e "$DIR" ] && [ ! -L "$DIR" ]; then
    { (umask 077; mkdir -m 700 "$DIR") && { ! command -v chmod >/dev/null 2>&1 || chmod g-s "$DIR"; }; } 2>/dev/null || [ -d "$DIR" ] || die "cannot create $DIR"
fi
dir_mode="$(stat -c %a "$DIR" 2>/dev/null || stat -f %Lp "$DIR" 2>/dev/null)" || dir_mode=""  # swallow-ok: an unread mode is not 700, so the dir is refused below
[ -d "$DIR" ] && [ -O "$DIR" ] && [ ! -L "$DIR" ] && [ ! -L "$DIR/.holder" ] || die "refusing $DIR: not ours or a symlink"
if [ -n "$T3_THREAD" ]; then
    [ "$dir_mode" = 700 ] || die "refusing $DIR: not a 0700 directory this uid owns"
fi
# the holder check and the holder write below are one critical section: two judges
# starting together on one PR and suffix must not both pass the check
if command -v flock >/dev/null 2>&1; then
    [ ! -L "$DIR/.lock" ] || die "refusing $DIR: .lock is a symlink"
    # prim-ok: bounded 10 s wait that dies naming the dir; with_lock waits unbounded and its lock ends with one command
    exec 9>"$DIR/.lock" && flock -x -w 10 9 || die "cannot lock $DIR"
else # no flock (macOS): an atomic mkdir is the lock, removed on every exit path  # prim-ok: bounded 10 s fallback, dies naming the stale dir
    n=0
    # prim-ok: bounded 10 s fallback; the lock must outlive this block, so with_lock cannot wrap it
    until mkdir "$DIR/.lock.d" 2>/dev/null; do
        n=$((n+1))
        [ "$n" -lt 100 ] || die "cannot lock $DIR: $DIR/.lock.d still held after 10 s (remove it if no judge is running)"
        sleep 0.1
    done
    trap 'rmdir "$DIR/.lock.d" 2>/dev/null' EXIT
fi
# a live judge of another process already holds this dir: pick another suffix
if [ -s "$DIR/.holder" ]; then
    read -r op os < "$DIR/.holder" 2>/dev/null
    case "$op" in ''|*[!0-9]*) ;; *)
        [ "$op" != "$holder" ] && [ "$os" != "-" ] && [ "$(pstart "$op")" = "$os" ] \
            && die "$DIR is held by live pid $op; use another suffix"
    ;; esac
    # the SAME live holder asking again (two in-process judges under one chief
    # share its pid) must not share a dir that already has contents: the first verdict's
    # release marker would delete the second judge's evidence. An empty dir is still reusable.
    if [ "$op" = "$holder" ] && [ "$os" != "-" ] && [ "$os" = "$start" ]; then
        for f in "$DIR"/* "$DIR"/.[!.]* "$DIR"/..?*; do
            [ -e "$f" ] || [ -L "$f" ] || continue
            case "${f##*/}" in .holder|.lock|.lock.d) continue ;; esac
            die "$DIR is already in use by this holder (has contents); use another suffix"
        done
    fi
fi
# a dir whose verdict is written is released to tmp-reap.sh and may be deleted at any
# moment; reusing it would race the reaper, so the caller picks another suffix instead
[ -f "$DIR/.verdict-written" ] && [ ! -L "$DIR/.verdict-written" ] \
    && die "$DIR already released by a written verdict; use another suffix"
[ -z "${JUDGE_DIR_TEST_SLEEP:-}" ] || sleep "$JUDGE_DIR_TEST_SLEEP"
printf '%s %s\n' "$holder" "$start" > "$DIR/.holder" 2>/dev/null || die "cannot write $DIR/.holder"
[ -s "$DIR/.holder" ] || die "holder file empty: $DIR/.holder"
printf '%s\n' "$DIR"
