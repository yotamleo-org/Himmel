#!/usr/bin/env bash
# evidence: the operator allowance verb writes a signed row from a clean terminal and is refused under a Claude Code ancestor (a marked grandparent, or a claude argv[0] one), and the reader fails closed on a row that does not verify
# mutate: scripts/jira/src/release/allowance.ts:36
# tools: bun
# not-shown: the launcher check and the ledger booking, which are later slices of this ticket, and macOS, where the verb is refused outright (https://github.com/yotamleo-org/Himmel)
# billed-exempt: the cmdline fixtures only name a claude argv[0] for the refusal check; no claude is ever run
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

AL="scripts/jira/src/release/allowance.ts"
if [ ! -f "$AL" ]; then
    echo "1. $AL"
    echo "   absent on this side: the allowance verb and its reader are new in this change"
    fail "$AL is absent, so there is no allowance record to write or read"
fi

w="$(mktemp -d "${TMPDIR:?}/ev-10603.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'chmod -R u+w "$w" 2>/dev/null; rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.ts" <<'TS'
import { appendFileSync, mkdirSync, symlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const base = process.argv[2];
const { env } = process;
env["HIMMEL_RELEASE_STATE_DIR"] = join(base, "release");
env["HIMMEL_RELEASE_KEY_DIR"] = join(base, "keys");
env["HIMMEL_ADMISSIONS_LEDGER"] = join(base, "admissions.jsonl");
const mod = (p: string) => import(pathToFileURL(resolve(`scripts/jira/src/release/${p}`)).href);
const { declare } = await mod("engine.ts");
const { allowance, readAllowance } = await mod("allowance.ts");
const { loadKey, readChain } = await mod("ledger.ts");

let n = 0;
function tree(over: Record<number, { vars?: Record<string, string>; cmdline?: string[] }> = {}) {
  const proc = join(base, `proc${n++}`);
  const uid = process.getuid?.() ?? 0;
  const chain: Array<[number, number, number]> = [[300, 200, uid], [200, 100, uid], [100, 1, uid], [1, 0, 0]];
  for (const [pid, ppid, u] of chain) {
    mkdirSync(join(proc, String(pid)), { recursive: true });
    writeFileSync(join(proc, String(pid), "status"), `Name:\tx\nPid:\t${pid}\nPPid:\t${ppid}\nUid:\t${u}\t${u}\t${u}\t${u}\nNSpid:\t${pid}\n`);
    if (pid !== 1) writeFileSync(join(proc, String(pid), "environ"), Object.entries({ PATH: "/usr/bin", ...(over[pid]?.vars ?? {}) }).map(([k, v]) => `${k}=${v}\0`).join(""));
    writeFileSync(join(proc, String(pid), "cmdline"), (over[pid]?.cmdline ?? ["bash", "-l"]).map((a) => `${a}\0`).join(""));
  }
  mkdirSync(join(proc, "300", "ns"), { recursive: true });
  symlinkSync("pid:[4026531836]", join(proc, "300", "ns", "pid"));
  symlinkSync("user:[4026531837]", join(proc, "300", "ns", "user"));
  symlinkSync("300", join(proc, "self"));
  writeFileSync(join(proc, "host-ns"), "pid:[4026531836] user:[4026531837]\n");
  return { procRoot: proc, hostNsPath: join(proc, "host-ns") };
}

let tick = 0;
const ctx = (over: object = {}) => ({
  release: "R1", dir: join(base, "release", "R1"), keyPath: join(base, "keys", "R1.key"), env: {}, jira: {},
  now: () => new Date(Date.parse("2026-11-26T10:00:00.000Z") + (tick += 1000)), mirrorRoot: null, ...over,
});
const rowsOf = () => readChain(join(ctx().dir, "operator.jsonl"), loadKey(ctx().keyPath)).verified.filter((r: { kind: string }) => r.kind === "allowance");
const input = { version: "v1.1.3", usd: "60", proofs: ["ACME-1"], decision: "1394", words: "sixty dollars for the judge A/B" };
const refusal = (c: object): string => {
  try {
    allowance(c, input);
    return "";
  } catch (e) {
    return (e as Error).message;
  }
};
const results: boolean[] = [];
const check = (name: string, ok: boolean, got: unknown) => { results.push(ok); console.log(ok ? `ok   ${name}` : `FAIL ${name}: ${JSON.stringify(got).slice(0, 90)}`); };

declare({ ...ctx(), ...tree() }, { project: "HIMMEL", versions: ["v1.1.3", "v1.1.4"], decision: "106", verbatim: "R = v1.1.3 + v1.1.4", mode: "observe" });

const marked = refusal({ ...ctx(), ...tree({ 100: { vars: { CLAUDECODE: "1" } } }) });
check("a Claude Code grandparent is refused and no row is written", /an agent session cannot set a spend allowance/.test(marked) && rowsOf().length === 0, [marked.slice(0, 70), rowsOf().length]);

const argv = refusal({ ...ctx(), ...tree({ 200: { cmdline: ["claude", "--print"] } }) });
check("a claude argv[0] ancestor with no marker is refused and no row is written", /an agent session cannot set a spend allowance/.test(argv) && rowsOf().length === 0, [argv.slice(0, 70), rowsOf().length]);

const clean = refusal({ ...ctx(), ...tree() });
const read = readAllowance("v1.1.3");
check("a clean terminal writes one signed row, and the reader returns it valid", clean === "" && rowsOf().length === 1 && read.state === "valid" && read.usd === "60.000000", [clean, read.state, read.usd, read.proofs]);

const head = readChain(join(ctx().dir, "operator.jsonl"), loadKey(ctx().keyPath)).head;
appendFileSync(join(ctx().dir, "operator.jsonl"), `${JSON.stringify({ id: "O-R1-9999", kind: "allowance", ts: "2026-11-27T00:00:00.000Z", decision: "1", version: "v1.1.3", usd: "999.000000", proofs: ["ACME-1"], prev: head, mac: "0".repeat(64) })}\n`);
const forged = readAllowance("v1.1.3");
check("a row that does not verify makes the reader unreadable, not valid", forged.state === "unreadable", forged.state);

process.exit(results.every(Boolean) ? 0 : 1);
TS

bun "$w/check.ts" "$w" || fail "the allowance verb or its reader does not hold the operator-only record"
echo "EVIDENCE-CLAIM holds"
exit 0
