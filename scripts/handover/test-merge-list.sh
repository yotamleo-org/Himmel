#!/usr/bin/env bash
# test-merge-list.sh: merge-list.sh against stand-ins for merge-on-green.sh and gh; nothing real is merged or signed.
# Promise: the pull requests are merged in the given order, each with its own GO, and nothing starts after a refusal.
# Run: bash scripts/handover/test-merge-list.sh
# shellcheck disable=SC2016  # the stubs' bodies are single-quoted on purpose: they expand when the stub runs
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"

fails=0
check() {
    if [ "$2" = "$3" ]; then printf 'PASS: %s\n' "$1"
    else printf 'FAIL: %s\n--- want\n%s\n--- got\n%s\n' "$1" "$2" "$3"; fails=$((fails + 1)); fi
}

. "$HERE/../lib/prim.sh" || exit 1
WORK="$(tmpdir)" || { echo "no scratch directory" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT
T="$WORK/tree"
export STUB="$WORK/stub"
export HANDOVER_DIR="$WORK/handover"
GO="$HANDOVER_DIR/.locks/go"
mkdir -p "$T/scripts/handover" "$STUB/bin" "$GO" || exit 1
cp -R "$HERE/../lib" "$T/scripts/lib" || exit 1
rm -f "$T/scripts/lib/gh-read.sh"
cp "$HERE/merge-list.sh" "$T/scripts/handover/merge-list.sh" || exit 1
printf '%s\n' '#!/usr/bin/env bash' \
    'printf "%s\n" "$*" >> "$STUB/calls"' \
    'exit "$(cat "$STUB/rc.$1" 2>/dev/null || echo 0)"' > "$T/scripts/handover/merge-on-green.sh"
printf '%s\n' '#!/usr/bin/env bash' 'cat "$STUB/head.$3"' > "$STUB/bin/gh"
chmod +x "$STUB/bin/gh"
PATH="$STUB/bin:$PATH"
{ [ ! -e "$T/scripts/lib/gh-read.sh" ] && [ "$(command -v gh)" = "$STUB/bin/gh" ]; } || { echo "the stand-in gh is not in place" >&2; exit 1; }

sha() { printf '%040d' "$1"; }
go_file() { printf 'head=%s\n%s' "$(sha "$2")" "${3:-}" > "$GO/$1.$(sha "$2")"; }
reset() {
    rm -f "$STUB"/calls "$STUB"/rc.* "$STUB"/head.* "${GO:?}"/*
    local pr
    for pr in 11 12 13; do printf '%s\n' "$(sha "$pr")" > "$STUB/head.$pr"; go_file "$pr" "$pr" $'contract=no\n'; done
}
run() {
    out="$(bash "$T/scripts/handover/merge-list.sh" "$@" 2>"$WORK/err")"
    rc=$?
    calls="$(cat "$STUB/calls" 2>/dev/null)"
}
call() { printf '%s --go %s' "$1" "$GO/$1.$(sha "$1")"; }

reset
run 12 11 13
check "three merge: exit" 0 "$rc"
check "three merge: report" $'PR #12: merged\nPR #11: merged\nPR #13: merged' "$out"
check "three merge: calls in the given order" "$(call 12)"$'\n'"$(call 11)"$'\n'"$(call 13)" "$calls"

reset
echo 18 > "$STUB/rc.12"
run 11 12 13
check "refusal in the middle: exit" 18 "$rc"
check "refusal in the middle: report" $'PR #11: merged\nPR #12: refused with code 18\nPR #13: not started' "$out"
check "refusal in the middle: the third is not started" "$(call 11)"$'\n'"$(call 12)" "$calls"

reset
rm "$GO/12.$(sha 12)"
run 11 12 13
check "no GO file: exit" 17 "$rc"
check "no GO file: report" "PR #11: merged"$'\n'"PR #12: refused with code 17 (no GO file at head $(sha 12))"$'\n'"PR #13: not started" "$out"
check "no GO file: nothing after it" "$(call 11)" "$calls"

reset
rm "$GO/11.$(sha 11)"
go_file 11 99
run 11 12
check "GO file for an older head: exit" 17 "$rc"
check "GO file for an older head: nothing merged" "" "$calls"

reset
: > "$STUB/head.11"
run 11 12
check "unreadable head: exit" 13 "$rc"
check "unreadable head: nothing merged" "" "$calls"

for bad in "" "11 x" "11 12 11" "11 012" "11 -1" "11 --jira-transition"; do
    reset
    # shellcheck disable=SC2086  # each word is one argument
    run $bad
    check "wrong arguments '$bad': exit" 2 "$rc"
    check "wrong arguments '$bad': nothing starts" "" "$calls"
done

reset
go_file 11 11 $'contract=yes\n'
run 11 12
check "contract=yes or no: no --jira-transition, merge-on-green.sh reads the GO" "$(call 11)"$'\n'"$(call 12)" "$calls"

reset
go_file 11 11
run 11
check "no contract= line: no --jira-transition" "$(call 11)" "$calls"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
