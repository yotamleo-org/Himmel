// The stage moves of one Jira ticket, read through the Jira CLI. It reads only; a failed read is an error, never an empty history.
import { existsSync } from "node:fs";
import { join } from "node:path";
import { runChild } from "./lock";
import { mirroredProjects } from "./projects";

type Env = Record<string, string | undefined>;
export type StageMove = { at: string; who: string; from: string; to: string };
type Answer = { status: 200; body: { key: string; events: StageMove[] } } | { status: 400 | 502; body: { error: string } };
type Entry = { created: string; author?: { displayName?: unknown }; items: { field?: unknown; fromString?: unknown; toString?: unknown }[] };

const HISTORY_MS = 30_000;
const KEY = /^([A-Z][A-Z0-9]*)-\d+$/;
const CLI = join("scripts", "jira", "dist", "index.js");

/** The first of these checkouts that holds the built Jira CLI. */
export function jiraBin(env: Env, checkouts: string[]): string {
  const all = checkouts.map((c) => join(c, CLI));
  return env.CONFIG_UI_JIRA_CLI || (all.find((p) => existsSync(p)) ?? all[0]);
}

const isEntry = (e: unknown): e is Entry => {
  const { created, items } = (e ?? {}) as { created?: unknown; items?: unknown };
  return typeof created === "string" && Array.isArray(items) && items.every((i) => !!i && typeof i === "object");
};
const text = (v: unknown) => (typeof v === "string" ? v : "");

export async function readHistory(key: string, d: { env: Env; cwd: string; bin: string }): Promise<Answer> {
  const project = KEY.exec(key)?.[1];
  if (!project) return { status: 400, body: { error: "t must be <PROJECT>-<n>" } };
  if (!mirroredProjects(d.env).some((p) => p.key === project)) return { status: 400, body: { error: "there is no Jira copy of this project" } };
  const unavailable: Answer = { status: 502, body: { error: "history unavailable" } };
  let entries: unknown;
  try {
    const r = await runChild(["node", d.bin, "history", key, "--json"], { cwd: d.cwd, env: { ...d.env, JIRA_PROJECT_KEY: project }, timeoutMs: HISTORY_MS });
    if (r.rc !== 0) return unavailable;
    entries = JSON.parse(r.stdout);
  } catch { return unavailable; }
  if (!Array.isArray(entries) || !entries.every(isEntry)) return unavailable;
  const events = entries.flatMap((e) => e.items.filter((i) => text(i.field).toLowerCase() === "status")
    .map((i) => ({ at: e.created.replace(/([+-]\d\d)(\d\d)$/, "$1:$2"), who: text(e.author?.displayName) || "?", from: text(i.fromString), to: text(i.toString) })));
  return { status: 200, body: { key, events } };
}
