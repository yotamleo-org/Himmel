#!/usr/bin/env bash
set -uo pipefail
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

usage() {
    cat <<'EOF'
refresh-worktree-plugins.sh [--path <dir>] [--check] [--status-only]

Resume-time clean-up for a linked worktree (its .git is a file). Looks only at the
@himmel project/local entries of installed_plugins.json recorded for <dir> (default $PWD):
  - behind the plugin's user-scope version: pruned (lock, timestamped backup, atomic
    write), so the next session falls through to the current user-scope install;
  - behind only the primary checkout's project entry (no user-scope install): reported
    STALE with the update command, never edited;
  - current or newer: left alone.
--check reports and writes nothing. --status-only prints only the token PRUNED and/or
STALE (no path, plugin id or backup name) and nothing for --check. Silent when there is nothing to do. Never calls
claude. A path with no entry exits before jq runs. A record that exists but cannot be read
exits 1 with a stderr diagnostic and changes nothing. Dotted-number versions compare
numerically; any other differing pair counts as behind.
Test seam: HIMMEL_INSTALLED_PLUGINS_JSON (default
${CLAUDE_CONFIG_DIR:-~/.claude}/plugins/installed_plugins.json). Needs jq.
EOF
}

ROOT=""
CHECK=0
STATUS=0
while [ $# -gt 0 ]; do
    case "$1" in
        --check) CHECK=1 ;;
        --status-only) STATUS=1 ;;
        --path)
            { [ $# -ge 2 ] && [ -n "$2" ]; } || { echo "refresh-worktree-plugins: --path needs a directory" >&2; exit 2; }
            case "$2" in -*) echo "refresh-worktree-plugins: --path needs a directory, not the option '$2' (spell a directory starting with - as ./<dir>)" >&2; exit 2 ;; esac
            ROOT="$2"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "refresh-worktree-plugins: unknown argument '$1'" >&2; exit 2 ;;
    esac
    shift
done

physdir() {
    local d="$1" out
    case "$d" in /*|./*|../*) ;; *) d="./$d" ;; esac
    [ -d "$d" ] || return 1
    out="$(CDPATH='' cd -P -- "$d" >/dev/null && pwd -P && printf x)" || return 1
    out="${out%x}"
    PHYS_OUT="${out%$'\n'}"
}

is_linked_worktree() {
    local g back
    [ -f "$ROOT/.git" ] || return 1
    g="$(cat -- "$ROOT/.git" && printf x)" || return 1
    g="${g%x}"
    g="${g%$'\n'}"
    g="${g%$'\r'}"
    case "$g" in 'gitdir: '?*) ;; *) return 1 ;; esac
    g="${g#gitdir: }"
    case "$g" in /*) ;; *) g="$ROOT/$g" ;; esac
    physdir "$g" || return 1
    g="$PHYS_OUT"
    case "$g" in /*/worktrees/*) ;; *) return 1 ;; esac
    case "${g##*/worktrees/}" in ''|*/*) return 1 ;; esac
    [ -f "$g/gitdir" ] && [ -f "$g/commondir" ] || return 1
    back="$(cat -- "$g/gitdir" && printf x)" || return 1
    back="${back%x}"
    back="${back%$'\n'}"
    back="${back%$'\r'}"
    case "$back" in */.git) ;; *) return 1 ;; esac
    back="${back%/.git}"
    case "$back" in /*) ;; *) back="$g/$back" ;; esac
    physdir "$back" || return 1
    [ "$PHYS_OUT" = "$ROOT" ] && [ "$PHYS_OUT" -ef "$ROOT" ]
}

json_plain() {
    local LC_ALL=C
    case "$1" in *[!\ -~]*|*[\"\\]*) return 1 ;; esac
}

[ -n "$ROOT" ] || ROOT="$PWD"
physdir "$ROOT" || exit 0
ROOT="$PHYS_OUT"
is_linked_worktree || exit 0
IPJSON="${HIMMEL_INSTALLED_PLUGINS_JSON:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json}"
case "$IPJSON" in /*|./*|../*) ;; *) IPJSON="./$IPJSON" ;; esac
unreadable() { echo "refresh-worktree-plugins: cannot read $IPJSON; no entry was checked or changed (fix its permissions, then rerun with --path for this worktree)" >&2; exit 1; }
if [ ! -f "$IPJSON" ]; then
    if [ -e "$IPJSON" ] || [ -L "$IPJSON" ]; then
        echo "refresh-worktree-plugins: $IPJSON is not a regular file; no entry was checked or changed" >&2
        exit 1
    fi
    ancestor="${IPJSON%/*}"; [ -n "$ancestor" ] || ancestor=/
    while [ ! -d "$ancestor" ]; do
        if [ -e "$ancestor" ] || [ -L "$ancestor" ]; then
            echo "refresh-worktree-plugins: $ancestor, on the path to $IPJSON, is not a directory (or is a looping or dangling link); no entry was checked or changed" >&2
            exit 1
        fi
        case "$ancestor" in /|.|..) break ;; esac
        next="${ancestor%/*}"; [ "$next" != "$ancestor" ] || next=.
        ancestor="$next"
    done
    [ -d "$ancestor" ] && [ ! -x "$ancestor" ] && unreadable
    exit 0
fi
[ -r "$IPJSON" ] || unreadable
if json_plain "$ROOT"; then
    grep -qF -- "$ROOT" "$IPJSON"; grc=$?
    [ "$grc" -le 1 ] || unreadable
    [ "$grc" -eq 0 ] || exit 0
fi

command -v jq >/dev/null 2>&1 || { echo "refresh-worktree-plugins: jq is required" >&2; exit 1; }
# shellcheck source=../lib/prim.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/prim.sh" || { echo "refresh-worktree-plugins: cannot load scripts/lib/prim.sh" >&2; exit 1; }

PRIMARY=""
common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && PRIMARY="$(dirname "$common")"

# shellcheck disable=SC2016
JQ_DEFS='
def isnum: type == "string" and test("^[0-9]+(\\.[0-9]+)*$");
def behind($v; $r): if ($v | isnum) and ($r | isnum)
    then ($v | split(".") | map(tonumber)) < ($r | split(".") | map(tonumber))
    else $v != $r end;
def refof($arr):
    ($arr | map(select(.scope == "user")) | first // null) as $u
    | ($arr | map(select(.scope == "project" and .projectPath == $primary)) | first // null) as $p
    | if $u then {v: $u.version, s: "user"} elif $p then {v: $p.version, s: "primary"} else null end;
def stale($e; $r): $r != null and ($e.scope == "project" or $e.scope == "local")
    and $e.projectPath == $root and behind($e.version; $r.v);
'

detect() {
    jq -r --arg root "$ROOT" --arg primary "$PRIMARY" "$JQ_DEFS"'
        .plugins | to_entries[] | select(.key | endswith("@himmel")) | .key as $id
        | refof(.value) as $r | .value[] | select(stale(.; $r))
        | [$id, .scope, .version, $r.v, $r.s] | @tsv' -- "$IPJSON"
}

pruned_ids() {
    printf '%s\n' "$1" | awk -F'\t' '$5 == "user" {printf "%s%s", (n++ ? ", " : ""), $1}'
}

prune_locked() {
    local rows ids new_json bak sum0
    sum0="$(cksum < "$IPJSON")" || return 1
    rows="$(detect)" || return 1
    ids="$(pruned_ids "$rows")"
    [ -n "$ids" ] || return 0
    bak="$IPJSON.bak-$(date +%Y%m%d-%H%M%S)-$$"
    cp -p -- "$IPJSON" "$bak" || return 1
    new_json="$(jq --arg root "$ROOT" --arg primary "$PRIMARY" "$JQ_DEFS"'
        .plugins |= with_entries(
            if (.key | endswith("@himmel")) then
                refof(.value) as $r
                | if ($r != null and $r.s == "user") then .value |= map(select(stale(.; $r) | not)) else . end
            else . end)' -- "$IPJSON")" && [ -n "$new_json" ] || return 1
    [ "$(cksum < "$IPJSON")" = "$sum0" ] || return 1
    printf '%s\n' "$new_json" | atomic_write "$IPJSON" || return 1
    if [ "$STATUS" -eq 1 ]; then echo PRUNED; return 0; fi
    printf '[refresh-worktree-plugins] pruned stale project-scope entries for %s (the user-scope install applies from the next session): %s (backup %s)\n' "$ROOT" "$ids" "$bak"
}

rows="$(detect)" || { echo "refresh-worktree-plugins: cannot read the plugins in $IPJSON" >&2; exit 1; }
[ -n "$rows" ] || exit 0

stale_said=0
while IFS=$'\t' read -r id sc v rv rs; do
    [ "$rs" = primary ] || continue
    if [ "$STATUS" -eq 1 ]; then
        [ "$stale_said" -eq 1 ] || [ "$CHECK" -eq 1 ] || echo STALE
        stale_said=1
        continue
    fi
    printf '[refresh-worktree-plugins] STALE %s %s is behind %s (no user-scope install); run in %s: claude plugin update %s --scope %s\n' "$id" "$v" "$rv" "$ROOT" "$id" "$sc"
done <<< "$rows"

ids="$(pruned_ids "$rows")"
[ -n "$ids" ] || exit 0
if [ "$CHECK" -eq 1 ]; then
    [ "$STATUS" -eq 1 ] && exit 0
    printf '[refresh-worktree-plugins] would prune stale project-scope entries for %s: %s\n' "$ROOT" "$ids"
    exit 0
fi
with_lock "$IPJSON.lock" prune_locked || { echo "refresh-worktree-plugins: could not prune $IPJSON; the record was not replaced" >&2; exit 1; }
