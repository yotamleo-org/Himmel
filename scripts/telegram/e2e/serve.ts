#!/usr/bin/env bun
import { resolve } from "node:path";
import { makeFakeTelegram } from "./fake-telegram";

const USAGE = `usage: bun scripts/telegram/e2e/serve.ts --record <calls.jsonl> [--token 1:e2e-<word>]
Serves the fake Telegram on 127.0.0.1 and prints {"url","token","record"} as its first line.
  POST /bot<token>/<method>   the Bot API (json, url-encoded or multipart)
  POST /control/push          body: an update without update_id, {"message":{...}} or {"callback_query":{...}}
  POST /control/chat          {"chat_id":-100,"type":"group","title":"x","members":3}
  GET  /control/calls         every call so far
  GET  /control/wait?method=  answers with the first call of that method, waiting for it
It runs no poller. It ends when the process that started it ends.`;

const flag = (name: string): string | undefined => {
  const i = process.argv.indexOf(name);
  return i < 0 ? undefined : process.argv[i + 1];
};

const stop = (why: string): never => {
  console.error(why);
  process.exit(2);
};

if (process.argv.includes("--poller")) stop(USAGE);
const record = resolve(flag("--record") ?? stop(USAGE));
const token = flag("--token") ?? "1:e2e-fake-token";
const server = makeFakeTelegram(token, record).serve();
const parent = process.ppid;
setInterval(() => { // t13b-ok: a test helper's own check that its parent still lives, no service; it ends with the parent
  try { process.kill(parent, 0); } catch { process.exit(0); }
}, 500);
process.stdout.write(JSON.stringify({ url: `http://127.0.0.1:${server.port}`, token, record }) + "\n");
