#!/usr/bin/env bash
# evidence: pr-check-offbox.sh sends one exact git tree to a sandbox and gives a passing suite a pass verdict, and it accepts nothing (exit 75) from a run whose suite edits a tracked file; boat-pool.sh runs a command over a payload folder in a sandbox no worktree run shares, reuses it after exit 0 and deletes it after exit 7; it reuses one sandbox for three commands, pushes the plain files but no secret path (bots.env and secrets.json included), deletes the sandbox at its idle TTL and sends no start while extra starts are not set to fail, all against a fake boat CLI; check-hooks-on-pr-range.sh --attest passes an attested branch whose tip merged origin/main forward, still fails an unattested one, and still reads a PR merge ref as HEAD^1..HEAD^2.
# verify: feature
# mutate: scripts/cr/pr-check-offbox.sh::[ "$(result .after)" = "$tree" ]
# not-shown: the repo's real suite runner inside the sandbox (a small stand-in runs here), the other refusals and the verdict rule, which test-pr-check-offbox.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: a live boat.dev account, real sandboxes, their own TTL stop and billing (https://docs.boat.dev/cli-reference.md)
# not-shown: a payload run that is interrupted, killed or outlives its lease, which the pool suite covers (https://github.com/yotamleo-org/Himmel)
# not-shown: the prepublish reuse of passed suites and its evidence step ahead of the suites, which the prepublish suite covers (https://github.com/yotamleo-org/Himmel)
# not-shown: the GitHub Actions run itself (a real refs/pull/<N>/merge checkout), set here through GITHUB_REF on a local fixture (https://docs.github.com/en/actions)
# not-shown: the other file names the pool filter newly refuses, which the pool suite covers (https://github.com/yotamleo-org/Himmel)
# shellcheck disable=SC2015
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool
[ -x scripts/cr/pr-check-offbox.sh ] || fail no-offbox-client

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

client="$PWD/scripts/cr/pr-check-offbox.sh"
anchor="$case_dir/anchor" pub="$case_dir/pub" made="$case_dir/made" box="$case_dir/box"
mkdir -p "$anchor/scripts/cr" "$anchor/scripts/vm" "$anchor/scripts/ci" "$pub/scripts/ci" "$pub/scripts/t" "$made/node/bin" "$made/bun-linux-x64" \
    "$made/shellcheck_py-1.data/scripts" "$box/bin" "$box/fake" "$box/tmp" "$box/home/.himmel/vm/boat" "$box/home/.himmel/vm/boat-pool/prepublish" || fail setup-offbox-dirs
cp -R scripts/lib "$anchor/scripts/" && cp -R scripts/vm/boat "$anchor/scripts/vm/" && cp scripts/cr/pr-check-offbox.guest.sh "$anchor/scripts/cr/" || fail setup-anchor
for tool in node/bin/node bun-linux-x64/bun shellcheck_py-1.data/scripts/shellcheck shfmt; do printf '#!/bin/sh\n' >"$made/$tool" || fail setup-tools; done
(cd "$made" && tar -cJf node.tar.xz node && python3 -m zipfile -c bun.zip bun-linux-x64/ && python3 -m zipfile -c shellcheck.whl shellcheck_py-1.data/) || fail setup-archives
repin() {
    mkdir -p "$anchor/${1%/*}" && sed "s/\($2\)[0-9a-f]\{64\}/\1$(sha256sum "$made/$3" | cut -d ' ' -f 1)/" "$1" >"$anchor/$1" || fail "setup-pin-$3"
}
repin scripts/machine-setup/installer-pins.sh 'NODE_TARBALL_SHA256="' node.tar.xz
repin scripts/station-ops/gcp-worker.sh 'BUN_SHA256=' bun.zip
repin .github/workflows/ci.yml 'shfmt_sha=' shfmt
repin .github/ci-image/requirements-shellcheck.txt 'hash=sha256:' shellcheck.whl
cat >"$box/bin/curl" <<EOF || fail setup-curl
#!/usr/bin/env bash
url="\${!#}"
while [ "\$#" -gt 1 ]; do [ "\$1" != -o ] || to="\$2"; shift; done
case "\$url" in *node-v*) f=node.tar.xz ;; *bun-linux*) f=bun.zip ;; *shfmt_v*) f=shfmt ;; *shellcheck_py*) f=shellcheck.whl ;; *) exit 22 ;; esac
cp "$made/\$f" "\$to"
EOF
cat >"$pub/scripts/ci/run-shell-tests.sh" <<'EOF' || fail setup-runner
#!/usr/bin/env bash
bad=0 good=0
while IFS= read -r suite; do
    bash "$suite" && rc=0 || rc=$?
    echo "ran $rc $suite" >>"$SUITE_MANIFEST"
    if [ "$rc" = 0 ]; then good=$((good + 1)); echo "[PASS] $suite (0s)"; else bad=$((bad + 1)); echo "[FAIL] $suite (rc=$rc, 0s)"; fi
done <"$2"
printf '== Summary ==\n PASS: %s\n SKIP: 0\n FAIL: %s\n skipped=0 (suites counted in PASS that printed a SKIP line)\n' "$good" "$bad"
[ "$bad" = 0 ]
EOF
echo 'exit 0' >"$pub/scripts/t/test-honest.sh"
echo 'echo edited >tracked.txt' >"$pub/scripts/t/test-editor.sh"
(
    cd "$pub" && echo original >tracked.txt && git init -q -b main . && git config user.name t && git config user.email t@localhost && git add -A && git commit -q -m base &&
        git clone -q . "$box/wt" && cd "$box/wt" && git config user.name t && git config user.email t@localhost && git remote set-url origin git@github.com:acme/repo.git &&
        echo new >note.txt && git add -A && git commit -q -m change
) || fail setup-offbox-repo
printf 'offbox\tscripts/t/test-%s.sh\tscripts/t/test-%s.sh\n' honest honest editor editor >"$anchor/scripts/ci/suite-reasons.tsv"
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$box/bin/boat" && chmod +x "$box/bin/boat" "$box/bin/curl" && cp "$fake/limits.json" "$box/fake/" && echo object >"$box/fake/json" || fail setup-offbox-cli
echo '{"policy":{"PREPUBLISH_OFFBOX":"boat"}}' >"$box/home/.himmel/config.json"
jq -cn --arg e "$case_dir/evidence" '{account_id: "acct_1", plan: "trial", evidence_dir: $e}' >"$box/home/.himmel/vm/boat/config.json" || fail setup-offbox-account
printf '[url "file://%s"]\n\tinsteadOf = https://github.com/acme/repo.git\n[protocol "file"]\n\tallow = always\n' "$pub" >"$box/home/.gitconfig"
echo "$$" >"$box/home/.himmel/vm/boat-pool/prepublish/watcher.pid"
offbox() {
    echo "scripts/t/test-$1.sh" >"$box/list"
    (cd "$box/wt" && env -i PATH="$box/bin:$PATH" HOME="$box/home" TMPDIR="$box/tmp" HIMMEL_REPO="$anchor" bash "$client" run --mode batch \
        --base "$(git rev-parse HEAD~1)" --head "$(git rev-parse HEAD)" --list "$box/list" --jobs 1 --out "$box/$1") >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
}
offbox honest
verdict="$(cut -f 1-3 "$box/honest/verdicts" 2>/dev/null | tr '\t' ' ')"
echo "an honest suite off the station: exit $rc, verdict: $verdict"
[ "$rc" = 0 ] && [ "$verdict" = 'scripts/t/test-honest.sh pass 0' ] || fail "honest-offbox-run-exit-$rc"
offbox editor
echo "a suite that edits a tracked file: exit $rc, $(grep '^OFFBOX none' "$case_dir/err")"
[ "$rc" = 75 ] && [ -z "$(ls -A "$box/editor")" ] || fail "changed-checkout-accepted-exit-$rc"
grep -qx 'OFFBOX none: a suite changed the checkout: tracked.txt' "$case_dir/err" || fail changed-checkout-not-named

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
