#!/usr/bin/env bash
# evidence: both post-merge rows keep the lowercase repository and the remaining work; the feed keeps the first merge's remaining work and blocks registering a merged slice, and a rebuild agrees
# verify: feature
# mutate: scripts/state/ingest.mjs::for (const event of mergeEvents(rows, slg, diffs)) events.push(event);
# not-shown: a live GitHub merge (https://cli.github.com/manual/gh_pr_merge), Jira, dispatch or the station database. All inputs are made up.
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || exit 2

(
export MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. scripts/handover/test-merge-on-green.sh || exit 2
export HIMMEL_STATE_DB_DIR="$MOG_SUITE_TMP/db"
[[ "$HIMMEL_STATE_DB_DIR" == "${MOG_SUITE_TMP:?}/"* ]] || exit 2
export ARMAUTOMERGE=1
export USER_SLUG='u'
export STUB_JIRA_BUILD=1
export STUB_NWO='Acme/Widget'
export STUB_PR_TITLE='feat: [ACME-374] import the first list'
export STUB_PR_BODY='Remaining: import the second list'

echo "Merge Acme/Widget pull request 77 with one list left to import."
run_mog 0 "partial merge"
assert_gh_has "merge reached GitHub stand-in" "pr merge"
[ "$FAIL" -eq 0 ] || exit 2
log="$LAST_TMP/ts/status-events.jsonl"
rows=$(jq -sc '[.[] | select(.event == "merge" and .stage != "pre-merge")]' "$log") || exit 2
jq -e 'length == 2 and .[0].stage == "pre-jira" and .[1].result == "noop"' <<< "$rows" >/dev/null || exit 2
jq -r '.[] | [(.stage // "result"), (.repo // "missing repository"), (.remaining_text // "missing text")] | join(" | ")' <<< "$rows"
if ! jq -e 'all(.repo == "acme/widget" and .remaining_text == "import the second list")' <<< "$rows" >/dev/null; then
    echo "EVIDENCE-CLAIM fails: a post-merge row lacks the expected repository or remaining work"
    exit 1
fi
) || exit $?

[ -f scripts/state/schema/003-merges-slices.sql ] || { echo "EVIDENCE-CLAIM fails: this revision keeps no merge rows"; exit 1; }

node --input-type=module <<'JS' || exit 1
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { spawnSync } from 'node:child_process';
import { openReader } from './scripts/state/db.mjs';

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'merges-'));
const db = path.join(root, 'db'), home = path.join(root, 'user');
const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: root, HIMMEL_STATE_DB_DIR: db, TICKET_STATUS_STATE_DIR: home };
const run = (...args) => spawnSync(process.execPath, ['scripts/state/himmel-state.mjs', ...args], { env, encoding: 'utf8' });
const fail = (why) => { console.log('EVIDENCE-CLAIM fails: ' + why); process.exitCode = 1; };
function show() {
  fs.mkdirSync(home, { mode: 0o700 });
  if (run('enable').status !== 0) throw new Error('could not enable scratch state');
  const merge = { event: 'merge', repo: 'Acme/Widgets', key: 'ACME-1', pr: '4313', head: 'a'.repeat(40), slice: 'C1a' };
  const rows = [
    { ...merge, stage: 'pre-jira', result: 'pending', contract: 'no', remaining_text: 'Import the next list' },
    { ...merge, result: 'noop', contract: 'yes' },
  ];
  console.log('Feed PR #4313 with one list left, then a different result.');
  fs.writeFileSync(path.join(home, 'status-events.jsonl'), rows.map(r => JSON.stringify(r) + '\n').join(''));
  for (let i = 0; i < 2; i++) if (run('ingest', '--json').status !== 0) throw new Error('feed failed');
  const reader = openReader(path.join(db, 'himmel-state.db'));
  const partial = reader.prepare('SELECT repo, remaining FROM v_partial_merges').all();
  reader.close();
  if (partial.length !== 1 || partial[0].repo !== 'acme/widgets' || partial[0].remaining !== 'Import the next list') return fail('the first merge is missing or changed');
  console.log('After two feeds, one row from acme/widgets. ' + partial[0].remaining);
  const add = run('slice', 'add', 'ACME-1', 'C1a', 'import');
  if (add.status !== 4 || !add.stderr.includes('slice merged in #4313')) return fail('slice C1a was not blocked by PR #4313');
  console.log('C1a refused. Already merged in PR #4313.');
  const ledger = path.join(root, 'ledger');
  if (run('export', ledger).status !== 0) throw new Error('export failed');
  const replay = run('rebuild', ledger);
  if (replay.status !== 0 || !replay.stdout.includes('zero differences')) return fail('replay did not agree');
  console.log('Rebuild found zero differences.');
}
try { show(); } finally { fs.rmSync(root, { recursive: true, force: true }); }
JS

(
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v gitleaks >/dev/null || exit 2
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || exit 2
mkdir "$w/home" || exit 2
run() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" T3_THREAD_ID=asker-thread "$@"; }
run node scripts/state/himmel-state.mjs enable >/dev/null || exit 2
run bash scripts/handover/chief-kit/row.sh ask implementation "Which port?" "Keep the current one" "proof" >/dev/null || fail "the question was not asked"
case "$(run bash scripts/handover/chief-kit/row.sh mine)" in *'Which port?'*) ;; *) fail "the asker cannot read the question" ;; esac
cat > "$w/rows.jsonl" <<'RUN'
{"id":"run-1","ev":"start","at":1700000000,"ticket":"DEMO-7","owner":"builder","suites":"test-a.sh","dirty":"no"}
{"id":"run-1","ev":"end","at":1700000010,"place":"boat","state":"red","rc":"1","results":"test-a.sh\tFAIL"}
RUN
run node scripts/state/import-runs.mjs "$w" || fail "the runner file was not imported"
printf '%s\n' '{"order":"order.md"}' > "$w/work-import.json"
cat > "$w/order.md" <<'ORDER'
## In front: today
| # | What | Owner |
|---|---|---|
| 1 | Bind | desk |
## Behind: tomorrow
| # | What | Owner |
|---|---|---|
| 2 | Print | desk |
ORDER
run node scripts/state/lines.mjs cutover "$w" --by first --owner desk >/dev/null || fail "the ranked tables were not taken"
case "$(run node scripts/state/lines.mjs show)" in *Bind*Print*) ;; *) fail "the ranked work cannot be read" ;; esac
run node scripts/state/import-work.mjs "$w" || fail "the feed failed beside the ranked work"
echo "The same change keeps a question, a test run and the ranked work."
) || exit $?

echo "EVIDENCE-CLAIM holds"
