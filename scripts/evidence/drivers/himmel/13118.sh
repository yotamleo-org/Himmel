#!/usr/bin/env bash
# evidence: repo-harness.sh seeds a disposable local test repo that a builder can push and branch in and reset to its seed, and hard-refuses with exit 2 every spelling of the production repository (slug, https, ssh, .git, userinfo, query, case) as a target while accepting a test-named repo.
# verify: feature
# mutate: scripts/testing/repo-harness.sh::case " $PROD_SLUGS " in *" $slug "*) refuse "production repository: $(shown "$slug")" ;; esac
# not-shown: a push to the real GitHub test repository, which the operator creates once (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/testing/repo-harness.sh ] || fail no-test-repo-script

d="$(mktemp -d "${TMPDIR:?}/ev-13118.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
export HIMMEL_TEST_REPOS_JSON="$d/none.json"
unset HIMMEL_TEST_GITHUB_REPO HIMMEL_TEST_LOCAL_REPO
trs() { bash scripts/testing/repo-harness.sh "$@"; }

read -r s1 s2 <<EOF
$(sed -n 's/^PROD_SLUGS="\([^"]*\)".*/\1/p' scripts/testing/repo-harness.sh)
EOF
[ -n "$s1" ] && [ -n "$s2" ] || fail no-guarded-slugs
up="$(printf '%s' "$s1" | tr '[:lower:]' '[:upper:]')"

at="@"
for v in "$s1" "$up/" "https://github.com/$s1.git" "git${at}github.com:$s1.git" "ssh://git${at}github.com/$s2?a=1" "$s2"; do
  err="$(trs validate-target "$v" 2>&1 >/dev/null)"; rc=$?
  [ "$rc" = 2 ] || fail "guarded-slug-not-refused-rc$rc"
  case "$err" in *"repository: "*) ;; *) fail "guarded-slug-refusal-unnamed" ;; esac
done
[ "$(trs validate-target "example-org/test-repo")" = "example-org/test-repo" ] || fail test-repo-refused

trs init-local "$d/bare.git" >/dev/null || fail init-local
compgen -G "$d/bare.git/.*test-repo" >/dev/null || fail no-sentinel
seed="$(git -C "$d/bare.git" rev-parse --verify refs/heads/main)" || fail no-seed
git clone -q "$d/bare.git" "$d/c" 2>/dev/null || fail clone
(cd "$d/c" && echo x >x && git add x && git -c user.name=builder -c user.email=builder@localhost commit -q -m x && git push -q origin HEAD:refs/heads/feat) || fail push
trs reset-local "$d/bare.git" >/dev/null || fail reset
[ -n "$seed" ] && [ "$(git -C "$d/bare.git" rev-parse --verify refs/heads/main)" = "$seed" ] || fail main-not-at-seed
git -C "$d/bare.git" rev-parse -q --verify refs/heads/feat >/dev/null && fail branch-survived-reset
mkdir "$d/plain"
trs reset-local "$d/plain" >/dev/null 2>&1
[ $? = 2 ] || fail unmarked-dir-not-refused
echo "EVIDENCE-CLAIM holds"
