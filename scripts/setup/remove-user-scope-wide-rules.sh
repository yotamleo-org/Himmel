#!/usr/bin/env bash
# scripts/setup/remove-user-scope-wide-rules.sh — remove wide user-scope permissions moved into himmel scope.
# Platform: bash 3.2+, jq 1.6+, git.
# Exit: 0 done or nothing to remove; 2 refused with nothing more changed.
set -u

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
remove-user-scope-wide-rules.sh — remove wide user-scope permissions and stale
skill entries moved into himmel scope.

WARNING: Edits settings.json and moves skill entries under ~/.claude,
~/.claude-codex, ~/.claude-deepseek, ~/.claude-openrouter, and ~/.agents.
Run in your own shell with the fleet idle. Every touched file is copied and
every removed dir/link is moved into
<HIMMEL_TMP_ROOT>/user-scope-wide-rules/backup/<UTC>/ first.

Usage:
  bash scripts/setup/remove-user-scope-wide-rules.sh

Behaviour:
  - Removes 15 exact-match allow rules and env ARMAUTOMERGE from each profile's
    settings.json.
  - Moves find-skills, .trash, and dangling non-dot symlinks out of each
    profile's skills dir, plus ~/.agents/skills/find-skills and its entry in
    ~/.agents/.skill-lock.json.
  - Skips deep-research and synced entries, and does not iterate
    ~/.claude-graphify as a profile (a listed profile's skills dir linked into
    ~/.claude-graphify is still followed).
  - Prints "nothing to remove: user scope already clean" when already clean.

Environment:
  HIMMEL_TMP_ROOT  Disk path root for backups (used if default root is refused).

Exit codes:
  0  done or nothing to remove
  2  refused (running as root, HOME unset/invalid/not owned by user, missing jq,
     outside a himmel checkout, target symlink/outside HOME/not one JSON object,
     existing backup dir, or file changed during run)
EOF
        exit 0 ;;
esac

die() { printf 'remove-user-scope-wide-rules: %s\n' "$2" >&2; exit "$1"; }
hash_of() {
    local real
    [ ! -L "$1" ] || { printf 'remove-user-scope-wide-rules: %s is a symlink\n' "$1" >&2; return 1; }
    real="$(cd "${1%/*}" 2>/dev/null && pwd -P)/${1##*/}" || return 1
    case "$real" in "$H_REAL"/*) ;; *) printf 'remove-user-scope-wide-rules: %s resolves outside %s\n' "$1" "$H" >&2; return 1 ;; esac
    if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$real"; else shasum -a 256 < "$real"; fi
}

[ "$(id -u)" != 0 ] || die 2 "refusing to run as root"
[ -n "${HOME:-}" ] || die 2 "HOME is unset"
[ -d "$HOME" ] || die 2 "HOME is not a directory: $HOME"
[ -O "$HOME" ] || die 2 "HOME is not owned by the running user: $HOME"
command -v jq >/dev/null 2>&1 || die 2 "jq is required"
H="${HOME%/}"
H_REAL="$(cd "$H" && pwd -P)" || die 2 "cannot resolve HOME: $HOME"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || die 2 "cannot resolve the script dir"
common="$(git -C "$here" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || die 2 "not inside a himmel checkout"
P="${common%/.git}"
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$here/../lib/himmel-tmp.sh" || die 2 "cannot load scripts/lib/himmel-tmp.sh"

TARGETS=(
    "Bash(gh api graphql:*)"
    "Bash(kill:*)"
    "Bash(qmd *)"
    "Bash(qmd:*)"
    "Bash(rtk *)"
    "Bash(gh pr comment:*)"
    "Bash(bash $P/scripts/handover/chief-kit/go.sh:*)"
    "Bash(bash $P/scripts/handover/chief-kit/go.sh --fix-main-red:*)"
    "Bash(bash scripts/quiet-run.sh * -- bash scripts/git/test-restore-to-head.sh)"
    "Bash(bash scripts/cr/clear-cr-marker.sh:*)"
    "Bash(bash scripts/cr/clear-review-marker.sh:*)"
    "Bash(bash scripts/cr/review-round.sh defer:*)"
    "Bash(bash scripts/handover/merge-on-green.sh:*)"
    "Bash(bash scripts/hermes/dispatch-trusted.sh:*)"
    "Bash(VBOXMANAGE_PATH=/usr/bin/VBoxManage bash scripts/vm/provenance-roundtrip.sh:*)"
)
PROFILES=(.claude .claude-codex .claude-deepseek .claude-openrouter)
LOCK="$H/.agents/.skill-lock.json"

# shellcheck disable=SC2016 # a jq program: $r and $ARGS are jq variables
IS_TARGET='def target: . as $r | any($ARGS.positional[]; . == $r);'
FOUND="$IS_TARGET"'(if (.permissions.allow | type) == "array" then .permissions.allow[] | select(target) | "allow \(.)" else empty end),
    (if (.env | type) == "object" and (.env | has("ARMAUTOMERGE")) then "env ARMAUTOMERGE" else empty end)'
STRIP="$IS_TARGET"'(if (.permissions.allow | type) == "array" then .permissions.allow |= map(select(target | not)) else . end)
    | (if (.env | type) == "object" then .env |= del(.ARMAUTOMERGE) else . end)'
ALLOW_N='if (.permissions.allow | type) == "array" then .permissions.allow | length else 0 end'
LOCK_FOUND='(.skills | type) == "object" and (.skills | has("find-skills"))'

JF=() JH=() JW=()
MOVES=()
one_json_object() { jq -se 'length == 1 and (.[0] | type == "object")' "$1" >/dev/null 2>&1; }
for prof in "${PROFILES[@]}"; do
    f="$H/$prof/settings.json"
    [ ! -L "$f" ] || die 2 "$f is a symlink: edit the file it points to by hand"
    if [ ! -f "$f" ]; then
        printf 'skip: %s absent\n' "$f"
        continue
    fi
    h="$(hash_of "$f")" || die 2 "cannot read $f"
    one_json_object "$f" || die 2 "not one valid JSON object: $f"
    found="$(jq -r "$FOUND" "$f" --args "${TARGETS[@]}")" || die 2 "cannot read $f"
    if [ -n "$found" ]; then
        JF+=("$f") JH+=("$h") JW+=("settings")
    fi
done
[ ! -L "$LOCK" ] || die 2 "$LOCK is a symlink: edit the file it points to by hand"
if [ -f "$LOCK" ]; then
    h="$(hash_of "$LOCK")" || die 2 "cannot read $LOCK"
    one_json_object "$LOCK" || die 2 "not one valid JSON object: $LOCK"
    lock_found="$(jq -r "$LOCK_FOUND" "$LOCK")" || die 2 "cannot read $LOCK"
    if [ "$lock_found" = true ]; then
        JF+=("$LOCK") JH+=("$h") JW+=("lock")
    fi
fi
dir_in_home() {
    local real
    real="$(cd "$1" 2>/dev/null && pwd -P)" || return 1
    case "$real" in "$H_REAL"/*) printf '%s\n' "$real"; return 0 ;; esac
    return 1
}
MOVE_KEYS=$'\n'
queue_move() {
    local key="$2/${1##*/}"
    case "$MOVE_KEYS" in *$'\n'"$key"$'\n'*) return 0 ;; esac
    MOVE_KEYS="$MOVE_KEYS$key"$'\n'
    MOVES+=("$1")
}
for prof in "${PROFILES[@]}"; do
    d="$H/$prof/skills"
    [ -d "$d" ] || continue
    d_real="$(dir_in_home "$d")" || die 2 "$d resolves outside $HOME"
    for e in "$d/find-skills" "$d/.trash" "$d"/*; do
        name="${e##*/}"
        case "$name" in deep-research|synced) continue ;; esac
        if [ "$name" = find-skills ] || [ "$name" = .trash ]; then
            [ -e "$e" ] || [ -L "$e" ] || continue
        else
            [ -L "$e" ] && [ ! -e "$e" ] || continue
        fi
        queue_move "$e" "$d_real"
    done
done
if [ -e "$H/.agents/skills/find-skills" ] || [ -L "$H/.agents/skills/find-skills" ]; then
    a_real="$(dir_in_home "$H/.agents/skills")" || die 2 "$H/.agents/skills resolves outside $HOME"
    queue_move "$H/.agents/skills/find-skills" "$a_real"
fi

checks() {
    printf 'check: bash %s/scripts/himmel-doctor.sh --only C122\n' "$P"
    printf 'check: bash %s/scripts/himmel-doctor.sh --only C123\n' "$P"
}

if [ "${#JF[@]}" -eq 0 ] && [ "${#MOVES[@]}" -eq 0 ]; then
    echo "nothing to remove: user scope already clean"
    checks
    exit 0
fi

root="$(himmel_tmp_root)" || die 2 "the himmel temp root is refused; set HIMMEL_TMP_ROOT to a disk path"
(umask 077 && mkdir -p "$root/user-scope-wide-rules/backup") || die 2 "cannot make $root/user-scope-wide-rules/backup"
B="$root/user-scope-wide-rules/backup/$(date -u +%Y%m%dT%H%M%SZ)"
(umask 077 && mkdir "$B" 2>/dev/null) || die 2 "backup dir exists or cannot be made: $B"
for f in ${JF[@]+"${JF[@]}"}; do
    rel="${f#"$H"/}"
    if ! { mkdir -p "$B/${rel%/*}" && cp -p "$f" "$B/$rel"; }; then die 2 "cannot back up $f into $B"; fi
done
for e in ${MOVES[@]+"${MOVES[@]}"}; do
    rel="${e#"$H"/}"
    if ! { mkdir -p "$B/${rel%/*}" && mv "$e" "$B/$rel"; }; then die 2 "cannot move $e into $B"; fi
    printf 'removed %s from %s\n' "${e##*/}" "${e%/*}"
done

for i in ${JF[@]+"${!JF[@]}"}; do
    f="${JF[$i]}"
    tmp="$(mktemp "${f%/*}/.${f##*/}.XXXXXX")" || die 2 "cannot write beside $f"
    cp -p "$f" "$tmp" || { rm -f "$tmp"; die 2 "cannot write beside $f"; }
    if [ "${JW[$i]}" = lock ]; then
        jq '.skills |= del(.["find-skills"])' "$f" > "$tmp" || { rm -f "$tmp"; die 2 "cannot rewrite $f"; }
        lines="skills.find-skills"
    else
        lines="$(jq -r "$FOUND" "$f" --args "${TARGETS[@]}")" || { rm -f "$tmp"; die 2 "cannot read $f"; }
        jq "$STRIP" "$f" --args "${TARGETS[@]}" > "$tmp" || { rm -f "$tmp"; die 2 "cannot rewrite $f"; }
    fi
    if [ "$(hash_of "$f")" != "${JH[$i]}" ]; then
        rm -f "$tmp"
        die 2 "$f changed while this ran; nothing more is written (backup: $B)"
    fi
    before="$(jq -r "$ALLOW_N" "$f")"
    mv "$tmp" "$f" || { rm -f "$tmp"; die 2 "cannot replace $f"; } # prim-ok: keeps the file's own mode, which atomic_write drops, and the hash re-check sits between write and swap
    while IFS= read -r line; do
        [ -n "$line" ] && printf 'removed %s from %s\n' "${line#allow }" "$f"
    done <<EOF
$lines
EOF
    [ "${JW[$i]}" = lock ] || printf 'before %s after %s allow rules: %s\n' "$before" "$(jq -r "$ALLOW_N" "$f")" "$f"
done

printf 'backup: %s\n' "$B"
checks
