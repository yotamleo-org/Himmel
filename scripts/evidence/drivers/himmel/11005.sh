#!/usr/bin/env bash
# evidence: READY records the imported test run for the PR head, excluding a different ticket's run, and the judge brief names it. The builder hint, running-check refusal and single wake still work.
# verify: feature
# mutate: scripts/state/db.mjs::run_ids.push(run_id)
# not-shown: live GitHub or T3 traffic, the scheduled feed, importing the runner log, a whole judge brief or a judge dispatch. The database uses fixture runs.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }
root="$(pwd -P)"
kit="$root/scripts/handover/chief-kit"
sut="$root/scripts/lanes/worker-pr-open.sh"
[ -f "$kit/row.sh" ] || fail "there is no row command in this tree"
[ -f "$sut" ] || fail "there is no worker-pr-open.sh in this tree"
w="$(mktemp -d "${TMPDIR:?}/ev-11005.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)"
trap 'rm -rf "$w"' EXIT
unset HIMMEL_GO_STEP_OFF HIMMEL_STATE_NOW HIMMEL_STATE_MONO GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC GH_REPO GH_HOST HIMMEL_WORKER_SESSION_DOC WORKER_SESSION_DOC
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/db" ROW_GH="$w/gh" LINE_PASS_SEND="$w/send"
mkdir -p "$HOME"
printf 'cat "%s/pr.json"\n' "$w" > "$w/gh"
cat > "$w/send" <<EOF
echo "to \$3: \$(cat)" >> "$w/sends"
EOF

git init -q "$w/repo"
GIT_AUTHOR_DATE="2000-01-01T00:00:00Z" GIT_COMMITTER_DATE="2000-01-01T00:00:00Z" git -C "$w/repo" -c user.email=ev -c user.name=ev commit -q --allow-empty -m one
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
RUN_HEAD="$head" DB_LIB="$root/scripts/state/db.mjs" node --no-warnings --input-type=module <<'EOF' || fail "could not seed the imported runs"
const D = await import(process.env.DB_LIB);
const { rowKey } = D;
const db = D.openWriter(D.resolveRoot({ create: true }).dbPath, {});
D.transact(db, (tx) => {
  for (const [n, run_id, ticket] of [[1, 'run-example', 'DEMO-7'], [2, 'other-run', 'DEMO-8']]) {
    const id = `r-ev-${n}`;
    const data = { run_id, commit: process.env.RUN_HEAD, ticket, dirty: false, ended: D.now() };
    tx.append({ actor: 'import-runs', actor_role: 'cron', trust: 'exec', source: 'row', kind: 'row.open', subject: id,
      body: { id, type: 'run', state: 'green', data }, source_key: rowKey({ id, prev: 0, state: 'open' }) });
  }
}, { lifecycle: true });
EOF
pr_json '{"status":"COMPLETED","conclusion":"SUCCESS"}'
ready || fail "a green PR left no row"
[ "$(fx count)" = 1 ] || fail "not exactly one row"
row="$(node --no-warnings "$root/scripts/state/himmel-state.mjs" go-step get DEMO-7 7)" || fail "cannot read READY"
runs="$(jq -cer '.note | fromjson | .run_ids' <<<"$row")" || fail "READY has no run ids"
echo "READY runs: $runs"
[ "$runs" = '["run-example"]' ] || fail "READY did not name exactly the matching run"

echo "== what the judge brief says"
item="$(SUT="$kit/gen-judge-brief.py" RUN_HEAD="$head" python3 -I -c '
import importlib.util, os
spec = importlib.util.spec_from_file_location("gjb", os.environ["SUT"])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
print(m.ready_runs_text("DEMO-7", 7, os.environ["RUN_HEAD"]))
')" || fail "the judge brief generator did not load"
printf '%s\n' "${item%% Each run*}"
case "$item" in *"\`run-example\`."*"\`not proven\` only when neither"*) ;; *) fail "the judge brief does not name the READY run, or the list rules on its own" ;; esac

echo "== two passes of the line"
pass_line() { local out; out="$(bash "$kit/line-pass.sh")" || return 1; printf '%s\n' "$out" | sed 's/ms=[0-9]*/ms=N/'; }
pass_line || fail "the first pass failed"
pass_line || fail "the second pass failed"
cat "$w/sends"
[ "$(grep -c . "$w/sends")" = 1 ] || fail "not exactly one wake"
grep -q "^to chief-1: LINE 1 READY unsigned: #7" "$w/sends" || fail "the wake does not name the PR"

echo "== worker-pr-open.sh stderr hint"
bare="$w/origin.git"
pr_repo="$w/pr-repo"
git init -q --bare -b main "$bare" || fail "git init bare"
git init -q -b main "$pr_repo" 2>/dev/null || { git init -q "$pr_repo" && git -C "$pr_repo" checkout -q -b main; } || fail "git init pr-repo"
git -C "$pr_repo" remote add origin "$bare"
printf 'base\n' > "$pr_repo/f"
git -C "$pr_repo" add f || fail "add base"
GIT_AUTHOR_DATE="2000-01-01T00:00:00Z" GIT_COMMITTER_DATE="2000-01-01T00:00:00Z" git -C "$pr_repo" -c user.email=ev -c user.name=ev commit -qm base || fail "base commit"
git -C "$pr_repo" push -q origin main || fail "push main"
git -C "$pr_repo" checkout -q -b feat/local-7-ready-hint || fail "branch"
printf 'change\n' > "$pr_repo/f"
git -C "$pr_repo" add f || fail "add change"
GIT_AUTHOR_DATE="2000-01-01T00:00:00Z" GIT_COMMITTER_DATE="2000-01-01T00:00:00Z" git -C "$pr_repo" -c user.email=ev -c user.name=ev commit -qm change || fail "change commit"
git -C "$pr_repo" push -q -u origin feat/local-7-ready-hint || fail "push branch"
pr_head="$(git -C "$pr_repo" rev-parse HEAD)" || fail "pr head"
printf '{"kind":"avail","ts":"2026-10-25T00:00:00Z","branch":"feat/local-7-ready-hint","head":"%s","model":"codex","status":"ok","artifact":"diff","perspective":"off"}\n' \
    "$pr_head" > "$pr_repo/.git/cr-critic-scores.jsonl"
printf 'feat(lanes): [LOCAL-7] print row ready hint\n' > "$w/title.txt"
printf '## User summary\nBuilders see the row.sh ready command after opening a PR.\n\nRED -> GREEN: test fails before, passes after.\n\n## Ticket coverage\n- the ask: done\n' > "$w/body.txt"
cat > "$w/gh-pr-stub.sh" <<'STUB'
#!/usr/bin/env bash
case "$* " in
    *"pr list"*"--state open"*) ;;
    *"pr create"*) echo "https://github.com/owner/repo/pull/7" ;;
    *) echo "stub: unhandled gh args: $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$w/gh-pr-stub.sh" || fail "chmod pr stub"
rc=0
(
    cd "$pr_repo" || exit 99
    FORGE=github CR_APP=0 GH_CMD="$w/gh-pr-stub.sh" WORKER_SESSION_JIRA_STATUS=0 \
        bash "$sut" "$w/title.txt" "$w/body.txt"
) > "$w/pr.out" 2> "$w/pr.err" || rc=$?
pr_out="$(cat "$w/pr.out")"
pr_err="$(cat "$w/pr.err")"
scrub() {
    local text="${1//"$w"/SCRATCH}"
    text="${text//"$pr_head"/HEAD}"
    printf '%s\n' "${text//"${pr_head:0:12}"/HEAD}"
}
scrub "stdout: $pr_out" || fail "could not print stdout"
echo "stderr:"
scrub "$pr_err" || fail "could not print stderr"
[ "$rc" -eq 0 ] || fail "worker-pr-open.sh exited $rc"
want="PR 7 https://github.com/owner/repo/pull/7 $pr_head"
[ "$pr_out" = "$want" ] || fail "stdout changed: expected '$want', got '$pr_out'"
case "$pr_err" in *"row.sh ready 7"*) ;; *) fail "stderr did not name row.sh ready 7" ;; esac
case "$pr_err" in *"at exit 9 send READY as a message"*) ;; *) fail "stderr did not name the exit 9 fallback" ;; esac
echo "EVIDENCE-CLAIM holds"
