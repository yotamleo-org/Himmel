#!/usr/bin/env bash
# evidence: a ticket the operator marked keep does not close as Done without a merged pull request or a proof, and the Jira transition tests pass.
# verify: fix
# mutate: scripts/jira/src/commands/keep-gate.ts::if ((records.length === 0 && unreadable.length === 0) || options.merged()) return undefined;
# not-shown: a live Jira and a live GitHub; stand-ins answer both. See https://github.com/yotamleo-org/Himmel
set -u

repo="${EVIDENCE_REPO:-$PWD}"

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "$repo/scripts/jira" || fail "no Jira CLI at this ref"
tmp="$(mktemp -d "${TMPDIR:?}/ev14101.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
probe="src/commands/ev14101-probe.test.ts"
trap 'rm -rf "$tmp" "$probe"' EXIT

[ -d node_modules ] || npm ci --no-audit --no-fund > "$tmp/install.log" 2>&1 || { tail -20 "$tmp/install.log"; fail "npm ci failed"; }
mkdir -p "$tmp/release" "$tmp/keys" "$tmp/bin"
printf '%s\n' '#!/usr/bin/env bash' 'echo "[]"' > "$tmp/bin/gh" || fail "the gh stand-in cannot be written"
chmod +x "$tmp/bin/gh" || fail "the gh stand-in cannot be made runnable"

cat > "$probe" <<'PROBE'
import { expect, it, vi } from 'vitest';
import { transitionIssue } from './transition.js';

vi.mock('../breadcrumb.js', () => ({ writeJiraBreadcrumb: vi.fn() }));

it('a kept ticket is not closed as Done without a proof', async () => {
  let posts = 0;
  const req = (async (method: string, path: string) => {
    if (path.endsWith('/transitions') && method === 'GET') return { transitions: [{ id: '3', name: 'Done' }] };
    if (method === 'POST') { posts++; return {}; }
    if (path.includes('/comment?')) {
      return { comments: [{ id: '1', created: '2026-11-15T10:00:00.000+0100', body: { type: 'doc', version: 1, content: [{ type: 'paragraph', content: [{ type: 'text', text: 'operator O-v1.1.3-0156' }] }] } }], total: 1 };
    }
    return { fields: { status: { name: posts ? 'Done' : 'To Do', statusCategory: { key: posts ? 'done' : 'new' } }, labels: [] } };
  }) as never;
  await expect(transitionIssue('ACME-1', 'Done', { version: false }, req)).rejects.toThrow(/keep/);
  expect(posts).toBe(0);
});
PROBE

echo "1. a kept ticket, no merged pull request, no proof"
HIMMEL_RELEASE_STATE_DIR="$tmp/release" HIMMEL_RELEASE_KEY_DIR="$tmp/keys" PATH="$tmp/bin:$PATH" \
    node_modules/.bin/vitest run "$probe" || fail "the kept ticket closes as Done with nothing to show"
rm -f "$probe"

echo "2. the transition tests"
node_modules/.bin/vitest run src/commands/transition.test.ts || fail "the transition tests are red"

echo "3. the types"
node_modules/.bin/tsc -p . --noEmit || fail "the types do not check"
echo "EVIDENCE-CLAIM holds"
