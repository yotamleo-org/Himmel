#!/usr/bin/env node
// follow-roster.mjs — X-follow-list scorer: roster + handle-normalization lib.
// Pure (filesystem-only, no network).

import { readFileSync } from "node:fs";
import { listClipFiles } from "./clip-lookup.mjs";
import { parse, fmList, fmScalar } from "./frontmatter.mjs";

/**
 * Normalize a raw handle/URL/mention into a bare lowercase handle: strip
 * a leading `@`, strip an `https://(x|twitter).com/` wrapper, drop any
 * trailing path/query/fragment, lowercase.
 */
export function normalizeHandle(raw) {
  let h = String(raw ?? "").trim();
  h = h.replace(/^(https?:\/\/)?(www\.|mobile\.)?(x|twitter)\.com\//i, "");
  h = h.split(/[/?#]/)[0];
  h = h.replace(/^@/, "");
  return h.toLowerCase();
}

const LIST_HANDLE_RE = /\[@([A-Za-z0-9_]+)\]/g;

function parseListHandles(listPath) {
  const set = new Set();
  let text;
  try {
    text = readFileSync(listPath, "utf8");
  } catch {
    return set;
  }
  for (const m of text.matchAll(LIST_HANDLE_RE)) {
    set.add(normalizeHandle(m[1]));
  }
  return set;
}

function clipHandle(path) {
  let text;
  try {
    text = readFileSync(path, "utf8");
  } catch {
    return null;
  }
  const { lines, bounds } = parse(text);
  if (!bounds) return null;
  const authors = fmList(lines, bounds.close, "author");
  if (authors.length) return normalizeHandle(authors[0]);
  const tweetAuthor = fmScalar(lines, bounds.close, "tweet_author");
  if (tweetAuthor) return normalizeHandle(tweetAuthor);
  return null;
}

/**
 * Resolve the follow roster: the union of every handle in the curated
 * list (clipCount from the corpus tally, may be 0) and every corpus
 * handle with clipCount >= minClips. Deduped on normalized handle.
 */
export function resolveRoster(vaultRoot, listPath, { minClips = 2 } = {}) {
  const inListSet = parseListHandles(listPath);

  const counts = new Map();
  for (const file of listClipFiles(vaultRoot)) {
    const handle = clipHandle(file);
    if (!handle) continue;
    counts.set(handle, (counts.get(handle) || 0) + 1);
  }

  const handles = new Set([...inListSet, ...counts.keys()]);
  const roster = [];
  for (const handle of handles) {
    const clipCount = counts.get(handle) || 0;
    const inList = inListSet.has(handle);
    if (!inList && clipCount < minClips) continue;
    roster.push({ handle, clipCount, inList });
  }
  return roster;
}
