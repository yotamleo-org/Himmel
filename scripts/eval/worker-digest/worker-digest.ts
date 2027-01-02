// worker-digest.ts — one worker's failures as class keys. Read-only, zero model calls.

import { readdirSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, join, resolve } from "node:path";
import { createJournalMapper, MAPPER_SCHEMA, SUITE } from "../../config-ui/agui/journal-mapper.ts";
import { mergeJournalFiles, sessionFiles } from "../../config-ui/agui/journal-merge.ts";
import { resolveJournal } from "../../config-ui/agui/sse.ts";
import { TOOL_OUTCOMES } from "../../config-ui/agui/events.ts";
import type { AgentInfo, AguiEvent, ToolOutcome } from "../../config-ui/agui/events.ts";
import { denyLinesByCall, memberOfGuardClass, readChainLogs, rollupChain } from "./chain-incidents.mjs";
import { cacheReadWeight } from "../../lib/burn-weights.mjs";
import runner from "../../hooks/run-hook-with-bash.js";

const { spawnSync } = Bun;
const DIGEST_SCHEMA = 4;
const LANES = new Set(["native", "claudex", "openrouter", "cloud", "unknown"]);
const laneEnv = process.env.WORKER_SESSION_LANE || "";
const lane = LANES.has(laneEnv) ? laneEnv : "unknown";
const REAL_TOOL = /^[A-Za-z][A-Za-z0-9_-]{0,63}$/;
const toolKey = (s: string) => TOOLS.has(s) ? s : /^mcp__[a-z0-9_-]{1,160}$/.test(s) ? s : s.startsWith("mcp__") ? "mcp" : REAL_TOOL.test(s) ? s : "other";
const errorTool = (t: string) => TOOLS.has(t) ? t : REAL_TOOL.test(t) ? t.replace(/_/g, "-") : "other";
const MISSING_TOOL = /^(?:<tool_use_error>)?(?:Error: )?(?:No such tool available: |(?:calling "tools\/call": )?Tool '[^']*' not found)/;
const SPLIT_PART = /^[A-Za-z0-9][A-Za-z0-9_.-]{0,80}$/;
const splitName = (v: unknown) => typeof v === "string" && /^[^:]+(:[^:]+)?$/.test(v) && v.split(":").every((p) => SPLIT_PART.test(p)) ? v : null;
const HEAD = /^[a-z][a-z0-9_.+-]{0,40}$/;
const COUNTED = new Set(["graphify", "qmd", "rtk"]);
const GRAPH_WRAPPER = /(?:^|\/)scripts\/graphify\/(?:leg|worker)-graph\.sh$/;
const QMD_WRAPPER = /(?:^|\/)scripts\/lib\/qmd-bounded\.sh$/;
const RTK_OWN = new Set(["gain", "proxy", "recall", "discover", "session", "cc-economics", "config", "init", "pipeline", "methods", "plugins", "tasks"]);
const CD_PREFIX = /^cd\s+(?:"[^"]*"|'[^']*'|\S+)\s*(?:&&|;)\s*/;
const ENV_PREFIX = /^(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)+(?=(?:ba|z)?sh\s)/;
const SHELL_C = /^(?:ba|z)?sh\s+-[a-z]*c\s+(?:"((?:[^"\\]|\\.)*)"|'([^']*)')\s*$/;
const commandHead = (cmd: string) => {
  let s = cmd.trim();
  for (let n = 0; n < 4; n++) {
    const next = s.replace(CD_PREFIX, "").replace(ENV_PREFIX, "");
    const sh = SHELL_C.exec(next);
    const inner = sh ? (sh[1] ?? sh[2]).trim() : next;
    if (inner === s) break;
    s = inner;
  }
  const w = s.split(/\s+/);
  let i = 0;
  while (i < w.length && /^[A-Za-z_][A-Za-z0-9_]*=/.test(w[i])) i++;
  if (w[i] === "rtk") {
    if (RTK_OWN.has(w[i + 1] ?? "") || i + 1 >= w.length) return "rtk";
    i++;
  }
  const word = w[i] ?? "";
  const base = word.slice(word.lastIndexOf("/") + 1);
  const script = word === "bash" || word === "sh" ? (w[i + 1] ?? "") : word;
  if (GRAPH_WRAPPER.test(script)) return "graphify";
  if (QMD_WRAPPER.test(script)) return "qmd";
  if (COUNTED.has(base)) return base;
  return HEAD.test(word) ? word : "other";
};
const bashCause = (cls: string) => cls.startsWith("error/") || cls.startsWith("suite/") ? "command"
  : cls.startsWith("denied/classifier:") ? "classifier"
  : cls === "denied/other" || cls === "denied/permission-prompt" || !cls.startsWith("denied/") ? "other" : "guard";
const MAX_BASH_CALLS = 5000;
const MAX_TIMED = 2000;
const REPO = resolve(import.meta.dir, "../../..");
const TRAJECTORY = join(REPO, "scripts/eval/lane-quality/trajectory.py");
const MAX_BYTES = 200 * 1024 * 1024;
const PROFILE = /^[a-z0-9][a-z0-9-]{0,40}$/;
const MAX_IDS = 5;
const EXIT_CODES = join(REPO, "scripts/observability/exit-codes.json");
const LEDGER_SLACK_MS = 10_000;

const TOOLS = new Set(["Bash", "Edit", "Write", "Read", "Grep", "Glob", "NotebookEdit", "WebFetch", "WebSearch",
  "Agent", "Task", "TaskStop", "SendMessage", "Skill", "ToolSearch", "ListAgents", "Artifact"]);
const RUN_ERRORS = new Set(["overloaded", "rate_limit", "max_tokens", "server_error", "authentication_failed",
  "billing_error", "invalid_request"]);
const KINDS = new Set(["general-purpose", "Explore", "Plan", "claude", "judge", "console-judge", "statusline-setup",
  "claude-code-guide", "gemini-subagent"]);
const slug = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
const CLASSIFIER_CATEGORIES = new Set(["Out-of-Place Publication", "Merge Without Review",
  "Session Transcript Tampering", "Security Weaken"].map(slug));
const MODEL = /^(claude|gpt|gemini|glm|codex|o\d)[a-z0-9.\-[\]]{0,60}$/i;

const HOOK_PREFIX = /^(?:PreToolUse|PermissionRequest):[\w.-]+ hook error: /;
const HOOK_ANY = /^(?:PreToolUse|PermissionRequest):[\w.-]+ hook error/;
const OPENINGS: [RegExp, string][] = [
  [/^You are a CHIEF session running a long chief-kit script/, "guard-chief-foreground"],
  [/^bus store-deny:/, "guard-bus-store"],
  [/^agent-model-deny:/, "guard-agent-model"],
  [/^Refusing a repeat:/, "guard-identical-denied-retry"],
  [/^guard-unwrap:/, "guard-unwrap"],
  [/^guard-empty-expansion:/, "guard-empty-expansion"],
  [/^graphify-fence: DENY\b/, "block-graphify-egress"],
  [/^\S+ is held by \S+ \(/, "check-write-hold"],
  [/^You are a subagent \(worker\) — .* is DENIED here/, "block-subagent-park"],
  [/^You are the dispatching parent and this is implementation — DENIED/, "orchestrator-inline-guard"],
  [/^BLOCKED: unwatch_pull_request refused\b/, "block-t3code-unwatch-open-pr"],
  [/^MEMORY CAPTURE DENIED\b/, "guard-memory-capture"],
  [/^new-comment-edit: /, "block-new-comment-edit"],
  [/^busy-loop guard: /, "block-busy-loop"],
  [/^judge write-deny: /, "guard-judge-writes"],
  [/^BLOCKED: guard-t3-thread-tools refused\b/, "guard-t3-thread-tools"],
  [/^block-subagent-release-operator-word-free:/, "block-subagent-release-operator-word-free"],
];
const DENY_OPENING = /^run-hook-with-bash: DENY ([\w.-]+)\.sh\b/;
const STOP_NOOP = /\bis not running\b|\bNo task found\b/;
const EDIT_INPUT: [keyof EditInput, RegExp][] = [
  ["not_found", /String to replace not found in file/], ["ambiguous", /Found \d+ matches of the string to replace/],
  ["unchanged", /No changes to make: old_string and new_string are exactly the same/],
  ["stale", /File has been (?:unexpectedly )?modified since (?:it was )?read/i], ["not_read", /File has not been read yet/],
];
type EditInput = { not_found: number; ambiguous: number; unchanged: number; stale: number; not_read: number };
const SEPARATOR_ERROR = /(?:^|[\s:])=+ not found\b/m;
const JUDGE_TYPE = /(^|:)(console-)?judge(-[a-z0-9-]+)?$/;
const JUDGE_BRIEF = /^[ \t]*JUDGE-BRIEF:[ \t]*[0-9a-f]{16}[ \t]*$/m;
const MAX_DENIED_CALLS = 5000, MAX_DENIED_BYTES = 65536;
const zeroOutcomes = (): Record<ToolOutcome, number> => Object.fromEntries(TOOL_OUTCOMES.map((k) => [k, 0])) as Record<ToolOutcome, number>;
const CLASSIFIER = /denied by the Claude Code auto mode classifier/;
const BRACKET = /Reason: \[([^\]\n]{1,80})\]/;
const TEST_NAME = /[\w./-]*?((?:test-[\w.-]+\.sh)|(?:[\w.-]+\.test\.ts))\b/g;
const SCRIPT_NAME = /[\w./-]*?([\w.+-]+\.sh)\b/g;
const GREP_CMD = /(?:^|[\s;&|(])(?:grep|egrep|fgrep|rg|ugrep)\s/;
const PASS_THROUGH = /^\s*(?:(?:grep|egrep|fgrep|rg|ugrep|head|tail|sort|uniq|cat)\b)/;

const lastStages = (cmd: string): string[] => {
  let stages: string[] = [], last: string[] = [""], cur = "", quote = "", ws = true;
  const endStage = () => { stages.push(cur); cur = ""; ws = true; };
  const endCommand = () => { endStage(); if (stages.some((s) => s.trim())) last = stages; stages = []; };
  for (let i = 0; i < cmd.length; i++) {
    const c = cmd[i];
    const wordStart = ws;
    ws = false;
    if (quote) {
      if (c === "\\" && quote === '"') { cur += c + (cmd[++i] ?? ""); continue; }
      if (c === quote) quote = "";
      cur += c;
    } else if (c === "\\" && cmd[i + 1] === "\n") { i++; ws = wordStart; }
    else if (c === "\\") cur += c + (cmd[++i] ?? "");
    else if (c === "#" && wordStart) { while (i + 1 < cmd.length && cmd[i + 1] !== "\n") i++; }
    else if (c === "'" || c === '"') { quote = c; cur += c; }
    else if (c === ";" || c === "\n") endCommand();
    else if (c === "&" && cmd[i + 1] === "&") { endCommand(); i++; }
    else if (c === "|" && cmd[i + 1] === "|") { endCommand(); i++; }
    else if (c === "|") endStage();
    else { cur += c; ws = /\s/.test(c); }
  }
  endCommand();
  return last;
};

const BASH_ERRORS: { sub: string; out: RegExp; cmd?: RegExp }[] = [
  { sub: "zsh-nomatch", out: /\bzsh:\d+: no matches found\b/ },
  { sub: "cr-gate-exit-14", out: /^Exit code 14\b/, cmd: /clear-(?:cr|review)-marker\.sh/ },
  { sub: "usage", out: /\busage:|expected <base>\.\.<head>|\bunknown (?:option|argument)\b|\bcannot set\b|\bunsupported\b/i },
  { sub: "no-such-file", out: /no such file or directory/i },
];
const NO_MATCH = /^Exit code 1\s*$/;
const EXIT_LINE = /^(?:Exit code \d+)?\s*$/;
const PROBE_MISS = /^(?:\S*\/)?(ls|stat|cat): (?:cannot (?:access|stat|statx) )?'?([^'\n]+?)'?(?:: stat)?: No such file or directory$/;
const OPTIONAL_PATH = /(?:^|\/)(?:cr-pending|himmel_tmp|\.himmel\/state)(?:\/|$)|(?:^|\/)\.git\/cr-ledger\.jsonl$/;
const expectedAbsent = (stages: string[], text: string) => {
  const misses = text.split("\n").filter((l) => !EXIT_LINE.test(l));
  return /^\s*(?:\S*\/)?(?:ls|stat|cat)\s/.test(stages[0] ?? "") && misses.length > 0 && misses.every((l) => {
    const hit = PROBE_MISS.exec(l.trim());
    return !!hit && OPTIONAL_PATH.test(hit[2]) && (hit[1] !== "cat" || hit[2].includes("cr-pending/"));
  });
};
type Registry = Map<string, Map<string, string>>;
function exitCodes(): Registry | null {
  try {
    const reg: Registry = new Map();
    for (const [path, v] of Object.entries(JSON.parse(readFileSync(EXIT_CODES, "utf8")).scripts as Record<string, { codes: Record<string, { class: string }> }>))
      reg.set(basename(path), new Map(Object.entries(v.codes).map(([rc, c]) => [rc, c.class])));
    return reg;
  } catch { return null; }
}
const byDesign = (reg: Registry, cmd: string, text: string): { script: string; rc: string; cls: string } | null => {
  const rc = /^Exit code (\d+)\b/.exec(text)?.[1];
  if (!rc) return null;
  const segs = cmd.split(/[;&|\n]+/).filter((s) => s.trim() !== "");
  const hits = segs.map((seg) => [...new Set([...seg.matchAll(SCRIPT_NAME)].map((h) => h[1]))]
    .flatMap((s) => { const c = reg.get(s)?.get(rc); return c ? [{ script: s, rc, cls: c }] : []; }));
  const all = hits.flat();
  return hits.length > 0 && hits.every((h) => h.length > 0) && all.every((h) => h.cls === all[0].cls && (h.cls === "result" || h.cls === "retry")) ? all[0] : null;
};
const CONTEXT_GUARD = /\b(?:leg|worker) context (?:checkpoint|hand-off) \(mode |\brefusing auto-compaction: no CHECKPOINT/;

type Agent = { id: string; role: string; kind: string | null; model: string | null };
type Row = {
  session: string; agent: Agent; class: string; failure: string; count: number;
  identical_retry: number | null; recovered: boolean | null;
  first_ts: number | null; last_ts: number | null; tool_call_ids: string[]; final_red?: boolean; refusal_line?: string | null;
  stopped?: boolean;
};
const allIds = new WeakMap<Row, string[]>();
type Denial = { tool_call_id: string; recovered: boolean; identical: number; got_past: boolean };
type LedgerRow = { ts: number; tag: string; tool: string; used: boolean };

function usage(msg: string): never {
  console.error(`worker-digest: ${msg}`);
  process.exit(2);
}

function args(argv: string[]) {
  const o: { transcript?: string; session?: string; ledger: string; maxBytes: number; profile: string } = {
    ledger: join(homedir(), ".himmel/state/classifier-denials.jsonl"), maxBytes: MAX_BYTES, profile: "unknown",
  };
  for (let i = 0; i < argv.length; i++) {
    const v = argv[i + 1];
    if (v === undefined) usage(`${argv[i]} needs a value`);
    if (argv[i] === "--transcript") o.transcript = v;
    else if (argv[i] === "--session") o.session = v;
    else if (argv[i] === "--denials-ledger") o.ledger = v;
    else if (argv[i] === "--max-bytes" && /^\d+$/.test(v)) o.maxBytes = Number(v);
    else if (argv[i] === "--profile" && PROFILE.test(v)) o.profile = v;
    else usage(`unknown argument ${argv[i]}`);
    i++;
  }
  if (!o.transcript && !o.session) usage("--transcript or --session is required");
  return o;
}

const lines = (path: string) => { try { return readFileSync(path, "utf8").split("\n"); } catch { return []; } };

function hookNames(): Set<string> | null {
  try { return new Set([...readdirSync(join(REPO, "scripts/hooks")), ...runner.REMOVED_CHECKS].filter((n) => n.endsWith(".sh")).map((n) => n.slice(0, -3))); }
  catch { return null; }
}

function trackedNames(): { tests: Set<string>; scripts: Set<string>; agents: Set<string> } | null {
  try {
    const r = spawnSync(["git", "-C", REPO, "ls-files", "-z"]);
    if (!r.success) return null;
    const paths = r.stdout.toString().split("\0");
    const names = paths.map((p) => basename(p));
    return {
      tests: new Set(names.filter((n) => /^test-[\w.-]+\.sh$|\.test\.ts$/.test(n))),
      scripts: new Set(names.filter((n) => /^[\w.+-]+\.sh$/.test(n))),
      agents: new Set(paths.map((p) => /^\.claude\/agents\/([\w.-]+)\.md$/.exec(p)?.[1]).filter((n): n is string => !!n)),
    };
  } catch { return null; }
}

function trajectory(journal: string): Record<string, unknown> | null {
  try {
    const r = spawnSync(["python3", TRAJECTORY, "score", journal, "--denials"]);
    return r.success ? JSON.parse(r.stdout.toString()) : null;
  } catch { return null; }
}

function ledgerRows(path: string, session: string): LedgerRow[] {
  const out: LedgerRow[] = [];
  for (const l of lines(path)) {
    let r: Record<string, unknown>;
    try { r = JSON.parse(l); } catch { continue; }
    const ts = Date.parse(String(r?.ts ?? ""));
    if (r?.session_id === session && Number.isFinite(ts)) out.push({ ts, tag: String(r.reason_tag ?? ""), tool: String(r.tool ?? ""), used: false });
  }
  return out;
}

const agentOf = (a: AgentInfo | undefined): Agent => ({
  id: a?.id ?? "main",
  role: a?.role ?? "agent",
  kind: a?.kind === undefined ? null : KINDS.has(a.kind) ? a.kind : "other",
  model: a?.model && MODEL.test(a.model) ? a.model : null,
});

const EDIT_TOOLS = new Set(["Edit", "Write", "NotebookEdit"]);
const GIT_COMMIT = /(?:^|[;&|(\n])\s*(?:(?:if|then|do|else|elif|while|until|sudo|env|command)\s+(?:-\S+\s+)*|\w+=\S*\s+)*git\s+(?:-\S+\s+(?:\S+\s+)?)*commit(?![\w-])/;
const isSearch = (n: string) => n === "Grep" || n === "Glob" || n === "WebSearch" || n === "WebFetch" || n.startsWith("mcp__qmd__");
const BASH_READ = /^(?:cat|head|tail|sed|less|bat)\b/;
const BASH_SEARCH = /^(?:grep|egrep|rg|ugrep|find|ls|tree)\b|^git\s+(?:grep|ls-files)\b|^bash\s+scripts\/graphify\/(?:leg|worker)-graph\.sh\b/;
function classifyExplorationCall(c: any, calls: Set<string>): "edit" | "commit" | "read" | "search" | null {
  if (c?.type !== "tool_use" || typeof c.name !== "string") return null;
  const cmd = typeof c.input?.command === "string" ? c.input.command : "";
  if (EDIT_TOOLS.has(c.name)) return "edit";
  if (c.name === "Bash" && GIT_COMMIT.test(cmd)) return "commit";
  if (calls.has(c.id)) return null;
  calls.add(c.id);
  const bash = c.name === "Bash" ? cmd.trim() : "";
  if (c.name === "Read" || BASH_READ.test(bash)) return "read";
  if (isSearch(c.name) || BASH_SEARCH.test(bash)) return "search";
  return null;
}

function exploration(lines: string[]) {
  const w = (u: Record<string, unknown>, model: unknown) => ["input_tokens", "cache_creation_input_tokens", "output_tokens"]
    .reduce((s, k) => s + (typeof u[k] === "number" ? u[k] as number : 0), 0)
    + cacheReadWeight(model) * (typeof u.cache_read_input_tokens === "number" ? u.cache_read_input_tokens : 0);
  const main = new Map<string, number>(), sub = new Map<string, number>(), calls = new Set<string>();
  let cut: string | null = null, cutId = "", reads = 0, searches = 0;
  for (const l of lines) {
    let r: any;
    try { r = JSON.parse(l); } catch { continue; }
    if (r?.type !== "assistant" || !r.message || typeof r.message !== "object") continue;
    const side = r.isSidechain === true, id = String(r.message.id ?? r.uuid ?? "");
    if (cut !== null && (side || id !== cutId)) continue;
    const u = r.message.usage;
    if (u && typeof u === "object") (side ? sub : main).set(id, w(u, r.message.model));
    if (side || cut !== null || !Array.isArray(r.message.content)) continue;
    for (const c of r.message.content) {
      const kind = classifyExplorationCall(c, calls);
      if (kind === "read") reads++;
      else if (kind === "search") searches++;
      else if (kind) { cut = kind; cutId = id; break; }
    }
  }
  const sum = (m: Map<string, number>) => Math.round([...m.values()].reduce((s, n) => s + n, 0));
  return { tokens: sum(main), sub_tokens: sum(sub), reads, searches, cut: cut ?? "none" };
}

function inconclusive(session: string, reason: string) {
  return { digest_v: DIGEST_SCHEMA, mapper_v: MAPPER_SCHEMA, trajectory_v: null, session, status: "inconclusive",
    reason, model: null, metrics: {}, agents: [], failures: [], stats: {} };
}

type ToolHealthRow = {
  agent: Agent; lane: string; profile: string; day: string | null; tool: string; calls: number; failures: number; errors: number; denials: number;
  outcomes: Record<ToolOutcome, number>; denied_calls: [string, string, number | null][]; denied_calls_captured: number; denied_calls_omitted: number;
  classes: Record<string, number>; bash_calls?: ([string, string, string | null] | [string, string, string | null, number])[];
  timing?: { single: number[]; batched: number[]; missing: number; capped?: true };
};

async function loadJournal(o: ReturnType<typeof args>) {
  let journal = o.transcript && resolve(o.transcript);
  if (!journal) {
    const r = await resolveJournal(homedir(), o.session!);
    if (!("path" in r)) return { inconclusive: inconclusive(o.session!, `journal ${r.status}`) };
    journal = r.path;
  }
  const session = basename(journal, ".jsonl");
  if (o.session && o.session !== session) usage("--session does not name the --transcript");
  let size: number;
  try { size = statSync(journal).size; } catch { return { inconclusive: inconclusive(session, "no-journal") }; }
  const { paths, capped } = await sessionFiles(journal);
  for (const p of paths.slice(1)) { try { size += statSync(p).size; } catch {} }
  if (size > o.maxBytes) return { inconclusive: inconclusive(session, "too-big") };
  return { journal, session, paths, capped };
}

function collectForkedCalls(mergedLines: string[], session: string): Set<string> {
  const forkedCalls = new Set<string>();
  for (const l of mergedLines) {
    if (!l.includes('"forkedFrom"')) continue;
    let r: any;
    try { r = JSON.parse(l); } catch { continue; }
    if (r?.type !== "assistant" || typeof r.forkedFrom?.sessionId !== "string" || !r.forkedFrom.sessionId || r.forkedFrom.sessionId === session || !Array.isArray(r.message?.content)) continue;
    for (const b of r.message.content) if (b?.type === "tool_use" && typeof b.id === "string") forkedCalls.add(b.id);
  }
  return forkedCalls;
}

function loadLookups(journal: string, ledgerPath: string, session: string) {
  const trajOut = trajectory(journal);
  const traj = trajOut ?? {};
  const denials = new Map<string, Denial>(((traj.denials as Denial[]) ?? []).map((d) => [d.tool_call_id, d]));
  const hookList = hookNames();
  const names = trackedNames();
  const lookupsFailed = [...(hookList ? [] : ["hooks"]), ...(names ? [] : ["tracked-tests"])];
  const hooks = hookList ?? new Set<string>();
  let chain: ReturnType<typeof readChainLogs> | null = null;
  const chainDeny = new Map<string, string>();
  try {
    chain = readChainLogs(process.env, REPO);
    for (const ev of rollupChain(chain, { eventCap: Infinity }).events ?? []) if (ev.outcome === "deny" && !chainDeny.has(ev.call_id)) chainDeny.set(ev.call_id, ev.member);
  } catch {}
  const tests = names?.tests ?? new Set<string>();
  const scripts = names?.scripts ?? new Set<string>();
  const agentNames = names?.agents ?? new Set<string>();
  const ledger = ledgerRows(ledgerPath, session);
  const registry = exitCodes();
  if (!registry) lookupsFailed.push("exit-codes");
  return { trajOut, traj, denials, lookupsFailed, hooks, chain, chainDeny, tests, scripts, agentNames, ledger, registry };
}

function joinDenialsAndRefusals(rows: Map<string, Row>, denials: Map<string, Denial>, chain: ReturnType<typeof readChainLogs> | null) {
  for (const r of rows.values()) {
    if (r.failure !== "denied" || r.agent.id !== "main") continue;
    const ds = (allIds.get(r) ?? []).map((id) => denials.get(id)).filter((d): d is Denial => !!d);
    if (ds.length === 0) continue;
    r.identical_retry = ds.reduce((n, d) => n + d.identical, 0);
    r.recovered = ds.every((d) => d.recovered);
    r.stopped = ds.some((d) => !d.got_past);
  }
  let refusalOf: (id: string, member: string) => string | null = () => null;
  try { if (chain) refusalOf = denyLinesByCall(chain); } catch {}
  for (const r of rows.values()) {
    if (r.failure !== "denied") continue;
    r.refusal_line = null;
    const member = r.class === "denied/other" || r.class === "denied/permission-prompt" || r.class.startsWith("denied/classifier:") ? null : memberOfGuardClass(r.class);
    if (!member) continue;
    for (const id of allIds.get(r) ?? []) { const line = refusalOf(id, member); if (line) { r.refusal_line = line; break; } }
  }
}

function buildFailures(session: string, mainAgent: Agent, rows: Map<string, Row>, traj: Record<string, unknown>): Row[] {
  const failures = [...rows.values()];
  const trajRow = (cls: string, count: number) => failures.push({ session, agent: mainAgent, class: cls, failure: "traj", count,
    identical_retry: null, recovered: null, first_ts: null, last_ts: null, tool_call_ids: [] });
  if (traj.red_before_green === false) trajRow("traj/red-before-green", 1);
  if (traj.verify_before_claim === false) trajRow("traj/claim-unverified", 1);
  const idr = typeof traj.identical_denied_retries === "number" ? traj.identical_denied_retries : 0;
  if (idr >= 1) trajRow("traj/identical-retry", idr);
  return failures;
}

const runErrorClass = (code: string | undefined) => `run_error/${code && RUN_ERRORS.has(code) ? code : "other"}`;
const digestStatus = (malformed: number, capped: boolean, skipped: number, trajOut: unknown, lookupsFailed: string[]) =>
  malformed > 0 || capped || skipped > 0 || trajOut === null || lookupsFailed.length > 0 ? "partial" : "ok";

async function main() {
  const o = args(process.argv.slice(2));
  const loaded = await loadJournal(o);
  if ("inconclusive" in loaded) return loaded.inconclusive;
  const { journal, session, paths, capped } = loaded;

  const mapper = createJournalMapper({ threadId: session });
  const events: AguiEvent[] = [];
  const merged = await mergeJournalFiles(paths);
  const forkedCalls = collectForkedCalls(merged.lines, session);
  for (const l of merged.lines) events.push(...mapper.pushLine(l));
  events.push(...mapper.flush());

  const { trajOut, traj, denials, lookupsFailed, hooks, chain, chainDeny, tests, scripts, agentNames, ledger, registry } = loadLookups(journal, o.ledger, session);
  const designed = new Map<string, { script: string; rc: string; class: string; count: number }>();

  const agents = new Map<string, Agent>();
  const callAgent = new Map<string, Agent>();
  const callName = new Map<string, string>();
  const callArgs = new Map<string, string>();
  const rows = new Map<string, Row>();
  const suiteLast = new Map<string, { row: Row; red: boolean }>();
  const mapperDenied = new Set<string>();
  const m = { tool_calls: 0, subagents: 0, turns: 0, fail_denied: 0, fail_suite: 0, fail_blocked: 0, fail_error: 0,
    run_errors: 0, interrupts: 0, ok_no_match: 0, ok_noop_stop: 0, ok_result: 0, ok_retry: 0 };
  let mainModel: string | null = null;
  const callsByTool: Record<string, number> = Object.create(null);
  const failuresByTool: Record<string, number> = Object.create(null);
  const callDay = new Map<string, string | null>();
  const callStart = new Map<string, number>(), callEnd = new Map<string, number>(), callApi = new Map<string, string>();
  const health = new Map<string, ToolHealthRow>();
  const toolRow = (agent: Agent, tool: string, day: string | null) => {
    const key = `${agent.id}\0${day}\0${tool}`;
    let r = health.get(key);
    if (!r) { r = { agent, lane, profile: o.profile, day, tool, calls: 0, failures: 0, errors: 0, denials: 0, outcomes: zeroOutcomes(), denied_calls: [], denied_calls_captured: 0, denied_calls_omitted: 0, classes: Object.create(null) }; health.set(key, r); }
    return r;
  };

  const seen = (a: Agent) => {
    const prev = agents.get(a.id);
    agents.set(a.id, { ...a, kind: a.kind ?? prev?.kind ?? null, model: a.model ?? prev?.model ?? null });
    if (a.id === "main" && a.model) mainModel = a.model;
    return agents.get(a.id)!;
  };
  const recordDeniedCall = (h: ToolHealthRow, id: string, cls: string, ts: number | undefined) => {
    h.denials++;
    const ids = (deniedSeen.get(h) ?? new Set<string>()); deniedSeen.set(h, ids);
    if (ids.has(id)) return;
    ids.add(id);
    const tuple: [string, string, number | null] = [id, cls, ts ?? null], bytes = (deniedBytes.get(h) ?? 2) + JSON.stringify(tuple).length + 1;
    if (h.denied_calls.length < MAX_DENIED_CALLS && bytes <= MAX_DENIED_BYTES) { h.denied_calls.push(tuple); h.denied_calls_captured++; deniedBytes.set(h, bytes); }
    else h.denied_calls_omitted++;
  };
  const recordCallFailure = (agent: Agent, id: string, cls: string, failure: string, ts: number | undefined) => {
    const tool = callKey(id);
    if (tool === "Bash" && !callCause.has(id)) callCause.set(id, bashCause(cls));
    failuresByTool[tool] = (failuresByTool[tool] ?? 0) + 1;
    const h = toolRow(agent, tool, callDay.get(id) ?? null);
    h.failures++;
    h.classes[cls] = (h.classes[cls] ?? 0) + 1;
    if (failure === "error" || failure === "suite") h.errors++;
    if (failure === "denied") recordDeniedCall(h, id, cls, ts);
    if (failure === "error" || failure === "suite") callOutcome.set(id, "error");
    else if (failure === "denied") callOutcome.set(id, "denied");
    else if (failure === "blocked") callOutcome.set(id, callOutcome.get(id) === "error" ? "error" : "ok_blocked");
  };
  const add = (agent: Agent, cls: string, failure: string, id: string | undefined, ts: number | undefined): Row => {
    const key = `${agent.id}\0${cls}`;
    let r = rows.get(key);
    if (!r) {
      r = { session, agent, class: cls, failure, count: 0, identical_retry: null, recovered: null,
        first_ts: ts ?? null, last_ts: ts ?? null, tool_call_ids: [] };
      rows.set(key, r);
    }
    r.agent = agents.get(agent.id) ?? agent;
    r.count++;
    if (id && callName.has(id)) recordCallFailure(agent, id, cls, failure, ts);
    if (ts !== undefined) { r.first_ts ??= ts; r.last_ts = ts; }
    if (id && r.tool_call_ids.length < MAX_IDS) r.tool_call_ids.push(id);
    if (id) { const all = allIds.get(r) ?? []; all.push(id); allIds.set(r, all); }
    return r;
  };
  const argsOf = (id: string): Record<string, unknown> => {
    try { const v = JSON.parse(callArgs.get(id) ?? ""); return v && typeof v === "object" ? v : {}; } catch { return {}; }
  };
  const command = (id: string): string => { const v = argsOf(id).command; return typeof v === "string" ? v : ""; };
  const callKey = (id: string): string => {
    const name = callName.get(id) ?? "";
    if (name === "Skill") { const s = splitName(argsOf(id).skill); return s ? `Skill:${s}` : "Skill"; }
    if (name === "Agent" || name === "Task") {
      const s = splitName(argsOf(id).subagent_type ?? "general-purpose");
      return s && (KINDS.has(s) || agentNames.has(s)) ? `Agent:${s}` : "Agent";
    }
    return toolKey(name);
  };
  const callCause = new Map<string, string>();
  const deniedSeen = new WeakMap<object, Set<string>>(), deniedBytes = new WeakMap<object, number>();
  const callOutcome = new Map<string, ToolOutcome>(), settled = new Set<string>();
  const editInput: EditInput = { not_found: 0, ambiguous: 0, unchanged: 0, stale: 0, not_read: 0 };
  let separatorErrors = 0;
  const callExit = new Map<string, number>();
  const keepExit = (id: string, text: string) => {
    const rc = /^Exit code (\d{1,3})\b/.exec(text);
    if (rc) callExit.set(id, Number(rc[1]));
  };
  const suiteSub = (cmd: string): string => {
    for (const hit of cmd.matchAll(TEST_NAME)) if (tests.has(basename(hit[1]))) return basename(hit[1]);
    return "other";
  };
  const suiteKey = (agent: Agent, cmd: string): string => {
    const hit = cmd.matchAll(TEST_NAME).next().value;
    return `${agent.id}\0${hit ? basename(hit[1]) : cmd}`;
  };
  const bashErrorSub = (cmd: string, text: string): string | null => {
    const stages = lastStages(cmd);
    if (NO_MATCH.test(text) && GREP_CMD.test(stages.join(" ")) && PASS_THROUGH.test(stages[stages.length - 1])) return null;
    for (const e of BASH_ERRORS) {
      if (!e.out.test(text) || (e.cmd && !e.cmd.test(cmd))) continue;
      if (e.sub === "no-such-file" && expectedAbsent(stages, text)) return ":expected-absent";
      if (e.sub !== "usage") return `:${e.sub}`;
      const named = [...new Set([...cmd.matchAll(SCRIPT_NAME)].map((h) => h[1]).filter((s) => scripts.has(s)))];
      const hit = named.length === 1 ? named : named.filter((s) => text.includes(s));
      if (hit.length === 1) return `:usage:${hit[0].replace(/\.sh$/, "")}`;
    }
    return "";
  };
  const deniedSub = (text: string, ts: number | undefined, tool: string, member?: string): string => {
    if (CLASSIFIER.test(text)) {
      let cat: string | undefined;
      if (ts !== undefined) {
        const row = ledger.filter((r) => !r.used && r.tool === tool && Math.abs(r.ts - ts) <= LEDGER_SLACK_MS)
          .sort((a, b) => Math.abs(a.ts - ts) - Math.abs(b.ts - ts))[0];
        if (row) { row.used = true; if (CLASSIFIER_CATEGORIES.has(slug(row.tag))) cat = slug(row.tag); }
      }
      if (!cat) { const b = BRACKET.exec(text)?.[1]; if (b && CLASSIFIER_CATEGORIES.has(slug(b))) cat = slug(b); }
      return `classifier:${cat ?? "other"}`;
    }
    if (CONTEXT_GUARD.test(text.slice(0, 2000))) return "guard-leg-context-handoff";
    const pre = HOOK_PREFIX.exec(text);
    const opened = (s: string): string | null => {
      const hit = OPENINGS.find(([re]) => re.test(s));
      if (hit) return hit[1];
      const denied = DENY_OPENING.exec(s)?.[1];
      return denied && hooks.has(denied) ? denied : null;
    };
    if (!pre && member) { const name = member.replace(/\.sh$/, ""); return hooks.has(name) ? name : "other"; }
    if (!pre) return opened(text) ?? "permission-prompt";
    let rest = text.slice(pre[0].length);
    if (rest.startsWith("[")) { const i = rest.indexOf("]: "); rest = i >= 0 ? rest.slice(i + 3) : ""; }
    const name = /^[^\w]*(?:BLOCKED:\s*)?([a-z0-9][a-z0-9-]*):/.exec(rest)?.[1];
    return opened(rest) ?? (name && hooks.has(name) ? name : "other");
  };

  const handleRunFinished = (e: Extract<AguiEvent, { type: "RUN_FINISHED" }>) => {
    const cut = e.outcome?.type === "cancelled";
    if (cut) m.interrupts++;
    for (const [id, a] of callAgent) {
      if (callEnd.has(id) || settled.has(id) || a.id !== "main") continue;
      settled.add(id);
      if (cut && callOutcome.get(id) === "unknown") callOutcome.set(id, "interrupted");
    }
  };
  const handleTextStart = (e: Extract<AguiEvent, { type: "TEXT_MESSAGE_START" }>) => {
    const a = seen(agentOf(e.agent));
    if (e.failure === "blocked") { m.fail_blocked++; add(a, "blocked/-", "blocked", undefined, e.timestamp); }
    else if (e.failure === "error") { m.run_errors++; add(a, "run_error/other", "run_error", undefined, e.timestamp); }
  };
  const handleToolStart = (e: Extract<AguiEvent, { type: "TOOL_CALL_START" }>) => {
    m.tool_calls++;
    const a = seen(agentOf(e.agent));
    callAgent.set(e.toolCallId, a);
    callName.set(e.toolCallId, e.toolCallName);
    if (!callOutcome.has(e.toolCallId)) callOutcome.set(e.toolCallId, "unknown");
    const day = typeof e.timestamp === "number" && Number.isFinite(e.timestamp) ? new Date(e.timestamp).toISOString().slice(0, 10) : null;
    callDay.set(e.toolCallId, day);
    if (typeof e.timestamp === "number" && Number.isFinite(e.timestamp)) callStart.set(e.toolCallId, e.timestamp);
    if (typeof e.apiMessageId === "string") callApi.set(e.toolCallId, e.apiMessageId);
  };
  const handleToolError = (e: Extract<AguiEvent, { type: "TOOL_CALL_RESULT" }>, a: Agent, cmd: string) => {
    const tool = callName.get(e.toolCallId) ?? "";
    if (tool === "TaskStop" && STOP_NOOP.test(e.content.slice(0, 500))) { m.ok_noop_stop++; callOutcome.set(e.toolCallId, "ok"); return; }
    const sub = tool === "Bash" ? bashErrorSub(cmd, e.content) : "";
    if (sub === null) { m.ok_no_match++; callOutcome.set(e.toolCallId, "ok"); return; }
    if (MISSING_TOOL.test(e.content.slice(0, 300))) {
      callOutcome.set(e.toolCallId, "unknown");
      const key = callKey(e.toolCallId), cls = `unavailable/${key}`, h = toolRow(a, key, callDay.get(e.toolCallId) ?? null);
      h.classes[cls] = (h.classes[cls] ?? 0) + 1;
      return;
    }
    if (tool === "Edit") { const hit = EDIT_INPUT.find(([, re]) => re.test(e.content.slice(0, 500))); if (hit) editInput[hit[0]]++; }
    if (tool === "Bash" && SEPARATOR_ERROR.test(e.content.slice(0, 2000))) separatorErrors++;
    m.fail_error++;
    if (tool === "Bash") keepExit(e.toolCallId, e.content);
    add(a, `error/${tool.startsWith("mcp__") ? "mcp" : errorTool(tool)}${sub}`, "error", e.toolCallId, e.timestamp);
  };
  const handleToolResult = (e: Extract<AguiEvent, { type: "TOOL_CALL_RESULT" }>) => {
    if (typeof e.timestamp === "number" && Number.isFinite(e.timestamp) && !callEnd.has(e.toolCallId)) callEnd.set(e.toolCallId, e.timestamp);
    if (e.subagent) seen(agentOf(e.subagent));
    const a = callAgent.get(e.toolCallId) ?? seen(agentOf(undefined));
    const cmd = command(e.toolCallId);
    const member = chainDeny.get(e.toolCallId);
    const failure = e.failure === "error" && (member || HOOK_ANY.test(e.content.slice(0, 2000))) ? "denied" : e.failure;
    callOutcome.set(e.toolCallId, e.outcome ?? (e.isError ? (failure === "denied" ? "denied" : "error") : failure === "blocked" ? "ok_blocked" : "ok"));
    if (!failure) {
      if (SUITE.test(cmd)) { const s = suiteLast.get(suiteKey(a, cmd)); if (s) s.red = false; }
      return;
    }
    const by = (failure === "suite" || failure === "error") && callName.get(e.toolCallId) === "Bash" && registry
      ? byDesign(registry, cmd, e.content) : null;
    if (by) {
      callOutcome.set(e.toolCallId, "ok");
      if (by.cls === "result") m.ok_result++; else m.ok_retry++;
      const d = designed.get(`${by.script}\0${by.rc}`) ?? { script: by.script, rc: by.rc, class: by.cls, count: 0 };
      d.count++;
      designed.set(`${by.script}\0${by.rc}`, d);
      return;
    }
    if (failure === "denied") {
      m.fail_denied++;
      if (a.id === "main") mapperDenied.add(e.toolCallId);
      add(a, `denied/${deniedSub(e.content, e.timestamp, callName.get(e.toolCallId) ?? "", member)}`, "denied", e.toolCallId, e.timestamp);
    } else if (failure === "suite") {
      m.fail_suite++;
      keepExit(e.toolCallId, e.content);
      const sub = suiteSub(cmd);
      suiteLast.set(suiteKey(a, cmd), { row: add(a, `suite/${sub}`, "suite", e.toolCallId, e.timestamp), red: true });
    } else if (failure === "blocked") {
      m.fail_blocked++;
      add(a, "blocked/-", "blocked", e.toolCallId, e.timestamp);
    } else {
      handleToolError(e, a, cmd);
    }
  };

  for (const e of events) {
    if ("toolCallId" in e && forkedCalls.has(e.toolCallId)) continue;
    switch (e.type) {
      case "RUN_STARTED": m.turns++; break;
      case "RUN_FINISHED": handleRunFinished(e); break;
      case "RUN_ERROR": m.run_errors++; add(seen(agentOf(undefined)), runErrorClass(e.code), "run_error", undefined, e.timestamp); break;
      case "TEXT_MESSAGE_START": handleTextStart(e); break;
      case "TOOL_CALL_START": handleToolStart(e); break;
      case "TOOL_CALL_ARGS": callArgs.set(e.toolCallId, (callArgs.get(e.toolCallId) ?? "") + e.delta); break;
      case "TOOL_CALL_RESULT": handleToolResult(e); break;
    }
  }
  const apiCalls = new Map<string, number>();
  const sessionOutcomes = zeroOutcomes();
  const judgeCalls = { marked: 0, unmarked: 0 };
  const recordCallTiming = (h: ToolHealthRow, id: string) => {
    const t = (h.timing ??= { single: [], batched: [], missing: 0 });
    const start = callStart.get(id), end = callEnd.get(id), api = callApi.get(id);
    if (start === undefined || end === undefined || end < start || api === undefined) t.missing++;
    else {
      const list = apiCalls.get(api)! > 1 ? t.batched : t.single;
      if (list.length < MAX_TIMED) list.push(Math.round(end - start)); else t.capped = true;
    }
  };
  const tallyIssuedCalls = () => {
    for (const api of callApi.values()) apiCalls.set(api, (apiCalls.get(api) ?? 0) + 1);
    for (const [id, agent] of callAgent) {
      const tool = callKey(id);
      callsByTool[tool] = (callsByTool[tool] ?? 0) + 1;
      const h = toolRow(agent, tool, callDay.get(id) ?? null);
      h.calls++;
      const outcome = callOutcome.get(id) ?? "unknown";
      h.outcomes[outcome]++;
      sessionOutcomes[outcome]++;
      const name = callName.get(id);
      if (name === "Agent" || name === "Task") {
        const type = argsOf(id).subagent_type, prompt = argsOf(id).prompt;
        if (typeof type === "string" && JUDGE_TYPE.test(type)) judgeCalls[typeof prompt === "string" && JUDGE_BRIEF.test(prompt) ? "marked" : "unmarked"]++;
      }
      recordCallTiming(h, id);
      if (tool !== "Bash") continue;
      const bc = (h.bash_calls ??= []);
      const rc = callExit.get(id);
      if (bc.length < MAX_BASH_CALLS) bc.push(rc === undefined ? [id, commandHead(command(id)), callCause.get(id) ?? null] : [id, commandHead(command(id)), callCause.get(id) ?? null, rc]);
    }
  };
  tallyIssuedCalls();
  m.subagents = [...agents.keys()].filter((id) => id !== "main").length;
  for (const { row } of suiteLast.values()) row.final_red = false;
  for (const { row, red } of suiteLast.values()) if (red) row.final_red = true;

  joinDenialsAndRefusals(rows, denials, chain);
  const main = agents.get("main") ?? seen(agentOf(undefined));
  const bool = (v: unknown) => (v === true ? 1 : v === false ? 0 : null);
  const failures = buildFailures(session, main, rows, traj);

  const divergence = [
    ...[...mapperDenied].filter((id) => !denials.has(id)).map((id) => ({ tool_call_id: id, only: "mapper" })),
    ...[...denials.keys()].filter((id) => !forkedCalls.has(id) && !mapperDenied.has(id)).map((id) => ({ tool_call_id: id, only: "trajectory" })),
  ];
  const stats = { ...mapper.stats, files: paths.length, files_skipped: merged.skipped, subagent_cap_hit: capped,
    trajectory_failed: trajOut === null, lookups_failed: lookupsFailed, denial_divergence: divergence };
  return {
    digest_v: DIGEST_SCHEMA, mapper_v: MAPPER_SCHEMA, trajectory_v: traj.trajectory_v ?? null, session,
    status: digestStatus(mapper.stats.malformed, capped, merged.skipped, trajOut, lookupsFailed),
    model: mainModel, lane, profile: o.profile,
    started_ts: events.find((e) => typeof e.timestamp === "number")?.timestamp ?? null,
    tool_health: [...health.values()].map((r) => ({ ...r, agent: agents.get(r.agent.id) ?? r.agent })),
    metrics: { ...m, outcomes: sessionOutcomes, edit_input: editInput, separator_errors: separatorErrors, judge_calls: judgeCalls, tool_calls_by_tool: callsByTool, tool_failures_by_tool: failuresByTool, red_before_green: bool(traj.red_before_green), denial_recovery: traj.denial_recovery ?? null,
      identical_denied_retries: traj.identical_denied_retries ?? null, verify_before_claim: bool(traj.verify_before_claim) },
    agents: [...agents.values()], failures, by_design: [...designed.values()], stats,
    exploration: exploration(merged.lines),
  };
}

console.log(JSON.stringify(await main()));
