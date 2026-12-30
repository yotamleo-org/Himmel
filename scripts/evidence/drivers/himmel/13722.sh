#!/usr/bin/env bash
# evidence: a test machine of the last check installs go, uv and claude from the pinned list; with a wrong SHA-256, another version or a program that does not answer it gives no result and names the program; with the pinned ones the result counts; all over stand-ins for the programs and the machine pools.
# verify: feature
# mutate: scripts/cr/pr-check-offbox.guest.sh::die "not run: $tool wanted
# not-shown: the real downloads and the real Go suites on a bare Boat machine, run once by hand; the pull request names that run (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/cr/pr-check-offbox.guest.sh ] || fail no-guest

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13722.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

suite="$(HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-offbox.sh machine-tools 2>&1)"
rc=$?
echo "the pinned tools of a test machine: exit $rc"
grep -E '^(PASS|FAIL|SKIP) ' <<<"$suite" | cut -c 1-160
[ "$rc" = 0 ] || fail "machine-tools-exit-$rc"
grep -q '^PASS machine-tools: ' <<<"$suite" || fail machine-tools-not-shown

echo "EVIDENCE-CLAIM holds"
