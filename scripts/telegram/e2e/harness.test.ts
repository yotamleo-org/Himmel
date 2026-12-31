import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { makeFakeTelegram } from "./fake-telegram";
import { ROWS } from "./rows";
import { DIRECT, NEEDS_YOU, OPERATOR, makeWorld, type World } from "./world";

const posix = process.platform !== "win32";

describe.if(posix)("the harness against the real poller", () => {
  let dir = "";
  let run = "";
  beforeAll(async () => {
    dir = mkdtempSync(join(tmpdir(), "tg-e2e-test-"));
    const p = Bun.spawn([process.execPath, join(import.meta.dir, "harness.ts"), "--keep", "--json", join(dir, "rows.json")], { stdout: "pipe", stderr: "pipe" });
    const [table, err, rc] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited]);
    run = `${rc} ${err}\n${table}`;
  }, 300_000);
  const scratch = () => /scratch(?: and poller log)? kept in (\S+)/.exec(run)?.[1];
  afterAll(() => {
    for (const d of [dir, scratch()]) if (d) rmSync(d, { recursive: true, force: true });
  });

  test.if(process.platform === "linux")("the poller's host-ns lands in the scratch home", () => {
    expect(readFileSync(join(scratch()!, "home", ".claude", "handover", "bridge", "host-ns"), "utf8")).toStartWith("pid:[");
  });

  test("every path is printed and none fails", () => {
    expect(run).toStartWith("0 ");
    const rows = JSON.parse(readFileSync(join(dir, "rows.json"), "utf8")) as { id: string; status: string; ms: { thread: number | null } }[];
    const ids = rows.map((r) => r.id);
    expect(ids).toEqual("1.1 1.2 1.3 1.4a 1.4b 1.4c 1.4d 1.5 1.6 1.7 1.8 1.9 1.10 1.11 1.12 1.13 1.14 1.15 1.16 M1 M2 2.1 2.2 2.3 2.4 2.5 2.6 2.7 2.8 2.9 2.10".split(" "));
    expect(rows.filter((r) => r.status === "fail")).toEqual([]);
    expect(rows.filter((r) => ["2.8", "2.9"].includes(r.id)).map((r) => r.status)).toEqual(["pass", "pass"]);
    expect(rows.find((r) => r.id === "1.6")!.ms.thread).not.toBeNull();
  });
});

const serve = join(import.meta.dir, "serve.ts");

async function drain(reader: ReadableStreamDefaultReader<Uint8Array>): Promise<void> {
  while (!(await reader.read()).done);
}

test.if(posix)("HTTP: serve leaves nothing running after its parent is killed", async () => {
  const dir = mkdtempSync(join(tmpdir(), "tg-e2e-orphan-"));
  const p = Bun.spawn(["/bin/sh", "-c", `"$0" "$@" & wait`, process.execPath, serve, "--record", join(dir, "calls.jsonl")], { stdout: "pipe", stderr: "ignore" });
  const out = p.stdout.getReader();
  const { url } = JSON.parse(new TextDecoder().decode((await out.read()).value).split("\n")[0]);
  p.kill("SIGKILL");
  await drain(out);
  expect(await fetch(`${url}/control/calls`).then(() => "up", () => "gone")).toBe("gone");
  rmSync(dir, { recursive: true, force: true });
});

describe.if(posix)("sudo", () => {
  let seen: { installed: boolean; fromPoller: string[]; direct: { code: number; refused: number } };
  beforeAll(async () => {
    const p = Bun.spawn([process.execPath, join(import.meta.dir, "harness.ts"), "--sudo-shapes"], { stdout: "pipe", stderr: "inherit" });
    seen = JSON.parse((await new Response(p.stdout).text()).trim().split("\n").at(-1)!);
    expect(await p.exited).toBe(0);
  }, 120_000);

  test("sudo is refused in the harness, whatever the poller asks it for", () => {
    expect(seen.direct).toEqual({ code: 1, refused: 1 });
    expect(seen.fromPoller).toEqual(seen.installed ? ["lockdown", "op-request", "approve"] : []);
  });
});

function worldThatSent(rc: number, id: string): World {
  const sends = [`[telegram from=${OPERATOR} chat=${DIRECT}] reply e2e-1.15`, "e2e-1.16a", "e2e-1.16b"].map((text) => ({ ts: 2, verb: "send", id, text, rc }));
  const seen = { pushed: 0, picked: 0, messageId: 1, chat: DIRECT, marked: 1, sends, lines: ["held"], listCalls: 0 };
  return {
    thread: "live", setup() {}, say: async () => seen, answer: async () => {}, t3Calls: () => [], tg: { calls: [], picked: new Map() },
    push: () => ({ update: 1 }), settle: async () => 0, observe: () => seen,
  } as unknown as World;
}

describe("row 1.12", () => {
  const removed = "⚠️ /halt was removed — nothing was sent. Write to the chief: /chief <words>.";
  const verdict = async (lines: string[], sends: unknown[] = []) => {
    const o = await ROWS.find((r) => r.id === "1.12")!.run({
      thread: "live", setup() {}, say: async () => ({ sends, lines }),
    } as unknown as World);
    return o.baseline ?? o.target ?? "pass";
  };
  test("passes only on the removal notice with nothing sent to T3", async () => expect(await verdict([removed])).toBe("pass"));
  test("is red on loose wording", async () => {
    expect(await verdict(["/halt is no longer available"])).not.toBe("pass");
    expect(await verdict(["command was removed"])).not.toBe("pass");
  });
  test("is red when /halt is sent to the thread", async () => expect(await verdict([removed], [{ ts: 2, verb: "send", id: "live", text: "/halt", rc: 0 }])).not.toBe("pass"));
  test("is red when met with silence", async () => expect(await verdict([])).not.toBe("pass"));
});

describe.each(["1.15", "1.16"])("row %s", (id) => {
  const verdict = async (rc: number, thread: string) => {
    const o = await ROWS.find((r) => r.id === id)!.run(worldThatSent(rc, thread));
    return o.baseline ?? o.target ?? "pass";
  };
  test("passes on a send that reached the live thread", async () => expect(await verdict(0, "live")).toBe("pass"));
  test("is red for a failed send", async () => expect(await verdict(1, "live")).not.toBe("pass"));
  test("is red for a send to another thread", async () => expect(await verdict(0, "stale")).not.toBe("pass"));
});

describe("row 1.16 with a slow send", () => {
  const verdict = async (o: { texts?: string[]; marked?: number; rc?: number } = {}) => {
    const sends = (o.texts ?? ["e2e-1.16a", "e2e-1.16b"]).map((text, i) => ({ ts: 10 + i, verb: "send", id: "live", text, rc: o.rc ?? 0 }));
    const seen = { picked: 0, sends, marked: o.marked, listCalls: 0 };
    const world = { thread: "live", setup() {}, t3Calls: () => [], tg: { calls: [], picked: new Map() }, push: () => ({ update: 1 }), settle: async () => 0, observe: () => seen };
    const r = await ROWS.find((row) => row.id === "1.16")!.run(world as unknown as World);
    return { verdict: r.baseline ?? r.target ?? "pass", note: r.note };
  };
  test("passes when both arrive in order and the mark does not wait", async () => expect((await verdict({ marked: 5 })).verdict).toBe("pass"));
  test("is red for swapped lines", async () => expect((await verdict({ marked: 5, texts: ["e2e-1.16b", "e2e-1.16a"] })).verdict).toContain('"ba"'));
  test("is red for a lost line", async () => expect((await verdict({ marked: 5, texts: ["e2e-1.16a"] })).verdict).toContain('"a"'));
  test("is red for a doubled line", async () => expect((await verdict({ marked: 5, texts: ["e2e-1.16a", "e2e-1.16a", "e2e-1.16b"] })).verdict).toContain('"aab"'));
  test("is red for a mark that waited for the first send", async () => expect((await verdict({ marked: 11 })).verdict).toContain("waited"));
  test("is red for no mark, and says nothing about waiting", async () => expect(await verdict()).toEqual({ verdict: "the second message got no mark", note: undefined }));
  test("says nothing about waiting when no send was seen", async () => expect((await verdict({ marked: 5, rc: 1 })).note).toBeUndefined());
});

test("settle waits until the bridge's own cursor has passed the line", async () => {
  const dir = mkdtempSync(join(tmpdir(), "tg-e2e-settle-"));
  mkdirSync(join(dir, "bridge"));
  const inbound = join(dir, "bridge", "inbound.jsonl");
  writeFileSync(inbound, "{}\n");
  let polls = 0;
  const looks: boolean[] = [];
  const tg = { picked: new Map([[1, 7]]), polls: () => polls++, get calls() { looks.push(existsSync(`${inbound}.cursor`)); return []; } };
  const commit = setTimeout(() => writeFileSync(`${inbound}.cursor`, "3"), 100);
  expect(await makeWorld(dir, tg as never, "live").settle(1)).toBe(7);
  clearTimeout(commit);
  expect(looks[0]).toBe(true);
  rmSync(dir, { recursive: true, force: true });
});

test("a thread list counts only when it came before the first successful send", () => {
  const dir = mkdtempSync(join(tmpdir(), "tg-e2e-list-"));
  const counted = (...calls: [string, number][]) => {
    writeFileSync(join(dir, "calls.jsonl"), calls.map(([verb, rc], ts) => JSON.stringify({ ts, verb, id: null, text: "", rc })).join("\n") + "\n");
    return makeWorld(dir, { calls: [] } as never, "live").observe({ pushed: 0, chat: DIRECT, messageId: 1, picked: 0 }, 0, 0).listCalls;
  };
  expect(counted(["send", 0], ["list", 0])).toBe(0);
  expect(counted(["list", 0], ["send", 0])).toBe(1);
  expect(counted(["send", 6], ["list", 0], ["send", 0])).toBe(1);
  expect(counted(["list", 0])).toBe(1);
  rmSync(dir, { recursive: true, force: true });
});

function bridge(o: { followsReply?: boolean; alsoStale?: boolean; line?: string; exit?: number } = {}): World {
  let to = "live";
  return {
    thread: "live", setup() {}, answer: async () => {}, quiet: async () => {}, t3Calls: () => [], tg: { calls: [] },
    run: async () => ({ rc: o.exit ?? 0, out: "", err: "" }),
    chiefSends: async (args: string[], env: Record<string, string> = {}) => {
      to = env.T3CODE_THREAD_ID ?? "live";
      return { rc: 0, err: "", sent: [{ method: "sendMessage", chat: NEEDS_YOU, messageId: 7, body: { text: args.at(-1) } }] };
    },
    say: async (_chat: number, fields: { text: string; reply_to_message?: { text: string } }) => {
      const asked = o.followsReply !== false && fields.reply_to_message?.text === "e2e question one" ? to : "live";
      const sends = [asked, ...(o.alsoStale ? ["stale"] : [])].map((id) => ({ ts: 1, verb: "send", id, text: fields.text, rc: 0 }));
      if (fields.reply_to_message?.text === "e2e question one") to = asked;
      return { sends, lines: [o.line ?? ""], listCalls: 0, thread: 1 };
    },
  } as unknown as World;
}

const verdictOf = async (id: string, world: World) => {
  const o = await ROWS.find((r) => r.id === id)!.run(world).catch((e) => ({ baseline: String(e), target: undefined }));
  return o.baseline ?? o.target ?? "pass";
};

test("row 1.2 is red for a bridge that ignores what he replied to", async () => {
  expect(await verdictOf("1.2", bridge())).toBe("pass");
  expect(await verdictOf("1.2", bridge({ followsReply: false }))).not.toBe("pass");
});

test("row 1.2 is red when the line also reaches a second thread", async () => {
  expect(await verdictOf("1.2", bridge({ alsoStale: true }))).not.toBe("pass");
});

test("row 1.3 is red for a /halt answer that refuses nothing", async () => {
  expect(await verdictOf("1.3", { ...bridge(), say: async (_c: number, f: { text: string }) => ({ sends: f.text.startsWith("/halt") ? [] : [{ ts: 1, verb: "send", id: "live", text: f.text, rc: 0 }], lines: ["halt queued for e2e-chief"] }) } as unknown as World)).not.toBe("pass");
});

test("row 1.8 is red for a warning that only names the chief", async () => {
  expect(await verdictOf("1.8", bridge({ line: "e2e-chief is listed" }))).toBe("pass");
  expect(await verdictOf("1.8", bridge({ line: "⚠️ no chief e2e-chief is armed" }))).not.toBe("pass");
});

test("row 2.3 is red when the ask mirror fails", async () => {
  expect(await verdictOf("2.3", bridge({ exit: 1 }))).toContain("exit 1");
});

function answering(chat: number): World {
  const calls: unknown[] = [];
  return {
    thread: "live", setup() {}, quiet: async () => {}, t3Calls: () => [], tg: { calls },
    run: async (_cmd: string[], env: Record<string, string>) => {
      if (env.T3CODE_THREAD_ID === "live" && !calls.length) calls.push({ chat, body: { text: "Needs you: e2e-2.3 pick one of two" } });
      return { rc: 0, out: "", err: "" };
    },
    chiefSends: async (args: string[]) => ({ rc: 0, err: "", sent: [{ method: "sendMessage", chat, messageId: 7, body: { text: args.at(-1), reply_parameters: { message_id: 1 } } }] }),
    say: async () => ({ messageId: 1, sends: [], lines: [] }),
  } as unknown as World;
}

test("row 2.3 passes only for an ask in the needs-you chat", async () => {
  expect(await verdictOf("2.3", answering(NEEDS_YOU))).toBe("pass");
  expect(await verdictOf("2.3", answering(DIRECT))).not.toBe("pass");
});

test("row 2.6 passes only for a notice in the needs-you chat", async () => {
  expect(await verdictOf("2.6", answering(NEEDS_YOU))).toBe("pass");
  expect(await verdictOf("2.6", answering(DIRECT))).not.toBe("pass");
});

test("row 1.11 is red while the old button still opens a prompt", async () => {
  const world = (method: string, text: string) => {
    const calls: unknown[] = [];
    return { setup() {}, tg: { calls }, tap: async () => { calls.push({ method, body: { text } }); } } as unknown as World;
  };
  expect(await verdictOf("1.11", world("answerCallbackQuery", "That button was removed. Write /chief <words>."))).toBe("pass");
  expect(await verdictOf("1.11", world("sendMessage", "Message for chief Neon:"))).not.toBe("pass");
});

test("row 2.1 is red when the reply by hand is some other message", async () => {
  const world = (byHand: string) => ({
    ...answering(DIRECT),
    chiefSends: async (args: string[]) => ({ rc: 0, err: "", sent: [{ method: "sendMessage", chat: DIRECT, body: { text: args.includes("--chief") ? byHand : args.at(-1), reply_parameters: { message_id: 1 } } }] }),
  } as unknown as World);
  expect(await verdictOf("2.1", world("e2e-2.1 by hand"))).toBe("pass");
  expect(await verdictOf("2.1", world("no chief is armed"))).not.toBe("pass");
});

test.each([["2.8", "MERGE-BLOCKED: e2e-2.8 rule"], ["2.9", "e2e-2.9 failure"]])("row %s is red for a send that is some other text", async (id, text) => {
  const world = (sent: string) => {
    const calls: unknown[] = [];
    const call = { ts: 1, verb: "send", id: "live", text: sent, rc: 0 };
    return {
      dir: join(tmpdir(), "tg-e2e-none"), thread: "live", setup() {}, quiet: async () => {}, t3Calls: () => calls, tg: { calls: [] },
      run: async () => { calls.push(call); return { rc: 0, out: "", err: "" }; },
      say: async () => ({ sends: [call], lines: ["x"] }),
    } as unknown as World;
  };
  expect(await verdictOf(id, world(text))).toBe("pass");
  expect(await verdictOf(id, world("something else"))).not.toBe("pass");
});

test.if(posix)("HTTP: a .env in the checkout reaches no bun the rows start", async () => {
  const root = mkdtempSync(join(tmpdir(), "tg-e2e-checkout-"));
  const work = join(root, "work");
  for (const d of [work, join(root, "scripts", "telegram", "e2e")]) mkdirSync(d, { recursive: true });
  copyFileSync(join(import.meta.dir, "world.ts"), join(root, "scripts", "telegram", "e2e", "world.ts"));
  writeFileSync(join(root, "scripts", "telegram", "chief-route.ts"), `console.log(process.env.E2E_PLANTED ?? "clean");\n`);
  writeFileSync(join(root, ".env"), "E2E_PLANTED=leaked\n");
  const { makeWorld } = (await import(join(root, "scripts", "telegram", "e2e", "world.ts"))) as typeof import("./world");
  const world = makeWorld(work, {} as never, "live");
  expect((await world.route([])).out.trim()).toBe("clean");
  expect((await world.run(["bash", "-c", `"${process.execPath}" -e 'console.log(process.env.E2E_PLANTED ?? "clean")'`])).out.trim()).toBe("clean");
  rmSync(root, { recursive: true, force: true });
});

test.if(posix)("HTTP: a child the harness did not build is refused", async () => {
  const dir = mkdtempSync(join(tmpdir(), "tg-e2e-child-"));
  const p = Bun.spawn([process.execPath, "--no-env-file", join(import.meta.dir, "harness.ts"), "--child", "--rows", "none"], { env: { PATH: process.env.PATH!, HOME: dir, TMPDIR: dir, E2E_T3_DIR: dir }, stdin: new Blob([JSON.stringify({ dir })]), stdout: "ignore", stderr: "pipe" });
  expect(await new Response(p.stderr).text()).toContain("only the harness starts this");
  expect(await p.exited).toBe(3);
  rmSync(dir, { recursive: true, force: true });
});

test("the HTTP front records curl-shaped calls and takes only the made-up token", async () => {
  expect(() => makeFakeTelegram("123456:real-looking")).toThrow("made up");
  const dir = mkdtempSync(join(tmpdir(), "tg-e2e-http-"));
  const record = join(dir, "calls.jsonl");
  const tg = makeFakeTelegram("1:e2e-test", record);
  const server = tg.serve();
  const base = `http://127.0.0.1:${server.port}`;
  const call = async (path: string, init?: RequestInit) => await (await fetch(`${base}${path}`, init)).json() as any;
  try {
    const form = new FormData();
    form.set("chat_id", "-100");
    form.set("document", new File(["x"], "spec.md"));
    const sent = await call("/bot1:e2e-test/sendDocument", { method: "POST", body: form });
    expect(sent.result.message_id).toBeGreaterThan(0);
    const enc = await call("/bot1:e2e-test/sendMessage", { method: "POST", body: new URLSearchParams({ chat_id: "7", text: "hi" }) });
    expect(enc.result.message_id).toBe(sent.result.message_id + 1);
    expect((await fetch(`${base}/bot9:e2e-other/getMe`)).status).toBe(401);
    await call("/control/chat", { method: "POST", body: JSON.stringify({ chat_id: -100, members: 3 }) });
    expect((await call("/bot1:e2e-test/getChatMemberCount?chat_id=-100")).result).toBe(3);
    await call("/control/push", { method: "POST", body: JSON.stringify({ callback_query: { id: "c" } }) });
    expect((await call("/bot1:e2e-test/getUpdates?offset=0")).result[0].callback_query.id).toBe("c");
    const rows = readFileSync(record, "utf8").trim().split("\n").map((l) => JSON.parse(l));
    expect(rows[0]).toMatchObject({ method: "sendDocument", chat: -100, file_name: "spec.md", via: "http" });
    expect(rows[1]).toMatchObject({ method: "sendMessage", chat: 7, text: "hi" });
  } finally {
    server.stop(true);
    rmSync(dir, { recursive: true, force: true });
  }
});

test.if(posix)("a relative --json path lands in the caller's folder and survives cleanup", async () => {
  const caller = mkdtempSync(join(tmpdir(), "tg-e2e-reljson-"));
  try {
    const p = Bun.spawn([process.execPath, join(import.meta.dir, "harness.ts"), "--rows", "1.1", "--json", "rel.json"], { cwd: caller, stdout: "pipe", stderr: "pipe" });
    expect(await p.exited).toBe(0);
    const rows = JSON.parse(readFileSync(join(caller, "rel.json"), "utf8")) as { id: string; status: string }[];
    expect(rows.map((r) => r.id)).toEqual(["1.1"]);
    expect(rows[0]!.status).not.toBe("fail");
  } finally {
    rmSync(caller, { recursive: true, force: true });
  }
});
