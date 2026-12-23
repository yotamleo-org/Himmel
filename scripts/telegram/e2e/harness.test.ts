import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { makeFakeTelegram } from "./fake-telegram";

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
