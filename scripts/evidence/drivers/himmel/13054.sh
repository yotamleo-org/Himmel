#!/usr/bin/env bash
# verify: feature
# tools: bun
# mutate: scripts/telegram/chief-route.ts:686
# evidence: The round cap follows the estimate size (S 3 full rounds, L 6), the next round is a closure check only, and one open blocker after it takes one HMAC-signed micro-closure while two do not (https://www.rfc-editor.org/rfc/rfc2104).
# not-shown: activation across stations, pin repair and the micro edit itself; the route suite covers them (https://bun.sh/docs/cli/test)
set -u

ROOT="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
[ -f "$ROOT/scripts/telegram/chief-route.ts" ] || { echo "EVIDENCE-SETUP checkout"; exit 2; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ev13054.XXXXXX")" || { echo "EVIDENCE-SETUP scratch"; exit 2; }  # prim-ok: the recorder runs this driver alone, without scripts/lib
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/drive.ts" <<'DRIVE'
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [root, work] = process.argv.slice(2);
const route = join(root, "scripts/telegram/chief-route.ts");
const sealSh = join(root, "scripts/handover/chief-kit/critic-seal.sh");
const env = { ...process.env, HIMMEL_RELEASE_KEY_DIR: join(work, "keys"), HIMMEL_CONSOLE: "1" };
const setup = (step: string): never => { console.log(`EVIDENCE-SETUP ${step}`); process.exit(2); };
const claimFails = (why: string): never => { console.log(`EVIDENCE-CLAIM fails: ${why}`); process.exit(1); };
const run = (cmd: string[]) => {
  const p = Bun.spawnSync(cmd, { env, stdout: "pipe", stderr: "pipe" });
  return { code: p.exitCode, out: p.stdout.toString(), err: p.stderr.toString() };
};
const cli = (...args: string[]) => run(["bun", route, ...args]);
const sha = (path: string) => createHash("sha256").update(readFileSync(path)).digest("hex");
const KEY = "ACME-1";

mkdirSync(join(work, "keys"), { recursive: true });
const { mintKey } = await import(join(root, "scripts/jira/src/release/ledger.ts"));
mintKey(join(work, "keys", "round-ledger.key"));

let active = false;
const design = (name: string, size: string) => {
  const specs = join(work, name, "specs"); const dir = join(specs, "designs"); const plans = join(specs, "plans");
  mkdirSync(dir, { recursive: true }); mkdirSync(plans, { recursive: true });
  const spec = join(dir, `${KEY}-d.md`); const estimate = join(dir, `${KEY}-d.estimate.json`);
  if (cli("round-seed", "--all", specs).code !== 0) setup("seed");
  const inventory = cli("round-key", "--inventory", "--specs", specs);
  if (inventory.code === 0) active = true; else if (active) setup("activate");
  writeFileSync(spec, `---\ntickets: ${KEY}\n---\n# D\n\nplan: ../plans/${KEY}-d.md\nEstimate record: ${KEY}-d.estimate.json\n\n## Invariants\n\nnone\n`);
  writeFileSync(join(plans, `${KEY}-d.md`), "# D plan\n");
  writeFileSync(estimate, JSON.stringify({ range: [size, size] }));
  return { specs, spec, estimate };
};
type Design = ReturnType<typeof design>;
const ledger = (d: Design) => join(d.specs, "ledgers", "spec-rounds", `${KEY}.jsonl`);
const rows = (d: Design): any[] => existsSync(ledger(d)) ? readFileSync(ledger(d), "utf8").split("\n").filter(Boolean).map(l => JSON.parse(l)) : [];
const seal = (d: Design, n: number, findings: string[], closure = false) => {
  const verdict = `${d.spec}.critic-spec-r${n}.md`; const lines = [`critic return r${n}`, ...findings];
  if (closure) {
    const prev = rows(d).filter(r => r.row === "round" && r.round === n - 1).at(-1) ?? setup("closure-input");
    const short = String(prev.return_sha).slice(0, 12);
    lines.push(`CLOSURE-CHECK ${KEY} spec r${n - 1} ${short}`, ...[...prev.findings.map((f: any) => f.id), ...prev.unrated_ids].map((id: string) => `NAMED-FIXED ${id} ${short}`));
  }
  lines.push(`READ-SHA256 ${sha(d.spec)} ${realpathSync(d.spec)}`);
  if (n === 1) lines.push(`READ-SHA256 ${sha(d.estimate)} ${realpathSync(d.estimate)}`);
  lines.push(findings.length ? `SPEC FINDINGS ${findings.length}` : "SPEC CLEAN");
  writeFileSync(verdict, `${lines.join("\n")}\n`);
  return run(["bash", sealSh, verdict, d.spec, sha(d.spec)]);
};
const mustSeal = (d: Design, n: number, findings: string[] = [], closure = false) => { if (seal(d, n, findings, closure).code !== 0) setup(`seal-r${n}`); };
const status = (d: Design) => { const p = cli("round-status", KEY, "--specs", d.specs, "--json"); if (p.code !== 0) setup("status"); return JSON.parse(p.out); };
const blocker = "- **F1** (major) still open";

const small = design("small", "S");
mustSeal(small, 1); mustSeal(small, 2); mustSeal(small, 3, [blocker]);
const fourth = seal(small, 4, []);
const admitted = rows(small).find(r => r.row === "round" && r.round === 4);
if (admitted) {
  if (active) {
    const s = status(small);
    if (s.cap !== 5 || s.epochs[0].cap_reason !== "no-entry" || rows(small)[0].cap_reason !== "no-entry") setup("mutant-shape");
  }
  claimFails(`S round 4 admitted as ${admitted.mode}`);
}
if (!fourth.err.includes(`${KEY} spec round 4 is a closure check of round 3; build its input with closure-pack`)) claimFails("S round 4 refused with another text");
console.log("S rounds 1-3 seal and an unmarked full round 4 is refused as closure only");

const large = design("large", "L");
for (let n = 1; n <= 5; n++) mustSeal(large, n);
mustSeal(large, 6, [blocker]);
if (rows(large).find(r => r.row === "round" && r.round === 6)?.mode !== "full") claimFails("L round 6 is not a full round");
console.log("L round 6 seals as a full round");
if (status(small).cap !== 3 || status(large).cap !== 6) claimFails("status does not show cap 3 for S and 6 for L");
console.log("round-status shows cap 3 for S and 6 for L");

const micro = (d: Design) => cli("round-micro", KEY, "--finding", "spec:F2", "--why", "one gap left", "--chief", "chief-session", "--specs", d.specs);
mustSeal(small, 4, ["- **F2** (major; reopens F1) still open"], true);
if (micro(small).code !== 0) claimFails("one open blocker got no micro-closure");
console.log("one open blocker takes a signed micro-closure");

const two = design("two", "S");
mustSeal(two, 1); mustSeal(two, 2); mustSeal(two, 3, [blocker]);
mustSeal(two, 4, ["- **F2** (major; reopens F1) still open", "- **F3** (major) also open"], true);
const before = readFileSync(ledger(two), "utf8");
const refused = micro(two);
if (refused.code === 0 || !refused.err.includes("the latest returns hold 2 findings, not exactly one") || readFileSync(ledger(two), "utf8") !== before) claimFails("two open blockers were not refused cleanly");
console.log("two open blockers are refused and the ledger is unchanged");
console.log("EVIDENCE-CLAIM holds");
DRIVE

bun "$WORK/drive.ts" "$ROOT" "$WORK"
