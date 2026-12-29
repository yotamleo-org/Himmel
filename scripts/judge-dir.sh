#!/usr/bin/env bash
# scripts/judge-dir.sh <PR> [suffix] [--head <sha>] - create a judge scratch dir
# <disk temp root>/claude-<uid>/j<PR>[a-z] (scripts/lib/himmel-tmp.sh) and write its holder file, so tmp-reap.sh can tell a
# live judge from a dead one. Prints the dir on stdout; exit 3 = no tree/, 4 = dir taken
# shellcheck disable=SC2015,SC2086  # A && B || C guards; positional split of /proc stat
set -uo pipefail

die() { [ "${2:-1}" = 4 ] && [ -n "${JUDGE_DIR_ONE:-}" ] || echo "judge-dir: $*" >&2; exit "${2:-1}"; }
DIR_ID="" PREFIX=t3 HEAD_SHA=""
case "${BASH_SOURCE[0]}" in */*) _jd_dir="${BASH_SOURCE[0]%/*}" ;; *) _jd_dir=. ;; esac
if [ "${1:-}" = "--t3" ]; then
    [ "$#" -eq 2 ] || die "usage: judge-dir.sh --t3 <thread-id>" 2
    DIR_ID="$2"
    # shellcheck source=lib/t3-thread-id.sh
    # shellcheck disable=SC1091
    . "$_jd_dir/lib/t3-thread-id.sh" 2>/dev/null || die "cannot read lib/t3-thread-id.sh"
    t3_thread_id_ok "$DIR_ID" || die "T3 thread id must start with an alphanumeric character, be 1-256 chars of [A-Za-z0-9._:-] or %XX and contain no '..' or encoded . / \\ NUL, got [$DIR_ID]" 2
    PR="" SUF=""
elif [ "${1:-}" = --branch ]; then
    [ "$#" -ge 2 ] && [ "$#" -le 3 ] || die "usage: judge-dir.sh --branch <name> [suffix]" 2
    DIR_ID=$2 PREFIX=b SUF=${3:-}
    case "$DIR_ID" in ''|-*|*[!A-Za-z0-9._/-]*|*..*|/*|*/) die "invalid branch" 2 ;; esac
    case "$SUF" in ''|[a-z]) ;; *) die "suffix must be one letter a-z" 2 ;; esac
else
    usage="usage: judge-dir.sh <PR-number> [suffix a-z] [--head <40-hex sha>] | --t3 <thread-id> | --branch <name> [suffix a-z]"
    [ "$#" -ge 1 ] || die "$usage" 2
    PR="$1"; SUF=""; shift
    if [ "$#" -gt 0 ] && [ "$1" != --head ]; then SUF="$1"; shift; fi
    if [ "$#" -gt 0 ]; then
        [ "$#" -eq 2 ] && [ "$1" = --head ] || die "$usage" 2
        HEAD_SHA="$2"
        case "$HEAD_SHA" in *[!0-9a-f]*) die "--head takes a 40-hex sha, got [$HEAD_SHA]" 2 ;; esac
        [ "${#HEAD_SHA}" -eq 40 ] || die "--head takes a 40-hex sha, got [$HEAD_SHA]" 2
    fi
    case "$PR" in ''|*[!0-9]*) die "PR must be a number, got [$PR]" 2 ;; esac
    case "$SUF" in ''|[a-z]) ;; *) die "suffix must be one letter a-z, got [$SUF]" 2 ;; esac
    if [ -n "$HEAD_SHA" ] && [ -z "$SUF" ] && [ -z "${JUDGE_DIR_ONE:-}" ]; then
        for s in '' {a..z}; do
            JUDGE_DIR_ONE=1 bash "${BASH_SOURCE[0]}" "$PR" $s --head "$HEAD_SHA"
            rc=$?
            [ "$rc" -eq 4 ] || exit "$rc"
        done
        die "every j$PR suffix is taken"
    fi
fi

SESSIONS="${TMP_REAP_SESSIONS_DIR:-$HOME/.claude/sessions}"
if [ -n "${TMP_REAP_TMP_ROOT:-}" ]; then
    SCRATCH_ROOT="$TMP_REAP_TMP_ROOT/claude-$(id -u)"
else
    # shellcheck source=lib/himmel-tmp.sh
    # shellcheck disable=SC1091
    { [ -r "$_jd_dir/lib/himmel-tmp.sh" ] && . "$_jd_dir/lib/himmel-tmp.sh"; } 2>/dev/null \
        || die "cannot read lib/himmel-tmp.sh"
    SCRATCH_ROOT="$(himmel_judge_scratch_root)" || die "no disk temp root: scripts/lib/himmel-tmp.sh refused it (a RAM-backed or unreadable-type filesystem, or a HIMMEL_TMP_ROOT that is not an absolute plain disk path); set HIMMEL_TMP_ROOT to a directory on disk and run judge-dir.sh again"
fi
if [ -n "$DIR_ID" ]; then
    id_hash="$(printf '%s' "$DIR_ID" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null; } | cut -d' ' -f1 | cut -c1-16)"
    [ "${#id_hash}" -eq 16 ] || die "cannot hash judge directory id (sha256sum/shasum missing)" 1
    id_pre="$(printf '%s' "$DIR_ID" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9' '-' | sed -E 's/^-+//; s/-+$//; s/-+/-/g' | cut -c1-16)"
    id_pre="${id_pre%-}"
    [ -n "$id_pre" ] || id_pre="thread"
    DIR="$SCRATCH_ROOT/$PREFIX-${id_pre}-${id_hash}$SUF"
else
    DIR="$SCRATCH_ROOT/j$PR$SUF"
fi

pstart() {
    local s
    if ! s="$(cat "/proc/$1/stat" 2>/dev/null)"; then
        s="$(TZ=UTC0 LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null)" || return 1
        [ -n "$s" ] || return 1
        printf '%s\n' "$s" | tr -s ' ' '_'
        return
    fi
    s="${s##*) }"
    set -f; set -- $s; set +f
    [ "$#" -ge 20 ] || return 1
    shift 19
    echo "$1"
}
ppid_of() {
    local s
    if ! s="$(cat "/proc/$1/stat" 2>/dev/null)"; then
        s="$(ps -o ppid= -p "$1" 2>/dev/null | tr -d '[:space:]')" || return 1
        [ -n "$s" ] || return 1
        echo "$s"
        return
    fi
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

holder=""; p="$PPID"; n=0
while [ -n "$p" ] && [ "$p" -gt 1 ] && [ "$n" -lt 32 ]; do
    if [ -f "$SESSIONS/$p.json" ]; then holder="$p"; break; fi
    if [ -n "$DIR_ID" ]; then
        case "$(pcomm_of "$p" 2>/dev/null || true)" in
            agy|codex|copilot|cursor|grok|t3code) holder="$p"; break ;;
        esac
    fi
    p="$(ppid_of "$p")" || break
    n=$((n+1))
done
[ -n "$holder" ] || holder="-"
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
if [ -n "$DIR_ID" ]; then
    [ "$dir_mode" = 700 ] || die "refusing $DIR: not a 0700 directory this uid owns"
fi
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
if [ -s "$DIR/.holder" ]; then
    read -r op os < "$DIR/.holder" 2>/dev/null
    case "$op" in ''|*[!0-9]*) ;; *)
        [ "$op" != "$holder" ] && [ "$os" != "-" ] && [ "$(pstart "$op")" = "$os" ] \
            && die "$DIR is held by live pid $op; use another suffix" 4
    ;; esac
    if [ "$op" = "$holder" ] && [ "$os" != "-" ] && [ "$os" = "$start" ]; then
        for f in "$DIR"/* "$DIR"/.[!.]* "$DIR"/..?*; do
            [ -e "$f" ] || [ -L "$f" ] || continue
            case "${f##*/}" in .holder|.lock|.lock.d) continue ;; esac
            die "$DIR is already in use by this holder (has contents); use another suffix" 4
        done
    fi
fi
[ -f "$DIR/.verdict-written" ] && [ ! -L "$DIR/.verdict-written" ] \
    && die "$DIR already released by a written verdict; use another suffix" 4
[ -z "${JUDGE_DIR_TEST_SLEEP:-}" ] || sleep "$JUDGE_DIR_TEST_SLEEP"
if [ -n "$HEAD_SHA" ]; then
    [ ! -e "$DIR/tree" ] && [ ! -L "$DIR/tree" ] || die "$DIR/tree already exists; use another suffix" 4
fi
printf '%s %s\n' "$holder" "$start" > "$DIR/.holder" 2>/dev/null || die "cannot write $DIR/.holder"
[ -s "$DIR/.holder" ] || die "holder file empty: $DIR/.holder"
if [ -n "$HEAD_SHA" ]; then
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    rm -f "$DIR/no-tree.txt" || die "cannot clear $DIR/no-tree.txt"
    no_tree() {
        rm -rf "$DIR/tree" "$DIR/.index"
        [ ! -e "$DIR/tree" ] && [ ! -L "$DIR/tree" ] || die "$1, and cannot clear the partial $DIR/tree; run judge-dir.sh $PR <suffix> without --head for a dir"
        (set -C; printf '%s\n' "$1" > "$DIR/no-tree.txt") || die "$1, and cannot write $DIR/no-tree.txt"
        printf '%s\n' "$DIR"
        die "$1; no tree/, but the dir above is yours: save a NO-GO there" 3
    }
    git -C "$_jd_dir/.." cat-file -e "$HEAD_SHA^{commit}" 2>/dev/null || no_tree "no commit $HEAD_SHA here: run git fetch origin, then judge-dir.sh again"
    { mkdir "$DIR/tree" \
        && GIT_INDEX_FILE="$DIR/.index" git -C "$_jd_dir/.." read-tree "$HEAD_SHA" \
        && GIT_INDEX_FILE="$DIR/.index" git -C "$_jd_dir/.." -c core.autocrlf=false checkout-index -a --prefix="$DIR/tree/"; } >&2 \
        || no_tree "cannot unpack $HEAD_SHA into $DIR/tree"
    rm -f "$DIR/.index"
fi
printf '%s\n' "$DIR"
