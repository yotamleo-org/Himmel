import { spawnSync } from "node:child_process";
import { readFileSync, existsSync } from "node:fs";
import { join } from "node:path";

const KEY = /[A-Z][A-Z0-9]{1,9}-[0-9]+/g;
const REF = /(?:[A-Za-z0-9_.-]+\/)?[A-Za-z0-9_.-]+#[0-9]+/g;
const WORKER = /N[0-9]+[a-z]*/g;
const TRACKER_BUDGET_MS = 1000;

export type Range = [number, number];

export function protectedRanges(text: string): Range[] {
  const out: Range[] = [];
  for (const m of text.matchAll(/`[^`]*`/g)) out.push([m.index!, m.index! + m[0].length]);
  let at = 0;
  for (const line of text.split("\n")) {
    if (line.startsWith("!") || line.startsWith("$ ")) out.push([at, at + line.length]);
    at += line.length + 1;
  }
  return out;
}

const hits = (r: Range[], a: number, b: number) => r.some(([s, e]) => a < e && b > s);

export function findDo(text: string): number {
  const prot = protectedRanges(text);
  for (let i = text.length - 4; i >= 1; i--) {
    if (text.startsWith("Do: ", i) && (text[i - 1] === " " || text[i - 1] === "\n") && !hits(prot, i - 1, i + 4)) return i - 1;
  }
  return -1;
}

function standalone(text: string, a: number, b: number): boolean {
  const before = a === 0 ? "" : text[a - 1];
  const after = b >= text.length ? "" : text[b];
  return (before === "" || before === " " || before === "\n" || before === "(") && (after === "" || /[ \n.,;:)]/.test(after));
}

const TRACKER_PARALLEL = 12;
const TRACKER_REAP_MS = 300;

const TRACKER_RUNNER = `
const { execFile } = require("node:child_process");
const [cli, deadline, width, ...keys] = process.argv.slice(1);
const next = () => {
  const left = Number(deadline) - Date.now();
  if (!keys.length || left <= 0) return;
  const key = keys.shift();
  const env = { ...process.env, JIRA_PROJECT_KEY: key.slice(0, key.lastIndexOf("-")) };
  const call = execFile(process.execPath, [cli, "get", key, "--short"], { timeout: left, killSignal: "SIGKILL", maxBuffer: 1 << 16, env }, (err, out) => {
    const late = Boolean(err && err.killed && Date.now() >= Number(deadline));
    process.stdout.write(JSON.stringify([key, err ? "" : out.split(String.fromCharCode(10))[0], late]) + String.fromCharCode(10));
    next();
  });
  call.stdin.end();
};
for (let i = 0; i < Number(width); i++) next();
`;

function trackerTitles(keys: string[], deadline: number): { titles: Map<string, string>; timedOut: Set<string> } {
  const titles = new Map<string, string>();
  const timedOut = new Set<string>();
  const cli = process.env.HIMMEL_JIRA_CLI || join(import.meta.dir, "..", "jira", "dist", "index.js");
  if (!keys.length || (process.env.HIMMEL_TEST_FIXTURE === "1" && !process.env.HIMMEL_JIRA_CLI) || !existsSync(cli)) return { titles, timedOut };
  const left = deadline - Date.now();
  if (left <= 0) return { titles, timedOut: new Set(keys) };
  const r = spawnSync("node", ["-e", TRACKER_RUNNER, cli, String(deadline), String(TRACKER_PARALLEL), ...keys], {
    encoding: "utf8", timeout: left + TRACKER_REAP_MS, killSignal: "SIGKILL", maxBuffer: 1 << 20, stdio: ["ignore", "pipe", "ignore"],
  });
  const answered = new Set<string>();
  for (const line of (r.stdout ?? "").split("\n").slice(0, -1).filter((l) => l.startsWith('["'))) {
    const [key, header, late] = JSON.parse(line) as [string, string, boolean];
    answered.add(key);
    if (late) timedOut.add(key);
    const [got, , , title] = header.split("\t");
    if (got === key && title?.trim()) titles.set(key, title.trim());
  }
  if (Date.now() >= deadline) for (const key of keys) if (!answered.has(key)) timedOut.add(key);
  return { titles, timedOut };
}

function mirrorSummary(mirrorRoot: string, key: string): string | null {
  const file = join(mirrorRoot, key.slice(0, key.lastIndexOf("-")), `${key}.md`);
  if (!existsSync(file)) return null;
  const h1 = readFileSync(file, "utf8").split("\n").find((l) => l.startsWith(`# ${key}: `));
  return h1?.slice(`# ${key}: `.length).trim() || null;
}

export const knownProject = (mirrorRoot: string, project: string) => project === process.env.JIRA_PROJECT_KEY || existsSync(join(mirrorRoot, project));

export function briefText(text: string, mirrorRoot: string, refWord: string): string {
  return briefTextCounted(text, mirrorRoot, refWord).text;
}

export function briefTextCounted(text: string, mirrorRoot: string, refWord: string, trackerBudgetMs = TRACKER_BUDGET_MS): { text: string; keys: number; unresolved: string[]; timedOut: string[] } {
  const doAt = findDo(text);
  const body = doAt < 0 ? text : text.slice(0, doAt);
  const doStep = doAt < 0 ? "" : text.slice(doAt + 1);
  const prot = protectedRanges(text);
  const edits: { at: number; end: number; with: string }[] = [];
  const trailers: string[] = [];
  const unresolved: string[] = [];
  const deadline = Date.now() + trackerBudgetMs;

  const named = new Set([...text.matchAll(KEY)].map((m) => m[0]));
  const seen = new Set([...named].filter((key) => knownProject(mirrorRoot, key.slice(0, key.lastIndexOf("-")))));
  const mirrored = new Map([...seen].map((key) => [key, mirrorSummary(mirrorRoot, key)]));
  const tracker = trackerTitles([...seen].filter((key) => mirrored.get(key) === null), deadline);

  for (const key of seen) {
    const summary = mirrored.get(key) ?? tracker.titles.get(key) ?? null;
    if (summary === null) { unresolved.push(key); continue; }
    const spot = [...body.matchAll(new RegExp(key.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"), "g"))].find((k) => {
      const a = k.index!; const b = a + key.length;
      return !hits(prot, a, b) && standalone(body, a, b) && !/(--key |=|\/)$/.test(body.slice(0, a));
    });
    if (spot) {
      const b = spot.index! + key.length;
      const has = [...Array(4).keys()].some((n) => body.slice(b + n, b + n + 12) === summary.slice(0, 12));
      if (!has) edits.push({ at: b, end: b, with: ` (${summary})` });
    } else {
      trailers.push(`${key}: ${summary}`);
    }
  }

  for (const m of body.matchAll(REF)) {
    const a = m.index!; const b = a + m[0].length;
    if (hits(prot, a, b) || !standalone(body, a, b)) continue;
    const [repo, num] = m[0].split("#");
    edits.push({ at: a, end: b, with: `${refWord} ${num} in ${repo}` });
  }
  for (const m of body.matchAll(WORKER)) {
    const a = m.index!; const b = a + m[0].length;
    if (hits(prot, a, b) || !standalone(body, a, b) || /worker $/i.test(body.slice(0, a))) continue;
    edits.push({ at: a, end: b, with: `worker ${m[0]}` });
  }

  let out = body;
  for (const e of edits.sort((x, y) => y.at - x.at)) out = out.slice(0, e.at) + e.with + out.slice(e.end);
  const keys = seen.size;
  const timedOut = unresolved.filter((key) => tracker.timedOut.has(key));
  if (!trailers.length) return { text: doAt < 0 ? out : `${out}${text[doAt]}${doStep}`, keys, unresolved, timedOut };
  return { text: doAt < 0 ? `${out}\n${trailers.join("\n")}` : `${out}\n${trailers.join("\n")}\n${doStep}`, keys, unresolved, timedOut };
}
