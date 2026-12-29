#!/usr/bin/env bash
# evidence: prepublish runs the PR-range shellcheck through cgroup-run.sh, and a failing lint still fails the range gate through that wrapper.
# verify: refactor
# mutate: scripts/cr/pr-check-prepublish.sh::wrap=(bash "$anchor/lib/cgroup-run.sh" --kind suite --)
# not-shown: a real memory scope (the wrapper is a logging stub), a real shellcheck run (the lint script is a stub), the other prepublish steps, macOS (https://systemd.io/)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12797.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w"
export GIT_CONFIG_NOSYSTEM="1"

anchor="$w/anchor"
export HIMMEL_REPO="$anchor" LOG="$w/log"
git config --global user.name t || setup "no git config"
git config --global user.email t || setup "no git config"

policy=marketplace/plugins/himmel-ops/scripts
. "$repo/scripts/lib/ticket-status.sh" || setup "no ticket status helper"
unset TICKET_STATUS_STATE_DIR
mirror=$(ts_state_dir)/jira-mirror/TEST
mkdir -p "$anchor/scripts/cr" "$anchor/scripts/evidence" "$anchor/$policy" "$mirror" || setup "no anchor"
cp "$repo/$policy"/ticket-policy*.mjs "$anchor/$policy/" || setup "no ticket policy"
cp "$repo/scripts/evidence/verify.py" "$anchor/scripts/evidence/" || setup "no verifier"
printf '## Proof\nRun the test.\n' > "$mirror/TEST-1.md"
echo 'echo "evidence: not required (exempt: fixture)"' > "$anchor/scripts/evidence/required.sh"
echo 'exit 0' > "$anchor/scripts/cr/impacted-suites.sh"
cp -R "$repo/scripts/lib" "$anchor/scripts/" || setup "no anchor lib"
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' 'echo "cgroup $*" >> "$LOG"' 'shift 3' 'exec "$@"' > "$anchor/scripts/lib/cgroup-run.sh"
echo 'exit 0' > "$anchor/scripts/cr/clear-review-marker.sh"

git init -q --bare -b main "$w/origin" || setup "no origin"
git clone -q "$w/origin" "$w/work" 2>/dev/null || setup "no clone"
cd "$w/work" || setup "no clone"
for f in ci/check-pr-body-local.sh ci/check-test-ratchet.sh ci/check-host-file-read-sinks.sh hooks/check-unchecked-mktemp.sh \
    ci/check-commit-range.sh ci/check-hooks-on-pr-range.sh docs/check-version-timing-words.sh \
    ci/check-hardcoded-env-values.sh ci/hardcoded-env-values-allow.txt lint/check-history-comments.sh \
    lint/check-new-ticket-ids.sh lint/check-new-comments.sh lint/check-platform-dropped.sh \
    lint/check-no-tmp-literal.sh lint/check-no-npx-test-tools.sh lint/ticket-refs.awk lint/ticket-ref-allow.tsv \
    lint/comment-count.awk lint/platform-dropped-allow.json handover/chief-kit/platform-dropped.re \
    lint/no-tmp-literal-allow.tsv; do
    mkdir -p "scripts/${f%/*}" || setup "no stub $f"
    echo 'exit 0' > "scripts/$f" || setup "no stub $f"
done
# shellcheck disable=SC2016
echo 'exit "${RANGE_RC:-0}"' > scripts/ci/shellcheck-pr-range.sh
if ! { git add . && git commit -qm base && git push -q origin main; }; then setup "no base commit"; fi
if ! { git checkout -qb topic && echo x > change && git add . && git commit -qm change; }; then setup "no topic commit"; fi
echo 'fix: [TEST-1] x' > "$w/title"
echo x > "$w/body"

prepublish() {
    : > "$LOG"
    RANGE_RC=$1 bash "$repo/scripts/cr/pr-check-prepublish.sh" check --title-file "$w/title" --body-file "$w/body" 2>&1
}
wrapped() { grep -q '^cgroup --kind suite -- bash .*/ci/shellcheck-pr-range\.sh ' "$LOG"; }

out=$(prepublish 0)
wrapped || fail "the range lint did not run through cgroup-run.sh"
printf '%s\n' "$out" | grep -Fxq 'PASS range-gates' || fail "a clean lint did not pass the range gates"
echo "clean lint: ran through cgroup-run.sh, PASS range-gates"

rc=0
out=$(prepublish 1) || rc=$?
wrapped || fail "the failing lint did not run through cgroup-run.sh"
printf '%s\n' "$out" | grep -Fq 'FAIL range-gates: shellcheck-pr-range.sh base' || fail "a failing lint was swallowed"
[ "$rc" != 0 ] || fail "prepublish exited 0 on a failing lint"
echo "failing lint: FAIL range-gates, prepublish exit $rc"

echo "EVIDENCE-CLAIM holds"
