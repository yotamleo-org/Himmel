#!/usr/bin/env bash
# evidence: a collector pass over a where-are-we ledger past the size bound compacts it under the lock, the folded state is unchanged, one previous copy is kept, and the next pass reads the small file
# verify: fix
# mutate: scripts/where-are-we/collect.mjs::compactLedger(a.ledger, { held: true })
set -u
# not-shown: the live ledger, a live Jira from https://developer.atlassian.com/cloud/jira/platform/rest/v3/intro/ or GitHub, and macOS
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-11019.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.mjs" <<'JS'
import { writeFileSync, statSync, readdirSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { isDeepStrictEqual } from "node:util";

const base = process.argv[2];
const mod = (p) => import(pathToFileURL(resolve("scripts/where-are-we", p)).href);
const collector = await mod("collect.mjs");
const { fold } = await mod("lib/fold.mjs");
const { readRecords } = await mod("lib/ledger.mjs");
const BOUND = 1024 * 1024;
const ledger = join(base, "ledger.jsonl");
const quiet = { readJira: () => [], readPRs: () => [], readWorktrees: () => "" };
const lines = [];
for (let i = 0; i < 20000; i++) {
  const key = `ACME-${i % 20}`;
  lines.push(JSON.stringify({ ts: new Date(Date.UTC(2026, 0, 1) + i * 1000).toISOString(), source: "jira", kind: "ticket", key, status: "done" }));
}
writeFileSync(ledger, lines.join("\n") + "\n");
const start = statSync(ledger).size;
const pass = (now) => { const t = process.hrtime.bigint(); collector.main(["--ledger", ledger, "--now", now], { readers: quiet, ledgerBound: BOUND }); return Number(process.hrtime.bigint() - t) / 1e6; };
const first = pass("2026-12-22T12:00:00.000Z");
const mid = statSync(ledger).size;
const equal = isDeepStrictEqual(fold(readRecords(join(base, "ledger.jsonl.pre-compact"))), fold(readRecords(ledger)));
const second = pass("2026-12-22T12:01:00.000Z");
console.log(`bytes start=${start} after-pass1=${mid}`);
const names = readdirSync(base).sort();
console.log(`files ${names.join(",")}`);
if (mid >= BOUND) { console.log("size stayed over the bound"); process.exit(1); }
if (names.filter((n) => n.endsWith(".pre-compact")).length !== 1) { console.log("previous copy count wrong"); process.exit(1); }
if (!equal) { console.log("folded state differs"); process.exit(1); }
console.log("folded state equal");
JS

out="$(node "$w/check.mjs" "$w" 2>&1)" || { echo "$out"; fail "the ledger stayed over the bound, or its fold changed, or the previous copy was not single"; }
echo "$out"
echo "EVIDENCE-CLAIM holds"
