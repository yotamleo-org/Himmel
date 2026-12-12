#!/usr/bin/env node
// clip-lookup.mjs — single source of truth for "is this URL already
// harvested (and enriched) in the vault?". Filesystem-only: no network,
// no fetch, no spawn. Returns null (never throws) when the vault or a
// clip is absent, so callers degrade straight to live fetch.
import { existsSync, readFileSync, readdirSync, realpathSync, statSync } from "node:fs";
import { join } from "node:path";
import { homedir } from "node:os";
import { canonicalize } from "./url-canonical.mjs";
import { tweetStatusId } from "./telegram-clip.mjs";
import { isThinTweetBody } from "../fxtwitter-enrich.mjs";
import { clipFileEgressClear } from "./follow-web.mjs";
import { deriveEnrichmentState, readWatermark } from "./enrichment-state.mjs";

export function resolveVaultRoot(opts = {}) {
  const cand =
    opts.vault ||
    process.env.OBSIDIAN_VAULT_PATH ||
    join(homedir(), "Documents", "luna");
  try {
    if (cand && existsSync(join(cand, ".obsidian"))) return cand;
  } catch { }
  return null;
}

function walk(dir, depth, maxDepth, out) {
  let entries;
  try { entries = readdirSync(dir, { withFileTypes: true }); }
  catch { return; }
  for (const e of entries) {
    if (e.name === "_synthesis") continue;
    const full = join(dir, e.name);
    if (e.isDirectory()) {
      if (depth < maxDepth) walk(full, depth + 1, maxDepth, out);
    } else if (e.name.endsWith(".md") && e.name !== "_deferred.md") {
      out.push(full);
    }
  }
}

export function listClipFiles(vaultRoot) {
  if (!vaultRoot) return [];
  const clip = join(vaultRoot, "Clippings");
  if (!existsSync(clip)) return [];
  const out = [];
  let top;
  try { top = readdirSync(clip, { withFileTypes: true }); } catch { return out; }
  for (const e of top) {
    if (e.name === "_synthesis" || e.name === "_done") continue;
    const full = join(clip, e.name);
    if (e.isDirectory()) walk(full, 2, 2, out);
    else if (e.name.endsWith(".md") && e.name !== "_deferred.md") out.push(full);
  }
  const done = join(clip, "_done");
  if (existsSync(done)) walk(done, 0, 64, out);
  let clipReal;
  try { clipReal = realpathSync(clip); } catch { return []; }
  return out.filter((f) => clipFileEgressClear(f, clipReal));
}

function frontmatter(text) {
  const m = text.match(/^---\r?\n([\s\S]*?)\r?\n---/);
  const fm = {};
  if (!m) return { fm, body: text };
  let listKey = null;
  for (const line of m[1].split(/\r?\n/)) {
    const item = line.match(/^\s+-\s+(.*)$/);
    if (item && listKey) {
      const prev = fm[listKey] || "[]";
      fm[listKey] = `${prev.slice(0, -1)}${prev === "[]" ? "" : ","}${item[1].replace(/^["']|["']$/g, "").trim()}]`;
      continue;
    }
    const km = line.match(/^([A-Za-z0-9_]+):\s*(.*)$/);
    listKey = null;
    if (km) {
      fm[km[1]] = km[2].replace(/^["']|["']$/g, "").trim();
      if (fm[km[1]] === "") listKey = km[1];
    }
  }
  return { fm, body: text.slice(m[0].length) };
}

export function clipUrlKeys(rawUrl) {
  return { canon: canonicalize(rawUrl), statusId: tweetStatusId(rawUrl) || null };
}

export function matchesUrl(val, keys) {
  if (!val) return false;
  if (keys.statusId) { const sid = tweetStatusId(val); if (sid && sid === keys.statusId) return true; }
  return canonicalize(val) === keys.canon;
}

export function findHarvestedClipForUrl(vaultRootOrOpts, url) {
  const root =
    typeof vaultRootOrOpts === "string" ? vaultRootOrOpts
    : resolveVaultRoot(vaultRootOrOpts || {});
  if (!root) return null;
  const keys = clipUrlKeys(url);
  for (const path of listClipFiles(root)) {
    let text;
    try { text = readFileSync(path, "utf8"); } catch { continue; }
    const { fm, body } = frontmatter(text);
    if (matchesUrl(fm.source, keys) || matchesUrl(fm.harvest_url_canonical, keys)) {
      const thin = isThinClipBody(body, fm.type, fm.source);
      const st = deriveEnrichmentState(fm, { thin });
      return {
        path,
        status: fm.harvest_status || "unharvested",
        enriched: !thin,
        enrichment_state: st.enrichment_state,
        pending_stages: st.pending_stages,
      };
    }
  }
  return null;
}

export function scanNewerThanWatermark(vaultRoot, opts = {}) {
  const wm = opts.watermarkTs !== undefined ? { watermark_ts: opts.watermarkTs } : readWatermark(opts.env);
  const since = wm ? Date.parse(wm.watermark_ts) : 0;
  const maxFiles = opts.maxFiles ?? 200;
  const terms = (opts.terms || []).map((t) => t.toLowerCase()).filter((t) => t.length >= 2);
  const fresh = [];
  for (const path of listClipFiles(vaultRoot)) {
    let mtimeMs;
    try { mtimeMs = statSync(path).mtimeMs; } catch { continue; }
    if (mtimeMs > since) fresh.push({ path, mtimeMs });
  }
  fresh.sort((a, b) => b.mtimeMs - a.mtimeMs);
  const hits = [];
  for (const f of fresh.slice(0, maxFiles)) {
    let text;
    try { text = readFileSync(f.path, "utf8"); } catch { continue; }
    if (terms.length && !terms.some((t) => text.toLowerCase().includes(t))) continue;
    const { fm, body } = frontmatter(text);
    const st = deriveEnrichmentState(fm, { thin: isThinClipBody(body, fm.type, fm.source) });
    hits.push({
      path: f.path,
      title: fm.title || f.path.split(/[\\/]/).pop().replace(/\.md$/, ""),
      mtime: new Date(f.mtimeMs).toISOString(),
      enrichment_state: st.enrichment_state,
      pending_stages: st.pending_stages,
      source: "overlay",
    });
  }
  return { watermark_ts: wm ? wm.watermark_ts : null, scanned: Math.min(fresh.length, maxFiles), truncated: fresh.length > maxFiles, hits };
}

const PLACEHOLDER_LINE = (l) => {
  const t = l.trim();
  if (t === "") return true;
  if (/^\*\(.*\)\*$/.test(t)) return true;
  if (/^-(\s*\[ \])?\s*$/.test(t)) return true;
  if (/^-\s*\[\[\s*\]\]\s*$/.test(t)) return true;
  if (/^\[\[\s*\]\]$/.test(t)) return true;
  return false;
};

const ARTICLE_SECTIONS = ["## Highlights", "## Summary", "## Key Points", "## Core Argument", "## Key Evidence", "## Harvested content"];

const URL_ONLY_MARKER = "Inferred from the source URL only";

function isUrlOnlySummary(lines, at) {
  if (lines[at].trim() !== "## Summary") return false;
  for (let j = at + 1; j < lines.length; j++) {
    if (/^#{1,6}\s/.test(lines[j].trim())) break;
    if (lines[j].includes(URL_ONLY_MARKER)) return true;
  }
  return false;
}

export function isGithubReleaseTagUrl(sourceUrl) {
  if (!sourceUrl) return false;
  try {
    const u = new URL(String(sourceUrl).replace(/^["']|["']$/g, "").trim());
    const parts = u.pathname.split("/").filter(Boolean);
    return ["github.com", "www.github.com"].includes(u.hostname.toLowerCase())
      && parts.length >= 5 && parts[2] === "releases" && parts[3] === "tag";
  } catch { return false; }
}

const PROMOTION_SECTION_RE = /^## Promotion candidate\b[\s\S]*?(?=^## |(?![\s\S]))/gm;
const URL_ONLY_SUMMARY_RE = new RegExp(
  `^## Summary[ \\t]*\\r?\\n(?:(?!^#{1,6}[ \\t])[\\s\\S])*?${URL_ONLY_MARKER}[\\s\\S]*?(?=^## |(?![\\s\\S]))`, "gm");
const NOT_TEXT_LINE = /^(?:[-*+]\s*(?:\[[ xX]?\])?|\*\(.*\)\*|<!--.*-->|\[[^\]]*\]\(\S+\)|https?:\/\/\S+)$/;

function hasCapturedLine(body) {
  const text = body.replace(/<!--[\s\S]*?-->/g, "").replace(PROMOTION_SECTION_RE, "").replace(URL_ONLY_SUMMARY_RE, "");
  return text.split("\n").some((line) => {
    const t = line.trim();
    return t !== "" && !t.startsWith("#") && !NOT_TEXT_LINE.test(t);
  });
}

export function hasReleaseNotes(source, body) {
  return isGithubReleaseTagUrl(source) && hasCapturedLine(body);
}

export function isThinClipBody(body, type, source) {
  if (!body) return true;
  if (hasReleaseNotes(source, body)) return false;
  if (isRedditHost(source)) return isThinRedditBody(body);
  if (isInstagramHost(source)) return isThinInstagramBody(body);
  if (type === "tweet") return isThinTweetBody(body);
  const srcIdx = body.lastIndexOf("\n## Source");
  const main = srcIdx >= 0 ? body.slice(0, srcIdx) : body;
  const lines = main.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    if (ARTICLE_SECTIONS.includes(lines[i].trim())) {
      if (isUrlOnlySummary(lines, i)) continue;
      for (let j = i + 1; j < lines.length; j++) {
        if (/^#{1,6}\s/.test(lines[j].trim())) break;
        if (/^<!--.*-->$/.test(lines[j].trim())) continue;
        if (!PLACEHOLDER_LINE(lines[j])) return false;
      }
    }
  }
  return true;
}

/**
 * Reddit source-host test. reddit.com / *.reddit.com / redd.it.
 */
export function isRedditHost(sourceUrl) {
  if (!sourceUrl) return false;
  try {
    const h = new URL(String(sourceUrl).replace(/^["']|["']$/g, "").trim())
      .hostname.toLowerCase().replace(/^www\./, "");
    return h === "reddit.com" || h.endsWith(".reddit.com") || h === "redd.it";
  } catch { return false; }
}

/**
 * Reddit thinness. A reddit clip is thin when its body (below the
 * H1, above the `## Source` footer) has NO meaningful content line — a bare
 * Telegram URL stub. A browser-Web-Clipper thread OR an enriched
 * `## Crawled content` section (real post text / comments) is rich → skipped.
 * Meaningful = a line that is not blank, a heading, an HTML comment, an image,
 * a template italic, a bare URL, a bare markdown-link line, or a placeholder.
 */
const REDDIT_TEMPLATE_SECTIONS = new Set([
  "what this thread is about",
  "best insights from the thread",
  "promotion candidate",
]);

export function isThinRedditBody(body) {
  if (!body) return true;
  const srcIdx = body.lastIndexOf("\n## Source");
  const main = srcIdx >= 0 ? body.slice(0, srcIdx) : body;
  let inTemplateSection = false;
  for (const raw of main.split(/\r?\n/)) {
    const l = raw.trim();
    if (!l) continue;
    const h = l.match(/^#{1,6}\s+(.*)$/);
    if (h) {
      inTemplateSection = REDDIT_TEMPLATE_SECTIONS.has(h[1].trim().toLowerCase());
      continue;
    }
    if (inTemplateSection) continue;
    if (/^<!--/.test(l)) continue;
    if (/^!\[/.test(l)) continue;
    if (/^\*\(.*\)\*$/.test(l)) continue;
    if (/^https?:\/\/\S+$/.test(l)) continue;
    if (/^\[[^\]]*\]\(https?:\/\/\S+\)$/.test(l)) continue;
    if (PLACEHOLDER_LINE(l)) continue;
    return false;
  }
  return true;
}

/**
 * Instagram source-host test. instagram.com / *.instagram.com
 * (www./m. aliases). Mirrors isRedditHost.
 */
export function isInstagramHost(sourceUrl) {
  if (!sourceUrl) return false;
  try {
    const h = new URL(String(sourceUrl).replace(/^["']|["']$/g, "").trim())
      .hostname.toLowerCase().replace(/^www\./, "");
    return h === "instagram.com" || h.endsWith(".instagram.com");
  } catch { return false; }
}

export function isThinInstagramBody(body) {
  if (!body) return true;
  const m = body.match(/^## Crawled content\b/m);
  if (!m) return true;
  let section = body.slice(m.index);
  const nxt = section.slice(1).match(/^## (?!Crawled content)/m);
  if (nxt) section = section.slice(0, nxt.index + 1);
  const hasTranscript = /^### Transcript\b/m.test(section);
  const hasSlides = /^### Slides\b/m.test(section);
  return !(hasTranscript || hasSlides);
}
