#!/usr/bin/env bash
# evidence: a branch that brings its own ignore list for a secret finding is refused before its upload, paid starts not yet rated count toward the credit limit, and a start stopped by a signal has its machine deleted, all against fake instabox and gitleaks programs.
# verify: fix
# mutate: scripts/vm/boat/boat-pool.sh::$SCRATCH/tree/.gitleaksignore" ] || mv
# not-shown: a real InstaBox account; nothing was started or bought there (https://github.com/yotamleo-org/Himmel)
# not-shown: the real gitleaks; the stand-in obeys an ignore file in the scanned folder, as gitleaks does (https://github.com/gitleaks/gitleaks)
set -u
umask 022
unset "${!GIT_@}"

ticket=123
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-pool.sh ] || fail no-boat-pool

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14390.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
fake="$case_dir/fake" wt="$case_dir/wt" home="$case_dir/home"
mkdir -p "$case_dir/bin" "$fake" "$case_dir/state" "$case_dir/evidence/gates" "$case_dir/policy" "$wt" || fail setup-dirs
if [ -f scripts/vm/boat/fixtures/fake-instabox.sh ]; then
    cp scripts/vm/boat/fixtures/fake-instabox.sh "$case_dir/bin/instabox" || fail setup-cli
else
    printf '%s\n' '#!/usr/bin/env bash' 'exit 1' >"$case_dir/bin/instabox" || fail setup-cli
fi
if [ -f scripts/vm/boat/fixtures/pool-home.sh ]; then
    . scripts/vm/boat/fixtures/pool-home.sh || fail setup-home
else
    pool_settings() { cat >/dev/null; }
    pool_barred() { :; }
    pool_public() { :; }
    pool_publishes() { :; }
fi
cat >"$case_dir/bin/gitleaks" <<'STUB' || fail setup-cli
#!/usr/bin/env bash
if [ "$1" = stdin ]; then cat >/dev/null; exit 0; fi
if [ "$1" = dir ]; then [ -f .gitleaksignore ] || ! grep -rq PLANTED-SECRET .; fi
STUB
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$case_dir/bin/boat" || fail setup-cli
chmod +x "$case_dir/bin/boat" "$case_dir/bin/instabox" "$case_dir/bin/gitleaks" || fail setup-cli

echo '{"account_id":"acct_1","plan":"trial"}' >"$case_dir/state/config.json"
echo 1797768000 >"$case_dir/clock"
pool_barred "$home" 98765 || fail setup-barred
cat >"$case_dir/policy/boat-fallback.sh" <<'POLICY'
INSTA_HOME=${BASH_SOURCE[0]%/*}
insta_may() { :; }
POLICY
echo 98765 >"$case_dir/policy/stay-on-boat"
places() {
    jq -n --arg policy "$case_dir/policy" --argjson extra "$1" '{vm: {places: [{kind: "instabox", atOnce: 3, startsPerDay: 7, org: "demo",
        snapshot: "clean", repository: "https://github.com/example/project", policyDir: $policy} + $extra]}}' | pool_settings "$home" || fail setup-places
}
usage() {
    jq -cn '{org: {id: "demo"}, machines: 0, limits: {maxMachines: 4}, cost: {autoTopUp: false, allowanceUSD: 4, creditsUSD: 6, costUSD: 1,
        extraStartsUSD: 0, overageUSD: 0, creditsUsedUSD: 5, starts: {enforced: true, extraMonthUSD: 0, nextStartUSD: 0, extraStarts: "fail",
        windows: [("day", "hour", "minute") | {window: ., used: 1, included: 8}]}}}' | jq -c "$1" >"$fake/usage" || fail setup-usage
    echo '{"limits":{"spendCapUSD":9}}' >"$fake/workspace"
}

git_t() { git -C "$wt" -c user.name=t -c user.email=t@localhost "$@"; }
cp .gitleaks.toml "$wt/" || fail setup-repo
echo alpha >"$wt/a.txt"
{ (cd "$wt" && git init -q .) && git_t add . && git_t commit -qm base && git_t checkout -qb "feat/himmel-$ticket-test" &&
    git_t remote add origin https://github.com/example/project && git_t update-ref refs/remotes/origin/main HEAD; } || fail setup-repo
{ pool_public "$case_dir/bin" && pool_publishes "$case_dir/bin" "$wt"; } || fail setup-cli

run() {
    env -i PATH="$case_dir/bin:$PATH" HOME="$home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$case_dir/bin/boat" HIMMEL_BOAT_STATE="$case_dir/state" \
        HIMMEL_BOAT_EVIDENCE="$case_dir/evidence" HIMMEL_BOAT_POOL_STATE="$case_dir/pool" HIMMEL_BOAT_CLOCK="$case_dir/clock" \
        bash scripts/vm/boat/boat-pool.sh run --billed --again --worktree "$wt" -- true >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
    made="$(grep -c '^create ' "$fake/second" 2>/dev/null)"
    removed="$(grep -c '^rm ' "$fake/second" 2>/dev/null)"
    echo "$1: exit $rc, machines made so far ${made:-0}, deleted ${removed:-0}"
}

places '{"maxCredit": 10}'
usage .
run "a clean commit"
[ "$rc" = 0 ] && [ "$made" = 1 ] || fail no-run-on-the-second-service

usage '.cost.starts.extraMonthUSD = 4'
run "paid starts not yet rated reach the credit limit"
[ "$rc" = 125 ] && [ "$made" = 1 ] || fail started-past-the-credit-limit
grep -q 'reaches maxCredit' "$case_dir/err" || fail credit-limit-not-named

usage .
echo PLANTED-SECRET >"$wt/key.txt"
echo 'key.txt:generic-api-key:1' >"$wt/.gitleaksignore"
{ git_t add . && git_t commit -qm secret; } || fail setup-repo
run "a secret with the branch's own ignore list"
[ "$rc" != 0 ] && [ "$made" = 1 ] || fail uploaded-under-the-branch-ignore-list
grep -q gitleaks "$case_dir/err" || fail scan-not-named

{ git_t rm -q key.txt .gitleaksignore && git_t commit -qm clean && git_t update-ref refs/remotes/origin/main HEAD; } || fail setup-repo
pool_publishes "$case_dir/bin" "$wt" || fail setup-cli
touch "$fake/signal"
run "a signal while the machine is starting"
[ "$rc" != 0 ] && [ "$made" = 2 ] && [ "$removed" = 2 ] || fail machine-left-behind
tail -n 1 "$fake/second" | grep -q '^rm pool-' || fail not-deleted-by-name

echo "EVIDENCE-CLAIM holds"
