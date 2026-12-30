// Promise: the Jira copy is parsed once per change, a file that breaks keeps its last good parse, and the promise files give each ticket its sentence.
import { test, expect, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, unlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createMirror, readPromises } from "../status-jira";
import { mirrorEntry } from "../roadmap";

const dirs: string[] = [];
afterEach(() => { while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });
const scratch = () => { const d = mkdtempSync(join(tmpdir(), "status-jira-")); dirs.push(d); return d; };
const file = (n: number, title: string, extra = "") => `---\nkey: "PROJ-${n}"\ntype: "Bug"\nstatus: "To Do"\nstatusCategory: "To Do"\npriority: "High"\nlabels: ["docs"]\nfixVersions: ["v0.9.1"]\nparent: "PROJ-9"\nsector: "Calendar"\ncreated: "2026-01-05T09:00:00.000Z"\nupdated: "2026-01-06T09:00:00.000Z"\nresolution: null\n${extra}---\n\n# PROJ-${n}: ${title}\n\nbody text\n`;
const put = (dir: string, n: number, title: string) => writeFileSync(join(dir, `PROJ-${n}.md`), file(n, title));

test("a file is read into one ticket, without its body, and other files are skipped", async () => {
  const dir = scratch();
  writeFileSync(join(dir, "PROJ-2.md"), file(2, "Second", 'links:\n  blocks: []\n  blocked_by: ["PROJ-1"]\n'));
  put(dir, 1, "First");
  writeFileSync(join(dir, "OTHER-3.md"), file(3, "x"));
  writeFileSync(join(dir, "README.md"), "x");
  writeFileSync(join(dir, ".cursor.json"), JSON.stringify({ lastSync: "2026-01-15T12:00:00.000Z" }));
  const r = await createMirror(dir, "PROJ").read();
  expect([...r.issues.keys()]).toEqual(["PROJ-1", "PROJ-2"]);
  expect(r).toMatchObject({ lastSync: "2026-01-15T12:00:00.000Z", bad: 0 });
  expect(r.issues.get("PROJ-2")).toEqual({ k: 2, p: "PROJ", sn: "To Do", cat: "To Do", res: "", fv: ["v0.9.1"], labels: ["docs"], sector: "Calendar", upd: "2026-01-06T09:00:00.000Z", title: "Second",
    blockedBy: ["PROJ-1"], type: "Bug", priority: "High", parent: "PROJ-9", created: "2026-01-05T09:00:00.000Z" });
});

test("only a changed, new or removed file changes the answer", async () => {
  const dir = scratch(), parsed: string[] = [];
  const m = createMirror(dir, "PROJ", (t) => { parsed.push(t); return t; });
  for (let n = 1; n <= 300; n++) put(dir, n, `t${n}`);
  const first = await m.read();
  expect([first.issues.size, parsed.length]).toEqual([300, 300]);
  expect((await m.read()).issues).toBe(first.issues);
  put(dir, 7, "changed title");
  put(dir, 301, "new");
  unlinkSync(join(dir, "PROJ-8.md"));
  const second = await m.read();
  expect(parsed.slice(300).sort()).toEqual(["changed title", "new"]);
  expect([second.issues.size, second.issues.has("PROJ-8"), second.issues.get("PROJ-7")!.title]).toEqual([300, false, "changed title"]);
});

test("reads that overlap are one read, and other work runs in between", async () => {
  const dir = scratch();
  for (let n = 1; n <= 600; n++) put(dir, n, `t${n}`);
  const m = createMirror(dir, "PROJ");
  let turns = 0, done = false;
  const tick = () => { if (!done) { turns++; setImmediate(tick); } };
  setImmediate(tick);
  const [a, b] = await Promise.all([m.read(), m.read()]);
  done = true;
  expect(a).toBe(b);
  expect(turns).toBeGreaterThan(1);
});

test("Status shares the Roadmap parse without exposing the body or changing its title", async () => {
  const dir = scratch();
  put(dir, 1, "Original");
  const key = "PROJ-1", entry = mirrorEntry(join(dir, key + ".md"), "PROJ");
  const status = (await createMirror(dir, "PROJ", () => "hidden").read()).issues.get(key)!;
  expect(status.title).toBe("hidden");
  expect("body" in status).toBe(false);
  expect(status.fv).toBe(entry.parsed!.fv);
  expect(entry.parsed!.title).toBe("Original");
});

test("a file that breaks is counted and keeps its last good parse", async () => {
  const dir = scratch(), m = createMirror(dir, "PROJ");
  put(dir, 1, "First");
  await m.read();
  writeFileSync(join(dir, "PROJ-1.md"), "half a fi");
  writeFileSync(join(dir, "PROJ-2.md"), "never good");
  const r = await m.read();
  expect([r.bad, [...r.issues.keys()], r.issues.get("PROJ-1")!.title]).toEqual([2, ["PROJ-1"], "First"]);
  put(dir, 1, "Good again");
  unlinkSync(join(dir, "PROJ-2.md"));
  expect(await m.read()).toMatchObject({ bad: 0 });
});

test("no folder is no ticket, and a cursor without a time has no sync time", async () => {
  expect(await createMirror(join(scratch(), "none"), "PROJ").read()).toEqual({ issues: new Map(), lastSync: null, bad: 0 });
  const dir = scratch();
  writeFileSync(join(dir, ".cursor.json"), JSON.stringify({ lastSync: "soon" }));
  expect((await createMirror(dir, "PROJ").read()).lastSync).toBeNull();
});

test("the promise files give the sentences and the sentence of each ticket", () => {
  const bucket = scratch(), dir = join(bucket, "specs", "versions");
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "v0.9.1-promise.tsv"), "n\tpart\ttext\tstate\n1\tCalendar\tPlan a month.\topen\n2\tReports\tA report arrives.\tshown_true\n");
  writeFileSync(join(dir, "v0.9.1-promise-placement.tsv"), "key\tsentence_n\nPROJ-1\t2\nPROJ-2\t0\nPROJ-3\t7\n");
  const p = readPromises(bucket, "v0.9.1")!;
  expect(p.list).toEqual([{ n: 1, part: "Calendar", text: "Plan a month.", shown: false }, { n: 2, part: "Reports", text: "A report arrives.", shown: true }]);
  expect([...p.of]).toEqual([["PROJ-1", 2]]);
  expect(readPromises(bucket, "v0.9.2")).toBeNull();
});
