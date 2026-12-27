#!/usr/bin/env bash
# evidence: jira edit and jira move --backlog refuse to leave a High Bug in the backlog with no operator decision, and an ordinary edit of a Medium Bug still writes.
# verify: fix
# mutate: scripts/jira/src/commands/edit.ts::if (target === undefined) await checkBacklogDecision(
# not-shown: the vitest suite, and a move or edit that names a decision; Jira and the commander package are stand-ins here (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/jira/src/commands/edit.ts ] && [ -f scripts/jira/src/commands/move.ts ] || fail "the commands are absent"
w="$(mktemp -d "${TMPDIR:?}/ev-10092.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/scripts" "$w/node_modules/commander" || fail "no fixture"
tar --exclude=node_modules --exclude=./jira/dist -cf - -C scripts . | tar -xf - -C "$w/scripts" || fail "no copy of the sources"
tar -cf - marketplace/plugins/himmel-ops/scripts | tar -xf - -C "$w" || fail "no copy of the ticket rules"
cat > "$w/strippable.mjs" <<'JS'
import { readFileSync, writeFileSync } from 'node:fs';
for (const file of process.argv.slice(2)) {
  writeFileSync(file, readFileSync(file, 'utf8').replace(/constructor\(([^\n]*\breadonly\b[^\n]*)\) \{\n([\s\S]*?)\n  \}/g,
    (_m, params, body) => {
      const kept = [...params.matchAll(/readonly (\w+)/g)].map((p) => `    this.${p[1]} = ${p[1]};`);
      return `constructor(${params.replaceAll('readonly ', '')}) {\n${body}\n${kept.join('\n')}\n  }`;
    }));
}
JS
grep -rlE 'constructor\(.*readonly ' "$w/scripts/jira/src" --include='*.ts' > "$w/rewrite" || fail "no source to prepare for node"
while IFS= read -r f; do node "$w/strippable.mjs" "$f" || fail "cannot prepare $f for node"; done < "$w/rewrite"
printf '{"name":"commander","type":"module","main":"index.js"}\n' > "$w/node_modules/commander/package.json"
cat > "$w/node_modules/commander/index.js" <<'JS'
export class InvalidArgumentError extends Error {}
const chain = (target) => {
  const p = new Proxy(target, { get: (t, k) => (k in t ? t[k] : () => p) });
  return p;
};
export class Option { constructor() { return chain(this); } }
export class Command {
  constructor() { this.subs = {}; return chain(this); }
  command(spec) { const c = new Command(); this.subs[spec.split(' ')[0]] = c; return c; }
  action(fn) { this.run = fn; return this; }
}
JS
cat > "$w/hooks.mjs" <<'JS'
import { existsSync } from 'node:fs';
import { registerHooks } from 'node:module';
registerHooks({
  resolve(specifier, context, next) {
    if (specifier.startsWith('.') && specifier.endsWith('.js')) {
      const ts = new URL(specifier.slice(0, -3) + '.ts', context.parentURL);
      if (existsSync(ts)) return next(ts.href, context);
    }
    return next(specifier, context);
  },
});
JS
cat > "$w/run.mjs" <<'JS'
import { Command } from 'commander';
import { markdownToAdf } from './scripts/jira/src/adf.ts';
const [verb, priority, options] = process.argv.slice(2);
const description = markdownToAdf(`## Impact
The console loses a worker.

## What
Keep the worker visible after refresh.

## Why
An operator needs to see every running worker.

## Plan
1. Reload the active worker list.

## DoD
- The worker remains visible.

## Proof
Repro: unverified — stand-in ticket

## Agent detail
Compare the worker list before and after a refresh.`);
let current = priority;
const writes = [];
globalThis.fetch = async (input, init) => {
  const url = new URL(String(input));
  const path = url.pathname.replace('/rest/api/3', '') + url.search;
  const method = init?.method ?? 'GET';
  const json = (v) => new Response(JSON.stringify(v), { status: 200, headers: { 'content-type': 'application/json' } });
  if (method !== 'GET') {
    writes.push(method);
    if (method === 'PUT') current = JSON.parse(init.body).fields.priority.name;
    return new Response(null, { status: 204 });
  }
  if (path.startsWith('/project/') && path.endsWith('/versions')) return json([]);
  if (path.startsWith('/search')) return json({ issues: [] });
  if (path.includes('/comment')) return json({ comments: [] });
  if (path.includes('/transitions')) return json({ transitions: [{ id: '31', name: 'Done' }] });
  return json({ fields: { summary: 'a stand-in ticket', issuetype: { name: 'Bug' }, priority: { name: current },
    labels: ['standalone'], status: { name: 'Backlog' }, description } });
};
process.exit = (code) => { throw new Error(`exit ${code}`); };
const said = [];
console.log = console.error = (...a) => { said.push(a.join(' ')); };
const root = new Command();
const mod = await import(`./scripts/jira/src/commands/${verb}.ts`);
mod[verb === 'edit' ? 'registerEdit' : 'registerMove'](root);
try { await root.subs[verb].run('ACME-2', JSON.parse(options)); }
catch (e) { said.push(e.message); }
const refused = said.some((s) => s.includes('enters the backlog only by an operator decision'));
if (JSON.parse(options).priority === 'Low' && (current !== 'Low' || !said.includes('ACME-2 edited'))) throw new Error('edit did not complete');
process.stdout.write(`refused=${refused ? 'yes' : 'no'} writes=${writes.length}\n`);
JS

run() {
    HOME="$w/home" HIMMEL_RELEASE_STATE_DIR="$w/release" HIMMEL_ADMISSIONS_LEDGER="$w/adm.jsonl" \
        TICK_TRACKER_MIRROR_DIR="$w/mirror" CLAUDECODE="" HIMMEL_CONSOLE_LEG="" HIMMEL_RELEASE_MANAGER="" JIRA_PROJECT_KEY="ACME" \
        JIRA_BASE_URL=http://127.0.0.1:9 JIRA_ALLOW_HOST=127.0.0.1:9 JIRA_EMAIL=a JIRA_API_TOKEN="x" \
        node --import "$w/hooks.mjs" "$w/run.mjs" "$@"
}

echo "1. edit a Medium Bug in the backlog to priority High, no decision"
got="$(run edit Medium '{"priority":"High"}')"
echo "   $got"
[ "$got" = "refused=yes writes=0" ] || fail "edit leaves a High Bug in the backlog"
echo "2. move --backlog of a High Bug, no decision"
got="$(run move High '{"toProject":"ACME","sector":"Ship loop","parent":"ACME-9","backlog":true,"proposedVersion":"backlog","why":"waits for a later release","dryRun":true}')"
echo "   $got"
[ "$got" = "refused=yes writes=0" ] || fail "move parks a High Bug in the backlog"
echo "3. control: edit a Medium Bug in the backlog to priority Low"
got="$(run edit Medium '{"priority":"Low"}')" || fail "the ordinary edit returned an error"
echo "   $got"
[ "$got" = "refused=no writes=1" ] || fail "the ordinary edit did not complete exactly once"
echo "EVIDENCE-CLAIM holds"
