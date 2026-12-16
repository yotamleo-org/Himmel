#!/usr/bin/env bash
# evidence: a suite run through quiet-run.sh enters the batch scope on an armed host, the runner test fixture keeps synthetic rows out of the caller's cgroup ledger, and the worker and cronie caps are raised; the warden gives an Antigravity ACP chief its memory floor, caps a lone Codex builder and leaves a shared Codex process uncapped.
# not-shown: the live systemd units, a real scope or out-of-memory kill, the live ledger, the VM rehearsal and the live T3 host with its real ACP and Codex processes
# tools: bun
set -u

repo="$PWD"
[ -f "$repo/scripts/quiet-run.sh" ] || { echo "setup: no quiet-run.sh"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "setup: no git"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-12722.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

echo "== quiet-run.sh suite on an armed host (cgroup-run.sh stubbed)"
t="$w/tree"
mkdir -p "$t/lib" "$t/ci" "$w/home"
git -C "$t" init -q || { echo "setup: git init failed"; exit 2; }
cp "$repo/scripts/quiet-run.sh" "$t/"
cp "$repo"/scripts/lib/{suite-semaphore.sh,proc-tree.sh,chokepoint-seam-guard.sh,himmel-tmp.sh} "$t/lib/"
cp "$repo/scripts/ci/suite-ledger.sh" "$t/ci/"
cat >"$t/lib/cgroup-run.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" != --armed ] || { [ -z "${HIMMEL_BATCH_SCOPE:-}" ]; exit $?; }
shift 3
HIMMEL_BATCH_SCOPE=1 exec "$@"
STUB
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\necho "batch-scope=${HIMMEL_BATCH_SCOPE:-none}" >"$PROBE_OUT"\n' >"$t/test-probe.sh"
(
    cd "$t" || exit 2
    unset HIMMEL_BATCH_SCOPE HIMMEL_SUITE_SLOT_HELD SUITE_LOCK_WAIT
    export HOME="$w/home" PROBE_OUT="$w/probe" HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem" HIMMEL_SUITE_LEDGER="$w/suites.jsonl"
    export HIMMEL_TMP_ROOT="$w/tmproot"
    bash quiet-run.sh suite -- bash test-probe.sh >"$w/qr.out" 2>&1
) || bad="$bad suite-failed"
probe="$(cat "$w/probe" 2>/dev/null)"
echo "   the suite saw: ${probe:-nothing}"
[ "$probe" = batch-scope=1 ] || bad="$bad suite-not-scoped"

echo "== the runner test fixture with a caller ledger set"
: >"$w/live.jsonl"
iso="$(
    export HIMMEL_CGROUP_EVENTS_LEDGER="$w/live.jsonl"
    unset HIMMEL_BATCH_SCOPE
    bash -c '. "$1"; case "$HIMMEL_CGROUP_EVENTS_LEDGER" in "$SUITE_LOCK_SANDBOX"/*) echo sandboxed ;; *) echo caller-ledger ;; esac' \
        _ "$repo/scripts/ci/run-shell-tests-fixture.sh" 2>&1
)"
echo "   fixture ledger: $iso"
[ "$iso" = sandboxed ] || bad="$bad ledger-not-isolated"

echo "== caps in values.json"
# shellcheck disable=SC2016
caps="$(node -e '
const v = require(process.argv[1]);
const g = 1024 ** 3, w = v.class_values.worker, c = v.profiles.station.values["OP-7"]["cronie.service"];
console.log(`worker ${w.MemoryHigh / g}G/${w.MemoryMax / g}G cronie ${c.MemoryHigh}/${c.MemoryMax}/${c.MemorySwapMax}`);
' "$repo/scripts/station-ops/cgroup/values.json")"
echo "   $caps"
[ "$caps" = "worker 12G/16G cronie 12G/16G/4G" ] || bad="$bad caps"

cat >"$w/probe.ts" <<'TS'
import { Database } from "bun:sqlite";
import { createHash } from "node:crypto";
import { chmodSync, mkdirSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [repo, w] = process.argv.slice(2);
const { readFleet } = await import(join(repo, "scripts/config-ui/agui/fleet.ts"));
const { tick } = await import(join(repo, "scripts/station-ops/cgroup-warden.ts"));
const { baseWorld, CHIEF, writeHost } = await import(join(repo, "scripts/config-ui/tests/fixtures/fleet-owned/world.ts"));

const native = (n: number) => `01a20000-0000-7000-8000-${String(n).padStart(12, "0")}`;
const world = baseWorld();
const gemini = join("/u", createHash("sha256").update("antigravity_chief").digest("hex"));
const scopes: Record<string, number> = { "t3code-acp-chief.scope": 1000, "t3code-codex-one.scope": 1100, "t3code-codex-two.scope": 1200 };
for (const [name, pid] of Object.entries(scopes)) {
  world.scopes[name] = [pid];
  world.procs.push({ pid, ppid: 100, start: 9000 + pid, cwd: "/work/main", argv: pid === 1000 ? ["agy", "acp", "--gemini-dir", gemini] : ["codex", "app-server"] });
}
for (const id of ["thr-codex", "thr-a", "thr-b"]) world.threads.push({ id, title: "codex builder", instance: "codex", driver: "codex" });
const host = writeHost(join(w, "host"), world);
for (const [pid, ids] of [[1100, [1]], [1200, [2, 3]]] as const) {
  mkdirSync(join(host.proc, String(pid), "fd"));
  ids.forEach((id, i) => symlinkSync(`/u/codex/thread-writer-locks/${native(id)}.lock`, join(host.proc, String(pid), "fd", String(10 + i))));
}
const db = new Database(host.db);
db.exec(`CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT PRIMARY KEY, status TEXT, provider_instance_id TEXT);
  CREATE TABLE orchestration_v2_projection_provider_session_bindings (provider_session_id TEXT, thread_id TEXT);`);
db.query("INSERT INTO orchestration_v2_projection_provider_sessions VALUES ('s1','ready','antigravity_chief')").run();
db.query("INSERT INTO orchestration_v2_projection_provider_session_bindings VALUES ('s1', ?)").run(CHIEF);
for (const [id, thread] of [[1, "thr-codex"], [2, "thr-a"], [3, "thr-b"]] as const) {
  db.query("INSERT INTO orchestration_v2_projection_provider_threads (provider_thread_id, thread_id, driver, payload_json) VALUES (?,?,?,?)")
    .run(`pt-${id}`, thread, "codex", JSON.stringify({ nativeThreadRef: { nativeId: native(id) } }));
}
db.close();

const ui = join(w, "ui");
mkdirSync(ui);
mkdirSync(join(w, "lanes"));
symlinkSync(join(repo, "scripts/lanes/plugin-profiles.json"), join(w, "lanes", "plugin-profiles.json"));
const stub = (name: string, body: string) => { const f = join(ui, name); writeFileSync(f, `#!/bin/sh\n${body}\n`); chmodSync(f, 0o755); return f; };
const script = stub("fleet.sh", `echo '{"census":"ok","sessions":[]}'`);
const env = {
  PATH: process.env.PATH, ...host.env, HIMMEL_FLEET_T3_DB_TTL_MS: "0",
  CONFIG_UI_ORPHAN_LOOPS: stub("orphans.sh", "true"), CONFIG_UI_T3_THREADS: stub("threads.sh", "exit 2"), CONFIG_UI_T3_COUNTS: stub("counts.sh", "exit 2"),
};
const fleet = await readFleet({ script, env, home: w, now: Date.now(), redact: (s: string) => s });
const linkCodexBuildersTheFixtureLeavesUnparented = () => {
  for (const n of fleet.t3Tree.nodes) if (["thr-codex", "thr-a", "thr-b"].includes(n.threadId)) Object.assign(n, { role: "builder", parent: CHIEF });
};
linkCodexBuildersTheFixtureLeavesUnparented();

const slice = join(w, "cg", "app.slice", "app-t3code.slice", "app-t3code-agents.slice", "app-t3code-agents-aa.slice");
mkdirSync(slice, { recursive: true });
writeFileSync(join(slice, "memory.low"), "0\n");
for (const [unit, pid] of Object.entries(scopes)) {
  mkdirSync(join(slice, unit));
  for (const [f, v] of [["memory.current", 1024], ["memory.swap.current", 0], ["memory.max", "max"], ["memory.low", 0], ["cgroup.procs", pid]] as const) writeFileSync(join(slice, unit, f), `${v}\n`);
}
const calls: string[] = [];
await tick({
  env: { HOME: w }, cgroupRoot: join(w, "cg"), fleet: async () => fleet, journal: () => [], setOomAdj: () => {},
  systemctl: (args: string[]) => (calls.push(args.slice(args.indexOf("--runtime") + 1).join(" ")), true),
});
const readable = (c: string) => c.replace(/=(\d{6,})/g, (_, n) => ` ${Number(n) / 1024 ** 3}G`);
for (const unit of Object.keys(scopes)) console.log(`   ${unit.replace("t3code-", "").replace(".scope", "")}: ${readable(calls.filter((c) => c.startsWith(`${unit} `)).join(" ").replace(`${unit} `, "")) || "untouched"}`);
writeFileSync(join(w, "calls"), calls.join("\n"));
const sharing = fleet.t3Threads.filter((t: { sharedPids?: number[] }) => t.sharedPids?.includes(1200)).map((t: { threadId: string }) => t.threadId).sort();
writeFileSync(join(w, "sharing"), `${sharing.join(" ")}\n`);
TS

echo "== one warden pass over an Antigravity chief, a lone Codex builder and a shared Codex process"
HOME="$w" bun "$w/probe.ts" "$repo" "$w" 2>&1 || bad="$bad probe-failed"
grep -q "^t3code-acp-chief.scope MemoryLow=3221225472" "$w/calls" 2>/dev/null || bad="$bad chief-unprotected"
grep -q "^t3code-codex-one.scope MemoryHigh=12884901888 MemoryMax=17179869184 " "$w/calls" 2>/dev/null || bad="$bad codex-builder-uncapped"
grep -qx "thr-a thr-b" "$w/sharing" 2>/dev/null || bad="$bad shared-codex-unmarked"
grep -q "^t3code-codex-two.scope" "$w/calls" 2>/dev/null && bad="$bad shared-codex-touched"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
