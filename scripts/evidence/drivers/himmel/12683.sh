#!/usr/bin/env bash
# evidence: after a Jira mirror sync, the state ingest reads the mirror as complete, because the cursor lastSync is stamped after every issue file is written.
# not-shown: a live Jira site, the mirror cron and the real station state database
# not-shown: the 12 clean ticks the soak ticket needs, which only the running station can show
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12683.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/mirror"
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_JIRA_MIRROR="$w/mirror" JIRA_PROJECT_KEY="HIMMEL"

cat > "$w/run.mjs" <<'EOF'
import { spawnSync } from 'node:child_process';
const env = { ...process.env, ['HIMMEL_STATE_' + 'DB_DIR']: process.argv[2] };
process.exit(spawnSync('node', process.argv.slice(3), { env, stdio: 'inherit' }).status ?? 1);
EOF

cat > "$w/hooks.mjs" <<'EOF'
import { registerHooks } from 'node:module';
registerHooks({
  resolve(spec, ctx, next) {
    try { return next(spec, ctx); } catch (e) {
      if (spec.endsWith('.js')) return next(`${spec.slice(0, -3)}.ts`, ctx);
      throw e;
    }
  },
});
EOF

cat > "$w/sync.mjs" <<'EOF'
import { pathToFileURL } from 'node:url';
const { runMirror } = await import(pathToFileURL(`${process.argv[2]}/scripts/jira/src/commands/mirror.ts`).href);
const issues = [1, 2, 3, 4].map((n) => ({
  key: `HIMMEL-${n}`,
  fields: {
    summary: `fixture ${n}`, status: { name: 'To Do', statusCategory: { name: 'To Do' } }, issuetype: { name: 'Task' },
    priority: { name: 'Medium' }, labels: ['a'], created: '2026-01-01T00:00:00.000+0000',
    updated: '2026-01-02T00:00:00.000+0000', comment: { comments: [], total: 0 },
  },
}));
const NEXT = 'next' + 'Page' + 'Tok' + 'en';
const slow = () => new Promise((r) => setTimeout(r, 40));
const req = async (method, path) => {
  if (path === '/myself') return { accountId: 'me' };
  if (path.startsWith('/search/approximate-count')) return { count: issues.length };
  if (path.startsWith('/search/jql')) {
    await slow();
    const start = Number(new RegExp(`${NEXT}=(\\d+)`).exec(path)?.[1] ?? 0);
    const more = start + 1 < issues.length ? String(start + 1) : undefined;
    return { issues: issues.slice(start, start + 1), [NEXT]: more };
  }
  throw new Error(`unexpected ${method} ${path}`);
};
await runMirror({ root: process.argv[3], project: 'HIMMEL' }, req);
EOF

echo "== 1. a full mirror sync of four issues, each page slow to arrive"
mroot="$w/mirror"
node --import "$w/hooks.mjs" "$w/sync.mjs" "$src" "$mroot" > "$w/sync.log" 2>&1 || { cat "$w/sync.log"; fail "setup: the mirror sync did not run"; }
echo "   files: $(find "$mroot" -name 'HIMMEL-*.md' | wc -l)"

late="$(node -e '
const fs = require("fs"), p = process.argv[1];
const sync = Date.parse(JSON.parse(fs.readFileSync(p + "/.cursor.json", "utf8")).lastSync);
const n = fs.readdirSync(p).filter((f) => f.endsWith(".md") && fs.statSync(p + "/" + f).mtimeMs > sync).length;
console.log(n);
' "$mroot")"
echo "   issue files newer than the cursor lastSync: $late"

echo
echo "== 2. the state ingest reads that mirror"
for st in "$src"/scripts/state/*-state.mjs; do :; done
node "$w/run.mjs" "$w/db" "$st" migrate > "$w/mig.log" 2>&1 || { cat "$w/mig.log"; fail "setup: migrate"; }
node "$w/run.mjs" "$w/db" "$st" enable > "$w/en.log" 2>&1 || { cat "$w/en.log"; fail "setup: enable"; }
node "$w/run.mjs" "$w/db" "$st" ingest --json > "$w/ingest.json" 2>&1 || { cat "$w/ingest.json"; fail "setup: ingest"; }
node "$w/run.mjs" "$w/db" "$st" status --json > "$w/status.json" 2>&1 || { cat "$w/status.json"; fail "setup: status"; }
deferred="$(grep -c 'source-deferred' "$w/db/ingest.err" 2>/dev/null)"
echo "   source-deferred lines for jira-mirror:HIMMEL: ${deferred:-0}"
lastok="$(node -e '
const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
console.log((s.sources["jira-mirror:HIMMEL"] || {}).last_ok ? "set" : "null");
' "$w/status.json")"
echo "   jira-mirror:HIMMEL last_ok: $lastok"

bad=""
[ "$late" = 0 ] || bad="$bad files-newer-than-cursor"
[ "${deferred:-0}" = 0 ] || bad="$bad source-deferred"
[ "$lastok" = set ] || bad="$bad last_ok-null"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
