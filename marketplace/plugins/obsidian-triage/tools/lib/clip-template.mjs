/**
 * clip-template.mjs: the user's own form for the text of a note the bot saves.
 * <vault>/.clip-template.md holds it; without the file a note looks as always.
 * Title and link also stand in the frontmatter, which a template never changes:
 * the other steps find a clip by them.
 */
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { replaceIfUnchanged } from "./clip-queue.mjs";
import { insertScalar } from "./frontmatter.mjs";

export const TEMPLATE_FILE = ".clip-template.md";
const WORDS = ["title", "link", "date", "why", "text"];
const WORD_RE = /\{\{\s*([^{}]*?)\s*\}\}/g;

export function loadTemplate(vault) {
  let template;
  try {
    template = readFileSync(join(vault, TEMPLATE_FILE), "utf8").replace(/\r\n/g, "\n").trim();
  } catch (e) {
    if (e.code === "ENOENT") return null;
    throw new Error(`${TEMPLATE_FILE} cannot be read (${e.code || e.message})`);
  }
  if (!template) throw new Error(`${TEMPLATE_FILE} is empty`);
  const known = WORDS.map((w) => `{{${w}}}`).join(" ");
  for (const [word, name] of template.matchAll(WORD_RE)) {
    if (!WORDS.includes(name)) throw new Error(`${TEMPLATE_FILE}: ${word} is not known (known: ${known})`);
  }
  return template;
}

/** What the steps after saving added to the note: its text without the title
 * line, the sent words and the closing link. */
function addedText(body, sent) {
  let rest = body.replace(/^\s*# .*\n/, "").trimStart();
  if (sent && rest.startsWith(sent)) rest = rest.slice(sent.length);
  const end = rest.lastIndexOf("\n## Source\n");
  return (end < 0 ? rest : rest.slice(0, end)).trim();
}

/** Put the saved note into the user's form. Returns false when the note was
 * changed by somebody else meanwhile; it then stays as it is. */
export function applyTemplate(path, template, { link, sent, date }) {
  const raw = readFileSync(path);
  const note = raw.toString("utf8");
  const close = note.indexOf("\n---\n", 4) + 5;
  const body = note.slice(close);
  const words = String(sent || "").trim();
  const values = {
    title: (body.match(/^# (.*)$/m) || ["", ""])[1],
    link: link || "",
    date,
    why: words.replace(/https?:\/\/\S+/gi, "").replace(/[ \t]{2,}/g, " ").trim(),
    text: addedText(body, words),
  };
  const filled = template.replace(WORD_RE, (_, name) => values[name]).replace(/\n{3,}/g, "\n\n");
  return replaceIfUnchanged(path, raw, insertScalar(`${note.slice(0, close)}\n${filled}\n`, "clip_form", "own"));
}
