#!/usr/bin/env bun
import { appendFileSync, existsSync, mkdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { defaultRoot } from "./bus";
import { projectPath, readLiveChief } from "./live-chief";
import { resolveBash } from "../himmelctl/lib/helpers.js";

const USAGE = `usage:
  bun needs-you.ts add "<question or line for the operator>" [--new-since "<what changed since the old answer>"]
  bun needs-you.ts close <number> "<the answer>"
  bun needs-you.ts check < <reply text>`;
const POINT = /^([0-9]+[a-z]?)\.\s+|^\*\*([A-Z])\.\s+/;
const HEADING = /^(#+)\s+(.*)$/;
const FALLBACK = "## Questions: answer when you like";
const ANSWERED_EXIT = 3;

class Refusal extends Error {
  constructor(message: string, readonly exit = 1) { super(message); }
}

function listFile(): string {
  let dir = process.env.NEEDS_YOU_DIR;
  if (!dir) {
    const lib = resolve(import.meta.dir, "../lib");
    const script = `. "$1/load-dotenv.sh" && load_dotenv HANDOVER_DIR USER_SLUG >/dev/null 2>&1; . "$1/handover-path.sh" && c=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir) && r=$(handover_root) && printf '%s/%s/%s/specs/status' "$r" "\${USER_SLUG:-}" "$(basename "\${c%/.git}")"`;
    const p = Bun.spawnSync([resolveBash(), "-c", script, "needs-you", lib], { stderr: "pipe" });
    dir = p.exitCode === 0 ? p.stdout.toString() : "";
    if (!dir) throw new Refusal(`the handover root cannot be told: ${p.stderr.toString().trim()}`);
  }
  const names = JSON.parse(readFileSync(join(dir, "work-import.json"), "utf8")) as { needs?: string };
  if (!names.needs) throw new Refusal(`${join(dir, "work-import.json")} names no "needs" list`);
  return join(dir, names.needs);
}

type Point = { no: string; from: number; to: number };

export function parse(body: string): { lines: string[]; points: Point[]; done: number } {
  const lines = body.split("\n");
  const points: Point[] = [];
  let level = 0, done = -1, open: Point | null = null, part = false;
  lines.forEach((line, i) => {
    const head = HEADING.exec(line);
    if (head) {
      open = null;
      part = true;
      if (!level || head[1].length <= level) {
        level = /^done\b/i.test(head[2]) ? head[1].length : 0;
        if (level && done < 0) done = i;
      }
      return;
    }
    if (level || !part) return;
    const m = POINT.exec(line);
    if (m) {
      open = { no: m[1] ?? m[2], from: i, to: i + 1 };
      points.push(open);
    } else if (open && line.trim()) {
      if (/^\s/.test(line) || i === open.to) open.to = i + 1;
      else open = null;
    }
  });
  return { lines, points, done };
}

export type Answer = { when: string; subject: string; text: string };

export function oldAnswers(body: string, rulings: string): Answer[] {
  const { lines, done } = parse(body);
  const closed = (done < 0 ? [] : lines.slice(done + 1)).flatMap((line): Answer[] => {
    const m = /^- (\d{1,2} [A-Z][a-z]+,? \d{1,2}:\d{2}):? (?:\(point \w+\) )*(.+)$/.exec(line);
    if (!m || /\breplaced by the next number\b| Answer: replaced(?::| by \d)/i.test(m[2])) return [];
    return [{ when: m[1], subject: m[2].split(" Answer: ")[0], text: line.slice(2) }];
  });
  const ruled = rulings.split("\n").filter((l) => l.trim()).map((l) => JSON.parse(l) as { id: number; date: string; line: string; status: string; reserved?: boolean })
    .filter((r) => r.status === "in-force" && !r.reserved)
    .map((r) => ({ when: r.date, subject: r.line, text: `${r.date} (decision ${r.id}) ${r.line}` }));
  return [...closed, ...ruled];
}

function subjectWords(text: string): Set<string> {
  const sentences = text.replace(/https?:\/\/\S+|\*\*|^\(point \w+\) /g, "").split(/(?<=[.?!:])\s+/);
  let opening = "";
  for (const s of sentences) {
    opening += ` ${s}`;
    if (opening.split(/\s+/).length > 8) break;
  }
  const words = (opening.toLowerCase().match(/[\p{L}\p{N}]+(?:-[\p{L}\p{N}]+)*/gu) ?? []).filter((w) => w.length > 2 && !/^\d+$/.test(w));
  return new Set(words.map((w) => (w === "auto" ? "automatic" : w.replace(/(?<=.{4})(?:ing|ed|es|s)$/, ""))));
}

const LIKELY = 0.5, RELATED = 0.35, RARE_SHARED = 4, RARE = 3.5;

export function answeredBefore(text: string, answers: Answer[]): Answer[] {
  const subjects = answers.map((a) => subjectWords(a.subject));
  const seen = new Map<string, number>();
  for (const words of subjects) for (const w of words) seen.set(w, (seen.get(w) ?? 0) + 1);
  const rarity = (w: string) => Math.log((Math.max(answers.length, 1000) + 1) / ((seen.get(w) ?? 0) + 1));
  const weight = (words: Iterable<string>) => [...words].reduce((sum, w) => sum + rarity(w) ** 2, 0);
  const asked = subjectWords(text);
  const near = answers.map((answer, i) => {
    const shared = [...asked].filter((w) => subjects[i].has(w));
    return { answer, score: weight(shared) / Math.sqrt(weight(asked) * weight(subjects[i]) || 1), rare: shared.filter((w) => rarity(w) > RARE).length };
  }).sort((a, b) => b.score - a.score);
  if (!near.some((n) => n.score >= LIKELY && n.rare >= RARE_SHARED)) return [];
  return near.filter((n) => n.score >= RELATED).slice(0, 3).map((n) => n.answer);
}

const answeredText = (found: Answer[]) => `this question looks answered already, so it was not added and not sent:
${found.map((a) => `  ${a.text}`).join("\n")}
Act on that answer. Only if something changed since then, ask with: bun scripts/telegram/needs-you.ts add "<text>" --new-since "<what changed since that answer>"`;

function foundFor(text: string, file: string, body: string): Answer[] {
  const rulings = join(dirname(file), "../decisions/rulings-in-force.jsonl");
  return answeredBefore(text, oldAnswers(body, existsSync(rulings) ? readFileSync(rulings, "utf8") : ""));
}

export function mirroredAsks(reply: string): string[] {
  const asks: string[] = [];
  let fence = false, open = false;
  for (const line of reply.split("\n")) {
    if (/^\s*(`{3,}|~{3,})/.test(line)) { fence = !fence; open = false; continue; }
    if (fence) continue;
    if (MIRRORED.test(line)) { asks.push(line.replace(MIRRORED, "").trim()); open = true; }
    else if (open && line.trim()) asks[asks.length - 1] += ` ${line.trim()}`;
    else open = false;
  }
  return asks;
}

function save(file: string, body: string): void {
  writeFileSync(`${file}.${process.pid}`, body);
  renameSync(`${file}.${process.pid}`, file);
}

function locked<T>(file: string, change: () => T): T {
  const lock = `${file}.lock`;
  for (let tries = 0; ; tries++) {
    try {
      writeFileSync(lock, "", { flag: "wx" });
      break;
    } catch (e) {
      if (tries >= 200) throw new Refusal(`another change holds ${lock}; remove it if nothing runs`);
      try {
        if (Date.now() - statSync(lock).mtimeMs > 120_000) rmSync(lock, { force: true });
      } catch {}
      Bun.sleepSync(100);
    }
  }
  try {
    return change();
  } finally {
    rmSync(lock, { force: true });
  }
}

export function addPoint(body: string, text: string): { body: string; no: number } {
  const { lines, points, done } = parse(body);
  const used = [...points.map((p) => parseInt(p.no, 10) || 0), ...[...body.matchAll(/\(point ([0-9]+)/g)].map((m) => Number(m[1]))];
  const no = Math.max(0, ...used) + 1;
  const end = done < 0 ? lines.length : done;
  let head = lines.findIndex((l, i) => i < end && /^##\s/.test(l));
  if (head < 0) {
    lines.splice(end, 0, FALLBACK, "");
    head = end;
  }
  let at = head + 1;
  while (at < lines.length && !HEADING.test(lines[at])) at++;
  while (at > head + 1 && !lines[at - 1].trim()) at--;
  lines.splice(at, 0, `${no}. ${text}`);
  return { body: lines.join("\n"), no };
}

export function closePoint(body: string, no: string, answer: string, at: Date): string {
  const { lines, points } = parse(body);
  const found = points.filter((p) => p.no === no);
  if (found.length !== 1) throw new Refusal(`${found.length} open points carry the number ${no}, expected exactly one`);
  const [p] = found;
  const said = lines.slice(p.from, p.to).join(" ").replace(POINT, "").replace(/\s+/g, " ").trim();
  lines.splice(p.from, p.to - p.from);
  const two = (n: number) => String(n).padStart(2, "0");
  const when = `${at.getDate()} ${at.toLocaleString("en-US", { month: "short" })} ${two(at.getHours())}:${two(at.getMinutes())}`;
  const entry = `- ${when} (point ${no}) ${said} Answer: ${answer}`;
  const done = parse(lines.join("\n")).done;
  if (done < 0) lines.push("## Done", entry, "");
  else lines.splice(done + 1, 0, entry);
  return lines.join("\n");
}

const MIRRORED = /^[ \t]*(?:(?:\d+[.)]|[-*•])[ \t]*)?Needs you:/;

export function refusal(reply: string, standing: string[], mirrored = false): string | null {
  let fence = "", copied = false;
  const prose: string[] = [];
  for (const line of reply.split("\n")) {
    copied = mirrored && !fence && (MIRRORED.test(line) || (copied && line.trim() !== ""));
    const mark = /^\s*(`{3,}|~{3,})/.exec(line)?.[1];
    if (mark) {
      if (!fence) fence = mark;
      else if (mark.startsWith(fence)) fence = "";
    } else if (!fence && !copied && !/^\s*[>|]/.test(line)) prose.push(line.replace(/`[^`]*`/g, "`_`"));
  }
  const stands = (line: string) => [...line.matchAll(/\b(?:needs you|point)\s+([0-9]+[a-z]?|[a-z])\b/gi)].some((m) => standing.includes(m[1]) || standing.includes(m[1].toUpperCase()));
  const forHim = prose.filter((l) => /^\s*(?:(?:[0-9]+[.)]|[-*•])\s*)?\**needs you\b(?!\**\s*:\s*\**\s*(?:nothing|none)\b)/i.test(l));
  const asks = prose.some((l) => /\?[\s*_")\]]*$/.test(l));
  if (forHim.every(stands) && (!asks || prose.some(stands))) return null;
  return `Your reply holds a question or a line for the operator that names no point standing on the Needs you list (standing: ${standing.join(", ") || "none"}). Put it on the list, which also sends it to Telegram: bun scripts/telegram/needs-you.ts add "<text>". Then name it in the reply as "Needs you <number>: <text>". Close an answered one with: bun scripts/telegram/needs-you.ts close <number> "<answer>". A question nobody has to answer is reworded as a statement.`;
}

async function isMirrored(): Promise<boolean> {
  const own = process.env.T3CODE_THREAD_ID;
  return Boolean(own) && (await readLiveChief(defaultRoot(), projectPath()))?.chief.thread === own;
}

function send(text: string): void {
  const route = process.env.NEEDS_YOU_ROUTE;
  const cmd = route ? [route] : [process.execPath, join(import.meta.dir, "chief-route.ts")];
  const p = Bun.spawnSync([...cmd, "reply", "--kind", "chief-ask", "operator", text], { stderr: "pipe" });
  const cls = p.stdout.toString().trim().split("\n").pop();
  if (p.exitCode !== 0 || cls !== "escalate") throw new Refusal(`NOT sent to Telegram, so the point was not added (${p.stderr.toString().trim() || `class ${cls}`})`);
}

export const notePath = (root: string): string => join(root, "consoles", "needs-you-sent.jsonl");

function record(no: number, text: string, at: number): void {
  try {
    const file = notePath(defaultRoot());
    mkdirSync(dirname(file), { recursive: true });
    appendFileSync(file, JSON.stringify({ no: String(no), text, at }) + "\n", { mode: 0o600 });
  } catch (e) {
    console.error(`needs-you: point ${no} was handed to Telegram but is not noted, so the digest sends it again (${(e as Error).message})`);
  }
}

if (import.meta.main) {
  const [verb, ...args] = process.argv.slice(2);
  try {
    const changed = args[1] === "--new-since" && args.length === 3 ? args[2].trim() : "";
    if (verb === "add" && args[0]?.trim() && (args.length === 1 || changed)) {
      const text = `${args[0]}${changed && ` New since your last answer: ${changed}`}`.replace(/\s+/g, " ").trim();
      const file = listFile(), at = Date.now();
      const no = locked(file, () => {
        const before = readFileSync(file, "utf8");
        const found = changed ? [] : foundFor(text, file, before);
        if (found.length) throw new Refusal(answeredText(found), ANSWERED_EXIT);
        const next = addPoint(before, text);
        save(file, next.body);
        try {
          send(`Needs you ${next.no}: ${text}`);
        } catch (e) {
          save(file, before);
          throw e;
        }
        record(next.no, text, at);
        return next.no;
      });
      console.log(`Needs you ${no}: ${text}`);
    } else if (verb === "close" && args.length === 2 && args[1].trim()) {
      const file = listFile();
      locked(file, () => save(file, closePoint(readFileSync(file, "utf8"), args[0], args[1].replace(/\s+/g, " ").trim(), new Date())));
      console.log(`closed point ${args[0]}`);
    } else if (verb === "check" && args.length === 0) {
      const reply = await Bun.stdin.text(), file = listFile(), body = readFileSync(file, "utf8"), mirrored = await isMirrored();
      const answered = mirrored ? mirroredAsks(reply).map((ask) => ({ ask, found: foundFor(ask, file, body) })).find((a) => a.found.length) : undefined;
      const why = [refusal(reply, parse(body).points.map((p) => p.no), mirrored), answered && `"Needs you: ${answered.ask}": ${answeredText(answered.found)}`].filter(Boolean);
      if (why.length) console.log(why.join("\n\n"));
    } else {
      console.error(USAGE);
      process.exit(2);
    }
  } catch (e) {
    console.error(`needs-you: ${(e as Error).message}`);
    process.exit(e instanceof Refusal ? e.exit : 1);
  }
}
