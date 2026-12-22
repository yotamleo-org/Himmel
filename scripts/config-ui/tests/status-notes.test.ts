// Promise: every page counts the same open entries, and a read that fails never passes for an empty bell.
import { test, expect, afterEach } from "bun:test";
import { loadNeeds, openNotes } from "../public/status-notes.js";
import fixture from "./fixtures/status-model.json";

const { notes, asks } = fixture.model;
const KEY = "himmel-status-notes";
const store = (value: string | null) => ({ getItem: (k: string) => (k === KEY ? value : null) });
const ids = (list: { id: string }[]) => list.map((n) => n.id);

const realFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = realFetch; });
const answer = (reply: () => Promise<Response>) => {
  const asked: { url: string; init?: RequestInit }[] = [];
  globalThis.fetch = ((url: string, init?: RequestInit) => { asked.push({ url, init }); return reply(); }) as typeof fetch;
  return asked;
};

test("a resolved entry returns when its text changes", () => {
  const [first, ...rest] = notes;
  const kept = store(JSON.stringify({ [first.id]: { text: first.text, ts: 1 } }));
  expect(ids(openNotes(notes, kept))).toEqual(ids(rest));
  const changed = [{ ...first, text: "2 open pull requests have failing checks", n: 2 }, ...rest];
  expect(ids(openNotes(changed, kept))).toEqual(ids(notes));
});

test("without a readable record of resolved entries, every entry is open", () => {
  const blocked = { getItem: () => { throw new Error("storage is blocked"); } };
  for (const s of [store(null), store("not json"), store("null"), store('{"failing-checks":null}'), blocked, null]) expect(ids(openNotes(notes, s))).toEqual(ids(notes));
});

test("a failed read gives null", async () => {
  answer(() => Promise.reject(new TypeError("server unreachable")));
  expect(await loadNeeds("token")).toBeNull();
  for (const bad of [new Response("unauthorized", { status: 401 }), new Response("not json"), Response.json({ needs: { count: 3 } }), Response.json(null)]) {
    answer(async () => bad);
    expect(await loadNeeds("token")).toBeNull();
  }
});

test("a good read gives the entries, with the token in a header only", async () => {
  const asked = answer(async () => Response.json({ notes, asks }));
  expect(await loadNeeds("token")).toEqual({ notes, asks });
  expect(asked).toEqual([{ url: "/api/status?part=needs", init: { headers: { "X-Himmel-Token": "token" }, cache: "no-store" } }]);
});
