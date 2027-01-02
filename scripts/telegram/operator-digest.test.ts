// Promise: two feed runs and a handover cannot turn one chief digest into repeated operator messages.
import { expect, test } from "bun:test";
import { execFileSync } from "node:child_process";
import { appendFileSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { needRows } from "../state/import-work.mjs";
import { sentAlone } from "./operator-digest";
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

const listed = (f: ReturnType<typeof fixture>, text: string, arrived: { kind?: string; text?: string; at?: number } | null) => {
  f.target(first);
  execFileSync("node", [join(import.meta.dir, "../state/tests/status-fixture.mjs"), f.d, "work"]);
  mkdirSync(join(f.d, "consoles"), { recursive: true });
  const now = Date.now(), note = join(f.d, "consoles/needs-you-sent.jsonl"), sent = join(f.d, "sent-ledger.jsonl");
  writeFileSync(note, JSON.stringify({ no: "1", text, at: now }) + "\n");
  if (arrived) writeFileSync(sent, "broken\n" + JSON.stringify({ at: new Date(arrived.at ?? now).toISOString(), message_id: 9, chat: -7, kind: arrived.kind ?? "chief-ask", text: arrived.text ?? `Needs you 1: ${text}` }) + "\n");
  return { note, sent };
};
const swap = "**Swap the account** on both computers.";
const both = [[555, "Needs you\n1. Swap the account\n2. Try the new command"]] as [number, string][];

test("a listed question is known by its number and its whole title", () => {
  using f = fixture();
  const sent = [["7", "**Use port 8080?** It is free."], ["8", "Close ACME-1234 and look at docs/notes.md?"], ["9", "May agents read this folder and that one ".repeat(12).trim()], ["10", "Restart the server after the backup?"]];
  const rows = (file: string, of: (no: string, text: string) => object) => writeFileSync(join(f.d, file), sent.map(([no, text]) => JSON.stringify(of(no, text)) + "\n").join(""));
  mkdirSync(join(f.d, "consoles"));
  rows("consoles/needs-you-sent.jsonl", (no, text) => ({ no, text, at: 5 }));
  rows("sent-ledger.jsonl", (no, text) => ({ kind: "chief-ask", at: "2026-01-01T00:00:00Z", text: `Needs you ${no}: ${text}` }));
  const known = sentAlone(f.d), list = needRows("## Now\n" + sent.map(([no, text]) => `${no}. ${text}`).join("\n")) as { data: { no: string; text: string } }[];
  expect(list.map((r) => known(r.data.no, r.data.text))).toEqual([true, true, true, true]);
  for (const [no, title] of [["7", "Use port 80?"], ["10", "Restart the server?"], ["8", "Use port 8080?"], ["7", ""]]) expect(known(no, title)).toBe(false);
});

test("a listed question that went out on its own is not sent again, also when those records are gone later", async () => {
  for (const before of ["", "(1/2) ", "(the group did not take this)\n"]) {
    using f = fixture();
    const { note, sent } = listed(f, swap, { text: `${before}Needs you 1: ${swap}` });
    f.run();
    await f.flush();
    rmSync(note);
    rmSync(sent);
    f.run();
    await f.flush();
    expect(f.seen).toEqual([[555, "Needs you\n1. Try the new command"]]);
  }
});

test("a listed question that was handed over but never arrived is still sent", async () => {
  for (const arrived of [null, { at: Date.now() - 3_600_000 }, { kind: "chief-reply" }, { text: "Needs you 2: Try the new command" }, { text: 'Needs you: read "Needs you 1: Swap the account"' }]) {
    using f = fixture();
    listed(f, swap, arrived);
    f.run();
    await f.flush();
    expect(f.seen).toEqual(both);
  }
});

test("a listed question is still sent when another one went out under its number, or a record cannot be read", async () => {
  for (const broken of [null, "note", "sent"] as const) {
    using f = fixture();
    const files = listed(f, broken ? swap : "May we buy a printer?", {});
    if (broken) { rmSync(files[broken]); mkdirSync(files[broken]); }
    f.run();
    if (broken) rmSync(files[broken], { recursive: true });
    await f.flush();
    expect(f.seen).toEqual(both);
  }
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

const later = (f: ReturnType<typeof fixture>, days: number) => {
  const dir = join(f.d, "consoles"), name = readdirSync(dir).find((n) => /^operator-digest-\w+\.json$/.test(n))!;
  const state = JSON.parse(readFileSync(join(dir, name), "utf8"));
  for (const s of Object.values(state.sent) as { last: number }[]) s.last -= days * 86_400_000;
  writeFileSync(join(dir, name), JSON.stringify(state));
};

test("a question that is not answered comes again after 1, 2, 4 and then every 7 days, and stops when it is closed", async () => {
  using f = fixture();
  f.target(first);
  f.step("o1", "Choose a date");
  f.run();
  await f.flush();
  f.run();
  for (const days of [1, 2, 4, 7, 7, 7, 7]) {
    const before = f.seen.length;
    later(f, days - 0.1);
    f.run();
    await f.flush();
    expect(f.seen).toHaveLength(before);
    later(f, 0.1);
    f.run();
    f.run();
    await f.flush();
    f.run();
    await f.flush();
    expect(f.seen.slice(before)).toEqual([[555, "Needs you\nStill open\n1. Choose a date"]]);
  }
  f.step("o2", "Approve access");
  later(f, 7);
  f.run();
  await f.flush();
  expect(f.seen.at(-1)).toEqual([555, "Needs you\n1. Approve access\nStill open\n2. Choose a date"]);
  const sent = f.seen.length;
  f.add({ op: "close", ref: "o1" });
  f.add({ op: "close", ref: "o2" });
  later(f, 30);
  f.run();
  await f.flush();
  expect(f.seen).toHaveLength(sent);
});

test("a question that left the list and came back is repeated again", async () => {
  using f = fixture();
  f.target(first);
  f.step("o1", "Choose a date");
  f.run();
  await f.flush();
  f.run();
  later(f, 1);
  f.run();
  await f.flush();
  const ticket = (category: string) => writeFileSync(join(f.home, "ACME-1.md"), `---\nkey: "ACME-1"\nstatus: "${category}"\nstatusCategory: "${category}"\n---\n`);
  ticket("Done");
  f.run();
  f.run();
  ticket("To Do");
  f.run();
  await f.flush();
  expect(f.seen).toHaveLength(2);
  later(f, 1);
  f.run();
  await f.flush();
  expect(f.seen).toHaveLength(3);
});

test("a question delivered before the repeats existed waits a day from the first run", async () => {
  using f = fixture();
  f.target(first);
  f.step("o1", "Choose a date");
  f.run();
  await f.flush();
  f.run();
  const dir = join(f.d, "consoles"), file = join(dir, readdirSync(dir).find((n) => /^operator-digest-\w+\.json$/.test(n))!);
  const { delivered } = JSON.parse(readFileSync(file, "utf8"));
  writeFileSync(file, JSON.stringify({ delivered }));
  f.run();
  await f.flush();
  expect(f.seen).toHaveLength(1);
  later(f, 1);
  f.run();
  await f.flush();
  expect(f.seen.at(1)).toEqual([555, "Needs you\nStill open\n1. Choose a date"]);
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
