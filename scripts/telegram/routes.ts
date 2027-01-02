//   bun scripts/telegram/routes.ts show [--json]   each group, its chat, state and source
//   bun scripts/telegram/routes.ts discover        names the chats the bot has seen; writes nothing
//   bun scripts/telegram/routes.ts ping            one test line to each configured group
import { lstatSync, readFileSync, readdirSync, realpathSync, statSync } from "node:fs";
import { execFileSync, spawnSync } from "node:child_process";
import { homedir } from "node:os";
import { dirname, isAbsolute, join } from "node:path";
import type { Access } from "./gate";
import { BOT_NAME, botEnv, botName, botSection } from "./bots";
import { readSeen, seenRows, seenText } from "./seen";

export const ROUTE_GROUPS = ["needs-you", "errors", "go-grants", "sign-in", "spec-copy"] as const;
export type RouteGroup = (typeof ROUTE_GROUPS)[number];
export const TWO_WAY_KEYS = ["front-desk", "direct-chief", "clippings"] as const;
export const CHAT_KEYS = [...ROUTE_GROUPS, ...TWO_WAY_KEYS] as const;
export type ChatKey = (typeof CHAT_KEYS)[number];
export const isRouteGroup = (g: unknown): g is RouteGroup => typeof g === "string" && (ROUTE_GROUPS as readonly string[]).includes(g);

export const OLD_KEYS = { errors: "TELEGRAM_ALERTS_CHAT_ID", "needs-you": "TELEGRAM_STATUS_CHAT_ID" } as const;
type OldKey = (typeof OLD_KEYS)[keyof typeof OLD_KEYS];
export type KindGroupKeys = Partial<Record<OldKey, string>>;
export type ChatEntry = { value: string; state?: string; profile?: string; from: "config.json" | OldKey };
export type Routes = { chats: Partial<Record<ChatKey, ChatEntry>>; defaultChief: string | null; problem: string | null };
export type GroupState = "ok" | "unset" | "invalid";

export const configDir = (): string => process.env.HIMMEL_CONFIG_DIR || join(homedir(), ".himmel");
const missing = (path: string, e: unknown) => (e as NodeJS.ErrnoException).code === "ENOENT" && !lstatSync(path, { throwIfNoEntry: false });

export function readKindGroupKeys(dir = configDir()): KindGroupKeys {
  const keys: KindGroupKeys = {};
  for (const file of ["himmel.conf.local", "himmel.conf"]) {
    let raw: string;
    try { raw = readFileSync(join(dir, file), "utf8"); }
    catch (e) {
      if (missing(join(dir, file), e)) continue;
      console.error(`[routes] ${file} not read, so it and the layers under it set no group: ${e instanceof Error ? e.message : e}`);
      break;
    }
    const set: KindGroupKeys = {};
    for (const line of raw.split(/\r?\n/)) {
      const m = /^\s*(?:export\s+)?(TELEGRAM_(?:ALERTS|STATUS)_CHAT_ID)\s*=(.*)$/.exec(line);
      if (!m) continue;
      const v = m[2].trim();
      const quoted = /^(["'])(.*?)\1(?:\s+#.*)?$/.exec(v);
      set[m[1] as OldKey] = quoted ? quoted[2] : v.replace(/\s+#.*$/, "");
    }
    for (const key of Object.values(OLD_KEYS)) if (!keys[key] && set[key]) keys[key] = set[key];
  }
  return keys;
}

const isObject = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);

function listedChats(listed: Record<string, unknown> | undefined): Routes["chats"] {
  const chats: Routes["chats"] = {};
  for (const key of botName() ? (["clippings"] as const) : CHAT_KEYS) {
    const e = listed?.[key];
    if (e === undefined || e === null) continue;
    if (!isObject(e)) { chats[key] = { value: `not an object: ${JSON.stringify(e)}`, from: "config.json" }; continue; }
    if (e.id === undefined || e.id === null || e.id === "") continue;
    chats[key] = {
      value: typeof e.id === "number" || typeof e.id === "string" ? String(e.id) : JSON.stringify(e.id),
      ...(typeof e.state === "string" ? { state: e.state } : {}),
      ...(typeof e.profile === "string" ? { profile: e.profile } : {}),
      from: "config.json",
    };
  }
  return chats;
}

export function readRoutes(dir = configDir()): Routes {
  const none = (problem: string): Routes => {
    console.error(`[routes] ${problem}, so no group is set and every line goes to the DM`);
    return { chats: {}, defaultChief: null, problem };
  };
  const file = join(dir, "config.json");
  let section: unknown;
  try { section = botSection(JSON.parse(readFileSync(file, "utf8"))); }
  catch (e) {
    if (!missing(file, e)) return none(`config.json not read: ${e instanceof Error ? e.message : e}`);
  }
  if (section !== undefined && !isObject(section)) return none("config.json: telegram is not an object");
  const listed = isObject(section) ? section.chats : undefined;
  if (listed !== undefined && !isObject(listed)) return none("config.json: telegram.chats is not an object");
  const chats = listedChats(listed);
  const old = botName() ? {} : readKindGroupKeys(dir);
  for (const [group, key] of Object.entries(OLD_KEYS) as [RouteGroup, OldKey][]) {
    if (!chats[group] && old[key]) chats[group] = { value: old[key]!, from: key };
  }
  const chief = isObject(section) && !botName() ? section.default_chief : undefined;
  return { chats, defaultChief: typeof chief === "string" && chief ? chief : null, problem: null };
}

export function gitDir(args: string[], cwd: string): string | null {
  try {
    return execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], env: { ...process.env, GIT_DIR: undefined, GIT_WORK_TREE: undefined } as NodeJS.ProcessEnv }).trim() || null;
  } catch { return null; }
}
export function projectSettingsFiles(cwd: string): string[] {
  const common = gitDir(["rev-parse", "--path-format=absolute", "--git-common-dir"], cwd);
  return [cwd, gitDir(["rev-parse", "--show-toplevel"], cwd), common ? dirname(common) : null]
    .filter((r, i, a): r is string => !!r && a.indexOf(r) === i)
    .flatMap((r) => [join(r, ".claude", "settings.json"), join(r, ".claude", "settings.local.json")]);
}

/** Only the owner of this computer's subscription starts an answer; the owner can let others ask, for each bot. */
export function othersMayAsk(dir = configDir()): boolean {
  try { return (botSection(JSON.parse(readFileSync(join(dir, "config.json"), "utf8"))) as Record<string, unknown> | undefined)?.othersMayAsk === true; }
  catch { return false; }
}

export type BotProject = { path: string | null; problem: string | null };
export function readBotProject(dir = configDir(), home = homedir()): BotProject {
  const file = join(dir, "config.json");
  let set: unknown;
  try { set = (botSection(JSON.parse(readFileSync(file, "utf8"))) as Record<string, unknown> | undefined)?.project; }
  catch (e) { if (!missing(file, e)) console.error(`[routes] config.json not read, so the private chat knows no project: ${e instanceof Error ? e.message : e}`); }
  if (set === undefined || set === null || set === "") return { path: null, problem: null };
  const bad = (why: string): BotProject => ({ path: null, problem: `${typeof set === "string" ? set : JSON.stringify(set)} ${why}` });
  if (typeof set !== "string" || !isAbsolute(set)) return bad("is not a full path");
  try {
    const path = realpathSync(set);
    if (!statSync(path).isDirectory()) return bad("is not a folder");
    if (`${realpathSync(home)}/`.startsWith(path === "/" ? path : `${path}/`)) return bad("holds the whole home folder, not one project");
    const files = projectSettingsFiles(path);
    for (let d = dirname(path); d !== dirname(d); d = dirname(d)) files.push(join(d, ".claude", "settings.json"), join(d, ".claude", "settings.local.json"));
    for (const f of files) {
      if (!statSync(f, { throwIfNoEntry: false })) continue;
      try { if (!isObject(JSON.parse(readFileSync(f, "utf8")))) return bad(`cannot be opened: ${f} holds no settings`); }
      catch { return bad(`cannot be opened: ${f} is not valid JSON or cannot be read`); }
    }
    return { path, problem: null };
  } catch { return bad("is not there or cannot be opened"); }
}

const GROUP_ID = /^-[1-9][0-9]{0,15}$/;
const listedPolicy = (access: Access | null, id: string) =>
  Object.prototype.hasOwnProperty.call(access?.groups ?? {}, id) ? access!.groups![id] : undefined;

export const isReplyChat = (entry: ChatEntry | undefined, access: Access | null): boolean =>
  !!entry && entry.state === "reply" && listedPolicy(access, entry.value)?.mode === "reply";

export const ANSWERED_GROUPS: readonly RouteGroup[] = ["go-grants"];

export function groupChat(entry: ChatEntry | undefined, access: Access | null, group?: RouteGroup): { state: GroupState; chat: number | null } {
  if (!entry || entry.value === "") return { state: "unset", chat: null };
  if (!GROUP_ID.test(entry.value) || !Number.isSafeInteger(Number(entry.value))) return { state: "invalid", chat: null };
  if (group && ANSWERED_GROUPS.includes(group) && !isReplyChat(entry, access)) return { state: "invalid", chat: null };
  const policy = listedPolicy(access, entry.value);
  if (policy && !isReplyChat(entry, access)) return { state: "invalid", chat: null };
  return { state: "ok", chat: Number(entry.value) };
}

export type RouteRow = { group: string; chat: number | null; state: string; from: string | null; value: string | null; chat_state: string | null; profile: string | null };

export function routeRows(access: Access | null, routes: Routes, dm: number | null): RouteRow[] {
  const rows: RouteRow[] = [{ group: "dm", chat: dm, state: "fixed", from: "access.json", value: null, chat_state: null, profile: null }];
  for (const group of ROUTE_GROUPS) {
    const e = routes.chats[group];
    const to = groupChat(e, access, group);
    rows.push({ group, chat: to.chat ?? dm, state: to.state, from: e?.from ?? null, value: e?.value ?? null, chat_state: e?.state ?? null, profile: null });
  }
  rows.push({ group: "alerts", chat: null, state: "monitor", from: "TELEGRAM_MONITOR_CHAT_ID in the bridge env", value: null, chat_state: null, profile: null });
  for (const key of TWO_WAY_KEYS) {
    const e = routes.chats[key];
    const valid = !!e && GROUP_ID.test(e.value) && Number.isSafeInteger(Number(e.value));
    const state = !e ? "unset" : !valid ? "invalid" : listedPolicy(access, e.value) ? "ok" : "unlisted";
    rows.push({ group: key, chat: valid ? Number(e!.value) : null, state, from: e?.from ?? null, value: e?.value ?? null, chat_state: e?.state ?? null, profile: e?.profile ?? null });
  }
  return rows;
}

export function showText(rows: RouteRow[], routes: Routes): string {
  const out = rows.map((r) => {
    const fell = ROUTE_GROUPS.includes(r.group as RouteGroup) && r.state !== "ok" ? " (its lines go to the DM)" : "";
    return `${r.group} chat=${r.chat ?? "none"} state=${r.state}${fell} from=${r.from ?? "none"}${r.value !== null && r.state !== "ok" ? ` value=${r.value}` : ""}${r.chat_state ? ` chat-state=${r.chat_state}` : ""}${r.profile ? ` profile=${r.profile}` : ""}`;
  });
  out.push(`default_chief=${routes.defaultChief ?? "none"}`);
  if (routes.problem) out.push(`problem: ${routes.problem}`);
  return out.join("\n");
}

const TITLE_WORDS: [string, string][] = [
  ["needs-you", "needs you"], ["errors", "errors"], ["go-grants", "go grants"], ["sign-in", "sign in"], ["spec-copy", "spec copy"],
  ["front-desk", "front desk"], ["direct-chief", "direct chief"], ["clippings", "clippings"], ["alerts", "alerts"], ["sudo", "sudo"],
];
export function matchKey(title: string): string | null {
  const t = ` ${title.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim()} `;
  return TITLE_WORDS.find(([, words]) => t.includes(` ${words} `))?.[0] ?? null;
}

export function seenIds(journal: string, sessionNames: string[]): number[] {
  const ids = new Set<number>();
  for (const m of journal.matchAll(/gated out chat (-[1-9][0-9]{0,15})\b/g)) ids.add(Number(m[1]));
  for (const n of sessionNames) { const m = /^group_(-[1-9][0-9]{0,15})$/.exec(n); if (m) ids.add(Number(m[1])); }
  return [...ids].filter(Number.isSafeInteger);
}

export type ChatInfo = { id: number; ok: true; title: string; type: string } | { id: number; ok: false; why: string; movedTo?: number };
export async function getChat(token: string, id: number, f: typeof fetch = fetch): Promise<ChatInfo> {
  try {
    const res = await f(`https://api.telegram.org/bot${token}/getChat?chat_id=${id}`, { signal: AbortSignal.timeout(10_000) });
    const j: any = await res.json().catch(() => ({}));
    if (j?.ok === true) return { id, ok: true, title: String(j.result?.title ?? ""), type: String(j.result?.type ?? "") };
    const moved = Number(j?.parameters?.migrate_to_chat_id);
    return { id, ok: false, why: String(j?.description ?? `HTTP ${res.status}`), ...(Number.isSafeInteger(moved) && moved !== 0 ? { movedTo: moved } : {}) };
  } catch (e) { return { id, ok: false, why: (e as Error)?.name ?? "error" }; }
}

const ACCESS_SHAPE: Record<string, object> = {
  "needs-you": { state: "reply" }, errors: { state: "reply" }, "go-grants": { state: "reply" }, "sign-in": { state: "reply" },
  "spec-copy": { state: "out" }, "front-desk": { profile: "front-desk" }, "direct-chief": { profile: "chief-inbox" }, clippings: { profile: "clip" },
};

export function discoverText(infos: ChatInfo[], operator: number | null, defaultChief: string | null): string {
  const byKey = new Map<string, number>();
  const notes: string[] = [];
  for (const c of infos) {
    if (!c.ok) { notes.push(c.movedTo !== undefined ? `# ${c.id} moved to ${c.movedTo} (Telegram made it a supergroup): use ${c.movedTo}` : `# ${c.id}: getChat refused (${c.why})`); continue; }
    if (c.type !== "group" && c.type !== "supergroup") { notes.push(`# ${c.id} "${c.title}" is a ${c.type || "chat of unknown type"}, not a group`); continue; }
    const key = matchKey(c.title);
    if (!key) { notes.push(`# not matched: ${c.id} "${c.title}"`); continue; }
    if (byKey.has(key)) { notes.push(`# ${c.id} "${c.title}" also matches ${key}; kept ${byKey.get(key)}`); continue; }
    byKey.set(key, c.id);
  }
  const chats: Record<string, object> = {};
  for (const key of CHAT_KEYS) if (byKey.has(key)) chats[key] = { id: byKey.get(key), ...ACCESS_SHAPE[key] };
  const op = operator === null ? "<your Telegram user id>" : String(operator);
  const out = ["# 1. ~/.himmel/config.json: the telegram section", JSON.stringify({ telegram: { default_chief: defaultChief ?? "<the chief name>", chats } }, null, 2), "",
    "# 2. access.json: these lines under \"groups\""];
  for (const key of CHAT_KEYS) {
    if (!byKey.has(key) || key === "spec-copy") continue;
    const reply = (ACCESS_SHAPE[key] as { state?: string }).state === "reply";
    out.push(`"${byKey.get(key)}": ${JSON.stringify(reply ? { mode: "reply", allowFrom: [op] } : { allowFrom: [op] })},`);
  }
  out.push("", "# 3. the bridge env file", byKey.has("alerts") ? `TELEGRAM_MONITOR_CHAT_ID=${byKey.get("alerts")}` : "# no alerts group found: TELEGRAM_MONITOR_CHAT_ID stays as it is");
  out.push("", "# 4. root sudo config", byKey.has("sudo") ? `# sudo: set "notice_chat_id": ${byKey.get("sudo")} in /etc/himmel/afk-sudo.json (the command comes with the afk-sudo change)` : "# no sudo group found");
  if (notes.length) out.push("", ...notes);
  return out.join("\n");
}

export async function ping(root: string, access: Access | null, routes: Routes, dm: number | null): Promise<string[]> {
  if (dm === null) throw new Error("no operator chat in access.json, so a refused ping has nowhere to go");
  const { replyViaOutbox } = await import("./poller");
  const { spoolMonitor } = await import("./chief-route");
  const out: string[] = [];
  for (const row of routeRows(access, routes, dm)) {
    if (row.group === "dm") continue;
    const line = `route-ping: this is the ${row.group} group; its lines land here.`;
    if (row.group === "alerts") { await spoolMonitor(root, line, "route-ping"); out.push("alerts: queued to the monitor chat"); continue; }
    const sendable = row.state === "ok" || row.state === "unlisted";
    if (!sendable || row.chat === null) { out.push(`${row.group}: ${row.state}, no ping sent`); continue; }
    await replyViaOutbox(root, row.chat, line, undefined, undefined, undefined, undefined, undefined, true, { chat: dm, group: row.group });
    out.push(`${row.group}: queued to ${row.chat}`);
  }
  return out;
}

if (import.meta.main) {
  const [verb, ...args] = process.argv.slice(2);
  const usage = "usage: bun scripts/telegram/routes.ts show [--json] | discover | seen [--json] | ping   (--bot <name> for a further bot)";
  const at = args.indexOf("--bot");
  if (at >= 0) {
    const [, name = ""] = args.splice(at, 2);
    if (!BOT_NAME.test(name)) { console.error(usage); process.exit(2); }
    Object.assign(process.env, botEnv(name));
  }
  const { loadAccess, operatorChatId } = await import("./gate");
  const { defaultRoot } = await import("./bus");
  const access = await loadAccess();
  const dm = operatorChatId(access);
  const routes = readRoutes();
  if (verb === "show" && (args.length === 0 || (args.length === 1 && args[0] === "--json"))) {
    const rows = routeRows(access, routes, dm);
    console.log(args.length ? JSON.stringify(rows) : showText(rows, routes));
  } else if (verb === "seen" && (args.length === 0 || (args.length === 1 && args[0] === "--json"))) {
    const rows = seenRows(readSeen(defaultRoot()), access);
    console.log(args.length ? JSON.stringify(rows) : seenText(rows));
  } else if (verb === "discover" && args.length === 0) {
    const journal = spawnSync("journalctl", ["--user", "-o", "cat", "--no-pager", "-n", "100000"], { encoding: "utf8", maxBuffer: 1 << 28 }).stdout ?? "";
    let names: string[] = [];
    try { names = readdirSync(join(defaultRoot(), "sessions")); } catch {}
    const configured = Object.values(routes.chats).map((e) => Number(e!.value)).filter((n) => Number.isSafeInteger(n) && n < 0);
    const ids = [...new Set([...seenIds(journal, names), ...configured])];
    const { loadBridgeEnv } = await import("./poller");
    const token = (await loadBridgeEnv()).TELEGRAM_BOT_TOKEN!;
    const infos: ChatInfo[] = [];
    for (const id of ids) infos.push(await getChat(token, id));
    console.log(discoverText(infos, dm, routes.defaultChief));
  } else if (verb === "ping" && args.length === 0) {
    try { for (const l of await ping(defaultRoot(), access, routes, dm)) console.log(l); }
    catch (e) { console.error(`routes: ${e instanceof Error ? e.message : e}`); process.exit(1); }
  } else {
    console.error(usage);
    process.exit(2);
  }
}
