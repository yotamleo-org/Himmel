// the Setup page's server side: which secrets exist and whether each is set, the commit rules in effect, and the one
// write path for a secret value. The value is held in a local for the write only: it is never logged, audited,
// returned, or put in an error.
import { execFile, execFileSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { promisify } from "node:util";
import { LOGIN_EXISTS, readLogin, writeLogin } from "./login";
import { runChild } from "./lock";
import * as store from "../himmelctl/lib/secret-store.js";
import { check as operatorCheck } from "../himmelctl/lib/operator-gate.js";
import { readConfLayers } from "./conf-layers";
import { telegramGroups } from "./telegram-groups";
import { keyringState, keyringUnlocked, putSecret, removeSecret } from "../lib/resolve-secrets.mjs";
import { projectModeForge, projectModeIdRequired } from "../lib/project-mode.mjs";
import manifest from "../himmelctl/lib/secrets-manifest.json";
import type { Project } from "./projects";
import { REDACTED } from "../himmelctl/lib/redact.js";

const execFileAsync = promisify(execFile);

type Env = Record<string, string | undefined>;
export type SetupOpts = { env: Env; home: string; himmelRoot: string; projectRoot: string };
export type SecretResult = { status: number; body: Record<string, unknown>; audit: { action: string; target: string; ok: boolean } | null };

type Entry = { name: string; collect: string; feature?: string; required?: string };
const settings = store.CONFIG_SETTINGS as Entry[];
const listed: Entry[] = (manifest.secrets as Entry[]).flatMap((e) => e.name === "JIRA_BASE_URL" ? [e, ...settings] : [e]);
const entries = listed.map((e) => (e.name === "FIRECRAWL_API_KEY" ? { ...e, collect: "card" } : e));
const savable: Entry[] = [...listed, ...(manifest.stationSecrets as Entry[]).filter((e) => e.collect)];

const EXAMPLES: Record<string, string> = {
  BITBUCKET_API_TOKEN: "<app password from Bitbucket settings>",
  BITBUCKET_EMAIL: "you@example.com",
  TELEGRAM_BOT_TOKEN: "<token from @BotFather, digits:letters>",
  TELEGRAM_MONITOR_BOT_TOKEN: "<token of a second bot from @BotFather, digits:letters>",
  TELEGRAM_MONITOR_CHAT_ID: "-1001234567890",
  JIRA_API_TOKEN: "<API token from id.atlassian.com>",
  JIRA_BASE_URL: "https://your-team.atlassian.net", // env-literal-ok: a placeholder shown as an example, never used as a host
  JIRA_EMAIL: "you@example.com",
  JIRA_PROJECT_KEY: "ABC",
};

const isRedactedSentinel = (v: string): boolean => v === REDACTED || /^[*•●·]+$/.test(v) || /^\[?stored\]?$/i.test(v);

const gitCheckIgnore = (file: string): boolean => {
  try { execFileSync("git", ["check-ignore", "-q", file], { cwd: dirname(file), stdio: "ignore", timeout: 10_000 }); return true; }
  catch { return false; }
};
export const ctxOf = (o: SetupOpts) => ({ home: o.home, himmelRoot: o.himmelRoot, projectRoot: o.projectRoot, env: o.env, gitCheckIgnore });

function secretState(name: string, ctx: ReturnType<typeof ctxOf>) {
  const { status, source } = store.detect(name, ctx);
  return { status, source: source ?? null, stored: status === "set" };
}

export const confOf = (o: SetupOpts) => readConfLayers({ HOME: o.home, HIMMEL_CONFIG_DIR: o.env?.HIMMEL_CONFIG_DIR, HIMMEL_PROFILE: o.env?.HIMMEL_PROFILE });

function commitRules(o: SetupOpts) {
  const kv = confOf(o);
  const teamMode = ["on", "1", "true"].includes((kv.HIMMEL_TRACKER_TEAM_MODE ?? "").trim().toLowerCase()) ? "on" : "off";
  const { TRACKER, JIRA_PROJECT_KEY, TICKET_ID_PATTERN, TICKET_ID_REQUIRED } = kv;
  let ticketIdRequired: boolean | null = TICKET_ID_REQUIRED === "1" ? true : TICKET_ID_REQUIRED === "0" ? false : null;
  if (ticketIdRequired === null) {
    try { if (projectModeIdRequired({ cwd: o.projectRoot, env: { ...o.env, TRACKER, JIRA_PROJECT_KEY, TICKET_ID_PATTERN, TICKET_ID_REQUIRED } }) === "0") ticketIdRequired = false; } catch { }
  }
  return { tracker: TRACKER ?? null, ticketIdRequired, teamMode };
}

function choices(o: SetupOpts) {
  const kv = confOf(o);
  const path = (target: string, key: string, fallback: string) => ({ target, key, value: kv[key] || null, fallback });
  let forge: { value: string | null; error: string | null };
  try { forge = { value: projectModeForge({ cwd: o.projectRoot, env: o.env, quiet: true }), error: null }; }
  catch (e) { forge = { value: null, error: String((e as Error)?.message || e) }; }
  return {
    paths: [
      path("handover-root", "HANDOVER_DIR", "handovers/ inside each repo"),
      path("luna-vault", "LUNA_VAULT_PATH", "no luna vault; vault capture stays off"),
    ],
    forge,
  };
}

const CR_APP_URL = "https://github.com/apps/coderabbitai";
const CR_JQ = '[.[].statusCheckRollup[]? | select(.context == "CodeRabbit" or .name == "CodeRabbit")] | length';

async function coderabbit(o: SetupOpts) {
  const run = async (cmd: string, args: string[]) => (await execFileAsync(cmd, args, { cwd: o.projectRoot, env: o.env as NodeJS.ProcessEnv, timeout: 5_000 })).stdout.trim();
  let installed: "installed" | "not-installed" | "unknown" = "unknown";
  try {
    const n = await run("gh", ["pr", "list", "--state", "all", "--limit", "10", "--json", "statusCheckRollup", "--jq", CR_JQ]);
    if (/^\d+$/.test(n)) installed = Number(n) > 0 ? "installed" : "not-installed";
  } catch { }
  let armed = false;
  try { armed = (await run("git", ["config", "--local", "--bool", "--get", "himmel.coderabbit"])) === "true"; } catch { }
  return {
    requirement: "optional",
    what: "CodeRabbit is a GitHub App that reviews each pull request after it opens. himmel works without it; with it, its review is one more reviewer in the review gate.",
    steps: [
      `Install the GitHub App on this repo: ${CR_APP_URL}`,
      "Open a pull request and wait for the CodeRabbit check to appear.",
      "Arm the gates for this clone: git config --local himmel.coderabbit true",
    ],
    installed,
    armed,
    manual: installed === "installed" ? ""
      : `${installed === "unknown" ? "Could not check from here." : "No CodeRabbit check on the last 10 PRs; a new install, a repo with no PRs or skipped reviews look the same."} Confirm the App is listed under the repo's Settings, Integrations, GitHub Apps (${CR_APP_URL}).`,
  };
}

type AccountOpts = { loginPath: string; serviceMode: boolean; env?: Env };
const SET_LOGIN = `bun ${join(import.meta.dir, "server.ts")} --set-login <user>`;

function account(o: AccountOpts) {
  try {
    const l = readLogin(o.loginPath, o.env);
    return { status: l ? "set" : "not-set", user: l?.user ?? null, create: !l && !o.serviceMode ? "ui" : "terminal", setLogin: SET_LOGIN };
  } catch { return { status: "unreadable", user: null, create: "terminal", setLogin: SET_LOGIN }; }
}

export async function setupState(o: SetupOpts & AccountOpts) {
  const ctx = ctxOf(o);
  return {
    account: account(o),
    keyringAbsent: (await keyringState(o.himmelRoot, o.env)) === "absent",
    secrets: entries.map((e) => ({ name: e.name, feature: e.feature ?? "", required: e.required ?? "", collect: e.collect, example: EXAMPLES[e.name] ?? "", ...secretState(e.name, ctx) })),
    commit: commitRules(o),
    testProject: confOf(o).JIRA_TEST_PROJECT?.trim() || null,
    choices: choices(o),
    coderabbit: await coderabbit(o),
    telegram: telegramGroups({ env: o.env, home: o.home }),
  };
}

export type RemoteOpts = { env: Env; script: string; cwd: string; timeoutMs: number; redact: <T>(v: T) => T };
type RemoteKind = "spawn" | "timeout" | "exit" | "parse";
const PART_STATES = new Set(["ok", "partial", "not set", "off", "skipped", "error"]);
const CALM_STATES = new Set(["ok", "off", "skipped"]);
const BOT_TOKEN_SHAPE = /\d{6,}:[A-Za-z0-9_-]{30,}/g;
const GUIDE_SHAPE = /^[A-Za-z0-9_./#-]{1,120}$/;
const unavailable = (kind: RemoteKind) => ({ unavailable: { kind } });
const remoteText = (v: unknown, max: number): string => (typeof v === "string" ? v.replace(/[\u0000-\u001f\u007f]+/g, " ").replace(BOT_TOKEN_SHAPE, REDACTED).slice(0, max) : "");

export async function remoteSetup(o: RemoteOpts): Promise<Record<string, unknown>> {
  let r;
  try { r = await runChild(["bash", o.script, "status", "--json"], { cwd: o.cwd, env: { ...o.env }, timeoutMs: o.timeoutMs }); }
  catch { return unavailable("spawn"); }
  if (r.timedOut) return unavailable("timeout");
  if (r.rc !== 0 && r.rc !== 3) return unavailable("exit");
  let doc: any;
  try { doc = JSON.parse(r.stdout); } catch { return unavailable("parse"); }
  if (!doc || !Array.isArray(doc.parts) || doc.parts.length === 0 || doc.parts.length > 12) return unavailable("parse");
  const parts: { part: number; name: string; state: string; detail: string; command: string | null; guide: string }[] = [];
  for (const p of doc.parts) {
    if (!p || !Number.isInteger(p.part) || p.part < 1 || p.part > 99 || typeof p.name !== "string" || !PART_STATES.has(p.state)) return unavailable("parse");
    parts.push({
      part: p.part, name: remoteText(p.name, 60), state: p.state, detail: remoteText(p.detail, 300),
      command: typeof p.command === "string" && p.command ? remoteText(p.command, 200) : null,
      guide: typeof p.guide === "string" && GUIDE_SHAPE.test(p.guide) ? p.guide : "",
    });
  }
  return o.redact({ parts, ok: parts.every((p) => CALM_STATES.has(p.state)) });
}

export type VerifyOpts = { env: Env; doctor: string; cwd: string; timeoutMs: number; redact: <T>(v: T) => T };
type Sev = "OK" | "INFO" | "WARN" | "FAIL";

export async function verifyDoctor(o: VerifyOpts): Promise<Record<string, unknown>> {
  const stateDir = mkdtempSync(join(tmpdir(), "himmel-verify-"));
  try {
    const r = await runChild(["bash", o.doctor, "--json", "--no-color"], { cwd: o.cwd, env: { ...o.env, HIMMEL_DOCTOR_STATE_DIR: stateDir }, timeoutMs: o.timeoutMs });
    if (r.timedOut) return { state: "timeout", error: `the doctor did not finish within ${Math.round(o.timeoutMs / 1000)} s; run it in your terminal: bash scripts/himmel-doctor.sh` };
    const count = { OK: 0, INFO: 0, WARN: 0, FAIL: 0 };
    const findings: { sev: Sev; id: string; msg: string; remedy: string }[] = [];
    let unread = 0;
    for (const line of r.stdout.split("\n")) {
      if (!line.trim()) continue;
      let row: any;
      try { row = JSON.parse(line); } catch { unread++; continue; }
      if (!row || typeof row.id !== "string" || !(row.sev in count)) { unread++; continue; }
      count[row.sev as Sev]++;
      if (row.sev === "WARN" || row.sev === "FAIL") findings.push({ sev: row.sev, id: row.id, msg: String(row.msg ?? ""), remedy: String(row.remedy ?? "") });
    }
    const sum = /^Summary: (\d+) FAIL\s+(\d+) WARN\s+(\d+) INFO/m.exec(r.stderr);
    const finished = unread === 0 && !!sum && [count.FAIL, count.WARN, count.INFO].every((n, i) => n === Number(sum[i + 1])) && r.rc === (count.FAIL > 0 ? 1 : 0);
    const needs = /^himmel-doctor: --json (needs .+)$/m.exec(r.stderr);
    if (needs) return o.redact({ state: "error", error: `the doctor ${needs[1]}` });
    if (!finished) return { state: "error", error: `the doctor did not finish its report (exit ${r.rc}); run it in your terminal: bash scripts/himmel-doctor.sh` };
    findings.sort((a, b) => Number(b.sev === "FAIL") - Number(a.sev === "FAIL"));
    return o.redact({ state: "done", ok: count.OK, info: count.INFO, warn: count.WARN, fail: count.FAIL, findings });
  } finally { rmSync(stateDir, { recursive: true, force: true }); }
}

const fail = (status: number, error: string): SecretResult => ({ status, body: { error }, audit: null });

export function accountCreate(b: Record<string, unknown>, o: AccountOpts): SecretResult {
  if (o.serviceMode) return fail(403, `service mode: set the login with \`${SET_LOGIN}\` from your own terminal`);
  if (typeof b.user !== "string" || typeof b.password !== "string") return fail(400, "user and password required");
  const a = account(o);
  const exists = fail(409, `${LOGIN_EXISTS}; change it with \`${SET_LOGIN}\``);
  if (a.status === "unreadable") return fail(409, `the login file cannot be read, or the keyring is locked; set the login again with \`${SET_LOGIN}\``);
  if (a.status !== "not-set") return exists;
  try { writeLogin(o.loginPath, b.user, b.password, { createOnly: true, env: o.env }); }
  catch (err) {
    const msg = (err as Error).message;
    if (/^the (user name|password) must/.test(msg)) return fail(400, msg);
    if (msg === LOGIN_EXISTS) return exists;
    return { status: 500, body: { error: "internal error" }, audit: { action: "login.create", target: "ui-login", ok: false } };
  }
  return { status: 200, body: { status: "set", user: b.user }, audit: { action: "login.create", target: "ui-login", ok: true } };
}

export function secretWrite(b: Record<string, unknown>, o: SetupOpts & { serviceMode: boolean; session?: boolean }, list = entries): SecretResult {
  const e = list.find((x) => x.name === b.name);
  if (!e || e.collect !== "file") return fail(400, "not a secret this page can set");
  if (b.op !== "set" && b.op !== "remove") return fail(400, "op must be set or remove");
  const set = b.op === "set";
  if (set && typeof b.value !== "string") return fail(400, "value required");
  if (set && isRedactedSentinel(b.value as string)) return fail(400, "value required: a redacted placeholder is not a new value, so the stored one is kept");
  if (!set && b.value !== undefined) return fail(400, "remove takes no value");
  if (o.serviceMode && !o.session) return fail(403, "service mode: log in at /login to save a secret, or run `himmelctl ui` for a window that can");
  const action = set ? "secret.set" : "secret.remove";
  if (set) {
    const v = store.validate(e.name, b.value);
    if (!v.ok) return fail(400, `value failed rule "${v.rule}"`);
  }
  const ctx = ctxOf(o);
  try {
    if (set) store.write(e.name, b.value, ctx); else store.remove(e.name, ctx);
  } catch (err) {
    if (err instanceof store.SecretStoreError) return { status: 409, body: { error: err.message }, audit: { action, target: e.name, ok: false } };
    return { status: 500, body: { error: "internal error" }, audit: { action, target: e.name, ok: false } };
  }
  return { status: 200, body: { name: e.name, status: store.detect(e.name, ctx).status }, audit: { action, target: e.name, ok: true } };
}

const VAULT_TOKEN = "HIMMEL_VAULT_TOKEN";
const known = new Set([...savable, ...(manifest.stationSecrets as Entry[])].map((e) => e.name));
/** Names that Himmel, or another program for its own sign-in, takes from the environment. */
const TAKEN = /^(HIMMEL|TELEGRAM_|ANTHROPIC_|CLAUDE_|CODEX_|OPENAI_|OPENROUTER_|GEMINI_|GOOGLE_|GH_|GITHUB_|AWS_|NPM_|NODE_|HF_|DOCKER_|CLOUDSDK_|JIRA_|CONFLUENCE_|QMD_|BOAT_|SNYK_|SOCKET_|CODERABBIT_|NVIDIA_|OBSIDIAN_|OP_|(SLACK_BOT|HA)_TOKEN$|(LQ|ZAI|DASHSCOPE|OLLAMA)_API_KEY$)/;
/** A key under a name of the user's own: one that reads like a key, so that no setting of another program is stored as one. */
export const ownName = (name: string): boolean => /^[A-Z][A-Z0-9_]{0,56}_(KEY|TOKEN|SECRET|PASSWORD)$/.test(name) && !TAKEN.test(name) && !known.has(name);

/** Keys that belong to one address: for a project they are kept with its host, and the Jira commands send them nowhere else. */
export const SITE_KEYS = ["JIRA_API_TOKEN", "CONFLUENCE_API_TOKEN"];
export const projectKeyName = (name: string): boolean => ownName(name) || SITE_KEYS.includes(name);

type Home = Project & { gone?: boolean; site?: string };
function keyringWrite(name: string, value: unknown, o: SetupOpts, had = false, project?: Home): SecretResult {
  const root = project?.gone ? "/" : project?.path ?? o.himmelRoot, flags = project ? project.gone ? ["--kept-for", project.path] : ["--project"] : [], target = project ? `${name} (${project.name})` : name;
  const what = name === VAULT_TOKEN ? "the vault's token" : "this key";
  if (value !== null && (typeof value !== "string" || !/^\S+$/.test(value) || isRedactedSentinel(value))) return fail(400, `${what} is one word without spaces`);
  const no = (error: string): SecretResult => ({ status: 409, body: { error }, audit: { action: value === null ? "secret.remove" : "secret.set", target, ok: false } });
  if (!keyringUnlocked(o.himmelRoot, o.env)) return no(`${what} is kept only in the keyring, and the keyring is not open; unlock it, then try again`);
  const done = value === null ? removeSecret(root, name, o.env, flags) : putSecret(root, name, value as string, o.env, flags);
  if (!done) return no("the key store did not take the change; nothing was changed");
  return { status: 200, body: { name, ...(project?.gone ? { folder: project.path } : project ? { project: project.name } : {}), stored: value !== null, store: value === null ? null : "keyring", done: value === null ? "removed" : had ? "replaced" : "saved" }, audit: { action: value === null ? "secret.remove" : "secret.set", target, ok: true } };
}

function siteWrite(name: string, b: Record<string, unknown>, o: SetupOpts, held: string[], project: Home): SecretResult {
  const { site = "" } = project, save = b.value !== null;
  if (save && !site) return fail(409, "this project names no Jira of its own yet; save its address and its email first");
  if (save && b.site !== site) return fail(409, `this project names ${site} now, and the key would belong to it; look at the address again`);
  const key = keyringWrite(name, b.value, o, held.includes(name), project);
  if (key.status !== 200) return key;
  const at = keyringWrite(`${name}_SITE`, save ? site : null, o, false, project);
  if (at.status !== 200) {
    if (save) keyringWrite(name, null, o, false, project);
    return at;
  }
  return { ...key, body: { ...key.body, ...(save ? { site } : {}) } };
}

/** POST /api/config/key, after the page's password: one key saved (value) or removed (null). The answer says whether a key is stored and where, never its value. */
export function keyWrite(b: Record<string, unknown>, o: SetupOpts, held: string[], project?: Home): SecretResult {
  if (typeof b.name !== "string" || b.value === undefined) return fail(400, "name and value are needed");
  const gate = operatorCheck({ requireTty: false });
  if (!gate.ok) return fail(403, `a key is operator-only: ${gate.reasons.join("; ")}`);
  if (project && !projectKeyName(b.name)) return fail(400, "only the key for Jira or Confluence and a key under a name of your own can belong to one project");
  if (project && SITE_KEYS.includes(b.name)) return siteWrite(b.name, b, o, held, project);
  if (b.name === VAULT_TOKEN) return keyringWrite(b.name, b.value, o);
  if (ownName(b.name)) return keyringWrite(b.name, b.value, o, held.includes(b.name), project);
  if (!savable.some((e) => e.name === b.name)) return fail(400, known.has(b.name) || TAKEN.test(b.name) ? "Himmel or another program uses this name itself; take another one" : "a name has capital letters, digits and _, and ends in _KEY, _TOKEN, _SECRET or _PASSWORD");
  const change = b.value === null ? { name: b.name, op: "remove" } : { name: b.name, op: "set", value: b.value };
  const had = secretState(b.name, ctxOf(o)).stored;
  const r = secretWrite(change, { ...o, serviceMode: false }, savable);
  if (r.status !== 200) return r;
  const { stored, source } = secretState(b.name, ctxOf(o));
  return { ...r, body: { name: b.name, stored, store: source === "store" ? "file" : source, done: b.value === null ? "removed" : had ? "replaced" : "saved" } };
}
