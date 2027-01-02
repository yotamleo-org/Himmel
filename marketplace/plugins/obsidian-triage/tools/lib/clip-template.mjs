/**
 * clip-template.mjs: the form for the text of a note the bot saves.
 * Himmel's own forms are the files in tools/clip-templates, one for each kind of
 * link; buildClip writes every note with them, and the nightly run adds to such a
 * note above "## Source". A form of the user's replaces them: for one vault
 * <vault>/.clip-templates/<kind>.md, or <vault>/.clip-template.md for all kinds;
 * for all vaults ~/.himmel/clip-templates/<kind>.md.
 * Title and link also stand in the frontmatter, which a form never changes: the
 * other steps find a clip by them.
 */
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { replaceIfUnchanged } from "./clip-queue.mjs";
import { siteOf } from "./clip-settings.mjs";
import { insertScalar } from "./frontmatter.mjs";

export const KINDS = ["page", "x", "reddit", "repos"];
const WORDS = ["title", "link", "date", "why", "text", "sent"];
const WORD_RE = /\{\{\s*([^{}]*?)\s*\}\}/g;

/** The kind of a link; null for a message without one. */
export const kindOf = (link) => (link ? siteOf(link) || "page" : null);

/** Himmel's own form for a kind; "note" is the one for a message without a link. */
export const himmelForm = (kind) => readFileSync(fileURLToPath(new URL(`../clip-templates/${kind}.md`, import.meta.url)), "utf8").replace(/\r\n/g, "\n").trim();

/** Where the user's own form for a kind may stand, the nearest one first. */
export function ownPlaces(vault, kind) {
  return [
    ...(vault ? [{ name: `.clip-templates/${kind}.md`, path: join(vault, ".clip-templates", `${kind}.md`) }, { name: ".clip-template.md", path: join(vault, ".clip-template.md") }] : []),
    { name: `~/.himmel/clip-templates/${kind}.md`, path: join(homedir(), ".himmel", "clip-templates", `${kind}.md`) },
  ];
}

export const cleanForm = (text) => text.replace(/\r\n/g, "\n").trim();

/** Throws for a form nothing can be saved with. */
export function checkForm(name, form) {
  if (!form) throw new Error(`${name} is empty`);
  const known = WORDS.map((w) => `{{${w}}}`).join(" ");
  for (const [word, key] of form.matchAll(WORD_RE)) {
    if (!WORDS.includes(key)) throw new Error(`${name}: ${word} is not known (known: ${known})`);
  }
}

function readOwn({ name, path }) {
  let form;
  try {
    form = cleanForm(readFileSync(path, "utf8"));
  } catch (e) {
    if (e.code === "ENOENT") return null;
    throw new Error(`${name} cannot be read (${e.code || e.message})`);
  }
  checkForm(name, form);
  return form;
}

/** The user's own form for this kind, { name, form }, or null while Himmel's counts. */
export function ownForm(vault, kind, places = kind ? ownPlaces(vault, kind) : []) {
  for (const place of places) {
    const form = readOwn(place);
    if (form) return { name: place.name, form };
  }
  return null;
}

/** The form with its words filled in. A word with nothing to say leaves no gap. */
export function fillForm(form, values) {
  return form.replace(WORD_RE, (word, key) => (values[key] ? word : "")).replace(/\n{3,}/g, "\n\n").trim().replace(WORD_RE, (_, key) => values[key]);
}

/** The words a user sent with a link, without the link. */
export const whyOf = (sent) => String(sent || "").replace(/https?:\/\/\S+/gi, "").replace(/[ \t]{2,}/g, " ").trim();

const bodyOf = (note) => note.slice(note.indexOf("\n---\n", 4) + 5);

/** What the steps after saving added to the note: the lines that were not in it when it was saved. */
function addedText(now, saved) {
  const a = bodyOf(now).split("\n"), b = bodyOf(saved).split("\n");
  let top = 0, end = 0;
  while (top < b.length && a[top] === b[top]) top++;
  while (end < b.length - top && a.at(-1 - end) === b.at(-1 - end)) end++;
  return a.slice(top, a.length - end).join("\n").trim();
}

/** Put the saved note into the user's form. Returns false when the note was
 * changed by somebody else meanwhile; it then stays as it is. */
export function applyTemplate(path, form, { title, link, sent, date, saved }) {
  const raw = readFileSync(path);
  const note = raw.toString("utf8");
  const words = String(sent || "").trim();
  const values = {
    title,
    link: link || "",
    date,
    why: whyOf(words),
    sent: words,
    text: addedText(note, saved),
  };
  return replaceIfUnchanged(path, raw, insertScalar(`${note.slice(0, -bodyOf(note).length)}\n${fillForm(form, values)}\n`, "clip_form", "own"));
}
