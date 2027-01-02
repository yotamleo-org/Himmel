import { expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ingestUpdates, loadOffset, makeAllow } from "./poller";
import { SEEN_DAYS, SEEN_MAX, readSeen, rememberSeen, seenRows, seenText } from "./seen";

const NOW = Math.floor(Date.now() / 1000) - 60;
const ME = { id: 7, first_name: "Jonas", username: "jonas_pay" };
const STRANGER = { id: 8, first_name: "Ben", last_name: "Ui", username: "ben_ui" };
const root = () => mkdtempSync(join(tmpdir(), "seen-"));
const dm = (update_id: number, from: object & { id: number }, text = "hello", date = NOW) => ({ update_id, message: { message_id: update_id, chat: { id: from.id, type: "private" }, from, text, date } });
const group = (update_id: number, id: number, title: string, from: object, date = NOW) => ({ update_id, message: { message_id: update_id, chat: { id, type: "supergroup", title }, from, text: "hello", date } });
const access = { allowFrom: ["7"], groups: { "-1001": {} } };

test("a person and a group the bot does not answer are remembered and still get nothing", async () => {
  const r = root();
  await ingestUpdates(r, [dm(1, STRANGER, "my secret words"), group(2, -1002, "Holiday plans", STRANGER), dm(3, ME)], makeAllow(access));
  const inbound = readFileSync(join(r, "inbound.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l));
  expect(inbound.map((i) => i.from)).toEqual([7]);
  const rows = seenRows(readSeen(r), access);
  expect(rows.people).toEqual([
    { id: 7, name: "Jonas", username: "jonas_pay", at: NOW, allowed: true },
    { id: 8, name: "Ben Ui", username: "ben_ui", at: NOW, allowed: false },
  ]);
  expect(rows.groups).toEqual([{ id: -1002, name: "Holiday plans", at: NOW, allowed: false }]);
  const file = join(r, "seen.json");
  expect(readFileSync(file, "utf8")).not.toContain("secret");
  expect(statSync(file).mode & 0o777).toBe(0o600);
});

test("a list that cannot be written does not stop the messages", async () => {
  const r = root();
  mkdirSync(join(r, "seen.json"));
  await ingestUpdates(r, [dm(1, ME)], makeAllow(access));
  expect(existsSync(join(r, "inbound.jsonl"))).toBe(true);
  expect(await loadOffset(r)).toBe(2);
});

test("the list stays short and forgets who wrote long ago; a new name replaces the old one", async () => {
  const r = root();
  await rememberSeen(r, [group(1, -1009, "Old group", STRANGER)]);
  const later = NOW + SEEN_DAYS * 86_400 + 1;
  expect(readSeen(r).groups.map((g) => g.id)).toEqual([-1009]);
  expect(readSeen(r, later)).toEqual({ people: [], groups: [] });
  await rememberSeen(r, [dm(2, ME, "x", later)], later);
  expect(readFileSync(join(r, "seen.json"), "utf8")).not.toContain("Old group");
  await rememberSeen(r, Array.from({ length: SEEN_MAX + 5 }, (_, i) => dm(10 + i, { id: 100 + i, first_name: `P${i}` }, "x", later + 1 + i)));
  expect(readSeen(r).people.length).toBe(SEEN_MAX);
  await rememberSeen(r, [dm(99, { ...STRANGER, first_name: "Benno" }, "x", later + 500)]);
  expect(readSeen(r).people.filter((p) => p.id === 8).map((p) => p.name)).toEqual(["Benno Ui"]);
});

test("bots and forwards of a channel are no people, and a name cannot break the list", async () => {
  const r = root();
  const forward = group(2, -1003, "News", { id: 777000, first_name: "Telegram" });
  await rememberSeen(r, [dm(1, { id: 5, first_name: "Helper", is_bot: true } as any), { ...forward, message: { ...forward.message, is_automatic_forward: true } }]);
  expect(readSeen(r)).toEqual({ people: [], groups: [] });
  await rememberSeen(r, [dm(3, { id: 6, first_name: `a\n\u001b[31mallowed\u202e${"x".repeat(200)}` })]);
  const text = seenText(seenRows(readSeen(r), access));
  expect(text.split("\n").length).toBe(4);
  expect(text).not.toMatch(/[\u001b\u202e]/);
  expect(readSeen(r).people[0]!.name.length).toBeLessThanOrEqual(64);
});

test("a public group keeps its user name", async () => {
  const r = root();
  const g = group(1, -1005, "Help", STRANGER);
  await rememberSeen(r, [{ ...g, message: { ...g.message, chat: { ...g.message.chat, username: "help_room" } } }]);
  expect(readSeen(r).groups).toEqual([{ id: -1005, name: "Help", username: "help_room", at: NOW }]);
});

test("a broken list counts as empty", () => {
  const r = root();
  writeFileSync(join(r, "seen.json"), "{");
  expect(readSeen(r)).toEqual({ people: [], groups: [] });
});
