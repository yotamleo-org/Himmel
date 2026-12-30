#!/usr/bin/env bash
# Promise: a PR that adds a test file or timed suite seconds cannot merge without a one-line promise, and a move or a delete never trips the check.
# Layer: static scan (check script, whole PR range), planted growth turns it red.
# Nearest test: test-check-host-file-read-sinks.sh builds the same throwaway-repo range; it scans added lines, not added files or the timing table, so it cannot hold this promise.
# Seen failing: case 1 (new test file, no promise) exits 1 before the script exists / without the header check.
# Deterministic: scratch repos only, no network, no clock, no fixed wait; same result from a worktree.
#
# Platform guard: POSIX bash 3.2+, git.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECK="$ROOT/scripts/ci/check-test-ratchet.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

SCRATCH="$(mktemp -d "${TMPDIR:-$HOME}/test-check-test-ratchet.XXXXXX")" || { echo "FAIL - cannot allocate scratch dir" >&2; exit 1; }
: "${SCRATCH:?}"
trap 'rm -rf "$SCRATCH"' EXIT

if [ ! -f "$CHECK" ]; then
  bad "scripts/ci/check-test-ratchet.sh does not exist"
  echo "$fails failed" >&2
  exit 1
fi

n=0
new_repo() {
  n=$((n + 1))
  D="$SCRATCH/r$n"
  {
    mkdir -p "$D/scripts/ci" "$D/scripts/x" && cd "$D" &&
    git init -q . && git config user.email t@t && git config user.name t && git config commit.gpgsign false &&
    printf '# suite\tseconds\nscripts/x/test-old.sh\t10\n' > scripts/ci/suite-durations.tsv &&
    printf '#!/usr/bin/env bash\necho old\n' > scripts/x/test-old.sh &&
    git add -A && git commit -q -m base
  } || { echo "FAIL - repo setup failed" >&2; exit 1; }
}
commit() { git add -A && git commit -q -m "${1:-change}" -m "${2:-}"; }
run_check() { OUT="$(bash "$CHECK" --range HEAD~1 2>&1)"; RC=$?; }
expect() {
  if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (rc=$RC want $2): $OUT"; fi
}

new_repo
printf '#!/usr/bin/env bash\necho new\n' > scripts/x/test-new.sh
commit
run_check; expect "1 new test file with no promise fails" 1
case "$OUT" in *"scripts/x/test-new.sh"*) ok "1b report names the file" ;; *) bad "1b no file name in: $OUT" ;; esac

new_repo
printf '#!/usr/bin/env bash\n# Promise: a deleted lock file is noticed by the sweep.\necho new\n' > scripts/x/test-new.sh
commit
run_check; expect "2 header promise passes" 0

new_repo
printf '#!/usr/bin/env bash\n# Promise: x\necho new\n' > scripts/x/test-new.sh
commit
run_check; expect "2b a one-word promise fails" 1

new_repo
printf '#!/usr/bin/env bash\necho new\n' > scripts/x/test-new.sh
commit "feat: add" "Promise: a stale lock is cleared on the next start."
run_check; expect "3 commit-message promise passes" 0

new_repo
printf 'doc\n' > scripts/x/README.md
printf 'x\n' > scripts/x/helper.sh
commit
run_check; expect "4 a non-test file needs nothing" 0

new_repo
git mv scripts/x/test-old.sh scripts/x/test-renamed.sh
commit
run_check; expect "5 a pure rename passes" 0

new_repo
git rm -q scripts/x/test-old.sh
commit
run_check; expect "6 a delete passes" 0

new_repo
mkdir -p scripts/y
git rm -q scripts/x/test-old.sh
printf '#!/usr/bin/env bash\nrm -rf nothing\necho a\necho b\necho c\necho d\necho e\n' > scripts/y/test-old.sh
commit
run_check; expect "7 a move with heavy edits (same basename) passes" 0

new_repo
mkdir -p scripts/x/fixtures
printf 'x\n' > scripts/x/fixtures/test-planted.sh
commit
run_check; expect "8 a test-named file under fixtures/ is not a test" 0

new_repo
printf '# suite\tseconds\nscripts/x/test-old.sh\t30\n' > scripts/ci/suite-durations.tsv
commit
run_check; expect "9 seconds up with no promise fails" 1
case "$OUT" in *"10.000 -> 30.000"*) ok "9b report shows 10 -> 30" ;; *) bad "9b no 10 -> 30 in: $OUT" ;; esac

new_repo
printf '# suite\tseconds\nscripts/x/test-old.sh\t30\n' > scripts/ci/suite-durations.tsv
commit "chore: refresh" "Promise: the shard balance stays within the floor."
run_check; expect "10 seconds up with a commit promise passes" 0

new_repo
printf '# suite\tseconds\nscripts/x/test-old.sh\t4\n' > scripts/ci/suite-durations.tsv
commit
run_check; expect "11 seconds down passes" 0

new_repo
git mv scripts/x/test-old.sh scripts/x/test-moved.sh
printf '# suite\tseconds\nscripts/x/test-moved.sh\t10\n' > scripts/ci/suite-durations.tsv
commit
run_check; expect "12 a renamed suite row with the same seconds passes" 0

new_repo
printf '#!/usr/bin/env bash\n# Promise: a deleted lock file is noticed by the sweep.\necho new\n' > scripts/x/test-new.sh
printf '# suite\tseconds\nscripts/x/test-old.sh\t10\nscripts/x/test-new.sh\t5\n' > scripts/ci/suite-durations.tsv
commit
run_check; expect "13 a header promise does not cover a rise in seconds" 1

new_repo
printf '#!/usr/bin/env bash\necho new\n' > scripts/x/test-new.sh
commit
before="$(git show HEAD:scripts/ci/suite-durations.tsv)"
bash "$CHECK" --range HEAD~1 >/dev/null 2>&1
if [ -z "$(git status --porcelain)" ] && [ "$before" = "$(cat scripts/ci/suite-durations.tsv)" ]; then ok "14 the table is only read"; else bad "14 the check changed the tree"; fi

new_repo
git checkout -q -b feature
printf '#!/usr/bin/env bash\necho new\n' > scripts/x/test-new.sh
commit
git checkout -q -b mergeref HEAD~1
git merge -q --no-ff feature -m "Merge feature"
OUT="$(bash "$CHECK" --range --merge-ref 2>&1)"; RC=$?
expect "15 --merge-ref sees the PR's added file" 1

new_repo
mkdir -p scripts/x/fixtures
printf 'plain\n' > scripts/x/fixtures/case.txt
commit "seed"
git mv scripts/x/fixtures/case.txt scripts/x/test-case.sh
commit
run_check; expect "18 a non-test renamed into a test path is a new test" 1

new_repo
printf '# suite\tseconds\nscripts/x/test-old.sh\t10.1\n' > scripts/ci/suite-durations.tsv
commit "seed"
printf '# suite\tseconds\nscripts/x/test-old.sh\t10.9\n' > scripts/ci/suite-durations.tsv
commit
run_check; expect "19 a fractional rise in seconds fails" 1

new_repo
git mv scripts/x/test-old.sh scripts/x/fixtures-moved-test-old.sh
commit
run_check; expect "20 a test renamed to a non-test name needs nothing" 0

stub_file() {
  local i=0
  printf '#!/usr/bin/env bash\n# Promise: a planted stub body is counted.\n'
  printf 'cat > stub <<%sSTUB%s\n#!/bin/sh\n' "'" "'"
  while [ "$i" -lt "$1" ]; do printf 'echo %s\n' "$i"; i=$((i + 1)); done
  printf 'STUB\n'
}
expect_warn() {
  case "$OUT" in
    *"WARN "*"net new mocked lines"*) if [ "$2" = yes ] && [ "$RC" -eq 0 ]; then ok "$1"; else bad "$1: rc=$RC, WARN in $OUT"; fi ;;
    *) if [ "$2" = no ] && [ "$RC" -eq 0 ]; then ok "$1"; else bad "$1: rc=$RC, no WARN in $OUT"; fi ;;
  esac
}

new_repo
stub_file 210 > scripts/x/test-mock.sh
commit
run_check; expect "21 a mocked-line WARN never fails the run" 0
expect_warn "21b a 210-line stub body warns" yes
case "$OUT" in *"net mocked lines 211 "*) ok "21c the count is the body plus its shebang" ;; *) bad "21c count: $OUT" ;; esac

new_repo
stub_file 210 > scripts/x/test-mock.sh
commit "test: mock" "mock-reason: the real tool needs a login"
run_check; expect_warn "22 a mock-reason line silences it" no

new_repo
stub_file 210 > scripts/x/test-mock.sh
commit "seed"
git rm -q scripts/x/test-mock.sh
stub_file 100 > scripts/x/test-smaller.sh
commit
run_check; expect_warn "23 a net cut does not warn" no

new_repo
mkdir -p scripts/hooks
stub_file 210 > scripts/hooks/test-mock.sh
commit
run_check; expect_warn "24 hook guard tables are exempt" no

new_repo
{ printf '// Promise: a planted stub body is counted.\nconst stub = `#!/bin/sh\n'; i=0
  while [ "$i" -lt 60 ]; do printf 'echo %s\n' "$i"; i=$((i + 1)); done; printf '`;\n'; } > scripts/x/mock.test.mjs
commit
run_check; expect_warn "25 a JS template stub warns" yes

new_repo
{ printf '#!/usr/bin/env bash\n# Promise: a planted data table is not a mock.\ncat > data <<EOF\n'; i=0
  while [ "$i" -lt 80 ]; do printf 'row %s\n' "$i"; i=$((i + 1)); done; printf 'EOF\n'; } > scripts/x/test-data.sh
commit
run_check; expect_warn "26 a data heredoc is not a mock" no

new_repo
OUT="$(bash "$CHECK" --range no-such-ref 2>&1)"; RC=$?
expect "16 an unresolvable base is a usage/git error" 2

OUT="$(bash "$CHECK" 2>&1)"; RC=$?
expect "17 no mode is a usage error" 2

hook="$(awk '$1 == "-" && $2 == "id:" { on = ($3 == "test-ratchet-push") } NF == 0 { on = 0 } on' "$ROOT/scripts/hooks/fixtures/former-commit-checks.yaml")"
entry="$(sed -n 's/^ *entry: //p' <<< "$hook")"
case "$hook" in
  *"always_run: true"*"stages: [pre-push]"*) ok "27 the pre-push hook always runs" ;;
  *) bad "27 no always_run pre-push hook test-ratchet-push: $hook" ;;
esac
run_hook() {
  if [ -z "$entry" ]; then OUT="no hook entry"; RC=127; return; fi
  OUT="$(bash -c "$entry" 2>&1)"; RC=$?
}
push_repo() {
  new_repo
  { cp "$CHECK" scripts/ci/ && git add -A && git commit -q -m tool && git update-ref refs/remotes/origin/main HEAD; } ||
    { echo "FAIL - push repo setup failed" >&2; exit 1; }
}

push_repo
printf '#!/usr/bin/env bash\necho new\n' > scripts/x/test-new.sh
commit
printf 'x\n' > scripts/x/later.sh
commit
run_hook; expect "28 pre-push refuses an earlier commit's test with no promise" 1
case "$OUT" in *"scripts/x/test-new.sh"*) ok "28b the refusal names the file" ;; *) bad "28b no file name in: $OUT" ;; esac

push_repo
printf '#!/usr/bin/env bash\n# Promise: a deleted lock file is noticed by the sweep.\necho new\n' > scripts/x/test-new.sh
commit
run_hook; expect "29 pre-push passes a branch with a promise" 0

if [ "$fails" -eq 0 ]; then echo "all passed"; exit 0; fi
echo "$fails failed" >&2
exit 1
