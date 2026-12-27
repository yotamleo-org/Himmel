#!/usr/bin/env bash
# verify: refactor
# mutate: scripts/config-ui/server.ts::if (roadmapMaskedFor !== seen.size)
# mutate: scripts/config-ui/roadmap.ts::if (e.parsed) out.push(e.parsed);
# mutate: scripts/config-ui/board.ts::import { mirrorHead, readRoadmap } from "./roadmap";
# mutate: scripts/himmelctl/lib/redact.js::memo.set(key, out = redact(s, opts));
# tools: bun
# evidence: the Roadmap and Board answers of the real config UI server (Bun, https://bun.com/docs/api/http) stay right while it keeps what it has read: a reload gives the same answers, a ticket edited in place with the same size and file time shows in the next one, a secret saved through the setup route is gone from the next one, and each of the two matches a freshly started server
# not-shown: how many ticket files a request reads and how long it takes, which this change is meant to alter, the pages in a browser, a real ticket mirror, and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/server.ts ] || fail "no config UI server at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13910.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
chmod 700 "$w"

cat >"$w/serve.ts" <<'TS'
import { join } from "node:path";
const [, , repo, w, token] = process.argv;
const { startServer } = await import(join(repo, "scripts/config-ui/server.ts"));
const home = join(w, "home"), bucket = join(w, "handovers", "someone", "himmel");
const s = startServer({
  onIdle: () => {}, port: 0, token, root: join(w, "root"), projectRoot: join(w, "project"),
  env: {
    PATH: process.env.PATH, HOME: home, NODE_ENV: "test", HIMMEL_SECRETS_KEYRING: "off", TRACKER: "jira", JIRA_PROJECT_KEY: "PROJ",
    HIMMEL_JIRA_MIRROR: join(home, ".himmel", "state", "jira-mirror", "PROJ"), HIMMEL_BUCKET_DIR: bucket,
    HIMMEL_CHIEF_DOC: join(bucket, "PROJ-nextleg-2026-10-01A-chief.md"), HANDOVER_DIR: join(w, "handovers"),
    CONFIG_UI_IDLE_MS: "600000", GH_CMD: join(w, "no-gh"),
  },
});
console.log(`PORT ${s.port}`);
TS

cat >"$w/check.ts" <<'TS'
import { mkdirSync, openSync, closeSync, readFileSync, statSync, utimesSync, writeFileSync, writeSync } from "node:fs";
import { join } from "node:path";
const [, , repo, w] = process.argv;
const token = "e".repeat(64), canary = "blaubeerkuchen-kanarie-4711-zwetschge";
const home = join(w, "home"), bucket = join(w, "handovers", "someone", "himmel");
const mirror = join(home, ".himmel", "state", "jira-mirror", "PROJ");
for (const d of [mirror, bucket, join(w, "root"), join(w, "project")]) mkdirSync(d, { recursive: true });
const ticket = (n: number, title: string) => ["---", `key: "PROJ-${n}"`, 'type: "Story"', 'status: "In Progress"', 'statusCategory: "In Progress"',
  'priority: "Medium"', "labels: []", 'fixVersions: ["v1.1.2"]', "parent: null", 'created: "2026-10-01T00:00:00.000Z"',
  'updated: "2026-10-02T00:00:00.000Z"', "---", `# PROJ-${n}: ${title}`, "", "Body.", ""].join("\n");
const one = join(mirror, "PROJ-101.md");
writeFileSync(one, ticket(101, `first title ${canary}`));
writeFileSync(join(mirror, "PROJ-102.md"), ticket(102, "untouched ticket"));
writeFileSync(`${mirror}.versions.tsv`, "v1.1.2\tfalse\t\n");
writeFileSync(join(bucket, "PROJ-nextleg-2026-10-01A-chief.md"), "# chief\n\n## Live state\n\n- PROJ-101 waits\n- PROJ-102 waits\n");
writeFileSync(join(bucket, "owed.jsonl"), `${JSON.stringify({ op: "add", id: "O1", actor: "operator", kind: "proof", key: "PROJ-101", text: `prove PROJ-101 ${canary}` })}\n`);

let bad = 0;
const check = (name: string, ok: boolean) => { console.log(`   ${ok ? "ok  " : "FAIL"} ${name}`); if (!ok) bad++; };

const servers: { kill: () => void }[] = [];
async function start() {
  const p = Bun.spawn(["bun", join(w, "serve.ts"), repo, w, token], { stdout: "pipe", stderr: "inherit" });
  servers.push(p);
  let said = "";
  for await (const chunk of p.stdout) {
    said += new TextDecoder().decode(chunk);
    const port = said.match(/^PORT (\d+)$/m)?.[1];
    if (port) return { base: `http://127.0.0.1:${port}`, stop: () => p.kill() };
  }
  throw new Error("the server did not start");
}
type Server = Awaited<ReturnType<typeof start>>;
type Answers = { roadmap: string; board: string; ok: boolean };
async function ask(s: Server): Promise<Answers> {
  const get = async (path: string) => {
    const r = await fetch(s.base + path, { headers: { "X-Himmel-Token": token } });
    return { status: r.status, body: (await r.text()).replace(/\d{4}-\d{2}-\d{2}T[0-9:.]+(Z|[+-]\d{2}:\d{2})?/g, "<time>") };
  };
  const roadmap = await get("/api/roadmap"), board = await get("/api/board");
  return { roadmap: roadmap.body, board: board.body, ok: roadmap.status === 200 && board.status === 200 };
}
const same = (a: Answers, b: Answers) => a.ok && b.ok && a.roadmap === b.roadmap && a.board === b.board;
const fresh = async () => { const s = await start(); try { return await ask(s); } finally { s.stop(); } };
const waiting = (a: Answers) => { try { return (JSON.parse(a.board).owed.items as { title: string }[]).some((i) => i.title.startsWith("prove PROJ-101")); } catch { return false; } };

try {
  const s = await start();
  console.log("1. two made-up tickets, one waiting row");
  const first = await ask(s);
  check("Roadmap and Board answer", first.ok);
  check("the Roadmap shows both titles", first.roadmap.includes("first title") && first.roadmap.includes("untouched ticket"));
  check("the Board lists the waiting row of the first ticket", waiting(first));
  check("the made-up value is readable while it is no secret", first.roadmap.includes(canary) && first.board.includes(canary));

  console.log("2. reload, nothing changed");
  check("both answers are the same as before", same(await ask(s), first));

  console.log("3. the first ticket is edited in place, same size, same file time");
  const was = statSync(one);
  const bytes = Buffer.from(readFileSync(one, "utf8").replace("first title", "FIRST title"));
  const fd = openSync(one, "r+");
  writeSync(fd, bytes, 0, bytes.length, 0);
  closeSync(fd);
  utimesSync(one, was.atime, was.mtime);
  check("the file kept its size", statSync(one).size === was.size);
  const edited = await ask(s);
  check("the Roadmap shows the new title and not the old one", edited.roadmap.includes("FIRST title") && !edited.roadmap.includes("first title"));
  check("both answers match a freshly started server", same(edited, await fresh()));

  console.log("4. the made-up value is saved as a secret through the setup route");
  const r = await fetch(`${s.base}/api/setup/secret`, { method: "POST", headers: { "content-type": "application/json", origin: s.base, "X-Himmel-Token": token }, body: JSON.stringify({ name: "JIRA_API_TOKEN", op: "set", value: canary }) });
  const reply = await r.text();
  check("the save is accepted and does not echo the value", r.status === 200 && !reply.includes(canary));
  const masked = await ask(s);
  check("the next Roadmap answer no longer carries it", masked.ok && !masked.roadmap.includes(canary));
  check("the next Board answer no longer carries it", masked.ok && !masked.board.includes(canary));
  check("the rest of both answers is still there", masked.roadmap.includes("FIRST title") && masked.roadmap.includes("untouched ticket") && waiting(masked));
  check("both answers match a freshly started server", same(masked, await fresh()));
} catch (e) {
  check(`the run finished (${(e as Error).name})`, false);
} finally {
  for (const p of servers) p.kill();
}
process.exit(bad ? 1 : 0);
TS

bun "$w/check.ts" "$repo" "$w" 2>"$w/err" || { grep -v blaubeerkuchen "$w/err" | tail -n 5 >&2; fail "an answer of the server is wrong"; }
echo "EVIDENCE-CLAIM holds"
