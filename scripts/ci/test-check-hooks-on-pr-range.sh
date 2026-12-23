#!/usr/bin/env bash
# Hermetic test for scripts/ci/check-hooks-on-pr-range.sh. Builds
# throw-away repos shaped like a CI PR checkout (a detached merge commit whose
# first parent is the base tip and second parent the PR head) and asserts the
# verdict of the real hooks run through the wrapper.
# shellcheck disable=SC2046  # attest_args prints an argument word list on purpose
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
W="$REPO_ROOT/scripts/ci/check-hooks-on-pr-range.sh"
PLAT=scripts/hooks/check-platforms-tested.sh
SEC=scripts/hooks/check-security-reviewed.sh
DOC=scripts/hooks/check-doc-guard.sh
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/fixture-tempdir.sh"
[ -f "$W" ] || { echo "FAIL: $W not found"; exit 1; }
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }
expect() {
  if [ "$3" -eq "$2" ]; then pass "$1"; else fail "$1: want rc$2, got rc$3: $4"; fi
}

mkpr() {
  local d="$1" m1="$2" m2="${3:-}" f
  [ -n "$d" ] && [ -d "$d" ] || { echo "FAIL: fixture directory missing ('$d')"; exit 1; }
  (
    set -e
    fixture_enter_git_init_dir "$d" || exit 1
    git init -q -b main
    git config user.email t@e; git config user.name t
    mkdir -p docs scripts .claude/commands
    echo cat > docs/commands-catalog.md
    git add -A; git commit -q -m "chore: base"
    git checkout -q -b pr
    for f in ${PR_FILES:-scripts/new.sh}; do
      mkdir -p "$(dirname "$f")"; echo "$f" > "$f"; git add "$f"
    done
    git commit -q -m "$m1"
    if [ -n "$m2" ]; then
      if [ -n "${PR_SECOND_EMPTY:-}" ]; then
        git commit -q --allow-empty -m "$m2"
      else
        echo two > "${PR_SECOND:-docs/note.md}"; git add -A; git commit -q -m "$m2"
      fi
    fi
    git checkout -q main
    mkdir -p scripts; echo main > scripts/main-only.sh; git add -A; git commit -q -m "chore: main moved on"
    git merge -q --no-ff --no-edit pr
    git checkout -q --detach HEAD
  ) || { echo "FAIL: fixture setup for $d"; exit 1; }
}
run() { ( cd "$1" && shift && env -u GITHUB_EVENT_NAME -u GITHUB_REF bash "$W" "$@" 2>&1 ); }
mkfwd() {
  local main pr
  if ! { main="$(git -C "$1" rev-parse 'HEAD^1')" && pr="$(git -C "$1" rev-parse 'HEAD^2')" \
    && { [ -z "${2:-}" ] || main="$(git -C "$1" commit-tree 'HEAD^1^{tree}' -p 'HEAD^1^' -m "$2")"; } \
    && git -C "$1" update-ref refs/remotes/origin/main "$main" \
    && git -C "$1" checkout -q --detach "$pr" \
    && git -C "$1" merge -q --no-ff --no-edit -m "Merge remote-tracking branch 'origin/main'" "$main"; }; then
    echo "FAIL: merge-forward fixture setup for $1"; exit 1
  fi
}
mk() { local t; t="$(fixture_mktemp_dir)" || exit 1; echo "$t"; }

TRAIL=$'\n\nPlatforms tested: linux\nSecurity reviewed: manual — read the diff'
BAD='Security reviewed: outbound write is one PR comment'
GOOD='Security reviewed: ad-hoc — reason'

if grep -q -e '--attest' "$W"; then form=new; else form=old; fi
echo "form=$form"
attest_args() {
  local kind="$1" hook; shift
  if [ "$form" = new ]; then echo "--attest $kind $*"; return; fi
  case "$kind" in platforms) hook=$PLAT ;; *) hook=$SEC ;; esac
  echo "--first-commit $* -- $hook"
}
if [ "$form" = new ]; then pass "form=new: the wrapper takes --attest"; else fail "form=new: the wrapper takes --attest (form=old)"; fi

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"
out="$( cd "$t" && PLATFORMS_TESTED_NO_FETCH=1 bash "$REPO_ROOT/$PLAT" 2>&1 )"; rc=$?
expect "RED control: bare hook on a detached merge ref passes vacuously" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "no Platforms tested -> rc1" 1 "$rc" "$out"
out="$(run "$t" $(attest_args security))"; rc=$?
expect "no Security reviewed -> rc1" 1 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 attested$TRAIL"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "first commit attested -> platforms rc0" 0 "$rc" "$out"
out="$(run "$t" $(attest_args security))"; rc=$?
expect "first commit attested -> security rc0" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 first" "fix: ACME-1 second$TRAIL"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "trailer only in second commit -> rc0" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 skip

[skip platforms-check]"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "first-commit [skip platforms-check], no trailer -> rc1" 1 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 first

Platforms tested: linux
$BAD" "fix: ACME-1 second

$GOOD"
out="$(run "$t" $(attest_args security))"; rc=$?
expect "split verdict (security): bad token first, good later -> rc0" 0 "$rc" "$out"
rm -rf "$t"
t="$(mk)"; mkpr "$t" "feat: ACME-1 first

Platforms tested: yes
$GOOD" "fix: ACME-1 second

Platforms tested: linux"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "split verdict (platforms): yes first, linux later -> rc0" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; PR_SECOND_EMPTY=1 mkpr "$t" "feat: ACME-1 no trailer" "chore: ACME-1 attest

Platforms tested: linux
$GOOD"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "named fix (platforms): an empty follow-up commit with the line -> rc0" 0 "$rc" "$out"
out="$(run "$t" $(attest_args security))"; rc=$?
expect "named fix (security): an empty follow-up commit with the line -> rc0" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 first

Platforms tested: linux
$BAD"
out="$(run "$t" $(attest_args security))"; rc=$?
expect "malformed-only security line -> rc1" 1 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 x

Platforms tested: linux
$BAD"
(
  trap "exit 1" ERR
  cd "$t"
  main="$(git rev-parse 'HEAD^1')"; pr="$(git rev-parse 'HEAD^2')"
  fork="$(git rev-parse "$pr~1")"
  git checkout -q --detach "$fork"
  echo s > side.txt; git add side.txt; git commit -q -m "chore: ACME-1 side"
  s="$(git rev-parse HEAD)"
  git checkout -q --detach "$pr"
  git merge -q --no-ff -m "Merge side

$GOOD" "$s"
  echo three > scripts/three.sh; git add scripts/three.sh; git commit -q -m "fix: ACME-1 bare"
  c3="$(git rev-parse HEAD)"
  mg="$(git commit-tree "$(git rev-parse "$c3^{tree}")" -p "$main" -p "$c3" -m "merge ref")"
  git checkout -q --detach "$mg"
)
setup_rc=$?
[ "$setup_rc" -eq 0 ] || fail "incident-shape fixture setup"
out="$(run "$t" $(attest_args security))"; rc=$?
expect "incident shape (GOOD only on a merge) -> rc1" 1 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 x$TRAIL"
orphan="$(git -C "$t" commit-tree "$(git -C "$t" rev-parse 'HEAD^{tree}')" -m "unrelated root")"
git -C "$t" checkout -q --detach 'HEAD^2'
out="$(run "$t" $(attest_args platforms --base "$orphan"))"; rc=$?
expect "helper cannot evaluate (no merge base) -> rc2" 2 "$rc" "$out"
case "$out" in *"ATTEST ERROR"*) pass "helper failure names ATTEST ERROR" ;; *) fail "helper failure names ATTEST ERROR: $out" ;; esac
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"
b="$(mk)"
printf '#!/bin/sh\necho "Platforms tested: linux"\necho "Security reviewed: manual"\n' > "$b/gh"; chmod +x "$b/gh"
out="$( cd "$t" && PATH="$b:$PATH" bash "$W" $(attest_args platforms) 2>&1 )"; rc=$?
expect "PR-body attestation ignored -> rc1" 1 "$rc" "$out"
rm -rf "$t" "$b"

t="$(mk)"; PR_FILES=docs/readme.md mkpr "$t" "docs: ACME-1 words"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "docs-only PR -> platforms rc0" 0 "$rc" "$out"
out="$(run "$t" $(attest_args security))"; rc=$?
expect "docs-only PR -> security rc0" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "chore(deps): bump x"
out="$( cd "$t" && TICKET_ID_TRUSTED_AUTHOR='dependabot[bot]' bash "$W" $(attest_args security) 2>&1 )"; rc=$?
expect "dependabot author exempt -> rc0" 0 "$rc" "$out"
out="$( cd "$t" && TICKET_ID_TRUSTED_AUTHOR='someone' bash "$W" $(attest_args security) 2>&1 )"; rc=$?
expect "other author not exempt -> rc1" 1 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; PR_FILES=".claude/commands/new.md" mkpr "$t" "feat: ACME-1 add command"
out="$(run "$t" -- $DOC --pre-push)"; rc=$?
expect "command added, catalog untouched -> rc1" 1 "$rc" "$out"
rm -rf "$t"
t="$(mk)"; PR_FILES=".claude/commands/new.md docs/commands-catalog.md" mkpr "$t" "feat: ACME-1 add command"
out="$(run "$t" -- $DOC --pre-push)"; rc=$?
expect "command added with catalog update -> rc0" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"
git -C "$t" checkout -q --detach 'HEAD^1'
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "no range -> rc0" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"
git -C "$t" checkout -q --detach 'HEAD^2'
out="$(run "$t" $(attest_args platforms --base 'HEAD^'))"; rc=$?
expect "--base on a plain HEAD -> rc1" 1 "$rc" "$out"
rm -rf "$t"

out="$(run "$REPO_ROOT" -- scripts/ci/check-no-secrets.sh)"; rc=$?
expect "non-hook path refused -> rc2" 2 "$rc" "$out"

out="$(timeout 10 bash "$W" --base 2>&1)"; rc=$?
expect "--base without a value -> rc2" 2 "$rc" "$out"

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"
git -C "$t" checkout -q --detach 'HEAD^2'
out="$(run "$t" $(attest_args platforms --base deadbeefdeadbeef))"; rc=$?
expect "unresolvable --base -> rc2" 2 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 x$TRAIL"
(
  set -e
  cd "$t"
  main="$(git rev-parse 'HEAD^1')"; old="$(git rev-parse 'HEAD^1~1')"
  git checkout -q --detach "$main"
  mkdir -p scripts; echo evil > scripts/evil.sh; git add scripts/evil.sh
  tree="$(git write-tree)"
  tip="$(git commit-tree "$tree" -p "$main" -p "$old" -m "merge only")"
  m="$(git commit-tree "$tree" -p "$main" -p "$tip" -m "merge")"
  git checkout -q --detach "$m"
)
setup_rc=$?
[ "$setup_rc" -eq 0 ] || fail "merge-only fixture setup"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "merge-only range, unattested script -> rc1" 1 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 x$TRAIL"
(
  set -e
  cd "$t"
  main="$(git rev-parse 'HEAD^1')"; old="$(git rev-parse 'HEAD^1~1')"
  git checkout -q --detach "$main"
  mkdir -p scripts; echo evil > scripts/evil.sh; git add scripts/evil.sh
  tree1="$(git write-tree)"
  m1="$(git commit-tree "$tree1" -p "$main" -p "$old" -m "merge first")"
  git checkout -q --detach "$m1"
  echo note > docs-note.md; git add docs-note.md
  git commit -q -m "feat: ACME-1 later$TRAIL"
  c="$(git rev-parse HEAD)"
  m="$(git commit-tree "$(git write-tree)" -p "$main" -p "$c" -m "merge")"
  git checkout -q --detach "$m"
)
setup_rc=$?
[ "$setup_rc" -eq 0 ] || fail "merge-first fixture setup"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "unattested first merge, attested later commit -> rc0" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 x$TRAIL"
(
  trap "exit 1" ERR
  cd "$t"
  main="$(git rev-parse 'HEAD^1')"; old="$(git rev-parse 'HEAD^1~1')"
  git checkout -q --detach "$main"
  mkdir -p scripts; echo evil > scripts/evil.sh; git add scripts/evil.sh
  tree1="$(git write-tree)"
  m1="$(git commit-tree "$tree1" -p "$main" -p "$old" -m "merge first$TRAIL")"
  git checkout -q --detach "$m1"
  echo note > docs-note.md; git add docs-note.md
  git commit -q -m "feat: ACME-1 later"
  c="$(git rev-parse HEAD)"
  m="$(git commit-tree "$(git write-tree)" -p "$main" -p "$c" -m "merge")"
  git checkout -q --detach "$m"
)
setup_rc=$?
[ "$setup_rc" -eq 0 ] || fail "trailer-bearing merge-first fixture setup"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "trailer only on a first merge, later commit bare -> rc1" 1 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"
sh="$(mk)"; rmdir "$sh"
git clone -q --depth 1 "file://$t" "$sh" 2>/dev/null || fail "shallow clone fixture"
out="$( cd "$sh" && GITHUB_EVENT_NAME=pull_request bash "$W" $(attest_args platforms) 2>&1 )"; rc=$?
expect "pull_request, shallow merge ref -> rc2" 2 "$rc" "$out"
out="$( cd "$sh" && env -u GITHUB_EVENT_NAME bash "$W" $(attest_args platforms) 2>&1 )"; rc=$?
expect "push (no PR event), shallow merge ref -> still rc0" 0 "$rc" "$out"
rm -rf "$t" "$sh"

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"
git -C "$t" checkout -q --detach 'HEAD^2'
out="$( cd "$t" && GITHUB_EVENT_NAME=pull_request bash "$W" $(attest_args platforms --base HEAD) 2>&1 )"; rc=$?
expect "pull_request, empty range -> rc2" 2 "$rc" "$out"
out="$( cd "$t" && env -u GITHUB_EVENT_NAME bash "$W" $(attest_args platforms --base HEAD) 2>&1 )"; rc=$?
expect "push (no PR event), empty range -> still rc0" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 base"
(
  set -e
  cd "$t"
  main="$(git rev-parse 'HEAD^1')"; pr="$(git rev-parse 'HEAD^2')"
  fork="$(git rev-parse "$pr~1")"
  git checkout -q --detach "$fork"
  mkdir -p scripts; echo a > scripts/a.sh; git add scripts/a.sh
  git commit -q -m "feat: ACME-1 A unattested"
  a="$(git rev-parse HEAD)"
  git checkout -q --detach "$fork"
  echo c > c.txt; git add c.txt
  GIT_COMMITTER_DATE="2000-01-01T00:00:00" git commit -q -m "feat: ACME-1 C backdated$TRAIL"
  c="$(git rev-parse HEAD)"
  git checkout -q --detach "$a"
  git merge -q --no-ff -m "Merge C" "$c"
  m="$(git rev-parse HEAD)"
  git checkout -q --detach "$main"
  mg="$(git commit-tree "$(git rev-parse "$m^{tree}")" -p "$main" -p "$m" -m "merge ref")"
  git checkout -q --detach "$mg"
)
setup_rc=$?
[ "$setup_rc" -eq 0 ] || fail "backdated fixture setup"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "backdated attested commit counts (no first commit) -> rc0" 0 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 attested$TRAIL"; mkfwd "$t"
up="$(git -C "$t" rev-parse origin/main)"
out="$(run "$t" $(attest_args platforms --base "$up"))"; rc=$?
expect "merge-forward tip, attested branch, --base -> platforms rc0" 0 "$rc" "$out"
out="$(run "$t" $(attest_args security --base "$up"))"; rc=$?
expect "merge-forward tip, attested branch, --base -> security rc0" 0 "$rc" "$out"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "merge-forward tip, attested branch, origin/main only -> rc0" 0 "$rc" "$out"
out="$(run "$t" $(attest_args platforms --base "$(git -C "$t" merge-base 'HEAD^1' 'HEAD^2')"))"; rc=$?
expect "merge-forward tip, attested branch, --base older than the merged main -> rc0" 0 "$rc" "$out"
out="$( cd "$t" && GITHUB_REF=refs/pull/1/merge env -u GITHUB_EVENT_NAME bash "$W" $(attest_args platforms --base "$up") 2>&1 )"; rc=$?
expect "GITHUB_REF=refs/pull/N/merge keeps HEAD^1..HEAD^2 (base side unattested) -> rc1" 1 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"; mkfwd "$t"
up="$(git -C "$t" rev-parse origin/main)"
out="$(run "$t" $(attest_args platforms --base "$up"))"; rc=$?
expect "merge-forward tip, unattested branch, --base -> rc1" 1 "$rc" "$out"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "merge-forward tip, unattested branch, origin/main only -> rc1" 1 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"; mkfwd "$t" "chore: main attested$TRAIL"
out="$(run "$t" $(attest_args platforms --base "$(git -C "$t" merge-base 'HEAD^1' 'HEAD^2')"))"; rc=$?
expect "merge-forward tip, unattested branch, attested main, --base older than the merged main -> rc1" 1 "$rc" "$out"
if ! { git -C "$t" update-ref refs/remotes/origin/master refs/remotes/origin/main \
  && git -C "$t" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master \
  && git -C "$t" update-ref refs/remotes/origin/main "$(git -C "$t" merge-base 'HEAD^1' 'HEAD^2')"; }; then
  fail "origin/master default fixture setup"
fi
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "merge-forward of a default origin/master, unattested branch, older origin/main -> rc1" 1 "$rc" "$out"
rm -rf "$t"

t="$(mk)"; mkpr "$t" "feat: ACME-1 no trailers"
git -C "$t" update-ref refs/remotes/origin/main 'HEAD^1' || fail "origin/main fixture setup"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "synthetic merge ref with origin/main, unattested PR -> rc1" 1 "$rc" "$out"
rm -rf "$t"
t="$(mk)"; mkpr "$t" "feat: ACME-1 attested$TRAIL"
git -C "$t" update-ref refs/remotes/origin/main 'HEAD^1' || fail "origin/main fixture setup"
out="$(run "$t" $(attest_args platforms))"; rc=$?
expect "synthetic merge ref with origin/main, attested PR -> rc0" 0 "$rc" "$out"
git -C "$t" update-ref refs/remotes/origin/master 'HEAD^2' || fail "origin/master fixture setup"
out="$(run "$t" $(attest_args platforms --base "$(git -C "$t" rev-parse 'HEAD^1')"))"; rc=$?
expect "synthetic merge ref whose PR tip is in origin/master, origin/main present -> rc0" 0 "$rc" "$out"
out="$( cd "$t" && GITHUB_REF=refs/pull/1/merge env -u GITHUB_EVENT_NAME bash "$W" $(attest_args security) 2>&1 )"; rc=$?
expect "synthetic merge ref under GITHUB_REF, attested PR -> rc0" 0 "$rc" "$out"
rm -rf "$t"

job_has_full_fetch() {
  awk -v job="$2" '
    $0 ~ "^  " job ":[[:space:]]*$" { inj=1; next }
    inj && /^  [A-Za-z0-9_-]+:/ { inj=0 }
    inj && /^[[:space:]]*fetch-depth:[[:space:]]*0[[:space:]]*(#.*)?$/ { found=1 }
    END { exit !found }' "$1"
}
CI="$REPO_ROOT/.github/workflows/ci.yml"
job=ci-quick
job_has_full_fetch "$CI" "$job"; rc=$?
expect "ci.yml $job pins fetch-depth: 0" 0 "$rc" "$job"
fx="$(mk)/ci.yml"
grep -v -E "^[[:space:]]*fetch-depth:[[:space:]]*0[[:space:]]*(#.*)?$" "$CI" > "$fx"
job_has_full_fetch "$fx" "$job"; rc=$?
expect "ci.yml without fetch-depth: 0 fails the pin ($job)" 1 "$rc" "$job"
rm -rf "$(dirname "$fx")"

echo
if [ "$failures" -gt 0 ]; then echo "$failures FAILED"; exit 1; fi
echo "all passed"
