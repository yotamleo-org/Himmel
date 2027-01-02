// settings.ts — the one way a page saves settings: it reads `himmelctl config list --json` in the project's folder and
// writes each change with `himmelctl config set` or `reset` there. Only names and values from a `page` block are taken.
import { existsSync, realpathSync } from "node:fs";
import configKeys from "../himmelctl/lib/config-keys.json";
import { confPathOk, ownConfProblem, projectConfPath, sets } from "../himmelctl/lib/behaviour-config.js";
import type { ChildResult } from "./lock";

type Option = { value: string; label: string; help?: string; logo?: string; ask?: string; blocked?: string };
export type Page = { path: string; section: string; item: string; title: string; help?: string; options?: Option[]; input?: "folder" | "text" | "lines"; default?: string; from?: string; blocked?: string; broken?: string; effect?: string };
export type Row = { path: string; layer: string; protected: boolean; choice: string | null; perProject?: boolean; common?: string | null; name?: string; page: Page };
export type Change = { path: string; value: string | null; argv: string[] };
/** project null: the whole computer. `inView`: old values go back from the folder of the project that is shown. */
export type Place = { project: string | null; changes: Change[]; inView?: boolean };
export type Saved = { project: string | null; path: string; ok: boolean; error?: string };
export type HistoryRow = { id: string; time: string; path: string; layer: string; project?: string; source: "page" | "command"; from?: unknown; to?: unknown; secret?: "saved" | "replaced" | "removed"; tooLong?: boolean; canPutBack: boolean };

const PAGES: Page[] = [...(configKeys.keys as { page?: Page }[]).flatMap((k) => (k.page ? [k.page] : [])), ...(configKeys.sections as { pages?: Page[] }[]).flatMap((s) => s.pages ?? [])];
const PER_PROJECT = (configKeys.keys as { name: string; project?: boolean; page?: Page }[]).flatMap((k) => (k.project && k.page ? [{ name: k.name, path: k.page.path }] : []));
const NAME_OF = new Map((configKeys.keys as { name: string; page?: Page }[]).flatMap((k) => (k.page ? [[k.page.path, k.name] as const] : [])));
const TEXT_OK = /^(?!--)[^\u0000-\u001f\u007f]{1,500}$/;
const LINES_OK = /^(?!--?(?!-)\S*$)[^\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]{1,3000}$/;

export class SettingsError extends Error {}

function refusal(page: Page, value: unknown, yes: boolean): string | null {
  if (value === null) return null;
  if (typeof value !== "string") return "the value must be text";
  if (page.input === "lines") return LINES_OK.test(value) ? null : "cannot be saved like this; write up to 3000 characters, and more than one word with a dash in front";
  if (!page.options) return (page.input === "folder" ? confPathOk(value) : TEXT_OK.test(value)) ? null : page.input === "folder" ? "write the whole path of the folder, from / on" : "this text cannot be saved";
  const option = page.options.find((o) => o.value === value);
  if (!option) return `choose one of: ${page.options.map((o) => o.label).join(", ")}`;
  return option.ask && !yes ? option.ask : null;
}

/** The commands that write old values of the history again. The id stands for the path in the answer. */
function putBacks(ids: unknown, himmelctl: string): Change[] {
  if (ids === undefined) return [];
  if (!Array.isArray(ids) || !ids.every((id) => typeof id === "string" && /^[0-9a-f]{12}$/.test(id))) throw new SettingsError("the history has no such line");
  return [...new Set(ids as string[])].map((id) => ({ path: id, value: null, argv: ["node", himmelctl, "config", "put-back", id, "--yes"] }));
}

/** The commands for the asked changes, in the order of the settings list. Nothing is run when one of them is not offered. */
export function readChanges(b: Record<string, unknown>, himmelctl: string, pages: Page[] = PAGES): Change[] {
  const set = (b.set ?? {}) as Record<string, unknown>;
  if (typeof set !== "object" || Array.isArray(set) || Object.keys(set).length === 0) throw new SettingsError("nothing to save");
  const yes = Array.isArray(b.yes) ? b.yes : [];
  const unknown = Object.keys(set).find((path) => !pages.some((p) => p.path === path));
  if (unknown !== undefined) throw new SettingsError("this page does not offer that setting");
  return pages.filter((p) => Object.hasOwn(set, p.path)).map((p) => {
    const value = set[p.path] as string | null;
    const no = refusal(p, value, yes.includes(p.path));
    if (no) throw new SettingsError(`${p.title} ${no}`);
    const asked = p.options?.find((o) => o.value === value)?.ask;
    return { path: p.path, value, argv: ["node", himmelctl, "config", ...(value === null ? ["reset", p.path] : ["set", p.path, value]), ...(asked ? ["--yes"] : [])] };
  });
}

/** What one Save writes, place by place: `changes` names a place for each, `set` is the short form for one project. */
export function readPlaces(b: Record<string, unknown>, himmelctl: string, current: string, canOwn: (project: string) => boolean): Place[] {
  const back = putBacks(b.putBack, himmelctl);
  const places = new Map<string | null, [string, unknown][]>();
  if (b.changes !== undefined) {
    if (!Array.isArray(b.changes)) throw new SettingsError("nothing to save");
    for (const c of b.changes as ({ project?: unknown; path?: unknown; value?: unknown } | null)[]) {
      if (!c || (c.project !== null && typeof c.project !== "string") || typeof c.path !== "string") throw new SettingsError("each change needs a project or null, and a setting");
      places.set(c.project, [...(places.get(c.project) ?? []), [c.path, c.value]]);
    }
  }
  for (const [project, set] of places) {
    if (project !== null && !(canOwn(project) && set.every(([path]) => PER_PROJECT.some((k) => k.path === path)))) throw new SettingsError(`${project} has no value of its own for this; change it for all projects`);
  }
  const asked: Place[] = [...places].map(([project, set]) => ({ project, changes: readChanges({ set: Object.fromEntries(set), yes: b.yes }, himmelctl) }));
  if (b.set !== undefined || asked.length + back.length === 0) asked.push({ project: b.project === "*" ? null : (b.project as string) ?? current, changes: readChanges(b, himmelctl) });
  return back.length ? [...asked, { project: null, changes: back, inView: true }] : asked;
}

/** Whether a project can have values of its own: it needs git, and Himmel's own clone follows the computer's. */
export function ownFile(path: string, clone: string): boolean {
  const file = existsSync(path) ? projectConfPath(realpathSync(path)) : null;
  return !!file && file !== projectConfPath(realpathSync(clone));
}

/** The settings a project has a value of its own for. */
export function ownOf(path: string): string[] {
  const file = projectConfPath(path);
  if (!file) return [];
  const person = `${file}.local`;
  const files = existsSync(person) && !ownConfProblem(person) ? [file, person] : [file];
  return PER_PROJECT.filter((k) => files.some((f) => sets(f, k.name))).map((k) => k.path);
}

/** What the command said was wrong, without its own name in front. */
export const reasonOf = (r: ChildResult): string => {
  if (r.timedOut) return "It took too long and was stopped.";
  const line = r.stderr.split("\n").find((l) => l.trim() && !l.startsWith("himmelctl: WARN: ")) ?? "";
  return line.replace(/^himmelctl: (config (set|reset|put-back): )?/, "") || `The command ended with ${r.rc}.`;
};

function answerOf<T>(r: ChildResult): T[] {
  if (r.rc !== 0) throw new SettingsError(reasonOf(r));
  return (JSON.parse(r.stdout) as { rows: T[] }).rows;
}

export const historyOf = (r: ChildResult): HistoryRow[] => answerOf<HistoryRow>(r);

export function rowsOf(r: ChildResult): Row[] {
  return answerOf<Partial<Row>>(r).filter((row): row is Row => !!row.page)
    .map(({ path, layer, protected: p, choice, perProject, common, page }) => ({ path, layer, protected: p, choice, perProject, common, name: NAME_OF.get(page.path), page }));
}
