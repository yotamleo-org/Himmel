#!/usr/bin/env bash
# evidence: boat-pool.sh reuses one sandbox for three commands, pushes the plain files but no secret path, <name>.env, credentials-<name> and secrets.<ext> files included, deletes the sandbox at its idle TTL and sends no start while extra starts are not set to fail, all against a fake boat CLI; check-hooks-on-pr-range.sh --attest passes an attested branch whose tip merged origin/main forward, still fails an unattested one, and still reads a PR merge ref as HEAD^1..HEAD^2.
# verify: fix
# mutate: scripts/ci/check-hooks-on-pr-range.sh::--is-ancestor 'HEAD^2'::+1
# not-shown: a live boat.dev account, real sandboxes, their own TTL stop and billing (https://docs.boat.dev/cli-reference.md)
# not-shown: the prepublish reuse of passed suites and its evidence step ahead of the suites, which the prepublish suite covers (https://github.com/yotamleo-org/Himmel)
# not-shown: the GitHub Actions run itself (a real refs/pull/<N>/merge checkout), set here through GITHUB_REF on a local fixture (https://docs.github.com/en/actions/reference/workflows-and-actions/variables)
# not-shown: the test-chief.sh 120 T1 temp-path normalization, a test-only change proved by its own suite (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13143.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
fake="$case_dir/fake" wt="$case_dir/wt" t0=1797768000
mkdir -p "$case_dir/bin" "$fake" "$case_dir/state" "$case_dir/evidence/gates" "$case_dir/home" "$wt/conf" "$wt/keys" || fail setup-dirs
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$case_dir/bin/boat" || fail setup-cli
chmod +x "$case_dir/bin/boat" || fail setup-cli
echo '{"account_id":"acct_1","plan":"trial"}' >"$case_dir/state/config.json"
for gate in go-live oc1 oc4 oc5; do
    plan=both
    [ "$gate" != oc1 ] || plan=trial
    jq -cn --arg g "$gate" --arg p "$plan" '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: "2026-12-19T09:00:00Z", recorded_by: "operator"}' \
        >"$case_dir/evidence/gates/$gate.json" || fail setup-gates
done
limits() {
    jq -cn --arg m "$1" '{canStart: true, nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 100, sandboxPlanKey: "trial", keepGoing: {mode: $m},
        trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
        starts: {minute: {limit: 12, used: 0}, hour: {limit: 60, used: 0}, day: {limit: 200, used: 0}}}' >"$fake/limits.json"
}
limits fail
echo "$t0" >"$case_dir/clock"
(
    cd "$wt" && git init -q . || exit 1
    echo alpha >a.txt
    echo '{}' >conf/app.json
    echo 'placeholder' >conf/app.local.json
    echo 'placeholder' >.npmrc
    echo 'placeholder' >keys/id_rsa
    for p in bots.env credentials-prod.json conf/credentials_backup.yaml conf/secrets.json; do echo 'placeholder' >"$p"; done
) || fail setup-worktree

pool() {
    env -i PATH="$PATH" HOME="$case_dir/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$case_dir/bin/boat" HIMMEL_BOAT_STATE="$case_dir/state" \
        HIMMEL_BOAT_EVIDENCE="$case_dir/evidence" HIMMEL_BOAT_POOL_STATE="$case_dir/pool" HIMMEL_BOAT_CLOCK="$case_dir/clock" \
        bash scripts/vm/boat/boat-pool.sh "$@" >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
}
starts() { grep -c '^new ' "$fake/calls.log" 2>/dev/null; }
sandboxes() { jq -r '.sandboxes | length' "$case_dir/pool/default/pool.json"; }

pool run --billed --worktree "$wt" -- sh -c 'cat a.txt'
echo "run 1: exit $rc, printed $(cat "$case_dir/out")"
[ "$rc" = 0 ] && [ "$(cat "$case_dir/out")" = alpha ] || fail "run-1-exit-$rc"
echo gamma >"$wt/a.txt"
pool run --billed --worktree "$wt" -- sh -c 'cat a.txt'
echo "run 2 after an edit: exit $rc, printed $(cat "$case_dir/out")"
[ "$rc" = 0 ] && [ "$(cat "$case_dir/out")" = gamma ] || fail "run-2-exit-$rc"
pool run --billed --worktree "$wt" -- sh -c 'exit 7'
echo "run 3: exit $rc"
[ "$rc" = 7 ] || fail "run-3-exit-$rc"
echo "starts sent for three runs: $(starts)"
[ "$(starts)" = 1 ] || fail "starts-$(starts)"

echo "pushed: $(cut -d' ' -f2 "$fake/pushed.log" | sort -u | tr '\n' ' ')"
grep -qx 'bx_fake1 a.txt' "$fake/pushed.log" || fail plain-file-not-pushed
grep -qx 'bx_fake1 conf/app.json' "$fake/pushed.log" || fail plain-config-not-pushed
if grep -qE ' (\.npmrc|conf/app\.local\.json|keys/id_rsa|bots\.env|credentials-prod\.json|conf/credentials_backup\.yaml|conf/secrets\.json)$' "$fake/pushed.log"; then fail secret-path-pushed; fi

echo $((t0 + 599)) >"$case_dir/clock"
pool reap
echo "reap after 599 idle seconds: exit $rc, $(sandboxes) sandbox recorded"
[ "$rc" = 0 ] && [ "$(sandboxes)" = 1 ] && [ ! -e "$fake/ended.log" ] || fail reaped-before-the-ttl
echo $((t0 + 600)) >"$case_dir/clock"
pool reap
echo "reap after 600 idle seconds: exit $rc, $(sandboxes) sandboxes recorded, $(cat "$fake/ended.log" 2>/dev/null)"
[ "$rc" = 0 ] && [ "$(sandboxes)" = 0 ] || fail idle-sandbox-kept
grep -qx 'delete bx_fake1' "$fake/ended.log" || fail idle-sandbox-not-deleted

limits wallet
pool run --billed --worktree "$wt" -- true
echo "extra starts on the wallet: exit $rc, $(grep -o 'admission refused: .*' "$case_dir/err"), starts sent $(starts)"
[ "$rc" = 125 ] && grep -q 'extra-starts-not-fail' "$case_dir/err" && [ "$(starts)" = 1 ] || fail start-sent-without-extra-starts-fail

range_check="$PWD/scripts/ci/check-hooks-on-pr-range.sh"
export HOME="$case_dir/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@localhost GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@localhost
unset GITHUB_REF GITHUB_EVENT_NAME TICKET_ID_TRUSTED_AUTHOR COMMIT_RANGE_BASE
trailers=$'\n\nPlatforms tested: linux\nSecurity reviewed: manual, read the diff'
forward() {
    local d="$case_dir/$1"
    (
        mkdir -p "$d/scripts" && cd "$d" && git init -q -b main . &&
            echo base >scripts/base.sh && git add -A && git commit -q -m "chore: base" &&
            git checkout -q -b feature && echo new >scripts/new.sh && git add -A && git commit -q -m "$2" &&
            git checkout -q main && echo main >scripts/main-only.sh && git add -A && git commit -q -m "feat: ACME-2 squash on main" &&
            git update-ref refs/remotes/origin/main main && git checkout -q feature &&
            git merge -q --no-ff --no-edit -m "Merge remote-tracking branch 'origin/main'" main
    ) >/dev/null 2>&1
}
attest() {
    local d="$case_dir/$1"
    shift
    out="$(cd "$d" && env "$@" bash "$range_check" --attest platforms --base "$(git rev-parse origin/main)" 2>&1)"
    rc=$?
}
forward attested "feat: ACME-1 attested$trailers" || fail setup-attested-branch
forward unattested "feat: ACME-1 no trailers" || fail setup-unattested-branch
attest attested
echo "merge-forward tip, attested branch: exit $rc ($out)"
[ "$rc" = 0 ] || fail "attested-merge-forward-refused-$rc"
attest unattested
echo "merge-forward tip, unattested branch: exit $rc ($out)"
[ "$rc" = 1 ] || fail "unattested-merge-forward-exit-$rc"
attest attested GITHUB_REF=refs/pull/1/merge
echo "the same tip read as refs/pull/1/merge: exit $rc ($out)"
[ "$rc" = 1 ] || fail "pull-merge-ref-exit-$rc"

echo "EVIDENCE-CLAIM holds"
