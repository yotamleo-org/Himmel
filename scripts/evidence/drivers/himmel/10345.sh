#!/usr/bin/env bash
# evidence: a second release's removal does not stand in for this ruling's own, a ruling on an older ask leaves the newer ask's required parent listed, a request left ruled by a voided ruling is open work on the next run, and an ask whose mirror shows the key Done files a new request
# not-shown: a live Jira, the client hook writing the journal row (covered by the version-writes suite), the refile under one lock (the release-state suite fires the second caller between the read and the withdraw), and macOS
# tools: bun
set -u
export HIMMEL_SECRETS_KEYRING=off
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-10345.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'chmod -R u+w "$w" 2>/dev/null; rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.ts" <<'TS'
import { chmodSync, mkdirSync, readFileSync, symlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const FV = "fix" + "Versions";
const SET = "setFix" + "Version";
const base = process.argv[2];
const { env } = process;
env["HIMMEL_ADMISSIONS_LEDGER"] = join(base, "admissions.jsonl");
const engine = await import(pathToFileURL(resolve("scripts/jira/src/release/engine.ts")).href);
const { apply, claim, declare, freeze, leaseAcquire, leaseRelease, request, rmRun, rule, state } = engine;

class Jira {
  fv = new Map<string, string[]>();
  entries = new Map<string, string>();
  writes = 0;
  async [FV](key: string) { return [...(this.fv.get(key) ?? [])]; }
  async newestFixVersionEntry(key: string) { return { id: this.entries.get(key) ?? "create", ts: "" }; }
  async [SET](key: string, op: "add" | "remove", v: string) {
    this.writes++;
    const cur = this.fv.get(key) ?? [];
    this.fv.set(key, op === "add" ? [...new Set([...cur, v])] : cur.filter((x) => x !== v));
  }
  async findComment() { return null; }
  async addComment() { return "1001"; }
  async labels() { return []; }
  async placeBacklog(_key: string, target: "Backlog" | "To Do") { return target; }
  async removeLabels() {}
}

const DOC = "/abs/rm-doc.md";
const rmEnv = { HIMMEL_RELEASE_MANAGER: "1", HIMMEL_CONSOLE_LEG: "1", HIMMEL_RM_DOC: DOC, HIMMEL_RM_RELEASE: "R1" };

function world(name: string, release = "R1") {
  const root = join(base, name);
  mkdirSync(root, { recursive: true });
  const jira = new Jira();
  let tick = 0;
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
  const ctx = (env: Record<string, string> = {}, rel = release) => ({
    release: rel, dir: join(root, "release", rel), keyPath: join(root, "keys", `${rel}.key`), env, jira,
    now: () => new Date(Date.parse("2026-10-21T10:00:00.000Z") + (tick += 60_000)), mirrorRoot: join(root, "mirror"),
    procRoot: proc, hostNsPath: join(proc, "host-ns"),
  });
  const mirror = (issues: Array<{ key: string; versions: string[]; status?: string }>, lastSync = "2026-10-21T09:00:00.000Z") => {
    const dir = join(root, "mirror");
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, ".cursor.json"), JSON.stringify({ lastSync, total: issues.length }));
    for (const i of issues) {
      const done = i.status === "Done";
      writeFileSync(join(dir, `${i.key}.md`), [
        "---", `key: "${i.key}"`, 'type: "Task"', `status: "${i.status ?? "To Do"}"`, ...(done ? ['statusCategory: "Done"'] : []), 'priority: "Medium"',
        `${FV}: ${JSON.stringify(i.versions)}`, "resolution: null", "links:", "  blocks: []", "  blocked_by: []", "  relates: []", "---", "", `# ${i.key}`, "",
      ].join("\n"));
    }
  };
  const open = () => {
    declare(ctx(), { project: "ACME", versions: ["v1", "v2"], decision: "106", verbatim: "R = v1 + v2", mode: "observe" });
    freeze(ctx(), { version: "v1", keys: ["K-1"], decision: "104", verbatim: "frozen at 1" });
    leaseAcquire(ctx(rmEnv), { expectEpoch: 0, doc: DOC, session: "rm-1" });
  };
  const ruling = (c: any, req: string, outcome: string, op: any) => rule(c, {
    req, outcome, op, sector: "Planning & tracking", ground: "defer", reason: "no record", supersedes: [], authority: { kind: "rm", ref: null },
  });
  return { root, jira, ctx, mirror, open, ruling };
}
const noJudge = async () => { throw new Error("no request is claimed, so the judge is never asked"); };
const holdJudge = async ({ requests }: { requests: Array<{ req: string }> }) => requests.map((q) => ({ req: q.req, outcome: "HOLD", reason: "wait" }));
const conflicts = (c: any) => state(c).remainder_conflicts.map((x: any) => `${x.parent}>${x.child}:${x.phase}`);
const results: boolean[] = [];
const check = (name: string, ok: boolean, got: unknown) => { results.push(ok); console.log(`${ok ? "ok  " : "FAIL"} ${name}: ${JSON.stringify(got)}`); };

{
  const s = world("order");
  s.open();
  s.mirror([{ key: "K-1", versions: ["v1"] }, { key: "P-1", versions: ["v1"] }, { key: "P-2", versions: ["v1"] }, { key: "C-1", versions: ["v2"] }]);
  const ask = (from: string | null, parent: string) => request(s.ctx(), { verb: "INTAKE", key: "C-1", from_v: from, to_v: "v1", why: `for ${parent}`, evidence: { follow_up_of: parent, remainder: true }, from: "console" });
  const q1 = ask(null, "P-1");
  claim(s.ctx(rmEnv));
  ask("v2", "P-2");
  s.ruling(s.ctx(rmEnv), q1.req, "BACKLOG", { kind: "none", from_v: null, to_v: null });
  const got = conflicts(s.ctx());
  check("a ruling on the older ask leaves the newer ask's parent listed", JSON.stringify(got) === JSON.stringify(["P-2>C-1:open"]), got);
}

{
  const s = world("void");
  s.open();
  s.mirror([{ key: "K-1", versions: ["v1"] }, { key: "K-2", versions: [] }]);
  const q = request(s.ctx(), { verb: "INTAKE", key: "K-2", from_v: null, to_v: "v1", why: "w", evidence: {}, from: "console" });
  claim(s.ctx(rmEnv));
  rule(s.ctx(rmEnv), { req: q.req, outcome: "ADMIT", op: { kind: "add", from_v: null, to_v: "v1" }, sector: "Planning & tracking", ground: "regression", reason: "breaks the console", supersedes: [], authority: { kind: "rm", ref: null } });
  leaseRelease(s.ctx(rmEnv));
  const file = join(s.ctx().dir, "requests.jsonl");
  chmodSync(file, 0o444);
  await rmRun(s.ctx(), noJudge).catch(() => undefined);
  chmodSync(file, 0o644);
  const lastOf = (name: string) => JSON.parse(readFileSync(join(s.ctx().dir, name), "utf8").trim().split("\n").at(-1) as string);
  const stranded = lastOf("requests.jsonl").state.startsWith("ruled:") && lastOf("rulings.jsonl").phase === "void";
  check("the fault leaves the ruling void and its request still ruled", stranded, [lastOf("rulings.jsonl").phase, lastOf("requests.jsonl").state]);
  const lines = await rmRun(s.ctx(), holdJudge).catch((e: Error) => [`threw ${e.message.slice(0, 60)}`]);
  const asked = lines.some((l: string) => l.startsWith(`HELD ${q.req}`));
  check("the next run after a fault between the void and the reopen takes the request to the judge", asked, lines);
}

{
  const s = world("done");
  s.open();
  s.mirror([{ key: "K-1", versions: ["v1"] }, { key: "K-6", versions: [] }]);
  const ask = () => request(s.ctx(), { verb: "INTAKE", key: "K-6", from_v: null, to_v: "v1", why: "w", evidence: {}, from: "console" });
  const first = ask();
  claim(s.ctx(rmEnv));
  const r = s.ruling(s.ctx(rmEnv), first.req, "BACKLOG", { kind: "none", from_v: null, to_v: null });
  await apply(s.ctx(rmEnv), r.id);
  const same = ask().req === first.req;
  s.mirror([{ key: "K-1", versions: ["v1"] }, { key: "K-6", versions: [], status: "Done" }], "2026-10-21T12:00:00.000Z");
  const again = ask().req;
  check("an identical ask is answered by the refused request while the key is open", same, first.req);
  check("the same ask after the mirror shows the key Done files a new request", again !== first.req, again);
}

{
  const s = world("tworel");
  s.open();
  const { jira } = s;
  s.mirror([{ key: "K-1", versions: ["v1"] }, { key: "K-2", versions: ["v1"] }]);
  jira.fv.set("K-2", ["v1"]);
  const q = request(s.ctx(), { verb: "REVERSION", key: "K-2", from_v: "v1", to_v: "v2", why: "w", evidence: {}, from: "console" });
  claim(s.ctx(rmEnv));
  const r = s.ruling(s.ctx(rmEnv), q.req, "MOVE", { kind: "move", from_v: "v1", to_v: "v2" });
  const write = jira[SET].bind(jira);
  jira[SET] = async () => { throw new Error("crash before any Jira write"); };
  await apply(s.ctx(rmEnv), r.id).catch(() => undefined);
  jira[SET] = write;
  leaseRelease(s.ctx(rmEnv));

  const c2 = (env: Record<string, string> = {}) => ({ ...s.ctx(env, "R2"), now: () => new Date("2026-10-21T10:00:02.000Z") });
  const rm2 = { ...rmEnv, HIMMEL_RM_RELEASE: "R2" };
  declare(c2(), { project: "ACME", versions: ["v1", "v2"], decision: "106", verbatim: "R2 = v1 + v2", mode: "observe" });
  leaseAcquire(c2(rm2), { expectEpoch: 0, doc: DOC, session: "rm-2" });
  const q2 = request(c2(), { verb: "INTAKE", key: "K-2", from_v: "v1", to_v: null, why: "w", evidence: {}, from: "console" });
  claim(c2(rm2));
  const r2 = s.ruling(c2(rm2), q2.req, "BACKLOG", { kind: "remove", from_v: "v1", to_v: null });
  await apply(c2(rm2), r2.id);
  const journal = join(s.root, "version-writes.jsonl");
  jira.entries.set("K-2", "5002");
  writeFileSync(journal, `${JSON.stringify({ ts: "2026-10-21T23:00:00.000Z", key: "K-2", from: ["v1"], to: [], mechanism: "rm-apply", entry: "5002", release: "R2", ruling: r2.id })}\n`);
  s.mirror([{ key: "K-1", versions: ["v1"] }, { key: "K-2", versions: [] }]);
  await rmRun({ ...s.ctx(), env: { HIMMEL_VERSION_WRITES: journal } }, noJudge);
  const got = await jira[FV]("K-2");
  check("the other release's removal leaves K-2 where that release put it", got.length === 0, got);
}

process.exit(results.every(Boolean) ? 0 : 1);
TS

bun "$w/check.ts" "$w" || fail "the release engine attributes, orders or reopens a move that is not its own"
echo "EVIDENCE-CLAIM holds"
exit 0
