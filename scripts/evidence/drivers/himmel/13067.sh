#!/usr/bin/env bash
# evidence: a local ShellCheck sweep defaults to one job while CI keeps two, and the default suite budget is three slots in both the semaphore and the cgroup gate
# verify: fix
# mutate: scripts/ci/shellcheck-pr-range.sh::[ -z "${GITHUB_ACTIONS:-}" ] || dflt=2
set -u
# not-shown: the real pinned shellcheck hook (https://github.com/shellcheck-py/shellcheck-py), real memory use under himmel-batch.slice and a CI runner; the pre-commit hook is a stub

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
spr="$tree/scripts/ci/shellcheck-pr-range.sh"
lib="$tree/scripts/lib/suite-semaphore.sh"
[ -f "$spr" ] && [ -f "$lib" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-13067.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
holder=""
trap 'if [ -n "$holder" ]; then kill "$holder" 2>/dev/null; fi; rm -rf "$w"' EXIT
mkdir -p "$w/fh" "$w/bin" "$w/repo"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export HOME="$w/fh" GIT_CONFIG_GLOBAL="$w/fh/.gitconfig" GIT_CONFIG_NOSYSTEM=1
unset SKIP SHELLCHECK_OPTS SHELLCHECK_RANGE_JOBS GITHUB_ACTIONS SHELLCHECK_RESULT_CACHE
unset HIMMEL_SUITE_SLOTS HIMMEL_SUITE_SLOT_HELD SUITE_LOCK_WAIT

printf '#!/bin/sh\necho 4\n' > "$w/bin/nproc"
cat > "$w/bin/pre-commit" <<'STUB'
#!/usr/bin/env bash
: > "$PEAK/in.$$"
for ((i = 0; i < 20; i++)); do
    set -- "$PEAK"/in.*
    [ $# -lt 2 ] || { : > "$PEAK/overlap"; break; }
    [ -e "$PEAK/overlap" ] && break
    sleep 0.1
done
rm -f "$PEAK/in.$$"
STUB
chmod +x "$w/bin/nproc" "$w/bin/pre-commit"

cd "$w/repo" || fail "no fixture checkout"
git init -q . || fail "no fixture repository"
printf 'repos:\n  - repo: https://github.com/shellcheck-py/shellcheck-py\n    rev: v0.11.0.1\n    hooks:\n      - id: shellcheck\n' > .pre-commit-config.yaml
for f in a b c d; do printf '#!/usr/bin/env bash\necho %s\n' "$f" > "$f.sh"; done
git add -A || fail "no fixture files"
git commit -q -m base || fail "no base commit"
git ls-files '*.sh' > "$w/list"

export HIMMEL_SUITE_SEMAPHORE_DIR="$w/lint-sem"
peak() {
    rm -rf "$w/pk"
    mkdir -p "$w/pk"
    PEAK="$w/pk" PATH="$w/bin:$PATH" bash "$spr" --sweep "$w/list" > /dev/null 2>&1 || return 1
    if [ -e "$w/pk/overlap" ]; then echo 2; else echo 1; fi
}
echo "1. ShellCheck processes at once on a 4-CPU host"
local_jobs="$(peak)" || fail "the local sweep failed"
ci_jobs="$(GITHUB_ACTIONS=true peak)" || fail "the CI sweep failed"
echo "   local default: $local_jobs, CI default: $ci_jobs"
[ "$local_jobs" = 1 ] || fail "the local default runs $local_jobs ShellCheck processes at once, not 1"
[ "$ci_jobs" = 2 ] || fail "the CI default runs $ci_jobs ShellCheck processes at once, not 2"

echo "2. default suite budget with three slots held"
# shellcheck source=/dev/null
. "$tree/scripts/lib/proc-tree.sh"
sleep 120 &
holder=$!
for s in 1 2 3; do
    mkdir -p "$w/sem/slot-$s" || fail "slot fixture"
    printf 'pid=%s\nidentity=%s\nlabel=suite\nstarted=%s\n' \
        "$holder" "$(proc_tree_process_identity "$holder")" "$(date +%s)" > "$w/sem/slot-$s/owner"
done
# shellcheck disable=SC2016
printf '. "$1" && suite_sem_acquire suite probe\n' > "$w/probe.sh"
HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem" bash "$w/probe.sh" "$lib" > /dev/null 2>&1
rc=$?
echo "   fourth acquire: exit $rc"
[ "$rc" -eq 75 ] || fail "a fourth suite was admitted past three held slots (exit $rc)"

cd "$tree/scripts/station-ops/cgroup" || fail "no cgroup values directory"
gate="$(grep -m1 '"slots":' values.json | tr -cd '0-9')"
echo "3. cgroup gate.slots: $gate"
[ "$gate" = 3 ] || fail "gate.slots is $gate, not 3"
echo "EVIDENCE-CLAIM holds"
