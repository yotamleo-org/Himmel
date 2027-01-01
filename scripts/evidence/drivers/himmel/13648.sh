#!/usr/bin/env bash
# evidence: boat-pool.sh refuses to copy a worktree or a payload folder that holds a recorded session, also under a harmless file name, names the file and calls the boat command not once; without that file the copy runs as before, an unchanged tracked fixture included, and its list of file names stays, readable only by its owner; a list of 15 days is removed and one of 13 days stays, all with made-up sessions and against a fake boat CLI.
# verify: feature
# mutate: scripts/vm/boat/boat-pool.sh::judge "$WT" "$BASE" "$SCRATCH/check"
# not-shown: a real boat.dev sandbox (https://docs.boat.dev/cli-reference.md)
# not-shown: a real recorded session, since every session here is made up (https://github.com/yotamleo-org/Himmel)
# not-shown: each file shape of Claude Code, Codex and T3, a file that cannot be read and a file that changes during the copy, which the pool suite covers (https://github.com/yotamleo-org/Himmel)
set -u
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13648.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
fake="$case_dir/fake" tree="$case_dir/tree" lists="$case_dir/pool/default"
mkdir -p "$case_dir/bin" "$fake" "$case_dir/state" "$case_dir/evidence/gates" "$case_dir/home" "$case_dir/payload" "$tree" || fail setup-dirs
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
clock=1797768000
echo "$clock" >"$case_dir/clock"
made_up_session() {
    printf '%s\n' '{"type":"queue-operation","operation":"enqueue","timestamp":"2026-12-01T10:00:00.000Z","sessionId":"made-up"}' \
        '{"parentUuid":null,"isSidechain":false,"type":"user","message":{"role":"user","content":"made up"},"sessionId":"made-up"}'
}
(
    cd "$tree" && git init -q . || exit 1
    echo alpha >a.txt
    made_up_session >fixture.jsonl
    git add . && git -c user.name=fixture -c user.email=fixture commit -qm base && git update-ref refs/remotes/origin/main HEAD
) || fail setup-worktree

pool() {
    : >"$fake/calls.log"
    env -i PATH="$PATH" HOME="$case_dir/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$case_dir/bin/boat" HIMMEL_BOAT_STATE="$case_dir/state" \
        HIMMEL_BOAT_EVIDENCE="$case_dir/evidence" HIMMEL_BOAT_POOL_STATE="$case_dir/pool" HIMMEL_BOAT_CLOCK="$case_dir/clock" \
        bash scripts/vm/boat/boat-pool.sh run --billed --pool default "$@" >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
    calls="$(grep -c . "$fake/calls.log")"
}
refused() {
    echo "$1: exit $rc, boat calls $calls, $(grep -F 'refused copy' "$case_dir/err" | cut -d: -f2-4)"
    [ "$rc" = 2 ] || fail "$2-copied-exit-$rc"
    grep -qF "refused copy: notes.txt: recorded sessions don't belong in a copy" "$case_dir/err" || fail "$2-not-named"
    [ "$calls" = 0 ] || fail "$2-boat-was-called"
}

made_up_session >"$tree/notes.txt"
pool --worktree "$tree" -- cat a.txt
refused "a worktree with a made-up session named notes.txt" worktree

made_up_session >"$case_dir/payload/notes.txt"
pool --payload "$case_dir/payload" -- true
refused "a payload folder with one" payload

rm "$tree/notes.txt"
mkdir -p "$lists" || fail setup-lists
echo old >"$lists/copy-$((clock - 15 * 86400))-bx_a-1.txt"
echo young >"$lists/copy-$((clock - 13 * 86400))-bx_a-2.txt"
pool --worktree "$tree" -- cat a.txt
echo "the same worktree without it: exit $rc, printed $(cat "$case_dir/out")"
[ "$rc" = 0 ] && [ "$(cat "$case_dir/out")" = alpha ] || fail "clean-copy-exit-$rc"

list="$(find "$lists" -name "copy-$clock-*.txt")"
[ -f "$list" ] || fail no-file-list
echo "its file list: $(sed '1,5d' "$list" | tr '\n' ' ')mode $(find "$list" -prune -perm 600 | grep -c .)"
[ "$(sed '1,5d' "$list" | tr '\n' ' ')" = "a.txt fixture.jsonl " ] || fail wrong-file-list
[ -n "$(find "$list" -prune -perm 600)" ] || fail list-readable-by-others
echo "older lists left: $(find "$lists" -name 'copy-*-bx_a-*' | grep -c .)"
[ ! -e "$lists/copy-$((clock - 15 * 86400))-bx_a-1.txt" ] || fail old-list-kept
[ -e "$lists/copy-$((clock - 13 * 86400))-bx_a-2.txt" ] || fail young-list-removed

echo "EVIDENCE-CLAIM holds"
