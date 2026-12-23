#!/usr/bin/env bun
import { realpathSync } from "node:fs";
import { userInfo } from "node:os";
import { makeFakeTelegram } from "./fake-telegram";

const USAGE = `usage: bun scripts/telegram/e2e/serve.ts --record <calls.jsonl> [--token 1:e2e-<word>] [--poller]
Serves the fake Telegram on 127.0.0.1 and prints {"url","token","record"} as its first line.
  POST /bot<token>/<method>   the Bot API (json, url-encoded or multipart)
  POST /control/push          body: an update without update_id, {"message":{...}} or {"callback_query":{...}}
  POST /control/chat          {"chat_id":-100,"type":"group","title":"x","members":3}
  GET  /control/calls         every call so far
  GET  /control/wait?method=  answers with the first call of that method, waiting for it
--poller also runs the real poller in this process against the same fake; it then needs a scratch
HOME, BRIDGE_ROOT, TELEGRAM_ACCESS_PATH, TELEGRAM_ENV (holding the made-up token) and HIMMEL_CONFIG_DIR.`;

const flag = (name: string): string | undefined => {
  const i = process.argv.indexOf(name);
  return i < 0 ? undefined : process.argv[i + 1];
};

const stop = (why: string): never => {
  console.error(why);
  process.exit(2);
};

const record = flag("--record") ?? stop(USAGE);
const token = flag("--token") ?? "1:e2e-fake-token";
const poller = process.argv.includes("--poller");
const needed = ["BRIDGE_ROOT", "TELEGRAM_ACCESS_PATH", "TELEGRAM_ENV", "HIMMEL_CONFIG_DIR"].filter((k) => !process.env[k]);
if (poller && needed.length) stop(`serve: --poller needs a scratch ${needed.join(", ")}`);
if (poller && (!process.env.HOME || realpathSync(process.env.HOME) === realpathSync(userInfo().homedir))) stop("serve: --poller needs a scratch HOME; the poller writes approvals under it");
const tg = makeFakeTelegram(token, record);
const server = tg.serve();
process.stdout.write(JSON.stringify({ url: `http://127.0.0.1:${server.port}`, token, record }) + "\n");
if (poller) {
  delete process.env.TELEGRAM_BOT_TOKEN;
  globalThis.fetch = tg.fetch;
  const { main } = await import("../poller");
  await main();
}
