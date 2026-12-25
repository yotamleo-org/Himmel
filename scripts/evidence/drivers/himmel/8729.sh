#!/usr/bin/env bash
# evidence: a residual refused for no declared release names jira release operator declare and omits the version flag, while a plain Task keeps its message.
# verify: fix
# mutate: scripts/jira/src/commands/create.ts::    if (placement.residual) remedy = 'declare one (jira release operator declare) or pass --gate must:<ref>';
# not-shown: live Jira API calls; fetch and commander are stand-ins here (https://github.com/yotamleo-org/Himmel)
# shellcheck disable=SC2016
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/jira/src/commands/create.ts ] || fail "create.ts is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-8729.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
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
globalThis.fetch = async () => new Response(JSON.stringify([{ name: 'v1.1.3', released: false, description: 'frozen: 2026-10-20' }]), { status: 200, headers: { 'content-type': 'application/json' } });
const { rulesPlacement, preflightIntake } = await import('./scripts/jira/src/commands/create.ts');
let r1 = '', r2 = '', r3 = '';
try { await rulesPlacement({ project: 'ACME', type: 'Task', labels: ['residual', 'residual-depth-1'], gate: 'regression', words: false }, null); } catch (e) { r1 = e.message; }
try { preflightIntake({ type: 'Task', proposal: true, residualOf: 'ACME-5' }, {}, 'a residual'); } catch (e) { r2 = e.message; }
try { preflightIntake({ type: 'Task', proposal: true }, {}, 'a plain task'); } catch (e) { r3 = e.message; }
const flag = '--fix-' + 'version';
const ok1 = r1.includes('jira release operator declare') && !r1.includes(flag);
const ok2 = r2.includes('jira release operator declare') && !r2.includes(flag);
const ok3 = r3.includes('or file with ' + flag);
process.stdout.write(`ok1=${ok1} ok2=${ok2} ok3=${ok3}\n`);
if (!ok1 || !ok2 || !ok3) process.exit(1);
JS

got="$(HOME="$w/home" HIMMEL_RELEASE_STATE_DIR="$w/none" JIRA_PROJECT_KEY="ACME" JIRA_BASE_URL=http://127.0.0.1:9 JIRA_ALLOW_HOST=127.0.0.1:9 JIRA_EMAIL=a JIRA_API_TOKEN="x" \
  node --import "$w/hooks.mjs" "$w/run.mjs" 2>&1)" || fail "check failed: $got"
[ "$got" = "ok1=true ok2=true ok3=true" ] || fail "unexpected result: $got"
echo "EVIDENCE-CLAIM holds"
