import assert from "node:assert/strict";
import { execFile, spawn } from "node:child_process";
import { chmod, mkdir, readdir, readFile, rename, rm, symlink, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { describe, it, type TestContext } from "node:test";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { approveGroup, listGroups, rejectGroup, runOnce, showGroup, SHOW_FIRST_LINE, type LandDeps } from "../src/land/run.js";
import { openRecord, withLandLock } from "../src/land/record.js";
import { createOutbox, requestFileName, type WriteRequest, type WriteState } from "../src/outbox.js";
import { keyRecord, makeClock, makeWorld, withScanConfig, WRITE_REFUSED, writeKeysRaw, type Clock } from "./helpers.js";
import { fullDiskPath, KEY, makeVault, request, scanOf, stamped, type Vault } from "./land-helpers.js";

const MINUTE = 60_000;
const body = (from: number, to: number): string => Array.from({ length: to - from }, (_, i) => `line ${String(from + i).padStart(4, "0")} ${"x".repeat(90)}`).join("\n");
const note = (...parts: string[]): string => stamped(`${parts.filter(Boolean).join("\n")}\n`);
const FULL = note(body(0, 100));

interface Rig {
  v: Vault;
  outbox: string;
  keys: string;
  clock: Clock;
  alerts: string[];
  deps: LandDeps;
  send(over: Partial<WriteRequest> & { result: string }): Promise<WriteRequest>;
  state(q: WriteRequest): Promise<WriteState | undefined>;
  reason(q: WriteRequest): Promise<string | null>;
  run(): ReturnType<typeof runOnce>;
  show(q: WriteRequest): Promise<{ text: string; hash: string }>;
  approve(q: WriteRequest): Promise<void>;
  main(path: string): string;
  commits(): number;
}

async function rig(t: TestContext, notes: Record<string, string> = { "a.md": FULL, "b.md": FULL }, keyOver: Record<string, unknown> = {}): Promise<Rig> {
  const v = await makeVault(t, notes);
  const clock = makeClock();
  const outbox = join(v.base, "outbox");
  const keys = join(v.base, "keys.json");
  await mkdir(outbox);
  await writeKeysRaw(keys, [keyRecord("token", clock, { keyId: KEY, allowedCollections: ["luna"], writeCollections: ["luna"], ...keyOver })]);
  const alerts: string[] = [];
  const deps: LandDeps = { vault: v.root, dir: v.land, outboxDir: outbox, keysFile: keys, scan: scanOf(v), alert: async (text) => void alerts.push(text), now: clock.now };
  const record = () => openRecord(v.land, clock.now);
  const r: Rig = {
    v,
    outbox,
    keys,
    clock,
    alerts,
    deps,
    send: async (over) => {
      const q = request({ at: new Date(clock.now()).toISOString(), ...over });
      await writeFile(join(outbox, requestFileName(q)), JSON.stringify(q));
      return q;
    },
    state: async (q) => (await record()).row(q.id)?.state,
    reason: async (q) => (await record()).row(q.id)?.reason ?? null,
    run: () => runOnce(deps),
    show: async (q) => {
      const text = await showGroup(deps, q.id);
      return { text, hash: / ([0-9a-f]{64})$/.exec(text)?.[1] ?? assert.fail(text) };
    },
    approve: async (q) => approveGroup(deps, q.id, (await r.show(q)).hash),
    main: (path) => v.git("show", `main:${path}`),
    commits: () => Number(v.git("rev-list", "--count", "--no-merges", "main").trim()) - 1,
  };
  return r;
}

const change = (r: Rig, base: string, result: string, path = "a.md", after: string | null = null) => r.send({ path, base, result, after });
const create = (r: Rig, path: string, result: string = note("new"), after: string | null = null) => r.send({ action: "create", path, result, after });
const move = (r: Rig, from: string, path: string, base: string, after: string | null = null) => r.send({ action: "move", from, path, base, result: base, after });
const small = (text: string, tag = "local"): string => text.replace("line 0090", `line ${tag}`);
const big = (text: string): string => text.split("\n").filter((l) => !/^line 00[0-4]/.test(l)).join("\n");

describe("landing", () => {
  it("lands a waiting write as one commit and removes its file", async (t) => {
    const r = await rig(t);
    const q = await change(r, FULL, small(FULL, "bot"));
    const report = await r.run();
    assert.deepEqual(report.landed, [q.id]);
    assert.equal(r.commits(), 1);
    assert.equal(await r.v.read("a.md"), small(FULL, "bot"));
    assert.equal(await r.state(q), "landed");
    assert.deepEqual(await readdir(r.outbox), []);
    assert.equal(r.v.git("status", "--porcelain"), "");
    assert.deepEqual((await r.run()).landed, []);
    assert.equal(r.commits(), 1);
  });

  it("refuses a lost grant, a dead key, a wrong stamp, an ignored path and every refused path", async (t) => {
    const r = await rig(t, { "a.md": FULL, "30-Resources/plain.md": "x\n", "Clippings/old.md": "x\n" });
    await symlink(join(r.v.root, "a.md"), join(r.v.root, "link-out.md"));
    await symlink(r.v.base, join(r.v.root, "linkdir"));
    r.v.git("add", "-A");
    r.v.git("commit", "-q", "-m", "links");
    const before = r.commits();
    const stampless = await create(r, "s.md", stamped("x\n", "other-key"));
    const ignored = await create(r, "ignored.md");
    const hand: WriteRequest[] = [];
    for (const path of WRITE_REFUSED) {
      hand.push(await create(r, path));
      hand.push(await move(r, path, "moved.md", FULL));
    }
    await r.run();
    for (const q of [stampless, ignored, ...hand]) assert.equal(await r.state(q), "refused", `${q.path} ${q.from} ${await r.reason(q)}`);
    assert.equal(r.commits(), before);
    for (const over of [{ writeCollections: undefined }, { revoked: true }, { expiresAt: new Date(0).toISOString() }]) {
      const q = await create(r, "n.md");
      await writeKeysRaw(r.keys, [keyRecord("token", r.clock, { keyId: KEY, allowedCollections: ["luna"], writeCollections: ["luna"], ...over })]);
      await r.run();
      assert.equal(await r.state(q), "refused", JSON.stringify(over));
    }
  });

  it("refuses a name the disk cannot hold in a new folder, and the write beside it lands", async (t) => {
    const r = await rig(t, { "a.md": FULL, "b.md": FULL, "30-Resources/x.md": "x\n" });
    const long = `30-Resources/new/${"\u05d0".repeat(200)}.md`;
    const moved = await move(r, "a.md", long, FULL);
    const created = await create(r, long.replace("/new/", "/other/"));
    const clean = await change(r, FULL, small(FULL, "bot"), "b.md");
    const report = await r.run();
    assert.equal(await r.v.read("a.md"), FULL);
    assert.deepEqual(report.landed, [clean.id]);
    for (const q of [moved, created]) assert.equal(await r.state(q), "refused", q.action);
    assert.equal(await r.v.read("b.md"), small(FULL, "bot"));
    assert.equal(r.v.git("status", "--porcelain"), "");
  });

  it("names a waiting write it refuses in the report of the run", async (t) => {
    const r = await rig(t);
    r.v.git("checkout", "-q", "-b", "side");
    const q = await create(r, "n.md");
    assert.deepEqual((await r.run()).ended, []);
    assert.equal(await r.state(q), "waiting");
    await writeKeysRaw(r.keys, [keyRecord("token", r.clock, { keyId: KEY, allowedCollections: ["luna"] })]);
    assert.deepEqual((await r.run()).ended, [{ id: q.id, state: "refused", reason: "the key may not write" }]);
    assert.deepEqual((await r.run()).ended, []);
  });

  it("keeps an unsaved change, delete and rename, and lands after a commit", async (t) => {
    const r = await rig(t, { "a.md": FULL, "b.md": FULL, "c.md": "c\n" });
    await r.v.put("a.md", small(FULL));
    await r.v.put("unrelated.md", "mine\n");
    const waiting = await change(r, FULL, FULL.replace("line 0010", "line bot"));
    const clean = await change(r, FULL, small(FULL, "bot"), "b.md");
    assert.deepEqual((await r.run()).landed, [clean.id]);
    assert.equal(await r.v.read("a.md"), small(FULL));
    assert.equal(await r.state(waiting), "waiting");
    await r.v.commit("a.md", small(FULL));
    assert.deepEqual((await r.run()).landed, [waiting.id]);
    assert.ok((await r.v.read("a.md")).includes("line bot") && (await r.v.read("a.md")).includes("line local"));
    assert.equal(await r.v.read("unrelated.md"), "mine\n");
    for (const spoil of [() => rm(join(r.v.root, "b.md")), () => rename(join(r.v.root, "b.md"), join(r.v.root, "renamed.md"))]) {
      const q = await create(r, `n${r.commits()}.md`);
      const e = await change(r, small(FULL, "bot"), small(FULL, "again"), "b.md");
      r.deps.afterStep = async (n) => void (n === 7 && (await spoil()));
      const report = await r.run();
      delete r.deps.afterStep;
      assert.deepEqual(report.landed, []);
      assert.equal(await r.state(q), "waiting");
      assert.equal(await r.state(e), "waiting");
      await assert.rejects(r.v.read("b.md"));
      r.v.git("checkout", "-q", "--", "b.md");
      await rm(join(r.v.root, "renamed.md"), { force: true });
      assert.equal((await r.run()).landed.length, 2);
      r.v.git("reset", "-q", "--hard", "HEAD~1");
    }
  });

  it("lands next time when main moved, and nothing on another branch", async (t) => {
    const r = await rig(t);
    const q = await create(r, "n.md");
    r.deps.afterStep = async (n) => void (n === 7 && (await r.v.commit("other.md", "x\n")));
    assert.deepEqual((await r.run()).landed, []);
    delete r.deps.afterStep;
    assert.deepEqual((await r.run()).landed, [q.id]);
    r.v.git("checkout", "-q", "-b", "side");
    const head = r.v.git("rev-parse", "main", "side");
    const second = await create(r, "m.md");
    assert.deepEqual((await r.run()).landed, []);
    assert.equal(r.v.git("rev-parse", "main", "side"), head);
    assert.equal(await r.state(second), "waiting");
  });

  it("does not land over a name that differs only in case", async (t) => {
    const r = await rig(t, { "a.md": FULL, "Notes/keep.md": "x\n" });
    const upper = await create(r, "Note.md");
    const clean = await create(r, "clean.md");
    r.deps.afterStep = async (n) => void (n === 7 && (await r.v.put("note.md", "mine\n")));
    assert.deepEqual((await r.run()).landed, []);
    delete r.deps.afterStep;
    assert.equal(await r.v.read("note.md"), "mine\n");
    const report = await r.run();
    assert.deepEqual(report.landed, [clean.id]);
    assert.equal(await r.state(upper), "conflict", (await r.reason(upper)) ?? "");
    assert.deepEqual(report.ended, [{ id: upper.id, state: "conflict", reason: "a name that differs only in case exists" }]);
    await r.v.put("Notes/Fresh/x.md", "x\n");
    const folder = await create(r, "Notes/fresh/y.md");
    await r.run();
    assert.equal(await r.state(folder), "conflict");
  });

  it("lands nothing over a note when git cannot list its folder", async (t) => {
    const r = await rig(t);
    const q = await create(r, "Notes/n.md");
    await r.v.commit("Notes/n.md", "mine\n");
    const head = r.v.git("rev-parse", "main");
    const bin = join(r.v.base, "bin");
    const mark = join(r.v.base, "reached");
    await mkdir(bin);
    const real = (await promisify(execFile)("sh", ["-c", "command -v git"])).stdout.trim();
    await writeFile(join(bin, "git"), `#!/bin/sh\nfor a; do [ "$a" = ls-tree ] && { : > '${mark}'; exit 128; }; done\nexec '${real}' "$@"\n`);
    await chmod(join(bin, "git"), 0o755);
    const path = process.env["PATH"] as string;
    process.env["PATH"] = `${bin}:${path}`;
    let outcome: string;
    try {
      outcome = await r.run().then(() => "the run finished", (e: Error) => e.message);
    } finally {
      process.env["PATH"] = path;
    }
    await readFile(mark);
    assert.equal(await r.v.read("Notes/n.md"), "mine\n");
    assert.equal(outcome, "git ls-tree failed");
    assert.equal(r.v.git("rev-parse", "main"), head);
    assert.deepEqual(await readdir(r.outbox), [requestFileName(q)]);
    await r.run();
    assert.equal(await r.state(q), "conflict", (await r.reason(q)) ?? "");
    assert.equal(await r.v.read("Notes/n.md"), "mine\n");
  });

  it("alerts at once, and once, when a full disk stops a landing half way", async (t) => {
    const r = await rig(t);
    const edit = await change(r, FULL, small(FULL, "bot"));
    const large = await create(r, "large.md", note(body(0, 2000)));
    const path = process.env["PATH"] as string;
    process.env["PATH"] = await fullDiskPath(r.v);
    try {
      assert.deepEqual((await r.run()).landed, []);
      assert.equal(await r.v.read("a.md"), small(FULL, "bot"));
      assert.equal(r.commits(), 0);
      assert.equal(r.alerts.length, 1, r.alerts.join("\n"));
      assert.match(r.alerts[0] as string, /stopped half way/);
      await r.run();
      assert.equal(r.alerts.length, 1, r.alerts.join("\n"));
    } finally {
      process.env["PATH"] = path;
    }
    for (const q of [edit, large]) assert.equal(await r.state(q), "waiting");
    await rm(join(r.v.root, ".git", "index.lock"), { force: true });
    await rm(join(r.v.root, "large.md"), { force: true });
    r.v.git("checkout", "-q", "HEAD", "--", "a.md");
    assert.deepEqual((await r.run()).landed, [edit.id, large.id]);
  });

  it("fails the run when the alert for a half-way stop is not sent, and sends it in a later run", async (t) => {
    const r = await rig(t);
    await change(r, FULL, small(FULL, "bot"));
    await create(r, "large.md", note(body(0, 2000)));
    const sends = r.deps.alert;
    r.deps.alert = async () => assert.fail("no alert program");
    const path = process.env["PATH"] as string;
    process.env["PATH"] = await fullDiskPath(r.v);
    try {
      await assert.rejects(r.run(), /stopped half way and the alert failed/);
    } finally {
      process.env["PATH"] = path;
    }
    await assert.rejects(r.run(), /the alert failed/);
    r.deps.alert = sends;
    await r.run();
    assert.equal(r.alerts.length, 1, r.alerts.join("\n"));
    assert.match(r.alerts[0] as string, /stopped half way/);
    await r.run();
    assert.equal(r.alerts.length, 1, r.alerts.join("\n"));
  });

  it("alerts for a landing that a dead run left behind, unless it is in main", async (t) => {
    const r = await rig(t);
    const mark = join(r.v.land, "half-way");
    await r.run();
    await writeFile(mark, r.v.git("rev-parse", "main").trim());
    await r.run();
    assert.deepEqual(r.alerts, []);
    await writeFile(mark, "1".repeat(40));
    await runOnce(r.deps, { dryRun: true });
    assert.deepEqual(r.alerts, []);
    await r.run();
    await r.run();
    assert.equal(r.alerts.length, 1, r.alerts.join("\n"));
    await assert.rejects(readFile(mark), { code: "ENOENT" });
  });

  it("lets a create wait on an uncommitted file while a clean path lands", async (t) => {
    const r = await rig(t);
    await r.v.put("n.md", "mine\n");
    const q = await create(r, "n.md");
    const clean = await create(r, "m.md");
    assert.deepEqual((await r.run()).landed, [clean.id]);
    assert.equal(await r.state(q), "waiting");
    assert.equal(await r.v.read("n.md"), "mine\n");
  });
});

describe("yes", () => {
  it("holds, shows, and lands exactly the shown text", async (t) => {
    const r = await rig(t);
    const q = await change(r, FULL, big(FULL));
    await r.run();
    assert.equal(await r.state(q), "held");
    assert.equal(r.commits(), 0);
    const { text, hash } = await r.show(q);
    assert.equal(text.split("\n")[0], SHOW_FIRST_LINE);
    await assert.rejects(approveGroup(r.deps, q.id, hash.replace(/./g, "0")));
    const later = await change(r, big(FULL), small(big(FULL), "later"), "a.md", q.id);
    await approveGroup(r.deps, q.id, hash);
    const after = await change(r, small(big(FULL), "later"), small(big(FULL), "last"), "a.md", later.id);
    assert.deepEqual((await r.run()).landed, [q.id]);
    assert.equal(r.main("a.md"), big(FULL));
    assert.equal(await r.state(later), "waiting");
    assert.deepEqual((await r.run()).landed, [later.id, after.id]);
  });

  it("holds again when the vault changed after the yes, and waits while the note is unsaved", async (t) => {
    const r = await rig(t);
    const q = await change(r, FULL, big(FULL));
    await r.run();
    await r.approve(q);
    await r.v.commit("a.md", small(FULL));
    assert.deepEqual((await r.run()).landed, []);
    assert.equal(await r.state(q), "held");
    await r.approve(q);
    await r.v.put("a.md", small(FULL, "unsaved"));
    const clean = await create(r, "n.md");
    assert.deepEqual((await r.run()).landed, [clean.id]);
    assert.equal(await r.state(q), "held");
    r.v.git("checkout", "-q", "--", "a.md");
    assert.deepEqual((await r.run()).landed, [q.id]);
  });

  it("rejects, lands nothing and ends what was built on it", async (t) => {
    const r = await rig(t);
    const q = await change(r, FULL, big(FULL));
    await r.run();
    const built = await change(r, big(FULL), small(big(FULL), "more"), "a.md", q.id);
    await rejectGroup(r.deps, q.id);
    const report = await r.run();
    assert.deepEqual(report.ended.map((e) => [e.id, e.state]), [[built.id, "conflict"]]);
    assert.equal(await r.state(q), "rejected");
    assert.equal(await r.state(built), "conflict");
    assert.equal(r.commits(), 0);
  });

  it("holds the third of three edits that together lose 45 percent, in one run and in three", async (t) => {
    const cut = (n: number): string => FULL.split("\n").filter((l) => !(l.startsWith("line ") && Number(l.slice(5, 9)) < n)).join("\n");
    for (const together of [true, false]) {
      const r = await rig(t);
      const sent: WriteRequest[] = [];
      for (const [from, to] of [[0, 15], [15, 30], [30, 45]] as const) {
        sent.push(await change(r, cut(from), cut(to), "a.md", sent.at(-1)?.id ?? null));
        if (!together) await r.run();
      }
      if (together) await r.run();
      assert.deepEqual(await Promise.all(sent.map((q) => r.state(q))), ["landed", "landed", "held"], String(together));
    }
  });

  it("shows the difference as lines and escapes what cannot be seen", async (t) => {
    const base = FULL.replace("line 0090", "line \u001b[2J\r\tend");
    const r = await rig(t, { "a.md": base });
    const q = await change(r, base, big(base).replace("\tend", "\u200b\u200f\ufe0f\u{e0141}\u3164\tend"));
    await r.run();
    assert.equal(await r.state(q), "held", (await r.reason(q)) ?? "");
    const { text } = await r.show(q);
    const lines = text.split("\n");
    assert.ok(lines.includes(`-line 0000 ${"x".repeat(90)}`), text);
    assert.ok(lines.includes(`+line \\u{1b}[2J\\u{d}\\u{200b}\\u{200f}\\u{fe0f}\\u{e0141}\\u{3164}\tend ${"x".repeat(90)}`), text);
    assert.ok(!text.includes("\\u{a}") && !text.includes("\\u{9}"));
    for (const hidden of ["\u001b", "\r", "\u200b", "\u200f", "\ufe0f", "\u{e0141}", "\u3164"]) assert.ok(!text.includes(hidden));
  });
});

const bothKeys = (r: Rig, over: Record<string, unknown> = {}) =>
  writeKeysRaw(
    r.keys,
    [KEY, "key-two"].map((keyId) => keyRecord(`token-${keyId}`, r.clock, { keyId, allowedCollections: ["luna"], writeCollections: ["luna"], ...(keyId === KEY ? over : {}) })),
  );

describe("a yes holds for the finished landing", () => {
  it("builds on one main per run, so a main that moves lands nothing unseen", async (t) => {
    const r = await rig(t);
    const q = await change(r, FULL, big(FULL));
    await r.run();
    await r.approve(q);
    r.deps.afterStep = async (n) => void (n === 4 && (await r.v.commit("a.md", small(FULL))));
    assert.deepEqual((await r.run()).landed, []);
    delete r.deps.afterStep;
    assert.equal(await r.v.read("a.md"), small(FULL));
    assert.deepEqual((await r.run()).landed, []);
    assert.equal(await r.state(q), "held");
  });

  it("holds the group again when a waiting write of its note would land before it", async (t) => {
    const r = await rig(t);
    const q = await r.send({ path: "a.md", base: FULL, result: big(FULL), seq: 1000 });
    await r.run();
    await r.approve(q);
    const earlier = await r.send({ path: "a.md", base: FULL, result: small(FULL, "early"), seq: 1 });
    assert.deepEqual((await r.run()).landed, [earlier.id]);
    assert.equal(await r.state(q), "held");
    assert.equal(r.main("a.md"), small(FULL, "early"));
    assert.equal((await openRecord(r.v.land, r.clock.now)).yeses().length, 0);
    await r.approve(q);
    assert.deepEqual((await r.run()).landed, [q.id]);
  });

  it("takes a group whole or not at all under the run limit", async (t) => {
    const r = await rig(t);
    const first = await r.send({ path: "a.md", base: FULL, result: big(FULL), seq: 1000 });
    const second = await r.send({ path: "a.md", base: big(FULL), result: small(big(FULL), "x"), after: first.id, seq: 1001 });
    await r.run();
    await r.approve(first);
    for (let i = 1; i <= 49; i++) await r.send({ action: "create", path: `n${i}.md`, result: note("new"), seq: i });
    assert.equal((await r.run()).landed.length, 49);
    assert.deepEqual([await r.state(first), await r.state(second)], ["held", "held"]);
    assert.deepEqual((await r.run()).landed, [first.id, second.id]);
  });

  it("lets a group larger than the run limit go alone", async (t) => {
    const r = await rig(t);
    await bothKeys(r);
    const sent = [await change(r, FULL, big(FULL))];
    let text = big(FULL);
    for (let i = 1; i <= 50; i++) {
      const next = small(big(FULL), `n${i}`);
      const result = i === 50 ? next.replaceAll(KEY, "key-two") : next;
      sent.push(await r.send({ keyId: i === 50 ? "key-two" : KEY, path: "a.md", base: text, result, after: (sent.at(-1) as WriteRequest).id }));
      text = result;
    }
    await r.run();
    await r.approve(sent[0] as WriteRequest);
    assert.equal((await r.run()).landed.length, 51);
  });

  it("reads the key again before it merges", async (t) => {
    const r = await rig(t);
    await bothKeys(r);
    const gone = await create(r, "gone.md");
    const kept = await r.send({ keyId: "key-two", action: "create", path: "kept.md", result: stamped("new\n", "key-two") });
    r.deps.afterStep = async (n) => void (n === 7 && (await bothKeys(r, { revoked: true })));
    const report = await r.run();
    delete r.deps.afterStep;
    assert.deepEqual(report.landed, []);
    assert.equal(r.commits(), 0);
    assert.deepEqual(report.ended, [{ id: gone.id, state: "refused", reason: "the key is revoked" }]);
    assert.equal(await r.state(kept), "waiting");
    assert.deepEqual((await r.run()).landed, [kept.id]);
  });

  it("shows each write of a group on its own, oldest first", async (t) => {
    const r = await rig(t);
    const passing = small(big(FULL), "passing");
    const first = await change(r, FULL, passing);
    await change(r, passing, big(FULL), "a.md", first.id);
    await r.run();
    const lines = (await r.show(first)).text.split("\n");
    const added = lines.indexOf(`+line passing ${"x".repeat(90)}`);
    const removed = lines.indexOf(`-line passing ${"x".repeat(90)}`);
    assert.ok(added > 0 && removed > added, lines.join("\n"));
  });

  it("gives no hash to approve when git cannot print the change", async (t) => {
    const r = await rig(t);
    const q = await change(r, FULL, big(FULL));
    await r.run();
    const bin = join(r.v.base, "bin");
    await mkdir(bin);
    const real = (await promisify(execFile)("sh", ["-c", "command -v git"])).stdout.trim();
    await writeFile(join(bin, "git"), `#!/bin/sh\nfor a; do [ "$a" = --no-textconv ] && exit 1; done\nexec '${real}' "$@"\n`);
    await chmod(join(bin, "git"), 0o755);
    const path = process.env["PATH"] as string;
    process.env["PATH"] = `${bin}:${path}`;
    try {
      await assert.rejects(showGroup(r.deps, q.id), /git log failed/);
    } finally {
      process.env["PATH"] = path;
    }
    assert.equal((await openRecord(r.v.land, r.clock.now)).shown(q.id), null);
  });

  it("refuses a merged note that is over the size limit", async (t) => {
    const base = note(body(0, 3000));
    const r = await rig(t, { "a.md": base });
    await r.v.commit("a.md", `${base}${body(5000, 6200)}\n`);
    const q = await change(r, base, base.replace("line 0000 ", `${body(7000, 8200)}\nline 0000 `));
    assert.deepEqual((await r.run()).landed, []);
    assert.equal(await r.state(q), "refused");
    assert.equal(await r.reason(q), "the note would exceed 512 KiB");
  });
});

describe("stopped runs", () => {
  it("loses nothing and lands nothing twice, wherever a run stops", async (t) => {
    for (let stop = 1; stop <= 9; stop++) {
      const r = await rig(t);
      const first = await change(r, FULL, small(FULL, "one"));
      const second = await change(r, small(FULL, "one"), small(FULL, "two"), "a.md", first.id);
      r.deps.afterStep = (n) => {
        if (n === stop) throw new Error("stop");
      };
      await assert.rejects(r.run(), /stop/, String(stop));
      delete r.deps.afterStep;
      await r.run();
      assert.equal(r.commits(), 2, String(stop));
      assert.equal((await openRecord(r.v.land, r.clock.now)).history().length, 2, String(stop));
      assert.deepEqual([await r.state(first), await r.state(second)], ["landed", "landed"], String(stop));
    }
  });

  it("counts a landing it had not recorded", async (t) => {
    const r = await rig(t);
    const cut = (n: number): string => FULL.split("\n").filter((l) => !(l.startsWith("line ") && Number(l.slice(5, 9)) < n)).join("\n");
    await change(r, FULL, cut(20));
    r.deps.afterStep = (n) => {
      if (n === 8) throw new Error("stop");
    };
    await assert.rejects(r.run(), /stop/);
    delete r.deps.afterStep;
    const more = await change(r, cut(20), cut(40));
    await r.run();
    assert.equal(await r.state(more), "held");
  });

  it("keeps a later write behind a held, a waiting and a conflicted one, also across a move", async (t) => {
    const r = await rig(t, { "a.md": FULL, "b.md": FULL, "c.md": FULL });
    const held = await change(r, FULL, big(FULL));
    await r.v.put("b.md", small(FULL));
    const waitingMove = await move(r, "b.md", "b2.md", FULL);
    const clash = await change(r, "other\n", note("y"), "c.md");
    await r.run();
    const afterHeld = await change(r, big(FULL), small(big(FULL), "x"), "a.md", held.id);
    const afterWaiting = await change(r, FULL, small(FULL, "x"), "b2.md", waitingMove.id);
    const afterClash = await change(r, note("y"), note("z"), "c.md", clash.id);
    await r.run();
    assert.deepEqual(await Promise.all([afterHeld, afterWaiting, afterClash].map((q) => r.state(q))), ["held", "waiting", "conflict"]);
    r.v.git("checkout", "-q", "--", "b.md");
    await r.run();
    assert.deepEqual([await r.state(waitingMove), await r.state(afterWaiting)], ["landed", "landed"]);
  });
});

describe("limits and alerts", () => {
  it("has saved the run before it calls the alert program", async (t) => {
    const r = await rig(t);
    const q = await create(r, "hot.md");
    const seen: (WriteState | undefined)[] = [];
    r.deps.alert = async () => void seen.push(await r.state(q));
    await r.run();
    assert.deepEqual(seen, ["held"]);
  });

  it("sends one text without paths for several holds, and another only for a new group", async (t) => {
    const r = await rig(t, { "a.md": FULL, "secretname.md": FULL });
    const one = await change(r, FULL, big(FULL));
    await change(r, FULL, big(FULL), "secretname.md");
    r.deps.alert = async () => {
      throw new Error("down");
    };
    await r.run();
    r.deps.alert = async (text) => void r.alerts.push(text);
    await r.run();
    assert.equal(r.alerts.length, 1);
    assert.match(r.alerts[0] as string, /^luna-land \d{4}-\d\d-\d\dT[0-9:.]+Z: writes wait for a yes\./);
    assert.ok(r.alerts[0]?.includes(one.id) && !r.alerts[0].includes("secretname") && !r.alerts[0].includes(".md"));
    await change(r, big(FULL), small(big(FULL), "x"), "a.md", one.id);
    await r.run();
    assert.equal(r.alerts.length, 1);
    await r.approve(one);
    await r.v.commit("a.md", small(FULL));
    await r.run();
    assert.equal(r.alerts.length, 2);
  });

  it("alerts once per write after 30 minutes of waiting, and list_writes gives the reason", async (t) => {
    const r = await rig(t);
    r.v.git("checkout", "-q", "-b", "side");
    const q = await create(r, "n.md");
    await r.run();
    assert.equal(r.alerts.length, 0);
    r.clock.advance(31 * MINUTE);
    await r.run();
    await r.run();
    assert.equal(r.alerts.length, 1);
    assert.ok(r.alerts[0]?.includes(q.id) && r.alerts[0].includes("not on main"));
    const seen = await createOutbox(r.outbox, join(r.v.land, "states.json"), r.clock.now).states(KEY);
    assert.equal(seen[0]?.reason, "the vault is not on main");
  });

  it("alerts for an approved write that cannot land, and not for one that waits for its yes", async (t) => {
    const r = await rig(t);
    const q = await change(r, FULL, big(FULL));
    await r.run();
    r.clock.advance(31 * MINUTE);
    await r.run();
    assert.equal(r.alerts.length, 1);
    await r.approve(q);
    r.v.git("checkout", "-q", "-b", "side");
    await r.run();
    await r.run();
    assert.equal(await r.state(q), "held");
    assert.equal(r.alerts.length, 2);
    assert.ok(r.alerts[1]?.includes(q.id) && r.alerts[1].includes("not on main"));
    r.v.git("checkout", "-q", "main");
    assert.deepEqual((await r.run()).landed, [q.id]);
  });

  it("sends one alert for all waiting writes and saves the marks after each sent alert", async (t) => {
    const r = await rig(t);
    const held = await change(r, FULL, big(FULL));
    r.deps.alert = async () => {
      throw new Error("down");
    };
    await r.run();
    r.v.git("checkout", "-q", "-b", "side");
    const one = await create(r, "n.md");
    const two = await create(r, "m.md");
    r.clock.advance(31 * MINUTE);
    const due: boolean[] = [];
    r.deps.alert = async (text) => {
      r.alerts.push(text);
      due.push((await openRecord(r.v.land, r.clock.now)).alertDue("group", held.id));
    };
    await r.run();
    assert.equal(r.alerts.length, 2, r.alerts.join("\n"));
    assert.ok(r.alerts[1]?.includes(one.id) && r.alerts[1].includes(two.id));
    assert.deepEqual(due, [true, false]);
    await r.run();
    assert.equal(r.alerts.length, 2);
  });

  it("lands old requests first and then judges the age", async (t) => {
    const r = await rig(t);
    await create(r, "n.md");
    r.clock.advance(300 * MINUTE);
    assert.equal((await r.run()).landed.length, 1);
    assert.equal(r.alerts.length, 0);
  });

  it("shows the job's reasons through the service", async (t) => {
    const w = await makeWorld(t);
    const { token, keyId } = await w.mint({ collections: ["luna"], writeCollections: ["luna"] });
    await withScanConfig(w.deps.roots.get("luna") as string);
    const sent = await w.ops("create_note", { path: "30-Resources/n.md", content: "hello\n" }, token);
    assert.equal(sent.status, 200, JSON.stringify(sent.body));
    const made = await openRecord(w.landDir, w.clock.now);
    await made.takeIn(w.outboxDir);
    const [only] = made.live();
    made.setState((only as WriteRequest).id, "conflict", "the note changed in the vault");
    await made.save();
    const reply = await w.ops("list_writes", {}, token);
    assert.equal(reply.body.result.writes[0].reason, "the note changed in the vault");
    assert.equal((only as WriteRequest).keyId, keyId);
  });

  it("makes the 51st write of a run wait", async (t) => {
    const r = await rig(t);
    const sent: WriteRequest[] = [];
    for (let i = 0; i <= 50; i++) sent.push(await create(r, `n${i}.md`));
    assert.equal((await r.run()).landed.length, 50);
    assert.equal(await r.state(sent[50] as WriteRequest), "waiting");
    assert.deepEqual((await r.run()).landed, [sent[50]?.id]);
  });

  it("refuses the 51st held write of a key and keeps clean paths landing", async (t) => {
    const r = await rig(t, { "a.md": FULL });
    const first = await change(r, FULL, big(FULL));
    let last = first;
    const sent: WriteRequest[] = [first];
    for (let i = 1; i <= 50; i++) {
      last = await change(r, big(FULL), small(big(FULL), `n${i}`), "a.md", last.id);
      sent.push(last);
    }
    await r.run();
    assert.equal(await r.state(sent[49] as WriteRequest), "held");
    assert.equal(await r.state(last), "refused");
    const clean = await create(r, "clean.md");
    assert.deepEqual((await r.run()).landed, [clean.id]);
  });

  it("changes no file in a dry run", async (t) => {
    const r = await rig(t);
    await change(r, FULL, small(FULL, "bot"));
    const report = await runOnce(r.deps, { dryRun: true });
    assert.equal(report.landed.length, 1);
    await assert.rejects(readdir(r.v.land));
    assert.equal(r.commits(), 0);
    assert.equal((await readdir(r.outbox)).length, 1);
  });

  it("says not now while the vault is locked, and waits for its own lock", async (t) => {
    const r = await rig(t);
    const q = await create(r, "n.md");
    const holder = spawn("flock", [join(r.v.root, ".git", "vault-writer.lock"), "cat"], { stdio: ["pipe", "pipe", "inherit"] });
    holder.stdin.write("x\n");
    await new Promise((done) => holder.stdout.once("data", done));
    const report = await r.run();
    holder.stdin.end();
    assert.deepEqual(report.landed, []);
    assert.match(report.waiting[0]?.reason ?? "", /busy/);
    assert.deepEqual((await r.run()).landed, [q.id]);
    let listed = false;
    let pending: Promise<unknown> = Promise.resolve();
    await withLandLock(r.v.land, async () => {
      pending = showGroup(r.deps, "none").then(
        () => undefined,
        () => {
          listed = true;
        },
      );
      await listGroups(r.deps);
      assert.equal(listed, false);
    });
    await pending;
    assert.equal(listed, true);
  });
});

describe("the command", () => {
  it("lands with the vault known from the qmd config and calls the alert program", async (t) => {
    const r = await rig(t);
    const config = join(r.v.base, "index.yml");
    await writeFile(config, `collections:\n  luna:\n    path: ${r.v.root}\n    pattern: "**/*.md"\n`);
    const sink = join(r.v.base, "sink.sh");
    const log = join(r.v.base, "alerts.log");
    await writeFile(sink, `#!/bin/sh\nprintf '%s\\n' "$1" >>"${log}"\n`);
    await chmod(sink, 0o755);
    await change(r, FULL, big(FULL));
    const env = { ...process.env, QMD_CONFIG_FILE: config, LUNA_MCP_OUTBOX_DIR: r.outbox, LUNA_LAND_DIR: r.v.land, LUNA_MCP_KEYS_FILE: r.keys, LUNA_LAND_ALERT_CMD: sink };
    await writeKeysRaw(r.keys, [keyRecord("token", makeClock(), { keyId: KEY, allowedCollections: ["luna"], writeCollections: ["luna"] })]);
    await mkdir(r.v.land, { recursive: true });
    await writeFile(join(r.v.land, "failed"), "");
    const cli = fileURLToPath(new URL("../src/cli/land.js", import.meta.url));
    const run = await promisify(execFile)(process.execPath, [cli, "run"], { env });
    assert.match(run.stdout, /"held"/);
    assert.match(await readFile(log, "utf8"), /wait for a yes/);
    await assert.rejects(readFile(join(r.v.land, "failed")));
    const listed = await promisify(execFile)(process.execPath, [cli, "list"], { env });
    assert.match(listed.stdout, /1 group\(s\) wait for a yes/);
  });
});
