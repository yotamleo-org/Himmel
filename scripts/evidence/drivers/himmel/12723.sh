#!/usr/bin/env bash
# evidence: precheck refuses the cron fence while cronie.service runs OOMPolicy=stop, the stage 2 plan installs the policy before the fence and removes the fence before the policy, gate 2-ui judges the himmel-ui peak over 24 hours, and the warden gives a desktop program (here the Chrome slice) MemoryLow=4G only when the desktop flag is set.
# not-shown: the VM rehearsal on an Arch pool member, the live systemd units and cgroup files, a real Chrome slice, a real out-of-memory kill and the live fleet API
# tools: bun
set -u

repo="$PWD"
[ -f "$repo/scripts/himmelctl/bin.js" ] || { echo "setup: no himmelctl"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-12723.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""
ctl() { HOME="$w" HIMMEL_CGROUP_STATE_DIR="$w/state" HIMMEL_CGROUP_SAMPLES="$w/samples.jsonl" node "$repo/scripts/himmelctl/bin.js" cgroup "$@"; }

echo "== precheck for the cron fence while cronie.service runs OOMPolicy=stop"
printf 'Id=cronie.service\nMemoryCurrent=1000\nMemorySwapCurrent=0\nOOMPolicy=stop\n' >"$w/stop.txt"
printf 'Id=cronie.service\nMemoryCurrent=1000\nMemorySwapCurrent=0\nOOMPolicy=continue\n' >"$w/continue.txt"
out="$(ctl precheck --stage 2 cronie.service --show-from "$w/stop.txt" 2>&1)"
rc=$?
echo "   OOMPolicy=stop: exit $rc, ${out:-no output}"
[ "$rc" = 1 ] || bad="$bad fence-allowed-under-stop"
out="$(ctl precheck --stage 2 cronie.service --show-from "$w/continue.txt" 2>&1)"
rc=$?
echo "   OOMPolicy=continue: exit $rc, ${out:-no output}"
[ "$rc" = 0 ] || bad="$bad fence-refused-under-continue"

echo "== the stage 2 plan: policy first, fence removed first on the way back"
# shellcheck disable=SC2016
order="$(node -e '
const p = JSON.parse(require("child_process").execFileSync(process.execPath, [process.argv[1], "cgroup", "plan", "--stage", "2", "--profile", "station"], { encoding: "utf8" }));
const at = (op) => p.steps.findIndex((s) => s.op === op);
const rm = (op) => p.steps[at(op)].rollback.join(" ");
const policyFirst = at("OP-10") >= 0 && at("OP-10") < at("OP-7");
const fenceOff = rm("OP-7").includes("50-MemoryHigh.conf") && rm("OP-10").includes("oompolicy.conf");
console.log(`policy-before-fence=${policyFirst} rollback-reverses=${fenceOff}`);
' "$repo/scripts/himmelctl/bin.js" 2>&1)"
echo "   $order"
[ "$order" = "policy-before-fence=true rollback-reverses=true" ] || bad="$bad order"

echo "== gate 2-ui over 25 hours of himmel-ui rows"
node -e '
const [file, peak] = process.argv.slice(1);
const rows = [];
for (let t = Date.now() - 25 * 3600000, i = 0; t <= Date.now(); t += 600000, i++) {
  rows.push({ ts: new Date(t).toISOString(), boot_id: "b", psi: {}, groups: { "himmel-ui.service": { cgroup_id: 1, current: 1, peak: i === 50 ? Number(peak) : 41943040 } } });
}
require("fs").writeFileSync(file, rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
' "$w/samples.jsonl" 41943040
out="$(ctl gate --stage 2-ui 2>&1)"
rc=$?
echo "   small peak: exit $rc, ${out:-no output}"
case "$out" in "PASS rows="*) [ "$rc" = 0 ] || bad="$bad gate-2-ui-pass-exit" ;; *) bad="$bad gate-2-ui-no-pass" ;; esac
node -e '
const fs = require("fs");
const rows = fs.readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
rows[50].groups["himmel-ui.service"].peak = 943718401;
fs.writeFileSync(process.argv[1], rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
' "$w/samples.jsonl"
out="$(ctl gate --stage 2-ui 2>&1)"
rc=$?
echo "   a peak of 900M and a byte: exit $rc, ${out:-no output}"
case "$out" in "FAIL himmel-ui.service peak 943718401 is above 943718400") [ "$rc" = 1 ] || bad="$bad gate-2-ui-fail-exit" ;; *) bad="$bad gate-2-ui-no-fail" ;; esac

cat >"$w/probe.ts" <<'TS'
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [repo, w] = process.argv.slice(2);
const { tick } = await import(join(repo, "scripts/station-ops/cgroup-warden.ts"));
const app = join(w, "cg", "app.slice");
const scope = "app-com.google.Chrome.slice";
mkdirSync(join(app, scope), { recursive: true });
writeFileSync(join(app, scope, "memory.low"), "0\n");
const run = async (label: string) => {
  const calls: string[] = [];
  await tick({
    env: { HOME: w, HIMMEL_CGROUP_STATE_DIR: join(w, "state") }, cgroupRoot: join(w, "cg"), fleet: async () => null, journal: () => [], setOomAdj: () => {},
    systemctl: (args: string[]) => (calls.push(args.slice(args.indexOf("--runtime") + 1).join(" ")), true),
  });
  console.log(`   ${label}: ${calls.length ? calls.map((c) => c.slice(c.indexOf(" ") + 1)).join("; ") + " bytes" : "untouched"}`);
  return calls;
};
const without = await run("no desktop flag");
mkdirSync(join(w, "state"), { recursive: true });
writeFileSync(join(w, "state", "cgroup-warden.desktop-on"), "");
const withFlag = await run("desktop flag set");
writeFileSync(join(w, "result"), `${without.length} ${withFlag.join("|")}\n`);
TS

echo "== one warden pass over a stand-in Chrome slice"
HOME="$w" bun "$w/probe.ts" "$repo" "$w" 2>&1 || bad="$bad probe-failed"
[ "$(cat "$w/result" 2>/dev/null)" = "0 app-com.google.Chrome.slice MemoryLow=4294967296" ] || bad="$bad chrome-protection"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
