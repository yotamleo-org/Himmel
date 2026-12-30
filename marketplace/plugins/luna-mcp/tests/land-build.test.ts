import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdir, symlink, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { describe, it, type TestContext } from "node:test";
import { buildLanding, checkLanding, gitEnv, LandFault, openLandRepo, type Item, type Judge, type Landing, type LandRepo } from "../src/land/build.js";
import type { WriteRequest, WriteState } from "../src/outbox.js";
import { put } from "./helpers.js";
import { makeVault, request, type Vault } from "./land-helpers.js";

const lines = (...parts: string[]): string => `${parts.join("\n")}\n`;
const NOTE = lines("one", "-", "two", "-", "three", "-", "four", "-", "five", "-", "six", "-", "seven");
const FIRST = NOTE.replace("one", "ONE");
const SECOND = FIRST.replace("four", "FOUR");
const THIRD = SECOND.replace("seven", "SEVEN");

const pass = (): Judge => async () => null;
const judging = (verdicts: Record<string, "held" | "refused">) => (): Judge => async (item) => {
  const state = verdicts[item.request.path];
  return state ? { state, reason: "why" } : null;
};

interface Rig {
  v: Vault;
  repo: LandRepo;
}

async function rig(t: TestContext, notes: Record<string, string> = { "a.md": NOTE }): Promise<Rig> {
  const v = await makeVault(t, notes);
  return { v, repo: await openLandRepo(v.land, v.root) };
}

const items = (requests: readonly WriteRequest[], modes: Record<string, Item["mode"]> = {}): Item[] =>
  requests.map((r) => ({ request: r, mode: modes[r.id] ?? "go", reason: null }));

const build = (r: Rig, requests: readonly WriteRequest[], modes: Record<string, Item["mode"]> = {}, judge: () => Judge = pass, states = new Map<string, WriteState>()): Promise<Landing> =>
  buildLanding(r.repo, items(requests, modes), states, judge);

const inRepo = (r: Rig, ...args: string[]): string => execFileSync("git", ["-C", r.repo.path, ...args], { env: gitEnv(), encoding: "utf8" });

const change = (base: string, result: string, path = "a.md", after: string | null = null): WriteRequest => request({ path, base, result, after });
const create = (path: string, result = "new\n", after: string | null = null): WriteRequest => request({ action: "create", path, result, after });
const move = (from: string, path: string, base: string, after: string | null = null): WriteRequest => request({ action: "move", from, path, base, result: base, after });

describe("one commit per write", () => {
  it("gives three writes three commits, one merge and a clean revert, unsigned", async (t) => {
    const r = await rig(t);
    const home = join(r.v.base, "home");
    await put(home, ".gitconfig", "[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = /bin/false\n");
    const before = process.env["HOME"];
    t.after(() => {
      process.env["HOME"] = before;
    });
    process.env["HOME"] = home;
    const one = request({ base: NOTE, result: FIRST, agent: "Sebas" });
    const two = create("b.md");
    const three = create("c/d.md");
    const landing = await build(r, [one, two, three]);
    const commit = landing.commit as string;
    assert.equal(inRepo(r, "rev-list", "--count", `${landing.base}..${commit}`).trim(), "4");
    assert.equal(inRepo(r, "log", "-1", "--format=%s %P", commit).trim().startsWith("land: 3 notes from Grok "), true);
    assert.equal(inRepo(r, "log", "--format=%an|%cn|%G?", `${landing.base}..${commit}^2`).trim().split("\n").at(-1), "Grok (Sebas) via luna-mcp|luna-land|N");
    assert.equal(inRepo(r, "rev-parse", "refs/heads/landing").trim(), commit);
    r.v.git("fetch", "-q", r.repo.path, "landing");
    r.v.git("merge", "-q", "--ff-only", commit);
    r.v.git("revert", "--no-edit", "-m", "1", commit);
    assert.equal(r.v.git("rev-parse", "HEAD^{tree}"), r.v.git("rev-parse", `${landing.base}^{tree}`));
  });

  it("merges another line and reports the same line as a conflict", async (t) => {
    const r = await rig(t);
    await r.v.commit("a.md", NOTE.replace("seven", "local"));
    const landing = await build(r, [change(NOTE, FIRST)]);
    assert.equal(landing.blobs["a.md"], NOTE.replace("one", "ONE").replace("seven", "local"));
    const same = change(NOTE, NOTE.replace("seven", "bot"));
    assert.equal((await build(r, [same])).ended.get(same.id)?.state, "conflict");
  });

  it("refuses a changed source, a taken target and a gone note", async (t) => {
    const r = await rig(t, { "a.md": NOTE, "Taken.md": "x\n" });
    const stale = move("a.md", "moved.md", "other\n");
    const taken = create("Taken.md");
    const cased = create("taken.md");
    const gone = change("x\n", "y\n", "none.md");
    const landing = await build(r, [stale, taken, cased, gone]);
    for (const q of [stale, taken, cased, gone]) assert.equal(landing.ended.get(q.id)?.state, "conflict", q.path);
    assert.equal(landing.commit, null);
  });

  it("sees a note in a folder whose name git could read as a pattern", async (t) => {
    const folders = ["sp ace", "st*r", "br[1]", "q?", ":colon", ":(glob)", "back\\slash", "-dash", "\u05d0\u05d1", "Cafe\u0301", "deep/er"];
    const r = await rig(t, Object.fromEntries(folders.map((f) => [`${f}/x.md`, NOTE])));
    const taken = folders.map((f) => create(`${f}/x.md`));
    const edits = folders.map((f) => change(NOTE, FIRST, `${f}/x.md`));
    const landing = await build(r, [...taken, ...edits]);
    for (const q of taken) assert.deepEqual(landing.ended.get(q.id), { state: "conflict", reason: "the target already exists" }, q.path);
    assert.deepEqual(landing.placed.map((p) => p.requestId), edits.map((q) => q.id));
  });

  it("puts two notes in a new folder where a moved note was", async (t) => {
    const r = await rig(t);
    const away = move("a.md", "b.md", NOTE);
    const one = create("a.md/one.md", "1\n", away.id);
    const two = create("a.md/two.md", "2\n", away.id);
    const landing = await build(r, [away, one, two]);
    assert.deepEqual(landing.placed.map((p) => p.requestId), [away.id, one.id, two.id]);
  });

  it("takes two names of one run that differ only in case or in accent form as one", async (t) => {
    const r = await rig(t, { "a.md": NOTE, "Cafe\u0301/x.md": "x\n" });
    const first = create("New/a.md");
    const second = create("new/b.md");
    const upper = create("X.md");
    const onto = move("a.md", "x.md", NOTE);
    const accent = create("Caf\u00e9/y.md");
    const landing = await build(r, [first, second, upper, onto, accent]);
    assert.deepEqual(landing.placed.map((p) => p.requestId), [first.id, upper.id]);
    for (const q of [second, onto, accent]) assert.equal(landing.ended.get(q.id)?.state, "conflict", q.path);
  });

  it("places the clean write beside a conflicting, a held, a waiting and a refused one", async (t) => {
    const r = await rig(t, { "a.md": NOTE, "plain.md": "x\n" });
    const clash = change("other\n", "y\n", "plain.md");
    const held = create("held.md");
    const waiting = create("waiting.md");
    const refused = create("plain.md/under.md");
    const clean = create("clean.md");
    const landing = await build(r, [clash, held, waiting, refused, clean], { [waiting.id]: "wait" }, judging({ "held.md": "held" }));
    assert.deepEqual(landing.placed.map((p) => p.requestId), [clean.id]);
    assert.equal(landing.ended.get(clash.id)?.state, "conflict");
    assert.equal(landing.ended.get(held.id)?.state, "held");
    assert.equal(landing.ended.get(refused.id)?.state, "refused");
    assert.ok(landing.waits.has(waiting.id));
  });
});

describe("chains", () => {
  it("applies two and three edits of one note, with and without a change in the vault", async (t) => {
    const r = await rig(t);
    const chain = (): WriteRequest[] => {
      const one = change(NOTE, FIRST);
      const two = change(FIRST, SECOND, "a.md", one.id);
      return [one, two, change(SECOND, THIRD, "a.md", two.id)];
    };
    assert.equal((await build(r, chain().slice(0, 2))).blobs["a.md"], SECOND);
    assert.equal((await build(r, chain())).blobs["a.md"], THIRD);
    await r.v.commit("a.md", NOTE.replace("two", "local"));
    assert.equal((await build(r, chain())).blobs["a.md"], THIRD.replace("two", "local"));
    const one = change(NOTE, NOTE.replace("six", "bot"));
    const two = change(NOTE.replace("six", "bot"), NOTE.replace("six", "bot again"), "a.md", one.id);
    assert.equal((await build(r, [one, two])).blobs["a.md"], NOTE.replace("two", "local").replace("six", "bot again"));
    await r.v.commit("a.md", NOTE.replace("six", "local"));
    const landing = await build(r, [one, two]);
    assert.deepEqual([landing.ended.get(one.id)?.state, landing.ended.get(two.id)?.state], ["conflict", "conflict"]);
  });

  it("applies create, move and edit in one run, and a new note where a move left", async (t) => {
    const r = await rig(t);
    const made = create("n.md", "made\n");
    const moved = move("n.md", "m.md", "made\n", made.id);
    const edited = change("made\n", "edited\n", "m.md", moved.id);
    const away = move("a.md", "b.md", NOTE);
    const fresh = create("a.md", "fresh\n", away.id);
    const landing = await build(r, [made, moved, edited, away, fresh]);
    assert.equal(landing.placed.length, 5);
    assert.deepEqual(landing.blobs, { "n.md": null, "m.md": "edited\n", "a.md": "fresh\n", "b.md": NOTE });
    assert.equal(inRepo(r, "ls-tree", "-r", "--name-only", landing.commit as string).split("\n").includes("n.md"), false);
  });

  it("makes a later write follow a held, a waiting and a dead one", async (t) => {
    const r = await rig(t, { "a.md": NOTE, "b.md": NOTE, "c.md": NOTE });
    const heldMove = move("a.md", "a2.md", NOTE);
    const waitingMove = move("b.md", "b2.md", NOTE);
    const dead = change("other\n", "x\n", "c.md");
    const afterHeld = change(NOTE, FIRST, "a2.md", heldMove.id);
    const afterWaiting = change(NOTE, FIRST, "b2.md", waitingMove.id);
    const afterDead = change("x\n", "y\n", "c.md", dead.id);
    const landing = await build(r, [heldMove, waitingMove, dead, afterHeld, afterWaiting, afterDead], { [waitingMove.id]: "wait" }, judging({ "a2.md": "held" }));
    assert.equal(landing.commit, null);
    assert.deepEqual(landing.ended.get(afterHeld.id), { state: "held", reason: `follows ${heldMove.id}` });
    assert.ok(landing.waits.has(afterWaiting.id));
    assert.equal(landing.ended.get(afterDead.id)?.state, "conflict");
  });

  it("places what waited before, and makes a write wait behind an approved one", async (t) => {
    const r = await rig(t);
    const one = change(NOTE, FIRST);
    const two = change(FIRST, SECOND, "a.md", one.id);
    assert.equal((await build(r, [one], {}, pass, new Map([[one.id, "waiting"]]))).placed.length, 1);
    const landing = await build(r, [one, two], { [one.id]: "approved" });
    assert.deepEqual(landing.placed.map((p) => [p.requestId, p.yes]), [[one.id, true]]);
    assert.ok(landing.waits.has(two.id));
  });
});

describe("what reaches the tree", () => {
  it("takes no configuration or attributes from beside the request files", async (t) => {
    const r = await rig(t);
    await writeFile(join(r.v.base, "config"), "[core]\n\tautocrlf = true\n");
    await writeFile(join(r.v.base, ".gitattributes"), "*.md filter=evil\n");
    const landing = await build(r, [change(NOTE, FIRST)]);
    assert.equal(inRepo(r, "cat-file", "blob", `${landing.commit}:a.md`), FIRST);
  });

  it("finds what a hand-made commit may not hold", async (t) => {
    const r = await rig(t, { "a.md": NOTE });
    const by = async (path: string, make: (file: string) => Promise<void>, over: Partial<WriteRequest> = {}): Promise<{ landing: Landing; q: WriteRequest }> => {
      const base = r.v.git("rev-parse", "HEAD").trim();
      await make(join(r.v.root, path));
      r.v.git("add", "-A");
      r.v.git("commit", "-q", "-m", path);
      const commit = r.v.git("rev-parse", "HEAD").trim();
      r.v.git("reset", "-q", "--hard", base);
      return { landing: { commit, base, placed: [], ended: new Map(), waits: new Map(), blobs: {} }, q: request({ path, result: "x\n", ...over }) };
    };
    const text = await by("b.txt", (f) => writeFile(f, "x\n"));
    const link = await by("l.md", (f) => symlink("a.md", f));
    const exec = await by("e.md", (f) => writeFile(f, "x\n", { mode: 0o755 }));
    const deletion = await by("a.md", async (f) => (await import("node:fs/promises")).rm(f));
    for (const { landing, q } of [text, link, exec, deletion]) assert.deepEqual(await checkLanding(r.repo, landing, [q]), [q.id], q.path);
    await assert.rejects(checkLanding(r.repo, text.landing, [request({ path: "other.md", result: "x\n" })]), LandFault);
  });

  it("edits and moves a note whose working file has CRLF ends", async (t) => {
    const r = await rig(t, { "a.md": NOTE, "b.md": NOTE });
    const crlf = NOTE.replace(/\n/g, "\r\n");
    await r.v.commit("a.md", crlf);
    await r.v.commit("b.md", crlf);
    const edit = change(crlf, FIRST);
    const moved = move("b.md", "c.md", crlf);
    const landing = await build(r, [edit, { ...moved, result: NOTE }]);
    assert.equal(landing.placed.length, 2);
    assert.equal(landing.blobs["a.md"], FIRST);
  });
});

describe("the vault as it is found", () => {
  it("does not merge into a note that is no longer valid text", async (t) => {
    const r = await rig(t);
    await writeFile(join(r.v.root, "a.md"), Buffer.concat([Buffer.from(FIRST), Buffer.from([0xff, 0x0a])]));
    r.v.git("commit", "-q", "-am", "bytes");
    const q = change(NOTE, NOTE.replace("seven", "SEVEN"));
    const landing = await build(r, [q]);
    assert.equal(landing.commit, null);
    assert.deepEqual(landing.ended.get(q.id), { state: "conflict", reason: "the note in the vault is not valid text" });
  });

  it("merges into a note that holds a written replacement character", async (t) => {
    const r = await rig(t);
    const marked = NOTE.replace("four", "four \ufffd");
    await r.v.commit("a.md", marked);
    const landing = await build(r, [change(NOTE, NOTE.replace("seven", "SEVEN"))]);
    assert.ok(landing.commit);
    assert.equal(inRepo(r, "show", `${landing.commit}:a.md`), marked.replace("seven", "SEVEN"));
  });

  it("finishes a setup of its repository that stopped half way", async (t) => {
    const v = await makeVault(t, { "a.md": NOTE });
    await mkdir(v.land, { recursive: true });
    execFileSync("git", ["init", "-q", "--bare", "--initial-branch=main", join(v.land, "repo.git")]);
    await writeFile(join(v.land, "repo.git", "config.lock"), "");
    const repo = await openLandRepo(v.land, v.root);
    assert.ok((await build({ v, repo }, [change(NOTE, FIRST)])).commit);
  });
});
