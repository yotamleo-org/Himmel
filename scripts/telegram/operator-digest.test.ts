// Promise: two feed runs and a handover cannot turn one chief digest into repeated operator messages.
import { expect, test } from "bun:test";
import { execFileSync } from "node:child_process";
import { appendFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { flushOutboxes } from "./poller";

const first = "11111111-1111-4111-8111-111111111111";
const second = "22222222-2222-4222-8222-222222222222";

function fixture() {
  const d = mkdtempSync(join(tmpdir(), "digest-"));
  const home = join(d, "home");
  mkdirSync(home);
  const ledger = join(d, "owed.jsonl");
  const add = (data: object) => appendFileSync(ledger, JSON.stringify(data) + "\n");
  const step = (id: string, todo: string, chief = "current", actor = "operator") => add({
    op: "add", id, chief, key: "ACME-" + id.slice(1), kind: "step", actor, text: "Question",
    action: "next-step", next_action: todo, capability: "own-account", due: "2026-03-01",
  });
  const target = (threadId: string, id = "current") => writeFileSync(join(d, "chief-target.json"), JSON.stringify({
    v: 1, chiefs: { [id]: { state: "active", primary: true, threadId } },
  }));
  const access = join(d, "access.json");
  writeFileSync(access, JSON.stringify({ allowFrom: ["555"] }));
  const run = (bucket = d) => {
    const result = Bun.spawnSync([process.execPath, "--no-env-file", join(import.meta.dir, "operator-digest.ts"), bucket], {
      env: { HOME: home, HIMMEL_TMP_ROOT: d, HIMMEL_STATE_DB_DIR: join(d, "db"), JIRA_PROJECT_KEY: "ACME",
        PATH: process.env.PATH, BRIDGE_ROOT: d, CP_STATE_DIR: d, TELEGRAM_ACCESS_PATH: access, HIMMEL_CONFIG_DIR: d, HIMMEL_JIRA_MIRROR: home },
    });
    if (result.exitCode) throw new Error(result.stderr.toString());
  };
  const seen: [number, string][] = [];
  const flush = () => flushOutboxes(d, async (chat, text) => { seen.push([chat, text]); return seen.length; });
  return { d, home, add, step, target, run, flush, seen, [Symbol.dispose]: () => rmSync(d, { recursive: true, force: true }) };
}

test("the active chief batches ready steps once across feed restarts and handover", async () => {
  using f = fixture();
  const { home, add, step, target, run, flush, seen } = f;
  step("o1", "Choose a date");
  step("o2", "Approve access");
  step("o3", "Worker request", "current", "worker");
  step("o4", "");
  step("o5", "Already closed");
  add({ op: "close", ref: "o5" });
  step("o9", "Already resolved");
  writeFileSync(join(home, "ACME-9.md"), '---\nkey: "ACME-9"\nstatus: "Done"\nstatusCategory: "Done"\n---\n');
  for (const id of ["o6", "o7"]) add({ op: "add", id, actor: "operator", action: "notify", event: "operator-digest", source_id: "o1", kind: "ruling" });
  run();
  await flush();
  expect(seen).toHaveLength(0);
  target(first);
  run();
  run();
  await flush();
  target(second);
  run();
  run();
  await flush();
  expect(seen).toEqual([[555, "Needs you\n1. Choose a date\n2. Approve access"]]);
  step("o8", "Choose a time");
  run();
  await flush();
  expect(seen.at(1)).toEqual([555, "Needs you\n1. Choose a time"]);
  step("o10", "long question ".repeat(300));
  run();
  run();
  await flush();
  expect(seen.slice(2)).toEqual([[555, "Needs you\nSee Needs you on Status for 1 more."]]);
});

test("only Now titles from an imported list reach the operator, even with ready ledger steps", async () => {
  using f = fixture();
  f.target(first);
  f.step("o1", "Off the list");
  execFileSync("node", [join(import.meta.dir, "../state/tests/status-fixture.mjs"), f.d, "work"]);
  f.run();
  await f.flush();
  f.run();
  await f.flush();
  const other = join(f.d, "another-bucket");
  mkdirSync(other);
  f.run(other);
  await f.flush();
  expect(f.seen).toEqual([[555, "Needs you\n1. Swap the account\n2. Try the new command"]]);
});

const DAY_MS = 86_400_000;
const sentRow = (text: string, kind = "chief-ask", at = Date.now()) => JSON.stringify({ at: new Date(at).toISOString(), message_id: 9, chat: -7, kind, text }) + "\n";
const listed = (f: ReturnType<typeof fixture>) => {
  f.target(first);
  execFileSync("node", [join(import.meta.dir, "../state/tests/status-fixture.mjs"), f.d, "work"]);
  return join(f.d, "sent-ledger.jsonl");
};

test("a listed question that went out on its own is not sent again, also when that record is gone later", async () => {
  using f = fixture();
  const sent = listed(f);
  writeFileSync(sent, "broken\n" + sentRow("(1/2) Needs you 1: **Swap the account** on both computers."));
  f.run();
  await f.flush();
  rmSync(sent);
  f.run();
  await f.flush();
  expect(f.seen).toEqual([[555, "Needs you\n1. Try the new command"]]);
});

test("a listed question is still sent when only another one, an old one or a quote went out under its number", async () => {
  using f = fixture();
  writeFileSync(listed(f), sentRow("Needs you 1: May we buy a printer?") + sentRow("Needs you 2: Try the new command", "chief-ask", Date.now() - 2 * DAY_MS) + sentRow("Needs you 2: Try the new command", "chief-reply"));
  f.run();
  await f.flush();
  expect(f.seen).toEqual([[555, "Needs you\n1. Swap the account\n2. Try the new command"]]);
});

test("a record of sent messages that cannot be read holds no question back", async () => {
  using f = fixture();
  const sent = listed(f);
  mkdirSync(sent);
  f.run();
  rmSync(sent, { recursive: true });
  await f.flush();
  expect(f.seen).toEqual([[555, "Needs you\n1. Swap the account\n2. Try the new command"]]);
});

test("a new chief sends an unsent inherited step without repeating a delivered one", async () => {
  using f = fixture();
  f.target(first, "chief-epoch17");
  f.step("o1", "Choose a date", "epoch-16");
  f.run();
  await f.flush();
  f.step("o2", "Choose a time", "chief-epoch17");
  f.target(second, "chief-epoch18");
  f.run();
  f.run();
  await f.flush();
  expect(f.seen).toEqual([[555, "Needs you\n1. Choose a date"], [555, "Needs you\n1. Choose a time"]]);
});

test("replacing a delivered step does not send its new wording", async () => {
  using f = fixture();
  f.target(first);
  f.step("o1", "Choose a date");
  f.run();
  await f.flush();
  f.step("o2", "Pick a day");
  f.add({ op: "close", ref: "o1", superseded_by: "o2" });
  f.run();
  f.run();
  await f.flush();
  expect(f.seen).toEqual([[555, "Needs you\n1. Choose a date"]]);
});

test("the digest keeps a time offset and drops the project ticket", async () => {
  using f = fixture();
  f.target(first);
  f.step("o1", "ACME-1 Set the time zone to UTC-5");
  f.run();
  await f.flush();
  expect(f.seen).toEqual([[555, "Needs you\n1. Set the time zone to UTC-5"]]);
});

test("a ticket alone does not send an empty notification", async () => {
  using f = fixture();
  f.target(first);
  f.step("o1", "ACME-1");
  f.run();
  await f.flush();
  expect(f.seen).toEqual([]);
});

test("a ticket alone does not hide or misnumber later steps", async () => {
  using f = fixture();
  f.target(first);
  f.step("o1", "ACME-1");
  f.step("o2", "Choose a date");
  f.run();
  await f.flush();
  f.run();
  await f.flush();
  expect(f.seen).toEqual([[555, "Needs you\n1. Choose a date"]]);
});

test("the number and closing line cannot push a digest into a second message", async () => {
  using f = fixture();
  f.target(first);
  f.step("o1", "word ".repeat(597) + "end");
  f.step("o2", "Another question");
  f.run();
  await f.flush();
  expect(f.seen).toEqual([[555, "Needs you\nSee Needs you on Status for 2 more."]]);
});

test("an unreadable ticket copy does not close a ready step", async () => {
  using f = fixture();
  f.target(first);
  f.step("o1", "Choose a date");
  writeFileSync(join(f.home, "ACME-1.md"), "incomplete");
  f.run();
  await f.flush();
  expect(f.seen).toEqual([[555, "Needs you\n1. Choose a date"]]);
});
