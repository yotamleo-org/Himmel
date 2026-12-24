// Promise: the Fleet answer built from trimmed logs holds the same value in every field as one built from the whole logs, at the first read and after the logs grew
import { test, expect, afterEach } from "bun:test";
import { appendFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { foldStats, readFleet, resetFolds } from "../agui/fleet";

const dirs: string[] = [];
afterEach(() => { resetFolds(); while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });

const T0 = Date.UTC(2026, 0, 5, 9, 0, 0), LONG = "long text é ".repeat(3000);
const NAMES = ["ACME-701-N7001-tests-worker-2026-01-05", "agents", "stopped"];
const run = (n: number) => `1b000000-0000-4000-8000-00000000000${n}`;
const PANEL = (n: number) => `pr-check: round 1 of 3 on feat/x\n# Critic Panel Review (1/1 critics responded)\n\n## Important Issues (${n} found)\n${Array.from({ length: n }, (_, i) => `- [codex-${i + 1}]: a made-up finding [a.sh:${i + 1}]\n`).join("")}`;

function log(n: number) {
  let seq = 0;
  const row = (s: number, o: object) => JSON.stringify({ sessionId: run(n), timestamp: new Date(T0 + s * 1000).toISOString(), uuid: `u-${n}-${s}-${++seq}`, ...o }) + "\n";
  const usage = { input_tokens: 7, output_tokens: 11, cache_read_input_tokens: 5000, cache_creation_input_tokens: 13 };
  return {
    ask: (s: number, text: string, side = {}) => row(s, { type: "user", ...side, message: { role: "user", content: text } }),
    say: (s: number, text: string, side = {}) => row(s, { type: "assistant", ...side, message: { id: `say-${s}`, role: "assistant", model: "claude-opus-5-5", usage, content: [{ type: "text", text }] } }),
    use: (s: number, id: string, name: string, input: unknown, side = {}) => row(s, { type: "assistant", ...side, message: { id: `use-${id}`, role: "assistant", model: "claude-opus-5-5", usage, content: [{ type: "tool_use", id, name, input }] } }),
    got: (s: number, id: string, content: string, error = false, side = {}) => row(s, { type: "user", ...side, message: { role: "user", content: [{ type: "tool_result", tool_use_id: id, content, is_error: error }] } }),
    end: (s: number) => row(s, { type: "system", subtype: "turn_duration", durationMs: 1000 }),
    fail: (s: number, text: string) => row(s, { type: "assistant", isApiErrorMessage: true, error: "server_error", message: { id: `err-${s}`, role: "assistant", content: [{ type: "text", text }] } }),
  };
}
const ONE = { isSidechain: true, agentId: "one" }, TWO = { isSidechain: true, agentId: "two" };

function station() {
  const d = mkdtempSync(join(tmpdir(), "same-view-"));
  dirs.push(d);
  const slug = join(d, ".claude", "projects", "p"), sessions = join(d, ".claude", "sessions"), subs = join(slug, run(2), "subagents");
  for (const p of [sessions, subs]) mkdirSync(p, { recursive: true });
  const file = (n: number) => join(slug, `${run(n)}.jsonl`), sub = (id: string) => join(subs, `agent-${id}.jsonl`);
  const a = log(1), b = log(2), c = log(3), doc = join(d, `${NAMES[0]}.md`);
  writeFileSync(doc, `# worker\n\n## Results\n\n- 09:10 LIVE — started\n- 09:40 READY 1901 abc GREEN\n- 09:45 judge: NO-GO, one finding\n- 09:55 judge: GO\n`);
  writeFileSync(file(1), a.ask(0, LONG)
    + a.use(1, "t1", "Bash", { command: `cd x && bun test ${LONG}`, description: "Run the tests" }) + a.got(3, "t1", LONG, true)
    + a.use(4, "t2", "Bash", { command: `git push ${LONG}` }) + a.got(5, "t2", "PreToolUse:Bash hook error: refused", true)
    + a.use(6, "t3", "Write", { file_path: "/w/a.ts", content: LONG }) + a.got(7, "t3", "written")
    + a.use(8, "t4", "Bash", { command: "bash scripts/quiet-run.sh suite x" }) + a.got(9, "t4", `ok ${LONG}`)
    + a.use(10, "t5", "Bash", { command: "panel", description: "Ask the critics" }) + a.got(12, "t5", PANEL(2))
    + a.say(13, `BLOCKED on a made-up thing\n${LONG}`)
    + a.use(14, "t6", "Bash", { command: "panel" }) + a.got(16, "t6", PANEL(0)) + a.end(17)
    + a.ask(20, "go on") + a.use(21, "t7", "Bash", { command: "echo the last call" }));
  writeFileSync(file(2), b.ask(0, "two agents") + b.use(1, "g1", "Agent", { description: "first critic", subagent_type: "critic", prompt: "look at one" })
    + b.use(2, "g2", "Agent", { description: "second helper", prompt: "look at two" }) + b.use(9, "g3", "Read", { file_path: "/r/b.ts" }) + b.got(10, "g3", LONG));
  writeFileSync(sub("one"), b.ask(3, "look at one", ONE) + b.use(5, "o1", "Grep", { pattern: "needle", path: "/r" }, ONE) + b.got(7, "o1", LONG, true, ONE));
  writeFileSync(sub("two"), b.ask(4, "look at two", TWO) + b.use(6, "w1", "WebFetch", { url: "https://example.com/x", prompt: LONG }, TWO));
  writeFileSync(file(3), c.ask(0, "hello") + c.use(1, "s1", "Bash", { command: "sleep 9" }) + c.fail(30, `API Error ${LONG}`));
  for (const n of [1, 2, 3]) writeFileSync(join(sessions, `${n}.json`), JSON.stringify({ sessionId: run(n), status: n === 2 ? "idle" : "busy", startedAt: T0 }));
  const census = join(d, "census.json"), script = join(d, "fleet.sh");
  writeFileSync(census, JSON.stringify({ census: "ok", sessions: NAMES.map((name, i) => ({ pid: String(i + 1), name, model: "opus", doc: i ? "" : doc, status: i ? "" : "READY" })) }));
  writeFileSync(script, `#!/bin/sh\ncat '${census}'\n`);
  const env = { PATH: process.env.PATH, HOME: d, XDG_STATE_HOME: join(d, "state"), CLAUDE_SESSIONS_PROC: join(d, "proc"), HIMMEL_FLEET_BUS_WAIT_MS: "5000", CONFIG_UI_GITHUB_REPO: "acme/widgets" };
  const read = async () => (await readFleet({ script, env, home: d, now: T0 + 3600_000, redact: (s) => s })).sessions.map((r) => ({ ...r, lastSeenAt: r.lastSeenAt === null ? null : "a time" }));
  const grow = () => {
    appendFileSync(file(1), a.got(40, "t7", LONG) + a.use(41, "t8", "mcp__x__y", { n: 1, words: "the first text", more: LONG }));
    appendFileSync(sub("two"), b.got(8, "w1", LONG, false, TWO) + b.say(11, LONG, TWO));
    appendFileSync(file(2), b.got(12, "g2", LONG) + b.use(13, "g4", "TodoWrite", { todos: [LONG] }));
  };
  return { read, grow };
}

const want = JSON.parse(readFileSync(join(import.meta.dir, "fixtures", "fleet-same-view.json"), "utf8"));

test("every Fleet field has the value the whole logs give, at the first read and after the logs grew", async () => {
  const s = station();
  expect(await s.read()).toEqual(want.first);
  s.grow();
  const before = foldStats.rebuilds;
  expect(await s.read()).toEqual(want.later);
  expect(foldStats.rebuilds).toBe(before + 1);
});
