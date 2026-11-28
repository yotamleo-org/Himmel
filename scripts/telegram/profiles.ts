// Chat profiles: shipped in profiles.json, picked by name in the telegram section of
// ~/.himmel/config.json (telegram.chats.<key>.profile). A profile only narrows: its tools are a
// subset of what an unprofiled bridge run has (Bash, WebFetch, WebSearch, or a Bash(<prefix>:*)
// rule). The operator's DM always runs general. A chat with no profile (Salus, a tent group)
// keeps today's tools and context file unchanged.
//
// Context for a profiled run is bounded: the last N turns (poller-kept turns.jsonl) and a note
// the run may rewrite (context.md), which the poller cuts to NOTE_MAX_BYTES, oldest lines first.
import { readFileSync, existsSync } from "node:fs";
import { copyFile, mkdir, readFile, stat, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { operatorChatId, type Access } from "./gate";
import type { Routes } from "./routes";

export type Handler = "run" | "chief-inbox" | "clip" | "refuse";
export type Profile = { name: string; handler: Handler; tools: string[]; mcp: boolean; autoBash: boolean; turns: number; forward: boolean; rules: string[] };
export const PROFILE_NAMES = ["general", "front-desk", "chief-inbox", "clip"] as const;
export const UNPROFILED_TOOLS = ["Bash", "WebFetch", "WebSearch"];
export const NOTE_MAX_BYTES = 8 * 1024;
export const TURN_MAX_CHARS = 2000;
const NARROW_TOOL = /^(Bash|WebFetch|WebSearch|Bash\([^()\n]{1,200}:\*\))$/;
const PROFILES_FILE = join(import.meta.dir, "profiles.json");

export function loadProfiles(file = PROFILES_FILE): Map<string, Profile> {
  const raw = JSON.parse(readFileSync(file, "utf8"));
  const out = new Map<string, Profile>();
  for (const name of PROFILE_NAMES) {
    const p = raw?.[name];
    if (!p || typeof p !== "object") throw new Error(`profiles.json: no ${name} profile`);
    const handler = p.handler;
    if (handler !== "run" && handler !== "chief-inbox" && handler !== "clip") throw new Error(`profiles.json: ${name} has no known handler`);
    const tools: string[] = Array.isArray(p.tools) ? p.tools : [];
    const wide = tools.find((t) => typeof t !== "string" || !NARROW_TOOL.test(t));
    if (wide !== undefined) throw new Error(`profiles.json: ${name} names ${JSON.stringify(wide)}, which is not a tool an unprofiled run has`);
    const turns = Number.isSafeInteger(p.turns) && p.turns > 0 && p.turns <= 50 ? p.turns : 0;
    if (handler === "run" && turns === 0) throw new Error(`profiles.json: ${name} needs turns between 1 and 50`);
    out.set(name, { name, handler, tools, mcp: p.mcp === true, autoBash: p.autoBash === true, turns, forward: p.forward === true, rules: Array.isArray(p.rules) ? p.rules.filter((r: unknown) => typeof r === "string") : [] });
  }
  return out;
}

export function profileNameFor(chat: number | null, access: Access | null, routes: Routes): string | null {
  if (chat === null) return null;
  if (chat === operatorChatId(access)) return "general";
  for (const e of Object.values(routes.chats)) if (e && e.value === String(chat) && e.profile) return e.profile;
  return null;
}

export function profileFor(chat: number | null, access: Access | null, routes: Routes, profiles: Map<string, Profile>): Profile | null {
  const name = profileNameFor(chat, access, routes);
  if (name === null) return null;
  const p = profiles.get(name);
  if (p) return p;
  console.error(`[profiles] chat ${chat} names profile ${JSON.stringify(name)}, which profiles.json does not ship; nothing runs there`);
  return { name, handler: "refuse", tools: [], mcp: false, autoBash: false, turns: 0, forward: false, rules: [] };
}

export type Turn = { who: "in" | "out"; text: string };
const turnsPath = (sd: string) => join(sd, "turns.jsonl");
const notePath = (sd: string) => join(sd, "context.md");

export function capNoteText(text: string, max = NOTE_MAX_BYTES): string {
  if (Buffer.byteLength(text, "utf8") <= max) return text;
  const lines = text.split("\n");
  while (lines.length > 1 && Buffer.byteLength(lines.join("\n"), "utf8") > max) lines.shift();
  const left = lines.join("\n");
  return Buffer.byteLength(left, "utf8") <= max ? left : Buffer.from(left, "utf8").subarray(-max).toString("utf8").replace(/^�+/, "");
}

export async function capNote(sd: string): Promise<void> {
  let text: string;
  try { text = await readFile(notePath(sd), "utf8"); } catch { return; }
  const capped = capNoteText(text);
  if (capped !== text) await writeFile(notePath(sd), capped, { mode: 0o600 });
}

export async function archiveOldContext(root: string, sd: string, session: string, now = new Date()): Promise<string | null> {
  if (existsSync(turnsPath(sd))) return null;
  const size = await stat(notePath(sd)).then((s) => s.size, () => 0);
  let archived: string | null = null;
  if (size > NOTE_MAX_BYTES) {
    const dir = join(root, "memory-archive");
    await mkdir(dir, { recursive: true, mode: 0o700 });
    archived = join(dir, `${session}-${now.toISOString().replace(/[:.]/g, "-")}.md`);
    await copyFile(notePath(sd), archived);
  }
  await writeFile(turnsPath(sd), "", { mode: 0o600, flag: "a" });
  await capNote(sd);
  return archived;
}

export async function readTurns(sd: string): Promise<Turn[]> {
  let raw = "";
  try { raw = await readFile(turnsPath(sd), "utf8"); } catch { return []; }
  const out: Turn[] = [];
  for (const l of raw.split("\n")) {
    if (!l.trim()) continue;
    try { const t = JSON.parse(l); if ((t.who === "in" || t.who === "out") && typeof t.text === "string") out.push({ who: t.who, text: t.text }); } catch {}
  }
  return out;
}

export async function recordTurns(sd: string, add: Turn[], keep: number): Promise<void> {
  if (add.length === 0) return;
  const all = [...await readTurns(sd), ...add.map((t) => ({ who: t.who, text: t.text.length > TURN_MAX_CHARS ? `${t.text.slice(0, TURN_MAX_CHARS)} [the rest of this turn is in the chat]` : t.text }))].slice(-keep);
  await writeFile(turnsPath(sd), all.map((t) => JSON.stringify(t)).join("\n") + "\n", { mode: 0o600 });
}

export async function contextBlock(sd: string, p: Profile): Promise<{ turns: string; note: string }> {
  const turns = (await readTurns(sd)).slice(-p.turns);
  let note = "";
  try { note = capNoteText(await readFile(notePath(sd), "utf8")); } catch {}
  return { turns: turns.map((t) => `${t.who === "in" ? "message" : "your reply"}: ${t.text.replace(/\n/g, " ⏎ ")}`).join("\n"), note };
}

export const forwardPath = (sd: string): string => join(sd, "forward.jsonl");

export async function takeForwards(sd: string): Promise<{ why: string }[]> {
  let raw = "";
  try { raw = await readFile(forwardPath(sd), "utf8"); } catch { return []; }
  await writeFile(forwardPath(sd), "", { mode: 0o600 });
  const out: { why: string }[] = [];
  for (const l of raw.split("\n")) {
    try { const f = JSON.parse(l); if (f?.forward === "chief") out.push({ why: typeof f.why === "string" ? f.why.replace(/\s+/g, " ").trim() : "" }); } catch {}
  }
  return out;
}
