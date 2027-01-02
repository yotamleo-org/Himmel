/**
 * clip-settings.mjs: what the user switched off for clips in this vault.
 * <vault>/.clip-settings.json holds {"sources": {"all"|"browser"|"telegram"|"x"|
 * "reddit"|"repos": true|false}}. A missing file or key means on. A file that
 * cannot be read stops the caller: a switch must not turn itself back on.
 * clip_settings.py is the same for the Python tools.
 */
import { readFileSync } from "node:fs";
import { join } from "node:path";

export const SETTINGS_FILE = ".clip-settings.json";
const NAMES = {
  all: "clips",
  browser: "clips from the browser",
  telegram: "clips from Telegram",
  x: "posts on X",
  reddit: "Reddit",
  repos: "GitHub and Bitbucket",
};
const OWN_FORM = "the note has your own form and stays as it is";
const HOSTS = [
  ["x", ["x.com", "twitter.com"]],
  ["reddit", ["reddit.com", "redd.it"]],
  ["repos", ["github.com", "bitbucket.org"]],
];

const isObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);

export function loadSources(vault) {
  let text;
  try {
    text = readFileSync(join(vault, SETTINGS_FILE), "utf8");
  } catch (e) {
    if (e.code === "ENOENT") return {};
    throw new Error(`${SETTINGS_FILE} cannot be read (${e.code || e.message})`);
  }
  let doc;
  try {
    doc = JSON.parse(text);
  } catch {
    throw new Error(`${SETTINGS_FILE} is not valid JSON`);
  }
  const sources = isObject(doc) ? (doc.sources === undefined ? {} : doc.sources) : null;
  if (!isObject(sources)) throw new Error(`${SETTINGS_FILE}: "sources" must hold names with true or false`);
  for (const [k, v] of Object.entries(sources)) {
    if (!Object.hasOwn(NAMES, k)) throw new Error(`${SETTINGS_FILE}: unknown source "${k}" (known: ${Object.keys(NAMES).join(", ")})`);
    if (typeof v !== "boolean") throw new Error(`${SETTINGS_FILE}: "${k}" must be true or false`);
  }
  return sources;
}

export function siteOf(source) {
  let host;
  try {
    host = new URL(String(source || "").trim().replace(/^["']|["']$/g, "")).hostname.replace(/\.$/, "");
  } catch {
    return null;
  }
  const row = HOSTS.find(([, names]) => names.some((n) => host === n || host.endsWith(`.${n}`)));
  return row ? row[0] : null;
}

/** The words for what is switched off, or null. `via` is the note's clipped_via;
 * a note without one came from the browser. */
export function offReason(sources, { source, via }) {
  const from = via ? (via === "telegram" ? "telegram" : null) : "browser";
  const hit = ["all", from, siteOf(source)].find((k) => k && sources[k] === false);
  return hit ? `${NAMES[hit]} ${hit === "reddit" ? "is" : "are"} switched off` : null;
}

/** The same for a note that exists, from its frontmatter. A note in the user's
 * own form (clip-template.mjs) is finished: nothing is added to it. */
export function noteOff(vault, fm) {
  if (fm.clip_form === "own") return OWN_FORM;
  return offReason(loadSources(vault), { source: fm.source, via: (fm.clipped_via || "").replace(/^["']|["']$/g, "") });
}
