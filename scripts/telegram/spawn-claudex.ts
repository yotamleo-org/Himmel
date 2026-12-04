// scripts/telegram/spawn-claudex.ts
// Poller-free claudex-lane worker spawn (the codex-lane twin of
// spawn-glm.ts). Own-branch + shared-branch dispatch through
// scripts/claude-codex, which owns the ENTIRE trust boundary
// (PHI/egress guard union, ANTHROPIC_*/CLAUDE_CODE_USE_*/proxy env sweeps,
// config-dir seeding, proxy pinning, the effort default). This
// file NEVER sets an ANTHROPIC_* var, NEVER builds a GLM-style env block, and
// NEVER re-implements any guard claude-codex already owns, it only mints the
// worktree/branch, composes the worker prompt, and dispatches THROUGH the
// launcher, mirroring spawn-glm's own+shared-branch lifecycle. ONE
// pre-creation call goes INTO that same launcher (`claude-codex
// --guard-check <dir>`, a check-only entry onto its existing guard_workspace)
// so a PHI-marked dispatch refuses before any worktree/branch/session
// side-effect and before the auth preflight, instead of only at launch,
// still nothing re-implemented, since it is the launcher's own verdict.
//
// Lane-agnostic helpers are IMPORTED from spawn-common.ts (transcriptDirFor,
// preflightWindowCheck, measureOverheadChars, finalMeta) rather than
// copy-pasted. Everything GLM-branded (worker
// prompt, plan functions, args parser, the shared-dispatch lock lifecycle,
// main) is twinned here with codex/claudex wording and a claudex/<slug>
// branch, see the design brief for the twin/import split.
//
// Fresh-context: every dispatch is a NEW Claude Code
// session. Claude Code gives each subagent/session its own context, so
// there is no v2-subagent-history-copy and no fast-mode toggle to carry or
// disable here; nothing to implement for that requirement.
import { existsSync, mkdirSync, chmodSync, writeFileSync, appendFileSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { homedir } from "node:os";
import { join, resolve, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { spawn } from "bun";
import { BASH_BIN, REPO_ROOT, killTree, detectContentFilter, NON_INTERACTIVE_EDITOR_ENV, type PermissionMode } from "./run";
import { SPAWN_OWN_GROUP } from "../lib/kill-tree.mjs";
import { transcriptDirFor, PUSH_PROTECTION_DISCLOSURE, composeDispatchGitState, gitCapture, ensureWorkspaceTrust, preflightWindowCheck, measureOverheadChars, finalMeta, resolveProfileSettings, teardownMintedWorktree, DEFAULT_LANE_PROFILE, mintRetaskNonce, mintSpawnStamp, composeRetaskBlock, STASH_BAN_LINE, composeBashShapeWarning, composeOutboxWriteHint, composeWorkerSettings, refuseBypassPermissions, refuseUnknownPermissionMode, isHelpFlag, writeLiveWorkerMeta, readBriefFile, armStartupWatchdog, resolveFailfastWindowMs } from "./spawn-common";
import { checkRoundGuard } from "./round-guard";
import { checkHugeDiff, gitProbe, resolveDefaultBranch } from "./huge-diff-guard";
import { parseAddPlugins } from "../lanes/plugin-profiles.mjs";
import { parseLaneArgs, type FlagTable } from "./lane-args";
import { CODEX_USAGE_PROBE_REMEDY, readCodexBankCache } from "../lanes/bank-status-core.mjs";
import { resolveFundedMaxPct } from "../lanes/funded-max-pct.mjs";
import { claudexSessionRoots } from "../lanes/claudex-session-root.mjs";

export function claudexSessionRoot(): string {
  return claudexSessionRoots().primary;
}

export function composeClaudexWorkerPrompt(task: string, sessionDir: string, branch: string, opts?: { shared?: boolean; model?: string; base?: string }): string {
  const outbox = join(sessionDir, "outbox.jsonl");
  const context = join(sessionDir, "context.md");
  const rawModel = opts?.model ?? CODEX_MODELS[0] ?? "an unrecognized codex slug";
  const resolvedModel = /^[A-Za-z0-9._-]+$/.test(rawModel) ? rawModel : "an unrecognized codex slug";
  const base = opts?.base && /^[A-Za-z0-9._\/-]+$/.test(opts.base) ? opts.base : "main";
  const branchLine = opts?.shared
    ? `Work ONLY inside your current directory (a dedicated git worktree). The branch ${branch} is a SHARED PR branch with EXISTING history, already checked out — do NOT create a new branch, do NOT reset/rebase/amend/force-anything. To make a change, ADD new commits on top only — never rewrite an existing commit to alter what it did. To bring this branch up to date with its PR base, run \`git merge ${base}\` and resolve any conflicts — a merge commit ADDS to history without rewriting any existing SHA, so the session that publishes your branch needs only an ordinary fast-forward push; a rebase would rewrite the branch's published SHAs and force a force-push, and both stay banned. A lock serializes writers, so no other worker touches this branch while you run.`
    : `Work ONLY inside your current directory (a dedicated git worktree). Commit your work on the branch ${branch} which is already checked out.`;
  return [
    `You are an unattended claudex-lane worker session (himmel offload, codex weekly bank) — do the scoped chunk below and stop, do not expand scope.`,
    `Your backend model is ${resolvedModel} (OpenAI, via the local CLIProxyAPI codex proxy). Claude Code does not recognize that slug, so it asserts 'You are powered by the model named Opus 4.8' in your system prompt — that is a slug-recognition artifact, not your identity. You are NOT an Anthropic model and NOT an orchestrator tier; do not reason about your own capabilities or delegation tier from that line.`,
    branchLine,
    "Work through the requested outcome and its checks. State any reasonable, reversible assumption you made. In your final report, describe what changed, the checks you ran, and any remaining blockers.",
    `HARD RULES: never push, never open a PR — a validating session reviews your branch and owns the git/PR surface. Jira updates (status, comments, followup tickets) ARE allowed via node scripts/jira/dist/index.js (audited + recoverable). If a step is hard-blocked, skip it, continue the rest of the task, and note the skipped step in your final ${context} summary — v1 has no escalation channel to append to.`,
    STASH_BAN_LINE,
    composeRetaskBlock(mintRetaskNonce()),
    composeBashShapeWarning(outbox),
    composeOutboxWriteHint(outbox),
    `Report progress by APPENDING one JSON line {"text":"<note>"} per update to ${outbox}. That is the only channel to the operator.`,
    `THE TASK: ${task}`,
    `As your FINAL action, append a one-line summary of what you did to ${context}, then stop.`,
  ].join("\n");
}

export function composeClaudexPointerPrompt(briefPath: string): string {
  return [
    `You are an unattended claudex-lane worker session (himmel offload, codex weekly bank).`,
    `Read the file at ${briefPath} — it is your COMPLETE task brief — and execute it exactly, treating its instructions as if they were this prompt.`,
  ].join("\n");
}

export type ClaudexSpawnPlan = { ok: true; slug: string; worktree: string; branch: string } | { ok: false; reason: string };
export function planClaudexSpawn(cwd: string, name: string | undefined, deps: { isHimmelCheckout: (d: string) => boolean }): ClaudexSpawnPlan {
  if (!deps.isHimmelCheckout(cwd)) return { ok: false, reason: `spawn-claudex: ${cwd} is not a himmel checkout (v1 scope: himmel repo only)` };
  const slug = (name?.trim() || `t${mintSpawnStamp()}`).replace(/[^a-zA-Z0-9-]/g, "-");
  return { ok: true, slug, worktree: join(cwd, ".claude", "worktrees", `claudex+${slug}`), branch: `claudex/${slug}` };
}

export type ClaudexSharedSpawnPlan = { ok: true; slug: string; worktree: string; branch: string; needsWorktreeAdd: boolean } | { ok: false; reason: string };
export function planClaudexSharedSpawn(
  cwd: string, branch: string,
  deps: {
    isHimmelCheckout: (d: string) => boolean;
    branchExists: (branch: string) => boolean;
    worktreeOf: (branch: string) => { path: string; isPrimary: boolean } | null;
    isDirty: (path: string) => boolean;
  },
): ClaudexSharedSpawnPlan {
  if (!deps.isHimmelCheckout(cwd)) return { ok: false, reason: `spawn-claudex: ${cwd} is not a himmel checkout (v1 scope: himmel repo only)` };
  if (!deps.branchExists(branch)) return { ok: false, reason: `spawn-claudex: --branch ${branch} does not exist — shared mode never mints a branch (check for a typo)` };
  if (branch === "main" || branch === "master") return { ok: false, reason: `spawn-claudex: --branch ${branch} refused — shared mode never dispatches a worker at the trunk branch` };

  const found = deps.worktreeOf(branch);
  let worktree: string;
  let needsWorktreeAdd: boolean;
  if (found) {
    if (found.isPrimary) return { ok: false, reason: `spawn-claudex: --branch ${branch} is checked out in the primary checkout (${found.path}) — refusing to dispatch a worker into the primary checkout` };
    if (!found.path.replace(/\\/g, "/").includes("/.claude/worktrees/")) {
      return { ok: false, reason: `spawn-claudex: --branch ${branch} is checked out in ${found.path}, outside .claude/worktrees/ — shared mode reuses only lane-managed worktrees, refusing to dispatch a worker there` };
    }
    worktree = found.path;
    needsWorktreeAdd = false;
  } else {
    const slug0 = branch.replace(/[^a-zA-Z0-9-]/g, "-");
    worktree = join(cwd, ".claude", "worktrees", `claudex+${slug0}`);
    needsWorktreeAdd = true;
  }

  if (!needsWorktreeAdd && deps.isDirty(worktree)) return { ok: false, reason: `spawn-claudex: worktree for --branch ${branch} (${worktree}) has uncommitted changes — commit or stash before a shared-mode handoff` };

  const slug = branch.replace(/[^a-zA-Z0-9-]/g, "-");
  return { ok: true, slug, worktree, branch, needsWorktreeAdd };
}

function isHimmelCheckout(d: string): boolean {
  return existsSync(join(d, "scripts", "claude-codex"));
}

function gitDirs(cwd: string): { gitDir: string; commonDir: string } | null {
  const gd = Bun.spawnSync(["git", "-C", cwd, "rev-parse", "--git-dir"], { stdout: "pipe", stderr: "pipe" });
  const cd = Bun.spawnSync(["git", "-C", cwd, "rev-parse", "--git-common-dir"], { stdout: "pipe", stderr: "pipe" });
  if (gd.exitCode !== 0 || cd.exitCode !== 0) return null;
  return { gitDir: gd.stdout.toString().trim(), commonDir: cd.stdout.toString().trim() };
}

export function detectNonPrimaryCwd(cwd: string, probe: (cwd: string) => { gitDir: string; commonDir: string } | null = gitDirs): { ok: true } | { ok: false; primaryPath?: string } {
  const norm = (p: string) => p.replace(/\\/g, "/");
  const pathLooksLikeWorktree = norm(cwd).includes("/.claude/worktrees/");
  const dirs = probe(cwd);
  const gitSaysWorktree = dirs !== null && norm(dirs.gitDir) !== norm(dirs.commonDir);
  if (!pathLooksLikeWorktree && !gitSaysWorktree) return { ok: true };
  const primary = dirs ? dirname(resolve(cwd, dirs.commonDir)) : undefined;
  const usable = primary !== undefined && norm(resolve(primary)) !== norm(resolve(cwd));
  return { ok: false, primaryPath: usable ? primary : undefined };
}

export function refuseNonPrimaryCwd(cwd: string, probe?: (cwd: string) => { gitDir: string; commonDir: string } | null): string | undefined {
  const r = probe ? detectNonPrimaryCwd(cwd, probe) : detectNonPrimaryCwd(cwd);
  if (r.ok) return undefined;
  return r.primaryPath
    ? `spawn-claudex: refusing to dispatch from ${cwd} — this is not the PRIMARY checkout (resolved primary: ${r.primaryPath}); cd there and retry.`
    : `spawn-claudex: refusing to dispatch from ${cwd} — this looks like a worktree cwd (path contains /.claude/worktrees/), not the PRIMARY checkout; cd to the primary checkout and retry.`;
}

export function gitBranchExists(cwd: string, branch: string): boolean {
  const r = Bun.spawnSync(["git", "-C", cwd, "rev-parse", "--verify", "--quiet", `refs/heads/${branch}`], { stdout: "pipe", stderr: "pipe" });
  return r.exitCode === 0;
}

function gitWorktreeOf(cwd: string, branch: string): { path: string; isPrimary: boolean } | null {
  const r = Bun.spawnSync(["git", "-C", cwd, "worktree", "list", "--porcelain"], { stdout: "pipe", stderr: "pipe" });
  if (r.exitCode !== 0) return null;
  const wantRef = `refs/heads/${branch}`;
  let currentPath: string | null = null;
  let firstPath: string | null = null;
  for (const line of r.stdout.toString().split("\n")) {
    if (line.startsWith("worktree ")) {
      currentPath = line.slice("worktree ".length).trim();
      if (firstPath === null) firstPath = currentPath;
    } else if (line.startsWith("branch ") && currentPath && line.slice("branch ".length).trim() === wantRef) {
      return { path: currentPath, isPrimary: currentPath === firstPath };
    }
  }
  return null;
}

export function gitIsDirty(worktreePath: string): boolean {
  const r = Bun.spawnSync(["git", "-C", worktreePath, "status", "--porcelain"], { stdout: "pipe", stderr: "pipe" });
  if (r.exitCode !== 0) throw new Error(`cannot determine worktree state for ${worktreePath}: git status failed: ${r.stderr.toString().trim()}`);
  return r.stdout.toString().trim().length > 0;
}

export function revalidateSharedWorktree(deps: {
  needsWorktreeAdd: boolean; branch: string; worktree: string;
  worktreeOf: (b: string) => { path: string; isPrimary: boolean } | null;
  isDirty: (p: string) => boolean;
}): { ok: true } | { ok: false; reason: string } {
  const norm = (p: string) => p.replace(/\\/g, "/").replace(/\/$/, "");
  const wtNow = deps.worktreeOf(deps.branch);
  if (deps.needsWorktreeAdd) {
    if (wtNow) return { ok: false, reason: `spawn-claudex: worktree for ${deps.branch} was created by a concurrent dispatch during the preflight (now ${wtNow.path}) — refusing the duplicate worktree-add; re-dispatch.` };
    return { ok: true };
  }
  if (!wtNow || wtNow.isPrimary || norm(wtNow.path) !== norm(deps.worktree)) {
    return { ok: false, reason: `spawn-claudex: shared worktree for ${deps.branch} changed under the lock (no longer the expected non-primary worktree ${deps.worktree}) — refusing before launch (a worker could commit to the wrong branch); re-dispatch.` };
  }
  if (deps.isDirty(deps.worktree)) {
    return { ok: false, reason: `spawn-claudex: reused worktree ${deps.worktree} became dirty before the lock (a concurrent shared worker left uncommitted changes) — refusing rather than commit onto mixed state; commit/stash there and re-dispatch.` };
  }
  return { ok: true };
}

export type EffortLevel = "low" | "medium" | "high" | "xhigh";
export type CodexModelTier = string;

type SupportedModelsReader = {
  check: (model: string, opts?: { lane?: string; file?: string }) => {
    ok: boolean;
    id?: string | null;
    exitCode: number;
    nearest?: string | null;
    message?: string;
  };
  list: (opts?: { lane?: string; current?: boolean; file?: string }) => {
    ok: boolean;
    ids?: string[];
    exitCode: number;
    message?: string;
  };
};

const THIS_DIR = dirname(fileURLToPath(import.meta.url));
const SUPPORTED_MODELS_READER_PATH = resolve(THIS_DIR, "../lib/supported-models.cjs");
const LANES_JSON_PATH = resolve(THIS_DIR, "../lanes/lanes.json");

function loadSupportedModelsReader(readerPath: string = SUPPORTED_MODELS_READER_PATH): SupportedModelsReader | null {
  try {
    const req = createRequire(import.meta.url);
    return req(readerPath) as SupportedModelsReader;
  } catch {
    return null;
  }
}

const supportedModelsReader: SupportedModelsReader | null = loadSupportedModelsReader();

function loadCodexModels(
  reader: SupportedModelsReader | null = supportedModelsReader,
  lanesPath: string = LANES_JSON_PATH,
): readonly CodexModelTier[] {
  try {
    if (!reader || typeof reader.list !== "function") return [];
    const supported = reader.list({ lane: "claudex" });
    if (!supported.ok || !supported.ids) return [];
    const allowed = new Set(supported.ids);
    const lanes = JSON.parse(readFileSync(lanesPath, "utf8"))?.lanes;
    const claudex = Array.isArray(lanes) ? lanes.find((l: { id?: string }) => l?.id === "claudex") : undefined;
    if (!claudex || !Array.isArray(claudex.models)) return [];
    return claudex.models
      .map((m: { id?: string }) => m?.id)
      .filter((id: unknown): id is string => typeof id === "string" && allowed.has(id));
  } catch {
    return [];
  }
}

export const CODEX_MODELS: readonly CodexModelTier[] = Object.freeze(loadCodexModels());

export function checkClaudexModel(
  model: string,
  opts?: {
    env?: Record<string, string | undefined>;
    reader?: SupportedModelsReader | null;
    readerPath?: string;
    lanesPath?: string;
    writeStderr?: (msg: string) => void;
  },
): { ok: true; id: CodexModelTier } | { ok: false; error: string } {
  const env = opts?.env ?? process.env;
  const writeStderr = opts?.writeStderr ?? ((msg: string) => console.error(msg));
  if (env.SUPPORTED_MODEL_OK === "1") {
    writeStderr(`supported-models: off (SUPPORTED_MODEL_OK=1): ${model} bypassed (caller-first override)`);
    return { ok: true, id: model };
  }
  const reader = opts && "reader" in opts
    ? opts.reader
    : (opts?.readerPath ? loadSupportedModelsReader(opts.readerPath) : supportedModelsReader);
  if (!reader || typeof reader.check !== "function" || typeof reader.list !== "function") {
    const rp = opts?.readerPath ?? SUPPORTED_MODELS_READER_PATH;
    return {
      ok: false,
      error: `supported-models: refused: cannot verify ${model}: ${rp} cannot be read. Fix the list, or start the launching shell with SUPPORTED_MODEL_OK=1 to run it anyway.`,
    };
  }
  const res = reader.check(model, { lane: "claudex" });
  if (!res.ok) {
    return { ok: false, error: res.message ?? `supported-models: refused: ${model} is not a supported model.` };
  }
  const supported = reader.list({ lane: "claudex" });
  if (!supported.ok || !supported.ids) {
    return {
      ok: false,
      error: supported.message ?? `supported-models: refused: cannot verify ${model}: supported model list cannot be read. Fix the list, or start the launching shell with SUPPORTED_MODEL_OK=1 to run it anyway.`,
    };
  }
  const lanesPath = opts?.lanesPath ?? LANES_JSON_PATH;
  const laneModels = loadCodexModels(reader, lanesPath);
  if (laneModels.length === 0) {
    return {
      ok: false,
      error: `supported-models: refused: cannot verify ${model}: ${lanesPath} cannot be read or lists no claudex models. Fix the list, or start the launching shell with SUPPORTED_MODEL_OK=1 to run it anyway.`,
    };
  }
  const canonical = res.id ?? model;
  if (!laneModels.includes(canonical)) {
    const nearestCodex = laneModels[0];
    return {
      ok: false,
      error: `supported-models: refused: ${model} is not a supported model on lane claudex. Nearest supported model: ${nearestCodex}. Launch ${nearestCodex}, or start the launching shell with SUPPORTED_MODEL_OK=1 to run it anyway.`,
    };
  }
  return { ok: true, id: canonical };
}
export type CodexContextTier = "272k" | "353k" | "900k";
export const CODEX_CONTEXT_TIER_WINDOW: Record<CodexContextTier, string> = { "272k": "272000", "353k": "353000", "900k": "900000" };
export type ClaudexParsedArgs = { task?: string; briefFile?: string; cwd: string; name?: string; branch?: string; timeoutMins?: number; permMode?: PermissionMode; effort?: EffortLevel; model?: CodexModelTier; contextTier?: CodexContextTier; force: boolean; skipAuthPreflight: boolean; profile: string; addPlugins: string[]; roundsOverride?: string };

const CLAUDEX_FLAG_TABLE: FlagTable<ClaudexParsedArgs> = {
  "--cwd": { kind: "value", apply: (s, v) => { s.cwd = v; return undefined; } },
  "--name": { kind: "value", apply: (s, v) => { s.name = v; return undefined; } },
  "--branch": { kind: "value", apply: (s, v) => { s.branch = v; return undefined; } },
  "--timeout-mins": {
    kind: "value",
    apply: (s, v) => {
      const n = Number(v);
      if (!Number.isFinite(n) || n <= 0) return `--timeout-mins must be a positive number (got "${v}")`;
      s.timeoutMins = n;
      return undefined;
    },
  },
  "--permission-mode": {
    kind: "value",
    apply: (s, v) => {
      const err = refuseUnknownPermissionMode(v);
      if (err) return err;
      s.permMode = v as PermissionMode;
      return undefined;
    },
  },
  "--effort": {
    kind: "value",
    apply: (s, v) => {
      if (v === "max" || v === "ultra") return `--effort ${v} is refused — 'max' is undocumented codex juice and 'ultra' is unreachable from Claude Code (silently falls back to xhigh); the effort ladder tops out at xhigh. See docs/tooling-catalog.md#claude-codex.`;
      if (v !== "low" && v !== "medium" && v !== "high" && v !== "xhigh") return `--effort must be one of low|medium|high|xhigh (got "${v}"); see docs/tooling-catalog.md#claude-codex`;
      s.effort = v;
      return undefined;
    },
  },
  "--model": {
    kind: "value",
    apply: (s, v) => {
      const verdict = checkClaudexModel(v);
      if (!verdict.ok) return verdict.error;
      s.model = verdict.id;
      return undefined;
    },
  },
  "--context-tier": {
    kind: "value",
    apply: (s, v) => {
      if (v !== "272k" && v !== "353k" && v !== "900k") return `--context-tier must be one of 272k|353k|900k (got "${v}"); see docs/tooling-catalog.md#claude-codex`;
      s.contextTier = v;
      return undefined;
    },
  },
  "--force": { kind: "bool", apply: (s) => { s.force = true; } },
  "--skip-auth-preflight": { kind: "bool", apply: (s) => { s.skipAuthPreflight = true; } },
  "--profile": { kind: "value", apply: (s, v) => { s.profile = v; return undefined; } },
  "--add-plugins": { kind: "value", apply: (s, v) => { s.addPlugins.push(...parseAddPlugins(v)); return undefined; } },
  "--rounds-override": {
    kind: "value",
    missingValueError: "--rounds-override requires a value (why another cheap-lane round is justified)",
    apply: (s, v) => { s.roundsOverride = v; return undefined; },
  },
  "--brief-file": { kind: "value", apply: (s, v) => { s.briefFile = v; return undefined; } },
};

export function parseClaudexArgs(argv: string[]): { ok: true; args: ClaudexParsedArgs } | { ok: false; error: string } {
  const args: ClaudexParsedArgs = {
    task: undefined, briefFile: undefined, cwd: process.cwd(), name: undefined, branch: undefined,
    timeoutMins: undefined, permMode: undefined, effort: undefined, model: undefined, force: false,
    skipAuthPreflight: false, profile: DEFAULT_LANE_PROFILE, addPlugins: [], roundsOverride: undefined,
  };
  const result = parseLaneArgs(argv, CLAUDEX_FLAG_TABLE, args, (s, token) => { if (s.task === undefined) s.task = token; });
  if (!result.ok) return result;
  if (args.branch !== undefined && args.name !== undefined) return { ok: false, error: "--branch and --name are mutually exclusive (shared mode derives the slug from the branch)" };
  if (args.briefFile !== undefined && args.task !== undefined) return { ok: false, error: "--brief-file and a positional prompt are mutually exclusive (pass the brief as a file or inline, not both)" };
  return { ok: true, args };
}

const CODEX_USAGE_CACHE_TTL_DEFAULT_SECONDS = 6 * 60 * 60;

export function codexBankCachePath(home: string, env: Record<string, string | undefined> = process.env): string {
  return env.CODEX_USAGE_CACHE || join(home, ".himmel", "cache", "codex-bank.json");
}

export type CodexBankRead = { usedPct: number | null; reason: string | null };

export function fetchCodexWeeklyUsedPercent(
  home: string,
  nowMs: number = Date.now(),
  ttlSeconds: number = CODEX_USAGE_CACHE_TTL_DEFAULT_SECONDS,
  readFile: (path: string) => string = (path) => readFileSync(path, "utf8"),
): CodexBankRead {
  const path = codexBankCachePath(home);
  let text: string;
  try {
    text = readFile(path);
  } catch {
    return { usedPct: null, reason: `codex bank cache missing/unreadable at ${path} — ${CODEX_USAGE_PROBE_REMEDY}` };
  }
  const result = readCodexBankCache(text, nowMs, ttlSeconds);
  if (result.kind !== "measured") return { usedPct: null, reason: result.reason };
  const weekly = result.readings.find((r) => r.window === "weekly");
  if (weekly === undefined) return { usedPct: null, reason: `codex bank cache holds no live WEEKLY window — ${CODEX_USAGE_PROBE_REMEDY}` };
  return { usedPct: weekly.usedPct, reason: null };
}

export function parsePct(raw: string | undefined, fallback: number): number {
  const s = raw?.trim();
  const n = Number(s);
  return s !== undefined && s !== "" && Number.isFinite(n) && n >= 0 && n <= 100 ? n : fallback;
}

export function codexBankOverride(env: Record<string, string | undefined>): boolean {
  return env.CLAUDEX_USAGE_OK === "1";
}

export function codexBankWarnPct(env: Record<string, string | undefined>): number {
  return parsePct(env.CLAUDEX_USAGE_WARN_PCT, 80);
}

export type BankPreflightResult = { action: "ok" | "warn" | "refuse"; usedPct: number | null; message?: string };

export function evaluateCodexBankPreflight(usedPct: number | null, opts: { warnPct: number; refusePct: number; override: boolean; reason?: string | null }): BankPreflightResult {
  if (usedPct === null) {
    const why = opts.reason ?? `codex weekly bank unreadable — ${CODEX_USAGE_PROBE_REMEDY}`;
    return opts.override
      ? { action: "warn", usedPct: null, message: `${why} — proceeding under explicit override after no bank preflight was possible` }
      : { action: "refuse", usedPct: null, message: `${why} — refusing because no bank preflight was possible. Override with CLAUDEX_USAGE_OK=1 or --force only after checking capacity manually.` };
  }
  if (usedPct >= opts.refusePct) {
    if (opts.override) return { action: "warn", usedPct, message: `codex weekly bank at ${usedPct}% (>= refuse threshold ${opts.refusePct}%) — proceeding under override (CLAUDEX_USAGE_OK=1/--force)` };
    return { action: "refuse", usedPct, message: `codex weekly bank at ${usedPct}% (>= refuse threshold ${opts.refusePct}%) — refusing before any worktree side-effect (a capped worker dies mid-run; the tree survives but the work is lost). Override with CLAUDEX_USAGE_OK=1 or --force.` };
  }
  if (usedPct >= opts.warnPct) return { action: "warn", usedPct, message: `codex weekly bank at ${usedPct}% (>= warn threshold ${opts.warnPct}%) — consider a lighter dispatch or another lane` };
  return { action: "ok", usedPct };
}

const CLAUDEX_CAP_SENTINELS = [/usage limit reached/i, /rate limit/i, /try again later/i];
export function detectClaudexCap(output: string): boolean {
  return CLAUDEX_CAP_SENTINELS.some((r) => r.test(output));
}

export const DEFAULT_AUTH_RETRY_DELAYS_MS = [10_000, 20_000, 30_000];
export function parseAuthRetryDelaysMs(raw: string | undefined, fallbackMs: number[]): number[] {
  const s = raw?.trim();
  if (s === undefined || s === "") return fallbackMs;
  const toks = s.split(",").map((t) => t.trim()).filter((t) => t !== "");
  if (toks.length === 0) return fallbackMs;
  const secs = toks.map((t) => Number(t));
  if (secs.some((n) => !Number.isFinite(n) || n < 0)) return fallbackMs;
  const ms = secs.map((n) => Math.round(n * 1000));
  if (ms.some((n) => !Number.isSafeInteger(n) || n > MAX_TIMER_MS)) return fallbackMs;
  if (ms.length > MAX_AUTH_RETRY_ATTEMPTS) return fallbackMs;
  const totalMs = ms.reduce((a, b) => a + b, 0);
  if (totalMs === 0 || totalMs > MAX_TOTAL_BACKOFF_MS) return fallbackMs;
  return ms;
}
export const MAX_TIMER_MS = 2_147_483_647;
export const MAX_AUTH_RETRY_ATTEMPTS = 8;
export const MAX_TOTAL_BACKOFF_MS = 180_000;

export const CLAUDEX_PREFLIGHT_GAP_EXIT = 20;
export const PROBE_TIMEOUT_MS = 25_000;
export type AuthProbeResult = "ok" | "unavailable" | "fatal";

export function probeClaudexAuth(repoRoot: string, cwd: string, timeoutMs: number = PROBE_TIMEOUT_MS): AuthProbeResult {
  const launcherPath = claudexLauncherPath(repoRoot);
  const r = Bun.spawnSync([BASH_BIN, launcherPath, "--preflight-only"], { cwd, stdout: "pipe", stderr: "pipe", env: claudexChildEnv(process.env) as Record<string, string>, timeout: timeoutMs });
  if (r.exitCode === null || r.signalCode != null) return "unavailable";
  if (r.exitCode === 0) return "ok";
  if (r.exitCode === CLAUDEX_PREFLIGHT_GAP_EXIT) return "unavailable";
  if (r.exitCode === 3) {
    const guardEvidence = r.stderr?.toString().trim();
    if (guardEvidence) console.error(`spawn-claudex: ${guardEvidence}`);
    console.error(`spawn-claudex: the codex auth probe was refused by claude-codex's PHI/egress guard (exit 3) for ${cwd} — this is a guard verdict, NOT an auth or credential problem.`);
    return "fatal";
  }
  const evidence = r.stderr?.toString().trim();
  if (evidence) console.error(`spawn-claudex: ${evidence}`);
  return "fatal";
}

export async function runAuthPreflightWithBackoff(
  probe: (timeoutMs: number) => AuthProbeResult,
  deps: { delaysMs: number[]; sleep: (ms: number) => Promise<void>; log?: (m: string) => void; now?: () => number },
): Promise<{ ready: boolean; fatal: boolean; attempts: number }> {
  const now = deps.now ?? (() => Date.now());
  const budgetMs = deps.delaysMs.reduce((a, b) => a + b, 0);
  const probeAllowanceMs = (deps.delaysMs.length + 1) * PROBE_TIMEOUT_MS;
  const deadline = now() + budgetMs + probeAllowanceMs;
  const probeBudget = () => Math.min(PROBE_TIMEOUT_MS, Math.max(0, deadline - now()));
  let res = probe(probeBudget());
  let attempts = 1;
  if (res === "ok") return { ready: true, fatal: false, attempts };
  if (res === "fatal") return { ready: false, fatal: true, attempts };
  for (let i = 0; i < deps.delaysMs.length; i++) {
    const remaining = deadline - now();
    if (remaining <= 0) break;
    const wait = Math.min(deps.delaysMs[i], remaining);
    deps.log?.(`spawn-claudex: codex auth unavailable (503 refresh gap?) on preflight ${i + 1}/${deps.delaysMs.length + 1}; backing off ${Math.round(wait / 1000)}s before re-probing`);
    await deps.sleep(wait);
    if (deadline - now() <= 0) break;
    res = probe(probeBudget());
    attempts++;
    if (res === "ok") return { ready: true, fatal: false, attempts };
    if (res === "fatal") return { ready: false, fatal: true, attempts };
  }
  deps.log?.(`spawn-claudex: codex auth still unavailable after ${attempts} preflight attempt(s) across the ${Math.round(budgetMs / 1000)}s backoff schedule — refusing (likely a real outage, not the transient gap)`);
  return { ready: false, fatal: false, attempts };
}

export function claudexLauncherPath(repoRoot: string): string {
  return join(repoRoot, "scripts", "claude-codex");
}

export function buildClaudexRunArgs(launcherPath: string, prompt: string, permMode?: PermissionMode, settings?: string): { cmd: string[] } {
  const cmd = [BASH_BIN, launcherPath];
  if (permMode) cmd.push("--permission-mode", permMode);
  if (settings) cmd.push("--settings", settings);
  cmd.push(prompt);
  return { cmd };
}

export function claudexChildEnv(base: Record<string, string | undefined>, effort?: EffortLevel, model?: CodexModelTier, contextTier?: CodexContextTier): Record<string, string | undefined> {
  const env: Record<string, string | undefined> = { ...base, ...NON_INTERACTIVE_EDITOR_ENV };
  if (effort) env.CLAUDE_CODE_EFFORT_LEVEL = effort;
  if (model) env.CODEX_MODEL = model;
  env.CODEX_CONTEXT_WINDOW = CODEX_CONTEXT_TIER_WINDOW[contextTier ?? "272k"];
  env.HIMMEL_WORKER = "1";
  delete env.TELEGRAM_OWN_POLLER;
  delete env.HIMMEL_HOOK_INTEGRITY_BYPASS_OK;
  return env;
}

export type ClaudexEndReason = "clean" | "nonzero-exit" | "killed-at-deadline";
export type ClaudexRunResult = {
  code: number; capped: boolean; blocked: boolean; timedOut: boolean; pid: number; tail?: string;
  endReason?: ClaudexEndReason; elapsedMs?: number; stdoutBytes?: number; stderrBytes?: number;
  outputAnomaly?: "no-output-captured"; liveLogHandled?: boolean; unpersistedLogTail?: Uint8Array;
  timeoutForensicsPath?: string;
};

type ClaudexRunOpts = {
  permMode?: PermissionMode; effort?: EffortLevel; model?: CodexModelTier; contextTier?: CodexContextTier; repoRoot: string; settings?: string;
  runLogPath?: string; timeoutForensicsPath?: string;
  onOutput?: (bytes: number) => void;
};

const EMPTY_OUTPUT_NOTE = (endReason: ClaudexEndReason) =>
  `[spawn-claudex anomaly] child produced no stdout or stderr (0 bytes captured; end_reason=${endReason})\n`;

const LIVE_LOG_DISCONTINUITY_NOTE =
  "[spawn-claudex anomaly] live run.log persistence was incomplete; retained tail follows and may overlap earlier output\n";
const LIVE_LOG_APPEND_FAILURE_NOTE =
  "[spawn-claudex anomaly] live run.log append failed; queued suffix follows and may overlap only at the failed append boundary\n";
export const MAX_UNPERSISTED_LOG_BYTES = 1024 * 1024;

type CapturedByteCounts = {
  stdout: number | null;
  stderr: number | null;
  retainedTailBytes?: number;
};

function capturedByteCounts(res: ClaudexRunResult): CapturedByteCounts {
  if (res.stdoutBytes === undefined && res.stderrBytes === undefined) {
    return {
      stdout: null,
      stderr: null,
      retainedTailBytes: new TextEncoder().encode(res.tail ?? "").byteLength,
    };
  }
  return { stdout: res.stdoutBytes ?? null, stderr: res.stderrBytes ?? null };
}

function noOutputCaptured(bytes: CapturedByteCounts): boolean {
  if (bytes.stdout === null || bytes.stderr === null) return false;
  return bytes.stdout + bytes.stderr === 0;
}

function finalClaudexMeta(res: ClaudexRunResult): ReturnType<typeof finalMeta> & Record<string, unknown> {
  const endReason = res.endReason ?? (res.timedOut ? "killed-at-deadline" : res.code === 0 ? "clean" : "nonzero-exit");
  const bytes = capturedByteCounts(res);
  const outputAnomaly = res.outputAnomaly ?? (noOutputCaptured(bytes) ? "no-output-captured" : undefined);
  return {
    ...finalMeta(res.code, res.pid, res.capped, res.blocked, res.timedOut),
    end_reason: endReason,
    elapsed_ms: res.elapsedMs ?? null,
    stdout_bytes: bytes.stdout,
    stderr_bytes: bytes.stderr,
    ...(bytes.retainedTailBytes !== undefined ? {
      retained_tail_utf8_bytes: bytes.retainedTailBytes,
      byte_counts_note: "unknown-legacy-tail-only",
    } : {}),
    ...(outputAnomaly ? { output_anomaly: outputAnomaly } : {}),
    ...(res.timeoutForensicsPath ? { timeout_forensics: res.timeoutForensicsPath } : {}),
  };
}

export function captureTimeoutForensics(path: string | undefined, cwd: string, elapsedMs: number, stdoutBytes: number, stderrBytes: number): boolean {
  if (!path) return false;
  const git = (args: string[]): string => {
    try {
      const r = Bun.spawnSync(["git", "-C", cwd, ...args], { stdout: "pipe", stderr: "pipe", timeout: 2_000 });
      const output = `${r.stdout.toString()}${r.stderr.toString()}`.trimEnd();
      if (r.exitCode === null || r.signalCode != null) return `[probe timed out or was killed]${output ? `\n${output}` : ""}`;
      return output || `[no output; exit ${r.exitCode}]`;
    } catch (e) {
      return `[probe threw: ${String((e as any)?.message ?? e)}]`;
    }
  };
  const status = git(["status", "--short"]);
  const head = git(["log", "-1", "--oneline"]);
  const report = [
    "spawn-claudex timeout forensics (captured after process exit and pipe drain)",
    `elapsed_ms: ${elapsedMs}`,
    "byte_counts_scope: final-after-process-exit-and-pipe-drain",
    `stdout_bytes: ${stdoutBytes}`,
    `stderr_bytes: ${stderrBytes}`,
    "",
    `$ git -C ${cwd} status --short`, status,
    "",
    `$ git -C ${cwd} log -1 --oneline`, head,
    "",
  ].join("\n");
  try { writeFileSync(path, report); return true; }
  catch (e) {
    console.error(`spawn-claudex: timeout forensics write failed (non-fatal): ${String((e as any)?.message ?? e)}`);
    return false;
  }
}

export async function killThenCaptureTimeoutForensics(kill: () => void, drain: () => Promise<void>, capture: () => boolean): Promise<boolean> {
  kill();
  await drain();
  return capture();
}

const TIMEOUT_DRAIN_GRACE_MS = 5_000;

export async function awaitDrainWithBound(drain: Promise<unknown>, cancelPipes: () => void, graceMs: number = TIMEOUT_DRAIN_GRACE_MS): Promise<void> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const drained = await Promise.race([
    drain.then(() => true),
    new Promise<boolean>((resolve) => { timer = setTimeout(() => resolve(false), graceMs); }),
  ]);
  if (timer !== undefined) clearTimeout(timer);
  if (!drained) {
    cancelPipes();
    await drain;
  }
}

export function createClaudexLiveLogAppender(
  runLogPath: string | undefined,
  append: (path: string, chunk: Uint8Array) => void = (path, chunk) => appendFileSync(path, chunk),
): {
  append: (chunk: Uint8Array) => void;
  result: () => Pick<ClaudexRunResult, "liveLogHandled" | "unpersistedLogTail">;
} {
  let liveLogHandled = !!runLogPath;
  let liveLogBroken = false;
  let unpersistedLogBytes = 0;
  let unpersistedLogDropped = false;
  const unpersistedLogChunks: Uint8Array[] = [];
  const retain = (chunk: Uint8Array) => {
    if (unpersistedLogDropped) return;
    if (unpersistedLogBytes + chunk.byteLength > MAX_UNPERSISTED_LOG_BYTES) {
      unpersistedLogChunks.length = 0;
      unpersistedLogBytes = 0;
      unpersistedLogDropped = true;
      return;
    }
    unpersistedLogChunks.push(chunk.slice());
    unpersistedLogBytes += chunk.byteLength;
  };
  return {
    append(chunk) {
      if (!runLogPath) return;
      if (liveLogBroken) {
        retain(chunk);
        return;
      }
      try { append(runLogPath, chunk); }
      catch (e) {
        liveLogHandled = false;
        liveLogBroken = true;
        retain(chunk);
        console.error(`spawn-claudex: run.log append failed (non-fatal): ${String((e as any)?.message ?? e)}`);
      }
    },
    result() {
      let unpersistedLogTail: Uint8Array | undefined;
      if (!unpersistedLogDropped && unpersistedLogChunks.length > 0) {
        const note = new TextEncoder().encode(LIVE_LOG_APPEND_FAILURE_NOTE);
        unpersistedLogTail = new Uint8Array(note.byteLength + unpersistedLogBytes);
        unpersistedLogTail.set(note);
        let offset = note.byteLength;
        for (const chunk of unpersistedLogChunks) {
          unpersistedLogTail.set(chunk, offset);
          offset += chunk.byteLength;
        }
      }
      return { liveLogHandled, unpersistedLogTail };
    },
  };
}

export async function runClaudexSession(prompt: string, cwd: string, opts: ClaudexRunOpts, onSpawn?: (pid: number) => void): Promise<ClaudexRunResult> {
  const launcherPath = claudexLauncherPath(opts.repoRoot);
  const { cmd } = buildClaudexRunArgs(launcherPath, prompt, opts.permMode, opts.settings);
  const env = claudexChildEnv(process.env, opts.effort, opts.model, opts.contextTier);
  const startedAt = Date.now();
  const p = spawn(cmd, { ...SPAWN_OWN_GROUP, cwd, stdin: "ignore", stdout: "pipe", stderr: "pipe", env });
  const pid = p.pid;
  onSpawn?.(pid);
  const timeoutMs = Number(process.env.RUN_TIMEOUT_MS ?? 30 * 60 * 1000);
  let timedOut = false;
  let timeoutForensicsWritten = false;
  let stdoutBytes = 0;
  let stderrBytes = 0;
  let stdoutTail = "";
  let stderrTail = "";
  const liveLog = createClaudexLiveLogAppender(opts.runLogPath);
  const consume = (stream: ReadableStream<Uint8Array>, channel: "stdout" | "stderr") => {
    const reader = stream.getReader();
    const decoder = new TextDecoder();
    const done = (async () => {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        opts.onOutput?.(value.byteLength);
        if (channel === "stdout") stdoutBytes += value.byteLength;
        else stderrBytes += value.byteLength;
        liveLog.append(value);
        if (channel === "stdout") stdoutTail = (stdoutTail + decoder.decode(value, { stream: true })).slice(-65536);
        else stderrTail = (stderrTail + decoder.decode(value, { stream: true })).slice(-65536);
      }
      if (channel === "stdout") stdoutTail = (stdoutTail + decoder.decode()).slice(-65536);
      else stderrTail = (stderrTail + decoder.decode()).slice(-65536);
    })();
    return { done, cancel: () => { void reader.cancel().catch(() => {}); } };
  };
  const stdout = consume(p.stdout, "stdout");
  const stderr = consume(p.stderr, "stderr");
  const exited = p.exited;
  const drained = Promise.all([exited, stdout.done, stderr.done] as const);
  let timeoutTask: Promise<void> | undefined;
  const timer = setTimeout(() => {
    timedOut = true;
    timeoutTask = killThenCaptureTimeoutForensics(
      () => killTree(pid, (s) => p.kill(s as any)),
      () => awaitDrainWithBound(drained, () => { stdout.cancel(); stderr.cancel(); }),
      () => captureTimeoutForensics(opts.timeoutForensicsPath, cwd, Date.now() - startedAt, stdoutBytes, stderrBytes),
    ).then((written) => { timeoutForensicsWritten = written; });
  }, timeoutMs);
  let code: number;
  try {
    [code] = await drained;
  } finally {
    clearTimeout(timer);
  }
  if (timeoutTask) await timeoutTask;
  const tail = (stdoutTail + stderrTail).slice(-65536);
  const endReason: ClaudexEndReason = timedOut ? "killed-at-deadline" : code === 0 ? "clean" : "nonzero-exit";
  const outputAnomaly = stdoutBytes + stderrBytes === 0 ? "no-output-captured" as const : undefined;
  if (outputAnomaly && opts.runLogPath) {
    liveLog.append(new TextEncoder().encode(EMPTY_OUTPUT_NOTE(endReason)));
  }
  const { liveLogHandled, unpersistedLogTail } = liveLog.result();
  return {
    code: timedOut ? -1 : code,
    capped: detectClaudexCap(tail), blocked: detectContentFilter(tail), timedOut, pid, tail,
    endReason, elapsedMs: Date.now() - startedAt, stdoutBytes, stderrBytes, outputAnomaly,
    liveLogHandled, unpersistedLogTail,
    timeoutForensicsPath: timedOut && timeoutForensicsWritten ? opts.timeoutForensicsPath : undefined,
  };
}

export function writeClaudexLiveMeta(
  metaPath: string,
  runningMeta: Record<string, unknown>,
  extra: Record<string, unknown>,
  replace?: (tmpPath: string, destPath: string, json: string) => void,
): void {
  if (replace) writeLiveWorkerMeta(metaPath, runningMeta, extra, "spawn-claudex", replace);
  else writeLiveWorkerMeta(metaPath, runningMeta, extra, "spawn-claudex");
}

export function claudexTranscriptRoot(): string {
  return join(homedir(), ".claude-codex", "projects");
}

export function claudexTranscriptDirFor(worktree: string): string {
  return transcriptDirFor(worktree, claudexTranscriptRoot());
}

export async function executeClaudexRun(deps: {
  run: (prompt: string, cwd: string, opts: ClaudexRunOpts, onSpawn?: (pid: number) => void) => Promise<ClaudexRunResult>;
  prompt: string; worktree: string; permMode?: PermissionMode; effort?: EffortLevel; model?: CodexModelTier; contextTier?: CodexContextTier; repoRoot: string;
  sessionDir: string; metaPath: string; runningMeta: Record<string, unknown>;
  settings?: string;
  startupWatch?: { rootDir?: string; windowMs?: number; pollMs?: number; kill?: (pid: number) => void };
}): Promise<{ code: number }> {
  let livePid: number | undefined;
  let outputBytes = 0;
  let startupHang = false;
  let disarmWatch: () => void = () => {};
  const watchWindowMs = deps.startupWatch?.windowMs ?? resolveFailfastWindowMs(process.env.CLAUDEX_STARTUP_FAILFAST_MINS);
  const recordLivePid = (pid: number) => {
    livePid = pid;
    writeClaudexLiveMeta(deps.metaPath, deps.runningMeta, { pid });
  };
  try {
    const runLogPath = join(deps.sessionDir, "run.log");
    const timeoutForensicsPath = join(deps.sessionDir, "timeout-forensics.txt");
    if (watchWindowMs > 0) {
      disarmWatch = armStartupWatchdog({
        worktree: deps.worktree, windowMs: watchWindowMs,
        rootDir: deps.startupWatch?.rootDir ?? claudexTranscriptRoot(),
        pollMs: deps.startupWatch?.pollMs, kill: deps.startupWatch?.kill,
        livePid: () => livePid, outputBytes: () => outputBytes,
        onHang: () => { startupHang = true; },
        label: "spawn-claudex", tuneHint: "CLAUDEX_STARTUP_FAILFAST_MINS",
      });
    }
    const onOutput = (bytes: number) => { outputBytes += bytes; if (outputBytes > 512) disarmWatch(); };
    const res = await deps.run(deps.prompt, deps.worktree, { permMode: deps.permMode, effort: deps.effort, model: deps.model, contextTier: deps.contextTier, repoRoot: deps.repoRoot, settings: deps.settings, runLogPath, timeoutForensicsPath, onOutput }, recordLivePid);
    disarmWatch();
    if (!res.liveLogHandled) {
      const bytes = capturedByteCounts(res);
      const fallbackLog = res.unpersistedLogTail ?? (noOutputCaptured(bytes)
        ? EMPTY_OUTPUT_NOTE(res.endReason ?? (res.timedOut ? "killed-at-deadline" : res.code === 0 ? "clean" : "nonzero-exit"))
        : res.liveLogHandled === false
          ? `${LIVE_LOG_DISCONTINUITY_NOTE}${res.tail ?? ""}`
          : res.tail);
      try { if (fallbackLog !== undefined) appendFileSync(runLogPath, fallbackLog); }
      catch (e) { console.error(`spawn-claudex: run.log append failed (non-fatal): ${String((e as any)?.message ?? e)}`); }
    }
    const fm = finalClaudexMeta(res);
    const hang = startupHang && (fm.status === "failed" || fm.status === "timeout")
      ? {
        failure_class: "startup-hang",
        failure_reason: `startup timeout: no transcript growth and no output beyond the banner within ${Math.round(watchWindowMs / 60_000)} min; worker killed by the startup watchdog — never started, not a crash`,
      }
      : {};
    writeFileSync(deps.metaPath, JSON.stringify({ ...deps.runningMeta, ...fm, ...hang }, null, 2));
    return { code: res.code };
  } catch (e) {
    writeFileSync(deps.metaPath, JSON.stringify({ ...deps.runningMeta, status: "failed", exit_code: -1, pid: 0 }, null, 2));
    throw e;
  } finally {
    disarmWatch();
  }
}

export function seedWorktreeLocal(primary: string, worktree: string): void {
  const r = Bun.spawnSync([BASH_BIN, join(REPO_ROOT, "scripts", "lib", "seed-worktree-local.sh"), primary, worktree], { stdout: "pipe", stderr: "pipe" });
  if (r.exitCode !== 0) console.error(`spawn-claudex: WARN the himmel local keys were not seeded into ${worktree}: ${r.stderr.toString().trim()}`);
}

export function refuseAtWorktreeCeiling(primary: string, env: Record<string, string | undefined> = process.env): string | undefined {
  const r = Bun.spawnSync([BASH_BIN, join(REPO_ROOT, "scripts", "lib", "worktree-ceiling.sh"), "check", "--primary", primary, "--label", "spawn-claudex"], { stdout: "pipe", stderr: "pipe", env: env as Record<string, string> });
  return r.exitCode === 0 ? undefined : r.stderr.toString().trim() || `spawn-claudex: worktree ceiling check failed (exit ${r.exitCode})`;
}

export async function runClaudexSharedDispatch(p: {
  repoDir: string; worktree: string; branch: string; needsWorktreeAdd: boolean;
  lockScript: string; gitAdd: () => void; runBody: () => Promise<number>;
  revalidateClean?: () => { ok: true } | { ok: false; reason: string };
}): Promise<{ ok: true; code: number } | { ok: false; reason: string }> {
  const acquire = Bun.spawnSync([BASH_BIN, p.lockScript, "acquire", p.repoDir, p.branch, "codex"], {
    stdout: "pipe", stderr: "pipe",
    env: { ...process.env, SHARED_BRANCH_LOCK_HOLDER_PID: String(process.pid) },
  });
  if (acquire.exitCode !== 0) return { ok: false, reason: acquire.stderr.toString().trim() || `spawn-claudex: shared-branch-lock acquire failed (rc=${acquire.exitCode})` };
  try {
    if (p.revalidateClean) { const rv = p.revalidateClean(); if (!rv.ok) return rv; }
    if (p.needsWorktreeAdd) p.gitAdd();
    ensureWorkspaceTrust(p.worktree);
    const code = await p.runBody();
    return { ok: true, code };
  } finally {
    try {
      const rel = Bun.spawnSync([BASH_BIN, p.lockScript, "release", p.repoDir, p.branch], { stdout: "pipe", stderr: "pipe" });
      if (rel.exitCode !== 0) console.error(`spawn-claudex: WARNING - shared-branch-lock release failed (rc=${rel.exitCode}); the lock for ${p.branch} may stay held: ${rel.stderr.toString().trim()}`);
    } catch (e) {
      console.error(`spawn-claudex: WARNING - shared-branch-lock release threw (${String((e as any)?.message ?? e)}); the lock for ${p.branch} may stay held`);
    }
  }
}

async function main(): Promise<void> {
  const usage = `usage: spawn-claudex [<prompt> | --brief-file <path>] [--cwd <dir>] [--name <slug>] [--branch <existing-branch>] [--timeout-mins <n>] [--permission-mode dontAsk] [--effort low|medium|high|xhigh] [--model ${CODEX_MODELS.join("|")}] [--context-tier 272k|353k|900k] [--profile <name>] [--add-plugins a@m,b@m] [--rounds-override <why>] [--force] [--skip-auth-preflight] (the prompt is the task brief, inline, or read verbatim from --brief-file; default --permission-mode: dontAsk; bypassPermissions is refused)`;
  const rawArgv = process.argv.slice(2);
  if (isHelpFlag(rawArgv)) { console.log(usage); process.exit(0); }
  const parsed = parseClaudexArgs(rawArgv);
  if (!parsed.ok) { console.error(`spawn-claudex: ${parsed.error}`); console.error(usage); process.exit(2); }
  const { task: taskArg, briefFile, cwd, name, branch: branchArg, timeoutMins, permMode: permModeArg, effort, model, contextTier, force, skipAuthPreflight, profile, addPlugins, roundsOverride } = parsed.args;
  let task: string | undefined = taskArg;
  if (briefFile !== undefined) {
    const brief = readBriefFile(briefFile);
    if (!brief.ok) { console.error(`spawn-claudex: ${brief.error}`); console.error(usage); process.exit(2); }
    task = brief.task;
  }
  if (!task) { console.error(usage); process.exit(2); }
  const bypassRefusal = refuseBypassPermissions(permModeArg);
  if (bypassRefusal) { console.error(`spawn-claudex: ${bypassRefusal}`); console.error(usage); process.exit(2); }
  const unknownModeRefusal = refuseUnknownPermissionMode(permModeArg);
  if (unknownModeRefusal) { console.error(`spawn-claudex: ${unknownModeRefusal}`); console.error(usage); process.exit(2); }
  const permMode: PermissionMode = permModeArg ?? "dontAsk";
  const absCwd = resolve(cwd);
  const nonPrimaryRefusal = refuseNonPrimaryCwd(absCwd);
  if (nonPrimaryRefusal) { console.error(nonPrimaryRefusal); process.exit(2); }
  const roundGuard = checkRoundGuard("spawn-claudex", { task, branch: branchArg, name, cwd: absCwd, roundsOverride });
  if (roundGuard.refusal) { console.error(roundGuard.refusal); process.exit(2); }
  if (roundGuard.note) console.error(roundGuard.note);
  try { resolveProfileSettings(profile, addPlugins, absCwd, []); }
  catch (e) { console.error(`spawn-claudex: ${String((e as any)?.message ?? e)}`); console.error(usage); process.exit(2); }

  const bankRead = fetchCodexWeeklyUsedPercent(homedir());
  const bankOverride = force || codexBankOverride(process.env);
  const bank = evaluateCodexBankPreflight(bankRead.usedPct, {
    warnPct: codexBankWarnPct(process.env),
    refusePct: resolveFundedMaxPct(process.env),
    override: bankOverride,
    reason: bankRead.reason,
  });
  if (bank.message) console.error(`spawn-claudex: ${bank.message}`);
  if (bank.action === "refuse") process.exit(2);

  const sharedMode = branchArg !== undefined;
  let slug: string, worktree: string, branch: string, needsWorktreeAdd: boolean;
  if (branchArg !== undefined) {
    const plan = planClaudexSharedSpawn(absCwd, branchArg, {
      isHimmelCheckout,
      branchExists: (b) => gitBranchExists(absCwd, b),
      worktreeOf: (b) => gitWorktreeOf(absCwd, b),
      isDirty: (p) => gitIsDirty(p),
    });
    if (!plan.ok) { console.error(plan.reason); process.exit(2); }
    ({ slug, worktree, branch, needsWorktreeAdd } = plan);
  } else {
    const plan = planClaudexSpawn(absCwd, name, { isHimmelCheckout });
    if (!plan.ok) { console.error(plan.reason); process.exit(2); }
    ({ slug, worktree, branch } = plan);
    needsWorktreeAdd = true;
  }

  const guardCheck = Bun.spawnSync([BASH_BIN, claudexLauncherPath(REPO_ROOT), "--guard-check", absCwd], { cwd: absCwd, stdout: "pipe", stderr: "pipe" });
  if (guardCheck.exitCode !== 0) {
    process.stderr.write(guardCheck.stderr);
    console.error(`spawn-claudex: PHI/egress pre-check refused this dispatch (claude-codex --guard-check exited ${guardCheck.exitCode}) — refusing before any worktree/branch/session side-effect.`);
    process.exit(3);
  }

  const CLAUDEX_WINDOW_TOKENS = 272_000;
  const sessionDir = join(claudexSessionRoot(), `claudex-${slug}-${mintSpawnStamp()}`);
  let baseBranch = "main";
  if (sharedMode) {
    let prBase = "";
    try {
      const pv = Bun.spawnSync(["gh", "pr", "view", branch, "--json", "baseRefName", "--jq", ".baseRefName"], { cwd: absCwd, stdout: "pipe", stderr: "pipe", timeout: 15_000 });
      if (pv.exitCode === 0) prBase = pv.stdout.toString().trim();
    } catch { }
    if (prBase) baseBranch = prBase;
    else { try { baseBranch = resolveDefaultBranch(gitProbe, absCwd); } catch { } }
  }
  const briefText = composeClaudexWorkerPrompt(task, sessionDir, branch, {
    shared: sharedMode, model: model || process.env.CODEX_MODEL || undefined, base: baseBranch,
  });
  const overheadChars = measureOverheadChars(absCwd, homedir());
  const pre = preflightWindowCheck({ briefChars: briefText.length, overheadChars, windowTokens: CLAUDEX_WINDOW_TOKENS });
  if (!pre.ok) { console.error(pre.reason); process.exit(2); }

  if (skipAuthPreflight) {
    console.error("spawn-claudex: WARNING - --skip-auth-preflight given: the codex auth gate is DISABLED for this dispatch. The worker may launch straight into a 503 refresh gap / invalid auth, die at startup, and strand a worktree.");
  } else {
    const preflightDelaysMs = parseAuthRetryDelaysMs(process.env.CLAUDEX_AUTH_RETRY_DELAYS, DEFAULT_AUTH_RETRY_DELAYS_MS);
    const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
    const pf = await runAuthPreflightWithBackoff((t) => probeClaudexAuth(REPO_ROOT, absCwd, t), { delaysMs: preflightDelaysMs, sleep, log: (m) => console.error(m) });
    if (!pf.ready) {
      console.error(pf.fatal
        ? "spawn-claudex: codex auth preflight reports a PERMANENT failure — see the preflight-probe evidence line above for the observed status/body (only 401/403 means an invalid CLIPROXY_API_KEY; other causes: curl unavailable, a config/egress refusal, or a PHI/egress guard refusal — NOT a transient 5xx/408/timeout, which is retried) — aborting before any worktree; fix the claude-codex config, then re-dispatch."
        : "spawn-claudex: codex auth still unavailable (503 refresh gap / transient 5xx/408/timeout) after the full backoff budget — refusing rather than launch into a known-doomed auth state (would reproduce the failure and strand a worktree); re-dispatch once the gateway recovers.");
      process.exit(2);
    }
  }

  const g = (args: string[]) => { const refusal = args[0] === "worktree" && args[1] === "add" ? refuseAtWorktreeCeiling(absCwd) : undefined; if (refusal) throw new Error(refusal); const r =Bun.spawnSync(["git", "-C", absCwd, ...args], { stdout: "pipe", stderr: "pipe" }); if (r.exitCode !== 0) throw new Error(`git ${args[0]} failed: ${r.stderr.toString()}`); };

  let baseSha: string | undefined;
  const runBody = async (onSetupFail?: () => void): Promise<number> => {
    const hugeDiff = checkHugeDiff("spawn-claudex", { cwd: worktree, branch });
    if (hugeDiff.note) console.error(hugeDiff.note);
    let settings: string;
    try {
      settings = composeWorkerSettings(resolveProfileSettings(profile, addPlugins, worktree), worktree, sessionDir);
    } catch (e) {
      onSetupFail?.();
      throw e;
    }
    mkdirSync(sessionDir, { recursive: true, mode: 0o700 });
    chmodSync(claudexSessionRoot(), 0o700);
    const metaPath = join(sessionDir, "meta.json");
    const started_at = new Date().toISOString();
    const baseMeta = { status: "running", pid: 0, started_at, lane: "codex", task_name: slug, worker_worktree: worktree, context_tier: contextTier ?? "272k" };
    const runningMeta = sharedMode ? { ...baseMeta, shared_branch: branch } : baseMeta;
    writeFileSync(metaPath, JSON.stringify(runningMeta, null, 2));

    const briefPath = join(sessionDir, "brief.md");
    writeFileSync(briefPath, briefText);
    const prompt = composeClaudexPointerPrompt(briefPath);
    if (timeoutMins !== undefined) process.env.RUN_TIMEOUT_MS = String(timeoutMins * 60 * 1000);

    const head0 = gitCapture(["rev-parse", "HEAD"], worktree);
    baseSha = head0.code === 0 ? head0.stdout.trim() : undefined;
    const { code } = await executeClaudexRun({ run: runClaudexSession, prompt, worktree, permMode, effort, model, contextTier, repoRoot: REPO_ROOT, sessionDir, metaPath, runningMeta, settings });
    return code;
  };

  let code: number;
  if (!sharedMode) {
    g(["worktree", "add", worktree, "-b", branch]);
    seedWorktreeLocal(absCwd, worktree);
    ensureWorkspaceTrust(worktree);
    code = await runBody(() => teardownMintedWorktree(absCwd, worktree, branch));
  } else {
    const lockScript = join(REPO_ROOT, "scripts", "lib", "shared-branch-lock.sh");
    const shared = await runClaudexSharedDispatch({
      repoDir: absCwd, worktree, branch, needsWorktreeAdd, lockScript,
      gitAdd: () => { g(["worktree", "add", worktree, branch]); seedWorktreeLocal(absCwd, worktree); }, runBody,
      revalidateClean: () => revalidateSharedWorktree({
        needsWorktreeAdd, branch, worktree,
        worktreeOf: (b) => gitWorktreeOf(absCwd, b),
        isDirty: (p) => gitIsDirty(p),
      }),
    });
    if (!shared.ok) { console.error(shared.reason); process.exit(4); }
    code = shared.code;
  }

  console.log(`session-dir: ${sessionDir}`);
  console.log(`transcript-dir: ${claudexTranscriptDirFor(worktree)}`);
  console.log(PUSH_PROTECTION_DISCLOSURE);
  for (const line of composeDispatchGitState(worktree, branch, baseSha)) console.log(line);
  console.log(`exit: ${code}`);
  process.exit(code);
}

if (import.meta.main) {
  main().catch((e) => { console.error(`spawn-claudex: ${String(e?.message ?? e)}`); process.exit(1); });
}
