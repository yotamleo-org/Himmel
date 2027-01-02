// The one list of all keys: GET /api/keys says which key is there, where it is kept and whether it works, POST /api/keys/test asks its service. No answer, error or file here holds a value or a part of one.
import { randomUUID } from "node:crypto";
import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import * as store from "../himmelctl/lib/secret-store.js";
import { inspectFull } from "../himmelctl/lib/luna-config.js";
import { bridgeKeysAsync, keyLayers, keyringNames, keyringProjects, resolveSecretsAsync } from "../lib/resolve-secrets.mjs";
import { check as operatorCheck } from "../himmelctl/lib/operator-gate.js";
import { readRoles } from "./api-roles-settings";
import { runChild } from "./lock";
import type { Project } from "./projects";
import { keptKey, projectJira, siteOf } from "../jira/src/project-jira";
import { confOf, ctxOf, ownName, projectKeyName, SITE_KEYS, type SetupOpts } from "./setup";

type Use = { kind: string; id: string; label: string };
type Ask = { url: string; headers?: Record<string, string>; no?: number[] } | Found;
type Side = { conf: Record<string, string | undefined>; held: Record<string, string> };
type Key = { name: string; service: string; label: string; usedBy: Use[]; getFrom: string; how: string; with?: string[]; ask?: (key: string, side: Side) => Ask; where?: string };
type Found = keyof typeof SAYS | number;
type Tested = { found: Found; tested: string };
export type KeyOpts = SetupOpts & { results: string; fetch: typeof fetch; now: () => number; keyTool: string };
type Answer = { status: number; body: Record<string, unknown> };

const ATLASSIAN = "https://id.atlassian.com/manage-profile/security/api-tokens";
const ATLASSIAN_HOW = "Sign in, press Create API token, give it a name, copy it once.";
const CREATE_HOW = "Sign in, create a new key, copy it once.";
const NOTES: Use = { kind: "model", id: "chat-notes", label: "Notes from your chats" };

const SAYS = {
  ok: ["yes", ""],
  refused: ["no", "% does not accept this key."],
  shape: ["no", "What is saved does not look like a key."],
  unread: ["unknown", "The key could not be read. Unlock the keyring, then test again."],
  unreached: ["unknown", "% could not be reached."],
  silent: ["unknown", "% does not let this key ask who it belongs to, so the test cannot tell."],
  email: ["unknown", "The email address that belongs to this key is missing. Save it first."],
  site: ["unknown", "The address of your Atlassian site is missing. Save it first."],
  foreign: ["unknown", "This test works only for a site at atlassian.net."],
  server: ["unknown", "You set a Firecrawl server of your own. This test asks only Firecrawl's server, so it is not run."],
} as const;
function say(found: Found, service: string) {
  const [works, why] = typeof found === "number" ? ["unknown", `% gave no clear answer (${found}).`] : SAYS[found];
  return { works, why: why.replace("%", service) };
}

const bearer = (url: string) => (key: string): Ask => ({ url, headers: { authorization: `Bearer ${key}` } });
const basic = (url: string, email: string | undefined, key: string): Ask =>
  email ? { url, headers: { authorization: `Basic ${Buffer.from(`${email}:${key}`).toString("base64")}` } } : "email";
const bot = (key: string): Ask => ({ url: `https://api.telegram.org/bot${key}/getMe`, no: [401, 404] });
const site = (path: string, own?: string) => (key: string, { conf, held }: Side): Ask => {
  let url: URL | null = null;
  try { url = new URL(path, conf.JIRA_BASE_URL); } catch { }
  if (!url) return "site";
  if (url.protocol !== "https:" || !url.hostname.endsWith(".atlassian.net")) return "foreign";
  return basic(url.href, (own && held[own]) || conf.JIRA_EMAIL, key);
};

const KEYS: Key[] = [
  { name: "TELEGRAM_BOT_TOKEN", service: "Telegram", label: "Key of your bot", usedBy: [{ kind: "bot", id: "telegram", label: "Your Telegram bot" }], getFrom: "https://t.me/BotFather", how: "Write /newbot to BotFather, answer its two questions, copy the key it sends.", ask: bot },
  { name: "TELEGRAM_MONITOR_BOT_TOKEN", service: "Telegram", label: "Key of the second bot", usedBy: [{ kind: "bot", id: "telegram-monitor", label: "The second bot for reports" }], getFrom: "https://t.me/BotFather", how: "Write /newbot to BotFather once more: this is never the key of your first bot.", ask: bot },
  { name: "JIRA_API_TOKEN", service: "Atlassian Jira", label: "API token for Jira", usedBy: [{ kind: "service", id: "jira", label: "Tickets in Jira" }], getFrom: ATLASSIAN, how: ATLASSIAN_HOW, ask: site("/rest/api/3/myself") },
  { name: "CONFLUENCE_API_TOKEN", service: "Atlassian Confluence", label: "API token for Confluence", usedBy: [{ kind: "service", id: "confluence", label: "Pages in Confluence" }], getFrom: ATLASSIAN, how: ATLASSIAN_HOW, with: ["CONFLUENCE_EMAIL"], ask: site("/wiki/rest/api/user/current", "CONFLUENCE_EMAIL") },
  { name: "FIRECRAWL_API_KEY", service: "Firecrawl", label: "Key for Firecrawl", usedBy: [{ kind: "reader", id: "firecrawl", label: "Web pages that other readers cannot open" }], getFrom: "https://www.firecrawl.dev/app/api-keys", how: CREATE_HOW, ask: bearer("https://api.firecrawl.dev/v1/team/credit-usage") },
  { name: "OPENROUTER_API_KEY", service: "OpenRouter", label: "Key for OpenRouter", usedBy: [{ kind: "model", id: "openrouter", label: "Models over OpenRouter" }], getFrom: "https://openrouter.ai/settings/keys", how: CREATE_HOW, ask: bearer("https://openrouter.ai/api/v1/key") },
  { name: "DEEPSEEK_API_KEY", service: "DeepSeek", label: "Key for DeepSeek", usedBy: [{ kind: "model", id: "deepseek", label: "DeepSeek in the terminal" }, NOTES], getFrom: "https://platform.deepseek.com/api_keys", how: CREATE_HOW, ask: bearer("https://api.deepseek.com/models") },
  { name: "ANTHROPIC_API_KEY", service: "Anthropic", label: "Key for the Claude API", usedBy: [NOTES], getFrom: "https://console.anthropic.com/settings/keys", how: CREATE_HOW, ask: (key) => ({ url: "https://api.anthropic.com/v1/models", headers: { "x-api-key": key, "anthropic-version": "2023-06-01" } }) },
  { name: "OPENAI_API_KEY", service: "OpenAI", label: "Key for the OpenAI API", usedBy: [NOTES], getFrom: "https://platform.openai.com/api-keys", how: CREATE_HOW, ask: bearer("https://api.openai.com/v1/models") },
  { name: "GOOGLE_HEALTH_REFRESH_TOKEN", service: "Google Health", label: "Sign-in for Google Health", usedBy: [{ kind: "service", id: "google-health", label: "Your health data in Luna" }], getFrom: "", how: "", where: "Google Health has a sign-in of its own. The guide docs/luna/google-health-connector-setup.md shows it." },
];
const IN_BRIDGE = ["TELEGRAM_BOT_TOKEN", "TELEGRAM_MONITOR_BOT_TOKEN"];
const inBridge = (k: { name: string }) => IN_BRIDGE.includes(k.name);

function results(file: string): Record<string, Tested> {
  let doc: Record<string, Tested>;
  try { doc = JSON.parse(readFileSync(file, "utf8")); } catch { return {}; }
  const sound = (t?: Tested) => !!t && ((Number.isInteger(t.found) && Number(t.found) >= 100 && Number(t.found) <= 599) || Object.hasOwn(SAYS, t.found)) && !Number.isNaN(Date.parse(t.tested));
  return Object.fromEntries(KEYS.filter((k) => sound(doc?.[k.name])).map((k) => [k.name, { found: doc[k.name].found, tested: new Date(doc[k.name].tested).toISOString() }]));
}
function keep(file: string, name: string, result: Tested | null): void {
  const doc = results(file);
  if (result) doc[name] = result; else delete doc[name];
  mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
  const next = `${file}.${randomUUID()}`;
  writeFileSync(next, `${JSON.stringify(doc)}\n`, { mode: 0o600, flag: "wx" });
  renameSync(next, file);
}
const asked = new Map<string, number>(), changes = new Map<string, number>();
const slotOf = (o: { results: string }, name: string) => `${o.results} ${name}`;
/** After a save the old result says nothing about the new key, nor does a test that still runs. */
export function forgetTest(o: { results: string }, name: string): void {
  const slot = slotOf(o, name);
  asked.delete(slot);
  changes.set(slot, (changes.get(slot) ?? 0) + 1);
  if (results(o.results)[name]) keep(o.results, name, null);
}

function chosenStore(): string {
  let named: unknown;
  try { named = (inspectFull().raw as { keys?: { store?: unknown } } | null)?.keys?.store; } catch { }
  return named === "1password" ? named : "keyring";
}

/** True when the protected setting names a Firecrawl server of your own, or cannot be read. */
function protectedFirecrawl(): boolean {
  try { return ((inspectFull().raw as { egress?: { firecrawl_base_url?: unknown } } | null)?.egress?.firecrawl_base_url ?? null) !== null; } catch { return true; }
}

const PLACES: Record<string, string> = { env: "environment", credentials: "environment", "live-env": "environment", dotenv: "file", store: "file", op: "1password" };

export async function keyList(o: KeyOpts, project?: Project): Promise<Record<string, unknown>> {
  const ctx = ctxOf(o), chosen = chosenStore();
  const [names, projectNames, { state, layers }, roles] = await Promise.all([keyringNames(o.himmelRoot, o.env), project ? keyringNames(project.path, o.env, undefined, ["--project"]) : [], keyLayers(o.himmelRoot, KEYS.filter((k) => !inBridge(k)).map((k) => k.name), o.env), readRoles(o.env)]);
  const jira = project ? projectJira(project.path) : null, site = siteOf(jira?.url ?? ""), namesJira = !!(jira?.url || jira?.email);
  const saved = project ? await resolveSecretsAsync(project.path, SITE_KEYS.filter((n) => projectNames.includes(n)), { ...o.env, ...Object.fromEntries(SITE_KEYS.map((n) => [n, ""])), CREDENTIALS_DIRECTORY: "" }, undefined, ["--project"]) : {};
  const before = results(o.results);
  const keys = KEYS.map(({ name, service, label, usedBy, getFrom, how, ask, where }) => {
    const held = inBridge({ name }) ? store.detect(name, ctx) : null;
    const layer = held ? held.status === "set" && held.source : layers[name];
    const kept = !layer || layer === "unset" ? null : PLACES[layer] ?? chosen;
    const there = kept ? true : state === "locked" ? null : false;
    const t = there ? before[name] : undefined;
    return {
      name, service, label, usedBy, there, kept, ...(t ? say(t.found, service) : { works: "unknown", why: "" }), tested: t?.tested ?? null, canTest: !!ask && there === true && kept !== "file", canSave: !where,
      where: where ?? (kept === "environment" ? "The program that started this page has set it, and that one wins over a saved key." : ""), getFrom, how,
    };
  });
  const perProject = keys.map((k) => {
    if (!SITE_KEYS.includes(k.name)) return { ...k, project: null, perProject: false };
    const there = projectNames.includes(k.name), savedFor = keptKey(saved[k.name]).site, more = { perProject: true, forAll: k.there === true, ...(project ? { site: site || null } : {}) };
    if (!project || (!namesJira && !there)) return { ...k, ...more, project: null };
    const moved = there && savedFor !== site;
    return {
      ...k, ...more, project: project.name, there, kept: there ? "keyring" : null, works: moved ? "no" : "unknown", tested: null, canTest: false, canSave: true, where: "",
      why: moved ? `It was saved for ${savedFor || "no address"}, and this project names ${site || "no address"} now. It is sent nowhere until you save it again.` : "",
    };
  });
  const accounts = ((roles.body.rows ?? []) as { account: string; configured: boolean | null }[]).filter((r) => r.configured).map(({ account }) => ({
    name: `account:${account.toLowerCase()}`, service: "Anthropic", label: `Key of paid account ${account}`, usedBy: [{ kind: "model", id: `api:${account}`, label: `Paid account ${account}` }],
    there: true, kept: "file", works: "unknown", tested: null, why: "", canTest: false, canSave: false, where: "A paid account keeps its key in a file of its own for now.", getFrom: "https://console.anthropic.com/settings/keys", how: CREATE_HOW,
  }));
  const mine = projectNames.filter(ownName), all = names.filter(ownName);
  const entry = (name: string, kept: string, of: string | null) => ({
    name, custom: true, project: of, perProject: true, forAll: all.includes(name), service: "", label: name, usedBy: [], there: true, kept, works: "unknown", tested: null, why: "", canTest: false, canSave: true, where: "", getFrom: "", how: "",
  });
  const own = [...mine.map((name) => entry(name, "keyring", project!.name)), ...all.filter((name) => !mine.includes(name)).map((name) => entry(name, chosen, null))];
  return { project: project?.name ?? null, store: chosen, storeState: state === "unlocked" ? "open" : state === "locked" ? "locked" : "absent", keys: [...perProject, ...accounts.map((k) => ({ ...k, project: null, perProject: false })), ...own] };
}

/** Keys of a project whose folder is gone or moved: nothing gets them any more, until they are saved again for the new folder. */
export async function lostKeys(env: KeyOpts["env"], isGone: (folder: string) => boolean): Promise<{ name: string; folder: string }[]> {
  const gone = (await keyringProjects(env)).filter(isGone);
  return (await Promise.all(gone.map(async (folder) => (await keyringNames("/", env, undefined, ["--kept-for", folder])).filter(projectKeyName).map((name) => ({ name, folder }))))).flat();
}

async function askService(k: Key, o: KeyOpts): Promise<Found> {
  if (k.name === "FIRECRAWL_API_KEY" && (protectedFirecrawl() || (await keyLayers(o.himmelRoot, ["FIRECRAWL_BASE_URL"], o.env)).layers.FIRECRAWL_BASE_URL !== "unset")) return "server";
  const held = await (inBridge(k) ? bridgeKeysAsync([k.name], o.env) : resolveSecretsAsync(o.himmelRoot, [k.name, ...(k.with ?? [])], o.env)) as Record<string, string>;
  const key = held[k.name];
  if (!key) return "unread";
  const shape = store.validate(k.name, key);
  if (!shape.ok && shape.rule !== "known-secret") return "shape";
  const ask = k.ask!(key, { conf: confOf(o), held });
  if (typeof ask !== "object") return ask;
  let r: Response;
  try { r = await o.fetch(ask.url, { headers: ask.headers, redirect: "manual", signal: AbortSignal.timeout(10_000) }); }
  catch { return "unreached"; }
  const signedIn = r.headers.get("x-seraph-loginreason") ?? "OK";
  if ((ask.no ?? [401]).includes(r.status) || (r.ok && signedIn !== "OK")) return "refused";
  if (r.ok) return "ok";
  return r.status === 403 ? "silent" : r.status;
}

export async function keyTest(b: Record<string, unknown>, o: KeyOpts): Promise<Answer> {
  const k = KEYS.find((x) => x.name === b.name && x.ask);
  if (!k) return { status: 400, body: { error: "no key that this page can test" } };
  const at = o.now(), slot = slotOf(o, k.name), before = changes.get(slot), wait = (asked.get(slot) ?? -Infinity) + 60_000 - at;
  if (wait > 0) return { status: 429, body: { error: `this key was tested just now; test it again in ${Math.ceil(wait / 1000)} s` } };
  asked.set(slot, at);
  const result: Tested = { found: await askService(k, o), tested: new Date(at).toISOString() };
  if (changes.get(slot) !== before) return { status: 409, body: { error: "this key was changed while it was tested; test it again" } };
  keep(o.results, k.name, result);
  return { status: 200, body: { name: k.name, ...say(result.found, k.service), tested: result.tested } };
}

export const TO_VAULT = /These keys of this computer are not in the vault yet and are copied there:(.*)/;
export const FROM_VAULT = /These keys have another value in the vault, which is taken; the one here is kept for 7 days:(.*)/;
export const ONLY_VAULT = /These keys of the vault are not on this computer yet and are copied here:(.*)/;
/** POST /api/keys/connect, after the page's password: `himmel-secrets connect`, whose question comes back as 428 with the names. */
export async function vaultConnect(b: Record<string, unknown>, o: KeyOpts): Promise<Answer> {
  const gate = operatorCheck({ requireTty: false });
  if (!gate.ok) return { status: 403, body: { error: `connecting a vault is operator-only: ${gate.reasons.join("; ")}` } };
  const chosen = chosenStore(), yes = b.confirmed === true;
  const r = await runChild(["bash", o.keyTool, "connect", ...(yes ? ["--yes"] : [])], { cwd: o.himmelRoot, env: o.env, timeoutMs: 180_000 });
  const names = (of: RegExp) => (of.exec(r.stdout)?.[1] ?? "").split(" ").filter(Boolean);
  const copy = names(TO_VAULT), replace = names(FROM_VAULT), fetch = names(ONLY_VAULT);
  if (r.rc === 0) return { status: 200, body: { store: chosen, copied: copy, taken: [...r.stdout.matchAll(/^took (\w+) from the vault$/gm)].map((m) => m[1]) } };
  if (!yes && copy.length + replace.length + fetch.length > 0) return { status: 428, body: { error: "keys are copied or replaced only after your yes", confirm: { copy, replace, fetch } } };
  const lines = r.stderr.trim().split("\n");
  const said = (lines.find((l) => /^himmel-secrets: \w+ says: /.test(l)) ?? lines.pop()!).replace(/^himmel-secrets: /, "");
  return { status: 409, body: { error: r.timedOut ? `${chosen} did not answer in time` : said || "the vault could not be connected" } };
}
