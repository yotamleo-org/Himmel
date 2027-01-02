import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { createJournalMapper, MAPPER_SCHEMA, mapFile, mapJournal } from "../agui/journal-mapper.ts";
import type { AguiEvent } from "../agui/events.ts";
import { aguiViolations } from "./agui-schema.ts";
const KP = "ACME";

const FIX = join(import.meta.dir, "fixtures", "agui");
const fixture = (name: string) => join(FIX, name);
const types = (events: AguiEvent[]) => events.map((e) => e.type);
const valid = (events: AguiEvent[]) => {
  const bad = events.flatMap((e) => aguiViolations(e as Record<string, unknown>));
  expect(bad).toEqual([]);
  const started = new Set<string>();
  for (const e of events) {
    if (e.type === "TEXT_MESSAGE_START") started.add(e.messageId);
    if (e.type === "TOOL_CALL_START" && e.parentMessageId !== undefined) expect(started.has(e.parentMessageId)).toBe(true);
  }
};

describe("happy path", () => {
  const { events, stats } = mapFile(fixture("happy-path.jsonl"));

  test("emits the run, both messages and the tool call in journal order", () => {
    expect(types(events)).toEqual([
      "RUN_STARTED",
      "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT", "TEXT_MESSAGE_END",
      "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT", "TEXT_MESSAGE_END",
      "TOOL_CALL_START", "TOOL_CALL_ARGS", "TOOL_CALL_END",
      "TOOL_CALL_RESULT",
      "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT", "TEXT_MESSAGE_END",
      "RUN_FINISHED",
    ]);
  });

  test("every event validates against the pinned AG-UI schema", () => valid(events));

  test("ids, roles, args and timestamps come from the journal", () => {
    expect(events[0]).toEqual({ type: "RUN_STARTED", threadId: "sess-happy", runId: "u-prompt-1", timestamp: Date.parse("2026-10-06T10:00:00.000Z") });
    expect(events[1]).toMatchObject({ messageId: "u-prompt-1", role: "user" });
    expect(events[2]).toMatchObject({ messageId: "u-prompt-1", delta: "List the files in the repo root." });
    expect(events[4]).toMatchObject({ messageId: "a-text-1", role: "assistant" });
    expect(events[7]).toMatchObject({ toolCallId: "toolu_ls", toolCallName: "Bash", parentMessageId: "a-text-1" });
    expect(JSON.parse((events[8] as { delta: string }).delta)).toEqual({ command: "ls", description: "List files" });
    expect(events[10]).toEqual({
      type: "TOOL_CALL_RESULT", messageId: "toolu_ls:result", toolCallId: "toolu_ls", role: "tool",
      content: "README.md\nscripts", outcome: "ok", timestamp: Date.parse("2026-10-06T10:00:03.000Z"),
    });
    expect(events[14]).toMatchObject({ type: "RUN_FINISHED", threadId: "sess-happy", runId: "u-prompt-1", outcome: { type: "success" } });
  });

  test("known non-event records are ignored, not counted as unknown", () => {
    expect(stats).toEqual({ lines: 9, events: 15, ignored: 3, unknown: 0, malformed: 0 });
  });
});

describe("interleaved parallel tool calls", () => {
  const { events } = mapFile(fixture("parallel-tools.jsonl"));

  test("results pair with their own call even when they arrive out of order", () => {
    const results = events.filter((e) => e.type === "TOOL_CALL_RESULT");
    expect(results.map((r) => r.toolCallId)).toEqual(["toolu_two", "toolu_one"]);
    expect(results[0]).toMatchObject({ content: '{"b": 2}' });
    expect(results[0]).not.toHaveProperty("isError");
    expect(results[1]).toMatchObject({ content: "File does not exist.", isError: true });
  });

  test("calls whose API message emitted no text carry no parentMessageId", () => {
    const starts = events.filter((e) => e.type === "TOOL_CALL_START");
    expect(starts.map((s) => [s.toolCallId, s.parentMessageId])).toEqual([["toolu_one", undefined], ["toolu_two", undefined]]);
  });

  test("a user interrupt finishes the run as cancelled", () => {
    expect(events.at(-1)).toMatchObject({ type: "RUN_FINISHED", runId: "u-prompt-1", outcome: { type: "cancelled" } });
    expect(events.filter((e) => e.type === "TEXT_MESSAGE_START")).toHaveLength(1);
  });

  test("every event validates", () => valid(events));
});

describe("tolerance", () => {
  const { events, stats } = mapFile(fixture("tolerant.jsonl"));

  test("a truncated last line, an unknown type and malformed records are counted, never thrown", () => {
    expect(stats).toEqual({ lines: 10, events: 12, ignored: 1, unknown: 1, malformed: 4 });
  });

  test("an API error ends the run with RUN_ERROR and the next prompt opens a new run", () => {
    expect(types(events)).toEqual([
      "RUN_STARTED", "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT", "TEXT_MESSAGE_END",
      "RUN_ERROR",
      "RUN_STARTED", "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT", "TEXT_MESSAGE_END",
      "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT", "TEXT_MESSAGE_END",
    ]);
    expect(events[4]).toEqual({ type: "RUN_ERROR", message: "API Error: 529 Overloaded.", code: "server_error", timestamp: Date.parse("2026-10-06T12:00:01.000Z") });
    expect(events[5]).toMatchObject({ runId: "u-prompt-2" });
  });

  test("every event validates", () => valid(events));
});

describe("incremental use", () => {
  test("chunks split anywhere give the same events as the whole file", () => {
    const text = readFileSync(fixture("happy-path.jsonl"), "utf8");
    const whole = mapFile(fixture("happy-path.jsonl")).events;
    const mapper = createJournalMapper();
    const got: AguiEvent[] = [];
    for (let i = 0; i < text.length; i += 37) got.push(...mapper.pushChunk(text.slice(i, i + 37)));
    got.push(...mapper.flush());
    expect(got).toEqual(whole);
  });

  test("a partial line waits for its newline instead of counting as malformed", () => {
    const mapper = createJournalMapper();
    const line = '{"type":"user","message":{"role":"user","content":"hi"},"uuid":"u1","sessionId":"s"}';
    expect(mapper.pushChunk(line.slice(0, 20))).toEqual([]);
    expect(mapper.stats.malformed).toBe(0);
    expect(types(mapper.pushChunk(line.slice(20) + "\n"))).toEqual(["RUN_STARTED", "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT", "TEXT_MESSAGE_END"]);
  });

  test("flush counts an unterminated tail as malformed exactly once", () => {
    const mapper = createJournalMapper();
    mapper.pushChunk('{"type":"user","mess');
    expect(mapper.flush()).toEqual([]);
    expect(mapper.flush()).toEqual([]);
    expect(mapper.stats.malformed).toBe(1);
  });

  test("an explicit threadId wins over the journal's sessionId", () => {
    const mapper = createJournalMapper({ threadId: "thread-x" });
    const [started] = mapper.pushLine('{"type":"user","message":{"role":"user","content":"hi"},"uuid":"u1","sessionId":"s"}');
    expect(started).toMatchObject({ type: "RUN_STARTED", threadId: "thread-x" });
  });

  test("assistant output with no prompt before it opens an implicit run", () => {
    const mapper = createJournalMapper();
    const evs = mapper.pushLine('{"type":"assistant","uuid":"a1","sessionId":"s","message":{"id":"m1","role":"assistant","content":[{"type":"text","text":"resumed"}]}}');
    expect(evs[0]).toEqual({ type: "RUN_STARTED", threadId: "s", runId: "a1" });
  });
});

describe("agents and failures", () => {
  const { events, stats } = mapFile(fixture("agents.jsonl"));
  const starts = (id: string) => events.find((e) => e.type === "TOOL_CALL_START" && e.toolCallId === id) as any;
  const result = (id: string) => events.find((e) => e.type === "TOOL_CALL_RESULT" && e.toolCallId === id) as any;
  const texts = events.filter((e) => e.type === "TEXT_MESSAGE_START") as any[];
  const lead = { id: "main", name: `${KP}-4669-roadmap-console`, role: "console", model: "claude-opus-5-5" };
  const critic = { id: "a1b2c3", name: "Review the diff", role: "critic", kind: "code-critic", model: "claude-sonnet-5-5", parentToolCallId: "toolu_agent" };

  test("the stream stays valid AG-UI and one run: sidechain prompts and turns are not run boundaries", () => {
    valid(events);
    expect(types(events).filter((t) => t.startsWith("RUN_"))).toEqual(["RUN_STARTED", "RUN_FINISHED"]);
    expect(stats.malformed).toBe(0);
  });

  test("the session's agent is named by its agent-name record, with its role and model", () => {
    expect(starts("toolu_agent").agent).toEqual(lead);
    expect(texts[0].agent).toEqual({ id: "main", name: `${KP}-4669-roadmap-console`, role: "console" });
  });

  test("a subagent is bound to the Agent call whose prompt it received", () => {
    expect(texts[2]).toMatchObject({ role: "user", agent: { ...critic, model: "sonnet" } });
    expect(starts("toolu_s1").agent).toEqual(critic);
    expect(texts[3].agent).toEqual(critic);
  });

  test("an unbound sidechain agent still gets an id and a placeholder name", () => {
    const mapper = createJournalMapper();
    const [, start] = mapper.pushLine('{"type":"assistant","isSidechain":true,"agentId":"zz9","uuid":"x1","sessionId":"s","message":{"id":"m","role":"assistant","content":[{"type":"text","text":"hi"}]}}');
    expect((start as any).agent).toEqual({ id: "zz9", name: "agent zz9", role: "subagent" });
  });

  test("a subagent record after its session's turn ended gets a run of its own, named for that agent", () => {
    const lines = readFileSync(fixture("agents.jsonl"), "utf8").split("\n").filter(Boolean);
    const sub = lines.filter((l) => JSON.parse(l).isSidechain === true);
    const evs = mapJournal([...lines.filter((l) => !sub.includes(l)), ...sub].join("\n") + "\n").events;
    const runs = evs.filter((e) => e.type.startsWith("RUN_")) as any[];
    expect(runs[2]).toMatchObject({ type: "RUN_STARTED", agent: { id: "a1b2c3", name: "Review the diff" } });
    expect(runs.at(-1)).toMatchObject({ type: "RUN_FINISHED", outcome: { type: "success" } });
    expect(runs.length % 2).toBe(0);
    valid(evs);
  });

  test("a subagent's API error is a failed text of that subagent, never the run's RUN_ERROR", () => {
    const evs = mapJournal('{"type":"assistant","isSidechain":true,"agentId":"q1","isApiErrorMessage":true,"uuid":"e1","sessionId":"s","message":{"id":"m","role":"assistant","content":[{"type":"text","text":"API Error: 529 overloaded"}]}}\n').events;
    expect(types(evs)).not.toContain("RUN_ERROR");
    expect(evs.find((e) => e.type === "TEXT_MESSAGE_START")).toMatchObject({ failure: "error", agent: { id: "q1" } });
  });

  test("when only the Agent call's result names the subagent, that result carries its identity", () => {
    const lines = readFileSync(fixture("agents.jsonl"), "utf8").replace(
      '"content":"Review the diff in scripts/x.sh for correctness."}', '"content":"a brief that matches no spawn prompt"}');
    const evs = mapJournal(lines).events as any[];
    expect(evs.find((e) => e.type === "TOOL_CALL_START" && e.toolCallId === "toolu_s1").agent.name).toBe("agent a1b2c3");
    expect(evs.find((e) => e.type === "TOOL_CALL_RESULT" && e.toolCallId === "toolu_agent").subagent)
      .toMatchObject({ id: "a1b2c3", name: "Review the diff", role: "critic", parentToolCallId: "toolu_agent" });
    expect(result("toolu_agent").subagent).toBeUndefined();
  });

  test("failures are classified: suite, denied, blocked, error", () => {
    expect(result("toolu_s1").failure).toBeUndefined();
    expect(result("toolu_suite")).toMatchObject({ isError: true, failure: "suite" });
    expect(result("toolu_push")).toMatchObject({ isError: true, failure: "denied" });
    expect(result("toolu_msg")).toMatchObject({ failure: "blocked" });
    expect(result("toolu_msg").isError).toBeUndefined();
    expect(result("toolu_cat")).toMatchObject({ isError: true, failure: "error" });
    expect(texts.at(-1)).toMatchObject({ failure: "blocked" });
    expect(texts.filter((t) => t.failure).length).toBe(1);
  });
});

test("an auto-mode classifier refusal is classified denied", () => {
  const evs = mapJournal([
    '{"type":"assistant","uuid":"c1","sessionId":"s","message":{"id":"m","role":"assistant","content":[{"type":"tool_use","id":"toolu_c","name":"Bash","input":{"command":"bash x.sh"}}]}}',
    '{"type":"user","uuid":"c2","sessionId":"s","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_c","is_error":true,"content":"Permission for this action was denied by the Claude Code auto mode classifier. Reason: [Merge Without Review]."}]}}',
  ].join("\n") + "\n").events;
  expect(evs.find((e) => e.type === "TOOL_CALL_RESULT")).toMatchObject({ failure: "denied" });
});

describe("bus delivery", () => {
  const at = "2026-10-09T10:00:05.000Z";
  const ms = Date.parse(at);
  const prompt = '{"type":"user","uuid":"p1","sessionId":"s","timestamp":"2026-10-09T10:00:00.000Z","message":{"role":"user","content":"go"}}';
  const meta = (text: string) => JSON.stringify({ type: "user", isMeta: true, uuid: "m1", sessionId: "s", timestamp: at, message: { role: "user", content: [{ type: "text", text }] } });
  const run = (...lines: string[]) => mapJournal([prompt, ...lines].join("\n") + "\n").events;
  const deltas = (evs: AguiEvent[]) => evs.filter((e) => e.type === "STATE_DELTA");

  test("a console delivery maps to STATE_DELTA add /bus/msgs/<n>/delivered", () => {
    const evs = run(meta("bus: 2 new\nbus #7 from some-chief re #3:\n| ruling text\n"));
    expect(deltas(evs)).toEqual([{ type: "STATE_DELTA", delta: [{ op: "add", path: "/bus/msgs/7/delivered", value: ms }], timestamp: ms }]);
    valid(evs);
  });

  test("a data delivery and a batch map one delta per header", () => {
    const evs = run(meta("bus #8 data from worker-a:\n| x\nbus #9 from some-chief:\n| y"));
    expect(deltas(evs).flatMap((e) => (e as { delta: { path: string }[] }).delta.map((d) => d.path))).toEqual(["/bus/msgs/8/delivered", "/bus/msgs/9/delivered"]);
  });

  test("a body line that looks like a header is not a delivery", () => {
    expect(deltas(run(meta("bus #7 from a:\n| bus #8 from b:\n| z")))).toHaveLength(1);
    expect(deltas(run(meta("see bus #7 from a:")))).toHaveLength(0);
    expect(deltas(run(meta("ordinary context")))).toHaveLength(0);
  });

  test("a non-meta user text with a header is a prompt, not a delivery", () => {
    const evs = mapJournal('{"type":"user","uuid":"p2","sessionId":"s","message":{"role":"user","content":"bus #7 from a:"}}\n').events;
    expect(deltas(evs)).toHaveLength(0);
  });

  test("both send tool-name forms appear as the send timeline entry", () => {
    for (const name of ["mcp__himmel-bus__send", "mcp__plugin_himmel-bus_himmel-bus__send"]) {
      const evs = run(`{"type":"assistant","uuid":"a1","sessionId":"s","message":{"id":"m","role":"assistant","content":[{"type":"tool_use","id":"toolu_b","name":"${name}","input":{"to":"x","body":"hi"}}]}}`);
      expect(evs.find((e) => e.type === "TOOL_CALL_START")).toMatchObject({ toolCallName: "mcp__himmel-bus__send" });
    }
  });
});

describe("a session with no agent-name record is named from its branch, cwd or first prompt", () => {
  const user = (extra: Record<string, unknown>, text = "hello there", uuid = "u1") =>
    JSON.stringify({ type: "user", uuid, sessionId: "s", timestamp: "2026-10-06T10:00:00.000Z", message: { role: "user", content: text }, ...extra });
  const nameRec = (agentName: string) => JSON.stringify({ type: "agent-name", agentName, sessionId: "s" });
  const mainName = (lines: string[]) => {
    const evs = mapJournal(lines.join("\n") + "\n").events as any[];
    return evs.find((e) => e.agent?.id === "main")?.agent;
  };

  test("a feature branch names the main agent", () => {
    expect(mainName([user({ gitBranch: "fix/acme-1-foo", cwd: "/work/repo" })])).toEqual({ id: "main", name: "fix/acme-1-foo", role: "agent" });
  });

  test.each(["main", "master", "HEAD"])("branch %s falls through to the cwd basename", (gitBranch) => {
    expect(mainName([user({ gitBranch, cwd: "/work/my-repo/" })]).name).toBe("my-repo");
  });

  test.each([
    ["/work/repo/", "repo"],
    ["/work/my-repo", "my-repo"],
  ])("cwd %s names the session %s", (cwd, expected) => {
    expect(mainName([user({ cwd })]).name).toBe(expected);
  });

  test("a root or empty cwd falls through to the first prompt", () => {
    expect(mainName([user({ cwd: "/" }, "root prompt")]).name).toBe("root prompt");
    expect(mainName([user({ cwd: "" }, "empty prompt")]).name).toBe("empty prompt");
  });

  test("no branch and no cwd falls through to the first prompt cut to 40 characters", () => {
    expect(mainName([user({}, "x".repeat(60))]).name).toBe("x".repeat(40));
    expect(mainName([user({}, "short  prompt\n  here")]).name).toBe("short prompt here");
  });

  test("nothing usable stays 'session'", () => {
    const rec = JSON.stringify({ type: "assistant", uuid: "a1", sessionId: "s", message: { id: "m", role: "assistant", content: [{ type: "text", text: "hi" }] } });
    expect(mainName([rec])).toEqual({ id: "main", name: "session", role: "agent" });
  });

  test("control characters in a prompt do not reach the name", () => {
    expect(mainName([user({}, "a\u0000b\u001b[31mc\u0007d")]).name).toBe("ab[31mcd");
  });

  test("an agent-name record wins whether it comes before or after, and still sets the role", () => {
    const rec = user({ gitBranch: "fix/x", cwd: "/w/r" });
    expect(mainName([nameRec(`${KP}-1-roadmap-chief`), rec])).toMatchObject({ name: `${KP}-1-roadmap-chief`, role: "console" });
    const evs = mapJournal([rec, nameRec(`${KP}-1-N2-worker`), user({ gitBranch: "fix/y" }, "later", "u2")].join("\n") + "\n").events as any[];
    expect(evs.filter((e) => e.agent?.id === "main").at(-1).agent).toMatchObject({ name: `${KP}-1-N2-worker`, role: "worker" });
  });

  test("the name is stable: later records do not rename, and a second pass agrees", () => {
    const lines = [user({ gitBranch: "fix/first" }), user({ gitBranch: "fix/second", cwd: "/w/other" }, "second", "u2")];
    const names = (mapJournal(lines.join("\n") + "\n").events as any[]).filter((e) => e.agent?.id === "main").map((e) => e.agent.name);
    expect(new Set(names)).toEqual(new Set(["fix/first"]));
    expect(mapJournal(lines.join("\n") + "\n").events).toEqual(mapJournal(lines.join("\n") + "\n").events);
  });

  test("a sidechain record's cwd and branch never name the main agent", () => {
    const side = JSON.stringify({ type: "assistant", isSidechain: true, agentId: "zz9", uuid: "s1", sessionId: "s", cwd: "/w/side", gitBranch: "fix/side", message: { id: "m", role: "assistant", content: [{ type: "text", text: "hi" }] } });
    const evs = mapJournal([side, user({}, "real prompt")].join("\n") + "\n").events as any[];
    expect(evs.find((e) => e.agent?.id === "zz9").agent).toEqual({ id: "zz9", name: "agent zz9", role: "subagent" });
    expect(evs.find((e) => e.agent?.id === "main").agent.name).toBe("real prompt");
  });
});

describe("tool call outcome partition", () => {
  const OUT = join(import.meta.dir, "..", "..", "eval", "worker-digest", "fixtures", "outcomes.jsonl");
  const results = new Map((mapFile(OUT).events as any[]).filter((e) => e.type === "TOOL_CALL_RESULT").map((e) => [e.toolCallId, e]));
  const want: Record<string, string> = {
    c_ok: "ok", c_quote: "ok", c_judge_m: "ok", c_judge_u: "ok", c_late: "ok", c_blk: "ok_blocked",
    c_err: "error", c_suite: "error", c_edit_nf: "error", c_edit_amb: "error", c_edit_same: "error", c_sep: "error",
    c_den: "denied", c_nv: "no_verdict", c_nv_edit: "no_verdict", c_int: "interrupted",
  };
  for (const [id, outcome] of Object.entries(want)) test(`${id} is ${outcome}`, () => expect(results.get(id)?.outcome).toBe(outcome));
  test("a successful result quoting the no-verdict message stays ok, with no failure", () => {
    expect(results.get("c_quote")?.failure).toBeUndefined();
  });
  test("no_verdict and interrupted carry no failure: they are not execution errors", () => {
    for (const id of ["c_nv", "c_nv_edit", "c_int"]) expect(results.get(id)?.failure).toBeUndefined();
  });
  test("the raw isError survives as a detail field", () => expect(results.get("c_nv")?.isError).toBe(true));
  test("the suite failure keeps its detail kind under error", () => expect(results.get("c_suite")?.failure).toBe("suite"));
  test("a call with no result gets no result event here", () => expect(results.has("c_missing")).toBe(false));
  test("the mapper meaning version moved", () => expect(MAPPER_SCHEMA).toBe(2));
});

describe("aguiViolations", () => {
  test("flags unknown types, bad required and optional fields, roles, outcomes, delta ops and metadata", () => {
    expect(aguiViolations({ type: "NOPE" })).toEqual(["unknown event type NOPE"]);
    expect(aguiViolations({ type: "RUN_ERROR" })).toEqual(["RUN_ERROR.message must be a string"]);
    expect(aguiViolations({ type: "STATE_SNAPSHOT" })).toEqual(["STATE_SNAPSHOT.snapshot is required"]);
    expect(aguiViolations({ type: "STATE_SNAPSHOT", snapshot: null })).toEqual([]);
    expect(aguiViolations({ type: "STATE_DELTA", delta: "bad" })).toEqual(["STATE_DELTA.delta must be an array"]);
    expect(aguiViolations({ type: "RUN_ERROR", message: "boom", timestamp: 1.5, code: 404, metadata: [] })).toEqual([
      "RUN_ERROR.timestamp must be an integer",
      "RUN_ERROR.code must be a string",
      "RUN_ERROR.metadata must be an object",
    ]);
    expect(aguiViolations({ type: "TEXT_MESSAGE_START", messageId: "m1", role: "tool" })).toEqual([
      "TEXT_MESSAGE_START.role is not a text role",
    ]);
    expect(aguiViolations({ type: "TOOL_CALL_RESULT", messageId: "m1", toolCallId: "t1", content: "ok", role: "assistant" })).toEqual([
      "TOOL_CALL_RESULT.role must be tool",
    ]);
    expect(aguiViolations({ type: "RUN_FINISHED", threadId: "th", runId: "r", outcome: { type: "failed" } })).toEqual([
      "RUN_FINISHED.outcome.type is invalid",
    ]);
    expect(aguiViolations({
      type: "STATE_DELTA",
      delta: [{ op: "poke", path: "bad" }, { op: "add", path: "/a" }, { op: "remove", path: "/a" }],
    })).toEqual([
      "STATE_DELTA op poke is not RFC 6902",
      "STATE_DELTA path bad is not a JSON Pointer",
      "STATE_DELTA add needs a value",
    ]);
  });
});
