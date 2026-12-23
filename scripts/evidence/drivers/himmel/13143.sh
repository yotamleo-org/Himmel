#!/usr/bin/env bash
# evidence: with the shipped scripts/ci/suite-reasons.tsv, pr-check-offbox.sh picks all of its offbox suites, at least 31, for a sandbox, keeps a suite on the station when the head changes a file of its row, and every file a row names exists; pr-check-prepublish.sh check, with the operator's setting on and every suite slot of the station held, takes a clean sandbox pass as its receipt, asks the station for no suite and writes a certificate that verify accepts; pr-check-offbox.sh sends one exact git tree to a sandbox and gives a passing suite a pass verdict, and it accepts nothing (exit 75) from a run whose suite leaves a file in the checkout; boat-pool.sh runs a command over a payload folder in a sandbox no worktree run shares, reuses it after exit 0 and deletes it after exit 7; it reuses one sandbox for three commands, pushes the plain files but no secret path (bots.env and secrets.json included), deletes the sandbox at its idle TTL and sends no start while extra starts are not set to fail, all against a fake boat CLI; check-hooks-on-pr-range.sh --attest passes an attested branch whose tip merged origin/main forward, still fails an unattested one, and still reads a PR merge ref as HEAD^1..HEAD^2.
# verify: feature
# mutate: scripts/ci/suite-reasons.tsv::scripts/usage/test-usage.sh
# not-shown: a run of the listed suites on a real sandbox, and that none of them checks less there; the pull request names how that was read and run (https://github.com/yotamleo-org/Himmel)
# not-shown: a sandbox red, a skip, a partial or failed sandbox run and the setting being off, which test-pr-check-prepublish.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: the client's other refusals and its verdict rule, which test-pr-check-offbox.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: a live boat.dev account, real sandboxes, their own TTL stop and billing (https://docs.boat.dev/cli-reference.md)
# not-shown: a payload run that is interrupted, killed or outlives its lease, which the pool suite covers (https://github.com/yotamleo-org/Himmel)
# not-shown: the prepublish reuse of passed suites and its evidence step ahead of the suites, which the prepublish suite covers (https://github.com/yotamleo-org/Himmel)
# not-shown: the GitHub Actions run itself (a real refs/pull/<N>/merge checkout), set here through GITHUB_REF on a local fixture (https://docs.github.com/en/actions)
# not-shown: the other file names the pool filter newly refuses, which the pool suite covers (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool
[ -x scripts/cr/pr-check-offbox.sh ] || fail no-offbox-client
grep -q offbox_batch scripts/cr/pr-check-prepublish.sh || fail prepublish-has-no-offbox-step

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
    echo 'placeholder' >bots.env
    echo 'placeholder' >conf/secrets.json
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
if grep -qE ' (\.npmrc|conf/app\.local\.json|keys/id_rsa|bots[.]env|conf/secrets[.]json)$' "$fake/pushed.log"; then fail secret-path-pushed; fi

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

limits fail
mkdir "$case_dir/payload" || fail setup-payload
echo delta >"$case_dir/payload/p.txt"
payload() { pool run --billed --payload "$case_dir/payload" -- "$@"; }
leased() { grep -oE '(started|reused) bx_[a-z0-9]+' "$case_dir/err"; }
pool run --billed --worktree "$wt" -- true
[ "$rc" = 0 ] || fail "worktree-run-exit-$rc"
payload sh -c 'cat p.txt'
echo "payload run 1 beside an idle worktree sandbox: exit $rc, printed $(cat "$case_dir/out"), $(leased)"
[ "$rc" = 0 ] && [ "$(cat "$case_dir/out")" = delta ] && [ "$(leased)" = 'started bx_fake3' ] || fail "payload-run-1-exit-$rc"
payload sh -c 'exit 7'
echo "payload run 2: exit $rc, $(leased)"
[ "$rc" = 7 ] && [ "$(leased)" = 'reused bx_fake3' ] || fail "payload-run-2-exit-$rc"
payload true
echo "payload run 3 after exit 7: exit $rc, $(leased), $(tail -n 1 "$fake/ended.log")"
[ "$rc" = 0 ] && [ "$(leased)" = 'started bx_fake4' ] || fail failed-payload-sandbox-reused
grep -qx 'delete bx_fake3' "$fake/ended.log" || fail failed-payload-sandbox-not-deleted

suite="$(HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-offbox.sh cold-guest stray-file-voids 2>&1)"
rc=$?
echo "the client's own suite, two cases: exit $rc"
grep -E '^(PASS|FAIL|SKIP) ' <<<"$suite" | cut -c 1-160
[ "$rc" = 0 ] || fail "offbox-cases-exit-$rc"
grep -q '^PASS cold-guest: exit 0' <<<"$suite" || fail honest-offbox-run-not-shown
grep -q '^PASS stray-file-voids: refused, with the path' <<<"$suite" || fail changed-checkout-refusal-not-shown

suite="$(bash scripts/cr/test-pr-check-prepublish.sh offbox-pass-takes-no-slot 2>&1)"
rc=$?
echo "the prepublish suite, a check with every station slot held: exit $rc"
grep -E '^(PASS|FAIL|SKIP) ' <<<"$suite" | cut -c 1-160
[ "$rc" = 0 ] || fail "prepublish-case-exit-$rc"
grep -Fxq 'PASS offbox-pass-takes-no-slot' <<<"$suite" || fail prepublish-pass-not-shown

anchor="$case_dir/anchor" off="$case_dir/off" table=scripts/ci/suite-reasons.tsv
mkdir -p "$anchor"/scripts/{cr,ci,machine-setup,station-ops,vm/boat,hooks/lib} "$anchor"/.github/{workflows,ci-image} "$off/home/.himmel" || fail setup-anchor
cp -R scripts/lib "$anchor/scripts/" || fail setup-anchor
cp -R scripts/vm/boat/lib "$anchor/scripts/vm/boat/" || fail setup-anchor
for f in scripts/hooks/lib/hook-jq.sh scripts/cr/pr-check-offbox.sh scripts/cr/pr-check-offbox.guest.sh "$table" \
    scripts/machine-setup/installer-pins.sh scripts/station-ops/gcp-worker.sh .github/workflows/ci.yml .github/ci-image/requirements-shellcheck.txt; do
    cp "$f" "$anchor/$f" || fail setup-anchor
done
printf '#!/usr/bin/env bash\necho "boat-pool: no sandbox in this test" >&2\nexit 125\n' >"$anchor/scripts/vm/boat/boat-pool.sh" || fail setup-anchor
echo '{"policy":{"PREPUBLISH_OFFBOX":"boat"}}' >"$off/home/.himmel/config.json"
awk -F '\t' '$1 == "offbox" {print $2}' "$table" | LC_ALL=C sort >"$off/list"
helper=$(awk -F '\t' '$1 == "offbox" && $2 == "scripts/handover/chief-kit/test-ready-check-e.sh" {split($3, f, " "); print f[2]}' "$table")
[ -n "$helper" ] || fail no-row-with-a-helper
awk -F '\t' '$1 == "offbox" {print $3}' "$table" | tr ' ' '\n' >"$off/files"
while IFS= read -r f; do [ -f "$f" ] || fail "row-names-a-missing-file-$f"; done <"$off/files"
(
    mkdir -p "$off/wt/${helper%/*}" && cd "$off/wt" && git init -q -b main . && git config user.name t && git config user.email t@localhost &&
        git remote add origin https://github.com/acme/repo.git && echo 1 >note.txt && git add -A && git commit -q -m "chore: base" && git tag base &&
        echo 2 >note.txt && git commit -q -am "docs: note" && git tag note && echo 1 >"$helper" && git add -A && git commit -q -m "test: helper" && git tag helper
) || fail setup-offbox-repository
picked() {
    (cd "$off/wt" && HOME="$off/home" HIMMEL_REPO="$anchor" bash "$anchor/scripts/cr/pr-check-offbox.sh" run --mode batch \
        --base "$(git rev-parse base)" --head "$(git rev-parse "$1")" --list "$off/list" --jobs 1 --out "$off/out-$1") >/dev/null 2>"$off/err"
    rc=$?
    tail -n 1 "$off/wt/.git/offbox-runs.jsonl" | jq -r '.none[]' | LC_ALL=C sort >"$off/picked-$1"
}
picked note
echo "a head that changes no row's file: exit $rc, $(tail -n 1 "$off/err"), picked $(wc -l <"$off/picked-note") of $(wc -l <"$off/list") suites"
[ "$rc" = 75 ] && [ "$(wc -l <"$off/picked-note")" -ge 31 ] || fail listed-suites-not-picked
cmp -s "$off/list" "$off/picked-note" || fail other-suites-picked
picked helper
echo "a head that changes $helper: exit $rc, picked $(wc -l <"$off/picked-helper") suites"
[ "$rc" = 75 ] && [ -s "$off/picked-helper" ] || fail no-suite-picked-beside-the-changed-row
if grep -Fxq scripts/handover/chief-kit/test-ready-check-e.sh "$off/picked-helper"; then fail changed-row-left-the-station; fi

range_check="$PWD/scripts/ci/check-hooks-on-pr-range.sh"
export HOME="$case_dir/home" GIT_CONFIG_NOSYSTEM=1
unset GIT_CONFIG_GLOBAL
trailers=$'\n\nPlatforms tested: linux\nSecurity reviewed: manual, read the diff'
forward() {
    local d="$case_dir/$1"
    (
        mkdir -p "$d/scripts" && cd "$d" && git init -q -b main . &&
            git config user.name t && git config user.email t@localhost &&
            echo base >scripts/base.sh && git add -A && git commit -q -m "chore: base" &&
            git checkout -q -b feature && echo new >scripts/new.sh && git add -A && git commit -q -m "$2" &&
            git checkout -q main && echo main >scripts/main-only.sh && git add -A && git commit -q -m "feat: ACME-2 squash on main" &&
            git update-ref refs/remotes/origin/main main && git checkout -q feature &&
            git merge -q --no-ff --no-edit -m "Merge remote-tracking branch 'origin/main'" main
    ) >/dev/null 2>&1
}
attest() {
    out="$(cd "$case_dir/$1" && GITHUB_REF="${2:-}" bash "$range_check" --attest platforms --base "$(git rev-parse origin/main)" 2>&1)"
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
attest attested refs/pull/1/merge
echo "the same tip read as refs/pull/1/merge: exit $rc ($out)"
[ "$rc" = 1 ] || fail "pull-merge-ref-exit-$rc"

echo "EVIDENCE-CLAIM holds"
