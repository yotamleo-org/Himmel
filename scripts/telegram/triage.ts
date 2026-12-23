import { spawn } from "bun";
import { join } from "node:path";
import { BASH_BIN, REPO_ROOT, killTree } from "./run";
import { SPAWN_OWN_GROUP } from "../lib/kill-tree.mjs";

export type TriageVerdict = "ignore" | "ack" | "spawn-low" | "spawn-high";
export type TriageModelOverride = "haiku";
export type ModelOverride = "haiku" | "sonnet" | "opus";
export type TriageInvokeFn = (args: string[], prompt: string) => Promise<string>;
export type TriageDeps = { invoke?: TriageInvokeFn; timeoutMs?: number; sessionLabel?: string; fromOperator?: boolean };

const VERDICTS = new Set<TriageVerdict>(["ignore", "ack", "spawn-low", "spawn-high"]);
const DEFAULT_TIMEOUT_MS = 20_000;

export function parseTriageVerdict(raw: string): TriageVerdict {
  const t = raw.trim();
  return VERDICTS.has(t as TriageVerdict) ? (t as TriageVerdict) : "spawn-high";
}

function resolveTimeoutMs(): number {
  const raw = Number(process.env.TELEGRAM_TRIAGE_TIMEOUT_MS);
  return Number.isFinite(raw) && raw > 0 ? raw : DEFAULT_TIMEOUT_MS;
}

function triagePrompt(text: string, fromOperator: boolean): string {
  return [
    "Classify this Telegram group message for whether it needs an agent spawn.",
    ...(fromOperator
      ? ["This message is from the human operator the agent works for: it is an",
         "instruction or a question addressed to the agent, and a terse or",
         "context-free follow-up is still a request."]
      : ["This message is a shared-group post and is NOT from the operator.",
         "Most such traffic is ordinary chatter that needs no agent at all."]),
    "The verdict decides what HAPPENS to the message:",
    "- ignore: silently discarded, nobody ever sees it. Group noise only.",
    "- ack: ALSO silently discarded — no acknowledgement is sent. Use it only for",
    "  messages that need no response at all.",
    "- spawn-low: answered by a small cheap model. Use for anything addressed to",
    "  the agent that is simple, terse, or a follow-up.",
    "- spawn-high: answered by the full model. Use for real work or hard questions.",
    "Answer with exactly one token: ignore, ack, spawn-low, or spawn-high.",
    "Message:",
    text,
  ].join("\n");
}

const REFUSAL_CLASSES: Array<[RegExp, string]> = [
  [/no usable credentials|api[_ -]?key|unauthorized|forbidden|\b401\b|\b403\b|authentication/i,
   "lane refusal: missing or rejected provider credentials"],
  [/rate.?limit|\b429\b|quota|too many requests/i,
   "lane refusal: rate limited or out of quota"],
];

function outputTail(s: string): string {
  const t = s.trim();
  return t ? t.slice(-512) : "(empty)";
}

export function classifierFailureMessage(argv: string[], code: number | null, stdout: string, stderr: string): string {
  const named = REFUSAL_CLASSES.find(([re]) => re.test(`${stdout}\n${stderr}`))?.[1];
  return `triage exited ${code}${named ? ` — ${named}` : ""}; argv: ${argv.join(" ")}; stderr: ${outputTail(stderr)}; stdout: ${outputTail(stdout)}`;
}

export async function defaultInvoke(args: string[], prompt: string, timeoutMs: number): Promise<string> {
  const p = spawn([...args, prompt], { ...SPAWN_OWN_GROUP, stdin: "ignore", stdout: "pipe", stderr: "pipe" });
  let timedOut = false;
  return await new Promise<string>((resolve, reject) => {
    const timer = setTimeout(() => {
      timedOut = true;
      killTree(p.pid, (s) => p.kill(s as any));
      reject(new Error("triage timeout"));
    }, timeoutMs);

    Promise.all([
      new Response(p.stdout).text(),
      new Response(p.stderr).text(),
      p.exited,
    ]).then(([stdout, stderr, code]) => {
      if (timedOut) return;
      if (code !== 0) reject(new Error(classifierFailureMessage(args, code, stdout, stderr)));
      else resolve(stdout);
    }).catch(reject).finally(() => { clearTimeout(timer); });
  });
}

function invokeWithTimeout(invokeP: Promise<string>, timeoutMs: number): Promise<string> {
  let timedOut = false;
  return new Promise<string>((resolve, reject) => {
    const timer = setTimeout(() => { timedOut = true; reject(new Error("triage timeout")); }, timeoutMs);
    invokeP.then(
      (out) => { if (!timedOut) resolve(out); },
      (err) => { if (!timedOut) reject(err); },
    ).finally(() => { clearTimeout(timer); });
  });
}

export type TriageCounters = { spawnHighVerdict: number; failOpen: number; total: number };
const counters: TriageCounters = { spawnHighVerdict: 0, failOpen: 0, total: 0 };

export function getTriageCounters(): TriageCounters {
  return { ...counters };
}

export function resetTriageCounters(): void {
  counters.spawnHighVerdict = 0;
  counters.failOpen = 0;
  counters.total = 0;
}

export async function classifyForSpawn(text: string, deps: TriageDeps = {}): Promise<TriageVerdict> {
  const model = process.env.TELEGRAM_TRIAGE_MODEL?.trim() || "deepseek-v4-flash";
  const provider = process.env.TELEGRAM_TRIAGE_PROVIDER?.trim() || "deepseek";
  const args = [BASH_BIN, join(REPO_ROOT, "scripts", "hermes", "invoke.sh"), "--model", model, "--provider", provider];
  const timeoutMs = deps.timeoutMs ?? resolveTimeoutMs();
  const label = deps.sessionLabel ?? "unknown-session";

  try {
    const prompt = triagePrompt(text, deps.fromOperator === true);
    const output = deps.invoke
      ? await invokeWithTimeout(deps.invoke(args, prompt), timeoutMs)
      : await defaultInvoke(args, prompt, timeoutMs);
    const verdict = parseTriageVerdict(output);
    counters.total++;
    if (verdict === "spawn-high") {
      if (output.trim() === "spawn-high") counters.spawnHighVerdict++;
      else counters.failOpen++;
    }
    return verdict;
  } catch (e) {
    counters.total++;
    counters.failOpen++;
    console.error(`[telegram-triage] fail-open for ${label} (fail-open ${counters.failOpen}/${counters.total}): ${e}`);
    return "spawn-high";
  }
}
