#!/usr/bin/env bash
# evidence: boat-pool.sh gives a warm sandbox of another worktree only the files that differ, leaves no planted untracked file, ignored file, empty folder, hook or config line behind, and copies the whole checkout when its compare finds a difference, all against a fake boat CLI that answers in the envelope of the real one.
# verify: feature
# mutate: scripts/vm/boat/boat-pool.sh::[ "$answer" = "$want" ]
# not-shown: a live boat.dev sandbox: how its exec returns output and how its push writes links and modes (https://docs.boat.dev/cli-reference.md)
# not-shown: the time per part on real branches (https://github.com/yotamleo-org/Himmel)
# not-shown: links, names with spaces and each way the compare can fail, which the pool suite covers (https://github.com/yotamleo-org/Himmel)
# shellcheck disable=SC2016
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13370.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
fake="$case_dir/fake" one="$case_dir/one" two="$case_dir/two"
mkdir -p "$case_dir/bin" "$fake" "$case_dir/state" "$case_dir/evidence/gates" "$case_dir/home" "$one" || fail setup-dirs
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$case_dir/bin/boat" || fail setup-cli
chmod +x "$case_dir/bin/boat" || fail setup-cli
echo '{"account_id":"acct_1","plan":"trial"}' >"$case_dir/state/config.json"
for gate in go-live oc1 oc4 oc5; do
    plan=both
    [ "$gate" != oc1 ] || plan=trial
    jq -cn --arg g "$gate" --arg p "$plan" '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: "2026-12-19T09:00:00Z", recorded_by: "operator"}' \
        >"$case_dir/evidence/gates/$gate.json" || fail setup-gates
done
jq -cn '{canStart: true, nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 100, sandboxPlanKey: "trial", keepGoing: {mode: "fail"},
    trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
    starts: {minute: {limit: 12, used: 0}, hour: {limit: 60, used: 0}, day: {limit: 200, used: 0}}}' >"$fake/limits.json"
echo 1797768000 >"$case_dir/clock"
: >"$fake/always-json"
(
    cd "$one" && git init -q . || exit 1
    printf '*.log\n' >.gitignore
    for n in 1 2 3 4 5 6 7 8; do echo "file $n" >"f$n.txt"; done
) || fail setup-worktree
cp -R "$one" "$two" || fail setup-second
echo changed >"$two/f1.txt"

pool() {
    env -i PATH="$PATH" HOME="$case_dir/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$case_dir/bin/boat" HIMMEL_BOAT_STATE="$case_dir/state" \
        HIMMEL_BOAT_EVIDENCE="$case_dir/evidence" HIMMEL_BOAT_POOL_STATE="$case_dir/pool" HIMMEL_BOAT_CLOCK="$case_dir/clock" \
        bash scripts/vm/boat/boat-pool.sh "$@" >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
}
run() {
    local wt="$1"
    shift
    pool run --billed --worktree "$wt" -- "$@"
    jq -erj .stdout "$case_dir/out" >"$case_dir/said" 2>/dev/null || cp "$case_dir/out" "$case_dir/said"
}
log_line() { grep -F -- "$1" "$case_dir/err" | tail -n 1; }

run "$one" sh -c 'echo x >planted.log && echo x >untracked && mkdir empty && echo "exit 1" >.git/hooks/pre-commit && git config core.planted yes'
echo "first worktree: exit $rc, $(log_line synced)"
[ "$rc" = 0 ] || fail "first-run-exit-$rc"

run "$two" sh -c 'cat f1.txt && test ! -e planted.log && test ! -e untracked && test ! -e empty && test ! -e .git/hooks/pre-commit && test -z "$(git config --get core.planted)"'
echo "second worktree: exit $rc, printed $(cat "$case_dir/said"), $(log_line synced)"
[ "$rc" = 0 ] && [ "$(cat "$case_dir/said")" = changed ] || fail "leftover-or-stale-file-exit-$rc"
grep -q 'synced 1 changed' "$case_dir/err" || fail full-copy-sent-not-the-difference
! grep -q 'copying the whole checkout' "$case_dir/err" || fail full-copy-after-the-difference

mv "$case_dir/bin/boat" "$case_dir/bin/boat.real" || fail setup-wrapper
cat >"$case_dir/bin/boat" <<SH || fail setup-wrapper
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" != walk ] || echo x >"\$(find "$fake/sandboxes/bx_fake1" -type d -name himmel-wt)/late.log"; done
exec "$case_dir/bin/boat.real" "\$@"
SH
chmod +x "$case_dir/bin/boat" || fail setup-wrapper
run "$one" sh -c 'test ! -e late.log && cat f1.txt'
echo "a file that appears before the compare: exit $rc, $(log_line 'differs from a full copy' | cut -c1-90), $(log_line synced)"
grep -q 'differs from a full copy' "$case_dir/err" || fail difference-passed
grep -q 'copying the whole checkout' "$case_dir/err" || fail no-full-copy-after-a-difference
[ "$rc" = 0 ] && [ "$(cat "$case_dir/said")" = 'file 1' ] || fail "run-after-full-copy-exit-$rc"

echo "EVIDENCE-CLAIM holds"
