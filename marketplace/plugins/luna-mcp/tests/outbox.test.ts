import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdir, readdir, readFile, rm, stat, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { describe, it, type TestContext } from "node:test";
import { createOutbox, MAX_OUTBOX_BYTES, REQUEST_FILE, requestFileName, WriteRequestSchema, type Outbox, type StateRow, type WriteRequest, type WriteState } from "../src/outbox.js";
import { makeClock, scratch, type Clock } from "./helpers.js";

interface Rig {
  dir: string;
  stateFile: string;
  clock: Clock;
  outbox: Outbox;
}

async function rig(t: TestContext): Promise<Rig> {
  const base = await scratch(t);
  const dir = join(base, "outbox");
  const stateFile = join(base, "land", "states.json");
  const clock = makeClock();
  return { dir, stateFile, clock, outbox: createOutbox(dir, stateFile, clock.now) };
}

type Input = Parameters<Outbox["put"]>[0];

const input = (over: Partial<Input> = {}): Input => ({
  id: randomUUID(),
  keyId: "key-one",
  agent: null,
  action: "change",
  path: "a.md",
  from: null,
  base: "old\n",
  result: "new\n",
  after: null,
  ...over,
});

const row = (r: WriteRequest, state: WriteState, reason: string | null = null): StateRow => ({
  id: r.id, keyId: r.keyId, seq: r.seq, path: r.path, from: r.from, after: r.after, state, reason, at: r.at,
});

async function writeRows(file: string, rows: StateRow[]): Promise<void> {
  await mkdir(join(file, ".."), { recursive: true });
  await writeFile(file, JSON.stringify({ v: 1, rows }));
}

describe("outbox", () => {
  it("writes one 0600 file per request, named by sequence and id", async (t) => {
    const r = await rig(t);
    const put = await r.outbox.put(input({ agent: "Sebas" }));
    const names = await readdir(r.dir);
    assert.deepEqual(names, [requestFileName(put)]);
    assert.match(names[0] as string, REQUEST_FILE);
    assert.equal((await stat(join(r.dir, names[0] as string))).mode & 0o777, 0o600);
    assert.deepEqual(WriteRequestSchema.parse(JSON.parse(await readFile(join(r.dir, names[0] as string), "utf8"))), put);
    assert.equal(put.seq, r.clock.now() * 1000);
  });

  it("a leftover temp file is ignored", async (t) => {
    const r = await rig(t);
    await mkdir(r.dir, { recursive: true });
    await writeFile(join(r.dir, `.tmp-${randomUUID()}`), '{"v":1,"seq":');
    assert.deepEqual(await r.outbox.live("key-one"), []);
    assert.deepEqual(await r.outbox.states("key-one"), []);
    await r.outbox.put(input());
    assert.equal((await r.outbox.live("key-one")).length, 1);
  });

  it("seq rises across a restart and after the outbox was emptied", async (t) => {
    const r = await rig(t);
    const first = await r.outbox.put(input());
    const second = await r.outbox.put(input());
    assert.ok(second.seq > first.seq);
    r.clock.advance(-3600_000);
    const third = await createOutbox(r.dir, r.stateFile, r.clock.now).put(input());
    assert.ok(third.seq > second.seq);
    await writeRows(r.stateFile, [row(third, "landed")]);
    await rm(r.dir, { recursive: true });
    const fourth = await createOutbox(r.dir, r.stateFile, r.clock.now).put(input());
    assert.ok(fourth.seq > third.seq);
  });

  it("a request without a row is waiting", async (t) => {
    const r = await rig(t);
    const put = await r.outbox.put(input());
    assert.deepEqual(await r.outbox.current("key-one", "a.md"), { path: "a.md", text: "new\n", id: put.id, state: "waiting", at: put.at });
    assert.deepEqual(await r.outbox.states("key-one"), [row(put, "waiting")]);
    await writeRows(r.stateFile, [row(put, "held", "asks for a yes")]);
    assert.equal((await r.outbox.live("key-one"))[0]?.state, "held");
    assert.deepEqual(await r.outbox.states("key-one"), [row(put, "held", "asks for a yes")]);
  });

  it("a dead version and all built on it disappear", async (t) => {
    const r = await rig(t);
    for (const state of ["conflict", "refused", "rejected"] as const) {
      const path = `${state}.md`;
      const first = await r.outbox.put(input({ path, result: "1\n" }));
      const second = await r.outbox.put(input({ path, result: "2\n", after: first.id }));
      const third = await r.outbox.put(input({ path, result: "3\n", after: second.id }));
      assert.equal(((await r.outbox.current("key-one", path)) as { text: string }).text, "3\n");
      await writeRows(r.stateFile, [row(second, state)]);
      assert.equal(((await r.outbox.current("key-one", path)) as { text: string }).text, "1\n", state);
      await writeRows(r.stateFile, [row(first, state)]);
      assert.equal(await r.outbox.current("key-one", path), null, state);
      assert.ok(third.id);
    }
  });

  it("a live move makes the old path absent", async (t) => {
    const r = await rig(t);
    const move = await r.outbox.put(input({ action: "move", path: "b.md", from: "a.md", result: "moved\n" }));
    assert.equal(await r.outbox.current("key-one", "a.md"), "absent");
    assert.equal((await r.outbox.view("key-one")).gone.get("a.md"), move.id);
    assert.deepEqual((await r.outbox.live("key-one")).map((n) => n.path), ["b.md"]);
    await r.outbox.put(input({ action: "create", path: "a.md", base: null, result: "fresh\n", after: move.id }));
    assert.equal(((await r.outbox.current("key-one", "a.md")) as { text: string }).text, "fresh\n");
    await writeRows(r.stateFile, [row(move, "rejected")]);
    assert.equal(await r.outbox.current("key-one", "a.md"), null);
    assert.deepEqual(await r.outbox.live("key-one"), []);
  });

  it("has no room once the live requests pass its limit", async (t) => {
    const r = await rig(t);
    const small = createOutbox(r.dir, r.stateFile, r.clock.now, 2000);
    const big = (): Input => input({ result: "x".repeat(700) });
    assert.equal(await small.hasRoom(big()), true);
    const first = await small.put(big());
    const second = await small.put(big());
    assert.equal(await small.hasRoom(big()), false);
    await writeRows(r.stateFile, [row(first, "held")]);
    assert.equal(await small.hasRoom(big()), false);
    await writeRows(r.stateFile, [row(first, "landed"), row(second, "refused")]);
    assert.equal(await small.hasRoom(big()), true);
  });

  it("another key sees nothing", async (t) => {
    const r = await rig(t);
    await r.outbox.put(input());
    await r.outbox.put(input({ action: "move", path: "c.md", from: "d.md" }));
    assert.deepEqual(await r.outbox.live("key-two"), []);
    assert.deepEqual(await r.outbox.states("key-two"), []);
    assert.equal(await r.outbox.current("key-two", "a.md"), null);
    assert.equal(await r.outbox.current("key-two", "d.md"), null);
  });
});

describe("the size limit", () => {
  it("holds the held writes of one key with old and new text at the note limit, and no more", () => {
    assert.equal(MAX_OUTBOX_BYTES, 50 * 2 * 512 * 1024);
  });
});
