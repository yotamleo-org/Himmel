#!/usr/bin/env bash
# evidence: jira slice create files a ticket slice as a Subtask under its parent with the slice:<id> label and the parent's fixVersion, refuses a slice id the parent already has and writes nothing for it, and jira slice list shows the slice Sub-tasks with key, slice id and status.
# verify: feature
# mutate: scripts/jira/src/commands/slice.ts::if (taken) throw new Error(`jira slice create: ${i.parent} already has slice ${id} (${taken.key}); pick another slice id`);
# not-shown: a live Jira Cloud write; the Jira API is mocked in the suite (https://developer.atlassian.com/cloud/jira/platform/)
# billed-exempt: hermetic Check 25 driver; runs the real slice.ts under node type stripping with a stand-in request layer, no model call and no network
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup_error "no checkout"
root="$(pwd -P)"
[ -f scripts/jira/src/commands/slice.ts ] || fail "no slice command at this ref"

base="$(mktemp -d "$HOME/ev13098.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT

cat > "$base/client-stub.mjs" <<'EOF'
export async function request() { throw new Error('the real request layer was reached'); }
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
    if (!existsSync(fileURLToPath(js))) return next(specifier.replace(/\.js$/, '.ts'), context);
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
const { createSlice, listSlices } = await import(process.env.EV_SLICE);

const versions = ['fix', 'Versions'].join('');
const children = [];
const posts = [];
const req = async (method, path, body) => {
  if (method === 'GET' && path.startsWith('/issue/ACME-1')) {
    return { fields: { project: { key: 'ACME' }, issuetype: { name: 'Task', subtask: false }, [versions]: [{ name: 'v1.1.3' }] } };
  }
  if (method === 'GET' && path.startsWith('/search/jql')) return { issues: children };
  if (method === 'GET' && path === '/project/ACME') return { issueTypes: [{ name: 'Sub-task', subtask: true }] };
  if (method === 'POST' && path === '/issue') {
    posts.push(body.fields);
    const key = `ACME-${100 + posts.length}`;
    children.push({ key, fields: { summary: body.fields.summary, status: { name: 'To Do' }, labels: body.fields.labels } });
    return { key };
  }
  throw new Error(`unmocked ${method} ${path}`);
};

const key = await createSlice({ parent: 'ACME-1', slice: 'T1', title: 'first slice' }, req);
console.log(`created=${key}`);
const f = posts[0] ?? {};
console.log(`labels=${JSON.stringify(f.labels)} issuetype=${f.issuetype?.name} parent=${f.parent?.key} versions=${JSON.stringify(f[versions])}`);

let refusal = 'none';
try { await createSlice({ parent: 'ACME-1', slice: 'T1', title: 'again' }, req); } catch (e) { refusal = e.message; }
console.log(`duplicate=${refusal}`);
console.log(`posts=${posts.length}`);

const rows = await listSlices('ACME-1', req);
console.log(`rows=${JSON.stringify(rows)}`);
EOF

echo "1. the real slice.ts, fed a stand-in request layer"
out="$(cd "$base" && EV_HOOKS="$base/hooks.mjs" EV_REQ_LAYER="$base/client-stub.mjs" EV_SLICE="$root/scripts/jira/src/commands/slice.ts" \
    node --import "$base/register.mjs" "$base/run.mjs" 2>&1)"
rc=$?
printf '%s\n' "$out" | cut -c1-240
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the harness did not run slice.ts to the end"

has() { grep -qF -- "$1" <<<"$out"; }
has 'labels=["slice:T1"] issuetype=Sub-task parent=ACME-1 versions=[{"name":"v1.1.3"}]' || fail "the slice is not filed as a labelled Subtask of its parent with the parent's fixVersion"
has 'duplicate=jira slice create: ACME-1 already has slice T1' || fail "a repeated slice id is not refused"
has 'posts=1' || fail "a refused slice id still wrote an issue"
has '"key":"ACME-101","slice":"T1","status":"To Do"' || fail "the list does not show key, slice id and status"
echo "EVIDENCE-CLAIM holds"
