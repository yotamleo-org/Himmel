#!/usr/bin/env bash
# evidence: the pre-push verdict refuses a fast-local record in which no suite ran because the suite slot stayed busy, and still accepts passes plus budget-exhausted rows.
# not-shown: a real push through check-cr-before-push.sh, which prints the gate's lines and refuses on its exit code
# not-shown: the real suite runner and 1800s slot wait (2s here); the control's rows are an edit of the busy-slot record
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"

w="$(mktemp -d "${HOME:?}/ev-12653.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

export HIMMEL_FAST_LOCAL_CLOSURE=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
anchor="$w/anchor" repo="$w/repo"
mkdir -p "$anchor" "$repo/scripts/ci" "$repo/scripts/handover" "$w/home" || fail "fixture folders"
cp -R scripts "$anchor/scripts" || fail "fixture copy of scripts"
sed 's/^FL_LOCK_WAIT=1800$/FL_LOCK_WAIT=2/' scripts/cr/impacted-suites.sh >"$anchor/scripts/cr/impacted-suites.sh" || fail "fixture wait"
: >"$anchor/scripts/ci/tree-invariant-suites.txt"
is="$anchor/scripts/cr/impacted-suites.sh"

for s in a b; do
    printf 'exit 0\n' >"$repo/scripts/test-fx-$s.sh"
    printf 'scripts/test-fx-%s.sh\t3\n' "$s"
done >"$repo/scripts/ci/suite-durations.tsv"
: >"$repo/scripts/ci/suite-tiers.tsv"
mkdir -p "$repo/scripts/lib" || fail "fixture folders"
cp scripts/lib/prim.sh scripts/lib/timeout-bin.sh "$repo/scripts/lib/" || fail "fixture libraries"
cp scripts/ci/home-canary.sh scripts/ci/live-witness.sh "$repo/scripts/ci/" || fail "fixture runner helpers"
cat >"$repo/scripts/ci/impacted-selection.sh" <<'EOS'
#!/usr/bin/env bash
echo "mode impacted"
echo "reason fixture"
for s in a b; do echo "suite scripts/test-fx-$s.sh"; done
EOS
cat >"$repo/scripts/ci/run-shell-tests.sh" <<'EOS'
#!/usr/bin/env bash
for s in a b; do printf '[RUN ] scripts/test-fx-%s.sh\n' "$s"; done
EOS
cat >"$repo/scripts/handover/suite-coverage.sh" <<'EOS'
#!/usr/bin/env bash
[ "$1" != --runner ] || shift 4
for s in "$@"; do printf '%s: runs in PR CI (cap 60s)\n' "$s"; done
EOS
{ git init -q -b main "$repo" && git -C "$repo" add -A && git -C "$repo" commit -q -m base; } || fail "fixture repo"
base="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" update-ref refs/remotes/origin/main "$base"
for s in a b; do printf 'change\n' >"$repo/scripts/fx-$s.sh"; done
{ git -C "$repo" add scripts && git -C "$repo" commit -q -m change; } || fail "fixture change"
head="$(git -C "$repo" rev-parse HEAD)"
rec="$repo/.git/fast-local/$head.tsv"

(
    . "$anchor/scripts/lib/suite-semaphore.sh" || exit 1
    export HIMMEL_SUITE_SLOTS="1" HIMMEL_SUITE_SEMAPHORE_DIR="$w/slots"
    unset "HIMMEL_SUITE_SLOT_HELD"
    suite_sem_acquire "fixture" "fixture" || exit 1
    : >"$w/held"
    i=0
    while [ ! -e "$w/release" ] && [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
    suite_sem_release
) >"$w/holder.log" 2>&1 &
i=0
while [ ! -e "$w/held" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
[ -e "$w/held" ] || fail "the suite slot was not taken"

echo "--fast-local while every suite slot is busy"
(cd "$repo" && HOME="$w/home" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 bash "$is" --fast-local "$base..$head" --state-dir "$w/state" --lock-dir "$w/slots") >"$w/run.log" 2>&1
: >"$w/release"
wait
grep -E '^FAST-LOCAL (RECORD|SUMMARY)' "$w/run.log" | sed 's/^/> /'
[ -f "$rec" ] || fail "no fast-local record was written"
for s in a b; do cut -f1 "$rec" | grep -qx "scripts/test-fx-$s\.sh" || fail "the record does not list both fixture suites"; done

gate() {
    local out rc=0
    out="$(cd "$repo" && HOME="$w/home" HIMMEL_TEST_FIXTURE=1 bash "$is" --fast-local-gate "$base..$head" --gate-source anchor 2>&1)" || rc=$?
    printf '%s\n' "$out" | grep -E '^(verdict|no suite ran)' | sed 's/^/> /'
    echo "> gate exit $rc"
    verdict="$(printf '%s\n' "$out" | sed -n '2p')"
    gate_out=$out
    gate_rc=$rc
}

bad=""
echo "pre-push verdict on that record (expected: refused)"
gate
[ "$gate_rc" -eq 1 ] && [ "$verdict" = 'verdict invalid no-suite-ran' ] &&
    printf '%s\n' "$gate_out" | grep -qx 'no suite ran: suite slots were busy; rerun when slots free' || bad="$bad [busy-slot record accepted]"

echo "control: one pass plus one budget-exhausted row (expected: ok)"
awk -F '\t' -v OFS='\t' '$1=="scripts/test-fx-a.sh" {$2="pass";$3="-"} $1=="scripts/test-fx-b.sh" {$2="unrun";$3="budget-exhausted"} {print}' "$rec" >"$w/control" || fail "control record"
cp "$w/control" "$rec" || fail "control record"
gate
[ "$gate_rc" -eq 0 ] && [ "$verdict" = 'verdict ok' ] || bad="$bad [control refused]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
