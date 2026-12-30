#!/usr/bin/env bash
# Regression suite for knockout-share.sh against a stub gh; no network.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SHARE="${1:-$ROOT/scripts/measurements/knockout-share.sh}"
# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
T=$(tmpdir) || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
unset GH_FAIL
expect() {
    local name="$1" want="$2" reason="$3" rc=0; shift 3
    PATH="$T/bin:$PATH" bash "$SHARE" "$@" > "$T/out" 2>&1 || rc=$?
    if [ "$rc" -eq "$want" ] && grep -Fq -- "$reason" "$T/out"; then
        printf 'ok - %s\n' "$name"
    else
        printf 'FAIL - %s: expected exit %s (%s), got %s: %s\n' "$name" "$want" "$reason" "$rc" "$(< "$T/out")" >&2
        fails=$((fails + 1))
    fi
}
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ -z "${GH_FAIL:-}" ] || case "$*" in *"$GH_FAIL"*) exit 1 ;; esac
case "$*" in
    *workflows/knockout-gate.yml/runs*event=schedule*) printf '7\n6\n5\n4\n3\n2\n1\n' ;;
    */actions/runs/*/jobs*) run="${2#*actions/runs/}"; printf '%s\n' "${run%%/*}" ;;
    */check-runs/6/*) echo 'verdict=can-fail tests=yes exit=0' ;;
    */check-runs/5/*) echo 'verdict=none tests=yes exit=4' ;;
    */check-runs/4/*) echo 'verdict=none tests=yes exit=4' ;;
    */check-runs/3/*) echo 'verdict=cannot-fail tests=no exit=1' ;;
    */check-runs/2/*) echo 'verdict=cannot-fail tests=yes exit=1' ;;
    */check-runs/1/*) ;;
    */check-runs/7/*) printf 'verdict=can-fail tests=yes exit=0\nverdict=none tests=yes exit=4\n' ;;
    *) exit 9 ;;
esac
EOF
chmod +x "$T/bin/gh" && [ -x "$T/bin/gh" ] || exit 1

expect every-change-of-a-night 0 '3 of 7 changes that changed a test got a verdict (42%)'
expect last-fifty 0 'newest 7 of them: 3 with a verdict'
expect unrecorded-named 0 '1 of them had no record'
GH_FAIL=workflows expect runs-read-fails 1 'GitHub read failed: runs'
GH_FAIL=annotations expect note-read-fails 1 'GitHub read failed: annotations'
expect bad-days 2 usage --days x
printf '%s failed\n' "$fails"
[ "$fails" -eq 0 ]
