// Who wrote to the bot: number, name, user name and time of each person and group, also of those the bot does not answer, so
// the operator can pick them from a list (`routes.ts seen`). Never the words of a message. It allows nobody: access.json does.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { atomicWrite } from "./bus";
import { isAllowed, type Access } from "./gate";

export type Seen = { id: number; name: string; username?: string; at: number };
export type SeenDoc = { people: Seen[]; groups: Seen[] };
export const SEEN_MAX = 50;
export const SEEN_DAYS = 30;
const seenFile = (root: string) => join(root, "seen.json");
const clean = (v: unknown) => (typeof v === "string" ? v.replace(/[\p{C}\p{Zl}\p{Zp}]+/gu, " ").trim().slice(0, 64) : "");

const userName = (who: { username?: unknown }) => { const username = clean(who.username); return username ? { username } : {}; };

const isSeen = (e: any): e is Seen => Number.isSafeInteger(e?.id) && typeof e.name === "string" && Number.isFinite(e.at);

const nowSec = () => Math.floor(Date.now() / 1000);

export function readSeen(root: string, now = nowSec()): SeenDoc {
  try {
    const doc = JSON.parse(readFileSync(seenFile(root), "utf8"));
    const list = (v: unknown) => (Array.isArray(v) ? v.filter((e) => isSeen(e) && e.at >= now - SEEN_DAYS * 86_400) : []);
    return { people: list(doc?.people), groups: list(doc?.groups) };
  } catch { return { people: [], groups: [] }; }
}

function put(list: Seen[], e: Seen): Seen[] {
  return [e, ...list.filter((x) => x.id !== e.id)].sort((a, b) => b.at - a.at).slice(0, SEEN_MAX);
}

export async function rememberSeen(root: string, updates: any[], now = nowSec()): Promise<void> {
  const doc = readSeen(root, now);
  let changed = false;
  for (const u of updates) {
    const m = u?.message;
    if (!m || m.is_automatic_forward === true || !Number.isFinite(m.date)) continue;
    const { chat, from } = m;
    if (Number.isSafeInteger(chat?.id) && (chat.type === "group" || chat.type === "supergroup")) {
      doc.groups = put(doc.groups, { id: chat.id, name: clean(chat.title), ...userName(chat), at: m.date });
      changed = true;
    }
    if (Number.isSafeInteger(from?.id) && from.is_bot !== true) {
      doc.people = put(doc.people, { id: from.id, name: clean([from.first_name, from.last_name].filter(Boolean).join(" ")), ...userName(from), at: m.date });
      changed = true;
    }
  }
  if (changed) await atomicWrite(seenFile(root), JSON.stringify(doc));
}

export type SeenRow = Seen & { allowed: boolean };
export function seenRows(doc: SeenDoc, access: Access | null): { people: SeenRow[]; groups: SeenRow[] } {
  return {
    people: doc.people.map((p) => ({ ...p, allowed: isAllowed(access, p.id) })),
    groups: doc.groups.map((g) => ({ ...g, allowed: Object.hasOwn(access?.groups ?? {}, String(g.id)) })),
  };
}

export function seenText(rows: { people: SeenRow[]; groups: SeenRow[] }): string {
  const line = (r: SeenRow) => `${r.id} ${JSON.stringify(r.name)}${r.username ? ` @${r.username}` : ""} last=${new Date(r.at * 1000).toISOString()} ${r.allowed ? "allowed" : "not allowed"}`;
  return ["people", ...(rows.people.length ? rows.people.map(line) : ["none yet"]), "groups", ...(rows.groups.length ? rows.groups.map(line) : ["none yet"])].join("\n");
}
