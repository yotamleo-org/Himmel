import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { homedir } from "node:os";

export type GroupPolicy = { requireMention?: boolean; allowFrom?: string[]; vault?: string; cwd?: string; trustAnonymousAdmins?: boolean; mode?: "reply" };
export type Access = { dmPolicy?: string; allowFrom?: string[]; groups?: Record<string, GroupPolicy>; defaultVault?: string };

export function operatorChatId(access: Access | null | undefined): number | null {
  const allow = access?.allowFrom;
  if (!Array.isArray(allow) || allow.length === 0) return null;
  const first = allow[0];
  if (typeof first !== "string" && typeof first !== "number") return null;
  const n = Number(first);
  return Number.isSafeInteger(n) && n > 0 ? n : null;
}

export function isAllowed(access: Access | null | undefined, fromId: number | string): boolean {
  const allow = access?.allowFrom;
  if (!Array.isArray(allow) || allow.length === 0) return false;
  return allow.includes(String(fromId));
}

export function isGroupAllowed(access: Access | null | undefined, chatId: number | string, fromId?: number | string): boolean {
  const groups = access?.groups;
  if (!groups || typeof groups !== "object" || Array.isArray(groups)) return false;
  if (!Object.prototype.hasOwnProperty.call(groups, String(chatId))) return false;
  const perGroup = groups[String(chatId)]?.allowFrom;
  if (Array.isArray(perGroup) && perGroup.length > 0) return fromId != null && perGroup.includes(String(fromId));
  return true;
}

export const GROUP_ANONYMOUS_BOT_ID = 1087968824;

export function isOperatorIdentity(access: Access | null | undefined, fromId: number | string, chatId: number | string, senderChatId?: number | string | null): boolean {
  const isAnonymous = String(fromId) === String(GROUP_ANONYMOUS_BOT_ID);
  if (!isAnonymous) return isAllowed(access, fromId);
  const allow = access?.allowFrom;
  if (!Array.isArray(allow) || allow.length === 0) return false;
  if (access?.groups?.[String(chatId)]?.trustAnonymousAdmins !== true) return false;
  if (senderChatId != null && String(senderChatId) !== String(chatId)) return false;
  return Number(chatId) < 0 && isGroupAllowed(access, chatId, fromId);
}

export function vaultForChat(access: Access | null | undefined, chatId: number | string): string | null {
  const g = access?.groups?.[String(chatId)];
  return g?.vault ?? access?.defaultVault ?? null;
}

const ABSOLUTE_CWD = /^(?:\/|[A-Za-z]:[\\/]|\\\\)/;
export function cwdForChat(access: Access | null | undefined, chatId: number | string): string | null {
  const cwd = access?.groups?.[String(chatId)]?.cwd;
  if (typeof cwd !== "string" || !ABSOLUTE_CWD.test(cwd)) return null;
  return cwd;
}

export function requireMentionForChat(access: Access | null | undefined, chatId: number | string): boolean {
  return access?.groups?.[String(chatId)]?.requireMention === true;
}

export const defaultAccessPath = () =>
  process.env.TELEGRAM_ACCESS_PATH ??
  join(homedir(), ".claude", "channels", "telegram", "access.json");

export async function loadAccess(path: string = defaultAccessPath()): Promise<Access> {
  try { return JSON.parse(await readFile(path, "utf8")); }
  catch { return {}; }
}
