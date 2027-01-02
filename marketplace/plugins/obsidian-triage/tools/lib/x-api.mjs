/**
 * x-api.mjs: reads one post through X's own interface, for users who chose it.
 * Chosen means: config.json holds egress.x_api_posts_per_month, the most posts
 * that may be paid for in a month. Without it nothing here runs. Only the
 * number of the post and the user's own key go to X. Each request is one line
 * in state/x-api-ledger.jsonl beside config.json before it is sent; without that line,
 * or above the limit, it is not sent.
 */
import { spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { appendFileSync, existsSync, mkdirSync, readFileSync, realpathSync } from "node:fs";
import { createRequire } from "node:module";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { classifyVaultCorpus, clipFileEgressClear } from "./follow-web.mjs";

const OWN = fileURLToPath(new URL("../../../../../", import.meta.url));
/** Himmel's folder: the one this file stands in, or HIMMEL_REPO for an installed copy of the plugin. */
const ROOT = existsSync(join(OWN, "scripts/guardrails/egress-matrix-eval.mjs")) ? OWN : process.env.HIMMEL_REPO || OWN;
const X_SETTING = "X_API_BEARER_TOKEN";
const TIMEOUT_MS = 15000;
const FIELDS = "created_at,note_post,article_title,entities,attachments,public_metrics";

function configFile() {
  const home = join(ROOT, "scripts/lib/policy-home.cjs");
  return existsSync(home) ? createRequire(import.meta.url)(home).policyConfigPath() : join(homedir(), ".himmel", "config.json");
}

/** The monthly limit, or null while X's interface is not chosen. */
export function xApiLimit() {
  const file = configFile();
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

function refusal(vault, clip) {
  const corpus = classifyVaultCorpus(vault);
  if (corpus !== "luna-clippings" || !clipFileEgressClear(clip, realpathSync(join(vault, "Clippings")))) return "posts are not read through X's interface for this vault";
  if (!existsSync(join(ROOT, "scripts/guardrails/egress-matrix-eval.mjs"))) return "Himmel's folder is not found; set HIMMEL_REPO to it";
  const r = spawnSync(process.execPath, [join(ROOT, "scripts/guardrails/egress-matrix-eval.mjs"), corpus, "x-api", "enrichment"], { encoding: "utf8", timeout: 10000 });
  return r.status === 0 && r.stdout.split("\t")[0] === "conditional" ? null : "Himmel does not allow X's interface yet";
}

function book(id, limit) {
  const dir = join(dirname(configFile()), "state");
  const file = join(dir, "x-api-ledger.jsonl");
  const ts = new Date().toISOString();
  const write = (row) => appendFileSync(file, `${JSON.stringify(row)}\n`);
  const month = () => {
    const rows = (existsSync(file) ? readFileSync(file, "utf8") : "").split("\n").filter((l) => l.startsWith(`{"ts":"${ts.slice(0, 7)}`)).map((l) => JSON.parse(l));
    const back = new Set(rows.map((r) => r.unsent));
    return rows.filter((r) => r.n && !back.has(r.n)).map((r) => r.n);
  };
  if (month().length >= limit) return false;
  const n = randomUUID();
  mkdirSync(dir, { recursive: true });
  write({ ts, post: id, usd: 0.005, n });
  const place = month().indexOf(n);
  if (place >= 0 && place < limit) return true;
  write({ ts, unsent: n });
  return false;
}

function plainText(post) {
  const long = post.note_post?.text ? post.note_post : null;
  let text = long ? long.text : post.text || "";
  for (const u of (long || post).entities?.urls || []) text = text.replaceAll(u.url, u.expanded_url || u.url);
  return text.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
}

/**
 * One post in the shape the FxTwitter reader gives: { ok, tweet, error }.
 * final: asking again would be paid again and give nothing else.
 */
export async function readPostViaXApi(canon, vault, clip, limit) {
  const [, handle, id] = canon.match(/^https:\/\/x\.com\/([^/]+)\/status\/(\d+)/);
  const no = refusal(vault, clip);
  if (no) return { ok: false, error: no };
  const { resolveSecrets } = await import(pathToFileURL(join(ROOT, "scripts/lib/resolve-secrets.mjs")).href);
  const key = resolveSecrets(ROOT, [X_SETTING])[X_SETTING];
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
    const why = answer.errors?.[0]?.title || "no post";
    if (!answer.data) return { ok: false, error: `X's interface: ${why}`.slice(0, 80), ...(why === "Not Found Error" ? { final: "post_not_found" } : {}) };
    post = answer.data;
  } catch (e) {
    return { ok: false, error: `X's interface did not answer (${e.name})` };
  }
  if (post.article_title) return { ok: false, error: "articles are not read through X's interface yet", final: "article_not_read" };
  const n = post.public_metrics || {};
  const media = post.attachments?.media_keys || [];
  return { ok: true, tweet: {
    id, text: plainText(post), is_note_tweet: !!post.note_post, created_at: post.created_at,
    author: handle === "i" ? null : { screen_name: handle },
    replies: n.reply_count, retweets: n.repost_count, quotes: n.quote_count, likes: n.like_count, views: n.impression_count,
    ...(media.length ? { media: { all: media } } : {}),
  } };
}
