#!/usr/bin/env bash
# evidence: pr-check-finish.sh --prepublish with no --pr still gates an already-open PR's unresolved threads, refuses a --pr that belongs to another branch or is closed or a fork PR, and passes when no PR is open
# not-shown: the real context, review-round and check-ci scripts and a live GitHub, replaced by stubs
# mutate: scripts/cr/pr-check-finish.sh::[ "$prepublish" = 0 ] || ci_args=("$pr_num" --threads-only)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
fin="$tree/scripts/cr/pr-check-finish.sh"
[ -f "$fin" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-12952.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
mkdir -p "$HOME" "$w/anchor/scripts/cr" "$w/anchor/bin" "$w/in" || fail "fixture folders"

cat > "$w/anchor/stub.sh" <<'STUB'
#!/usr/bin/env bash
n=$(basename "$0" .sh)
echo "$n $*" >> "$LOG"
case "$n" in
  pr-check-context)
    echo "pr-check-context: branch=feat/x"
    echo "pr-check-context: head=$(git rev-parse HEAD)"
    echo "pr-check-context: base=main"
    echo "pr-check-context: himmel_dir=$ANCHOR" ;;
  orphan-check) echo "orphan-check: 0 unaddressed phase-A candidate(s)" ;;
  check-ci) exit "${CI_RC:-0}" ;;
esac
exit 0
STUB
for n in pr-check-context write-verdicts ledger-append orphan-check impacted-suites clear-review-marker review-round; do
    cp "$w/anchor/stub.sh" "$w/anchor/scripts/cr/$n.sh"
done
cp "$w/anchor/stub.sh" "$w/anchor/scripts/check-ci.sh"
cat > "$w/anchor/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "gh $*" >> "$LOG"
if [ "$1 $2" = "pr view" ]; then
    [ "$3" = 7 ] || { echo "gh stub: unexpected PR $3" >&2; exit 1; }
    printf '%s\t%s\t%s\n' "${PR_HEAD:-feat/x}" "${PR_STATE:-OPEN}" "${PR_CROSS:-false}"
    exit 0
fi
printf '%s\n' "${OPEN_PR:-}"
GH
chmod +x "$w/anchor/bin/gh"
export ANCHOR="$w/anchor" LOG="$w/log"

git init -q -b feat/x "$w/work" || fail "fixture repo"
git -C "$w/work" config user.email t
git -C "$w/work" config user.name t
echo a > "$w/work/a.txt"
git -C "$w/work" add a.txt
git -C "$w/work" commit -q -m init || fail "fixture commit"
git init -q --bare "$w/origin.git" || fail "fixture origin"
git -C "$w/work" remote add origin "$w/origin.git"
git -C "$w/work" push -q origin feat/x || fail "fixture push"
head="$(git -C "$w/work" rev-parse HEAD)"
printf '@aggregate\nVERDICT [codex-1] = disproved\n' > "$w/in/verdicts"
printf 'SUITE scripts/cr/test-example.sh = CI\n' > "$w/in/suites"
mkdir -p "$w/work/.git/cr-aggregate-verdicts/feat"
printf 'VERDICT [codex-1] = disproved\n' > "$w/work/.git/cr-aggregate-verdicts/feat/x"

finish() {
    : > "$LOG"
    (cd "$w/work" && PATH="$w/anchor/bin:$PATH" HIMMEL_REPO="$w/anchor" bash "$fin" --head "$head" --verdicts "$w/in/verdicts" --suites "$w/in/suites" "$@" > "$w/finish.out" 2>&1)
    RC=$?
    CALLS="$(cat "$LOG")"
}

bad=""

echo "1. --prepublish with no --pr while PR 7 is open with unresolved threads"
export OPEN_PR=7 CI_RC=3
finish --prepublish
echo "   rc: $RC"
[ "$RC" -eq 21 ] || bad="$bad open-pr-threads-bypassed"
grep -q '^check-ci 7 --threads-only' <<<"$CALLS" || bad="$bad open-pr-gate-not-run"
grep -q '^clear-review-marker' <<<"$CALLS" && bad="$bad marker-cleared-past-threads"

echo "2. --prepublish --pr 7 where PR 7 belongs to another branch"
export PR_HEAD=feat/other
finish --prepublish --pr 7
echo "   rc: $RC"
[ "$RC" -eq 20 ] || bad="$bad foreign-pr-accepted"
grep -q '^check-ci' <<<"$CALLS" && bad="$bad foreign-pr-gated"
unset PR_HEAD

echo "2b. --prepublish --pr 7 where PR 7 is CLOSED on the same branch, then a fork PR"
export PR_STATE=CLOSED
finish --prepublish --pr 7
echo "   rc: $RC"
[ "$RC" -eq 20 ] || bad="$bad closed-pr-accepted"
grep -q '^check-ci' <<<"$CALLS" && bad="$bad closed-pr-gated"
unset PR_STATE
export PR_CROSS=true
finish --prepublish --pr 7
echo "   rc: $RC"
[ "$RC" -eq 20 ] || bad="$bad fork-pr-accepted"
grep -q '^check-ci' <<<"$CALLS" && bad="$bad fork-pr-gated"
unset PR_CROSS

echo "3. --prepublish with no --pr and no open PR passes"
export OPEN_PR="" CI_RC=0
finish --prepublish
echo "   rc: $RC"
[ "$RC" -eq 0 ] || bad="$bad no-pr-blocked"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
