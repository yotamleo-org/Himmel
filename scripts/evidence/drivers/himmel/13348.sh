#!/usr/bin/env bash
# evidence: after a second final check of a certified head is interrupted, no certificate is left and verify refuses the head as missing-certificate; a check that passes writes its certificate as before.
# verify: fix
# mutate: scripts/cr/pr-check-prepublish.sh::    rm -f "$cert" || die "cannot invalidate certificate"
# not-shown: a real review, a real evidence check and real suites (all stubs), and a check killed with KILL (https://www.gnu.org/software/bash/manual/)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13348.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w"
export GIT_CONFIG_NOSYSTEM="1" GIT_CONFIG_GLOBAL="$w/gitconfig"
unset HOLD

anchor="$w/anchor"
export HIMMEL_REPO="$anchor" LOG="$w/log" WRITER="$repo/scripts/cr/ledger-append.sh"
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
cat > "$anchor/scripts/cr/impacted-suites.sh" <<'LISTER'
[ "$1" != --check ] || bash "$WRITER" impacted --branch topic --head "$(git rev-parse HEAD)" --impacted 0 --unverdicted 0 --skip 0 --rc 0
exit 0
LISTER
cp -R "$repo/scripts/lib" "$anchor/scripts/" || setup "no anchor lib"
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' 'echo "cgroup $*" >> "$LOG"' 'shift 3' 'exec "$@"' > "$anchor/scripts/lib/cgroup-run.sh"
cat > "$anchor/scripts/cr/clear-review-marker.sh" <<'REVIEW'
[ -n "${HOLD:-}" ] || exit 0
: > "$LOG.in-review"
for ((i = 0; i < 300; i++)); do [ ! -e "$LOG.in-review" ] && exit 0; sleep 0.1; done
exit 1
REVIEW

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
echo 'exit 0' > scripts/ci/shellcheck-pr-range.sh
if ! { git add . && git commit -qm base && git push -q origin main; }; then setup "no base commit"; fi
if ! { git checkout -qb topic && echo x > change && git add . && git commit -qm change; }; then setup "no topic commit"; fi
echo 'fix: [TEST-1] x' > "$w/title"
echo x > "$w/body"

tool="$repo/scripts/cr/pr-check-prepublish.sh"
cert="$w/work/.git/cr-prepublish/topic"

out=$(bash "$tool" check --title-file "$w/title" --body-file "$w/body" 2>&1) || setup "the first check did not pass: $out"
[ -e "$cert" ] || setup "the first check wrote no certificate"
bash "$tool" verify --branch topic --tip "$(git rev-parse HEAD)" > "$w/verify" 2>&1 || setup "the first certificate is not accepted: $(cat "$w/verify")"
echo "first check: certificate written and accepted"

HOLD=1 bash "$tool" check --title-file "$w/title" --body-file "$w/body" > "$w/second" 2>&1 &
second=$!
for ((i = 0; i < 600; i++)); do [ ! -e "$LOG.in-review" ] || break; sleep 0.1; done
[ -e "$LOG.in-review" ] || setup "the second check never reached the review: $(cat "$w/second")"
kill -s TERM "$second"
sleep 0.3
rm -f "$LOG.in-review"
rc=0
wait "$second" || rc=$?
echo "second check of the same head, interrupted in the review: exit $rc"
[ "$rc" = 143 ] || setup "the interrupted check ended with $rc"

rc=0
bash "$tool" verify --branch topic --tip "$(git rev-parse HEAD)" > "$w/verify" 2>&1 || rc=$?
echo "verify after it: $(tail -n 1 "$w/verify"), exit $rc"
[ ! -e "$cert" ] || fail "the old certificate is still there"
[ "$rc" = 1 ] || fail "verify accepted the head"
grep -q missing-certificate "$w/verify" || fail "verify gave another reason"

echo "EVIDENCE-CLAIM holds"
