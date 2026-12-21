#!/usr/bin/env bash
# evidence: the credit ledger binds a proof allowance to the content of the operator chain it saw, so a rewritten earlier row is refused even when the row count and last id match, and the proof spend booked before a cycle rollover stays charged to the allowance (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/lib/api-credit-state.mjs::if (stored.rows > 0 && chain[stored.rows - 1] !== stored.digest) refuse('chain rewritten');
# not-shown: a live or billed API call, the signed operator chain reader, and the launcher; the driver calls the ledger commands directly with fixture digests (https://github.com/yotamleo-org/Himmel)
# billed-exempt: the ledger commands do no network call and never run claude
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
LEDGER="scripts/lib/api-credit-state.mjs"
[ -f "$LEDGER" ] || fail "$LEDGER is absent at this ref"
command -v node >/dev/null 2>&1 || fail "node is not installed"

w="$(mktemp -d "${TMPDIR:?}/ev-13131.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat > "$w/check.mjs" <<'JS'
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";

const base = process.argv[2];
const sut = resolve("scripts/lib/api-credit-state.mjs");
mkdirSync(join(base, "credit"), { recursive: true });
const cfgPath = join(base, "credit", "config.json");
const ledgerFile = join(base, "credit", "ledger.json");
const cfg = { version: 1, ledger_path: ledgerFile, enforce_budget: false,
  accounts: { A: { organization_id: "org-A", cycle_id: "cycle-A", cap_usd: "100.00" } } };
writeFileSync(cfgPath, JSON.stringify(cfg));
const env = { PATH: process.env.PATH, HOME: base, HIMMEL_API_CREDIT_CONFIG: cfgPath, HIMMEL_API_ACCOUNT: "A",
  HIMMEL_API_CREDIT_SNAPSHOT: join(base, "credit", "no-snapshot.json") };
const run = (...args) => {
  const r = spawnSync(process.execPath, [sut, ...args], { env, encoding: "utf8" });
  try {
    return JSON.parse(r.stdout);
  } catch {
    return { verdict: "no-answer", reason: (r.stderr || r.stdout || "").slice(0, 80) };
  }
};
const ledger = () => JSON.parse(readFileSync(ledgerFile, "utf8"));
const digests = (n, salt = "") => Array.from({ length: n }, (_, i) => createHash("sha256").update(`${salt}${i + 1}`).digest("hex"));
const V = "v1.1.3";
const reserve = (job, usd, rows, last, chain) => run("reserve", "--id", `proof:${V}:ACME-1:${job}`, "--usd", usd, "--proof", `${V}:ACME-1`,
  "--allowance-usd", "1", "--allowance-proofs", "ACME-1", "--allowance-anchor", `${rows}:${last}`, "--allowance-chain", chain.join(","));
const results = [];
const check = (name, ok, detail) => {
  console.log(`${results.length + 1}. ${name}`);
  console.log(`   ${ok ? "ok" : "FAILS"}: ${JSON.stringify(detail).slice(0, 200)}`);
  results.push(ok);
};

const seeded = run("proof-anchor", "--version", V, "--rows", "3", "--last", "O-R1-0003", "--chain", digests(3).join(","));
check("the anchor is seeded at a three row chain with its content digest", seeded.verdict === "PROCEED" && ledger().proof_anchors?.[V]?.digest === digests(3)[2], seeded);

const rewritten = reserve("a", "0.1", 3, "O-R1-0003", digests(3, "forged-"));
check("a rewritten earlier row with the same row count and last id is refused", rewritten.reason === "chain rewritten" && rewritten.verdict !== "PROCEED", rewritten);

const grown = reserve("b", "0.1", 5, "O-R1-0005", [...digests(2), ...digests(5, "forged-").slice(2)]);
check("a rewritten earlier row under a chain that grew past the stored count is refused", grown.reason === "chain rewritten", grown);

const honest = reserve("c", "0.3", 3, "O-R1-0003", digests(3));
check("the unchanged chain proceeds and books against the allowance", honest.verdict === "PROCEED" && honest.allowance?.booked === "0.300000", honest);

const settled = run("settle", "--id", `proof:${V}:ACME-1:c`, "--usd", "0.3", "--completion", "verified");
cfg.accounts.A.cycle_id = "cycle-B";
writeFileSync(cfgPath, JSON.stringify(cfg));
const rolled = run("rollover", "--cycle", "cycle-B");
const status = run("proof-status", "--version", V, "--allowance-usd", "1");
check("after a cycle rollover the settled proof spend is still booked", settled.verdict === "PROCEED" && rolled.rollover === "completed" && status.booked === "0.300000", [settled.verdict, rolled.rollover, status]);

const over = reserve("d", "0.8", 3, "O-R1-0003", digests(3));
check("the next reserve that would pass the allowance is refused without a re-seed", over.verdict === "SKIPPED-ALLOWANCE", over);

process.exit(results.every(Boolean) ? 0 : 1);
JS

node "$w/check.mjs" "$w" || fail "a claim above did not hold"
echo "EVIDENCE-CLAIM holds"
