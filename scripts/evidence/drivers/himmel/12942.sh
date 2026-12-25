#!/usr/bin/env bash
# evidence: the PR-range ShellCheck selector has a fast touched scope that lints only the changed file while the default closure scope also lints its consumer, and a base-sha range run now reads and writes the result cache so a second run skips the root that already linted clean
# verify: fix
# mutate: scripts/ci/shellcheck-pr-range.sh::sort -u "$list" > "$list.q" || run_all "neighbour sort failed"
set -u
# not-shown: the real pinned shellcheck hook (https://github.com/shellcheck-py/shellcheck-py) and a CI runner; the pre-commit hook is a stub that records the files it is handed

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
spr="$tree/scripts/ci/shellcheck-pr-range.sh"
[ -f "$spr" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-12942.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/fh" "$w/bin" "$w/repo"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export HOME="$w/fh" GIT_CONFIG_GLOBAL="$w/fh/.gitconfig" GIT_CONFIG_NOSYSTEM=1
unset SKIP SHELLCHECK_OPTS SHELLCHECK_RANGE_JOBS GITHUB_ACTIONS SHELLCHECK_RESULT_CACHE

printf '#!/bin/sh\necho 4\n' > "$w/bin/nproc"
cat > "$w/bin/pre-commit" <<'STUB'
#!/usr/bin/env bash
shift 3
[ "${1:-}" = "--files" ] && shift
printf '%s\n' "$*" >> "$STUB_LOG"
exit 0
STUB
chmod +x "$w/bin/nproc" "$w/bin/pre-commit"

cd "$w/repo" || fail "no fixture checkout"
git init -q . || fail "no fixture repository"
mkdir -p lib
printf 'repos:\n  - repo: https://github.com/shellcheck-py/shellcheck-py\n    rev: v0.11.0.1\n    hooks:\n      - id: shellcheck\n' > .pre-commit-config.yaml
printf 'external-sources=true\n' > .shellcheckrc
printf '#!/usr/bin/env bash\nL=1\n' > lib/l.sh
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' '. "$ROOT/lib/l.sh"' 'echo "$L"' > c.sh
printf '#!/usr/bin/env bash\necho a\n' > a.sh
git add -A || fail "no fixture files"
git commit -q -m base || fail "no base commit"
base="$(git rev-parse HEAD)"
printf '#!/usr/bin/env bash\nL=2\n' > lib/l.sh
git commit -q -am edit-lib || fail "no edit commit"

echo "1. closure scope: changed lib plus the consumer that sources it"
closure="$(bash "$spr" --dry-run "$base" 2> /dev/null)"
printf '   %s\n' "$(printf '%s' "$closure" | tr '\n' ' ')"
printf '%s\n' "$closure" | grep -Fxq lib/l.sh || fail "the closure scope dropped the changed file"
printf '%s\n' "$closure" | grep -Fxq c.sh || fail "the closure scope dropped the consumer"

echo "2. touched scope: only the changed file"
touched="$(bash "$spr" --touched --dry-run "$base" 2> /dev/null)"
printf '   %s\n' "$(printf '%s\n' "$touched" | grep -E '^[A-Za-z0-9_./-]+\.sh$' | tr '\n' ' ')"
printf '%s\n' "$touched" | grep -Fxq lib/l.sh || fail "the touched scope dropped the changed file"
if printf '%s\n' "$touched" | grep -Fxq c.sh; then fail "the touched scope linted the unchanged consumer"; fi

echo "3. a base-sha range run twice with a result cache"
run() { STUB_LOG="$w/stub.log" PATH="$w/bin:$PATH" SHELLCHECK_RESULT_CACHE="$w/cache" bash "$spr" "$base" > /dev/null 2> "$w/err"; }
: > "$w/stub.log"
run || fail "the first range run failed"
grep -q 'lib/l.sh' "$w/stub.log" || fail "the first range run did not lint the changed file"
echo "   first run linted: $(tr '\n' ' ' < "$w/stub.log")"
: > "$w/stub.log"
run || fail "the second range run failed"
if [ -s "$w/stub.log" ]; then fail "the second range run linted again instead of hitting the cache: $(tr '\n' ' ' < "$w/stub.log")"; fi
grep -q 'result cache skipped' "$w/err" || fail "the second range run reported no cache hit"
echo "   second run: $(grep 'result cache skipped' "$w/err")"
echo "EVIDENCE-CLAIM holds"
