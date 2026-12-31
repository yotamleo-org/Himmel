#!/usr/bin/env bash
# evidence: on ledgers of 20,000 to 40,000 requests and rulings, the three steps that took most of a release state read each need under 1.5 seconds of computing, name the right rows, and one added void ruling changes the answer at once.
# verify: fix
# mutate: scripts/jira/src/release/request-queue.ts::.filter((q) => stranded(q, phases));
# not-shown: the station's real ledger, which is private; there one full read went from 27.1 to 3.8 seconds of computing with the same output, byte for byte (https://nodejs.org/api/process.html#processcpuusagepreviousvalue)
# billed-exempt: hermetic evidence driver; runs the real release code under node type stripping on generated rows, no model call and no network
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup_error "no checkout"
root="$(pwd -P)"
base="$(mktemp -d "$HOME/ev13439.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT

cat > "$base/hooks.mjs" <<'EOF'
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
export async function resolve(specifier, context, next) {
  if (specifier.startsWith('.') && specifier.endsWith('.js') && context.parentURL && !existsSync(fileURLToPath(new URL(specifier, context.parentURL)))) {
    return next(specifier.replace(/\.js$/, '.ts'), context);
  }
  return next(specifier, context);
}
EOF
printf "import { register } from 'node:module';\nregister(new URL('./hooks.mjs', import.meta.url).href);\n" > "$base/register.mjs"

cat > "$base/run.mjs" <<'EOF'
const from = (name) => import(`${process.env.EV_ROOT}/scripts/jira/src/release/${name}.ts`);
const { voidedRequests } = await from('request-queue');
const { decisionStatus } = await from('decision-drift');
const { reduce } = await from('reducer');

const N = 20_000, V = 'v1.0.0', ts = '2026-12-01T00:00:00.000Z';
const op = { kind: 'add', from_v: null, to_v: V };
const chain = (rows) => ({ rows, verified: rows, bad: [], badKeys: new Set(), unparseable: false, head: '' });
const ids = [...Array(N).keys()], twice = [...Array(2 * N).keys()];
const ruling = (i, phase) => ({ id: `R-${i}`, epoch: 1, req: `Q-${i}`, ts, verb: 'add', key: `X-${i}`, op, outcome: 'approved', class: 'bug', sector: '', ground: '', reason: '', supersedes: [], authority: { kind: 'rm', ref: null }, phase });
const ledger = (decisions, extra, rows = ids) => ({
  decl: { project: 'X', release: V, versions: [V], current: V, mode: 'live', decision: 'd', ts }, baselines: [], base_history: [],
  rulings: chain([...rows.map((i) => ruling(i, 'receipted')), ...extra]),
  operator: chain(ids.slice(0, decisions).map((i) => ({ id: `O-${i}`, kind: 'decision', ts, decision: null, keys: [`X-${i}`], op: 'add', from_v: null, to_v: V }))),
  events: chain([]),
  requests: chain(rows.map((i) => ({ req: `Q-${i}`, ts, from: 'x', verb: 'add', key: `X-${i}`, from_v: null, to_v: V, why: '', evidence: null, state: `ruled:R-${i}` }))),
});
const step = (name, fn, read) => {
  const t0 = process.cpuUsage();
  const out = fn();
  const { user, system } = process.cpuUsage(t0);
  const ms = Math.round((user + system) / 1000);
  console.log(`${name}: ${read(out)}; ${ms < 1500 ? 'quick' : 'SLOW'}`);
};
const same = ledger(0, [], twice), changed = ledger(0, [ruling(7, 'void')], twice), owed = ledger(1_500, []);
step('void, unchanged', () => voidedRequests(same), (r) => `[${r.map((q) => q.req)}]`);
step('void, one row added', () => voidedRequests(changed), (r) => `[${r.map((q) => q.req)}]`);
step('owed placements', () => decisionStatus(owed, () => [], () => null), (r) => `${r.length} rows, all with their own request and ruling: ${r.every((x) => x.last_request?.id === x.key.replace('X', 'Q') && x.ruling?.id === x.key.replace('X', 'R'))}`);
const admissions = ids.map((i) => ({ ts, version: V, key: `X-${i}`, kind: 'filed', actor: 'x' }));
step('ticket records', () => reduce({ ...ledger(0, []), issues: new Map(), mirrorSync: ts, admissions }).records, (r) => `${r.length} rows, all with their own ruling: ${r.every((x) => x.placement === 'in' && x.ruling === x.key.replace('X', 'R') && x.bookkeeping === 'admission:filed')}`);
EOF

echo "1. the real release code on a generated ledger"
out="$(EV_ROOT="$root" NODE_NO_WARNINGS=1 node --import "$base/register.mjs" "$base/run.mjs" 2>&1)"
rc=$?
grep -E '^(void|owed|ticket|[A-Za-z]*Error:)' <<<"$out" | cut -c1-240
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the release code did not run to the end"

has() { grep -qF -- "$1" <<<"$out"; }
has 'void, unchanged: []; quick' || fail "the void requests of an unchanged ledger are wrong or slow"
has 'void, one row added: [Q-7]; quick' || fail "one added void ruling does not change the answer, or the search is slow"
has 'owed placements: 1500 rows, all with their own request and ruling: true; quick' || fail "the owed placements are wrong or slow"
has 'ticket records: 20000 rows, all with their own ruling: true; quick' || fail "the ticket records are wrong or slow"
echo "EVIDENCE-CLAIM holds"
