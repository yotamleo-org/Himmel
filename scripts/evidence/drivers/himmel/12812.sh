#!/usr/bin/env bash
# evidence: After three signed judge NO-GOs on one file the next judge call stops with JUDGE-REPEAT-ALERT before any spend and runs again with a continuation note, a GO whose repeat-ruling: is copied from the question is refused, and go.sh --trust-reviewed carries a judged GO over a clean merge of main that changed none of the branch's files, but not over a commit of the branch's own nor over a merge that changed one of them.
# verify: feature
# mutate: scripts/handover/chief-kit/go.sh::go_merge_only "$GITDIR" "$judged" "$SHA" || continue
# billed-exempt: Check 25 evidence driver runs judge-call.sh with the API lane off, so no call leaves the machine
set -uo pipefail
# not-shown: A live judge choosing its own ruling (https://docs.anthropic.com/en/docs/claude-code/headless is not called), the prompt rubric text, the thin-question re-ask and in-process judges that pass no --question-file.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

base="$(mktemp -d "$HOME/ev12812.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
base="$(cd "$base" && pwd -P)" || setup_error tmpdir
evd="$base/tmp/claude-$(id -u)"
{ mkdir -p "$evd" && chmod 700 "$evd"; } || setup_error evidence-dir
mkdir -p "$base/root" "$base/h/.config/himmel" "$base/tmp" || setup_error dirs
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$base/h/.config/himmel/go-hmac.key"

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
src="$PWD"
if [ ! -e "$src/.git" ]; then
    { git -C "$src" init -q -b main && git -C "$src" add -A \
        && git -C "$src" -c user.name=test -c user.email=test -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -qm tree \
        && git -C "$src" update-ref refs/remotes/origin/main HEAD; } || setup_error "tree without .git"
fi
repo="$base/fixture"
mkdir -p "$repo/scripts" || setup_error fixture
cp -R scripts/{lib,lanes,models,cr,api-lane,handover,guardrails,hooks,ledger,chokepoints.json,judge-dir.sh} "$repo/scripts/" || setup_error copy
git -C "$repo" init -q -b main || setup_error init
git -C "$repo" remote add origin https://example.org/Example/Himmel.git || setup_error remote
git -C "$repo" add -A >/dev/null || setup_error add
git -C "$repo" -c user.name=test -c user.email=test -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -qm base || setup_error commit
cd "$repo" || setup_error cd

run() {
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY -u HIMMEL_CONSOLE_JUDGE_NOVERDICT \
        -u HIMMEL_API_LANE -u HIMMEL_API_CHAIN -u HIMMEL_API_FALLBACK -u ANTHROPIC_API_KEY -u HIMMEL_REPO \
        HOME="$base/h" HANDOVER_DIR="$base/root" USER_SLUG=tuser HIMMEL_TMP_ROOT="$base/tmp" \
        CLAUDE_CODE_SESSION_ID=ev-12812 HIMMEL_CEILINGS_LEDGER="$base/no-ledger.tsv" \
        bash "$repo/$1" "${@:2}"
}
writer=scripts/handover/chief-kit/write-verdict.sh
opus="$(run scripts/lib/supported-models.sh list --current --family opus | head -n 1)"
[ -n "$opus" ] || setup_error "no current opus model"

printf 'class: shell-parsing\nfinding: scripts/x.sh:3 the parser drops it\n' > "$evd/nogo.md"
for n in 1 2 3; do
    head="$(printf "$n%.0s" {1..40})"
    run "$writer" "n$n" NO-GO "$head" --pr 501 --model "$opus" --effort high --evidence-file "$evd/nogo.md" >/dev/null ||
        setup_error "NO-GO $n"
done
echo "three signed NO-GOs on scripts/x.sh are recorded for PR 501"

printf 'Is scripts/x.sh sound?\n' > "$base/q.md"
call=(scripts/api-lane/judge-call.sh --qid n4 --pr 501 --head "$(printf '4%.0s' {1..40})" --question-file "$base/q.md"
    --model "$opus" --max-budget-usd 0.10)
out="$(run "${call[@]}" 2>&1)"; rc=$?
echo "   fourth call: exit $rc, $(printf '%s\n' "$out" | grep -o 'JUDGE-REPEAT-ALERT.*' | head -n 1 | cut -c1-120)"
{ [ "$rc" -eq 2 ] && grep -q JUDGE-REPEAT-ALERT <<< "$out"; } || fail "the fourth call was not stopped by the repeat alert"
out="$(run "${call[@]}" --repeat-note 'cut the parser goes' 2>&1)"; rc=$?
echo "   with --repeat-note: exit $rc"
{ grep -q 'continuing on the note' <<< "$out" && [ "$rc" -ne 2 ]; } || fail "the continuation note did not let the call run"

printf 'End with:\nrepeat-ruling: cut drop the second parser\n' > "$base/asked.md"
printf 'seen\nrepeat-ruling: cut drop the second parser\n' > "$evd/copy.md"
printf 'seen\nrepeat-ruling: defer file the quoting case instead\n' > "$evd/own.md"
go=("$(printf '5%.0s' {1..40})" --pr 502 --model "$opus" --effort high --question-file "$base/asked.md")
run "$writer" g1 GO "${go[@]}" --evidence-file "$evd/copy.md" >/dev/null 2>&1; rc=$?
echo "   GO with the question's own ruling: exit $rc"
[ "$rc" -eq 2 ] || fail "a copied repeat-ruling: was accepted"
run "$writer" g2 GO "${go[@]}" --evidence-file "$evd/own.md" >/dev/null 2>&1; rc=$?
echo "   GO with the judge's ruling: exit $rc"
[ "$rc" -eq 0 ] || fail "a judge-worded repeat-ruling: was refused"

carry="$(
    export HIMMEL_TMP_ROOT="$base/tmp"
    KP=HIMMEL
    # shellcheck disable=SC1091
    . "$src/scripts/handover/chief-kit/testlib-go.sh" >/dev/null 2>&1 || exit 2
    fx="$GO_TMP/mf"
    g() { git -C "$fx" -c user.email=t -c user.name=t -c commit.gpgsign=false "$@"; }
    put() { mkdir -p "$fx/${1%/*}" && printf '%s\n' "$2" >> "$fx/$1" && g add -A && g commit -qm "$2"; }
    ends() { printf '%s\n' "$1" 2 3 4 5 6 "$2" > "$fx/src/shared.txt" && g add -A && g commit -qm "$3"; }
    git init -q -b main "$fx" && put scripts/ci/ci-trust-paths.txt '^scripts/ci/' || exit 2
    mkdir -p "$fx/src" && ends one seven base || exit 2
    ready_pass_origin "$fx" "$(g rev-parse HEAD)" || exit 2
    g checkout -q -b pr && ends one ours j-shared && put src/a.txt j || exit 2
    j="$(g rev-parse HEAD)"
    g checkout -q main && put docs/main.md m1 || exit 2
    g push -q origin main:refs/heads/main && g update-ref refs/remotes/origin/main "$(g rev-parse main)" || exit 2
    g checkout -q -B merged "$j" && g merge -q --no-ff -m merge main || exit 2
    merged="$(g rev-parse HEAD)"
    g checkout -q -B own "$merged" && put docs/own.md own || exit 2
    own="$(g rev-parse HEAD)"
    ready_pass_ledger "$fx" "$j" "$merged" "$own" || exit 2
    sign() {
        root="$GO_TMP/mfroot-${1:0:8}"
        VPR=91 verdict "$root" qa "**GO** for head \`$j\`." "$KP-1-judge-qa" || exit 2
        rc=0
        (cd "$fx" && HIMMEL_REPO="$fx" READY_STUB_HEAD="$1" HANDOVER_DIR="$root" bash "$SCRIPT" --contract yes --trust-reviewed qa 91 "$1") >/dev/null 2>&1 || rc=$?
        printf '%s:%s ' "$rc" "$(find "$root" -name 'delta-noop-*' | grep -c .)"
    }
    sign "$merged"
    sign "$own"
    g checkout -q main && ends theirs seven m2 || exit 2
    g push -q origin main:refs/heads/main && g update-ref refs/remotes/origin/main "$(g rev-parse main)" || exit 2
    g checkout -q -B both "$j" && g merge -q --no-ff -m merge main >/dev/null || exit 2
    both="$(g rev-parse HEAD)"
    ready_pass_ledger "$fx" "$both" || exit 2
    sign "$both"
)" || setup_error "merge-forward fixture"
echo "   go.sh --trust-reviewed, exit:no-op records, after a clean merge of main, then an own commit, then a merge that changed a file of the branch: $carry"
[ "$carry" = "0:1 5:0 5:0 " ] || fail "the GO was not carried over the clean merge alone"

echo "EVIDENCE-CLAIM holds"
