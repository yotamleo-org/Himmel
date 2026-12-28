#!/usr/bin/env bash
# evidence: with the checkout guard, a suite that writes into the checkout gets no pass and the checkout is put back before the next suite, which keeps its own result; a failed result beside a suite that wrote and cleaned up after itself is not run again into a pass.
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::[ "$rc" -eq 0 ] && [ "$_attempt" -eq 1 ] || _gs_red="$suite"
# not-shown: the rented machine itself and the JavaScript tests there, which scripts/cr/test-pr-check-offbox.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: a package that cannot be built on the machine, which scripts/cr/test-pr-check-offbox.sh covers (https://github.com/yotamleo-org/Himmel)
# shellcheck disable=SC2016  # fixture suite bodies are single-quoted on purpose: their $vars must stay literal
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14450.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

guard="$PWD/scripts/cr/pr-check-offbox-checkout.sh"
export SUITE_LOCK_DIR="$case_dir/suite.lock" SUITE_HOST_LOCK="$case_dir/host" SUITE_ROTATE_STATE="$case_dir/rotate.cursor"
export HIMMEL_CGROUP_EVENTS_LEDGER="$case_dir/cgroup.jsonl" HIMMEL_BATCH_SCOPE=1 HIMMEL_TMP_ROOT="$case_dir"
unset SUITE_TIER_MODE SUITE_CHANGED_SINCE SUITE_STOP_ON_FAIL FAIL_LOG_DIR
: > "$case_dir/deny.txt"

repo() {
    R="$case_dir/$1" E="$case_dir/$1.ev"
    { mkdir -p "$R/scripts" "$R/suites" "$E" && cp -R scripts/ci scripts/lib "$R/scripts/"; } || fail setup-copy
    { git init -q "$R" && git -C "$R" symbolic-ref HEAD refs/heads/offbox && echo kept > "$R/suites/tracked"; } || fail setup-repo
}
suite() { printf '#!/usr/bin/env bash\nR=%q E=%q\n%s\n' "$R" "$E" "$2" > "$R/suites/test-$1.sh"; }
run() {
    { git -C "$R" add -A && git -C "$R" -c user.name=t -c user.email=t@localhost commit -qm base; } || fail setup-commit
    (cd "$R" && SUITE_SANDBOX=off SUITE_JOBS="$1" SUITE_PARALLEL_DENY="$case_dir/deny.txt" SUITE_MANIFEST="$case_dir/manifest" \
        SUITE_CHECKOUT_GUARD="$guard" bash "$R/scripts/ci/run-shell-tests.sh" "$R/suites") > "$case_dir/run.log" 2>&1
    rc=$?
}

repo serial
suite a-writes 'echo left > "$R/suites/stray"; echo changed > "$R/suites/tracked"'
suite b-reads '[ ! -e "$R/suites/stray" ] && [ "$(cat "$R/suites/tracked")" = kept ]'
run 1
echo "one suite writes into the checkout, the next one reads it: exit $rc"
grep -E '^ran [0-9]+ suites/' "$case_dir/manifest"
grep -Fxq 'ran 1 suites/test-a-writes.sh' "$case_dir/manifest" || fail writer-not-refused
grep -Fxq 'ran 0 suites/test-b-reads.sh' "$case_dir/manifest" || fail reader-lost-its-result
[ ! -e "$R/suites/stray" ] && [ "$(cat "$R/suites/tracked")" = kept ] || fail checkout-not-put-back

rm -f "$case_dir/manifest"
repo cleans
suite a-fails-beside 'for _ in $(seq 100); do [ -e "$E/wrote" ] && break; sleep 0.1; done; rc=0; [ ! -e "$R/suites/stray" ] || rc=1; : > "$E/failed"; exit "$rc"'
suite b-cleans-up 'echo x > "$R/suites/stray"; : > "$E/wrote"; for _ in $(seq 100); do [ -e "$E/failed" ] && break; sleep 0.1; done; sleep 8; rm -f "$R/suites/stray"'
run 3
echo "a suite fails beside one that wrote and cleaned up: exit $rc"
[ "$rc" = 2 ] || fail a-failed-result-was-run-away
grep -q 'suites/test-a-fails-beside.sh was red or a second try' "$case_dir/run.log" || fail stop-does-not-name-the-suite
echo "the run stops and names the suite that failed"

echo "EVIDENCE-CLAIM holds"
