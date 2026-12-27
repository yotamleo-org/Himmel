#!/usr/bin/env bash
# evidence: three path lookups share one readlink capability check at load and resolve a symlink, parent and missing tail correctly
# verify: feature
# mutate: scripts/hooks/lib/resolve-path.sh::root="$(readlink -m -- / 2>/dev/null)"
# not-shown: the separate failed and unexpected probe replies in scripts/hooks/test-resolve-path.sh
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() {
    echo "setup: $1"
    if [ -n "${scratch:-}" ] && [ -s "$scratch/err" ]; then
        tail -n 5 "$scratch/err" | while IFS= read -r line; do
            line=${line//"$scratch"/<scratch>}
            case "$line" in
                *': Permission denied'|*': No such file or directory'|*': No space left on device'|*': Read-only file system'|*': File exists'|*': command not found') echo "${line##*: }" ;;
                *) echo 'diagnostic withheld' ;;
            esac
        done
    fi
    exit 2
}

[ -n "${TMPDIR:-}" ] || setup 'missing scratch root'
scratch="$(mktemp -d "${TMPDIR:?}/paths.XXXXXX" 2>/dev/null)" || setup 'cannot make scratch folder' # prim-ok: recorder supplies a private scratch root
trap 'rm -rf "$scratch"' EXIT
exec 2>"$scratch/err" || setup 'cannot capture diagnostics'
base="$(cd "$scratch" && pwd -P)" || setup 'cannot resolve scratch folder'
mkdir "$base/bin" "$base/real dir" "$base/real dir/sub" || setup 'cannot make directories'
ln -s 'real dir/sub' "$base/alias" || setup 'cannot make symlink'
real_readlink="$(type -P readlink)" || setup 'missing readlink'
calls="$base/calls"
cat > "$base/bin/readlink" <<'FORWARD' || setup 'cannot write counter'
#!/bin/sh
set -u
if [ "$#" = 3 ] && [ "$1" = -m ] && [ "$2" = -- ] && [ "$3" = / ]; then
    mark=p
elif [ "${1:-}" = -m ]; then
    mark=m
else
    mark=w
fi
printf %s "$mark" >> "$calls" || exit 2
exec "$real_readlink" "$@"
FORWARD
chmod +x "$base/bin/readlink" || setup 'cannot enable counter'
export PATH="$base/bin:$PATH" calls real_readlink
target="$(readlink -- "$base/alias")" || setup 'cannot read symlink'
[ "$target" = 'real dir/sub' ] && [ "$(<"$calls")" = w ] || setup 'counter did not forward readlink'
: > "$calls" || setup 'cannot reset counter'

# shellcheck source=scripts/hooks/lib/resolve-path.sh
. scripts/hooks/lib/resolve-path.sh || setup 'cannot load path library'
loaded="$(cat "$calls")" || setup 'cannot read load count'
first="$(hook_resolve_m "$base/alias/missing")" || fail 'missing tail lookup failed'
second="$(hook_resolve_m "$base/alias/../leaf")" || fail 'parent lookup failed'
third="$(hook_resolve_m "$base/alias/./file")" || fail 'symlink lookup failed'
seen="$(cat "$calls")" || setup 'cannot read total count'
[ "$first" = "$base/real dir/sub/missing" ] || fail 'wrong missing tail'
[ "$second" = "$base/real dir/leaf" ] || fail 'wrong parent'
[ "$third" = "$base/real dir/sub/file" ] || fail 'wrong symlink target'
echo 'All three paths resolved correctly'
[ "$loaded" = p ] || fail 'expected one capability check on load'
case "$seen" in
    pmmm) echo 'One check and three native lookups' ;;
    pwww) echo 'One check and three component walks' ;;
    *) fail 'expected one check shared by three lookups' ;;
esac
echo 'EVIDENCE-CLAIM holds'
