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
type Turn = { id: string; thread: string; driver: string; model?: string; at: string; tokens?: number; acts?: Act[]; said?: string };

function station(titles: Record<string, string>) {
  const dir = mkdtempSync(join(tmpdir(), "ticket-use-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  mkdirSync(join(dir, "t3", "userdata"), { recursive: true });
  const file = join(dir, "t3", "userdata", "statev2.sqlite");
  const db = new Database(file);
  db.exec(`CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, thread_id TEXT, provider_thread_id TEXT, run_attempt_id TEXT, completed_at TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, title TEXT);
    CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, provider_session_id TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT PRIMARY KEY, model TEXT);
    CREATE TABLE orchestration_v2_projection_run_attempts (attempt_id TEXT PRIMARY KEY, run_id TEXT);
    CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_turn_items (run_id TEXT, provider_turn_id TEXT, ordinal INTEGER, type TEXT, updated_at TEXT, payload_json TEXT);`);
  for (const [id, title] of Object.entries(titles)) db.run("INSERT INTO orchestration_v2_projection_threads VALUES (?,?)", [id, title]);
  const add = (t: Turn) => {
    const usage = t.tokens ? { usageStatus: "complete", inputTokens: t.tokens, cachedInputTokens: 0, cacheCreationTokens: 0, outputTokens: 0 } : { usageStatus: "unavailable" };
    db.run("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?,?,?,?,?,?)", [t.id, t.thread, null, `a-${t.id}`, t.at, JSON.stringify({ nativeTurnRef: { driver: t.driver }, model: t.model, turnTokenUsage: usage })]);
    db.run("INSERT INTO orchestration_v2_projection_run_attempts VALUES (?,?)", [`a-${t.id}`, `r-${t.id}`]);
    const item = (turn: string | null, n: number, [type, field, text, at]: Act) =>
      db.run("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?)", [`r-${t.id}`, turn, n, type, t.at, JSON.stringify({ [field]: text, startedAt: at ?? t.at, output: "ACME-999 stands only in an answer" })]);
    if (t.said) item(null, 0, ["user_message", "text", t.said]);
    (t.acts ?? []).forEach((a, i) => item(t.id, i + 1, a));
  };
  cleanups.push(() => db.close());
  return { add, env: { T3CODE_HOME: join(dir, "t3"), HIMMEL_USAGE_STORE: join(dir, "usage"), HOME: dir, TZ: "UTC", JIRA_PROJECT_KEY: "ACME" } };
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
