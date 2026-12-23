#!/usr/bin/env bun
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { makeFakeTelegram } from "./fake-telegram";
import { scratchEnv } from "./scratch";
import { CHIEF, FIXTURE_THREAD, makeWorld } from "./world";

const USAGE = `usage: bun scripts/telegram/e2e/serve.ts --record <calls.jsonl> [--token 1:e2e-<word>] [--poller]
Serves the fake Telegram on 127.0.0.1 and prints {"url","token","record"} as its first line.
  POST /bot<token>/<method>   the Bot API (json, url-encoded or multipart)
  POST /control/push          body: an update without update_id, {"message":{...}} or {"callback_query":{...}}
  POST /control/chat          {"chat_id":-100,"type":"group","title":"x","members":3}
  GET  /control/calls         every call so far
  GET  /control/wait?method=  answers with the first call of that method, waiting for it
--poller also runs the real poller against the same fake, in a new scratch folder with a stub T3 command.
Nothing of the caller's environment reaches it but PATH and LANG; the first line also names "dir", where
access.json, bridge/ and home/.himmel/config.json live. A TELEGRAM_ENV that holds a real token is refused.
It ends when the process that started it ends.`;

const flag = (name: string): string | undefined => {
  const i = process.argv.indexOf(name);
  return i < 0 ? undefined : process.argv[i + 1];
};

const stop = (why: string): never => {
  console.error(why);
  process.exit(2);
};

const whenOrphaned = (then: () => void): void => {
  const parent = process.ppid;
  setInterval(() => {
    try { process.kill(parent, 0); } catch { then(); }
  }, 500);
};

const record = resolve(flag("--record") ?? stop(USAGE));
const token = flag("--token") ?? "1:e2e-fake-token";
const poller = process.argv.includes("--poller");
const scratch = process.env.E2E_SERVE_DIR;

if (poller && !scratch) {
  const file = process.env.TELEGRAM_ENV;
  if (file) {
    const held = [...readFileSync(file, "utf8").matchAll(/^\s*(?:export\s+)?TELEGRAM_BOT_TOKEN\s*=\s*["']?([^"'\s]*)/gm)];
    if (!held.length || !held.every((m) => m[1].startsWith("1:e2e-"))) stop("serve: TELEGRAM_ENV must hold a made-up token");
  }
  makeFakeTelegram(token);
  const dir = mkdtempSync(join(tmpdir(), "tg-e2e-serve-"));
  const child = Bun.spawn([process.execPath, import.meta.path, "--record", record, "--token", token, "--poller"], {
    cwd: dir, env: { ...scratchEnv(dir, token), E2E_SERVE_DIR: dir }, stdin: "ignore", stdout: "inherit", stderr: "inherit",
  });
  whenOrphaned(() => process.exit(0));
  const rc = await child.exited;
  rmSync(dir, { recursive: true, force: true });
  process.exit(rc);
}

const tg = makeFakeTelegram(token, record);
const server = tg.serve();
if (server.hostname !== "127.0.0.1") stop("serve: the fake must listen on 127.0.0.1");
whenOrphaned(() => {
  if (scratch) rmSync(scratch, { recursive: true, force: true });
  process.exit(0);
});
if (poller) {
  globalThis.fetch = tg.fetch;
  makeWorld(scratch!, tg, FIXTURE_THREAD).setup({ defaultChief: CHIEF, registry: { [CHIEF]: FIXTURE_THREAD } });
}
process.stdout.write(JSON.stringify({ url: `http://127.0.0.1:${server.port}`, token, record, dir: scratch }) + "\n");
if (poller) {
  const { main } = await import("../poller");
  await main();
}
