#!/usr/bin/env bash
# evidence: repo-harness.sh seeds a disposable local test repo that a builder can push and branch in and reset to its seed, and hard-refuses with exit 2 every spelling of the production repository (slug, https, ssh, .git, userinfo, query, case) as a target while accepting a test-named repo.
# verify: feature
# mutate: scripts/testing/repo-harness.sh:115
# not-shown: a push to the real GitHub test repository, which the operator creates once (https://github.com/yotamleo-org/himmel-test-sandbox)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/testing/repo-harness.sh ] || fail no-test-repo-script

d="$(mktemp -d "${TMPDIR:?}/ev-13118.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
export HIMMEL_TEST_REPOS_JSON="$d/none.json"
unset HIMMEL_TEST_GITHUB_REPO HIMMEL_TEST_LOCAL_REPO
trs() { bash scripts/testing/repo-harness.sh "$@"; }

for v in "yotamleo-org/Himmel" "YOTAMLEO-ORG/HIMMEL/" "https://github.com/yotamleo-org/Himmel.git" "git@github.com:yotamleo-org/Himmel.git" "ssh://git@github.com/yotamleo/Himmel?a=1"; do # env-literal-ok: negative-control production spellings
  err="$(trs validate-target "$v" 2>&1 >/dev/null)"; rc=$?
  [ "$rc" = 2 ] || fail "production-not-refused-rc$rc"
  case "$err" in *"production repository"*) ;; *) fail "production-refusal-unnamed" ;; esac
done
[ "$(trs validate-target "yotamleo-org/himmel-test-sandbox")" = "yotamleo-org/himmel-test-sandbox" ] || fail test-repo-refused # env-literal-ok: a test-named target

trs init-local "$d/bare.git" >/dev/null || fail init-local
compgen -G "$d/bare.git/.*test-repo" >/dev/null || fail no-sentinel
seed="$(git -C "$d/bare.git" rev-parse --verify refs/heads/main)" || fail no-seed
git clone -q "$d/bare.git" "$d/c" 2>/dev/null || fail clone
(cd "$d/c" && echo x >x && git add x && git -c user.name=t -c user.email=t@example.invalid commit -q -m x && git push -q origin HEAD:refs/heads/feat) || fail push
trs reset-local "$d/bare.git" >/dev/null || fail reset
[ -n "$seed" ] && [ "$(git -C "$d/bare.git" rev-parse --verify refs/heads/main)" = "$seed" ] || fail main-not-at-seed
git -C "$d/bare.git" rev-parse -q --verify refs/heads/feat >/dev/null && fail branch-survived-reset
mkdir "$d/plain"
trs reset-local "$d/plain" >/dev/null 2>&1
[ $? = 2 ] || fail unmarked-dir-not-refused
echo "EVIDENCE-CLAIM holds"
