import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdir, readdir, rename, rm, stat, symlink, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { describe, it, type TestContext } from "node:test";
import { openRecord, withLandLock, yesHash, LockBusy, MAX_REQUEST_BYTES, type Landed } from "../src/land/record.js";
import { requestFileName, type WriteRequest } from "../src/outbox.js";
import { makeClock, scratch, type Clock } from "./helpers.js";

const HOUR = 3600_000;

interface Rig {
  outbox: string;
  dir: string;
  clock: Clock;
  seq: number;
}

async function rig(t: TestContext): Promise<Rig> {
  const base = await scratch(t);
  const outbox = join(base, "outbox");
  await mkdir(outbox);
  return { outbox, dir: join(base, "land"), clock: makeClock(), seq: 0 };
}

function request(r: Rig, over: Partial<WriteRequest> = {}): WriteRequest {
  r.seq++;
  return { v: 2, seq: r.seq, id: randomUUID(), keyId: "key-one", agent: null, action: "change", path: "a.md", from: null, base: "old\n", result: "new\n", after: null, at: new Date(r.clock.now()).toISOString(), ...over };
}

async function drop(r: Rig, q: WriteRequest): Promise<WriteRequest> {
  await writeFile(join(r.outbox, requestFileName(q)), JSON.stringify(q));
  return q;
}

async function open(r: Rig) {
  const record = await openRecord(r.dir, r.clock.now);
  await record.takeIn(r.outbox);
  return record;
}

const landed = (q: WriteRequest): Landed => ({ requestId: q.id, at: 0, path: q.path, from: q.from, before: q.base, after: q.result, yes: false });

describe("taking requests in", () => {
  it("refuses a file that is malformed, too large, misnamed or no regular file", async (t) => {
    const r = await rig(t);
    const bad: WriteRequest[] = [request(r), request(r), request(r), request(r), request(r), request(r), request(r)];
    const [garbage, unknown, large, seq, id, broken, link] = bad as [WriteRequest, WriteRequest, WriteRequest, WriteRequest, WriteRequest, WriteRequest, WriteRequest];
    await writeFile(join(r.outbox, requestFileName(garbage)), "{");
    await writeFile(join(r.outbox, requestFileName(unknown)), JSON.stringify({ ...unknown, extra: 1 }));
    await writeFile(join(r.outbox, requestFileName(large)), JSON.stringify({ ...large, result: "x".repeat(MAX_REQUEST_BYTES) }));
    await writeFile(join(r.outbox, requestFileName(seq)), JSON.stringify({ ...seq, seq: 999 }));
    await writeFile(join(r.outbox, requestFileName(id)), JSON.stringify({ ...id, id: randomUUID() }));
    await writeFile(join(r.outbox, requestFileName(broken)), JSON.stringify({ ...broken, id: `${broken.id}\n` }));
    await writeFile(join(r.dir, "..", "target.json"), JSON.stringify(link));
    await symlink(join(r.dir, "..", "target.json"), join(r.outbox, requestFileName(link)));
    const record = await open(r);
    for (const q of bad) assert.equal(record.row(q.id)?.state, "refused", JSON.stringify(record.row(q.id)));
    assert.deepEqual(record.live(), []);
    assert.equal(record.row(unknown.id)?.keyId, "key-one");
  });

  it("temp files are not taken in, and the renamed file is taken in next time", async (t) => {
    const r = await rig(t);
    const q = request(r);
    await writeFile(join(r.outbox, `.tmp-${q.id}`), JSON.stringify(q));
    const first = await open(r);
    assert.deepEqual(first.live(), []);
    await first.save();
    await rename(join(r.outbox, `.tmp-${q.id}`), join(r.outbox, requestFileName(q)));
    assert.deepEqual((await open(r)).live(), [q]);
  });

  it("does not read a request again once it is taken in", async (t) => {
    const r = await rig(t);
    const q = await drop(r, request(r));
    await (await open(r)).save();
    await drop(r, { ...q, result: "other\n" });
    assert.deepEqual((await open(r)).live(), [q]);
  });
});

describe("groups and yes", () => {
  it("joins two held requests that a move connects", async (t) => {
    const r = await rig(t);
    const move = await drop(r, request(r, { action: "move", path: "b.md", from: "a.md" }));
    const edit = await drop(r, request(r, { path: "B.md" }));
    const other = await drop(r, request(r, { path: "c.md" }));
    const record = await open(r);
    for (const q of [move, edit, other]) record.setState(q.id, "held", "why");
    assert.deepEqual(record.groups().map((g) => g.requestIds), [[move.id, edit.id], [other.id]]);
    assert.equal(record.groups()[0]?.id, move.id);
  });

  it("hashes the same texts alike whatever the order of the paths", () => {
    assert.equal(yesHash(["1"], { a: "x", b: null }), yesHash(["1"], { b: null, a: "x" }));
    assert.notEqual(yesHash(["1"], { a: "x" }), yesHash(["1"], { a: "y" }));
  });

  it("sets the writes that came after the yes back to waiting", async (t) => {
    const r = await rig(t);
    const first = await drop(r, request(r));
    const later = await drop(r, request(r));
    const record = await open(r);
    record.setState(first.id, "held", "why");
    record.setState(later.id, "held", "why");
    record.approve({ groupId: first.id, requestIds: [first.id], blobs: {}, hash: "h" });
    assert.equal(record.row(first.id)?.state, "held");
    assert.equal(record.row(later.id)?.state, "waiting");
    await record.save();
    assert.equal((await openRecord(r.dir, r.clock.now)).yeses().length, 1);
  });

  it("keeps the two kinds of alert apart, and a dropped yes clears the group's", async (t) => {
    const r = await rig(t);
    const q = await drop(r, request(r));
    const record = await open(r);
    record.markAlerted("waiting", q.id);
    assert.equal(record.alertDue("group", q.id), true);
    record.markAlerted("group", q.id);
    record.dropYes(q.id);
    assert.equal(record.alertDue("group", q.id), true);
    assert.equal(record.alertDue("waiting", q.id), false);
  });
});

describe("history and saving", () => {
  it("finishes a placed list after a restart and forgets it after 24 hours", async (t) => {
    const r = await rig(t);
    const done = await drop(r, request(r));
    const not = await drop(r, request(r, { path: "b.md" }));
    const first = await open(r);
    first.setPlaced([landed(done), landed(not)]);
    await first.save();
    const second = await openRecord(r.dir, r.clock.now);
    second.recordLanded(new Set([done.id]));
    assert.deepEqual(second.history().map((w) => w.requestId), [done.id]);
    assert.equal(second.row(done.id)?.state, "landed");
    assert.equal(second.row(not.id)?.state, "waiting");
    assert.deepEqual(second.pending(), []);
    await second.save();
    r.clock.advance(23 * HOUR);
    assert.equal((await openRecord(r.dir, r.clock.now)).history().length, 1);
    r.clock.advance(2 * HOUR);
    assert.equal((await openRecord(r.dir, r.clock.now)).history().length, 0);
  });

  it("saves through a temporary file, mode 0600", async (t) => {
    const r = await rig(t);
    await drop(r, request(r));
    await (await open(r)).save();
    for (const name of ["states.json", "record.json"]) assert.equal((await stat(join(r.dir, name))).mode & 0o777, 0o600);
    assert.deepEqual((await readdir(r.dir)).sort(), ["record.json", "states.json", "store"]);
  });

  it("drops ended states after 7 days and keeps rejected texts for 30", async (t) => {
    const r = await rig(t);
    const live = await drop(r, request(r));
    const gone = await drop(r, request(r, { path: "b.md" }));
    const first = await open(r);
    first.setState(gone.id, "rejected", "rejected");
    await first.save();
    await rename(join(r.outbox, requestFileName(gone)), join(r.outbox, "..", "removed"));
    r.clock.advance(8 * 24 * HOUR);
    const second = await open(r);
    await second.save();
    assert.equal(second.row(gone.id), undefined);
    assert.equal(second.row(live.id)?.state, "waiting");
    assert.deepEqual((await readdir(join(r.dir, "store"))).sort(), [requestFileName(live), requestFileName(gone)].sort());
    r.clock.advance(23 * 24 * HOUR);
    await (await open(r)).save();
    assert.deepEqual(await readdir(join(r.dir, "store")), [requestFileName(live)]);
  });

  it("lets a second holder of the lock wait and then fail", async (t) => {
    const r = await rig(t);
    await withLandLock(r.dir, async () => {
      await assert.rejects(withLandLock(r.dir, async () => undefined, 1), LockBusy);
    });
    assert.equal(await withLandLock(r.dir, async () => 7), 7);
  });
});

describe("a save that stops half way", () => {
  it("takes a write in the history as landed when its state was not saved", async (t) => {
    const r = await rig(t);
    const q = await drop(r, request(r));
    const first = await open(r);
    first.setPlaced([landed(q)]);
    await first.save();
    const second = await open(r);
    second.recordLanded(new Set([q.id]));
    await mkdir(join(r.dir, "states.json.tmp"));
    await assert.rejects(second.save());
    await rm(join(r.dir, "states.json.tmp"), { recursive: true });
    const third = await open(r);
    assert.equal(third.row(q.id)?.state, "landed");
    assert.deepEqual(third.live(), []);
    assert.equal(third.history().length, 1);
  });

  it("keeps the stored request until both files are written", async (t) => {
    const r = await rig(t);
    const q = await drop(r, request(r));
    await (await open(r)).save();
    const second = await open(r);
    second.setState(q.id, "conflict", "why");
    await mkdir(join(r.dir, "record.json.tmp"));
    await assert.rejects(second.save());
    await rm(join(r.dir, "record.json.tmp"), { recursive: true });
    const third = await open(r);
    assert.equal(third.row(q.id)?.state, "waiting");
    assert.deepEqual(third.live(), [q]);
  });
});
