#!/usr/bin/env bash
# evidence: when a second release write starts while a slow first one holds the lock past the time limit, both rows stand with numbers of their own and the log's chain verifies; the lock of a writer that died is taken over; a forked last row is taken out and the log verifies again (https://github.com/yotamleo-org/Himmel).
# verify: fix
# tools: bun
# mutate: scripts/jira/src/release/ledger.ts::if (holder) return hasEnded(holder);
# not-shown: the real log of a release, the check that the operator runs the repair (a made-up process list stands in), the command line of the fork repair, and the built copy of the tool (https://github.com/yotamleo-org/Himmel/tree/main/scripts/jira/src/release), each with rows in its own test file or none.
set -u

cd "${EVIDENCE_REPO:-.}" || exit 2
w="$(mktemp -d "${HOME:?}/ev-14163.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export LEDGER="$PWD/scripts/jira/src/release/ledger.ts" DIR="$w"
cat >"$w/writer.ts" <<'EOF'
import { writeFileSync } from "node:fs";
const { appendChain, loadKey, readChain, withLock } = await import(process.env.LEDGER);
const [name, hold] = process.argv.slice(2);
const dir = process.env.DIR;
const log = `${dir}/requests.jsonl`;
withLock(dir, () => {
  const key = loadKey(`${dir}/k.key`);
  const n = readChain(log, key).rows.length + 1;
  writeFileSync(`${dir}/${name}.in`, "");
  if (hold === "die") process.kill(process.pid, "SIGKILL");
  Bun.sleepSync(Number(hold));
  appendChain(log, key, { req: `Q-${n}`, from: name });
}, 20000, 300);
EOF
cat >"$w/check.ts" <<'EOF'
import { readFileSync } from "node:fs";
const { loadKey, readChain } = await import(process.env.LEDGER);
const dir = process.env.DIR;
const chain = readChain(`${dir}/requests.jsonl`, loadKey(`${dir}/k.key`));
const seen = new Set();
for (const l of readFileSync(`${dir}/requests.jsonl`, "utf8").trim().split("\n")) {
  const { req, from } = JSON.parse(l);
  console.log(`row ${req} by ${from}`);
  seen.add(req);
}
console.log(chain.bad.length ? "the chain is broken" : "the chain verifies");
console.log(`${seen.size} different numbers`);
process.exit(chain.bad.length || seen.size !== 3 ? 1 : 0);
EOF
cat >"$w/fork.ts" <<'EOF'
import { appendFileSync, mkdirSync, readFileSync, symlinkSync, writeFileSync } from "node:fs";
const { chainLine, loadKey, readChain } = await import(process.env.LEDGER);
const { repairFork } = await import(process.env.LEDGER.replace("ledger.ts", "fork-repair.ts"));
const dir = process.env.DIR;
const log = `${dir}/requests.jsonl`;
const key = loadKey(`${dir}/k.key`);
const last = JSON.parse(readFileSync(log, "utf8").trim().split("\n").at(-1));
appendFileSync(log, `${chainLine(last.prev, key, { req: "Q-9", from: "fork" })}\n`);
console.log(readChain(log, key).bad.length ? "a forked row breaks the chain" : "the fork is not seen");
const proc = `${dir}/proc`;
const uid = process.getuid?.() ?? 0;
for (const [pid, ppid, u] of [[300, 200, uid], [200, 100, uid], [100, 1, uid], [1, 0, 0]]) {
  mkdirSync(`${proc}/${pid}`, { recursive: true });
  writeFileSync(`${proc}/${pid}/status`, `Name:\tx\nPid:\t${pid}\nPPid:\t${ppid}\nUid:\t${u}\t${u}\t${u}\t${u}\nNSpid:\t${pid}\n`);
  if (pid !== 1) writeFileSync(`${proc}/${pid}/environ`, "PATH=/usr/bin\0");
  writeFileSync(`${proc}/${pid}/cmdline`, "bash\0-l\0");
}
mkdirSync(`${proc}/300/ns`);
symlinkSync("pid:[4026531836]", `${proc}/300/ns/pid`);
symlinkSync("user:[4026531837]", `${proc}/300/ns/user`);
symlinkSync("300", `${proc}/self`);
writeFileSync(`${proc}/host-ns`, "pid:[4026531836] user:[4026531837]\n");
const ctx = { dir, keyPath: `${dir}/k.key`, env: {}, now: () => new Date(), procRoot: proc, hostNsPath: `${proc}/host-ns` };
repairFork(ctx, { log: "requests", apply: true });
const { bad, rows } = readChain(log, key);
console.log(`after the repair: ${rows.length} rows, ${bad.length} faults`);
process.exit(bad.length || rows.length !== 3 ? 1 : 0);
EOF
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

bun -e 'const m = await import(process.env.LEDGER); m.mintKey(process.env.DIR + "/k.key")' || exit 2
{ bun "$w/writer.ts" dead die || true; } >/dev/null 2>&1
[ -f "$w/.lock" ] || fail "the writer that died left no lock"
sleep 0.4
bun "$w/writer.ts" first 0 2>/dev/null || fail "the lock of a writer that died is not taken over"
bun "$w/writer.ts" slow 2000 2>/dev/null &
slow=$!
i=0
until [ -f "$w/slow.in" ]; do
    i=$((i + 1))
    [ "$i" -lt 100 ] || fail "the slow writer never got the lock"
    sleep 0.1
done
sleep 0.4
bun "$w/writer.ts" second 0 2>/dev/null || fail "the second writer wrote nothing"
wait "$slow" || fail "the slow writer wrote nothing"
bun "$w/check.ts" || fail "two writes at once broke the chain or share a number"
bun "$w/fork.ts" 2>/dev/null || fail "the forked row is not taken out"
echo "EVIDENCE-CLAIM holds"
