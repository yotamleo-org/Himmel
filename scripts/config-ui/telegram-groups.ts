// the Setup page's Telegram groups: the chat id of each routing group, read from and written to telegram.chats in
// ~/.himmel/config.json (the same place `routes.ts discover` tells the operator to paste into). A chat id is not a secret;
// no bot token is read, returned or written here.
import { lstatSync, readFileSync } from "node:fs";
import { join } from "node:path";
// @ts-ignore CommonJS module without types
import { update } from "../himmelctl/lib/luna-config.js";
import { ROUTE_GROUPS, readRoutes, type RouteGroup } from "../telegram/routes";

export const GROUP_LABEL: Record<RouteGroup, string> = {
  "needs-you": "Needs you", errors: "Errors", "go-grants": "Go grants", "sign-in": "Sign-in requests", "spec-copy": "Spec copy",
};
const GROUP_WHY: Record<RouteGroup, string> = {
  "needs-you": "Lines that wait for your answer.", errors: "Failures and alerts.", "go-grants": "Where you answer a bypass ask with go CODE.",
  "sign-in": "Sign-in links to open.", "spec-copy": "A copy of each spec page, for reading.",
};
const GROUP_ID = /^-[1-9][0-9]{0,15}$/;
const BAD_ID = "a Telegram group id is a minus sign and digits, like -1001234567890";
const DEFAULT_STATE: Record<RouteGroup, string> = { "needs-you": "reply", errors: "reply", "go-grants": "reply", "sign-in": "reply", "spec-copy": "out" };

export type TelegramGroupsOpts = { env: Record<string, string | undefined>; home: string };
const dirOf = (o: TelegramGroupsOpts) => o.env.HIMMEL_CONFIG_DIR || join(o.home, ".himmel");
const isObj = (v: unknown): v is Record<string, any> => typeof v === "object" && v !== null && !Array.isArray(v);

export function telegramGroups(o: TelegramGroupsOpts) {
  const r = readRoutes(dirOf(o));
  return {
    problem: r.problem,
    groups: ROUTE_GROUPS.map((g) => {
      const e = r.chats[g];
      return { group: g, label: GROUP_LABEL[g], why: GROUP_WHY[g], id: e?.value ?? "", from: e?.from ?? null, valid: !e || GROUP_ID.test(e.value) };
    }),
  };
}

type Result = { status: number; body: Record<string, unknown>; audit: { action: string; target: string; ok: boolean } | null };
const fail = (status: number, error: string): Result => ({ status, body: { error }, audit: null });

export function telegramGroupWrite(b: Record<string, unknown>, o: TelegramGroupsOpts & { session?: boolean }): Result {
  if (typeof b.group !== "string" || !(ROUTE_GROUPS as readonly string[]).includes(b.group)) return fail(400, "not a group this page can set");
  const group = b.group as RouteGroup;
  if (typeof b.id !== "string") return fail(400, "id required");
  const id = b.id.trim();
  if (id !== "" && (!GROUP_ID.test(id) || !Number.isSafeInteger(Number(id)))) return fail(400, BAD_ID);
  if (!o.session) return fail(403, `log in to change telegram.chats, or run: himmelctl config set telegram.chats.${group}.id <group id>`);
  const file = join(dirOf(o), "config.json");
  let doc: unknown = {};
  try { doc = JSON.parse(readFileSync(file, "utf8")); }
  catch (e) { if ((e as NodeJS.ErrnoException).code !== "ENOENT" || lstatSync(file, { throwIfNoEntry: false })) return fail(409, "config.json cannot be read as JSON; fix it by hand first"); }
  if (!isObj(doc) || (doc.telegram !== undefined && !isObj(doc.telegram)) || (doc.telegram?.chats !== undefined && !isObj(doc.telegram.chats))) return fail(409, "config.json has a telegram section of an unexpected shape; fix it by hand first");
  const apply = (next: Record<string, any>) => {
    const chats = ((next.telegram ??= {}).chats ??= {});
    if (id === "") {
      if (isObj(chats[group])) { delete chats[group].id; if (!Object.keys(chats[group]).length) delete chats[group]; } else delete chats[group];
    } else {
      if (!isObj(chats[group])) chats[group] = { state: DEFAULT_STATE[group] };
      chats[group].id = Number(id);
    }
  };
  const audit = { action: "telegram.group", target: group };
  try { update(apply, { file, reason: "config-ui telegram.group" }); }
  catch (e) {
    const refused = (e as Error).message.includes("operator-only");
    return { status: refused ? 403 : 500, body: { error: refused ? (e as Error).message : "internal error" }, audit: { ...audit, ok: false } };
  }
  return { status: 200, body: { group, id }, audit: { ...audit, ok: true } };
}
