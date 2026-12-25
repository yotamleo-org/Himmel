#!/usr/bin/env bash
# evidence: followUpIntake preserves a closed parent's actual version in parent_version even when it is not the current unreleased version, and records null when the parent has no version.
# verify: fix
# mutate: scripts/jira/src/commands/create.ts::    follow_up_of: p.key, parent_status: p.status, parent_version: inCurrent ? p.current : (p.versions[0] ?? null),
# not-shown: live Jira API calls; commander is a stand-in here (https://github.com/yotamleo-org/Himmel)
# shellcheck disable=SC2016
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/jira/src/commands/create.ts ] || fail "create.ts is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-9005.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/scripts" "$w/node_modules/commander" || fail "no fixture"
tar --exclude=node_modules --exclude=./jira/dist -cf - -C scripts . | tar -xf - -C "$w/scripts" || fail "no copy of sources"
tar -cf - marketplace/plugins/himmel-ops/scripts | tar -xf - -C "$w" || fail "no copy of ticket rules"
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
grep -rlE 'constructor\(.*readonly ' "$w/scripts/jira/src" --include='*.ts' > "$w/rewrite" || fail "no source to prepare"
while IFS= read -r f; do node "$w/strippable.mjs" "$f" || fail "cannot prepare $f"; done < "$w/rewrite"
printf '{"name":"commander","type":"module","main":"index.js"}\n' > "$w/node_modules/commander/package.json"
cat > "$w/node_modules/commander/index.js" <<'JS'
export class InvalidArgumentError extends Error {}
const chain = (target) => { const p = new Proxy(target, { get: (t, k) => (k in t ? t[k] : () => p) }); return p; };
export class Option { constructor() { return chain(this); } }
export class Command { constructor() { this.subs = {}; return chain(this); } command(spec) { const c = new Command(); this.subs[spec.split(' ')[0]] = c; return c; } action(fn) { this.run = fn; return this; } }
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
const { followUpIntake } = await import('./scripts/jira/src/commands/create.ts');
const a = followUpIntake({ type: 'Task', followUpOf: 'ACME-5', proposal: true }, { key: 'ACME-5', status: 'Done', done: true, versions: ['v1.1.2'], current: 'v1.1.3', frozen: true });
const b = followUpIntake({ type: 'Task', followUpOf: 'ACME-5', proposal: true }, { key: 'ACME-5', status: 'Done', done: true, versions: [], current: 'v1.1.3', frozen: true });
const got = `${a.evidence?.parent_version}/${b.evidence?.parent_version}`;
process.stdout.write(`${got}\n`);
if (a.evidence?.parent_version !== 'v1.1.2' || b.evidence?.parent_version !== null) process.exit(1);
JS

got="$(HOME="$w/home" JIRA_PROJECT_KEY="ACME" JIRA_BASE_URL=http://127.0.0.1:9 JIRA_ALLOW_HOST=127.0.0.1:9 JIRA_EMAIL=a JIRA_API_TOKEN="x" \
  node --import "$w/hooks.mjs" "$w/run.mjs" 2>&1)" || fail "check failed: $got"
[ "$got" = "v1.1.2/null" ] || fail "unexpected result: $got"
echo "EVIDENCE-CLAIM holds"
