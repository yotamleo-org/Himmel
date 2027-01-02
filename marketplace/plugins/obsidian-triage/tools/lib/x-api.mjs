/**
 * x-api.mjs: reads one post through X's own interface, for users who chose it.
 * Chosen means: config.json holds egress.x_api_posts_per_month, the most posts
 * that may be paid for in a month. Without it nothing here runs. Only the
 * number of the post and the user's own key go to X. Each request is one line
 * in ~/.himmel/state/x-api-ledger.jsonl before it is sent; without that line,
 * or above the limit, it is not sent.
 */
import { spawnSync } from "node:child_process";
import { appendFileSync, existsSync, mkdirSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { homedir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { classifyVaultCorpus } from "./follow-web.mjs";

const ROOT = fileURLToPath(new URL("../../../../../", import.meta.url));
const KEY = "X_API_BEARER_TOKEN";
const TIMEOUT_MS = 15000;
const FIELDS = "created_at,note_post,article_title,entities,attachments,public_metrics";

/** The monthly limit, or null while X's interface is not chosen. */
export function xApiLimit() {
  const home = join(ROOT, "scripts/lib/policy-home.cjs");
  const file = existsSync(home) ? createRequire(import.meta.url)(home).policyConfigPath() : join(homedir(), ".himmel", "config.json");
  let text;
  try {
    text = readFileSync(file, "utf8");
  } catch (e) {
    if (e.code === "ENOENT") return null;
    throw e;
  }
  const limit = JSON.parse(text).egress?.x_api_posts_per_month;
  if (limit === undefined) return null;
  if (!Number.isInteger(limit) || limit < 1) throw new Error("egress.x_api_posts_per_month in config.json must be a whole number from 1");
  return limit;
}

function refusal(vault) {
  const corpus = classifyVaultCorpus(vault);
  if (corpus !== "luna-clippings") return "posts are not read through X's interface for this vault";
  const r = spawnSync(process.execPath, [join(ROOT, "scripts/guardrails/egress-matrix-eval.mjs"), corpus, "x-api", "enrichment"], { encoding: "utf8", timeout: 10000 });
  return r.status === 0 && r.stdout.split("\t")[0] === "conditional" ? null : "Himmel does not allow X's interface yet";
}

function book(id, limit) {
  const dir = join(homedir(), ".himmel", "state");
  const file = join(dir, "x-api-ledger.jsonl");
  const ts = new Date().toISOString();
  let lines = "";
  try {
    lines = readFileSync(file, "utf8");
  } catch (e) {
    if (e.code !== "ENOENT") throw e;
  }
  const used = lines.split("\n").filter((l) => l.startsWith(`{"ts":"${ts.slice(0, 7)}`)).length;
  if (used >= limit) return false;
  mkdirSync(dir, { recursive: true });
  appendFileSync(file, `${JSON.stringify({ ts, post: id, usd: 0.005 })}\n`);
  return true;
}

function plainText(post) {
  const long = post.note_post?.text ? post.note_post : null;
  let text = long ? long.text : post.text || "";
  for (const u of (long || post).entities?.urls || []) text = text.replaceAll(u.url, u.expanded_url || u.url);
  return text.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
}

/** One post in the shape the FxTwitter reader gives: { ok, tweet, error }. */
export async function readPostViaXApi(canon, vault, limit) {
  const [, handle, id] = canon.match(/^https:\/\/x\.com\/([^/]+)\/status\/(\d+)/);
  const no = refusal(vault);
  if (no) return { ok: false, error: no };
  const { resolveSecrets } = await import(new URL("scripts/lib/resolve-secrets.mjs", `file://${ROOT}`).href);
  const key = resolveSecrets(ROOT, [KEY])[KEY];
  if (!key) return { ok: false, error: "the key for X's interface is missing" };
  try {
    if (!book(id, limit)) return { ok: false, error: `the limit of ${limit} posts a month is reached` };
  } catch (e) {
    return { ok: false, error: `the spending could not be written down (${e.code || e.message})` };
  }
  let post;
  try {
    const r = await fetch(`https://api.x.com/2/tweets/${id}?post.fields=${FIELDS}`, {
      headers: { Authorization: `Bearer ${key}` }, redirect: "error", signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (!r.ok) return { ok: false, error: `X's interface answered ${r.status}` };
    const answer = await r.json();
    if (!answer.data) return { ok: false, error: `X's interface: ${answer.errors?.[0]?.title || "no post"}`.slice(0, 80) };
    post = answer.data;
  } catch (e) {
    return { ok: false, error: `X's interface did not answer (${e.name})` };
  }
  if (post.article_title) return { ok: false, error: "articles are not read through X's interface yet" };
  const n = post.public_metrics || {};
  const media = post.attachments?.media_keys || [];
  return { ok: true, tweet: {
    id, text: plainText(post), is_note_tweet: !!post.note_post, created_at: post.created_at,
    author: handle === "i" ? null : { screen_name: handle },
    replies: n.reply_count, retweets: n.repost_count, quotes: n.quote_count, likes: n.like_count, views: n.impression_count,
    ...(media.length ? { media: { all: media } } : {}),
  } };
}
