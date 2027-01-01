#!/usr/bin/env bash
# evidence: the allowance verb refuses before it signs a row when a sibling release cannot be read, two processes writing one version through two releases at one row below the limit write one row and not two, and a write below the limit beside a readable sibling still succeeds (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/jira/src/release/allowance.ts::if (held.state === 'unreadable') throw new Error(
# tools: bun
# not-shown: the real limit of 2000 rows (the driver passes a limit of 2), the commander wiring of the verb, and two stations writing one synced release root (https://github.com/yotamleo-org/Himmel)
# billed-exempt: runs the local allowance verb over a scratch release root; no model call and no network
set -u
export HIMMEL_SECRETS_KEYRING=off
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/jira/src/release/allowance.ts ] || fail "allowance.ts is absent at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13141.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/setup.ts" <<'TS'
import { mkdirSync, symlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const mod = (p: string) => import(pathToFileURL(resolve(`scripts/jira/src/release/${p}`)).href);
export const { declare } = await mod("engine.ts");
export const { allowance, readAllowance } = await mod("allowance.ts");
export const V = "v1.1.3";
export const input = (usd: string) => ({ version: V, usd, proofs: ["ACME-1"], decision: "1394", words: "the operator's words" });

export function useBase(base: string) {
  const { env } = process;
  env["HIMMEL_RELEASE_STATE_DIR"] = join(base, "release");
  env["HIMMEL_RELEASE_KEY_DIR"] = join(base, "keys");
  env["HIMMEL_ADMISSIONS_LEDGER"] = join(base, "admissions.jsonl");
  env["HIMMEL_API_CREDIT_CONFIG"] = join(base, "credit", "config.json");
  env["HIMMEL_API_CREDIT_SNAPSHOT"] = join(base, "credit", "no-snapshot.json");
  env["HIMMEL_API_ACCOUNT"] = "A";
  delete env["CLAUDECODE"];
}

export function cleanTree(base: string) {
  const proc = join(base, "proc");
  const uid = process.getuid?.() ?? 0;
  const chain: Array<[number, number, number]> = [[300, 200, uid], [200, 100, uid], [100, 1, uid], [1, 0, 0]];
  for (const [pid, ppid, u] of chain) {
    const d = join(proc, String(pid));
    mkdirSync(d, { recursive: true });
    writeFileSync(join(d, "status"), `Name:\tx\nPid:\t${pid}\nPPid:\t${ppid}\nUid:\t${u}\t${u}\t${u}\t${u}\nNSpid:\t${pid}\n`);
    if (pid !== 1) writeFileSync(join(d, "environ"), "PATH=/usr/bin\0");
    writeFileSync(join(d, "cmdline"), "bash\0-l\0");
  }
  mkdirSync(join(proc, "300", "ns"));
  symlinkSync("pid:[4026531836]", join(proc, "300", "ns", "pid"));
  symlinkSync("user:[4026531837]", join(proc, "300", "ns", "user"));
  symlinkSync("300", join(proc, "self"));
  writeFileSync(join(proc, "host-ns"), "pid:[4026531836] user:[4026531837]\n");
}

export const ctx = (base: string, release: string, now: () => Date) => ({
  release, dir: join(base, "release", release), keyPath: join(base, "keys", `${release}.key`), env: {}, jira: {}, mirrorRoot: null, now,
  procRoot: join(base, "proc"), hostNsPath: join(base, "proc", "host-ns"),
});

export function put(c: object, usd: string, maxRows: number): string {
  try {
    allowance(c, input(usd), { platform: "linux", maxRows });
    return "written";
  } catch (e) {
    return (e as Error).message;
  }
}
TS

cat > "$w/rival.ts" <<'TS'
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { ctx, put, useBase } from "./setup.ts";

const [base, at] = process.argv.slice(2);
useBase(base);
writeFileSync(join(base, "ready"), "");
writeFileSync(join(base, "done"), put(ctx(base, "R2", () => new Date(at)), "20", 2));
TS

cat > "$w/check.ts" <<'TS'
import { spawn } from "node:child_process";
import { once } from "node:events";
import { appendFileSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { cleanTree, ctx, declare, put, readAllowance, useBase, V } from "./setup.ts";

const w = process.argv[2];
let tick = 0;
const now = () => new Date(Date.parse("2026-11-26T10:00:00.000Z") + (tick += 1000));
const fresh = (name: string) => {
  const base = join(w, name);
  mkdirSync(join(base, "credit"), { recursive: true });
  writeFileSync(join(base, "credit", "config.json"), JSON.stringify({
    version: 1, ledger_path: join(base, "credit", "ledger.json"), accounts: { A: { organization_id: "org-A", cycle_id: "cycle-A", cap_usd: "100.00" } },
  }));
  useBase(base);
  cleanTree(base);
  for (const r of ["R1", "R2"]) declare(ctx(base, r, now), { project: "HIMMEL", versions: [V], decision: "106", verbatim: "R = v1.1.3", mode: "observe" });
  return base;
};
const signed = (base: string, release: string) => readFileSync(join(base, "release", release, "operator.jsonl"), "utf8").split("\n").filter((l) => l.includes('"kind":"allowance"')).length;
const until = (path: string, ms: number) => {
  for (const end = Date.now() + ms; !existsSync(path) && Date.now() < end;) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);
};
const results: boolean[] = [];
const check = (name: string, ok: boolean, got: unknown) => {
  results.push(ok);
  console.log(`${results.length}. ${name}`);
  console.log(`   ${ok ? "ok" : "FAILS"}: ${JSON.stringify(got).slice(0, 150)}`);
};

const control = fresh("control");
const first = put(ctx(control, "R2", now), "10", 2);
const second = put(ctx(control, "R1", now), "20", 2);
const read = readAllowance(V);
check("a write below the limit beside a readable sibling succeeds", first === "written" && second === "written" && read.state === "valid" && read.anchor.rows === 2, [first, second, read.state]);

const full = put(ctx(control, "R1", now), "30", 2);
check("a write at the limit is refused, counting the sibling's row", /already has 2 allowance rows/.test(full) && signed(control, "R1") === 1, signed(control, "R1"));

const lost = fresh("lost");
rmSync(join(lost, "keys", "R2.key"));
const noKey = put(ctx(lost, "R1", now), "20", 2);
check("a sibling whose signing file is gone is named in the refusal before a row is signed", /cannot be counted \(release R2: its key does not load/.test(noKey) && signed(lost, "R1") === 0, { rows_signed: signed(lost, "R1") });

const broken = fresh("broken");
appendFileSync(join(broken, "release", "R2", "operator.jsonl"), '{"id":"O-R2-9999"}\n');
const badChain = put(ctx(broken, "R1", now), "20", 2);
check("a sibling whose chain does not verify is named in the refusal before a row is signed", /cannot be counted \(release R2: operator\.jsonl does not verify/.test(badChain) && signed(broken, "R1") === 0, { rows_signed: signed(broken, "R1") });

const race = fresh("race");
put(ctx(race, "R1", now), "10", 2);
let closed: Promise<unknown> | undefined;
const rivalBetweenCountAndAppend = () => {
  closed = once(spawn(process.execPath, [join(w, "rival.ts"), race, now().toISOString()], { stdio: "ignore" }), "close");
  until(join(race, "ready"), 20_000);
  until(join(race, "done"), 1_500);
  return now();
};
const winner = put(ctx(race, "R1", rivalBetweenCountAndAppend), "20", 2);
await closed;
const rival = existsSync(join(race, "done")) ? readFileSync(join(race, "done"), "utf8") : "no answer";
const total = signed(race, "R1") + signed(race, "R2");
check("a rival process that starts between the count and the append is refused, and the version holds 2 rows", winner === "written" && /already has 2 allowance rows/.test(rival) && total === 2, { total, winner, rival });

process.exit(results.every(Boolean) ? 0 : 1);
TS

bun "$w/check.ts" "$w" || fail "a claim above did not hold"
echo "EVIDENCE-CLAIM holds"
exit 0
