#!/usr/bin/env bash
# evidence: the cgroup warden caps no worker while observing, caps a builder and protects a chief when enforcing, reset puts them back, and print refuses the enforce step before its gate.
# not-shown: live systemd units, a real out-of-memory kill, the running T3 fleet endpoint and the VM rehearsal
# tools: bun
set -u

cli="$PWD/scripts/himmelctl/bin.js"
warden="$PWD/scripts/station-ops/cgroup-warden.ts"
[ -f "$cli" ] || { echo "setup: no himmelctl"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-12722.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w" HIMMEL_CGROUP_STATE_DIR="$w/state" HIMMEL_CGROUP_SAMPLES="$w/samples.jsonl" HIMMEL_CGROUP_EVENTS_LEDGER="$w/events.jsonl" HIMMEL_CGROUP_PROC="$w/proc"
bad=""

if [ ! -f "$warden" ]; then
    echo "== cgroup reset"
    node "$cli" cgroup reset >"$w/out" 2>&1
    echo "   exit $?"
    echo "   the warden is absent"
    echo "EVIDENCE-CLAIM fails: no-warden"
    exit 1
fi

cat >"$w/warden.ts" <<'TS'
import { mkdirSync, readFileSync, unlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [warden, w] = process.argv.slice(2);
const { tick } = await import(warden);
const state = join(w, "state");
const slice = join(w, "cg", "app.slice", "app-t3code.slice", "app-t3code-agents.slice", "app-t3code-agents-aa.slice");
const units: Record<string, number> = { "t3code-claude-c1.scope": 11, "t3code-claude-b1.scope": 21, "t3code-claude-o1.scope": 31 };
mkdirSync(join(state, "cp"), { recursive: true });
mkdirSync(slice, { recursive: true });
writeFileSync(join(slice, "memory.low"), "0\n");
for (const [unit, pid] of Object.entries(units)) {
  const dir = join(slice, unit);
  mkdirSync(dir, { recursive: true });
  for (const [f, v] of [["memory.current", 1024], ["memory.swap.current", 0], ["memory.max", "max"], ["memory.low", 0], ["cgroup.procs", pid]] as const) writeFileSync(join(dir, f), `${v}\n`);
}
for (const [pid, member] of [[21, "t3code-claude-b1.scope"], [11, "t3code-claude-c1.scope"]] as const) {
  mkdirSync(join(w, "proc", String(pid)), { recursive: true });
  writeFileSync(join(w, "proc", String(pid), "cgroup"), `0::/app.slice/${member}\n`);
}
const fleet = {
  t3Tree: { nodes: [{ threadId: "c", parent: null, role: "chief" }, { threadId: "b", parent: "c", role: "builder" }, { threadId: "o", parent: null, role: "builder" }] },
  t3Threads: [{ threadId: "c", pids: [11] }, { threadId: "b", pids: [21] }, { threadId: "o", pids: [31] }],
};
let calls: string[] = [];
const o = {
  env: { HOME: w, HIMMEL_CGROUP_STATE_DIR: state, HIMMEL_CGROUP_EVENTS_LEDGER: join(w, "events.jsonl"), CP_STATE_DIR: join(state, "cp") },
  cgroupRoot: join(w, "cg"),
  fleet: async () => fleet,
  systemctl: (args: string[]) => (calls.push(args.slice(args.indexOf("--runtime") + 1).join(" ")), true),
  setOomAdj: (pid: number, value: string) => calls.push(`oom_score_adj ${pid} ${value}`),
  journal: () => [],
};
const flag = join(state, "cgroup-warden.observe");
for (const mode of ["observe", "enforce"]) {
  if (mode === "observe") writeFileSync(flag, "");
  else unlinkSync(flag);
  calls = [];
  await tick(o);
  console.log(`== ${mode} pass`);
  for (const c of calls) console.log(`   ${c}`);
  writeFileSync(join(w, `${mode}.calls`), calls.join("\n"));
}
console.log(`   classes: ${JSON.stringify(JSON.parse(readFileSync(join(state, "cgroup-warden", "classes.json"), "utf8")))}`);
TS
human() { sed -e 's/3221225472/3G/g' -e 's/6442450944/6G/g' -e 's/8589934592/8G/g' -e 's/2147483648/2G/g' -e 's/\([A-Za-z]\)=/\1 /g'; }
bun "$w/warden.ts" "$warden" "$w" >"$w/warden.out" 2>&1 || bad="$bad warden-failed"
human <"$w/warden.out"

grep -q "MemoryMax=" "$w/observe.calls" && bad="$bad observe-capped"
grep -q "c1.scope MemoryLow=3221225472" "$w/observe.calls" || bad="$bad observe-no-chief-protection"
grep -q "b1.scope MemoryHigh=6442450944 MemoryMax=8589934592" "$w/enforce.calls" || bad="$bad enforce-no-builder-cap"
grep -q "o1.scope" "$w/enforce.calls" && bad="$bad operator-thread-touched"

echo "== cgroup reset"
mkdir -p "$w/bin"
cat >"$w/bin/systemctl" <<'SH'
#!/usr/bin/env bash
[ "$2" != set-property ] || printf '%s\n' "${*:4}" >>"$HOME/reset.calls"
SH
chmod +x "$w/bin/systemctl"
PATH="$w/bin:$PATH" node "$cli" cgroup reset >"$w/out" 2>&1 || bad="$bad reset-failed"
sed 's/^/   /' "$w/reset.calls" 2>/dev/null | human
grep -q "b1.scope MemoryHigh=infinity MemoryMax=infinity MemorySwapMax=infinity MemoryLow=0 CPUWeight=100" "$w/reset.calls" 2>/dev/null || bad="$bad reset-no-defaults"
echo "   builder oom_score_adj after reset: $(cat "$w/proc/21/oom_score_adj" 2>/dev/null)"
[ "$(cat "$w/proc/21/oom_score_adj" 2>/dev/null)" = 300 ] || bad="$bad reset-oom-adj"

echo "== print --stage 1b --step OP-3e with no observe history"
node "$cli" cgroup plan --stage 1b --profile station >"$w/plan" 2>&1 || bad="$bad no-plan"
sha="$(sed -n 's/.*"shape_sha": "\([0-9a-f]*\)".*/\1/p' "$w/plan")"
node "$cli" cgroup record --stage 1b --vm fixture --shape-sha "$sha" --systemd-version 255 --forward-ok true --rollback-ok true >"$w/out" 2>&1 || bad="$bad no-rehearsal-record"
node "$cli" cgroup print --stage 1b --step OP-3e >"$w/out" 2>&1
rc=$?
echo "   exit $rc"
head -n 1 "$w/out" | cut -c1-32
{ [ "$rc" = 1 ] && grep -q "^REFUSED: gate --stage 1c" "$w/out"; } || bad="$bad enforce-not-refused"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
