#!/usr/bin/env bash
# evidence: Words handed in for the operator wait in one folder, stay the same bytes when they are kept, and the kept file says what they are kept as (https://github.com/yotamleo-org/Himmel).
# verify: feature
# mutate: scripts/handover/chief-kit/rulings-inbox.sh::printf 'kept as:
# not-shown: the hand-over that prints the waiting words (test-chief-b.sh reads it), a real sandbox without write right, and a real chief; the rule here is invented (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sut="$PWD/scripts/handover/chief-kit/rulings-inbox.sh"
[ -f "$sut" ] || fail "no command hands in the operator's words at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-12377.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bucket"
# shellcheck disable=SC2016
printf 'An invented rule: "keep it" and $(leave it)\r\nno line end' > "$w/words"
masked() { sed -E "s|$w/||g; s/[0-9]{8}T[0-9]{6}Z/<time>/g; s/^said: .*/said: <time>/"; }

echo "1. a session hands in an invented rule"
CLAUDE_CODE_SESSION_ID=session-one bash "$sut" add --bucket "$w/bucket" --words-file "$w/words" --line "an invented rule" >"$w/out" 2>&1 || { masked <"$w/out"; fail "add did not work"; }
echo "2. what waits"
waiting="$(bash "$sut" list --bucket "$w/bucket")" || fail "list did not work"
printf '   %s\n' "$waiting" | masked
[ -f "$waiting" ] || fail "the words do not wait in the folder"
echo "3. the chief keeps it as decision 12"
bash "$sut" "done" "$waiting" --as 12 --bucket "$w/bucket" >"$w/out" 2>&1 || { masked <"$w/out"; fail "done did not work"; }
sed '/^$/,$d' "$waiting.done" | masked | sed 's/^/   /'
still="$(bash "$sut" list --bucket "$w/bucket")" || fail "list did not work after the words were kept"
echo "   still waiting: $(printf '%s' "$still" | grep -c '')"
[ "$(sed '/^$/,$d' "$waiting.done" | grep -cx 'kept as: 12')" = 1 ] || fail "the kept file does not say what the words are kept as"
[ -z "$still" ] || fail "the kept words still wait"
tail -c "$(wc -c <"$w/words" | tr -d ' ')" "$waiting.done" | cmp -s - "$w/words" || fail "the kept words are not the same bytes"
echo "EVIDENCE-CLAIM holds"
