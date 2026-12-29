#!/usr/bin/env bash
# evidence: `jira get <KEY>` prints the ticket's newest comments (the last 10, with the omitted count) by default, even when the issue's embedded comment page is cut short; `--no-comments` and `--json` do not ask for them.
# not-shown: a live Jira read (the command is fed a stand-in request layer for https://developer.atlassian.com/cloud/jira/platform/), the batch framing with comments, and the build of dist/.
# verify: feature
# mutate: scripts/jira/src/commands/get.ts::lines.push(...commentLines(issue, mode));
# billed-exempt: hermetic Check 25 driver; runs the real get.ts under node's type stripping with a stand-in request layer, no model call and no network
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup_error "no checkout"
root="$(pwd -P)"
[ -f scripts/jira/src/commands/get.ts ] || setup_error "no get.ts"

base="$(mktemp -d "$HOME/ev12953.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT

cat > "$base/client-stub.mjs" <<'EOF'
export async function request(method, path) { return globalThis.__serve(method, path); }
export function baseUrl() { throw new Error('no site url'); }
EOF

cat > "$base/hooks.mjs" <<'EOF'
import { existsSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
const stub = process.env.EV_REQ_LAYER;
export async function resolve(specifier, context, next) {
  if (/(^|\/)client\.js$/.test(specifier)) return { url: pathToFileURL(stub).href, shortCircuit: true };
  if (specifier.startsWith('.') && specifier.endsWith('.js') && context.parentURL) {
    const js = new URL(specifier, context.parentURL);
    if (!existsSync(fileURLToPath(js))) {
      return next(specifier.replace(/\.js$/, '.ts'), context);
    }
  }
  return next(specifier, context);
}
EOF

cat > "$base/register.mjs" <<'EOF'
import { register } from 'node:module';
import { pathToFileURL } from 'node:url';
register(pathToFileURL(process.env.EV_HOOKS).href);
EOF

cat > "$base/run.mjs" <<'EOF'
const { registerGet } = await import(process.env.EV_GET);
const flags = [];
const chain = {
  command() { return chain; },
  description() { return chain; },
  option(flag) { flags.push(flag.split(' ')[0]); return chain; },
  action(fn) { chain.fn = fn; return chain; },
};
registerGet(chain);

const adf = (t) => ({ type: 'doc', version: 1, content: [{ type: 'paragraph', content: [{ type: 'text', text: t }] }] });
const note = (n) => ({ id: String(n), author: { displayName: 'Carbon' }, created: `2026-01-01T00:${String(Math.floor(n / 60)).padStart(2, '0')}:${String(n % 60).padStart(2, '0')}.000+0000`, body: adf(`note ${n}`) });
const range = (a, b) => Array.from({ length: b - a + 1 }, (_, i) => note(a + i));
const issue = (comment) => ({ key: 'ACME-1', fields: { summary: 'S', status: { name: 'To Do' }, issuetype: { name: 'Task' }, description: null, comment } });

async function run(scenario, argv, served) {
  const paths = [];
  globalThis.__serve = async (_m, path) => { paths.push(path); return served(path); };
  const lines = [];
  const log = console.log;
  console.log = (...a) => lines.push(a.join(' '));
  const options = { comments: !argv.includes('--no-comments'), allComments: argv.includes('--all-comments') || undefined, json: argv.includes('--json') || undefined };
  try { await chain.fn(['ACME-1'], options); } finally { console.log = log; }
  console.log(`[${scenario}] paths=${paths.join(' | ')}`);
  console.log(`[${scenario}] out=${JSON.stringify(lines.join('\n'))}`);
}

console.log(`flags=${flags.join(',')}`);
await run('default', [], () => issue({ total: 2, comments: range(1, 2) }));
await run('no-comments', ['--no-comments'], () => issue({ total: 2, comments: range(1, 2) }));
await run('json', ['--json'], () => issue({ total: 2, comments: range(1, 2) }));
await run('cut-short', [], (p) => (p.includes('/comment?') ? { comments: range(111, 120).reverse() } : issue({ total: 120, comments: range(1, 20) })));
EOF

echo "1. the real get.ts, fed a stand-in request layer"
out="$(cd "$base" && EV_HOOKS="$base/hooks.mjs" EV_REQ_LAYER="$base/client-stub.mjs" EV_GET="$root/scripts/jira/src/commands/get.ts" \
    node --import "$base/register.mjs" "$base/run.mjs" 2>&1)"
rc=$?
printf '%s\n' "$out" | cut -c1-200
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the harness did not run get.ts to the end"

line() { printf '%s\n' "$out" | grep -F "[$1] $2="; }
has() { line "$1" "$2" | grep -qF -- "$3"; }

printf '%s\n' "$out" | grep -qF -- '--no-comments' || fail "get registers no --no-comments flag"
printf '%s\n' "$out" | grep -qF -- '--all-comments' || fail "get registers no --all-comments flag"
has default out 'Comments: 2, oldest first' || fail "the default output carries no comments header"
has default out '\n  note 2' || fail "the default output carries no indented comment body"
has no-comments paths ',comment' && fail "--no-comments still asks for the comment field"
has json paths ',comment' && fail "--json still asks for the comment field"
has cut-short out 'Comments: last 10 of 120' || fail "a cut-short comment page is not reported as the last 10 of 120"
has cut-short out 'note 120' || fail "a cut-short comment page does not show the newest comment"
has cut-short out 'note 20"' && fail "a cut-short comment page shows the embedded old comments"

echo "EVIDENCE-CLAIM holds"
