// The tickets of the Status page for every tracker: a Jira copy, GitHub issues or the local list, all as the same records.
import { readLocalItems, type LocalItem } from "./local-tracker";
import { byVersion, ghStatus, runningOf, type Ver } from "./roadmap";
import type { Issue } from "./status-model";
import type { MergedPr, TrackerKind } from "./status-types";
import { ISSUE_LIST, gh, issuesOf, jiraCopy, trackerSetting, type GhIssue } from "./tracker-sources";

type Env = Record<string, string | undefined>;
export type Tickets = { issues: Map<string, Issue>; versions: Ver[]; current: string | null };

/** What the settings name, else Jira where its copy is. null = nobody said: the local list where it holds something, else the issues on GitHub. */
export function trackerKind(env: Env, root: string): TrackerKind | null {
  const named = trackerSetting(env, root);
  if (named === "jira" || named === "github" || named === "local" || named === "none") return named;
  return env.JIRA_PROJECT_KEY || jiraCopy(env) ? "jira" : null;
}

const REFUSED = /won.?t|duplicate|cannot reproduce|declined|rejected|invalid|incomplete|not a bug|obsolete|abandoned|cancell?ed/i;
const seen = new WeakSet<Map<string, Issue>>();
/** In a project with a status of its own for refused work, "Closed" means refused too. In every other one a closed ticket is a finished one, unless its resolution says no. */
export function finishClosed(issues: Map<string, Issue>): void {
  if (seen.has(issues)) return;
  seen.add(issues);
  const all = [...issues.values()];
  if (all.some((i) => /^won.?t/i.test(i.sn.trim()))) return;
  for (const i of all) if (/^done$/i.test(i.cat.trim()) && !REFUSED.test(i.res) && !/^(?:cancell?ed|rejected)$/i.test(i.sn.trim())) i.finished = true;
}

const TYPES: [RegExp, string][] = [[/^(?:type[:/ -]*)?bug$/i, "Bug"], [/^(?:type[:/ -]*)?epic$/i, "Epic"], [/^(?:type[:/ -]*)?(?:enhancement|feature)$/i, "Feature"], [/^(?:type[:/ -]*)?documentation$/i, "Documentation"]];
const PRIORITY = /^(?:priority|prio)?[:/ -]*(highest|high|medium|low|lowest)$/i;
const WAITS = /\b(?:blocked by|depends on|waits for)[:\s]+((?:#\d+(?:\s*(?:,|and)\s*)?)+)/gi;
const capital = (s: string) => s.charAt(0).toUpperCase() + s.slice(1).toLowerCase();

export function githubTickets(rows: GhIssue[], clean: (s: string) => string): Tickets {
  const issues = new Map(rows.map((i): [string, Issue] => {
    const labels = (i.labels ?? []).map((l) => l.name);
    return [`#${i.number}`, {
      k: i.number, p: "#", sn: ghStatus(i), cat: "", res: "", fv: i.milestone ? [i.milestone.title] : [], labels, sector: "", upd: i.updatedAt ?? "", title: clean(i.title),
      blockedBy: [...new Set([...(i.body ?? "").matchAll(WAITS)].flatMap((m) => m[1].match(/#\d+/g) ?? []))], parent: null, created: i.createdAt ?? "",
      type: TYPES.find(([re]) => labels.some((l) => re.test(l)))?.[1] ?? "", priority: capital(labels.map((l) => PRIORITY.exec(l)?.[1]).find(Boolean) ?? ""),
    }];
  }));
  const milestones = new Map(rows.flatMap((i) => (i.milestone ? [[i.milestone.title, i.milestone.number] as const] : [])));
  return withVersions(issues, [...milestones].sort((a, b) => a[1] - b[1]).map(([n]) => n));
}

export function localTickets(items: LocalItem[], clean: (s: string) => string): Tickets {
  const issues = new Map(items.map((i): [string, Issue] => {
    const [p, k] = i.id.split("-");
    return [i.id, { k: Number(k), p, sn: i.status, cat: "", res: "", fv: i.fix_version ? [i.fix_version] : [], labels: [], sector: i.sector.trim(), upd: "", title: clean(i.title), blockedBy: [], type: i.type, priority: "", parent: i.epic || null, created: "" }];
  }));
  return withVersions(issues, [...new Set(items.map((i) => i.fix_version).filter(Boolean))].sort(byVersion));
}

function withVersions(issues: Map<string, Issue>, list: string[]): Tickets {
  const versions = list.map((n) => ({ n, rel: false, date: "" }));
  return { issues, versions, current: runningOf([...issues.values()], versions) };
}

export const readLocalTickets = async (env: Env, root: string, clean: (s: string) => string): Promise<Tickets | null> => {
  const items = await readLocalItems(env, root);
  return items?.length ? localTickets(items, clean) : null;
};

export type Merged = Map<string, MergedPr[]>;
/** The merged pull requests that GitHub ties to an issue. */
export function mergedByIssue(text: string): Merged {
  const of: Merged = new Map();
  for (const p of JSON.parse(text) as { number: number; title?: string; mergedAt?: string; closingIssuesReferences?: { number: number }[] }[]) {
    const at = Date.parse(p.mergedAt ?? ""), dated = Number.isFinite(at);
    const pr = { number: p.number, title: p.title ?? "", day: dated ? new Date(at).toLocaleDateString("sv-SE") : "", ...(dated ? { at } : {}) };
    for (const { number } of p.closingIssuesReferences ?? []) of.set(`#${number}`, [...(of.get(`#${number}`) ?? []), pr]);
  }
  return of;
}
const MERGED_LIST = ["pr", "list", "--state", "merged", "--limit", "200", "--json", "number,title,mergedAt,closingIssuesReferences"];
/** The issues of the project's repository and what was merged for them. absent = gh is not here or not signed in. */
export async function readGithubTickets(env: Env, root: string, clean: (s: string) => string): Promise<{ tickets: Tickets; merged: Merged } | { absent: string }> {
  const [list, done] = await Promise.all([gh(env, root, ISSUE_LIST), gh(env, root, MERGED_LIST)]);
  if (list.code === "ENOENT") return { absent: "the gh program is not on this machine" };
  if (list.code === 4) return { absent: "gh is not logged in to GitHub" };
  const rows = list.ok ? issuesOf(list.out) : null;
  if (!rows) throw new Error("the issues on GitHub could not be read");
  let merged: Merged = new Map();
  try { if (done.ok) merged = mergedByIssue(done.out); } catch { }
  return { tickets: githubTickets(rows, clean), merged };
}
