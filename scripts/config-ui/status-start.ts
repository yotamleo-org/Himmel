// The first page of somebody who has no record of work yet: their projects, their last changes with who read them, what was stopped, and what can be set up next.
import { execFile } from "node:child_process";
import { closeSync, constants, fstatSync, openSync, readSync } from "node:fs";
import { join } from "node:path";
import type { Project } from "./projects";
import type { Change, SetUp, Start, StatusModel, Stop } from "./status-types";

type Env = Record<string, string | undefined>;
const CHANGES = 10, STOPS = 10, PER_PROJECT = 12, TAIL = 2 * 1024 * 1024, MATCHED = 400;

function git(repo: string, args: string[]): Promise<string> {
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_")));
  return new Promise((done) => {
    execFile("git", ["-C", repo, "-c", "log.showSignature=false", ...args], { env, timeout: 10_000, maxBuffer: 16 * 1024 * 1024 }, (err, out) => done(err ? "" : String(out).trim()));
  });
}
/** The whole rows in the last part of a file of rows; null = there is no such file. Opening never waits, whatever lies there. */
function lastRows(file: string): Record<string, unknown>[] | null {
  let fd: number;
  try { fd = openSync(file, constants.O_RDONLY | (constants.O_NONBLOCK ?? 0)); } catch { return null; }
  try {
    const stat = fstatSync(fd), { size } = stat;
    if (!stat.isFile()) return null;
    const from = Math.max(0, size - TAIL), buf = Buffer.alloc(size - from);
    readSync(fd, buf, 0, buf.length, from);
    const lines = buf.toString("utf8").split("\n");
    if (from) lines.shift();
    return lines.flatMap((l) => { try { const row = JSON.parse(l); return row && typeof row === "object" ? [row] : []; } catch { return []; } });
  } finally { closeSync(fd); }
}

type Reading = { model: string; found: number };
/** Who read which commit, from the review ledger of the project: the full id of the commit, then each model that answered and how many faults it named. */
function readingsOf(rows: Record<string, unknown>[]): Map<string, Map<string, number>> {
  const of = new Map<string, Map<string, number>>();
  for (const r of rows) {
    const { kind, head, model } = r;
    if (typeof head !== "string" || !/^[0-9a-f]{40}$/.test(head) || typeof model !== "string" || !model) continue;
    if (kind !== "finding" && !(kind === "avail" && r.status === "ok")) continue;
    const by = of.get(head) ?? new Map<string, number>();
    by.set(model, (by.get(model) ?? 0) + (kind === "finding" ? 1 : 0));
    of.set(head, by);
  }
  return of;
}
const bare = (subject: string) => subject.replace(/\s*\(#\d+\)$/, "");

type Commit = { hash: string; at: number; made: number; title: string };
const COMMIT = "--format=%H%x09%ct%x09%at%x09%s";
const commitsOf = (log: string): Commit[] => log.split("\n").filter(Boolean).map((l) => { const [hash, at, made, ...title] = l.split("\t"); return { hash, at: Number(at) * 1000, made: Number(made), title: title.join("\t") }; });
/** Whether one of the two commits has the other one in its history. */
const builtOn = async (repo: string, a: string, b: string) => [a, b].includes(await git(repo, ["merge-base", a, b]));
/** One name for all commits of one change. Its title, the time of writing and the lines it changes, with those around them, name a commit, also on another branch. A pull request on main has the name of its branch when both change the same files to the same contents. Two changes that only share a title stay two, and so do a commit and one that builds on it. */
async function changeNames(repo: string, main: string, landed: Commit[], seen: Commit[]): Promise<(c: Commit) => string> {
  const onMain = new Set(landed.map((c) => c.hash)), same = new Map<string, string>();
  const files = (...range: string[]) => git(repo, ["diff", "--raw", "--no-abbrev", ...range]);
  await Promise.all(seen.filter((c) => main && !onMain.has(c.hash)).map(async (c) => {
    const merged = landed.filter((m) => m.title !== bare(m.title) && bare(m.title) === bare(c.title));
    const own = merged.length ? await files(`${main}...${c.hash}`) : "";
    for (const m of merged) if (own && own === await files(`${m.hash}^`, m.hash)) same.set(c.hash, m.hash);
  }));
  const merges = new Set(same.values()), label = (c: Commit) => `${bare(c.title)}\0${c.made}`, of = new Map<string, Set<string>>(), lines = new Map<string, string>();
  for (const c of [...landed, ...seen]) of.set(label(c), (of.get(label(c)) ?? new Set<string>()).add(c.hash));
  await Promise.all([...of.values()].filter((g) => g.size > 1).flatMap((g) => [...g]).map(async (hash) => {
    const text = await git(repo, ["show", "-U3", "--binary", "--no-ext-diff", "--no-textconv", "--format=format:x", hash]);
    lines.set(hash, text ? text.replace(/^(?:index |@@ ).*$/gm, "") : hash);
  }));
  for (const group of [...of.values()].filter((g) => g.size > 1)) {
    const changes: { text: string; hashes: string[] }[] = [];
    for (const hash of group) {
      const text = lines.get(hash)!;
      let own = { text, hashes: [] as string[] };
      for (const old of changes) if (old.text === text && !(await Promise.all(old.hashes.map((h) => builtOn(repo, h, hash)))).includes(true)) { own = old; break; }
      if (!own.hashes.length) changes.push(own);
      own.hashes.push(hash);
      lines.set(hash, own.hashes[0]);
    }
  }
  return (c) => same.get(c.hash) ?? (merges.has(c.hash) ? c.hash : `${label(c)}\0${lines.get(c.hash) ?? ""}`);
}

async function changesOf(p: Project, env: Env): Promise<Change[]> {
  const [email, common] = await Promise.all([git(p.path, ["config", "user.email"]), git(p.path, ["rev-parse", "--path-format=absolute", "--git-common-dir"])]);
  if (!common || !email) return [];
  let main = "";
  for (const ref of ["origin/main", "origin/master", "main", "master"]) if ((main = await git(p.path, ["rev-parse", "--verify", "--quiet", `${ref}^{commit}`]))) break;
  const log = await git(p.path, ["log", "--branches", "--remotes=origin", "--no-merges", "-n", String(PER_PROJECT), COMMIT, "--fixed-strings", `--author=<${email}>`]);
  const readings = readingsOf(lastRows(env.CR_LEDGER || join(common, "cr-critic-scores.jsonl")) ?? []), heads = [...readings.keys()].slice(-MATCHED);
  const [landed, read] = await Promise.all([
    main ? git(p.path, ["log", "-n", "2000", COMMIT, main]) : "",
    heads.length ? git(p.path, ["log", "--no-walk", "--ignore-missing", COMMIT, ...heads]) : "",
  ]);
  const onMain = new Set(commitsOf(landed).map((c) => c.hash)), commits = commitsOf(log), readHeads = commitsOf(read);
  const nameOf = await changeNames(p.path, main, commitsOf(landed), [...commits, ...readHeads]), readOf = new Map(readHeads.map((c) => [nameOf(c), c.hash]));
  const shown = new Map<string, Change>();
  for (const c of commits) {
    const key = nameOf(c), by = readings.get(c.hash) ?? readings.get(readOf.get(key) ?? ""), old = shown.get(key);
    const readers: Reading[] = by ? [...by].map(([model, found]) => ({ model, found })) : [];
    if (!old) shown.set(key, { project: p.name, title: c.title, at: new Date(c.at).toISOString(), main: onMain.has(c.hash), readers });
    else {
      old.main ||= onMain.has(c.hash);
      if (!old.readers.length) old.readers = readers;
    }
  }
  return [...shown.values()];
}

const capital = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);
/** The first line of a refusal without the name of its check, its marks and the way round it. */
export function whyWords(line: string, member: string): string {
  const said = line.replace(/^[^\p{L}]+/u, "").replace(/^[a-z][a-z0-9]*(?:-[a-z0-9]+)+:\s*/, "").replace(/<redacted>\s*/g, "").replace(/;\s*bypass:.*$/, "").replace(/[\s:.;]+$/, "");
  return capital(said || member.replace(/\.\w+$/, "").replace(/^block-/, "").replaceAll("-", " "));
}

/** The refusals in the run record of the checks. A check that could not run is no refusal of what was asked. null = the project keeps no record. */
function stopsOf(p: Project): Stop[] | null {
  const rows = lastRows(join(p.path, ".claude", "logs", "hook-runs.jsonl"));
  return rows && rows.flatMap((r) => (Array.isArray(r.members) ? r.members : []).filter((m) => m?.outcome === "deny" && m.reason === "RULE").map((m) => ({
    project: p.name, at: String(r.ts ?? ""), why: whyWords(String(m.denyLine ?? ""), String(m.member ?? "")), times: 1,
  })));
}
/** The same refusal once, with how often it came. */
function grouped(stops: Stop[]): Stop[] {
  const of = new Map<string, Stop>();
  for (const s of stops.sort((a, b) => b.at.localeCompare(a.at))) {
    const id = [s.project, s.why].join("\0"), old = of.get(id);
    if (old) old.times++;
    else of.set(id, s);
  }
  return [...of.values()].slice(0, STOPS);
}

/** What is not set up yet, each once, in the order in which it helps. */
export function nextSteps(m: Pick<StatusModel, "sources" | "tracker" | "prBase">, read: boolean): SetUp[] {
  const out: SetUp[] = [], kind = m.tracker ?? "jira", noGithub = m.sources.github.state === "absent" && !!m.prBase;
  if (kind === "none" || (kind === "local" && m.sources.jira.state === "absent")) out.push({ id: "tickets", title: "See your tickets here", text: "They can come from Jira or from a list in your own notes. Issues on GitHub appear by themselves once GitHub is connected.", href: "#/config?tile=tracker" });
  if (kind === "jira" && m.sources.jira.state === "absent") out.push({ id: "jira", title: "Fetch your Jira tickets", text: "Jira is chosen, but its tickets are not on this computer yet. Run this in the Himmel folder:", command: "node scripts/jira/dist/index.js mirror" });
  if (noGithub || (kind === "github" && m.sources.jira.state === "absent")) out.push({ id: "github", title: "Connect GitHub", text: "Then you see your issues, your open pull requests and their checks here. Run this in your terminal:", command: "gh auth login" });
  if (!read) out.push({ id: "reader", title: "Let a second model read your changes", text: "It looks for faults that the first one missed.", href: "#/config?tile=review" });
  return out;
}

export async function readStart(env: Env, projects: { current: string; list: Project[] }, model: Pick<StatusModel, "sources" | "tracker" | "prBase">, plain: (s: string) => string): Promise<Start> {
  const all = await Promise.all(projects.list.map(async (p) => ({ p, changes: await changesOf(p, env), stops: stopsOf(p) })));
  const changes = all.flatMap((x) => x.changes).sort((a, b) => b.at.localeCompare(a.at)), kept = all.filter((x) => x.stops);
  return {
    projects: all.map(({ p, changes: own }) => ({ name: p.name, current: p.name === projects.current, last: own.map((c) => c.at).sort().at(-1) ?? null })),
    changes: changes.slice(0, CHANGES).map((c) => ({ ...c, title: plain(c.title) })),
    stopped: kept.length ? grouped(kept.flatMap((x) => x.stops!)).map((s) => ({ ...s, why: plain(s.why) })) : null,
    next: nextSteps(model, changes.some((c) => c.readers.length > 0)),
  };
}
