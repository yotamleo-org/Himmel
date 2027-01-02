// The one list of all keys: GET /api/keys says which key is there, where it is kept and whether it works, POST /api/keys/test asks its service. No answer, error or file here holds a value or a part of one.
import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import * as store from "../himmelctl/lib/secret-store.js";
import { inspectFull } from "../himmelctl/lib/luna-config.js";
import { bridgeKeysAsync, keyLayers, resolveSecretsAsync } from "../lib/resolve-secrets.mjs";
import { readRoles } from "./api-roles-settings";
import { confOf, ctxOf, type SetupOpts } from "./setup";

type Use = { kind: string; id: string; label: string };
type Ask = { url: string; headers?: Record<string, string>; no?: number[] } | { why: string };
type Side = { conf: Record<string, string | undefined>; held: Record<string, string> };
type Key = { name: string; service: string; label: string; usedBy: Use[]; getFrom: string; how: string; with?: string[]; ask?: (key: string, side: Side) => Ask; where?: string };
type Tested = { works: "yes" | "no" | "unknown"; tested: string | null; why: string };
export type KeyOpts = SetupOpts & { results: string; fetch: typeof fetch; now: () => number };
type Answer = { status: number; body: Record<string, unknown> };

const ATLASSIAN = "https://id.atlassian.com/manage-profile/security/api-tokens";
const ATLASSIAN_HOW = "Sign in, press Create API token, give it a name, copy it once.";
const CREATE_HOW = "Sign in, create a new key, copy it once.";
const NOTES: Use = { kind: "model", id: "chat-notes", label: "Notes from your chats" };

const bearer = (url: string) => (key: string): Ask => ({ url, headers: { authorization: `Bearer ${key}` } });
const basic = (url: string, email: string | undefined, key: string): Ask =>
  email ? { url, headers: { authorization: `Basic ${Buffer.from(`${email}:${key}`).toString("base64")}` } } : { why: "The email address that belongs to this key is missing. Save it first." };
const bot = (key: string): Ask => ({ url: `https://api.telegram.org/bot${key}/getMe`, no: [401, 404] });
const site = (path: string, own?: string) => (key: string, { conf, held }: Side): Ask => {
  let url: URL | null = null;
  try { url = new URL(path, conf.JIRA_BASE_URL); } catch { }
  if (!url) return { why: "The address of your Atlassian site is missing. Save it first." };
  if (url.protocol !== "https:" || !url.hostname.endsWith(".atlassian.net")) return { why: "This test works only for a site at atlassian.net." };
  return basic(url.href, (own && held[own]) || conf.JIRA_EMAIL, key);
};

const KEYS: Key[] = [
  { name: "TELEGRAM_BOT_TOKEN", service: "Telegram", label: "Key of your bot", usedBy: [{ kind: "bot", id: "telegram", label: "Your Telegram bot" }], getFrom: "https://t.me/BotFather", how: "Write /newbot to BotFather, answer its two questions, copy the key it sends.", ask: bot },
  { name: "TELEGRAM_MONITOR_BOT_TOKEN", service: "Telegram", label: "Key of the second bot", usedBy: [{ kind: "bot", id: "telegram-monitor", label: "The second bot for reports" }], getFrom: "https://t.me/BotFather", how: "Write /newbot to BotFather once more: this is never the key of your first bot.", ask: bot },
  { name: "JIRA_API_TOKEN", service: "Atlassian Jira", label: "API token for Jira", usedBy: [{ kind: "service", id: "jira", label: "Tickets in Jira" }], getFrom: ATLASSIAN, how: ATLASSIAN_HOW, ask: site("/rest/api/3/myself") },
  { name: "BITBUCKET_API_TOKEN", service: "Atlassian Bitbucket", label: "API token for Bitbucket", usedBy: [{ kind: "service", id: "bitbucket", label: "Code on Bitbucket" }], getFrom: ATLASSIAN, how: ATLASSIAN_HOW, with: ["BITBUCKET_EMAIL"], ask: (key, { held }) => basic("https://api.bitbucket.org/2.0/user", held.BITBUCKET_EMAIL, key) },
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
  try { const doc = JSON.parse(readFileSync(file, "utf8")); return doc && typeof doc === "object" && !Array.isArray(doc) ? doc : {}; } catch { return {}; }
}
function keep(file: string, name: string, result: Tested | null): void {
  const doc = results(file);
  if (result) doc[name] = result; else delete doc[name];
  mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
  writeFileSync(`${file}.new`, `${JSON.stringify(doc)}\n`, { mode: 0o600 });
  renameSync(`${file}.new`, file);
}
/** After a save the old result says nothing about the new key. */
export const forgetTest = (o: { results: string }, name: string): void => { if (results(o.results)[name]) keep(o.results, name, null); };

const PLACES: Record<string, string> = { env: "environment", credentials: "environment", "live-env": "environment", dotenv: "file", store: "file" };

export async function keyList(o: KeyOpts): Promise<Record<string, unknown>> {
  const ctx = ctxOf(o), chosen = (inspectFull().raw as { keys?: { store?: string } })?.keys?.store ?? "keyring";
  const [{ state, layers }, roles] = await Promise.all([keyLayers(o.himmelRoot, KEYS.filter((k) => !inBridge(k)).map((k) => k.name), o.env), readRoles(o.env)]);
  const before = results(o.results);
  const keys = KEYS.map(({ name, service, label, usedBy, getFrom, how, ask, where }) => {
    const layer = inBridge({ name }) ? store.detect(name, ctx).source : layers[name];
    const kept = !layer || layer === "unset" ? null : PLACES[layer] ?? chosen;
    const there = kept ? true : state === "locked" ? null : false;
    const t = (there && before[name]) || { works: "unknown", tested: null, why: "" };
    return {
      name, service, label, usedBy, there, kept, works: t.works, tested: t.tested, why: t.why, canTest: !!ask && there === true && kept !== "file", canSave: !where,
      where: where ?? (kept === "environment" ? "The program that started this page has set it, and that one wins over a saved key." : ""), getFrom, how,
    };
  });
  const accounts = ((roles.body.rows ?? []) as { account: string; configured: boolean | null }[]).filter((r) => r.configured).map(({ account }) => ({
    name: `account:${account.toLowerCase()}`, service: "Anthropic", label: `Key of paid account ${account}`, usedBy: [{ kind: "model", id: `api:${account}`, label: `Paid account ${account}` }],
    there: true, kept: "file", works: "unknown", tested: null, why: "", canTest: false, canSave: false, where: "A paid account keeps its key in a file of its own for now.", getFrom: "https://console.anthropic.com/settings/keys", how: CREATE_HOW,
  }));
  return { store: chosen, storeState: state === "unlocked" ? "open" : state === "locked" ? "locked" : "absent", keys: [...keys, ...accounts] };
}

async function askService(k: Key, o: KeyOpts): Promise<Omit<Tested, "tested">> {
  const unknown = (why: string) => ({ works: "unknown" as const, why });
  const held = await (inBridge(k) ? bridgeKeysAsync([k.name], o.env) : resolveSecretsAsync(o.himmelRoot, [k.name, ...(k.with ?? [])], o.env)) as Record<string, string>;
  const key = held[k.name];
  if (!key) return unknown("The key could not be read. Unlock the keyring, then test again.");
  if (!store.validate(k.name, key).ok) return { works: "no", why: "What is saved does not look like a key." };
  const ask = k.ask!(key, { conf: confOf(o), held });
  if ("why" in ask) return unknown(ask.why);
  let r: Response;
  try { r = await o.fetch(ask.url, { headers: ask.headers, redirect: "manual", signal: AbortSignal.timeout(10_000) }); }
  catch { return unknown(`${k.service} could not be reached.`); }
  const signedIn = r.headers.get("x-seraph-loginreason") ?? "OK";
  if ((ask.no ?? [401]).includes(r.status) || (r.ok && signedIn !== "OK")) return { works: "no", why: `${k.service} does not accept this key.` };
  if (r.ok) return { works: "yes", why: "" };
  return unknown(r.status === 403 ? `${k.service} does not let this key ask who it belongs to, so the test cannot tell.` : `${k.service} gave no clear answer (${r.status}).`);
}

const asked = new Map<string, number>();
export async function keyTest(b: Record<string, unknown>, o: KeyOpts): Promise<Answer> {
  const k = KEYS.find((x) => x.name === b.name && x.ask);
  if (!k) return { status: 400, body: { error: "no key that this page can test" } };
  const at = o.now(), slot = `${o.results} ${k.name}`, wait = (asked.get(slot) ?? -Infinity) + 60_000 - at;
  if (wait > 0) return { status: 429, body: { error: `this key was tested just now; test it again in ${Math.ceil(wait / 1000)} s` } };
  asked.set(slot, at);
  const result: Tested = { ...(await askService(k, o)), tested: new Date(at).toISOString() };
  keep(o.results, k.name, result);
  return { status: 200, body: { name: k.name, ...result } };
}
