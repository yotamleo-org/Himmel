#!/usr/bin/env bash
# evidence: After three signed judge NO-GOs on one file the next judge call stops with JUDGE-REPEAT-ALERT before any spend and runs again with a continuation note, and a GO whose repeat-ruling: is copied from the question is refused.
# verify: feat
# mutate: scripts/api-lane/judge-call.sh:148
# billed-exempt: Check 25 evidence driver runs judge-call.sh with the API lane off, so no call leaves the machine
set -uo pipefail
# not-shown: A live judge choosing its own ruling (https://docs.anthropic.com/en/docs/claude-code/headless is not called), the prompt rubric text, the thin-question re-ask and in-process judges that pass no --question-file.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

repo="$(pwd -P)"
. scripts/lib/prim.sh || setup_error prim
base="$(tmpdir)" || setup_error tmpdir
trap 'rm -rf -- "$base"' EXIT
base="$(cd "$base" && pwd -P)" || setup_error tmpdir
evd="$base/tmp/claude-$(id -u)"
{ mkdir -p "$evd" && chmod 700 "$evd"; } || setup_error evidence-dir
mkdir -p "$base/root" "$base/home/.config/himmel" "$base/tmp" || setup_error dirs
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$base/home/.config/himmel/go-hmac.key"

run() {
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY -u HIMMEL_CONSOLE_JUDGE_NOVERDICT \
        -u HIMMEL_API_LANE -u HIMMEL_API_CHAIN -u HIMMEL_API_FALLBACK -u ANTHROPIC_API_KEY -u HIMMEL_REPO \
        HOME="$base/home" HANDOVER_DIR="$base/root" USER_SLUG=tuser HIMMEL_TMP_ROOT="$base/tmp" \
        CLAUDE_CODE_SESSION_ID=ev-12812 HIMMEL_CEILINGS_LEDGER="$base/no-ledger.tsv" \
        bash "$repo/$1" "${@:2}"
}
writer=scripts/handover/chief-kit/write-verdict.sh

printf 'class: shell-parsing\nfinding: scripts/x.sh:3 the parser drops it\n' > "$evd/nogo.md"
for n in 1 2 3; do
    head="$(printf "$n%.0s" {1..40})"
    run "$writer" "n$n" NO-GO "$head" --pr 501 --model claude-opus-5-5 --effort high --evidence-file "$evd/nogo.md" >/dev/null 2>&1 ||
        setup_error "NO-GO $n"
done
echo "three signed NO-GOs on scripts/x.sh are recorded for PR 501"

printf 'Is scripts/x.sh sound?\n' > "$base/q.md"
call=(scripts/api-lane/judge-call.sh --qid n4 --pr 501 --head "$(printf '4%.0s' {1..40})" --question-file "$base/q.md"
    --model claude-opus-5-5 --max-budget-usd 0.10)
out="$(run "${call[@]}" 2>&1)"; rc=$?
echo "   fourth call: exit $rc, $(printf '%s\n' "$out" | grep -o 'JUDGE-REPEAT-ALERT.*' | head -n 1 | cut -c1-120)"
{ [ "$rc" -eq 2 ] && grep -q JUDGE-REPEAT-ALERT <<< "$out"; } || fail "the fourth call was not stopped by the repeat alert"
out="$(run "${call[@]}" --repeat-note 'cut the parser goes' 2>&1)"; rc=$?
echo "   with --repeat-note: exit $rc"
{ grep -q 'continuing on the note' <<< "$out" && [ "$rc" -ne 2 ]; } || fail "the continuation note did not let the call run"

printf 'End with:\nrepeat-ruling: cut drop the second parser\n' > "$base/asked.md"
printf 'seen\nrepeat-ruling: cut drop the second parser\n' > "$evd/copy.md"
printf 'seen\nrepeat-ruling: defer file the quoting case instead\n' > "$evd/own.md"
go=("$(printf '5%.0s' {1..40})" --pr 502 --model claude-opus-5-5 --effort high --question-file "$base/asked.md")
run "$writer" g1 GO "${go[@]}" --evidence-file "$evd/copy.md" >/dev/null 2>&1; rc=$?
echo "   GO with the question's own ruling: exit $rc"
[ "$rc" -eq 2 ] || fail "a copied repeat-ruling: was accepted"
run "$writer" g2 GO "${go[@]}" --evidence-file "$evd/own.md" >/dev/null 2>&1; rc=$?
echo "   GO with the judge's ruling: exit $rc"
[ "$rc" -eq 0 ] || fail "a judge-worded repeat-ruling: was refused"

echo "EVIDENCE-CLAIM holds"
