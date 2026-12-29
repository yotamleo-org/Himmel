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
    *workflows/knockout-gate.yml/runs*)
        printf '6\to/r:a\n5\to/r:a\n4\to/r:b\n3\to/r:c\n2\to/r:d\n1\to/r:e\n7\to/r:f\n' ;;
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

expect newest-run-per-change 0 '2 of 5 changes that changed a test got a verdict (40%)'
expect last-fifty 0 'newest 5 of them: 2 with a verdict'
expect unrecorded-named 0 '2 of them had no record'
GH_FAIL=workflows expect runs-read-fails 1 'GitHub read failed: runs'
GH_FAIL=annotations expect note-read-fails 1 'GitHub read failed: annotations'
expect bad-days 2 usage --days x
printf '%s failed\n' "$fails"
[ "$fails" -eq 0 ]
