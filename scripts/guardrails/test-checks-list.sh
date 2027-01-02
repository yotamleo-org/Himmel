#!/usr/bin/env bash
# scripts/guardrails/test-checks-list.sh - checks.json explains every wired check, and names no check that nothing starts
#
# Promise: a check that is started but not explained to the user, or explained but not started, is noticed
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0

IFS= read -r -d '' CHECKS <<'EOF'
import { readFileSync, existsSync, readdirSync } from 'node:fs';
import { basename, join } from 'node:path';
const [root, file] = process.argv.slice(1);
const text = (p) => readFileSync(join(root, p), 'utf8');
const { checks, groups, notChecks } = JSON.parse(readFileSync(file, 'utf8'));
const guards = JSON.parse(text('scripts/guardrails/guards.json')).guards;
const adapter = text('scripts/hooks/antigravity-hook-adapter.sh');
const code = (p) => text(p).replace(/(^|\s)#.*$/gm, '');
const check = (name, bad) => console.log(bad.length ? `FAIL ${name}: ${bad.join(', ')}` : `ok   ${name}`);
const dup = (xs) => xs.filter((x, i) => xs.indexOf(x) !== i);
const members = checks.flatMap((c) => c.members);
const sources = checks.flatMap((c) => c.sources);

const TEXTS = ['id', 'name', 'gives', 'example', 'whenStopped', 'whenOff'];
check('every check has its texts', checks.flatMap((c) => TEXTS.filter((k) => typeof c[k] !== 'string' || !c[k].trim()).map((k) => `${c.id}.${k}`)));
check('what a check gives is one sentence', checks.filter((c) => !/^[^.!?]+[.]$/.test(c.gives.replace(/"[^"]*"/g, ''))).map((c) => c.id));
check('ids are unique', dup(checks.map((c) => c.id)));
check('every group exists and is used', [
  ...checks.map((c) => c.group).filter((g) => !groups.some((x) => x.id === g)),
  ...groups.map((g) => g.id).filter((g) => !checks.some((c) => c.group === g)),
]);
const WORDS = {
  where: ['session-start', 'before-call', 'after-call', 'turn-end', 'commit', 'push', 'pull-request', 'merge'],
  default: ['on', 'off'],
  audience: ['everybody', 'maintainers'],
  agents: ['yes', 'partly', 'with-full-access', 'if-switched-on', 'no'],
};
const AGENTS = ['claude', 'codex', 'antigravity', 'grok'];
check('the fixed words are used', checks.filter((c) => !c.where.length || c.where.some((w) => !WORDS.where.includes(w))
  || !WORDS.default.includes(c.default) || !WORDS.audience.includes(c.audience)
  || AGENTS.some((a) => !WORDS.agents.includes(c.agents[a]))).map((c) => c.id));

check('every source is a file', sources.filter((s) => !existsSync(join(root, s.path))).map((s) => s.path));
check('a script belongs to one entry', dup([...members, ...notChecks.members]));
const wired = guards.filter((g) => Object.keys(g.group).length || g.events.some((e) => e.startsWith('git:'))).map((g) => basename(g.script));
const known = new Set([...members, ...notChecks.members, ...sources.map((s) => basename(s.path))]);
check('every wired guard has an entry', [...new Set(wired)].filter((s) => !known.has(s)));
check('every member is started by a hook list', [...members, ...notChecks.members].filter((m) => !wired.includes(m) && !adapter.includes(m)));
const local = [...text('.pre-commit-config.yaml').matchAll(/^\s*- id: (\S+)/gm)].map((m) => m[1]);
const named = sources.filter((s) => s.path === '.pre-commit-config.yaml').map((s) => s.hook);
check('the commit checks are those of .pre-commit-config.yaml', [...local.filter((h) => !named.includes(h)), ...named.filter((h) => !local.includes(h))]);
const WF = '.github/workflows/';
const jobs = readdirSync(join(root, WF)).flatMap((f) => {
  const [head, body = ''] = text(WF + f).split(/^jobs:/m);
  return /^ {2}pull_request\b/m.test(head) ? [...body.matchAll(/^ {2}([\w-]+):\s*$/gm)].map((m) => `${f}:${m[1]}`) : [];
});
const namedJobs = [...sources.filter((s) => s.kind === 'workflow').map((s) => `${basename(s.path)}:${s.job}`), ...notChecks.jobs.ids];
check('the jobs are those that run on a pull request (a new one is a check with texts, or a line in notChecks.jobs)', [...jobs.filter((j) => !namedJobs.includes(j)), ...namedJobs.filter((j) => !jobs.includes(j))]);
const pack = [...text('scripts/precommit-packs/run.sh').matchAll(/fail "(.*)"/g)].map((m) => m[1]);
check('every rule of the project packs has an entry', ['gitleaks found', 'conflict markers in', 'must be a conventional', 'to protected branch', 'shellcheck reported', 'leak-class gate refused', 'large staged file', 'whitespace problems']
  .filter((r) => !pack.some((p) => p.includes(r)) || !checks.some((c) => c.messages.some((m) => m.includes(r)))));
const config = text('.pre-commit-config.yaml') + text('scripts/hooks/install-main-ref-transaction.sh');
const starts = (s) => ({
  hook: () => wired.includes(basename(s.path)) || adapter.includes(basename(s.path)),
  'git-hook': () => (s.path === '.pre-commit-config.yaml' ? !!s.hook : false) || s.path === 'scripts/precommit-packs/run.sh' || wired.includes(basename(s.path)) || config.includes(basename(s.path)),
  workflow: () => true,
}[s.kind]?.() ?? false);
check('every entry is started by something', checks.filter((c) => !c.sources.some(starts)).map((c) => c.id));
check('every source is started, or is read by one that is', sources.filter((s) => s.kind !== 'library' && !starts(s)).map((s) => s.path));
check('a check that stops says with which words', checks.filter((c) => c.stops && !c.messages.length).map((c) => c.id));
check('every message stands in a source', checks.flatMap((c) => c.messages.filter((m) => !c.sources.some((s) => text(s.path).includes(m))).map((m) => `${c.id} "${m}"`)));
check('an off switch in the environment is read by a source', checks.filter((c) => c.switch?.kind === 'env')
  .flatMap((c) => c.switch.keys.filter((k) => !c.sources.some((s) => code(s.path).includes('${' + k)))));
const inProject = (c) => guards.some((g) => c.members.includes(basename(g.script)) && (g.group['v1-adopter'] || g.group['himmel-ops']));
check('a hook that is on for Claude in a project is wired there', checks.filter((c) => c.members.length
  && ['yes', 'partly'].includes(c.agents.claude) && !inProject(c)).map((c) => c.id));
EOF

run() { node --input-type=module -e "$CHECKS" "$ROOT" "$1" 2>&1; }

out=$(run "$HERE/checks.json")
printf '%s\n' "$out"
case "$out" in *"a hook that is on for Claude"*) ;; *) fails=$((fails + 1)); echo "FAIL the list could not be judged" ;; esac
case "$out" in *FAIL*) fails=$((fails + 1)) ;; esac

red() {
    node -e "const f=require('fs'),d=JSON.parse(f.readFileSync(process.argv[1],'utf8'));$2;f.writeFileSync(process.argv[2],JSON.stringify(d))" "$HERE/checks.json" "$TMP/bad.json"
    case "$(run "$TMP/bad.json")" in
        *"FAIL $3"*) echo "ok   noticed: $1" ;;
        *) fails=$((fails + 1)); echo "FAIL not noticed: $1" ;;
    esac
}
red 'a wired guard without an entry' "d.checks=d.checks.filter(c=>c.id!=='secrets-not-read')" 'every wired guard has an entry: block-read-secrets.sh'
red 'an entry for a check that nothing starts' "d.checks[0].members.push('require-quiet-run.sh')" 'every member is started by a hook list: require-quiet-run.sh'
red 'an entry that names a file which nothing starts' "d.checks.push({...d.checks[0],id:'ghost',members:[],sources:[{kind:'git-hook',path:'scripts/hooks/guard-t3-thread-tools.sh',hook:'artifact-leakage'}],messages:[],switch:null})" 'every entry is started by something: ghost'
red 'a check that stops without its words' "d.checks[0].messages=[]" 'a check that stops says with which words: secrets-not-read'
red 'a rule of a project pack without an entry' "d.checks=d.checks.filter(c=>c.id!=='no-half-finished-merge')" 'every rule of the project packs has an entry: conflict markers in'
red 'a job on a pull request without an entry' "d.checks=d.checks.filter(c=>c.id!=='outside-change-is-seen')" 'the jobs are those that run on a pull request (a new one is a check with texts, or a line in notChecks.jobs): codeowner-review-gate.yml:gate'
red 'a check without an example' "d.checks[0].example=''" 'every check has its texts: secrets-not-read.example'
red 'a commit check without an entry' "d.checks=d.checks.filter(c=>c.id!=='no-leftovers')" 'the commit checks are those of .pre-commit-config.yaml: artifact-leakage'
red 'a message that no check prints' "d.checks[0].messages=['no such text']" 'every message stands in a source: secrets-not-read'
red 'an off switch that no script reads' "d.checks[0].switch.keys=['NO_SUCH_SWITCH']" 'an off switch in the environment is read by a source: NO_SUCH_SWITCH'

[ "$fails" -eq 0 ] || { echo "test-checks-list: $fails failed"; exit 1; }
echo 'test-checks-list: all passed'
