import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { makeFakeTelegram } from "./fake-telegram";
import { DIRECT, OPERATOR } from "./world";

const posix = process.platform !== "win32";

describe.if(posix)("the harness against the real poller", () => {
  let dir = "";
  let run = "";
  beforeAll(async () => {
    dir = mkdtempSync(join(tmpdir(), "tg-e2e-test-"));
    const p = Bun.spawn([process.execPath, join(import.meta.dir, "harness.ts"), "--json", join(dir, "rows.json")], { stdout: "pipe", stderr: "pipe" });
    const [table, err, rc] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited]);
    run = `${rc} ${err}\n${table}`;
  }, 300_000);
  afterAll(() => rmSync(dir, { recursive: true, force: true }));

  test("every path is printed and none fails", () => {
    expect(run).toStartWith("0 ");
    const rows = JSON.parse(readFileSync(join(dir, "rows.json"), "utf8")) as { id: string; status: string; ms: { thread: number | null } }[];
    const ids = rows.map((r) => r.id);
    for (let i = 1; i <= 16; i++) expect(ids.some((id) => id === `1.${i}` || id === `1.${i}a`)).toBe(true);
    for (let i = 1; i <= 10; i++) expect(ids).toContain(`2.${i}`);
    expect(ids).toContain("M1");
    expect(ids).toContain("M2");
    expect(rows.filter((r) => r.status === "fail")).toEqual([]);
    expect(rows.find((r) => r.id === "1.6")!.ms.thread).not.toBeNull();
  });
});

const serve = join(import.meta.dir, "serve.ts");

async function firstLine(reader: ReadableStreamDefaultReader<Uint8Array>): Promise<{ url: string; dir: string }> {
  const { value } = await reader.read();
  return JSON.parse(new TextDecoder().decode(value).split("\n")[0]);
}

async function drain(reader: ReadableStreamDefaultReader<Uint8Array>): Promise<void> {
  while (!(await reader.read()).done);
}

describe.if(posix)("serve --poller", () => {
  let dir = "";
  let server: ReturnType<typeof Bun.spawn> | undefined;
  let out: ReadableStreamDefaultReader<Uint8Array>;
  let sent: unknown;
  let verbs: string[] = [];
  beforeAll(async () => {
    dir = mkdtempSync(join(tmpdir(), "tg-e2e-caller-"));
    const stub = join(dir, "real-t3");
    writeFileSync(stub, `#!/bin/sh\necho "$@" >> "${join(dir, "real-t3.log")}"\nexit 1\n`, { mode: 0o755 });
    const env = { PATH: process.env.PATH!, HOME: dir, T3_SEND_BIN: stub, T3_ACP_MCP_NODE: stub, T3_ACP_MCP_ENTRYPOINT: stub };
    const p = Bun.spawn([process.execPath, serve, "--record", join(dir, "calls.jsonl"), "--poller"], { env, stdout: "pipe", stderr: "ignore" });
    server = p;
    out = p.stdout.getReader();
    const first = await firstLine(out);
    const push = (chat: number, text: string) => fetch(`${first.url}/control/push`, { method: "POST", body: JSON.stringify({ message: { message_id: 1, date: Math.floor(Date.now() / 1000), chat: { id: chat }, from: { id: OPERATOR }, text } }) });
    await push(DIRECT, "e2e serve words");
    await push(OPERATOR, "/chiefs");
    sent = await (await fetch(`${first.url}/control/wait?method=sendMessage`)).json();
    const calls = join(first.dir, "calls.jsonl");
    verbs = existsSync(calls) ? readFileSync(calls, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l).verb) : [];
  }, 60_000);
  afterAll(async () => {
    server?.kill();
    await drain(out);
    rmSync(dir, { recursive: true, force: true });
  });

  test("the real poller answers through a fake the HTTP callers share", () => {
    expect(sent).toMatchObject({ via: "fetch" });
  });

  test("HTTP: the caller's T3 command is never run", () => {
    expect(existsSync(join(dir, "real-t3.log"))).toBe(false);
    expect(verbs).toContain("send");
  });
});

test.if(posix)("HTTP: nothing is left after the parent is killed", async () => {
  const dir = mkdtempSync(join(tmpdir(), "tg-e2e-orphan-"));
  const p = Bun.spawn(["/bin/sh", "-c", `"$0" "$@" & wait`, process.execPath, serve, "--record", join(dir, "calls.jsonl"), "--poller"], { env: { PATH: process.env.PATH!, HOME: dir }, stdout: "pipe", stderr: "ignore" });
  const out = p.stdout.getReader();
  const first = await firstLine(out);
  p.kill("SIGKILL");
  await drain(out);
  expect(existsSync(first.dir)).toBe(false);
  expect(await fetch(`${first.url}/control/calls`).then(() => "up", () => "gone")).toBe("gone");
  rmSync(dir, { recursive: true, force: true });
});

test.if(posix)("HTTP: a real token is refused", async () => {
  const dir = mkdtempSync(join(tmpdir(), "tg-e2e-token-"));
  writeFileSync(join(dir, "telegram.env"), "TELEGRAM_BOT_TOKEN=123456:real-looking\n");
  const p = Bun.spawn([process.execPath, serve, "--record", join(dir, "calls.jsonl"), "--poller"], { env: { PATH: process.env.PATH!, HOME: dir, TELEGRAM_ENV: join(dir, "telegram.env") }, stdout: "ignore", stderr: "ignore" });
  expect(await p.exited).toBe(2);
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
