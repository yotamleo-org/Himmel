#!/usr/bin/env bash
# evidence: A finished builder's command leaves one READY row for its PR head and the next line pass sends the chief one short wake naming it, once; a PR with a running check is refused and nothing is written.
# verify: feature
# mutate: scripts/handover/chief-kit/row.sh::go_step_record_title "$title" "$pr" "$head" ready
# not-shown: a live GitHub read (https://cli.github.com/manual/gh_pr_view), a live T3 thread receiving the wake, and the five-minute feed calling the pass on a running station
set -u

fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }
root="$(pwd -P)"
kit="$root/scripts/handover/chief-kit"
[ -f "$kit/row.sh" ] || fail "there is no row command in this tree"
w="$(mktemp -d "${TMPDIR:?}/ev-11005.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)"
trap 'rm -rf "$w"' EXIT
unset HIMMEL_GO_STEP_OFF HIMMEL_STATE_NOW HIMMEL_STATE_MONO GIT_DIR GIT_WORK_TREE
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/db" ROW_GH="$w/gh" LINE_PASS_SEND="$w/send"
mkdir -p "$HOME"
printf 'cat "%s/pr.json"\n' "$w" > "$w/gh"
cat > "$w/send" <<EOF
echo "to \$3: \$(cat)" >> "$w/sends"
EOF

git init -q "$w/repo"
GIT_AUTHOR_DATE="2000-01-01T00:00:00Z" GIT_COMMITTER_DATE="2000-01-01T00:00:00Z" git -C "$w/repo" -c user.email=ev@example.com -c user.name=ev commit -q --allow-empty -m one
head="$(git -C "$w/repo" rev-parse HEAD)"
fx() { node --no-warnings "$kit/fixtures/test-line-db.mjs" "$@"; }
pr_json() { printf '{"state":"OPEN","isDraft":false,"headRefOid":"%s","title":"feat: [DEMO-7] x","statusCheckRollup":[%s]}\n' "$head" "$1" > "$w/pr.json"; }
ready() { (cd "$w/repo" && bash "$kit/row.sh" ready 7); }

fx init || fail "the fixture database did not build"
fx pr 7 "$head" || fail "the fixture PR was not written"
bash "$kit/row.sh" chief chief-1 || fail "the chief thread was not recorded"

echo "== a check still running"
pr_json '{"status":"IN_PROGRESS"}'
ready; rc=$?
[ "$rc" = 3 ] && [ "$(fx count)" = 0 ] || fail "a running check was not refused (rc=$rc)"

echo "== the builder finishes"
pr_json '{"status":"COMPLETED","conclusion":"SUCCESS"}'
ready || fail "a green PR left no row"
[ "$(fx count)" = 1 ] || fail "not exactly one row"

echo "== two passes of the line"
pass_line() { local out; out="$(bash "$kit/line-pass.sh")" || return 1; printf '%s\n' "$out" | sed 's/ms=[0-9]*/ms=N/'; }
pass_line || fail "the first pass failed"
pass_line || fail "the second pass failed"
cat "$w/sends"
[ "$(grep -c . "$w/sends")" = 1 ] || fail "not exactly one wake"
grep -q "^to chief-1: LINE 1 READY unsigned: #7" "$w/sends" || fail "the wake does not name the PR"
echo "EVIDENCE-CLAIM holds"
