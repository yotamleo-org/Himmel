#!/usr/bin/env bash
# evidence: a request to move a ticket from v2 to v1 whose ticket Jira already shows in v1 only is closed by one release run with one receipted ruling and no Jira version write, also when an older run left an unfinished ruling on it, and the next run has nothing pending; with the ticket still in v2 the request is ruled as before, and it stays open, and every run says so, while the ticket is in no version, in another one or in both (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/jira/src/release/door.ts::if (already) return already;
# tools: bun
# not-shown: a live Jira, the real release ledger, and the operator cases, which door.test.ts and rm-run.test.ts hold; every ticket is a synthetic fixture (https://github.com/yotamleo-org/Himmel)
set -u
export HIMMEL_SECRETS_KEYRING=off
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13286.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.ts" <<'TS'
import { mkdirSync, symlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const base = process.argv[2];
process.env["HIMMEL_ADMISSIONS_LEDGER"] = join(base, "admissions.jsonl");
const load = (f: string) => import(pathToFileURL(resolve(`scripts/jira/src/release/${f}.ts`)).href);
const { declare, request, rmRun, state } = await load("engine");
const { doorJudge } = await load("door");

function world(name: string, versions: string[]) {
  const root = join(base, name);
  const proc = join(root, "proc");
  const uid = process.getuid?.() ?? 0;
  for (const [pid, ppid, u] of [[300, 200, uid], [200, 1, uid], [1, 0, 0]] as const) {
    mkdirSync(join(proc, String(pid), "ns"), { recursive: true });
    writeFileSync(join(proc, String(pid), "status"), `Name:\tx\nPPid:\t${ppid}\nUid:\t${u}\t${u}\t${u}\t${u}\nNSpid:\t${pid}\n`);
    if (pid !== 1) writeFileSync(join(proc, String(pid), "environ"), "PATH=/usr/bin\0");
  }
  writeFileSync(join(proc, "300", "cmdline"), "bun\0check.ts\0");
  symlinkSync("pid:[4026531836]", join(proc, "300", "ns", "pid"));
  symlinkSync("user:[4026531837]", join(proc, "300", "ns", "user"));
  symlinkSync("300", join(proc, "self"));
  writeFileSync(join(proc, "host-ns"), "pid:[4026531836] user:[4026531837]\n");
  mkdirSync(join(root, "mirror"));
  writeFileSync(join(root, "mirror", ".cursor.json"), JSON.stringify({ lastSync: "2026-10-21T09:00:00.000Z", total: 1 }));
  writeFileSync(join(root, "mirror", "K-2.md"), `---\nkey: "K-2"\ntype: "Task"\nstatus: "Done"\nstatusCategory: "Done"\npriority: "Medium"\nsector: "s"\nfixVersions: ${JSON.stringify(versions)}\nresolution: "Done"\nlinks:\n  blocked_by: []\n---\n`);
  const seen = { writes: 0 };
  const jira = {
    issue: async (key: string) => ({ key, status: "Done", statusCategory: "Done", type: "Task", priority: "Medium", fixVersions: versions, resolution: "Done", sector: "s", labels: [] }),
    fixVersions: async () => versions, newestFixVersionEntry: async () => ({ id: "create", ts: "" }), setFixVersion: async () => { seen.writes++; },
    findComment: async () => null, addComment: async () => "1001", labels: async () => [], removeLabels: async () => {},
  };
  let tick = 0;
  const ctx = () => ({
    release: "R1", dir: join(root, "release", "R1"), keyPath: join(root, "keys", "R1.key"), env: {}, jira,
    now: () => new Date(Date.parse("2026-10-21T10:00:00.000Z") + (tick += 1000)), mirrorRoot: join(root, "mirror"), procRoot: proc, hostNsPath: join(proc, "host-ns"),
  });
  declare(ctx(), { project: "ACME", versions: ["v1", "v2"], decision: "106", verbatim: "R = v1 + v2", mode: "observe" });
  request(ctx(), { verb: "REVERSION", key: "K-2", from_v: "v2", to_v: "v1", why: "back to v1", evidence: {}, from: "console" });
  return { ctx, seen };
}
const keepOld = async ({ requests }: { requests: Array<{ req: string }> }) => requests.map((q) => ({
  req: q.req, outcome: "KEEP", op: "keep", from: "v2", to: "v2", sector: "s", ground: "door:target:v2", reason: "an older run", supersedes: [],
}));
const results: boolean[] = [];
const check = (name: string, lines: string[], want: RegExp[]) => {
  const ok = lines.length === want.length && want.every((w, i) => w.test(lines[i]));
  results.push(ok);
  console.log(`${ok ? "ok  " : "FAIL"} ${name}`);
  for (const l of lines) console.log(`       ${l}`);
};
const CLOSED = /^RULING R-R1-\d+ Q-R1-0001 REVERSION K-2 move v2→v1 MOVE .* door:already:v1: /;
const NOTHING = [/^RM-RUN R1: nothing pending$/];

{
  const s = world("moved", ["v1"]);
  check("in v1: one run closes the request", await rmRun(s.ctx(), doorJudge), [CLOSED]);
  check("in v1: the next run has nothing to do", await rmRun(s.ctx(), doorJudge), NOTHING);
  check("in v1: no Jira version write, no unfinished ruling", [`${s.seen.writes} ${state(s.ctx()).unfinished_rulings.length}`], [/^0 0$/]);
}
{
  const s = world("older", ["v1"]);
  check("an older run leaves its ruling unfinished", await rmRun(s.ctx(), keepOld), [/^PENDING R-R1-0001: .*readback does not match keep v2→v2/]);
  check("the next run voids it and closes the request", await rmRun(s.ctx(), doorJudge), [/^VOID R-R1-0001 /, CLOSED]);
  check("then nothing is pending", await rmRun(s.ctx(), doorJudge), NOTHING);
}
{
  const s = world("control", ["v2"]);
  check("control, still in v2: kept there with the reason, as before", await rmRun(s.ctx(), doorJudge), [/ REVERSION K-2 keep v2→v2 KEEP .* door:target:v2: /]);
  check("control: the next run has nothing to do", await rmRun(s.ctx(), doorJudge), NOTHING);
}
for (const [name, versions] of [["none", []], ["other", ["v9"]], ["both", ["v1", "v2"]]] as const) {
  const s = world(name, [...versions]);
  const HELD = [/^HELD Q-R1-0001: K-2 is in .*; asked v2→v1, stays open: door:target:v2: /];
  check(`${name}, not in v1 alone: the request stays open`, await rmRun(s.ctx(), doorJudge), HELD);
  check(`${name}: the next run says so again`, await rmRun(s.ctx(), doorJudge), HELD);
  check(`${name}: no Jira version write, no unfinished ruling`, [`${s.seen.writes} ${state(s.ctx()).unfinished_rulings.length}`], [/^0 0$/]);
}
process.exit(results.every(Boolean) ? 0 : 1);
TS

bun "$w/check.ts" "$w" || fail "a move that already happened does not close its request"
echo "EVIDENCE-CLAIM holds"
