// Promise: every ticket shows what its agents have used so far, the same for every provider, and the tickets plus "no ticket" add up to the day's total.
import { afterEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Database } from "bun:sqlite";
import { buildT3Section, readT3Turns } from "../cost";
import { NO_TICKET, collectTicketUse, readTicketUse, ticketNamer, useFile } from "../ticket-use";

const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const DAY = "2026-11-24";
const NOW = Date.parse(`${DAY}T20:00:00.000Z`);
type Act = [type: string, field: string, text: string, at?: string];
type Turn = { id: string; thread: string; driver: string; model?: string; at: string; tokens?: number; acts?: Act[]; said?: string; open?: boolean };

function station(titles: Record<string, string>) {
  const dir = mkdtempSync(join(tmpdir(), "ticket-use-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  mkdirSync(join(dir, "t3", "userdata"), { recursive: true });
  const file = join(dir, "t3", "userdata", "statev2.sqlite");
  const db = new Database(file);
  db.exec(`CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, thread_id TEXT, provider_thread_id TEXT, run_attempt_id TEXT, started_at TEXT, completed_at TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, title TEXT);
    CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, provider_session_id TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT PRIMARY KEY, model TEXT);
    CREATE TABLE orchestration_v2_projection_run_attempts (attempt_id TEXT PRIMARY KEY, run_id TEXT);
    CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_turn_items (run_id TEXT, provider_turn_id TEXT, ordinal INTEGER, type TEXT, updated_at TEXT, payload_json TEXT, inline_work_output INTEGER NOT NULL DEFAULT 0);
    CREATE INDEX items_by_run ON orchestration_v2_projection_turn_items(run_id, ordinal) WHERE inline_work_output >= 0;`);
  for (const [id, title] of Object.entries(titles)) db.run("INSERT INTO orchestration_v2_projection_threads VALUES (?,?)", [id, title]);
  const add = (t: Turn) => {
    const usage = t.tokens ? { usageStatus: "complete", inputTokens: t.tokens, cachedInputTokens: 0, cacheCreationTokens: 0, outputTokens: 0 } : { usageStatus: "unavailable" };
    db.run("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?,?,?,?,?,?,?)", [t.id, t.thread, null, `a-${t.id}`, t.at, t.open ? null : t.at, JSON.stringify({ nativeTurnRef: { driver: t.driver }, model: t.model, turnTokenUsage: usage })]);
    db.run("INSERT INTO orchestration_v2_projection_run_attempts VALUES (?,?)", [`a-${t.id}`, `r-${t.id}`]);
    const item = (turn: string | null, n: number, [type, field, text, at]: Act) =>
      db.run("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?,0)", [`r-${t.id}`, turn, n, type, t.at, JSON.stringify({ [field]: text, startedAt: at ?? t.at, output: "ACME-999 stands only in an answer" })]);
    if (t.said) item(null, 0, ["user_message", "text", t.said]);
    (t.acts ?? []).forEach((a, i) => item(t.id, i + 1, a));
  };
  cleanups.push(() => db.close());
  return { add, db, env: { T3CODE_HOME: join(dir, "t3"), HIMMEL_USAGE_STORE: join(dir, "usage"), HOME: dir, TZ: "UTC", JIRA_PROJECT_KEY: "ACME" } };
}
const run = (text: string, at?: string): Act => ["command_execution", "input", text, at];
const at = (time: string) => `${DAY}T${time}:00.000Z`;

test("every provider's turn goes to the ticket its thread named last, and tickets plus no ticket are the day's total", () => {
  const { add, env } = station({ desk: "A desk", codex: "Reader ACME-7", agy: "Look around" });
  add({ id: "1", thread: "desk", driver: "claudeAgent", model: "claude-opus-5-6", at: at("08:00"), tokens: 1_000_000, acts: [run("cd /work/ACME-1/wt"), run("git log --grep ACME-2"), run("cd /work/ACME-1/wt # ACME-3"), run("ls")] });
  add({ id: "2", thread: "desk", driver: "claudeAgent", model: "claude-opus-5-6", at: at("09:00"), tokens: 400_000 });
  add({ id: "3", thread: "codex", driver: "codex", model: "gpt-6.2-sol", at: at("09:10"), tokens: 2_000_000, acts: [run("git diff")] });
  add({ id: "4", thread: "agy", driver: "antigravity", model: "gemini-4-carbon", at: at("09:20"), tokens: 500_000, acts: [run("ls")] });
  add({ id: "5", thread: "agy", driver: "antigravity", model: "gemini-4-carbon", at: at("09:30"), tokens: 500_000, said: "Please read ACME-4", acts: [["file_change", "fileName", "/work/a.ts"]] });
  expect(collectTicketUse(env, Infinity, NOW).state).toBe("ok");
  const { rows, tickets } = readTicketUse(env)!;
  const day = buildT3Section(readT3Turns(env), DAY);
  expect(rows.reduce((a, r) => a + r.usd, 0)).toBeCloseTo(day.full!, 4);
  expect(Object.fromEntries([...tickets].map(([k, t]) => [k, Math.round(t.tokens)]))).toEqual({ "ACME-1": 1_150_000, "ACME-2": 250_000, "ACME-7": 2_000_000, "ACME-4": 500_000 });
  expect(rows.filter((r) => r.ticket === NO_TICKET).map((r) => [r.provider, r.tokens])).toEqual([["antigravity", 500_000]]);
});

test("a turn without a price or without reported use is counted as that, never as 0 dollars", () => {
  const { add, env } = station({ t: "ACME-5" });
  add({ id: "1", thread: "t", driver: "acpRegistry", model: "model-nobody-knows", at: at("08:00"), tokens: 1000 });
  add({ id: "2", thread: "t", driver: "acpRegistry", at: at("08:10") });
  collectTicketUse(env, Infinity, NOW);
  expect(readTicketUse(env)!.tickets.get("ACME-5")).toEqual({ usd: 0, tokens: 1000, unpriced: 1, silent: 1, hours: 0, reached: null });
});

test("a further run adds nothing twice, and a turn that is written late still counts", () => {
  const { add, env } = station({ t: "ACME-5" });
  const turn = (id: string, time: string): Turn => ({ id, thread: "t", driver: "codex", model: "gpt-6.2-sol", at: at(time), tokens: 1000, acts: [run("ls"), run("ls", at("10:00"))] });
  const sum = () => readTicketUse(env)!.tickets.get("ACME-5")!;
  add(turn("old", "12:00")); add(turn("new", "19:55"));
  collectTicketUse(env, Infinity, NOW);
  collectTicketUse(env, Infinity, NOW);
  expect(sum().tokens).toBe(2000);
  expect(sum().hours).toBeCloseTo(3 / 12);
  add(turn("late", "19:50"));
  collectTicketUse(env, Infinity, NOW + 3_600_000);
  expect(sum().tokens).toBe(3000);
  collectTicketUse(env, Infinity, NOW + 9 * 3_600_000);
  expect(sum().tokens).toBe(3000);
});

test("the moment of a ticket's first dollar is kept, and a store from before that is filled anew", () => {
  const { add, env } = station({ t: "ACME-5" });
  for (const [i, tokens] of [300_000, 300_000, 900_000].entries()) add({ id: `${i}`, thread: "t", driver: "codex", model: "gpt-6.2-sol", at: at(`0${i + 1}:00`), tokens });
  collectTicketUse(env, Infinity, NOW);
  expect(readTicketUse(env)!.tickets.get("ACME-5")!.reached).toBe(at("02:00"));
  const store = JSON.parse(readFileSync(useFile(env), "utf8"));
  delete store.closed.reached;
  writeFileSync(useFile(env), JSON.stringify(store));
  collectTicketUse(env, Infinity, NOW);
  expect(readTicketUse(env)!.tickets.get("ACME-5")).toMatchObject({ tokens: 1_500_000, reached: at("02:00") });
});

test("the first dollar is reached in the order the turns ended, also when an earlier run was out of time", () => {
  const { add, env } = station({ t: "ACME-5", u: "ACME-5" });
  for (const [id, thread, time] of [["long", "t", "03:00"], ["short", "u", "01:00"], ["next", "u", "02:00"]]) add({ id, thread, driver: "codex", model: "gpt-6.2-sol", at: at(time), tokens: 300_000 });
  expect(collectTicketUse(env, -1, NOW).state).toBe("filling");
  expect(collectTicketUse(env, Infinity, NOW).state).toBe("ok");
  expect(readTicketUse(env)!.tickets.get("ACME-5")).toMatchObject({ tokens: 900_000, reached: at("02:00") });
});

test("over several pages every turn counts once, and one that ended just now does not hide the first dollar older ones reached", () => {
  const { add, db, env } = station({ t: "ACME-5", u: "Something else", v: "ACME-5" });
  const turn = (id: string, thread: string, time: string, tokens?: number): Turn => ({ id, thread, driver: "codex", model: "gpt-6.2-sol", at: at(time), tokens });
  db.transaction(() => {
    add(turn("old", "t", "01:00", 300_000)); add(turn("just now", "t", "19:55", 300_000));
    for (let i = 0; i < 500; i++) add(turn(`other ${i}`, "u", "02:00"));
    add(turn("later page", "v", "03:00", 900_000)); add(turn("began last", "v", "02:30", 100_000));
  })();
  for (const later of [0, 3_600_000]) {
    collectTicketUse(env, Infinity, NOW + later);
    expect(readTicketUse(env)!.tickets.get("ACME-5")).toMatchObject({ tokens: 1_600_000, reached: at("03:00") });
  }
});

test("tickets that count as one piece add up their dollars, their hours without overlap, and keep the earliest first dollar", () => {
  const { add, env } = station({ a: "ACME-1", b: "ACME-2" });
  for (const [id, thread, time] of [["1", "a", "02:00"], ["2", "b", "01:00"], ["3", "b", "02:00"]]) add({ id, thread, driver: "codex", model: "gpt-6.2-sol", at: at(time), tokens: 600_000, acts: [run("ls")] });
  collectTicketUse(env, Infinity, NOW);
  const { tickets } = readTicketUse(env, () => "ACME-1")!;
  expect([...tickets.keys()]).toEqual(["ACME-1"]);
  expect(tickets.get("ACME-1")).toMatchObject({ tokens: 1_800_000, hours: 2 / 12, reached: at("01:00") });
});

test("a first fill that runs out of time goes on where it stopped", () => {
  const { add, env } = station({ t: "ACME-5" });
  for (let i = 1; i <= 3; i++) add({ id: `${i}`, thread: "t", driver: "codex", model: "gpt-6.2-sol", at: at(`0${i}:00`), tokens: 1000 });
  expect(collectTicketUse(env, -1, NOW).state).toBe("filling");
  expect(collectTicketUse(env, Infinity, NOW).state).toBe("ok");
  expect(readTicketUse(env)!.tickets.get("ACME-5")!.tokens).toBe(3000);
});

test("a store without an index by run is refused, because every turn would read all of it", () => {
  const { add, db, env } = station({ t: "ACME-5" });
  add({ id: "1", thread: "t", driver: "codex", model: "gpt-6.2-sol", at: at("08:00"), tokens: 1000, acts: [run("ls")] });
  db.exec("DROP INDEX items_by_run");
  expect(() => collectTicketUse(env, Infinity, NOW)).toThrow("no index by run");
  expect(readTicketUse(env)).toBeNull();
  db.exec("CREATE INDEX items_by_run ON orchestration_v2_projection_turn_items(run_id, ordinal)");
  expect(collectTicketUse(env, Infinity, NOW).state).toBe("ok");
});

test("a turn that was still at work when its successors were counted is counted once it ends, also after the rows got new numbers", () => {
  const { add, db, env } = station({ t: "ACME-5", u: "ACME-6" });
  const turn = (id: string, thread: string, time: string, open = false): Turn => ({ id, thread, driver: "codex", model: "gpt-6.2-sol", at: at(time), tokens: 1000, open });
  const sums = () => Object.fromEntries([...readTicketUse(env)!.tickets].map(([k, t]) => [k, t.tokens]));
  add(turn("gone", "t", "07:00")); add(turn("long", "t", "08:00", true)); add(turn("next", "u", "09:00"));
  collectTicketUse(env, Infinity, NOW);
  expect(sums()).toEqual({ "ACME-5": 1000, "ACME-6": 1000 });
  db.exec("DELETE FROM orchestration_v2_projection_provider_turns WHERE provider_turn_id = 'gone'; UPDATE orchestration_v2_projection_provider_turns SET rowid = rowid - 1");
  db.run("UPDATE orchestration_v2_projection_provider_turns SET completed_at = ? WHERE provider_turn_id = 'long'", [at("19:00")]);
  add(turn("new", "u", "19:10"));
  for (const later of [0, 1]) {
    collectTicketUse(env, Infinity, NOW + later);
    expect(sums()).toEqual({ "ACME-5": 2000, "ACME-6": 2000 });
  }
  db.exec("DELETE FROM orchestration_v2_projection_provider_turns WHERE provider_turn_id = 'new'");
  collectTicketUse(env, Infinity, NOW + 2);
  add(turn("same number", "u", "19:20"));
  for (const later of [3, 4]) {
    collectTicketUse(env, Infinity, NOW + later);
    expect(sums()).toEqual({ "ACME-5": 2000, "ACME-6": 3000 });
  }
});

test("only known projects are tickets, and a message that names several says nothing", () => {
  const name = ticketNamer(["ACME"]);
  expect(name("sha SHA-256 and UTF-8", false)).toBeNull();
  expect(name("ACME-1, then ACME-2", false)).toBe("ACME-2");
  expect(name("ACME-1, then ACME-2", true)).toBeNull();
  expect(name("read /work/ACME-1/a and /work/ACME-2/b", true)).toBeNull();
  expect(name("read /work/ACME-1/a, it came from ACME-2", true)).toBe("ACME-1");
  expect(name("diff /work/ACME-1/a /work/ACME-2/b", false)).toBe("ACME-2");
  expect(ticketNamer([])("ACME-1", false)).toBeNull();
});

test("a computer without T3 Code says so and writes nothing", () => {
  const { env } = station({});
  const none = { ...env, T3CODE_HOME: join(env.HOME, "nowhere") };
  expect(collectTicketUse(none, Infinity, NOW).state).toBe("nostore");
  expect(readTicketUse(none)).toBeNull();
});

test("a store that cannot be read is an error, never a computer without T3 Code", () => {
  const { env } = station({});
  const broken = { ...env, T3CODE_HOME: join(env.HOME, "broken") };
  mkdirSync(join(broken.T3CODE_HOME, "userdata"), { recursive: true });
  writeFileSync(join(broken.T3CODE_HOME, "userdata", "statev2.sqlite"), "not a database");
  expect(() => collectTicketUse(broken, Infinity, NOW)).toThrow("could not be read");
  expect(readTicketUse(broken)).toBeNull();
});
