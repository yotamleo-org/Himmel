// The model of the merge service, and how its paths are driven on the real merge-green.sh with a stand-in for GitHub.
// bash scripts/qa/path-check.sh scripts/station-ops/merge-green-model/check.mjs
import fs from 'node:fs';
import path from 'node:path';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { TMP, pathCheck } from '../../qa/path-check.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PROGRAM = 'station-ops/merge-green.sh';
const LAST_LOOK = `    if held "$pr"; then back "$pr" "$head" "stands on the hold list"; return; fi
    if queue_on;`;

const VERSION = [null, '1'.repeat(40), '2'.repeat(40)];
const WORLD = {
  Push: 'echo 2 > "$W/github"; echo Push >> "$W/did"',
  Add: 'cp "$W/note.$(cat "$W/github")" "$Q/.7.new"; mv "$Q/.7.new" "$Q/7"; echo Add >> "$W/did"',
  Hold: 'echo 7 >> "$Q/holds"; echo Hold >> "$W/did"',
};

const MODELS = {
  MergeGreen: { constant: 'Fault', good: 'none', file: PROGRAM, drive, faults: {
    anynote: ['NewHandInStays', ['[ "$(cat "$Q/$1")" = "$text" ] ||', 'true ||', 1]],
    onelook: ['HoldStops', [LAST_LOOK, '    if queue_on;', 1]],
  } },
};

await pathCheck({ here: HERE, code: path.resolve(HERE, '../..'), copied: [PROGRAM], models: MODELS });

async function drive(code, steps) {
  const actions = steps.slice(1).map((s) => s.action);
  const end = actions.length - 1;
  const start = actions.lastIndexOf('Start', end);
  const ask = actions.indexOf('Ask', start);
  assert.ok(start >= 0 && ask > start, `the path holds no whole round: ${actions.join(', ')}`);
  const world = (from, to) => actions.slice(from, to).filter((a) => a in WORLD).map((a) => WORLD[a]).join('\n');

  const W = fs.mkdtempSync(path.join(TMP, 'merge.'));
  const Q = path.join(W, 'home/.himmel/state/merge-green');
  const repo = path.join(W, 'repo/scripts/station-ops');
  for (const d of [Q, path.join(W, 'bin'), repo, path.join(W, 'repo/scripts/cr')]) fs.mkdirSync(d, { recursive: true });
  const write = (file, text, mode) => fs.writeFileSync(path.join(W, file), text, { mode });
  const read = (file) => (fs.existsSync(path.join(W, file)) ? fs.readFileSync(path.join(W, file), 'utf8') : '');
  for (const v of [1, 2]) write(`note.${v}`, `${VERSION[v]}\nreader a: none\njudge b: none\n`);
  write('github', '1\n');
  write('repo/scripts/cr/coderabbit-green.mjs', '');
  fs.writeFileSync(path.join(Q, 'holds'), '');
  fs.copyFileSync(path.join(W, 'note.1'), path.join(Q, '7'));
  fs.copyFileSync(path.join(code, PROGRAM), path.join(repo, 'merge-green.sh'));
  write('bin/gh', `#!/usr/bin/env bash
case "$*" in
  "pr view "*) ${world(start, ask)}
    printf 'OPEN %s MERGEABLE main \\n' "$(head -n 1 "$W/note.$(cat "$W/github")")"
    ${world(ask, end)} ;;
  *statusCheckRollup*) printf '2027-01-02T09:00:00Z\\t%s/pr\\t1 pass\\t%s\\n' tests tests lint lint ;;
  *ci-trust-paths.txt*) echo '^hooks/' ;;
  *compare*) printf '1\\napp.txt\\n' ;;
  *mergeQueue*) echo none ;;
  "pr merge "*) [ "\${@: -1}" = "$(head -n 1 "$W/note.$(cat "$W/github")")" ] || { echo "Head branch was modified"; exit 1; }
    echo "$*" >> "$W/merged" ;;
  *) exit 91 ;;
esac
`, 0o755);
  const env = { PATH: `${path.join(W, 'bin')}:${process.env.PATH}`, HOME: path.join(W, 'home'), W, Q, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1' };
  const bash = (...args) => {
    const r = spawnSync('bash', args, { cwd: path.join(W, 'repo'), env, encoding: 'utf8', timeout: 30_000 });
    assert.equal(r.status, 0, `${args[0]} ended with ${r.status}: ${r.stdout}${r.stderr}`);
  };
  bash('-c', `git init -q . && git remote add origin https://github.com/o/r.git\n${world(0, start)}`);
  bash(path.join(repo, 'merge-green.sh'), 'run');
  assert.equal(read('did').trim().split('\n').join(), actions.slice(0, end).filter((a) => a in WORLD).join(), 'a step of the path was not carried out');
  return actions[end] === 'Merge' ? read('merged') === '' : !read('home/.himmel/state/merge-green/back/7').startsWith(VERSION[2]);
}
