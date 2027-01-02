// More than one Telegram bot on one computer. The first bot keeps its folders and its key file. Each further bot has a
// name under telegram.bots in ~/.himmel/config.json, a key of its own in the key store, and its own people and messages.
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join } from "node:path";
import { appendOutboxLine, bridgeRoot } from "./bus";
import { defaultAccessPath, loadAccess, operatorChatId } from "./gate";

export const BOT_NAME = /^[a-z][a-z0-9]{0,19}$/;
export const botName = (): string | null => process.env.TELEGRAM_BOT || null;
export const botKey = (name: string): string => `TELEGRAM_BOT_TOKEN_${name.toUpperCase()}`;

const isObject = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);

/** The telegram settings of the bot this process runs: telegram itself for the first bot, telegram.bots.<name> for a further one. */
export function botSection(doc: unknown): unknown {
  const all = isObject(doc) ? doc.telegram : undefined, bot = botName();
  if (!bot) return all;
  return (isObject(all) && isObject(all.bots) ? all.bots[bot] : undefined) ?? {};
}

/** The further bots that are switched on; null when the settings cannot be read, so that nobody is stopped by a typing error. */
export function readBots(dir = process.env.HIMMEL_CONFIG_DIR || join(homedir(), ".himmel")): string[] | null {
  let bots: unknown;
  try { bots = JSON.parse(readFileSync(join(dir, "config.json"), "utf8"))?.telegram?.bots; }
  catch (e) { return (e as NodeJS.ErrnoException).code === "ENOENT" ? [] : null; }
  if (bots === undefined || bots === null) return [];
  if (!isObject(bots)) return null;
  return Object.entries(bots).filter(([name, b]) => BOT_NAME.test(name) && isObject(b) && b.on === true).map(([name]) => name);
}

/** The environment of a further bot: folders of its own, below those of the first bot. */
export function botEnv(name: string): Record<string, string | undefined> {
  const access = defaultAccessPath();
  return { ...process.env, TELEGRAM_BOT: name, BRIDGE_ROOT: join(bridgeRoot(), "bots", name),
    TELEGRAM_ACCESS_PATH: join(dirname(access), "bots", name, basename(access)) };
}

const above = (path: string): string => dirname(dirname(path));
export const firstRoot = (root = bridgeRoot()): string => botName() ? above(root) : root;
/** The file with the key of the first bot. */
export const firstEnvPath = (): string => process.env.TELEGRAM_ENV ?? join(homedir(), ".claude", "channels", "telegram", ".env");
export const firstAccessPath = (path = defaultAccessPath()): string => botName() ? join(above(dirname(path)), basename(path)) : path;

/** Warnings of every bot go through the first one, to its first person. */
export async function warnFirstBot(text: string): Promise<void> {
  const chat = operatorChatId(await loadAccess(firstAccessPath()));
  if (chat === null) { console.error("[bots] a warning has no private chat to go to"); return; }
  await appendOutboxLine(firstRoot(), chat, { text });
}
