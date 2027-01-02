// settings.ts — the one way a page saves settings: it reads `himmelctl config list --json` in the project's folder and
// writes each change with `himmelctl config set` or `reset` there. Only names and values from a `page` block are taken.
import configKeys from "../himmelctl/lib/config-keys.json";
import { confPathOk } from "../himmelctl/lib/behaviour-config.js";
import type { ChildResult } from "./lock";

type Option = { value: string; label: string; help?: string; logo?: string; ask?: string; blocked?: string };
export type Page = { path: string; section: string; item: string; title: string; help?: string; options?: Option[]; input?: "folder" | "text" | "lines"; default?: string; from?: string; effect?: string };
export type Row = { path: string; layer: string; protected: boolean; choice: string | null; page: Page };
export type Change = { path: string; value: string | null; argv: string[] };
export type Saved = { path: string; ok: boolean; error?: string };

const PAGES: Page[] = [...(configKeys.keys as { page?: Page }[]).flatMap((k) => (k.page ? [k.page] : [])), ...(configKeys.sections as { pages?: Page[] }[]).flatMap((s) => s.pages ?? [])];
const TEXT_OK = /^(?!--)[^\u0000-\u001f\u007f]{1,500}$/;
const LINES_OK = /^(?!--?(?!-)\S*$)[^\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]{1,4000}$/;

export class SettingsError extends Error {}

function refusal(page: Page, value: unknown, yes: boolean): string | null {
  if (value === null) return null;
  if (typeof value !== "string") return "the value must be text";
  if (page.input === "lines") return LINES_OK.test(value) ? null : "cannot be saved like this; write up to 4000 characters, and more than one word with a dash in front";
  if (!page.options) return (page.input === "folder" ? confPathOk(value) : TEXT_OK.test(value)) ? null : page.input === "folder" ? "write the whole path of the folder, from / on" : "this text cannot be saved";
  const option = page.options.find((o) => o.value === value);
  if (!option) return `choose one of: ${page.options.map((o) => o.label).join(", ")}`;
  return option.ask && !yes ? option.ask : null;
}

/** The commands for the asked changes, in the order of the settings list. Nothing is run when one of them is not offered. */
export function readChanges(b: Record<string, unknown>, himmelctl: string, pages: Page[] = PAGES): Change[] {
  const set = b.set as Record<string, unknown>;
  if (!set || typeof set !== "object" || Array.isArray(set) || Object.keys(set).length === 0) throw new SettingsError("nothing to save");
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

/** What the command said was wrong, without its own name in front. */
export const reasonOf = (r: ChildResult): string => {
  if (r.timedOut) return "It took too long and was stopped.";
  const line = r.stderr.split("\n").find((l) => l.trim()) ?? "";
  return line.replace(/^himmelctl: (config (set|reset): )?/, "") || `The command ended with ${r.rc}.`;
};

export function rowsOf(r: ChildResult): Row[] {
  if (r.rc !== 0) throw new SettingsError(reasonOf(r));
  return (JSON.parse(r.stdout) as { rows: Partial<Row>[] }).rows.filter((row): row is Row => !!row.page)
    .map(({ path, layer, protected: p, choice, page }) => ({ path, layer, protected: p, choice, page }));
}
