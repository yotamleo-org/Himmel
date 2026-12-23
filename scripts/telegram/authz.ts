import { createHash, createPublicKey, verify, type KeyObject } from "node:crypto";
import { lstatSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { GROUP_ANONYMOUS_BOT_ID, loadAccess, operatorChatId, type Access } from "./gate";

export type Tier = "observe" | "approve" | "full";
export type Mode = "unmanaged" | "managed" | "locked";

export type Grant = { tier: Tier; tool_prompts?: boolean; scope_repo?: string; expires_at?: string | null };
export type Chat = {
  kind: "private" | "group" | "supergroup";
  is_forum?: boolean;
  require_mention?: boolean;
  member_chat?: boolean;
  reply_mode?: boolean;
  unbound_topics?: "ignore" | "general";
  grants: Record<string, Grant>;
  bindings?: Record<string, Record<string, unknown>>;
};
export type Bot = {
  username: string;
  kind: "two_way" | "send_only";
  role: "main" | "bridge" | "monitor" | "relay";
  primary: boolean;
  bridge_root: string | null;
  created_event: number;
  chats: Record<string, Chat>;
};
export type Route = {
  event_class: string;
  scope_repo: string;
  sink: "t3" | "telegram" | "both";
  bot_id: string | null;
  chat_id: string | null;
  topic_id: number;
  t3_thread: string | null;
};
export type RoleName = "main" | "bridge" | "monitor" | "relay" | "notice" | "pending";
export type GrantsDoc = {
  schema: 2;
  seq: number;
  issued_event: number;
  issued_at: string;
  station_id: string;
  operator: string;
  bots: Record<string, Bot>;
  roles: Record<RoleName, string[]>;
  external: Record<string, { role: "bridge" | "notice" | "relay"; pending: boolean; source: "bots.json" | "repo-env" }>;
  roots: Record<string, { bot_id: string; created_event: number }>;
  routes: Route[];
};

export type Ctx = {
  mode: Mode;
  botId: string;
  operator: string | null;
  doc: GrantsDoc | null;
  access: Access | null;
  seq: number;
  reason: string | null;
};
export type PinSource = { path: string; checkOwner: boolean };
export type GrantsSources = {
  stationId?: string;
  grantsPath?: string;
  accessPath?: string;
  highWaterPath?: string;
  sudoConfigPath?: string;
};

export const SIGNING_DOMAIN = "himmel-telegram-grants-v1\0";
const SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const RESERVED_ID = String(GROUP_ANONYMOUS_BOT_ID);

export const defaultPinPath = () =>
  process.platform === "darwin" ? "/Library/Application Support/himmel/approval.pub" : "/etc/himmel/approval.pub";

const stateDir = () => process.env.TELEGRAM_STATE_DIR ?? join(homedir(), ".claude", "channels", "telegram");

class Refused extends Error {}
function need(condition: unknown, reason: string): asserts condition {
  if (!condition) throw new Refused(reason);
}

function checkRootFile(path: string, checkOwner: boolean, label: string): void {
  let current = resolve(path);
  const file = lstatSync(current);
  need(file.isFile(), `${label}-not-regular`);
  need((file.mode & 0o022) === 0, `${label}-writable`);
  need(!checkOwner || file.uid === 0, `${label}-owner`);
  while (dirname(current) !== current) {
    current = dirname(current);
    const dir = lstatSync(current);
    need(dir.isDirectory(), `${label}-dir-not-directory`);
    const fixtureSticky = !checkOwner && (dir.mode & 0o1000) !== 0;
    need((dir.mode & 0o022) === 0 || fixtureSticky, `${label}-dir-writable`);
    need(!checkOwner || dir.uid === 0, `${label}-dir-owner`);
  }
}

function fromBase64Url(text: unknown, reason: string): Buffer {
  need(typeof text === "string" && /^[A-Za-z0-9_-]+$/.test(text), reason);
  const bytes = Buffer.from(text, "base64url");
  need(bytes.toString("base64url") === text, reason);
  return bytes;
}

export function parsePin(text: string): Map<string, KeyObject> {
  const lines = text.replace(/\n$/, "").split("\n");
  const keys = new Map<string, KeyObject>();
  for (const line of lines) {
    const match = /^ed25519 ([0-9a-f]{16}) ([A-Za-z0-9_-]+)$/.exec(line);
    need(match, "pin-malformed");
    const raw = fromBase64Url(match[2], "pin-malformed");
    need(raw.length === 32, "pin-malformed");
    need(createHash("sha256").update(raw).digest("hex").slice(0, 16) === match[1], "pin-key-mismatch");
    keys.set(match[1], createPublicKey({ key: Buffer.concat([SPKI_PREFIX, raw]), format: "der", type: "spki" }));
  }
  return keys;
}

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => typeof v === "object" && v !== null && !Array.isArray(v);
const isPositive = (v: unknown): v is number => Number.isSafeInteger(v) && (v as number) > 0;
const isUserId = (v: unknown): v is string => typeof v === "string" && /^[1-9][0-9]{0,14}$/.test(v);
const isChatId = (v: string) => /^-?[1-9][0-9]{0,15}$/.test(v) && v !== RESERVED_ID;
const isScope = (v: unknown) => typeof v === "string" && v.length >= 1 && v.length <= 200 && v === v.toLowerCase();
const optionalBool = (v: unknown) => v === undefined || typeof v === "boolean";
function isInstant(v: unknown): boolean {
  if (typeof v !== "string" || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(v)) return false;
  const ms = Date.parse(v);
  return !Number.isNaN(ms) && new Date(ms).toISOString() === v.replace("Z", ".000Z");
}

function checkGrant(subject: string, grant: unknown, chatId: string, operator: string): void {
  need(isObj(grant), "grant-shape");
  const group = chatId.startsWith("-");
  need(grant.tier === "observe" || grant.tier === "approve" || grant.tier === "full", "grant-tier");
  need(optionalBool(grant.tool_prompts), "grant-tool-prompts");
  need(grant.scope_repo === undefined || isScope(grant.scope_repo), "grant-scope");
  need(grant.expires_at === undefined || grant.expires_at === null || isInstant(grant.expires_at), "grant-expiry");
  if (subject === "members") {
    need(group && grant.tier === "observe", "grant-members");
  } else {
    need(subject.startsWith("user:") && isUserId(subject.slice(5)), "grant-subject");
    need(subject.slice(5) !== RESERVED_ID, "grant-reserved");
    need(subject.slice(5) !== operator, "grant-operator");
    need(group || subject.slice(5) === chatId, "grant-private-subject");
  }
  if (grant.tool_prompts === true) need(!group && grant.tier !== "observe", "grant-tool-prompts");
}

function checkChat(chatId: string, chat: unknown, operator: string): void {
  need(isChatId(chatId), "chat-id");
  need(isObj(chat) && isObj(chat.grants), "chat-shape");
  need(chat.kind === "private" || chat.kind === "group" || chat.kind === "supergroup", "chat-kind");
  need((chat.kind === "private") === !chatId.startsWith("-"), "chat-kind");
  for (const flag of ["is_forum", "require_mention", "member_chat", "reply_mode"]) need(optionalBool(chat[flag]), "chat-flag");
  need(chat.unbound_topics === undefined || chat.unbound_topics === "ignore" || chat.unbound_topics === "general", "chat-flag");
  need(chat.bindings === undefined || isObj(chat.bindings), "chat-bindings");
  for (const [subject, grant] of Object.entries(chat.grants)) checkGrant(subject, grant, chatId, operator);
}

type RoleIds = { roleOf: Map<string, string>; pending: unknown[] };

function checkRoles(roles: Obj, external: Obj): RoleIds {
  const roleOf = new Map<string, string>();
  for (const role of ["main", "bridge", "monitor", "relay", "notice"]) {
    const ids = roles[role];
    need(Array.isArray(ids), "roles-shape");
    for (const id of ids) {
      need(isUserId(id) && !roleOf.has(id), "roles-id");
      roleOf.set(id, role);
    }
    need(ids.length <= 1 || role === "bridge" || role === "notice", "roles-cardinality");
  }
  const pending = roles.pending;
  need(Array.isArray(pending), "roles-shape");
  for (const id of pending) {
    need(roleOf.get(id) === "bridge" || roleOf.get(id) === "notice", "roles-pending");
    need(isObj(external[id]), "pending-without-external");
  }
  return { roleOf, pending };
}

function checkBotFields(id: string, bot: unknown, roleOf: Map<string, string>, issued: number): asserts bot is Bot {
  need(isUserId(id) && isObj(bot) && isObj(bot.chats), "bot-shape");
  need(typeof bot.username === "string" && /^[A-Za-z0-9_]{5,32}$/.test(bot.username), "bot-username");
  need(bot.kind === "two_way" || bot.kind === "send_only", "bot-kind");
  need(["main", "bridge", "monitor", "relay"].includes(bot.role as string), "bot-role");
  need(roleOf.get(id) === bot.role, "bot-role-inventory");
  need(bot.role !== "monitor" || bot.kind === "send_only", "bot-role");
  need(bot.role !== "main" || bot.kind === "two_way", "bot-role");
  need(typeof bot.primary === "boolean", "bot-primary");
  need(isPositive(bot.created_event) && bot.created_event < issued, "bot-created-event");
}

function checkBotRoot(id: string, bot: Bot, roots: Obj, used: Set<string>): void {
  if (bot.kind !== "two_way") {
    need(bot.bridge_root === null && !bot.primary, "bot-send-only");
    return;
  }
  const root = bot.bridge_root;
  need(root === "bridge" || root === `bridge-${id}`, "bot-root");
  need(!used.has(root), "bot-root-shared");
  used.add(root);
  const entry = roots[root];
  need(isObj(entry) && entry.bot_id === id, "bot-root-unmapped");
}

function checkPluginBot(id: string, bot: Bot, routes: unknown[]): void {
  if (bot.role !== "main" || bot.primary) return;
  for (const chat of Object.values(bot.chats)) {
    need(chat.member_chat !== true && Object.values(chat.grants).every((g) => g.tier !== "full"), "plugin-bot");
  }
  need(routes.every((r) => !isObj(r) || r.bot_id !== id), "plugin-bot-routed");
}

function checkBots(bots: Obj, roots: Obj, routes: unknown[], roleOf: Map<string, string>, issued: number, operator: string): void {
  const used = new Set<string>();
  let primaries = 0;
  let twoWay = 0;
  for (const [id, bot] of Object.entries(bots)) {
    checkBotFields(id, bot, roleOf, issued);
    if (bot.primary) primaries += 1;
    if (bot.kind === "two_way") twoWay += 1;
    checkBotRoot(id, bot, roots, used);
    for (const [chatId, chat] of Object.entries(bot.chats)) checkChat(chatId, chat, operator);
    checkPluginBot(id, bot, routes);
  }
  need(primaries === (twoWay > 0 ? 1 : 0), "primary-count");
}

function checkRoots(roots: Obj, bots: Obj, roleOf: Map<string, string>, issued: number): Set<string> {
  const rootIds = new Set<string>();
  for (const [name, entry] of Object.entries(roots)) {
    need(isObj(entry) && isUserId(entry.bot_id), "root-shape");
    const id = entry.bot_id;
    need(name === "bridge" || name === `bridge-${id}`, "root-name");
    need(roleOf.get(id) === "main" || roleOf.get(id) === "bridge", "root-role");
    need(isPositive(entry.created_event) && entry.created_event < issued, "root-created-event");
    const bot = bots[id] as Bot | undefined;
    need(!bot || bot.created_event === entry.created_event, "root-lifetime");
    rootIds.add(id);
  }
  return rootIds;
}

function checkExternal(external: Obj, bots: Obj, rootIds: Set<string>, { roleOf, pending }: RoleIds): void {
  for (const [id, entry] of Object.entries(external)) {
    need(isObj(entry) && typeof entry.pending === "boolean", "external-shape");
    need(["bridge", "notice", "relay"].includes(entry.role as string), "external-role");
    need(roleOf.get(id) === entry.role, "external-inventory");
    need(!Object.hasOwn(bots, id) && !rootIds.has(id), "external-local");
    need(entry.source === "bots.json" || (entry.source === "repo-env" && entry.role === "relay"), "external-source");
    need(pending.includes(id) === entry.pending, "external-pending");
  }
}

function checkRoute(route: unknown, bots: Obj, operator: string): void {
  need(isObj(route), "route-shape");
  need(["decision_needed", "pr_blocked", "pr_ready", "quota_alert", "station_health"].includes(route.event_class as string), "route-class");
  need(isScope(route.scope_repo), "route-scope");
  need(["t3", "telegram", "both"].includes(route.sink as string), "route-sink");
  need(Number.isSafeInteger(route.topic_id) && (route.topic_id as number) >= 0, "route-topic");
  need(route.t3_thread === null || (typeof route.t3_thread === "string" && route.t3_thread !== ""), "route-thread");
  need(route.sink !== "telegram" || route.t3_thread === null, "route-thread");
  if (route.sink === "t3") {
    need(route.bot_id === null && route.chat_id === null && route.topic_id === 0, "route-t3");
    return;
  }
  const { bot_id: botId, chat_id: chatId } = route;
  need(typeof botId === "string" && typeof chatId === "string" && Object.hasOwn(bots, botId), "route-destination");
  const chats = (bots[botId] as Bot).chats;
  need(chatId === operator || (Object.hasOwn(chats, chatId) && Object.keys(chats[chatId].grants).length > 0), "route-ungranted");
  need(route.topic_id === 0 || chatId.startsWith("-"), "route-topic");
}

function checkHeader(doc: Obj): void {
  need(doc.schema === 2, "schema");
  need(isPositive(doc.seq), "seq");
  need(isPositive(doc.issued_event), "issued-event");
  need(isInstant(doc.issued_at), "issued-at");
  need(typeof doc.station_id === "string" && doc.station_id !== "", "station");
  need(isUserId(doc.operator) && doc.operator !== RESERVED_ID, "operator");
}

function checkDoc(doc: unknown): asserts doc is GrantsDoc {
  need(isObj(doc), "doc-shape");
  checkHeader(doc);
  const { bots, roles, external, roots, routes } = doc;
  const operator = doc.operator as string;
  const issued = doc.issued_event as number;
  need(isObj(bots) && isObj(roles) && isObj(external) && isObj(roots) && Array.isArray(routes), "doc-fields");
  const inventory = checkRoles(roles, external);
  checkBots(bots, roots, routes, inventory.roleOf, issued, operator);
  const rootIds = checkRoots(roots, bots, inventory.roleOf, issued);
  checkExternal(external, bots, rootIds, inventory);
  for (const route of routes) checkRoute(route, bots, operator);
}

export type VerifyOptions = { stationId: string; highWater: number; sudoOperatorId?: string | null };

export function verifyGrants(envelopeText: string, keys: Map<string, KeyObject>, options: VerifyOptions): GrantsDoc {
  const envelope: unknown = JSON.parse(envelopeText);
  need(isObj(envelope) && envelope.v === 1, "envelope-shape");
  need(typeof envelope.key_id === "string", "envelope-shape");
  const key = keys.get(envelope.key_id);
  need(key, "unknown-key-id");
  const signature = fromBase64Url(envelope.sig, "sig-encoding");
  need(signature.length === 64, "sig-length");
  const bytes = fromBase64Url(envelope.doc_b64, "doc-encoding");
  need(verify(null, Buffer.concat([Buffer.from(SIGNING_DOMAIN), bytes]), key, signature), "bad-signature");
  const doc: unknown = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
  checkDoc(doc);
  need(doc.station_id === options.stationId, "station");
  need(doc.seq >= options.highWater, "seq-rollback");
  need(!options.sudoOperatorId || options.sudoOperatorId === doc.operator, "operator-mismatch");
  return doc;
}

export function liveGrant(ctx: Ctx, chatId: string, subject: string, now: Date): Grant | null {
  if (ctx.mode !== "managed" || !ctx.doc) return null;
  const grants = ctx.doc.bots[ctx.botId]?.chats[chatId]?.grants;
  const grant = grants && Object.hasOwn(grants, subject) ? grants[subject] : undefined;
  if (!grant) return null;
  if (grant.expires_at && !(now.getTime() < Date.parse(grant.expires_at))) return null;
  return grant;
}

const errorCode = (error: unknown) => (error as NodeJS.ErrnoException | null)?.code;

function readHighWater(path: string | undefined): number {
  if (!path) return 0;
  let text: string;
  try {
    text = readFileSync(path, "utf8").trim();
  } catch (error) {
    need(errorCode(error) === "ENOENT", "high-water-unreadable");
    return 0;
  }
  need(/^[0-9]+$/.test(text), "high-water-malformed");
  need(Number.isSafeInteger(Number(text)), "high-water-malformed");
  return Number(text);
}

function readSudoOperator(path: string): string | null {
  let text: string;
  try {
    text = readFileSync(path, "utf8");
  } catch (error) {
    need(errorCode(error) === "ENOENT", "sudo-unreadable");
    return null;
  }
  const id = (JSON.parse(text) as { operator_id?: unknown }).operator_id;
  return id === undefined || id === null ? null : String(id);
}

export async function loadGrants(botId: string, pin?: PinSource, sources: GrantsSources = {}): Promise<Ctx> {
  const closed: Ctx = { mode: "locked", botId, operator: null, doc: null, access: null, seq: 0, reason: null };
  try {
    const source = pin ?? { path: defaultPinPath(), checkOwner: true };
    const activation = join(dirname(source.path), "telegram.activated");
    let activated = true;
    try {
      lstatSync(activation);
    } catch (error) {
      if (errorCode(error) !== "ENOENT") throw error;
      activated = false;
    }
    if (!activated) {
      const access = await loadAccess(sources.accessPath ?? join(stateDir(), "access.json"));
      const id = operatorChatId(access);
      const operator = id === null || id === GROUP_ANONYMOUS_BOT_ID ? null : String(id);
      return { ...closed, mode: "unmanaged", operator, access };
    }
    checkRootFile(activation, source.checkOwner, "activation");
    checkRootFile(source.path, source.checkOwner, "pin");
    need(sources.stationId, "station-unknown");
    const doc = verifyGrants(
      readFileSync(sources.grantsPath ?? join(stateDir(), "himmel-grants.json"), "utf8"),
      parsePin(readFileSync(source.path, "utf8")),
      {
        stationId: sources.stationId,
        highWater: readHighWater(sources.highWaterPath ?? join(stateDir(), "grants.hw")),
        sudoOperatorId: readSudoOperator(sources.sudoConfigPath ?? "/etc/himmel/afk-sudo.json"),
      },
    );
    return { ...closed, mode: "managed", operator: doc.operator, doc, seq: doc.seq };
  } catch (error) {
    return { ...closed, reason: error instanceof Refused ? error.message : (errorCode(error) ?? "error") };
  }
}
