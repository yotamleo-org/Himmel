#!/usr/bin/env bash
# verify: feature
# mutate: scripts/qa/build-sanitized-snapshot.mjs::if (found.length > 0) fail(
# tools: bun
# evidence: the blackbox check kit builds a 1,200-issue sandbox station that the real config UI server (Bun, https://bun.com/docs/api/http) reads with the exact counts of its truth file, refuses a planted home path and email, refuses a verdict made of prose, replays a model on real code to exit 0, 1 or 2, and scores the recorded run
# not-shown: a snapshot copied from a real station, a real TLC run (https://github.com/tlaplus/tlaplus; a stand-in java answers here), a browser, and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/qa/build-sanitized-snapshot.mjs ] || fail "no snapshot builder at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
command -v node >/dev/null 2>&1 || fail "no node"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13214.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
chmod 700 "$w"

echo "1. build a synthetic station and read it through the real config UI server"
node scripts/qa/build-sanitized-snapshot.mjs --out "$w/snap" >"$w/built.json" || fail "the snapshot was not built"
cat >"$w/check.ts" <<'TS'
import { readFileSync } from "node:fs";
import { join } from "node:path";
const [, , built, repo] = process.argv;
const { env, truth } = JSON.parse(readFileSync(built, "utf8"));
Object.assign(process["env"], env);
const { startServer } = await import(join(repo, "scripts/config-ui/server.ts"));
const token = "e".repeat(64);
const s = startServer({ onIdle: () => {}, port: 0, token, env: Object.assign({ PATH: process["env"].PATH, CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on", GH_CMD: join(built, "..", "no-gh") }, env, { NODE_ENV: "test" }) });
let bad = 0;
const check = (name: string, got: unknown, want: unknown) => {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  console.log(`   ${ok ? "ok  " : "FAIL"} ${name}: page ${JSON.stringify(got)}, truth ${JSON.stringify(want)}`);
  if (!ok) bad++;
};
try {
  const j: any = await (await fetch(`http://127.0.0.1:${s.port}/api/status`, { headers: { "X-Himmel-Token": token } })).json();
  check("sources", [j.sources.jira.state, j.sources.db.state], ["ok", "ok"]);
  check("tickets", j.counts.total + j.counts.dropped, truth.issues.total);
  check("closed tickets", j.counts.done + j.counts.dropped, truth.issues.by_category.Done);
  check("open pull requests", j.counts.openPrs + j.counts.elsewhere.prs + j.loosePrs.length, truth.prs.open);
  check("pull requests without a ticket", j.loosePrs.filter((p: any) => !p.ticket).length, truth.prs.orphan);
  check("holds past their date", j.notes.find((n: any) => n.id === "expired-holds")?.n ?? 0, truth.holds.overdue);
  check("old data flag", j.sources.db.stale, truth.ingest.stale);
} finally { s.stop(); }
process.exit(bad ? 1 : 0);
TS
bun "$w/check.ts" "$w/built.json" "$repo" || fail "the server and the truth file disagree"

echo "2. plant a home path and an email in one issue title"
cat >"$w/leak.mjs" <<'JS'
import { existsSync } from 'node:fs';
import { join } from 'node:path';
const [repo, out] = process.argv.slice(2);
const { writeSnapshot } = await import(join(repo, 'scripts/qa/build-sanitized-snapshot.mjs'));
const { synthesize } = await import(join(repo, 'scripts/qa/qa-world.mjs'));
let bad = 0;
for (const [name, value] of [['home path', ['', 'home', 'someone', 'x'].join('/')], ['email', ['someone', 'example.org'].join('@')]]) {
  const world = synthesize({ now: new Date(), issues: 60 });
  world.issues[0].summary = value;
  let said = 'BUILT';
  try { writeSnapshot(world, out, []); } catch (e) { said = e.message; }
  const ok = said.startsWith('leak scan refused') && !existsSync(out);
  console.log(`   ${ok ? 'ok  ' : 'FAIL'} ${name}: ${ok ? said : 'the snapshot was not refused'}`);
  if (!ok) bad = 1;
}
process.exit(bad);
JS
node "$w/leak.mjs" "$repo" "$w/leaky" || fail "a planted leak was not refused"

echo "3. replay a registered model on real code"
cat >"$w/replay.mjs" <<'JS'
import { spawnSync } from 'node:child_process';
import { join } from 'node:path';
const [repo, w] = process.argv.slice(2);
const { repoWith, station } = await import(join(repo, 'scripts/qa/qa-fixtures.mjs'));
const { blobOf } = await import(join(repo, 'scripts/qa/qa-lib.mjs'));
const good = { 'thing.sh': 'echo good\n', 'test-thing.sh': 'test "$(bash thing.sh)" = good || { echo "FAIL thing is not good"; exit 1; }\n' };
let bad = 0;
const cases = [['a harmless edit', 'echo good # same\n', {}, 0, 'CLEAR-BOUNDED'], ['a broken edit', 'echo bad\n', {}, 1, 'CONFIRMED'],
  ['a model witness the code does not show', 'echo good # same\n', { main: 'breaks', expect: 'witness' }, 2, 'MODEL-ONLY'], ['the model checker dies', 'echo good # same\n', { main: 'dies' }, 2, 'INCONCLUSIVE'],
  ['a broken edit while the model checker dies', 'echo bad\n', { main: 'dies' }, 1, 'CONFIRMED']];
for (const [i, [name, edit, options, exit, verdict]] of cases.entries()) {
  const dir = join(w, `case-${i}`);
  const [base, head] = repoWith(join(dir, 'repo'), [good, { 'thing.sh': edit }]);
  const s = station(dir, { blob: blobOf(join(dir, 'repo'), head, 'thing.sh'), ...options });
  const r = spawnSync(process.execPath, [join(repo, 'scripts/qa/qa-model-replay.mjs'), '--base', base, '--head', head, '--repo', join(dir, 'repo'), '--registry', s.registry, '--bucket', s.bucket, '--out', join(dir, 'out'), '--pr', '7', '--json'], { encoding: 'utf8', env: s.env });
  const got = r.stdout ? JSON.parse(r.stdout) : { verdict: r.stderr.trim() };
  const ok = r.status === exit && got.verdict === verdict;
  console.log(`   ${ok ? 'ok  ' : 'FAIL'} ${name}: ${got.verdict}, exit ${r.status}`);
  if (!ok) { bad = 1; console.log(`        ${got.models?.[0]?.reason ?? ''}`); }
}
process.exit(bad);
JS
node "$w/replay.mjs" "$repo" "$w" || fail "a replay gave the wrong verdict"

echo "4. the verdict contract"
bundle="$w/case-1/out/thing/bundle.json"
node scripts/qa/qa-verdict.mjs "$bundle" || fail "a complete bundle was refused"
node -e 'const fs=require("fs");const b=JSON.parse(fs.readFileSync(process.argv[1]));for(const k of ["repro","control","artifacts","oracle"])delete b[k];b.reason="I read the code and it is wrong";fs.writeFileSync(process.argv[2],JSON.stringify(b))' "$bundle" "$w/prose.json" || fail "the prose bundle was not written"
said="$(node scripts/qa/qa-verdict.mjs "$w/prose.json")"
rc=$?
echo "$said"
[ "$rc" -eq 1 ] && [ "${said%%$'\n'*}" = refused ] || fail "a verdict made of prose was not refused"

echo "5. record the run, rule it and score it"
root="$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1])).root' "$bundle")"
[ -n "$root" ] || fail "the bundle names no root cause"
node scripts/qa/qa-ledger.mjs run --ledger "$w/ledger.jsonl" --bundle "$bundle" --by checker-1 >"$w/recorded.txt" || fail "the run was not recorded"
echo "   ok   the run is recorded"
said="$(node scripts/qa/qa-ledger.mjs ruling --ledger "$w/ledger.jsonl" --root "$root" --disposition confirmed --caught-by none --by checker-1 --note "I agree with myself" 2>&1)"
rc=$?
echo "   exit $rc, $said"
[ "$rc" -eq 2 ] && [ "$said" = "qa-ledger.mjs: a checker cannot rule on its own finding" ] || fail "a checker ruled on its own finding"
node scripts/qa/qa-ledger.mjs ruling --ledger "$w/ledger.jsonl" --root "$root" --disposition confirmed --caught-by none --by chief-1 --note "reran the command, same failure" || fail "the ruling was not recorded"
node scripts/qa/qa-scorecard.mjs --ledger "$w/ledger.jsonl" >"$w/score.txt" || fail "the scorecard did not finish"
grep -q '^latency  *p50 [0-9.]* s, p95 [0-9.]* s$' "$w/score.txt" || fail "the scorecard shows no latency"
grep -v '^latency' "$w/score.txt"
grep -q '^precision  *100% (1 of 1' "$w/score.txt" || fail "the scorecard does not count the confirmed bug"

echo "EVIDENCE-CLAIM holds"
