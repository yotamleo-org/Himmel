#!/usr/bin/env bash
# Promise: Repeated guard lookups share one capability check and keep the same resolved paths.
set -uo pipefail

hooks="$(cd "$(dirname "$0")" && pwd)" || exit 1
. "$hooks/../lib/prim.sh"
scratch="$(tmpdir)" || exit 1
trap 'rm -rf "$scratch"' EXIT
base="$(cd "$scratch" && pwd -P)" || exit 1
mkdir -p "$base/bin" "$base/real dir/sub" || exit 1
ln -s 'real dir/sub' "$base/alias" || exit 1
printf '%s\n' "$base/new" "$base/real dir/sub/file" > "$base/expected" || exit 1
real_readlink="$(type -P readlink)" || exit 1
cat > "$base/bin/readlink" <<'FORWARD' || exit 1
#!/bin/sh
set -u
if [ "$#" = 3 ] && [ "$1" = -m ] && [ "$2" = -- ] && [ "$3" = / ]; then
    printf p >> "$calls" || exit 3
    case "$probe" in
        unsupported) exit 1 ;;
        failed) printf '/\n'; exit 1 ;;
        different) printf 'other\n'; exit 0 ;;
    esac
elif [ "${1:-}" = -m ]; then
    printf m >> "$calls" || exit 3
else
    printf w >> "$calls" || exit 3
fi
exec "$real_readlink" "$@"
FORWARD
chmod +x "$base/bin/readlink" || exit 1

lookups() (
    local probe="$1" expected="$2" calls="$base/calls" loaded seen first second rc
    export PATH="$base/bin:$PATH" probe calls real_readlink
    : > "$calls" || exit 1
    # shellcheck source=lib/resolve-path.sh
    . "$hooks/lib/resolve-path.sh" || exit 1
    loaded="$(cat "$calls")" || exit 1
    first="$(hook_resolve_m "$base/alias/missing")" || exit 1
    second="$(hook_resolve_m "$base/alias/../leaf")" || exit 1
    hook_resolve_m "$base//absent/../new" "$base/alias/./file" > "$base/actual" || exit 1
    seen="$(cat "$calls")" || exit 1
    if [ "$loaded" != p ] || [ "$seen" != "$expected" ]; then
        printf '  got %s on load and %s overall, expected p and %s\n' "$loaded" "$seen" "$expected" >&2
        exit 1
    fi
    [ "$first" = "$base/real dir/sub/missing" ] && [ "$second" = "$base/real dir/leaf" ] || exit 1
    cmp -s "$base/expected" "$base/actual" || exit 1
    rc=0
    hook_resolve_m > "$base/empty" || rc=$?
    [ "$rc" = 1 ] && [ ! -s "$base/empty" ]
)

host=pwww
if "$real_readlink" -m -- "$base/alias/missing" >/dev/null 2>&1; then host=pmmm; fi
failed=0
for mode in host unsupported failed different; do
    expected=pwww
    if [ "$mode" = host ]; then expected=$host; fi
    if lookups "$mode" "$expected"; then
        printf '  ok   one probe and three resolutions (%s)\n' "$mode"
    else
        printf '  FAIL one probe and three resolutions (%s)\n' "$mode"
        failed=1
    fi
done
exit "$failed"
