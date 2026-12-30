#!/usr/bin/env bash
# verify: fix
# tools: bun
# mutate: scripts/jira/src/backlog.ts::        await move(target = other);
# evidence: a versioned issue still in Backlog is moved to a not-started status when the project has no "To Do" (https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issues/)
# not-shown: a real Jira project; the live suite writes to one and needs a sign-in (https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issues/)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD/scripts/jira/src"
[ -f "$src/backlog.ts" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-5214.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/commands" "$w/release" || fail "no scratch directory"
cp "$src/backlog.ts" "$w/backlog.ts"
printf 'export const isBacklog = () => false;\n' > "$w/release/filing-rules.ts"

cat > "$w/client.ts" <<'TS'
export const state = { status: 'Backlog' };
export const to = [
  { id: '1', name: 'Doing', to: { name: 'In Progress', statusCategory: { key: 'indeterminate' } } },
  { id: '2', name: 'Select', to: { name: 'Selected for Development', statusCategory: { key: 'new' } } },
];
export async function request<T>(method: string, path: string): Promise<T> {
  if (path.endsWith('/transitions')) return { transitions: to } as T;
  return { fields: { status: { name: state.status }, labels: [], fixVersions: [{ name: 'v1' }] } } as T;
}
TS
cat > "$w/breadcrumb.ts" <<'TS'
export function writeJiraBreadcrumb() {}
TS
cat > "$w/commands/transition.ts" <<'TS'
import { state, to } from '../client.js';
export class TransitionNotFound extends Error {
  constructor(status: string) { super(`Transition "${status}" not found`); }
}
export const findTransition = (all: typeof to, name: string) => all.find((t) => t.to.name === name);
export async function transitionIssue(_key: string, name: string) {
  if (!findTransition(to, name)) throw new TransitionNotFound(name);
  state.status = name;
}
TS
cat > "$w/run.ts" <<'TS'
import { placeBacklog } from './backlog.js';
import { state } from './client.js';
try {
  console.log(await placeBacklog('K-1', 'To Do', false));
  console.log(await placeBacklog('K-1', 'To Do'));
  console.log(`status now: ${state.status}`);
} catch (e) {
  console.log((e as Error).message);
  process.exit(1);
}
TS

rc=0
bun "$w/run.ts" > "$w/out" 2>&1 || rc=$?
cat "$w/out"
{ [ "$rc" -eq 0 ] && grep -qxF 'status now: Selected for Development' "$w/out" && grep -q '^DRY-RUN K-1 Backlog → Selected for Development' "$w/out"; } || fail "the issue did not leave Backlog (exit $rc)"
echo "EVIDENCE-CLAIM holds"
exit 0
