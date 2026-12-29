#!/usr/bin/env bash
# evidence: jira slice create files the slice under the sub-task issue type name the parent's own project defines, Sub-task or Subtask, and refuses without writing when the project has neither or its issue types cannot be read.
# verify: fix
# mutate: scripts/jira/src/commands/slice.ts::issuetype: { name: await subtaskTypeName(parent.fields.project.key, req) },
# not-shown: a live Jira Cloud write; the Jira API is mocked in the suite (https://developer.atlassian.com/cloud/jira/platform/)
# billed-exempt: hermetic Check 25 driver; runs the real slice.ts under node type stripping with a stand-in request layer, no model call and no network
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup_error "no checkout"
root="$(pwd -P)"
[ -f scripts/jira/src/commands/slice.ts ] || fail "no slice command at this ref"

base="$(mktemp -d "$HOME/ev13172.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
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
const { createSlice } = await import(process.env.EV_SLICE);

const types = (...names) => ({ issueTypes: [{ name: 'Task', subtask: false }, ...names.map((name) => ({ name, subtask: true }))] });
const projects = { DASH: types('Sub-task'), PLAIN: types('Subtask'), OTHER: types('Technical task') };

for (const project of ['DASH', 'PLAIN', 'OTHER', 'HIDDEN']) {
  const posts = [];
  const req = async (method, path, body) => {
    if (method === 'GET' && path.startsWith(`/issue/${project}-1?`)) return { fields: { project: { key: project }, issuetype: { name: 'Task', subtask: false } } };
    if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
    if (method === 'GET' && path === `/project/${project}` && projects[project]) return projects[project];
    if (method === 'POST' && path === '/issue') {
      posts.push(body.fields.issuetype?.name);
      return { key: `${project}-2` };
    }
    throw new Error(`HTTP 404 on ${method} ${path}`);
  };
  let outcome;
  try { outcome = `created ${await createSlice({ parent: `${project}-1`, slice: 'T1', title: 'first slice' }, req)}`; } catch (e) { outcome = e.message; }
  console.log(`${project}: posted=${JSON.stringify(posts)} ${outcome}`);
}
EOF

echo "1. the real slice.ts, fed a stand-in request layer, one parent in each of four projects"
out="$(cd "$base" && EV_HOOKS="$base/hooks.mjs" EV_REQ_LAYER="$base/client-stub.mjs" EV_SLICE="$root/scripts/jira/src/commands/slice.ts" \
    NODE_NO_WARNINGS=1 node --import "$base/register.mjs" "$base/run.mjs" 2>&1)"
rc=$?
printf '%s\n' "$out" | cut -c1-240
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the harness did not run slice.ts to the end"

has() { grep -qF -- "$1" <<<"$out"; }
has 'DASH: posted=["Sub-task"] created DASH-2' || fail "a project that names the type Sub-task does not get a Sub-task"
has 'PLAIN: posted=["Subtask"] created PLAIN-2' || fail "a project that names the type Subtask does not get a Subtask"
has 'OTHER: posted=[] jira slice create: project OTHER has no Sub-task or Subtask issue type (its sub-task types: Technical task)' || fail "a project with neither type is not refused before the write"
has 'HIDDEN: posted=[] jira slice create: cannot read the issue types of project HIDDEN' || fail "unreadable issue types are not refused before the write"
echo "EVIDENCE-CLAIM holds"
