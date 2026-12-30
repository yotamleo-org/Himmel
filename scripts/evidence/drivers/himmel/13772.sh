#!/usr/bin/env bash
# evidence: A push to main starts ci.yml in one queue that is not cancelled and its red run is reported; a pass of the feed then sends the chief one message per red episode, nothing for a further red run with the same failures and one message for a new failure, keeps a message while no chief is active, and an episode closes only with a lesson on a green main.
# verify: feature
# mutate: scripts/handover/chief-kit/red-main.sh::.told = true
# not-shown: a real push run, the queue GitHub keeps for the group, a real message to a chief (https://docs.github.com/actions); workflows are read here and GitHub and the message sender are stand-ins
set -uo pipefail

fail(){ echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v node >/dev/null 2>&1 || fail "no node"
command -v jq >/dev/null 2>&1 || fail "no jq"

cat <<'JS' | node - || fail "not as claimed"
const fs = require('fs');
const ci = fs.readFileSync('.github/workflows/ci.yml', 'utf8');
const sweep = fs.readFileSync('.github/workflows/main-sweep-red.yml', 'utf8');
let bad = 0;
const check = (label, ok) => { console.log(`${label}: ${ok ? 'yes' : 'no'}`); if (!ok) bad++; };
const top = ci.split(/^jobs:/m)[0];
check('ci.yml starts on a push to main', /^  push:\n    branches: \[main\]$/m.test(top));
const group = /^concurrency:\n  group: (.*)\n  cancel-in-progress: (.*)$/m.exec(top);
if (!group) { console.log('no concurrency block'); process.exit(1); }
const format = (s, v) => s.replace('{0}', v);
const run = (expr, event, id, attempt) => new Function('github', 'format', `return (${expr});`)(
  { event_name: event, run_id: id, run_attempt: attempt, event: { pull_request: { number: 5 } } }, format);
const of = (event, id, attempt) => run(group[1].replace(/^ci-\$\{\{ (.*) \}\}$/, '$1'), event, id, attempt);
const cancels = event => run(group[2].replace(/^\$\{\{ (.*) \}\}$/, '$1'), event, 1, 1);
check('two push runs share the group main-push', of('push', 1, 1) === 'main-push' && of('push', 2, 1) === 'main-push');
check('a re-run leaves it', of('push', 1, 2) !== of('push', 2, 1));
check('a scheduled and a hand-started run stay apart', new Set([of('push', 1, 1), of('schedule', 3, 1), of('workflow_dispatch', 4, 1)]).size === 3);
check('a push run is not cancelled in progress', cancels('push') === false);
check('a pull request run still is', cancels('pull_request') === true);
const cond = /^    if: (github\.event\.workflow_run\.event .*)$/m.exec(sweep);
const reports = event => cond && new Function('github', `return (${cond[1]});`)({ event: { workflow_run: { event } } });
check('a push run is reported', reports('push') === true);
check('a pull request run is not', reports('pull_request') === false);
process.exit(bad ? 1 : 0);
JS
bash scripts/ci/test-main-sweep-red-issue.sh 2>&1 | grep -Fx "ok - a newer green push run supersedes an older red run" || fail "a newer green push run does not supersede an older red run"
bash scripts/handover/chief-kit/test-red-main.sh || fail "the red-main messages are not as claimed"
echo "EVIDENCE-CLAIM holds"
