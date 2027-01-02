#!/usr/bin/env node
/**
 * fxtwitter-enrich.mjs — browser-free X-clip enricher via api.fxtwitter.com.
 *
 * For every clip in <vault>/Clippings/ with:
 *   - processed: true (Stage-4 enrichment runs ONLY on triaged clips)
 *   - source: https://x.com/<user>/status/<id> (or twitter.com)
 *   - no existing enriched_at: marker
 *
 * fetch https://api.fxtwitter.com/<user>/status/<id>, add frontmatter markers,
 * and (for X Articles + quote tweets) append a "## Crawled content" body
 * section. Plain tweets and long ("note") tweets are frontmatter-only
 * enrichments — the body already has the raw text from the clip-body harvest.
 *
 * A quote tweet gets BOTH — its own text body-filled into
 * "## The Idea" (when the clip body is thin) AND the quoted post under
 * "## Crawled content". The chooser used to be exclusive, so any tweet with
 * a quote recorded only the QUOTED author's words.
 *
 * G-3 invariant: existing body sections must be byte-identical post-write.
 * Only sections may be added: "## Crawled content" (article, quoted posts with
 * their threads), "## Thread", "## In reply to", "## Linked posts",
 * "## Author's comments" and "## Best comments".
 * Frontmatter mutation is whitelisted to the keys listed in FM_KEYS below.
 * YAML parse-validate post-write; revert to baseline on parse failure.
 * Scoped exception: the backfill re-triage reset (body-fill on an
 * already-processed clip) deliberately mutates the body beyond a single
 * section-add — it strips the triage-authored "## Promotion candidate"
 * section and clears processed:/triaged_at:. On that path the single-
 * section-add identity is skipped; the write-matches-intended-newBody check
 * and YAML parse-validate still guard it.
 *
 * Idempotent: re-runs skip clips with enriched_at: already present.
 *
 * Usage:
 *   bun fxtwitter-enrich.mjs --vault <path> [--limit N] [--dry-run]
 *                            [--reflag] [--reenrich-quote-only]
 *
 * Exit codes:
 *   0 — run completed, no clip failed (partial/skipped alone still exit 0)
 *   1 — bad usage
 *   3 — run completed but at least one clip failed (distinct
 *       from 0 so a caller gating on exit code sees a 100%-failure run)
 */
import { existsSync, readFileSync, writeFileSync, readdirSync } from "node:fs";
import { join, relative, sep, dirname } from "node:path";
import { homedir } from "node:os";
import { fileURLToPath } from "node:url";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { listClipFiles } from "./lib/clip-lookup.mjs";
import { fmScalar, frontmatterBounds } from "./lib/frontmatter.mjs";
import { replaceIfUnchanged, trackClipWrite, undoClipWrite } from "./lib/clip-queue.mjs";
import { loadSources, noteOff } from "./lib/clip-settings.mjs";
import { cutTitle } from "./lib/telegram-clip.mjs";
import { readPostViaXApi, xApiLimit } from "./lib/x-api.mjs";

const TODAY = new Date().toISOString().slice(0, 10);
const RATE_LIMIT_MS = 1000;
const FETCH_TIMEOUT_MS = 15000;
const FXT_BASE = "https://api.fxtwitter.com";
const THREAD_MAX_TRIES = 3;
export const THREAD_MAX_LINKED_REPLIES = 5;
const SCRAPLING_PY = join(homedir(), ".himmel", "scrapling-venv", "bin", "python");
const SCRAPLING_TIMEOUT_MS = 90000;
const THREAD_SECTION_RE = /\n## Thread\n<!-- fxtwitter thread -->[\s\S]*?(?=\n## |\s*$)/;
const FM_KEYS = [
  "enriched_at",
  "enrichment_source",
  "tweet_stats",
  "tweet_is_note",
  "tweet_is_article",
  "tweet_has_quote",
  "enrichment_left_out",
  "enrichment_status",
  "needs_thread",
  "tweet_is_reply",
  "tweet_reply_to",
  "follow_truncated",
  "last_error",
  "author",
  "title",
  "harvest_flag",
  "harvest_flag_detail",
  "article_recovery",
  "enrichment_state",
  "terminal_reason",
  "thread_tries",
  "thread_checked_at",
];

const RESET_FM_KEYS = ["processed", "triaged_at"];

const PROMOTION_SECTION_RE = /\n## Promotion candidate\n<!-- triage (?:(?!-->)[\s\S])*?-->[\s\S]*?(?=\n## |\s*$)/;

const QUOTE_SECTION_RE = /\n## Crawled content\n<!-- enriched \d{4}-\d{2}-\d{2} via fxtwitter \(quote-context\) -->[\s\S]*?(?=\n## |\s*$)/;

function usage(code = 1) {
  const out = code === 0 ? console.log : console.error;
  out("Usage: fxtwitter-enrich.mjs --vault <path> [--limit N] [--dry-run] [--reflag] [--reenrich-quote-only]");
  out("");
  out("Enrich X clips via api.fxtwitter.com (no browser, no auth).");
  out("--reflag: backfill the needs_thread signal onto already-enriched X clips");
  out("          (fetch + re-evaluate; writes ONLY needs_thread, no body change).");
  out("--reenrich-quote-only: backfill clips already enriched by fxtwitter that have");
  out("          tweet_has_quote: true but NO `## The Idea` — the old");
  out("          chooser dropped the clipped author's own text. Re-fetches, adds");
  out("          `## The Idea`, and replaces the stale quote-context section.");
  out("--recover-articles: replace pre-fix X Article sections in the active, _evidence/ and");
  out("          _done/ pools with a render that keeps links and embeds. Dry run unless --apply.");
  out("--dry-run: no network, no writes. Runs the js-yaml import and YAML parse-validate");
  out("          on the frontmatter a real run would write, and reports their failures;");
  out("          the G-3 body checks and the fetched content are NOT exercised.");
  out("Only clips with `processed: true` are enriched.");
  process.exit(code);
}

function parseArgs(argv) {
  const out = { vault: null, limit: 0, dryRun: false, reflag: false, reenrichQuoteOnly: false, recoverArticles: false, apply: false };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--vault") out.vault = argv[++i];
    else if (a === "--limit") out.limit = parseInt(argv[++i] || "0", 10) || 0;
    else if (a === "--dry-run") out.dryRun = true;
    else if (a === "--reflag") out.reflag = true;
    else if (a === "--reenrich-quote-only") out.reenrichQuoteOnly = true;
    else if (a === "--recover-articles") out.recoverArticles = true;
    else if (a === "--apply") out.apply = true;
    else if (a === "-h" || a === "--help") usage(0);
    else {
      console.error(`unknown arg: ${a}`);
      usage(1);
    }
  }
  if (!out.vault) usage(1);
  if (out.apply && !out.recoverArticles) usage(1);
  if (out.dryRun) out.apply = false;
  if (out.reflag && out.reenrichQuoteOnly) {
    console.error("--reflag and --reenrich-quote-only are separate backfills; run them one at a time");
    usage(1);
  }
  return out;
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function sha256(s) {
  return createHash("sha256").update(s).digest("hex");
}

/**
 * Glob Clippings/*.md + one-level subfolders. Same layout as the other enrichers.
 */
function findClips(vault) {
  const root = join(vault, "Clippings");
  if (!existsSync(root)) {
    console.error(`fxt-enrich: no Clippings/ dir at ${root}`);
    return [];
  }
  const out = [];
  for (const e of readdirSync(root, { withFileTypes: true })) {
    if (e.isFile() && e.name.endsWith(".md")) {
      out.push(join(root, e.name));
    } else if (e.isDirectory()) {
      const sub = join(root, e.name);
      try {
        for (const s of readdirSync(sub, { withFileTypes: true })) {
          if (s.isFile() && s.name.endsWith(".md")) out.push(join(sub, s.name));
        }
      } catch {
      }
    }
  }
  return out.sort();
}

/**
 * Parse top-level frontmatter. Minimal
 * YAML-ish, top-level key: value only, CRLF normalized on read.
 */
function parseFrontmatter(text) {
  const normalized = text.includes("\r\n") ? text.replace(/\r\n/g, "\n") : text;
  if (!normalized.startsWith("---\n")) return { fm: null, fmRaw: "", body: normalized, present: false };
  const end = normalized.indexOf("\n---\n", 4);
  if (end < 0) return { fm: null, fmRaw: "", body: normalized, present: false };
  const fmRaw = normalized.slice(4, end);
  const body = normalized.slice(end + 5);
  const fm = {};
  for (const line of fmRaw.split("\n")) {
    const m = line.match(/^([a-zA-Z_][a-zA-Z0-9_]*):(.*)$/);
    if (m) fm[m[1]] = m[2].trim();
  }
  return { fm, fmRaw, body, present: true };
}

/**
 * Return true when a tweet clip body carries no real tweet text.
 *
 * A body is "thin" when:
 *   - The `## The Idea` section (if present) contains no meaningful lines
 *     (blank, image, template-italic, or bare URL lines are not meaningful).
 *   - The prose between the H1 title and the first `## ` heading is empty or
 *     only the source URL.
 *
 * Used by body-fill enrichment to decide whether to populate `## The Idea`.
 *
 * @param {string} body - the clip body (text after the frontmatter `---`).
 * @returns {boolean}
 */
export function isThinTweetBody(body) {
  const ideaMatch = body.match(/^## The Idea\s*$/m);
  if (ideaMatch) {
    const after = body.slice(ideaMatch.index + ideaMatch[0].length);
    const next = after.search(/^## /m);
    const section = (next < 0 ? after : after.slice(0, next));
    const meaningful = section.split("\n").map((l) => l.trim())
      .filter((l) => l && !/^!\[/.test(l) && !/^\*\(.*\)\*$/.test(l) && !/^https?:\/\/\S+$/.test(l));
    if (meaningful.length > 0) return false;
  }
  const firstH2 = body.search(/^## /m);
  const head = (firstH2 < 0 ? body : body.slice(0, firstH2));
  const prose = head.split("\n").map((l) => l.trim())
    .filter((l) => l && !l.startsWith("# ") && !/^https?:\/\/\S+$/.test(l));
  return prose.length === 0;
}

const lacksPost = (body, { justSaved }) => justSaved || isThinTweetBody(body);

function alreadyEnriched(fmRaw) {
  return /^enriched_at:\s*\S/m.test(fmRaw);
}

/**
 * Return true when a clip is a pre-fix quote-only casualty: enriched
 * by fxtwitter, the tweet carried a quote, the clip still has no
 * `## The Idea`, AND the body carries no real tweet text of its own — i.e. it
 * recorded the QUOTED author's words and dropped the clipped author's own. A
 * clip with no `## The Idea` that already has the author's own prose
 * elsewhere (a different heading, or plain prose before the first `## `) was
 * never a casualty of the old exclusive chooser — body-filling it would
 * duplicate text it already has, so `isThinTweetBody` gates it out. The
 * --reenrich-quote-only backfill targets exactly the casualties; every other
 * clip is skipped under that switch.
 *
 * A clip carrying `last_error: quote_only_no_own_text` is also
 * excluded: a prior re-enrich already found the author added no text of
 * their own, so there is nothing left to body-fill and re-fetching it again
 * would only repeat that same no-op-ish rewrite.
 *
 * @param {string} fmRaw - raw frontmatter text.
 * @param {string} body  - the clip body.
 * @returns {boolean}
 */
export function isQuoteOnlyClip(fmRaw, body) {
  if (!/^enrichment_source:\s*"?fxtwitter"?\s*$/m.test(fmRaw)) return false;
  if (!/^tweet_has_quote:\s*"?true"?\s*$/m.test(fmRaw)) return false;
  if (/^last_error:\s*"?quote_only_no_own_text"?\s*$/m.test(fmRaw)) return false;
  if (/^## The Idea\s*$/m.test(body)) return false;
  return isThinTweetBody(body);
}

function isProcessed(fm) {
  const v = (fm.processed || "").toLowerCase().replace(/^"|"$/g, "");
  return v === "true";
}

function isXSource(sourceVal) {
  if (!sourceVal) return false;
  const s = sourceVal.trim().replace(/^"|"$/g, "");
  return /^https?:\/\/(www\.|mobile\.)?(x|twitter)\.com\/[^/]+\/status\/\d+/.test(s);
}

function fxtOff(vault, fm) {
  return noteOff(vault, fm) || (xApiLimit() === null ? null : "posts are read through X's own interface, and this step has none");
}

/**
 * Canonicalisation: strip mobile./www.,
 * map twitter.com → x.com, drop query/fragment, keep just /user/status/id.
 */
function canonicalXUrl(sourceVal) {
  const s = sourceVal.trim().replace(/^"|"$/g, "");
  const m = s.match(/^https?:\/\/(?:www\.|mobile\.)?(?:x|twitter)\.com(\/[^/]+\/status\/\d+)/);
  if (!m) return null;
  return `https://x.com${m[1]}`;
}

function fxtUrlFor(canonical) {
  const m = canonical.match(/^https:\/\/x\.com(\/[^/]+\/status\/\d+)/);
  if (!m) return null;
  return `${FXT_BASE}${m[1]}`;
}

/**
 * Read the answers below a post (/2/conversation/<id>, keyless). Returns
 * { ok, replies, error }; replies come most liked first, the author's too.
 */
async function fetchFxtReplies(id) {
  const inTest = process.env.FXT_FIXTURE || process.env.FXT_FIXTURE_DIR || process.env.FXT_THREAD_FIXTURE || process.env.FXT_THREAD_FIXTURE_DIR;
  const dir = process.env.FXT_CONVERSATION_FIXTURE_DIR;
  try {
    let data;
    if (dir || inTest) {
      data = JSON.parse(readFileSync(join(dir || "", `${id}.json`), "utf-8"));
    } else {
      const r = await fetch(`${FXT_BASE}/2/conversation/${id}`, {
        headers: { Accept: "application/json", "User-Agent": "fxtwitter-enrich/1.0" },
        signal: AbortSignal.timeout(FETCH_TIMEOUT_MS),
      });
      if (!r.ok) return { ok: false, error: `http_${r.status}` };
      data = await r.json();
    }
    if (data.code !== 200) return { ok: false, error: `api_${data.code}` };
    return { ok: true, replies: Array.isArray(data.replies) ? data.replies : [] };
  } catch (e) {
    return { ok: false, error: `fetch_err: ${(e.message || String(e)).slice(0, 80)}` };
  }
}

function fxtThreadUrlFor(canonical) {
  const m = canonical.match(/^https:\/\/x\.com\/[^/]+\/status\/(\d+)/);
  if (!m) return null;
  return `${FXT_BASE}/2/thread/${m[1]}`;
}

/**
 * Fetch the fxtwitter JSON. Returns { ok, tweet, error }.
 */
async function fetchFxt(url) {
  const fixtureFile = process.env.FXT_FIXTURE_DIR
    ? join(process.env.FXT_FIXTURE_DIR, ((url.match(/(\d+)$/) || [])[1] || "none") + ".json")
    : process.env.FXT_FIXTURE;
  if (fixtureFile) {
    try {
      const data = JSON.parse(readFileSync(fixtureFile, "utf-8"));
      if (data.code !== 200 || !data.tweet) return { ok: false, error: `api_${data.code}` };
      return { ok: true, tweet: data.tweet };
    } catch (e) { return { ok: false, error: `fixture_err: ${e.message}` }; }
  }
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), FETCH_TIMEOUT_MS);
  try {
    const r = await fetch(url, {
      headers: { Accept: "application/json", "User-Agent": "fxtwitter-enrich/1.0" },
      signal: ctrl.signal,
    });
    if (!r.ok) return { ok: false, error: `http_${r.status}` };
    const data = await r.json();
    if (data.code !== 200 || !data.tweet) {
      return { ok: false, error: `api_${data.code || "unknown"}_${data.message || ""}`.slice(0, 80) };
    }
    return { ok: true, tweet: data.tweet };
  } catch (e) {
    return { ok: false, error: `fetch_err: ${(e.message || String(e)).slice(0, 80)}` };
  } finally {
    clearTimeout(t);
  }
}

/**
 * Fetch the fxtwitter self-thread JSON (/2/thread/<id>, keyless). Returns
 * { ok, thread, error }. `thread` is an array of posts (possibly the single
 * status itself), or null when fxtwitter found no thread for this id — that
 * is NOT an error, just "no thread".
 */
async function fetchFxtThread(url) {
  const statusId = (url.match(/(\d+)$/) || [])[1] || "none";
  const fixture = process.env.FXT_THREAD_FIXTURE ||
    (process.env.FXT_THREAD_FIXTURE_DIR ? join(process.env.FXT_THREAD_FIXTURE_DIR, statusId + ".json") : null);
  if (fixture) {
    try {
      const data = JSON.parse(readFileSync(fixture, "utf-8"));
      if (data.code !== 200) return { ok: false, error: `api_${data.code}` };
      return { ok: true, thread: data.thread ?? null, status: data.status ?? null };
    } catch (e) { return { ok: false, error: `fixture_err: ${e.message}` }; }
  }
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), FETCH_TIMEOUT_MS);
  try {
    const r = await fetch(url, {
      headers: { Accept: "application/json", "User-Agent": "fxtwitter-enrich/1.0" },
      signal: ctrl.signal,
    });
    const data = r.ok ? await r.json() : await r.json().catch(() => null);
    if (!r.ok && data?.code !== r.status) return { ok: false, error: `http_${r.status}` };
    if (data.code !== 200) {
      return { ok: false, error: `api_${data.code || "unknown"}_${data.message || ""}`.slice(0, 80) };
    }
    return { ok: true, thread: data.thread ?? null, status: data.status ?? null };
  } catch (e) {
    return { ok: false, error: `fetch_err: ${(e.message || String(e)).slice(0, 80)}` };
  } finally {
    clearTimeout(t);
  }
}

/**
 * True when the thread array carries more than one post by screenName.
 * Pure + side-effect free.
 */
function threadHasMultipleByAuthor(thread, screenName) {
  if (!Array.isArray(thread) || !screenName) return false;
  const count = thread.filter((p) => p && p.author && p.author.screen_name === screenName).length;
  return count > 1;
}

/**
 * detectThreadSignal, extended with a fallback network check for unmarked self-threads:
 * a corporate/launch self-thread often carries no text signal at all on
 * post 1 (no n/N counter, no 🧵, no reply-pointer) — replies > 0 is the only
 * hint. When the text heuristic misses and replies > 0, ask the keyless
 * /2/thread/<id> endpoint whether this status is part of a multi-post
 * self-thread. At most one extra request per clip. A thread-API error is
 * answered `true` (a possible thread, logged on one line), so the caller flags
 * the clip needs_thread / partial rather than reading a failed check as "no
 * thread"; "no thread found" on a good answer stays `false`.
 */
async function detectThreadSignalWithApi(tweet, canon, rel, opts = {}) {
  const repliesCount = tweet.replies ?? 0;
  if (detectThreadSignal(tweet.text || "", repliesCount)) return true;
  if (repliesCount <= 0) return false;
  const threadUrl = fxtThreadUrlFor(canon);
  if (!threadUrl) return false;
  if (!opts.skipRateLimit) await sleep(RATE_LIMIT_MS);
  const threadRes = await fetchFxtThread(threadUrl);
  if (!threadRes.ok) {
    console.error(`${rel} -- thread-api check failed, treated as a possible thread: ${threadRes.error}`);
    return true;
  }
  return threadHasMultipleByAuthor(threadRes.thread, tweet.author?.screen_name);
}

const SCRAPLING_THREAD_PY = String.raw`
import json, re, sys
try:
    from scrapling.fetchers import StealthyFetcher
    page = StealthyFetcher.fetch(sys.argv[1], headless=True, network_idle=True, timeout=60000)
    posts = []
    for art in page.css('article[data-testid="tweet"]'):
        node = art.css('[data-testid="tweetText"]')
        text = node[0].get_all_text().strip() if node else ""
        handle = pid = ""
        for a in art.css("a"):
            m = re.match(r"^/([A-Za-z0-9_]+)/status/([0-9]+)$", a.attrib.get("href", ""))
            if m:
                handle, pid = m.group(1), m.group(2)
                break
        if text and pid:
            posts.append({"id": pid, "author": {"screen_name": handle}, "text": text})
    print(json.dumps({"status": "ok" if posts else "no_posts", "posts": posts}))
except Exception as e:
    print(json.dumps({"status": "error", "detail": str(e)[:80]}))
`;

/**
 * Fallback when /2/thread/<id> fails: read the public status page with
 * Scrapling (keyless, no login). Returns { ok, thread, error } like
 * fetchFxtThread. Test seam FXT_SCRAPLING_FIXTURE serves a recorded answer;
 * in any other fixture mode the real venv is never launched.
 */
function fetchThreadViaScrapling(canon) {
  if (process.env.FXT_SCRAPLING_FIXTURE) {
    try {
      const d = JSON.parse(readFileSync(process.env.FXT_SCRAPLING_FIXTURE, "utf-8"));
      if (d.status !== "ok") return { ok: false, error: `scrapling_${d.status}` };
      return { ok: true, thread: d.posts ?? null, status: null };
    } catch (e) { return { ok: false, error: `scrapling_fixture_err: ${e.message}`.slice(0, 80) }; }
  }
  if (process.env.FXT_FIXTURE || process.env.FXT_THREAD_FIXTURE || process.env.FXT_THREAD_FIXTURE_DIR) {
    return { ok: false, error: "scrapling_skipped_fixture_mode" };
  }
  if (!existsSync(SCRAPLING_PY)) return { ok: false, error: "scrapling_not_installed" };
  const r = spawnSync(SCRAPLING_PY, ["-I", "-c", SCRAPLING_THREAD_PY, canon], {
    encoding: "utf-8", timeout: SCRAPLING_TIMEOUT_MS,
  });
  if (r.error || r.status !== 0) return { ok: false, error: `scrapling_exit_${r.status ?? "spawn"}` };
  try {
    const d = JSON.parse(String(r.stdout).trim().split("\n").pop());
    if (d.status !== "ok") return { ok: false, error: `scrapling_${d.status}${d.detail ? `: ${d.detail}` : ""}`.slice(0, 80) };
    return { ok: true, thread: d.posts ?? null, status: null };
  } catch { return { ok: false, error: "scrapling_bad_output" }; }
}

/**
 * The thread for one status: the keyless endpoint first, Scrapling when the
 * endpoint errors (not on the inline call, see below). An endpoint answer with no thread is NOT an error (the
 * tweet simply has no continuation). One endpoint request per call.
 */
async function fetchThreadAny(canon, rel, opts = {}) {
  const threadUrl = fxtThreadUrlFor(canon);
  if (!threadUrl) return { ok: false, error: "no_thread_url" };
  if (!opts.skipRateLimit) await sleep(RATE_LIMIT_MS);
  const res = await fetchFxtThread(threadUrl);
  if (res.ok) return res;
  if (opts.skipRateLimit) {
    console.error(`${rel} -- thread endpoint failed (${res.error}); inline call, no Scrapling fallback`);
    return res;
  }
  console.error(`${rel} -- thread endpoint failed (${res.error}); trying Scrapling`);
  const fb = fetchThreadViaScrapling(canon);
  if (!fb.ok) console.error(`${rel} -- thread not captured: ${fb.error}`);
  return { ...fb, via: "scrapling", endpointError: res.error };
}

function isLinkBearing(post) {
  if (/https?:\/\/\S+/i.test(post.text || "")) return true;
  const facets = post.raw_text?.facets;
  return Array.isArray(facets) && facets.some((f) => f && f.type === "url");
}

/**
 * Pick what to keep from a thread answer. Pure. Keeps, in answer order, EVERY
 * post by the clipped author (not only a run from post 1) and, capped at
 * THREAD_MAX_LINKED_REPLIES, posts by anyone else that carry a URL. Returns
 * { posts, extraChars, authorExtraChars }: the text beyond the clipped post
 * that `bodyText` (the clip body, when given) does not already hold, in total
 * and by the clipped author alone.
 */
export function extractThreadPosts(thread, clippedId, authorHandle, bodyText = "", held = "") {
  if (!Array.isArray(thread) || !authorHandle) return { posts: [], extraChars: 0, authorExtraChars: 0 };
  const norm = (s) => s.replace(/\s+/g, " ").trim();
  const haystack = norm(bodyText);
  const me = authorHandle.toLowerCase();
  const seen = new Set();
  const posts = [];
  let linked = 0;
  const clippedAt = thread.findIndex((p) => p && String(p.id) === String(clippedId));
  for (const [i, p] of thread.entries()) {
    if (!p || !p.id || !p.text || seen.has(String(p.id))) continue;
    const handle = String(p.author?.screen_name || "");
    const mine = handle.toLowerCase() === me;
    if (!mine) {
      if (clippedAt >= 0 && i < clippedAt && !held.includes(`/status/${p.id}\n`)) continue;
      if (!isLinkBearing(p) || linked >= THREAD_MAX_LINKED_REPLIES) continue;
      linked++;
    }
    seen.add(String(p.id));
    posts.push({ id: String(p.id), handle, mine, text: String(p.text).trim() });
  }
  const fresh = posts.filter((p) => p.id !== String(clippedId) && !(haystack && haystack.includes(norm(p.text))));
  const chars = (ps) => ps.reduce((n, p) => n + p.text.length, 0);
  return { posts, extraChars: chars(fresh), authorExtraChars: chars(fresh.filter((p) => p.mine)) };
}

/**
 * Render captured posts as `## Thread`. Every post is labelled with its
 * author handle and blockquoted, so author and non-author text never mix and
 * tweet text can never forge a heading. Handle and id are sanitised.
 */
export function renderThreadSection(posts) {
  const lines = ["## Thread", "<!-- fxtwitter thread -->"];
  for (const p of posts) {
    const handle = p.handle.replace(/[^A-Za-z0-9_]/g, "") || "unknown";
    const id = p.id.replace(/\D/g, "");
    lines.push("", `**@${handle}** (${p.mine ? "author" : "reply with link"}) https://x.com/${handle}/status/${id}`, "", toBlockquote(p.text));
  }
  return lines.join("\n");
}

/**
 * True when replacing the `## Thread` section `existing` with `section` would
 * lose captured text: a post that was kept is missing from the new answer, or
 * is shorter in it. Only the per-post label lines start a post, so a status
 * link inside a post's own text is not a post.
 */
/**
 * Split a held `## Thread` section into the captured posts (up to the last
 * quoted line) and whatever someone wrote below them, which is theirs and is
 * neither compared nor dropped by a rewrite.
 */
function splitThreadTail(section) {
  const lines = section.split("\n");
  let last = -1;
  lines.forEach((l, i) => { if (l.startsWith(">")) last = i; });
  if (last < 0) return { head: section, tail: "" };
  return { head: lines.slice(0, last + 1).join("\n"), tail: lines.slice(last + 1).join("\n").trim() };
}

function threadWouldShrink(existing, section) {
  const label = /^\*\*@\w+\*\* \([^)]*\) https:\/\/x\.com\/\w+\/status\/(\d+)\n/;
  const sizes = (s) => {
    const out = new Map();
    for (const part of s.split(/^(?=\*\*@\w+\*\* \([^)]*\) https:\/\/x\.com\/\w+\/status\/\d+$)/m)) {
      const m = part.match(label);
      if (m) out.set(m[1], part.trim().length);
    }
    return out;
  };
  const want = sizes(section);
  return [...sizes(existing)].some(([id, n]) => !want.has(id) || want.get(id) < n);
}

function statusIdOf(canon) {
  return (canon.match(/\/status\/(\d+)/) || [])[1] || "";
}

/**
 * Thread capture for one clipped tweet (normal enrich path). Never reads ok
 * on a failed check: replies > 0 and neither the endpoint nor Scrapling gave
 * an answer -> needsThread true. A tweet with replies == 0 is not fetched.
 * Only the clipped author's own continuation clears the heuristic flag: a
 * link-bearing reply by someone else does not, and a Scrapling page that shows
 * no continuation proves nothing (a logged-out page lists only some posts).
 * Returns { section, needsThread }.
 */
async function captureThread(tweet, canon, rel, opts = {}) {
  const replies = tweet.replies ?? 0;
  const heuristic = detectThreadSignal(tweet.text || "", replies);
  if (replies <= 0) return { section: null, needsThread: heuristic, thread: undefined };
  const res = await fetchThreadAny(canon, rel, opts);
  if (opts.follow) opts.follow.budget.requests++;
  if (!res.ok) return { section: null, needsThread: true, thread: null };
  const id = statusIdOf(canon);
  const clipped = Array.isArray(res.thread) ? res.thread.find((p) => p && String(p.id) === id) : null;
  const handle = tweet.author?.screen_name || clipped?.author?.screen_name || "";
  const cap = extractThreadPosts(res.thread, id, handle);
  const section = cap.extraChars > 0 ? renderThreadSection(cap.posts) : null;
  const thread = res.via === "scrapling" ? null : res.thread;
  if (cap.authorExtraChars > 0) return { section, needsThread: false, thread };
  return { section, needsThread: res.via === "scrapling" || heuristic, thread };
}

export const FOLLOW_MAX_REQUESTS = 6;
export const FOLLOW_MAX_POSTS = 40;
export const FOLLOW_MAX_BYTES = 30 * 1024;
export const FOLLOW_MAX_PARENTS = 3;
const IN_REPLY_SECTION_RE = /\n## In reply to\n<!-- fxtwitter parents -->[\s\S]*?(?=\n## |\s*$)/;
const LINKED_SECTION_RE = /\n## Linked posts\n<!-- fxtwitter author links -->[\s\S]*?(?=\n## |\s*$)/;
const STATUS_LINK_RE = /https?:\/\/(?:www\.|mobile\.)?(?:x|twitter)\.com\/([A-Za-z0-9_]+)\/status\/(\d+)/g;

function wikilink(name) {
  return `[[${String(name).replace(/[\[\]|#^]/g, "")}]]`;
}

const vaultIdCache = new Map();
export function vaultClipIds(vault) {
  if (vaultIdCache.has(vault)) return vaultIdCache.get(vault);
  const ids = new Map();
  for (const path of listClipFiles(vault)) {
    let lines;
    try { lines = readFileSync(path, "utf8").split("\n"); } catch { continue; }
    const bounds = frontmatterBounds(lines);
    if (!bounds) continue;
    const source = canonicalXUrl(fmScalar(lines, bounds.close, "source"));
    const id = source && statusIdOf(source);
    if (id && !ids.has(id)) ids.set(id, relative(vault, path).split(sep).join("/").slice(0, -3));
  }
  vaultIdCache.set(vault, ids);
  return ids;
}

export function newFollowState(vault, clippedId, { used = 1, skipRateLimit = false } = {}) {
  return {
    budget: { requests: used, posts: 0, bytes: 0, truncated: false },
    visited: new Set([String(clippedId)]),
    get vaultIds() { return vaultClipIds(vault); },
    skipRateLimit,
  };
}

function spend(st) {
  if (st.budget.requests >= FOLLOW_MAX_REQUESTS) { st.budget.truncated = true; return false; }
  st.budget.requests++;
  return true;
}

function keep(st, entries, entry) {
  const size = Buffer.byteLength(renderFollowEntry(entry)) + 2;
  const b = st.budget;
  if (b.posts >= FOLLOW_MAX_POSTS || b.bytes + size > FOLLOW_MAX_BYTES) { b.truncated = true; return false; }
  b.posts++;
  b.bytes += size;
  entries.push(entry);
  return true;
}

async function fetchOnePost(handle, id, st) {
  if (!spend(st)) return null;
  if (!st.skipRateLimit) await sleep(RATE_LIMIT_MS);
  const user = /^\w+$/.test(handle) ? handle : "i";
  return fetchFxt(`${FXT_BASE}/${user}/status/${id}`);
}

function replyParentOf(t) {
  const id = String(t?.replying_to_status || t?.replying_to?.status || "");
  if (!/^\d+$/.test(id)) return { id: "", handle: "" };
  const rt = t?.replying_to;
  const handle = typeof rt === "string" ? rt : rt?.screen_name || "";
  return { id, handle };
}

const TRANSIENT_FETCH_RE = /^(?:fetch_err|(?:http|api)_(?:408|429|5\d\d))/;

async function collectParents(tweet, canon, st, thread) {
  const out = [];
  let { id: nextId, handle: nextHandle } = replyParentOf(tweet);
  if (!nextId) return { parents: out, thread };
  const clippedId = statusIdOf(canon);
  if (thread === undefined && spend(st)) {
    if (!st.skipRateLimit) await sleep(RATE_LIMIT_MS);
    const r = await fetchFxtThread(fxtThreadUrlFor(canon));
    thread = r.ok ? r.thread : null;
  }
  const chain = Array.isArray(thread) ? thread : [];
  const at = chain.findIndex((p) => p && String(p.id) === clippedId);
  const above = at > 0 ? chain.slice(0, at).reverse() : [];
  const add = (id, handle, text) => {
    if (st.visited.has(id)) return false;
    st.visited.add(id);
    const clip = st.vaultIds.get(id);
    return keep(st, out, { id, handle, clip, text }) && !clip;
  };
  for (const p of above) {
    if (out.length >= FOLLOW_MAX_PARENTS || !p || String(p.id) !== nextId) break;
    const handle = String(p.author?.screen_name || nextHandle);
    if (!add(nextId, handle, String(p.text || "").trim() || "_(no text)_")) { nextId = ""; break; }
    ({ id: nextId, handle: nextHandle } = replyParentOf(p));
    if (!nextId) break;
  }
  while (nextId && out.length < FOLLOW_MAX_PARENTS) {
    if (st.visited.has(nextId)) break;
    if (st.vaultIds.has(nextId)) { add(nextId, nextHandle, ""); nextId = ""; break; }
    const r = await fetchOnePost(nextHandle, nextId, st);
    if (!r) break;
    st.visited.add(nextId);
    if (!r.ok) {
      if (TRANSIENT_FETCH_RE.test(r.error)) { st.failed = true; out.length = 0; }
      else keep(st, out, { id: nextId, handle: nextHandle, error: r.error });
      nextId = ""; break;
    }
    const t = r.tweet;
    const handle = String(t.author?.screen_name || nextHandle);
    const text = String(t.text || "").trim() || "_(no text)_";
    if (!keep(st, out, { id: nextId, handle, text })) { nextId = ""; break; }
    ({ id: nextId, handle: nextHandle } = replyParentOf(t));
  }
  if (nextId && out.length >= FOLLOW_MAX_PARENTS) st.budget.truncated = true;
  return { parents: out, thread };
}

async function collectAuthorLinks(tweet, thread, st) {
  const me = String(tweet.author?.screen_name || "").toLowerCase();
  if (!me) return [];
  const texts = [String(tweet.text || "")];
  if (Array.isArray(thread)) {
    for (const p of thread) if (p && String(p.author?.screen_name || "").toLowerCase() === me) texts.push(String(p.text || ""));
  }
  const out = [];
  for (const text of texts) {
    for (const m of text.matchAll(STATUS_LINK_RE)) {
      const [, handle, id] = m;
      if (handle.toLowerCase() !== me || st.visited.has(id)) continue;
      st.visited.add(id);
      const clip = st.vaultIds.get(id);
      if (clip) { if (!keep(st, out, { id, handle, clip })) return out; continue; }
      const r = await fetchOnePost(handle, id, st);
      if (!r) return out;
      if (!r.ok && TRANSIENT_FETCH_RE.test(r.error)) { st.failed = true; return []; }
      if (!r.ok) { if (!keep(st, out, { id, handle, error: r.error })) return out; continue; }
      if (String(r.tweet.author?.screen_name || "").toLowerCase() !== me) continue;
      const body = String(r.tweet.text || "").trim() || "_(no text)_";
      if (!keep(st, out, { id, handle, text: body })) return out;
    }
  }
  return out;
}

function renderFollowEntry(e) {
  const handle = String(e.handle || "").replace(/[^A-Za-z0-9_]/g, "") || "unknown";
  const id = String(e.id).replace(/\D/g, "");
  const head = `**@${handle}** https://x.com/${handle}/status/${id}`;
  if (e.clip) return `${head}\n\nAlready clipped: ${wikilink(e.clip)}`;
  if (e.error) return `${head}\n\n_(not available: ${String(e.error).replace(/[^\w.:-]/g, "").slice(0, 40)})_`;
  return `${head}\n\n${toBlockquote(e.text)}`;
}

export function renderInReplyTo(parents) {
  return ["## In reply to", "<!-- fxtwitter parents -->", ...[...parents].reverse().map((e) => `\n${renderFollowEntry(e)}`)].join("\n");
}

export function renderLinkedPosts(posts) {
  return ["## Linked posts", "<!-- fxtwitter author links -->", ...posts.map((e) => `\n${renderFollowEntry(e)}`)].join("\n");
}

export async function followChain(tweet, canon, st, { thread, links = true, parents = true } = {}) {
  st.budget.bytes += Buffer.byteLength(renderInReplyTo([]) + "\n\n" + renderLinkedPosts([]));
  let parentList = [];
  let linked = [];
  try {
    if (parents) ({ parents: parentList, thread } = await collectParents(tweet, canon, st, thread));
    if (links && thread === undefined && (tweet.replies ?? 0) > 0 && spend(st)) {
      if (!st.skipRateLimit) await sleep(RATE_LIMIT_MS);
      const r = await fetchFxtThread(fxtThreadUrlFor(canon));
      thread = r.ok ? r.thread : null;
    }
    if (links) linked = await collectAuthorLinks(tweet, thread, st);
  } catch (e) {
    console.error(`fxt-enrich: follow stopped (${(e.message || String(e)).slice(0, 80)})`);
  }
  const sections = [];
  if (parentList.length) sections.push(renderInReplyTo(parentList));
  if (linked.length) sections.push(renderLinkedPosts(linked));
  const reply = replyParentOf(tweet);
  const markers = {};
  if (reply.id) {
    markers.tweet_is_reply = true;
    markers.tweet_reply_to = `https://x.com/${/^\w+$/.test(reply.handle) ? reply.handle : "i"}/status/${reply.id}`;
  }
  if (st.budget.truncated) markers.follow_truncated = true;
  return { sections, markers, requests: st.budget.requests, truncated: st.budget.truncated };
}

export const COMMENTS_MAX_OTHERS = 15;
export const COMMENTS_MAX_BYTES = 30 * 1024;
const COMMENTS_SECTION_RE = /\n## (?:Author's|Best) comments\n<!-- fxtwitter comments -->/;

const handleOf = (p) => String(p?.author?.screen_name || "").replace(/\W/g, "") || "unknown";
const sameHandle = (a, b) => a.toLowerCase() === b.toLowerCase();
const postUrl = (p) => `https://x.com/${handleOf(p)}/status/${String(p?.id || "").replace(/\D/g, "")}`;
const reasonOf = (error) => String(error).replace(/[^\w .:-]/g, "").slice(0, 40);

function renderComment(p, role = "") {
  return `**@${handleOf(p)}**${role && ` (${role})`} ${postUrl(p)}\n\n${toBlockquote(renderQuoteBody(p))}`;
}

/**
 * The comments below a post as up to two sections. Pure. The author's own
 * (without the thread, which has its section) each follow the comment they
 * answer; then the most liked of the others. A last line says how many of all
 * comments stand here.
 */
export function renderComments(replies, { author, clippedId, threadIds = new Set(), total = 0 }) {
  const said = (p) => p?.id && (p.media?.all?.length || String(p.text || "").replace(/@\w+/g, "").trim());
  const byId = new Map(replies.filter(said).map((p) => [String(p.id), p]));
  const shown = new Set([String(clippedId), ...threadIds]);
  let left = COMMENTS_MAX_BYTES;
  let count = 0;
  const take = (lines, block, posts) => {
    const size = Buffer.byteLength(block) + 2;
    if (size > left) return;
    left -= size;
    count += posts.length;
    for (const p of posts) shown.add(String(p.id));
    lines.push("", block);
  };
  const own = [];
  const others = [];
  const all = [...byId.values()];
  for (const p of all.filter((p) => sameHandle(handleOf(p), author))) {
    if (shown.has(String(p.id))) continue;
    const asked = byId.get(String(p.replying_to?.status || ""));
    const withAsked = asked && !shown.has(String(asked.id)) ? [asked] : [];
    take(own, [...withAsked.map((a) => renderComment(a)), renderComment(p, "author")].join("\n\n"), [...withAsked, p]);
  }
  const best = all
    .filter((p) => !sameHandle(handleOf(p), author) && !shown.has(String(p.id)))
    .sort((a, b) => (b.likes ?? 0) - (a.likes ?? 0))
    .slice(0, COMMENTS_MAX_OTHERS);
  for (const p of best) take(others, renderComment(p), [p]);
  const sections = [];
  if (own.length) sections.push(["## Author's comments", "<!-- fxtwitter comments -->", ...own].join("\n"));
  if (others.length) sections.push(["## Best comments", "<!-- fxtwitter comments -->", ...others].join("\n"));
  if (sections.length && total > count) sections.push(`${sections.pop()}\n\n_(${count} of ${total} comments stand here; the others were not saved)_`);
  return sections;
}

async function collectComments(tweet, canon, ownThread, st) {
  const total = tweet.replies ?? 0;
  if (total <= 0) return [];
  if (!st.skipRateLimit) await sleep(RATE_LIMIT_MS);
  const clippedId = statusIdOf(canon);
  const res = await fetchFxtReplies(clippedId);
  const sections = res.ok
    ? renderComments(res.replies, { author: handleOf(tweet), clippedId, threadIds: new Set(ownThread.map((p) => String(p.id))), total })
    : [];
  if (sections.length || (res.ok && ownThread.length > total)) return sections;
  const why = res.ok ? "the service gave none" : reasonOf(res.error);
  return [`## Best comments\n<!-- fxtwitter comments -->\n\n_(${total} comments stand below this post; they could not be read: ${why})_`];
}

export const QUOTE_MAX_LEVELS = 2;
export const QUOTE_MAX_REQUESTS = 6;
export const QUOTE_MAX_BYTES = 96 * 1024;
export const QUOTES_MAX_BYTES = 192 * 1024;

function quotedPosts(q, res) {
  const id = String(q.id);
  const posts = (Array.isArray(res.thread) ? res.thread : []).filter((p) => p?.id);
  const self = { ...q, ...res.status, ...posts.find((p) => String(p.id) === id) };
  return posts.some((p) => String(p.id) === id) ? posts.map((p) => (String(p.id) === id ? self : p)) : [self];
}

/**
 * Read each quoted post with its whole thread, and the posts quoted in there
 * down to QUOTE_MAX_LEVELS. `inClip` holds the ids the clip has already. What
 * is not read stays in the list as { stopped }, so the clip can name it.
 */
async function collectQuotes(roots, inClip, st) {
  const out = [];
  let requests = 0;
  const queue = roots.map((q) => ({ q, level: 1 }));
  while (queue.length) {
    const { q, level } = queue.shift();
    const id = String(q.id || "");
    if (id && (inClip.has(id) || out.some((e) => e.ids.has(id)))) continue;
    const entry = { q, level, ids: new Set([id]), posts: [q] };
    out.push(entry);
    entry.clip = id && st.vaultIds.get(id);
    if (!id || entry.clip) continue;
    if (level > QUOTE_MAX_LEVELS || requests >= QUOTE_MAX_REQUESTS) { entry.stopped = true; continue; }
    requests++;
    if (!st.skipRateLimit) await sleep(RATE_LIMIT_MS);
    const res = await fetchFxtThread(`${FXT_BASE}/2/thread/${id}`);
    if (!res.ok) { entry.error = res.error; continue; }
    entry.posts = quotedPosts(q, res);
    for (const p of entry.posts) entry.ids.add(String(p.id));
    queue.unshift(...entry.posts.filter((p) => p.quote).map((p) => ({ q: p.quote, level: level + 1 })));
  }
  return out;
}

export function followClip(clipPath, vault, apply, opts = {}) {
  return trackClipWrite(clipPath, () => followOne(clipPath, vault, apply, opts), { dryRun: !apply });
}

async function followOne(clipPath, vault, apply, opts) {
  const rel = relative(vault, clipPath).split(sep).join("/");
  let text;
  try { text = readFileSync(clipPath, "utf-8"); }
  catch (e) { return { kind: "fetch-failed", chars: 0, message: `${rel} -- unreadable: ${e.message}` }; }
  const { fm, fmRaw, body, present } = parseFrontmatter(text);
  if (!present || !isXSource(fm.source || "")) return { kind: "skip", chars: 0, message: `${rel} -- not an X clip` };
  const canon = canonicalXUrl(fm.harvest_url_canonical || fm.source) || canonicalXUrl(fm.source);
  if (!canon) return { kind: "skip", chars: 0, message: `${rel} -- no canonical X url` };
  const wantLinks = !!opts.links;
  const off = fxtOff(vault, fm);
  if (off) return { kind: "skip", chars: 0, message: `${rel} -- left alone: ${off}` };
  const haveParents = IN_REPLY_SECTION_RE.test(body);
  const haveLinks = LINKED_SECTION_RE.test(body);
  if (haveParents && (!wantLinks || haveLinks)) return { kind: "no-new-text", chars: 0, message: `${rel} -- already followed` };

  if (!opts.skipRateLimit) await sleep(RATE_LIMIT_MS);
  const fxt = await fetchFxt(fxtUrlFor(canon));
  if (!fxt.ok) return { kind: "fetch-failed", chars: 0, message: `${rel} -- ${fxt.error}` };
  const st = newFollowState(vault, statusIdOf(canon), { skipRateLimit: !!opts.skipRateLimit });
  const f = await followChain(fxt.tweet, canon, st, { links: wantLinks && !haveLinks, parents: !haveParents });
  const sections = f.sections;
  if (!sections.length && st.failed) return { kind: "fetch-failed", chars: 0, message: `${rel} -- a parent or linked post did not answer; run again` };
  if (!sections.length) return { kind: "no-new-text", chars: 0, message: `${rel} -- nothing to follow (${f.requests} requests)` };
  const section = sections.join("\n\n");
  const out = { kind: "adds-text", chars: section.length, message: `${rel} -- follow adds ${section.length} chars (${f.requests} requests)`, requests: f.requests };
  if (!apply) return out;
  const w = await writeEnrichment({
    clipPath, rel, text, baselineSha: sha256(text), fmRaw, body, markers: f.markers,
    section, resetTriage: false, statusGlyph: "v", statusMsg: "follow added",
  });
  if (w.glyph !== "v") return { kind: "write-failed", chars: 0, message: w.message };
  const failure = await flagIfInjected(clipPath, rel, text, w.written);
  return failure ? { kind: "write-failed", chars: 0, message: failure } : out;
}

const BLOCK_TYPES = new Set([
  "unstyled",
  "header-one",
  "header-two",
  "header-three",
  "header-four",
  "header-five",
  "header-six",
  "unordered-list-item",
  "ordered-list-item",
  "blockquote",
  "code-block",
  "atomic",
]);

const INLINE_DELIMS = {
  BOLD: "**",
  ITALIC: "*",
  CODE: "`",
};
const INLINE_ORDER = ["BOLD", "ITALIC", "CODE"];

function mdEscape(s) {
  return s.replace(/([*_`[\]\\])/g, "\\$1");
}

/**
 * Build a per-character style-set for a single block's text. Returns an
 * array of Sets the same length as the text (counting code points as
 * single positions where Draft.js does — Draft's offset/length count
 * UTF-16 code units, so str.length is the right measure).
 */
function buildStyleMap(text, inlineStyleRanges) {
  const styles = new Array(text.length).fill(null).map(() => new Set());
  if (!Array.isArray(inlineStyleRanges)) return styles;
  for (const r of inlineStyleRanges) {
    if (!r || typeof r.offset !== "number" || typeof r.length !== "number") continue;
    const style = r.style;
    if (!style || !(style in INLINE_DELIMS)) continue;
    const start = Math.max(0, r.offset);
    const end = Math.min(text.length, r.offset + r.length);
    for (let i = start; i < end; i++) styles[i].add(style);
  }
  return styles;
}

/**
 * Build a per-character link-key map. null where no link applies.
 */
function buildLinkMap(text, entityRanges, entityMap, legacy) {
  const links = new Array(text.length).fill(null);
  if (!Array.isArray(entityRanges) || !entityMap) return links;
  for (const r of entityRanges) {
    if (!r || typeof r.offset !== "number" || typeof r.length !== "number") continue;
    const ent = entityMap[String(r.key)];
    if (!ent || (ent.type || "").toUpperCase() !== "LINK") continue;
    const url = ent.data && (ent.data.url || ent.data.href);
    if (!url || (!legacy && !/^https?:\/\//i.test(url))) continue;
    const start = Math.max(0, r.offset);
    const end = Math.min(text.length, r.offset + r.length);
    for (let i = start; i < end; i++) links[i] = url;
  }
  return links;
}

function normalizeEntityMap(entityMap) {
  const out = {};
  const pairs = Array.isArray(entityMap)
    ? entityMap.map((e) => [e?.key, e?.value ?? e])
    : Object.entries(entityMap || {}).map(([k, v]) => [k, v?.value ?? v]);
  for (const [k, v] of pairs) out[String(k)] = v;
  return out;
}

const MEDIA_URL_RE = /^https:\/\/(?:pbs|video)\.twimg\.com\/[^\s()<>"']+$/;

function renderMediaEntity(media, label = "Image") {
  const info = media?.media_info || {};
  if (Array.isArray(info.variants)) {
    const best = info.variants
      .filter((v) => v?.content_type === "video/mp4" && MEDIA_URL_RE.test(v.url || ""))
      .sort((a, b) => (b.bit_rate || 0) - (a.bit_rate || 0))[0];
    if (best) return `[${info.__typename === "ApiGif" ? "GIF" : "Video"}](${best.url})`;
  }
  const url = info.original_img_url || info.preview_image?.original_img_url || "";
  return MEDIA_URL_RE.test(url) ? `![${label}](${url})` : "";
}

const defang = (s, lead = "\\") => s.replace(/^(?=#{1,2}(?:\s|$))/gm, lead);

function fence(markdown) {
  const inner = String(markdown || "").replace(/\r\n?/g, "\n").trim();
  if (!inner) return "";
  const own = inner.match(/^```([A-Za-z0-9_+-]*)\n([\s\S]*?)\n```$/);
  const body = own ? own[2] : inner;
  const run = Math.max(2, ...(body.match(/`+/g) || []).map((r) => r.length)) + 1;
  const ticks = "`".repeat(run);
  return `${ticks}${own ? own[1] : ""}\n${defang(body, " ")}\n${ticks}`;
}

function renderAtomic(block, entityMap, mediaById) {
  const out = [];
  for (const r of block.entityRanges || []) {
    const ent = entityMap[String(r?.key)];
    const data = ent?.data || {};
    const type = String(ent?.type || "").toUpperCase();
    if (type === "MEDIA") {
      for (const item of data.mediaItems || []) out.push(renderMediaEntity(mediaById.get(String(item?.mediaId))));
    } else if (type === "TWEET" && /^\d+$/.test(String(data.tweetId))) {
      out.push(`[Embedded post](https://x.com/i/status/${data.tweetId})`);
    } else if (type === "DIVIDER") {
      out.push("---");
    } else if (type === "MARKDOWN") {
      out.push(fence(data.markdown));
    }
  }
  return out.filter(Boolean).join("\n\n");
}

function setsEqual(a, b) {
  if (a.size !== b.size) return false;
  for (const v of a) if (!b.has(v)) return false;
  return true;
}

/**
 * Render a single Draft.js block's inline content to markdown.
 * Handles: inline styles (BOLD/ITALIC/CODE), LINK entities. Other
 * inline styles + entity types fall through as plain text.
 */
function renderInline(block, entityMap, legacy) {
  const text = typeof block.text === "string" ? block.text : "";
  if (!text) return "";

  const styleMap = buildStyleMap(text, block.inlineStyleRanges || []);
  const linkMap = buildLinkMap(text, block.entityRanges || [], entityMap || {}, legacy);

  let out = "";
  let i = 0;
  while (i < text.length) {
    const linkUrl = linkMap[i];
    const styleSet = styleMap[i];
    let j = i + 1;
    while (
      j < text.length &&
      linkMap[j] === linkUrl &&
      setsEqual(styleMap[j], styleSet)
    ) {
      j++;
    }
    const slice = text.slice(i, j);
    let wrapped = mdEscape(slice);
    const isAllSpace = !slice.trim();
    if (!isAllSpace) {
      for (const k of INLINE_ORDER) {
        if (styleSet.has(k)) {
          const d = INLINE_DELIMS[k];
          wrapped = `${d}${wrapped}${d}`;
        }
      }
    }
    if (linkUrl) {
      let safeUrl = String(linkUrl).replace(/\)/g, "\\)");
      if (!legacy) safeUrl = safeUrl.replace(/[\s<>]/g, (c) => encodeURIComponent(c));
      out += `[${wrapped}](${safeUrl})`;
    } else {
      out += wrapped;
    }
    i = j;
  }
  return out;
}

/**
 * Convert a Draft.js content object to markdown.
 * content = { blocks: [...], entityMap: {...} }
 */
export function draftJsToMarkdown(content, mediaEntities = [], opts = {}) {
  if (!content || !Array.isArray(content.blocks)) return "";
  const { legacy = false, headingOffset = 0 } = opts;
  const entityMap = legacy ? content.entityMap || {} : normalizeEntityMap(content.entityMap);
  const mediaById = new Map((mediaEntities || []).map((m) => [String(m?.media_id), m]));
  const heading = (n, text) => `${"#".repeat(Math.min(6, n + headingOffset))} ${text}`;
  const out = [];
  let olCounter = 0;
  for (const block of content.blocks) {
    if (!block || typeof block !== "object") continue;
    const type = (block.type || "unstyled");
    if (type !== "ordered-list-item") olCounter = 0;
    let rendered = renderInline(block, entityMap, legacy);
    if (!legacy) rendered = defang(rendered);
    if (!BLOCK_TYPES.has(type)) {
      out.push(rendered);
    } else if (type === "header-one") out.push(heading(1, rendered));
    else if (type === "header-two") out.push(heading(2, rendered));
    else if (type === "header-three") out.push(heading(3, rendered));
    else if (type === "header-four") out.push(heading(4, rendered));
    else if (type === "header-five") out.push(heading(5, rendered));
    else if (type === "header-six") out.push(heading(6, rendered));
    else if (type === "unordered-list-item") {
      const depth = Math.max(0, Math.min(6, block.depth || 0));
      out.push(`${"  ".repeat(depth)}- ${rendered}`);
    } else if (type === "ordered-list-item") {
      olCounter += 1;
      const depth = Math.max(0, Math.min(6, block.depth || 0));
      out.push(`${"  ".repeat(depth)}${olCounter}. ${rendered}`);
    } else if (type === "blockquote") {
      const lines = rendered.split("\n").map((l) => `> ${l}`).join("\n");
      out.push(lines || "> ");
    } else if (type === "code-block") {
      const raw = legacy ? block.text || "" : defang(block.text || "", " ");
      out.push(`\`\`\`\n${raw}\n\`\`\``);
    } else if (type === "atomic") {
      const embed = legacy ? rendered : renderAtomic(block, entityMap, mediaById) || rendered.trim();
      if (embed) out.push(embed);
    } else {
      out.push(rendered);
    }
  }
  return out.join("\n\n").trim();
}

function formatYamlValue(v) {
  if (v === null || v === undefined) return "";
  if (typeof v === "boolean") return v ? "true" : "false";
  if (typeof v === "number") return String(v);
  if (Array.isArray(v)) {
    return `[${v.map((x) => formatYamlValue(x)).join(", ")}]`;
  }
  if (typeof v === "object") {
    const parts = [];
    for (const [k, val] of Object.entries(v)) {
      parts.push(`${k}: ${formatYamlValue(val)}`);
    }
    return `{ ${parts.join(", ")} }`;
  }
  const s = String(v);
  if (/[:#"\n]|^\s|\s$|^-|^[0-9]|^[@`]/.test(s)) {
    return `"${s.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
  }
  return s;
}

/**
 * Insert/replace whitelisted frontmatter keys (FM_KEYS). In-place replace
 * when key already exists; append after last non-empty line otherwise.
 * Crawl-marker upsert contract shared with the crawlers.
 */
function upsertEnrichMarkers(fmRaw, markers) {
  let lines = fmRaw.split("\n");
  const seen = new Set();
  lines = lines.map((line) => {
    for (const k of FM_KEYS) {
      const re = new RegExp(`^${k}:`);
      if (re.test(line)) {
        seen.add(k);
        if (!(k in markers)) return line;
        if (markers[k] === null) return null;
        return `${k}: ${formatYamlValue(markers[k])}`;
      }
    }
    return line;
  }).filter((l) => l !== null);

  let insertIdx = lines.length;
  for (let i = lines.length - 1; i >= 0; i--) {
    if (lines[i].trim()) { insertIdx = i + 1; break; }
  }
  const toInsert = [];
  for (const k of FM_KEYS) {
    if (seen.has(k)) continue;
    if (markers[k] === undefined || markers[k] === null) continue;
    toInsert.push(`${k}: ${formatYamlValue(markers[k])}`);
  }
  return [...lines.slice(0, insertIdx), ...toInsert, ...lines.slice(insertIdx)].join("\n");
}

/**
 * Insert "## Crawled content" BEFORE "## Source" (or "## Comments"). Mirrors
 * crawler placement contract.
 */
function insertCrawledSection(body, sectionMarkdown) {
  const sourceMatch = body.match(/^## Source\b/m);
  const commentsMatch = body.match(/^## Comments\b/m);
  let insertAt;
  if (sourceMatch) insertAt = sourceMatch.index;
  else if (commentsMatch) insertAt = commentsMatch.index;
  else {
    const sep2 = body.endsWith("\n") ? "" : "\n";
    return body + sep2 + "\n" + sectionMarkdown + "\n";
  }
  const before = body.slice(0, insertAt);
  const after = body.slice(insertAt);
  const trailingNewlines = before.match(/\n*$/)[0].length;
  let prefix = before;
  if (trailingNewlines < 2) prefix = before.replace(/\n*$/, "") + "\n\n";
  return prefix + sectionMarkdown + "\n\n" + after;
}

function renderArticleSection(tweet, { legacy = false } = {}) {
  const article = tweet.article || {};
  const rawTitle = article.title || tweet.text || "(untitled article)";
  const title = cutTitle(String(rawTitle).replace(/\s+/g, " ").trim()) || "(untitled article)";
  const content = article.content || {};
  let md = draftJsToMarkdown(content, article.media_entities, legacy ? { legacy } : { headingOffset: 3 });
  if (!legacy) {
    const cover = renderMediaEntity(article.cover_media, "Cover");
    if (cover) md = md ? `${cover}\n\n${md}` : cover;
  }
  const lines = [
    "## Crawled content",
    `<!-- enriched ${TODAY} via fxtwitter (${legacy ? "article" : "article v2"}) -->`,
    "",
    `### ${title}`,
    "",
    md || "_(article body empty)_",
  ];
  return lines.join("\n");
}

/**
 * Render the quoted post's body.
 *
 * `q.text` carries t.co links already expanded to their destination;
 * `q.raw_text.text` keeps the shortener — so `q.text` is preferred here.
 *
 * A quoted post that is itself an X Article, or media with a bare t.co
 * stand-in for its text, has no prose of its own. Rendering that verbatim
 * produced sections whose ONLY content was a shortener URL. Fall back to
 * what fxtwitter does give: the article title + preview, or a media marker.
 *
 * The forbidden thing is a bare SHORTENER, not a bare URL. A quoted post
 * whose whole text is a real external link and that carries no article or
 * media metadata still has content worth keeping — so the URL is preserved
 * as the last resort, and only a t.co (which carries nothing on its own)
 * degrades to the no-text marker.
 *
 * @param {object} q - the quoted tweet (tweet.quote).
 * @returns {string} markdown body for the quote section.
 */
function renderQuoteBody(q) {
  const text = (q.text || q.raw_text?.text || "").trim();
  if (text && !/^https?:\/\/\S+$/.test(text)) return text;
  const article = q.article || {};
  const title = String(article.title || "").replace(/\s+/g, " ").trim();
  if (title) {
    const preview = String(article.preview_text || "").trim();
    return preview ? `**${title}**\n\n${preview}` : `**${title}**`;
  }
  const mediaCount = q.media?.all?.length || 0;
  if (mediaCount) return `_(quoted media: ${mediaCount} item(s))_`;
  if (text && !/^https?:\/\/t\.co\//.test(text)) return text;
  return "_(no quote text)_";
}

/**
 * Render text as a markdown blockquote (`> ` per line).
 *
 * The quoted tweet's text is untrusted, verbatim third-party
 * content and may itself contain a line starting `## `. QUOTE_SECTION_RE's
 * lookahead stops at the next `\n## `, so a bare `## ` line inside the quote
 * would truncate a later strip of this same section. Blockquoting turns any
 * such line into `> ## `, which the strip regex can never match.
 *
 * @param {string} text
 * @returns {string}
 */
function toBlockquote(text) {
  return String(text || "")
    .split(/\r\n|[\n\r\u2028\u2029]/)
    .map((line) => (line ? `> ${line}` : ">"))
    .join("\n");
}

function renderQuotedText(p) {
  const article = p.article || {};
  const md = article.content ? draftJsToMarkdown(article.content, article.media_entities, { headingOffset: 3 }) : "";
  if (!md) return renderQuoteBody(p);
  const title = String(article.title || "").replace(/\s+/g, " ").trim();
  const own = String(p.text || "").trim();
  return [own, title && `**${title}**`, md].filter(Boolean).join("\n\n");
}

function cutToBytes(text, max) {
  return Buffer.from(text).subarray(0, max).toString("utf-8").replace(/\uFFFD+$/, "");
}

/** Render what collectQuotes returned. Every word of a post is blockquoted. */
function renderQuoteSection(entries) {
  const lines = ["## Crawled content", `<!-- enriched ${TODAY} via fxtwitter (quote-context) -->`];
  let total = QUOTES_MAX_BYTES;
  for (const { q, level, posts, clip, stopped, error } of entries) {
    const author = q.author?.screen_name ? `@${handleOf(q)}` : "(unknown)";
    const url = q.url || (q.id ? postUrl(q) : "");
    if (stopped || total <= 0) {
      lines.push("", `_(stopped here: there is one more quoted post by ${author}, not saved: ${url})_`);
      continue;
    }
    lines.push("", `### ${level > 1 ? "Quoted inside the quote" : "Quoted tweet"} (${author})`);
    let left = Math.min(QUOTE_MAX_BYTES, total);
    total -= left;
    for (const p of clip ? [] : posts) {
      if (left <= 0) { lines.push("", `_(stopped here: the rest of this thread is not saved, the limit for quoted text is reached: ${postUrl(p)})_`); break; }
      if (posts.length > 1) lines.push("", `**@${handleOf(p)}** ${postUrl(p)}`);
      const text = renderQuotedText(p);
      const kept = cutToBytes(text, left);
      left -= Buffer.byteLength(kept);
      lines.push("", toBlockquote(kept));
      if (kept !== text) { lines.push("", "_(cut here: the limit for quoted text is reached)_"); }
    }
    total += left;
    if (clip) lines.push("", `Already clipped: ${wikilink(clip)}`);
    if (error) lines.push("", `_(only this post: its thread could not be read: ${reasonOf(error)})_`);
    lines.push("");
    if (url) lines.push(`[Quoted tweet](${url})`);
  }
  return lines.join("\n");
}

/**
 * Build a populated `## The Idea` section from fetched tweet text.
 *
 * Used by body-fill enrichment to inject tweet text into thin clips.
 *
 * @param {string} text - the tweet's raw text.
 * @returns {string} a markdown section string (no trailing newline).
 */
export function renderIdeaSection(text, via = "fxtwitter") {
  const t = String(text || "").trim();
  return ["## The Idea", `<!-- enriched ${TODAY} via ${via} (text) -->`, "", t || "_(no tweet text)_"].join("\n");
}

/**
 * Return true when a clip title is a Telegram-harvester placeholder rather
 * than a real title (e.g. "tweet from x.com/i/status/123").
 *
 * Telegram-harvested clips that lack a resolved title arrive with a generated
 * placeholder that encodes the URL. Body-fill enrichment can replace this
 * with the tweet author + text snippet once the fxtwitter payload is fetched.
 *
 * @param {string} title - the clip's H1 title (without the leading `# `).
 * @returns {boolean}
 */
export function isTelegramTitlePlaceholder(title) {
  const s = String(title || "").trim().replace(/^['"]|['"]$/g, "");
  return /^(tweet|article|research|youtube|reddit|note) from (?:x\.com|twitter\.com|mobile\.twitter\.com|\S+)\//.test(s);
}

/**
 * Detect whether a tweet hides content elsewhere — a self-thread
 * continuation ("1/5"), or a payload parked in replies ("repo in comment").
 * Pure + side-effect free. Used to set needs_thread for the escalation pass.
 * Edge-anchors the n/N counter (N in 2..25) to dodge mid-line fractions
 * ("1/2 cup"). Line-start dates ("6/14 …") are an accepted rare false
 * positive — cost is one wasted burner fetch.
 *
 * @param {string} text          tweet.text
 * @param {number} repliesCount  tweet.replies (0 if absent)
 * @returns {boolean}
 */
export function detectThreadSignal(text, repliesCount = 0) {
  if (!text) return false;
  const lines = text.split("\n").map((l) => l.trim());
  const counterRe = /^(\d{1,2})\s*\/\s*(\d{1,2})\b|\b(\d{1,2})\s*\/\s*(\d{1,2})$/;
  const isThreadCounter = lines.some((ln) => {
    const m = ln.match(counterRe);
    if (!m) return false;
    const n = Number(m[1] ?? m[3]);
    const N = Number(m[2] ?? m[4]);
    return N >= 2 && N <= 25 && n >= 1 && n <= N;
  });
  const selfThread =
    isThreadCounter ||
    /\u{1F9F5}/u.test(text) ||
    /\b(a thread|thread:)/i.test(text);
  const replyPointer =
    /repo in (the )?comments?/i.test(text) ||
    /links? in (the )?repl(y|ies)/i.test(text) ||
    /\bin (the )?comments?\b/i.test(text) ||
    /[↓\u{1F447}]/u.test(text);
  return selfThread || (replyPointer && repliesCount > 0);
}

const TOOLS_DIR = dirname(fileURLToPath(import.meta.url));
const SCREENER = join(TOOLS_DIR, "harvest-clip-body-batch.py");

/**
 * Run harvest-clip-body-batch.py --scan-only over a just-written clip.
 *
 * Returns null when the clip is clean (no flag needed), or
 * { detail: "<comma-joined classes>" } when a flag must be upserted.
 * Fail-closed: a scanner error (exit 2), a missing interpreter, or any
 * spawn error all return { detail: "screen-error" } so an unscreenable
 * clip is still flagged rather than passing through trusted.
 *
 * @param {string} clipPath - absolute path to the just-written clip.
 * @returns {{detail: string}|null}
 */
function rescreenInjection(clipPath) {
  const screener = process.env.FXT_SCREENER || SCREENER;
  const args = [screener, "--scan-only", clipPath];
  const opts = { encoding: "utf-8", timeout: 20000 };
  let res = spawnSync("python", args, opts);
  if (res.error && res.error.code === "ENOENT") {
    res = spawnSync("python3", args, opts);
  }
  if (res.error) {
    return { detail: "screen-error" };
  }
  if (res.status === 0) return null;
  if (res.status === 1) {
    const classes = String(res.stdout || "")
      .split("\n").map((l) => l.trim()).filter(Boolean);
    return { detail: classes.join(",") || "injection-suspect" };
  }
  return { detail: "screen-error" };
}

const DRY_RUN_LIMIT = "js-yaml + frontmatter YAML checked; G-3 body checks and fetch not run";
const DRY_RUN_MARKERS = {
  enriched_at: TODAY,
  enrichment_source: "fxtwitter",
  enrichment_status: "ok",
  tweet_stats: { replies: 0, retweets: 0, quotes: 0, likes: 0, views: 0 },
  tweet_is_note: false,
  tweet_is_article: false,
  tweet_has_quote: false,
  last_error: null,
};

async function dryRunYamlCheck(rel, fmRaw, markers) {
  try {
    const yaml = await import("js-yaml");
    yaml.load(upsertEnrichMarkers(fmRaw, markers));
  } catch (e) {
    return { glyph: "x", message: `${rel} -- failed (yaml parse; dry-run): ${e.message}` };
  }
  return null;
}

export function processClip(clipPath, vault, dryRun, opts = {}) {
  return trackClipWrite(clipPath, () => enrichClip(clipPath, vault, dryRun, opts), { dryRun });
}

const LEFT_OUT = "X's interface gives no quoted post, no earlier posts, no thread, no comments and no pages behind links";

/** The quoted posts, the earlier posts, the pages behind links and the comments of a post. */
async function readAround(tweet, canon, follow, { thread, parents, links, comments }) {
  const ownThread = (thread || []).filter((p) => p?.id && sameHandle(handleOf(p), handleOf(tweet)));
  const inClip = new Set([statusIdOf(canon), ...ownThread.map((p) => String(p.id))]);
  const quotes = await collectQuotes([tweet.quote, ...ownThread.map((p) => p.quote)].filter(Boolean), inClip, follow);
  for (const e of quotes) for (const id of e.ids) follow.visited.add(id);
  const chain = await followChain(tweet, canon, follow, { thread, parents, links });
  const said = comments ? await collectComments(tweet, canon, ownThread, follow) : [];
  return { sections: [...(quotes.length ? [renderQuoteSection(quotes)] : []), ...chain.sections, ...said], markers: chain.markers };
}

/** Who reads the post for a clip: FxTwitter, or X's own interface when the user chose it. */
function postReader(vault, clipPath) {
  const limit = xApiLimit();
  if (limit === null) {
    return {
      name: "fxtwitter",
      way: (fxtUrl) => fxtUrl,
      read: (canon, fxtUrl) => fetchFxt(fxtUrl),
      failed: (fxt, { rel }) => ({ glyph: "~", message: `${rel} -- partial (fxt fetch): ${fxt.error}` }),
      quoteMark: (hasQuote) => ({ tweet_has_quote: hasQuote }),
      thread: captureThread,
      around: readAround,
    };
  }
  return {
    name: "x-api",
    way: () => "X's interface",
    read: (canon) => readPostViaXApi(canon, vault, clipPath, limit),
    failed: (fxt, note) => (fxt.final
      ? writeEnrichment({ ...note, clipPath, section: null, statusGlyph: "~", statusMsg: `partial: ${fxt.error}`,
        markers: { enriched_at: TODAY, enrichment_source: "x-api", enrichment_status: "partial", last_error: fxt.final } })
      : { glyph: "~", message: `${note.rel} -- partial (not read): ${fxt.error}` }),
    quoteMark: () => ({ enrichment_left_out: LEFT_OUT }),
    thread: (tweet) => ({ section: null, needsThread: detectThreadSignal(tweet.text, tweet.replies ?? 0) }),
    around: () => ({ sections: [], markers: {} }),
  };
}

function leftAlone(vault, fm, opts) {
  return opts.reflag || opts.reenrichQuoteOnly ? fxtOff(vault, fm) : noteOff(vault, fm);
}

function dropUnknownAuthor(bodyFill, tweet) {
  if (!tweet.author?.screen_name) delete bodyFill.author;
}

async function enrichClip(clipPath, vault, dryRun, opts) {
  const rel = relative(vault, clipPath).split(sep).join("/");
  let text;
  try {
    text = readFileSync(clipPath, "utf-8");
  } catch (e) {
    return { glyph: "x", message: `${rel} -- failed (read): ${e.message}` };
  }
  const baselineSha = sha256(text);
  const { fm, fmRaw, body, present } = parseFrontmatter(text);
  if (!present) return { glyph: "o", message: `${rel} -- skipped (no closing ---)` };
  const off = isXSource(fm.source || "") && leftAlone(vault, fm, opts);
  if (off) return { glyph: "o", message: `${rel} -- skipped (left alone): ${off}` };

  if (opts.reflag) {
    const src = fm.source || "";
    if (!isXSource(src)) return { glyph: "o", message: `${rel} -- skipped (reflag: not x/twitter source)` };
    if (!alreadyEnriched(fmRaw)) return { glyph: "o", message: `${rel} -- skipped (reflag: not enriched — normal enrich handles it)` };
    if (THREAD_SECTION_RE.test(body)) return { glyph: "o", message: `${rel} -- skipped (reflag: thread already captured under ## Thread)` };
    if (/^needs_thread:\s*true\s*$/m.test(fmRaw)) return { glyph: "o", message: `${rel} -- skipped (reflag: needs_thread already set)` };
    const canon = canonicalXUrl(fm.harvest_url_canonical || src) || canonicalXUrl(src);
    const fxtUrl = canon && fxtUrlFor(canon);
    if (!fxtUrl) return { glyph: "x", message: `${rel} -- failed (reflag canonicalize): ${src}` };
    if (dryRun) {
      const bad = await dryRunYamlCheck(rel, fmRaw, { needs_thread: true });
      return bad || { glyph: "v", message: `${rel} -- would reflag via ${fxtUrl} [dry-run; ${DRY_RUN_LIMIT}]` };
    }
    if (!opts.skipRateLimit) await sleep(RATE_LIMIT_MS);
    const fxt = await fetchFxt(fxtUrl);
    if (!fxt.ok) return { glyph: "~", message: `${rel} -- partial (reflag fetch): ${fxt.error}` };
    if (!(await detectThreadSignalWithApi(fxt.tweet, canon, rel, opts))) {
      return { glyph: "o", message: `${rel} -- skipped (reflag: no thread signal)` };
    }
    return await writeEnrichment({
      clipPath, rel, text, baselineSha, fmRaw, body,
      markers: {
        needs_thread: true,
        enrichment_status: "partial",
        ...(!fm.last_error || fm.last_error === "null" ? { last_error: "thread_not_captured" } : {}),
      },
      section: null, resetTriage: false,
      statusGlyph: "v", statusMsg: "reflagged needs_thread",
    });
  }

  const thinBody = lacksPost(body, opts);
  const quoteBackfill = !!opts.reenrichQuoteOnly && isQuoteOnlyClip(fmRaw, body);
  if (opts.reenrichQuoteOnly && !quoteBackfill) {
    return { glyph: "o", message: `${rel} -- skipped (reenrich-quote-only: not a quote-only fxtwitter clip)` };
  }

  if (!isProcessed(fm) && !thinBody && !quoteBackfill) {
    return { glyph: "o", message: `${rel} -- skipped (not processed, body not thin)` };
  }
  if (alreadyEnriched(fmRaw) && !quoteBackfill) return { glyph: "o", message: `${rel} -- skipped (already enriched)` };
  const sourceVal = fm.source || "";
  if (!isXSource(sourceVal)) return { glyph: "o", message: `${rel} -- skipped (not x/twitter source)` };

  const canon = canonicalXUrl(fm.harvest_url_canonical || sourceVal) || canonicalXUrl(sourceVal);
  if (!canon) return { glyph: "x", message: `${rel} -- failed (canonicalize): ${sourceVal}` };
  const fxtUrl = fxtUrlFor(canon);
  if (!fxtUrl) return { glyph: "x", message: `${rel} -- failed (build fxt url): ${canon}` };

  const reader = postReader(vault, clipPath);

  if (dryRun) {
    const what = quoteBackfill ? "would re-enrich (quote-only)" : "would enrich";
    const bad = await dryRunYamlCheck(rel, fmRaw, DRY_RUN_MARKERS);
    return bad || { glyph: "v", message: `${rel} -- ${what} via ${reader.way(fxtUrl)} [dry-run; ${DRY_RUN_LIMIT}]` };
  }

  if (!opts.skipRateLimit) await sleep(RATE_LIMIT_MS);

  const fxt = await reader.read(canon, fxtUrl);
  if (!fxt.ok) return reader.failed(fxt, { rel, text, baselineSha, fmRaw, body });

  const tweet = fxt.tweet;
  const isArticle = !!(tweet.article && tweet.article.content);
  const isNote = !!tweet.is_note_tweet;
  const hasQuote = !!tweet.quote;

  const stats = {
    replies: tweet.replies ?? 0,
    retweets: tweet.retweets ?? 0,
    quotes: tweet.quotes ?? 0,
    likes: tweet.likes ?? 0,
    views: tweet.views ?? 0,
  };

  let section = null;
  let didBodyFill = false;
  const bodyFill = {};
  let quoteOnlyNoOwnText = false;
  const follow = newFollowState(vault, statusIdOf(canon), { skipRateLimit: !!opts.skipRateLimit });
  if (isArticle) {
    section = renderArticleSection(tweet);
    didBodyFill = true;
  } else if (hasQuote) {
    const ownText = (tweet.text || "").trim();
    if (thinBody && ownText) {
      section = renderIdeaSection(tweet.text);
      didBodyFill = true;
      if (!fm.author) bodyFill.author = [`@${tweet.author?.screen_name || ""}`];
      if (isTelegramTitlePlaceholder(fm.title)) {
        bodyFill.title = cutTitle(ownText.replace(/\s+/g, " ").trim());
      }
    } else if (thinBody) {
      quoteOnlyNoOwnText = true;
    }
  } else if (thinBody) {
    const tweetText = (tweet.text || "").trim();
    if (!tweetText && tweet.media?.all?.length) {
      const mediaMarkers = {
        enriched_at: TODAY,
        enrichment_source: reader.name,
        enrichment_status: "partial",
        last_error: "media_only",
        tweet_is_note: isNote,
        tweet_is_article: false,
        ...reader.quoteMark(false),
      };
      return writeEnrichment({ clipPath, rel, text, baselineSha, fmRaw, body, markers: mediaMarkers, section: null, resetTriage: false, statusGlyph: "~", statusMsg: "partial (media_only)" });
    }
    if (!tweetText) {
      return { glyph: "~", message: `${rel} -- partial (tweet_unavailable: empty text)` };
    }
    section = renderIdeaSection(tweet.text, reader.name);
    didBodyFill = true;
    if (!fm.author) bodyFill.author = [`@${tweet.author?.screen_name || ""}`];
    if (isTelegramTitlePlaceholder(fm.title)) {
      bodyFill.title = cutTitle(tweet.text.replace(/\s+/g, " ").trim());
    }
  }

  dropUnknownAuthor(bodyFill, tweet);

  const thread = await reader.thread(tweet, canon, rel, { ...opts, follow });
  const needsThread = thread.needsThread;
  if (thread.section) didBodyFill = true;

  const context = await reader.around(tweet, canon, follow, {
    thread: thread.thread,
    parents: !IN_REPLY_SECTION_RE.test(body),
    links: !LINKED_SECTION_RE.test(body),
    comments: !COMMENTS_SECTION_RE.test(body),
  });
  if (context.sections.length) {
    section = [section, ...context.sections].filter(Boolean).join("\n\n");
    didBodyFill = true;
  }

  const markers = {
    ...context.markers,
    enriched_at: TODAY,
    enrichment_source: reader.name,
    enrichment_status: needsThread ? "partial" : "ok",
    tweet_stats: stats,
    tweet_is_note: isNote,
    tweet_is_article: isArticle,
    ...reader.quoteMark(hasQuote),
    ...(needsThread ? { needs_thread: true } : {}),
    last_error: quoteOnlyNoOwnText ? "quote_only_no_own_text" : needsThread ? "thread_not_captured" : null,
    ...bodyFill,
  };
  const res = await writeEnrichment({
    clipPath, rel, text, baselineSha, fmRaw, body, markers, section,
    threadSection: thread.section,
    resetTriage: thinBody && isProcessed(fm) && !quoteBackfill,
    stripQuoteSection: quoteBackfill,
    statusGlyph: "v",
    statusMsg: `${quoteBackfill ? "re-enriched (quote-only)" : "enriched"} (article=${isArticle}, note=${isNote}, quote=${hasQuote})`,
  });

  res.requests = follow.budget.requests;
  if (didBodyFill && res.glyph === "v") {
    const failure = await flagIfInjected(clipPath, rel, text, res.written);
    if (failure) return { glyph: "x", message: failure };
  }
  return res;
}

/**
 * Write the enriched clip with full G-3 / YAML verification and revert.
 */
async function writeEnrichment({ clipPath, rel, text, baselineSha, fmRaw, body: bodyIn, markers, section, threadSection = null, resetTriage = false, stripQuoteSection = false, statusGlyph, statusMsg }) {
  const held = bodyIn.match(THREAD_SECTION_RE);
  if (threadSection && held) {
    const { head, tail } = splitThreadTail(held[0]);
    if (threadWouldShrink(head, threadSection)) threadSection = null;
    else if (tail) threadSection = `${threadSection}\n\n${tail}`;
  }
  const body = threadSection ? bodyIn.replace(THREAD_SECTION_RE, "") : bodyIn;
  let nowText;
  try {
    nowText = readFileSync(clipPath, "utf-8");
  } catch (e) {
    return { glyph: "x", message: `${rel} -- failed (re-read): ${e.message}` };
  }
  if (sha256(nowText) !== baselineSha) {
    return { glyph: "~", message: `${rel} -- partial (stale-read): operator-edit detected mid-pass` };
  }

  let newBody = body;
  if (stripQuoteSection) newBody = newBody.replace(QUOTE_SECTION_RE, "");
  if (section) newBody = insertCrawledSection(newBody, section);
  if (threadSection) newBody = insertCrawledSection(newBody, threadSection);
  let fmForMarkers = fmRaw;
  if (resetTriage) {
    newBody = newBody.replace(PROMOTION_SECTION_RE, "");
    fmForMarkers = fmRaw.split("\n")
      .filter((line) => !RESET_FM_KEYS.some((k) => new RegExp(`^${k}:`).test(line)))
      .join("\n");
  }
  if (section || threadSection) fmForMarkers = fmForMarkers.replace(/^harvest_look:[ \t]*clean[ \t]*$/m, "harvest_look: not-looked-at");
  const newFm = upsertEnrichMarkers(fmForMarkers, markers);
  const newText = `---\n${newFm}\n---\n${newBody}`;

  try {
    writeFileSync(clipPath, newText, { encoding: "utf-8" });
  } catch (e) {
    return { glyph: "x", message: `${rel} -- failed (write): ${e.message}` };
  }

  const failVerification = (reason, error) => {
    const undo = undoClipWrite(clipPath, newText, text);
    return { glyph: "x", message: `${rel} -- failed (${reason}; ${undo})${error ? `: ${error.message}` : ""}` };
  };
  let diskText;
  try {
    diskText = readFileSync(clipPath, "utf-8");
  } catch (e) {
    return failVerification("post-write read", e);
  }
  const post = parseFrontmatter(diskText);
  if (!post.present) {
    return failVerification("post-write parse");
  }
  if (post.body !== newBody) {
    return failVerification("G-3 body-write mismatch");
  }
  if (!resetTriage && !stripQuoteSection) {
    if (section || threadSection) {
      let stripped = post.body;
      if (section) stripped = stripped.replace(section, "");
      if (threadSection) stripped = stripped.replace(threadSection, "");
      stripped = stripped.replace(/\n{3,}/g, "\n\n");
      const origNorm = body.replace(/\n{3,}/g, "\n\n");
      if (!stripped.includes(origNorm.trim().slice(0, 200))) {
        return failVerification("G-3 single-section-add");
      }
    } else if (post.body !== body) {
      return failVerification("G-3 body changed without section");
    }
  }
  try {
    const yaml = await import("js-yaml");
    yaml.load(post.fmRaw);
  } catch (e) {
    return failVerification("yaml parse", e);
  }
  return { glyph: statusGlyph, message: `${rel} -- ${statusMsg}`, written: Buffer.from(newText) };
}

/**
 * x-thread-backfill.mjs, one clip. Re-fetches the thread of an X clip and
 * (only when `apply`) rewrites the `## Thread` section plus the status fields
 * it owns (needs_thread, and enrichment_status / last_error when they were only the thread_not_captured
 * stamp). The flag is resolved when the author has a continuation, or when the
 * keyless endpoint returned the clipped post and no other post by its author
 * (checked, no thread; the result then carries cleared: true). A failed or
 * Scrapling-only check keeps it for a later run. pending_stages follows from
 * the flags (lib/clip-queue.mjs). Never touches the rest of the body or
 * enriched_at. Returns { kind, chars, message } where kind is one of
 *   skip         not an X clip (not counted)
 *   adds-text    the thread holds text the clip lacks (chars = how much)
 *   no-new-text  fetched fine, nothing to add (also: already applied); with
 *                cleared: true the waiting flag was (or would be) removed
 *   fetch-failed endpoint and Scrapling both failed, or only Scrapling answered
 *                and showed no continuation; the clip is left as is
 *   write-failed a guarded write was reverted
 * Idempotent: a second apply finds the identical section and reports
 * no-new-text without writing.
 */
export function rethreadClip(clipPath, vault, apply, opts = {}) {
  return trackClipWrite(clipPath, () => rethreadOne(clipPath, vault, apply, opts), { dryRun: !apply });
}

async function rethreadOne(clipPath, vault, apply, opts) {
  const rel = relative(vault, clipPath).split(sep).join("/");
  let text;
  try { text = readFileSync(clipPath, "utf-8"); }
  catch (e) { return { kind: "fetch-failed", chars: 0, message: `${rel} -- unreadable: ${e.message}` }; }
  const { fm, fmRaw, body, present } = parseFrontmatter(text);
  if (!present || !isXSource(fm.source || "")) return { kind: "skip", chars: 0, message: `${rel} -- not an X clip` };
  const canon = canonicalXUrl(fm.harvest_url_canonical || fm.source) || canonicalXUrl(fm.source);
  if (!canon) return { kind: "skip", chars: 0, message: `${rel} -- no canonical X url` };
  const off = fxtOff(vault, fm);
  if (off) return { kind: "skip", chars: 0, message: `${rel} -- left alone: ${off}` };

  const res = await fetchThreadAny(canon, rel, opts);
  const failed = async (why, answered, shown = false) => {
    const out = { kind: "fetch-failed", chars: 0, message: `${rel} -- ${why}` };
    if (!opts.track || !apply) return out;
    const markers = { thread_checked_at: new Date().toISOString() };
    const gone = !shown && answered &&/^api_404(_|$)/.test(res.endpointError || res.error || "");
    const tries = (Number.parseInt(fm.thread_tries, 10) || 0) + 1;
    if (answered) markers.thread_tries = tries;
    const reason = gone ? "source_gone" : answered && tries >= THREAD_MAX_TRIES ? "thread_unreadable" : null;
    if (reason) Object.assign(markers, { enrichment_state: "degraded_terminal", terminal_reason: reason });
    const w = await writeEnrichment({
      clipPath, rel, text, baselineSha: sha256(text), fmRaw, body, markers,
      section: null, statusGlyph: "v", statusMsg: "thread check recorded",
    });
    if (w.glyph !== "v") return { kind: "write-failed", chars: 0, message: w.message };
    return reason ? { ...out, terminal: reason } : out;
  };
  const refused = () => /^api_(401|404)(_|$)/.test(res.endpointError || res.error || "");
  if (!res.ok) return failed(res.error, refused());

  const id = statusIdOf(canon);
  const clipped = Array.isArray(res.thread) ? res.thread.find((p) => p && String(p.id) === id) : null;
  const handle = clipped?.author?.screen_name || res.status?.author?.screen_name || (canon.match(/x\.com\/([^/]+)\//) || [])[1];
  const existing = body.match(THREAD_SECTION_RE);
  const cap = extractThreadPosts(res.thread, id, handle && handle !== "i" ? handle : "", body.replace(THREAD_SECTION_RE, ""), existing?.[0] || "");
  const continued = cap.posts.some((p) => p.mine && p.id !== id);
  const sawClip = !!clipped || String(res.status?.id ?? "") === id;
  if (res.via === "scrapling" && !continued) {
    return failed("thread not captured: the Scrapling page showed no continuation", refused(), sawClip);
  }
  const resolved = continued || (sawClip && handle && handle !== "i");
  if (!resolved && opts.track) return failed("the answer does not show the clipped post", true);
  const markers = resolved ? resolvedThreadMarkers(fmRaw) : {};
  const section = cap.extraChars > 0 ? renderThreadSection(cap.posts) : null;
  let why = "no more text in the thread";
  let adds = !!section;
  if (adds && existing) {
    const { head } = splitThreadTail(existing[0]);
    if (head.trimEnd() === `\n${section}`) { adds = false; why = "thread already in the clip"; }
    else if (threadWouldShrink(head, section)) { adds = false; why = "kept the fuller thread already in the clip"; }
  }
  const cleared = "needs_thread" in markers;
  const out = adds
    ? { kind: "adds-text", chars: cap.extraChars, cleared, message: `${rel} -- thread adds ${cap.extraChars} chars` }
    : { kind: "no-new-text", chars: 0, cleared, message: `${rel} -- ${why}${cleared ? "; thread flag cleared" : ""}` };
  if (!apply || (!adds && Object.keys(markers).length === 0)) return out;

  const w = await writeEnrichment({
    clipPath, rel, text, baselineSha: sha256(text), fmRaw, body, markers,
    section: null, threadSection: adds ? section : null, resetTriage: false, statusGlyph: "v", statusMsg: adds ? "thread added" : "thread flag cleared",
  });
  if (w.glyph !== "v") return { kind: "write-failed", chars: 0, message: w.message };
  if (!adds) return out;
  const failure = await flagIfInjected(clipPath, rel, text, w.written);
  if (failure) return { kind: "write-failed", chars: 0, message: failure };
  return out;
}

function resolvedThreadMarkers(fmRaw) {
  const markers = {};
  if (/^needs_thread:/m.test(fmRaw)) markers.needs_thread = null;
  if (/^last_error:\s*"?thread_not_captured"?\s*$/m.test(fmRaw)) {
    markers.last_error = null;
    if (/^enrichment_status:\s*"?partial"?\s*$/m.test(fmRaw)) markers.enrichment_status = "ok";
  }
  return markers;
}

async function flagIfInjected(clipPath, rel, original, written) {
  for (let attempt = 0; attempt < 3; attempt++) {
    let text, flag;
    try {
      text = readFileSync(clipPath, "utf8");
      flag = rescreenInjection(clipPath);
      if (readFileSync(clipPath, "utf8") !== text) continue;
    } catch (e) {
      return `${rel} -- injection screen failed (${e.message}); clip NOT flagged, review it by hand`;
    }
    if (!flag) return null;
    const { fmRaw, body, present } = parseFrontmatter(text);
    if (!present) break;
    const fw = await writeEnrichment({
      clipPath, rel, text, baselineSha: sha256(text), fmRaw, body,
      markers: { harvest_flag: "injection-suspect", harvest_flag_detail: flag.detail },
      section: null, resetTriage: false, statusGlyph: "v", statusMsg: "flagged",
    });
    if (fw.glyph === "v") return null;
    if (fw.glyph === "~") continue;
    if (replaceIfUnchanged(clipPath, written, original)) return `${rel} -- injection flag-write failed (${fw.message}); reverted`;
    break;
  }
  return `${rel} -- injection flag-write refused; clip NOT reverted and NOT flagged, review it by hand`;
}

const LEGACY_ARTICLE_RE = /^## Crawled content\n<!-- enriched \d{4}-\d{2}-\d{2} via fxtwitter \(article\) -->/m;

function findPoolClips(vault) {
  const root = join(vault, "Clippings");
  if (!existsSync(root)) return [];
  return readdirSync(root, { recursive: true })
    .map(String)
    .filter((f) => f.endsWith(".md") && !f.endsWith(".transcript.md"))
    .filter((f) => !f.split(sep).some((part) => ["_synthesis", "_rejected", "_media", "_deferred.md"].includes(part)))
    .map((f) => join(root, f))
    .sort();
}

async function recoverOne(clipPath, vault, opts) {
  const rel = relative(vault, clipPath).split(sep).join("/");
  const text = readFileSync(clipPath, "utf-8");
  const { fm, fmRaw, body, present } = parseFrontmatter(text);
  const marker = present && isXSource(fm.source || "") ? body.match(LEGACY_ARTICLE_RE) : null;
  if (!marker) return { glyph: "o", message: `${rel} -- skipped (recover: no pre-fix article section)` };
  const off = fxtOff(vault, fm);
  if (off) return { glyph: "o", message: `${rel} -- skipped (left alone): ${off}` };
  const canon = canonicalXUrl(fm.harvest_url_canonical || fm.source) || canonicalXUrl(fm.source);
  const fxtUrl = canon && fxtUrlFor(canon);
  if (!fxtUrl) return { glyph: "x", message: `${rel} -- failed (recover canonicalize)` };
  if (!opts.skipRateLimit) await sleep(RATE_LIMIT_MS);
  const settle = async (why, detail) => {
    const res = await writeEnrichment({
      clipPath, rel, text, baselineSha: sha256(text), fmRaw, body, markers: { article_recovery: why },
      section: null, statusGlyph: "o", statusMsg: `skipped (recover: ${detail}; left alone)`,
    });
    if (res.glyph === "o") keepCrlf(clipPath, text);
    return res;
  };
  const fxt = await fetchFxt(fxtUrl);
  if (!fxt.ok) {
    if (/^(?:http|api)_404/.test(fxt.error)) return settle("gone", "the post is gone");
    return { glyph: "~", message: `${rel} -- partial (recover fetch): ${fxt.error}` };
  }
  if (!fxt.tweet.article?.content) return settle("no-article", "no article in the answer");

  const tail = (section) => section.slice(section.indexOf("\n", section.indexOf("\n") + 1));
  const old = tail(renderArticleSection(fxt.tweet, { legacy: true }));
  const bodyStart = marker.index + marker[0].length;
  const rest = body.slice(bodyStart + old.length);
  if (!body.startsWith(old, bodyStart) || !/^\s*(?:$|##)/.test(rest)) {
    return settle("section-differs", "section differs from the pre-fix render");
  }
  const newBody = body.slice(0, marker.index) + renderArticleSection(fxt.tweet) + rest;
  const res = await writeEnrichment({
    clipPath, rel, text, baselineSha: sha256(text), fmRaw, body: newBody, markers: {},
    section: null, statusGlyph: "v", statusMsg: "recovered article links and embeds",
  });
  if (res.glyph !== "v") return res;
  const failure = await flagIfInjected(clipPath, rel, text, res.written);
  if (failure) return { glyph: "x", message: failure };
  keepCrlf(clipPath, text);
  return res;
}

function keepCrlf(clipPath, original) {
  if (!original.includes("\r\n")) return;
  writeFileSync(clipPath, readFileSync(clipPath, "utf-8").replace(/\n/g, "\r\n"), { encoding: "utf-8" });
}

async function recoverArticles(args) {
  const candidates = findPoolClips(args.vault).filter((clip) => {
    const { fm, body, present } = parseFrontmatter(readFileSync(clip, "utf-8"));
    return present && !fm.article_recovery && isXSource(fm.source || "") && LEGACY_ARTICLE_RE.test(body);
  });
  const cap = args.limit > 0 ? args.limit : candidates.length;
  console.log(`fxt-enrich recover-articles: ${candidates.length} candidate(s)${args.apply ? "" : " (dry run; pass --apply to write)"}`);
  let failed = 0;
  let recovered = 0;
  let unreachable = 0;
  for (const clip of args.apply ? candidates : candidates.slice(0, cap)) {
    if (recovered >= cap) break;
    if (!args.apply) {
      console.log(`PLAN ${relative(args.vault, clip).split(sep).join("/")}`);
      continue;
    }
    const res = await trackClipWrite(clip, () => recoverOne(clip, args.vault, { skipRateLimit: !!process.env.FXT_FIXTURE }), { dryRun: false });
    const prefix = { v: "OK  ", o: "SKIP", "~": "PART" }[res.glyph] || "FAIL";
    console.log(`${prefix} ${res.message}`);
    if (res.glyph === "v") recovered++;
    unreachable = res.glyph === "~" ? unreachable + 1 : 0;
    if (unreachable >= 5) {
      console.log("fxt-enrich recover-articles: 5 fetch failures in a row; stopping");
      break;
    }
    if (res.glyph === "x") failed++;
  }
  return failed > 0 ? 3 : 0;
}

async function main() {
  const args = parseArgs(process.argv);
  if (!existsSync(args.vault)) {
    console.error(`fxt-enrich: vault not found: ${args.vault}`);
    process.exit(1);
  }
  try {
    loadSources(args.vault);
  } catch (e) {
    console.error(`fxt-enrich: ${e.message}`);
    process.exit(1);
  }
  if (args.recoverArticles) process.exit(await recoverArticles(args));
  const clips = findClips(args.vault);
  if (clips.length === 0) {
    console.log("fxt-enrich: 0 clips found.");
    process.exit(0);
  }

  let ok = 0, partial = 0, failed = 0, skipped = 0, processed = 0;
  for (const clip of clips) {
    if (args.limit > 0 && processed >= args.limit) break;
    const res = await processClip(clip, args.vault, args.dryRun, { reflag: args.reflag, reenrichQuoteOnly: args.reenrichQuoteOnly });
    const prefix =
      res.glyph === "v" ? "OK  " :
      res.glyph === "o" ? "SKIP" :
      res.glyph === "~" ? "PART" :
      "FAIL";
    const target = res.glyph === "x" ? process.stderr : process.stdout;
    target.write(`${prefix} ${res.message}\n`);
    if (res.glyph === "v") { ok++; processed++; }
    else if (res.glyph === "~") { partial++; processed++; }
    else if (res.glyph === "x") { failed++; processed++; }
    else skipped++;
  }
  console.log(`\nfxt-enrich: ${ok} ok, ${partial} partial, ${failed} failed, ${skipped} skipped. (dry_run=${args.dryRun})`);
  process.exit(failed > 0 ? 3 : 0);
}

const _argv1 = (process.argv[1] || "").replace(/\\/g, "/");
const _isMain = import.meta.main === true || _argv1.endsWith("fxtwitter-enrich.mjs");

if (_isMain) {
  main().catch((e) => {
    console.error("fxt-enrich: fatal:", e);
    process.exit(1);
  });
}
