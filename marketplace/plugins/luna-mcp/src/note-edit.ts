import { isDeepStrictEqual } from "node:util";
import { parseDocument, stringify } from "yaml";
import { MAX_FRONTMATTER_CHARS } from "./paths.js";

export type EditErrorKind = "no-match" | "many-matches" | "bad-frontmatter" | "bad-text";

export class EditError extends Error {
  readonly kind: EditErrorKind;
  readonly count: number;
  constructor(kind: EditErrorKind, count = 0) {
    super(kind);
    this.kind = kind;
    this.count = count;
  }
}

export interface Stamp {
  provider: string;
  principal: string;
  keyId: string;
  at: string;
  agent?: string;
}

const BOM = "﻿";
const MAX_YAML_ALIASES = 100;
const KEY_LINE = /^("(?:[^"\\]|\\.)*"|'(?:[^']|'')*'|[^\s#"'?{[&*!|>-](?:.*?[^ \t])??)[ \t]*:(?:[ \t]|$)/;
const STAMP_KEYS = { provider: "pa_written_by", principal: "pa_principal", keyId: "pa_key_id", at: "pa_written_at", agent: "pa_agent_claimed" } as const;

export const toLf = (text: string): string => text.replace(/\r\n/g, "\n");

export function decodeUtf8(bytes: Uint8Array): string {
  try {
    return new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes);
  } catch {
    throw new EditError("bad-text");
  }
}

function occurrences(text: string, part: string): { count: number; at: number } {
  const fallback = new Int32Array(part.length);
  for (let i = 1, matched = 0; i < part.length; i++) {
    while (matched > 0 && part[i] !== part[matched]) matched = fallback[matched - 1] as number;
    if (part[i] === part[matched]) matched++;
    fallback[i] = matched;
  }
  let count = 0;
  let at = -1;
  for (let i = 0, matched = 0; i < text.length; i++) {
    while (matched > 0 && text[i] !== part[matched]) matched = fallback[matched - 1] as number;
    if (text[i] === part[matched]) matched++;
    if (matched === part.length) {
      if (count++ === 0) at = i + 1 - matched;
      matched = fallback[matched - 1] as number;
    }
  }
  return { count, at };
}

export function applyEdits(text: string, edits: readonly { oldText: string; newText: string }[]): string {
  let out = text;
  for (const { oldText, newText } of edits) {
    if (oldText === "") throw new EditError("bad-text");
    const { count, at } = occurrences(out, oldText);
    if (count !== 1) throw new EditError(count === 0 ? "no-match" : "many-matches", count);
    out = out.slice(0, at) + newText + out.slice(at + oldText.length);
  }
  return out;
}

const closingLine = (lines: readonly string[]): number =>
  lines[0]?.trimEnd() === "---" ? lines.findIndex((l, i) => i > 0 && (l.trimEnd() === "---" || l.trimEnd() === "...")) : -1;

interface Header {
  bom: string;
  inner: string[];
  close: string;
  rest: string[];
}

function splitHeader(text: string): Header | null {
  const bom = text.startsWith(BOM) ? BOM : "";
  const lines = text.slice(bom.length).split("\n");
  if (lines[0]?.trimEnd() !== "---") return null;
  const end = closingLine(lines);
  if (end < 0) throw new EditError("bad-frontmatter");
  const inner = lines.slice(1, end);
  capped(inner);
  return { bom, inner, close: lines[end] as string, rest: lines.slice(end + 1) };
}

function capped(lines: readonly string[]): string {
  const header = lines.join("\n");
  if (header.length > MAX_FRONTMATTER_CHARS) throw new EditError("bad-frontmatter");
  return header;
}

const joinHeader = (h: Header, inner: readonly string[]): string => `${h.bom}${["---", ...inner, h.close, ...h.rest].join("\n")}`;

function withNewHeader(text: string, inner: readonly string[]): string {
  const bom = text.startsWith(BOM) ? BOM : "";
  return `${bom}${["---", ...inner, "---", ""].join("\n")}${text.slice(bom.length)}`;
}

function parseHeader(lines: readonly string[]): Record<string, unknown> {
  const source = capped(lines);
  let data: unknown;
  try {
    const doc = parseDocument(source, { uniqueKeys: true, merge: true });
    if (doc.errors.length > 0 || doc.warnings.length > 0) throw new EditError("bad-frontmatter");
    data = doc.toJS({ maxAliasCount: MAX_YAML_ALIASES });
  } catch {
    throw new EditError("bad-frontmatter");
  }
  if (data === null || data === undefined) return {};
  if (typeof data !== "object" || Array.isArray(data)) throw new EditError("bad-frontmatter");
  return data as Record<string, unknown>;
}

interface Block {
  start: number;
  end: number;
  key: string;
}

function keyOf(raw: string): string {
  if (!raw.startsWith('"') && !raw.startsWith("'")) return raw;
  return String(parseDocument(raw).toJS());
}

function blocksOf(lines: readonly string[]): Block[] {
  const blocks: Block[] = [];
  for (let i = 0; i < lines.length; i++) {
    const raw = KEY_LINE.exec(lines[i] as string)?.[1];
    if (raw === undefined) continue;
    let end = i + 1;
    for (let j = i + 1; j < lines.length; j++) {
      const line = lines[j] as string;
      if (/^[ \t]+\S/.test(line) || /^-([ \t]|$)/.test(line)) end = j + 1;
      else if (line.trim() !== "") break;
    }
    blocks.push({ start: i, end, key: keyOf(raw) });
    i = end - 1;
  }
  return blocks;
}

function emit(key: string, value: unknown): string[] {
  try {
    return stringify({ [key]: value }, { lineWidth: 0 }).replace(/\n$/, "").split("\n");
  } catch (e) {
    if (e instanceof RangeError) throw new EditError("bad-frontmatter");
    throw e;
  }
}

export function setFrontmatter(text: string, set: Record<string, unknown>, remove: readonly string[]): string {
  const header = splitHeader(text);
  const added = Object.keys(set);
  if (!header) {
    if (added.length === 0) return text;
    const inner = added.flatMap((k) => emit(k, set[k]));
    parseHeader(inner);
    return withNewHeader(text, inner);
  }
  const expected: Record<string, unknown> = { ...parseHeader(header.inner) };
  for (const key of remove) delete expected[key];
  Object.assign(expected, set);
  const inner = [...header.inner];
  const written = new Set<string>();
  for (const block of blocksOf(inner).reverse()) {
    if (Object.hasOwn(set, block.key)) {
      inner.splice(block.start, block.end - block.start, ...emit(block.key, set[block.key]));
      written.add(block.key);
    } else if (remove.includes(block.key)) {
      inner.splice(block.start, block.end - block.start);
    }
  }
  for (const key of added) if (!written.has(key)) inner.push(...emit(key, set[key]));
  if (!isDeepStrictEqual(parseHeader(inner), expected)) throw new EditError("bad-frontmatter");
  return joinHeader(header, inner);
}

export function stamp(text: string, s: Stamp): string {
  const header = splitHeader(text);
  const inner = [...(header?.inner ?? [])];
  for (const block of blocksOf(inner).reverse()) {
    if (inner[block.start]?.startsWith("pa_")) inner.splice(block.start, block.end - block.start);
  }
  if (Object.keys(parseHeader(inner)).some((k) => k.trim().toLowerCase().startsWith("pa_"))) throw new EditError("bad-frontmatter");
  for (const [field, key] of Object.entries(STAMP_KEYS)) {
    const value = s[field as keyof Stamp];
    if (value !== undefined) inner.push(...emit(key, value));
  }
  parseHeader(inner);
  return header ? joinHeader(header, inner) : withNewHeader(text, inner);
}

export function readStamp(text: string): Stamp | null {
  let data: Record<string, unknown>;
  try {
    const header = splitHeader(text);
    if (!header) return null;
    data = parseHeader(header.inner);
  } catch {
    return null;
  }
  const provider = data[STAMP_KEYS.provider];
  const principal = data[STAMP_KEYS.principal];
  const keyId = data[STAMP_KEYS.keyId];
  const at = data[STAMP_KEYS.at];
  const agent = data[STAMP_KEYS.agent];
  if (typeof provider !== "string" || typeof principal !== "string" || typeof keyId !== "string" || typeof at !== "string") return null;
  return { provider, principal, keyId, at, ...(typeof agent === "string" ? { agent } : {}) };
}

interface Heading {
  line: number;
  level: number;
  underlined: boolean;
}

interface Section {
  bodyStart: number;
  end: number;
  underlinedNext: boolean;
}

type Trim = (text: string) => string;

function trimBlanks(text: string): string {
  let start = 0;
  let end = text.length;
  while (start < end && (text[start] === " " || text[start] === "\t")) start++;
  while (end > start && (text[end - 1] === " " || text[end - 1] === "\t")) end--;
  return text.slice(start, end);
}

const RULE = /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/;
const UNDERLINE = /^ {0,3}(=+|-+)[ \t]*$/;
const LIST_ITEM = /^ {0,3}(?:[-+*]|\d{1,9}[.)])(?:[ \t]|$)/;
const INTERRUPTING_ITEM = /^ {0,3}(?:[-+*]|1[.)])[ \t]+\S/;
const QUOTE_OR_ROW = /^ {0,3}[>|]/;
const DELIMITER_CELL = /^:?-+:?$/;
const HTML_BLOCK = /^ {0,3}<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|search|section|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?=\s|\/?>|$)/i;

function isTableDelimiter(line: string, trim: Trim): boolean {
  if (!line.includes("|")) return false;
  let row = trim(line);
  if (row.startsWith("|")) row = row.slice(1);
  if (row.endsWith("|")) row = row.slice(0, -1);
  return row.split("|").every((cell) => DELIMITER_CELL.test(trim(cell)));
}

type BlockKind = "list" | "html" | "other" | null;

function closesFence(mark: RegExpExecArray | null, fence: string): boolean {
  return Boolean(mark && mark[1]?.startsWith(fence) && mark[2]?.trim() === "");
}

function openingFence(mark: RegExpExecArray | null): string | null {
  if (!mark || (mark[1]?.startsWith("`") && mark[2]?.includes("`"))) return null;
  return mark[1] as string;
}

function isIndentedListContinuation(block: BlockKind, line: string): boolean {
  return block === "list" && /^(?: {2}|\t)/.test(line);
}

function stepBodyBlock(
  line: string,
  lineIndex: number,
  block: BlockKind,
  paragraph: number | null,
  trim: Trim,
): { block: BlockKind; paragraph: number | null } {
  if (block === "html") return { block, paragraph };
  if (HTML_BLOCK.test(line) && !isIndentedListContinuation(block, line)) return { block: "html", paragraph: null };
  if (RULE.test(line)) return { block: null, paragraph: null };
  if (QUOTE_OR_ROW.test(line) || isTableDelimiter(line, trim) || (paragraph === null ? LIST_ITEM : INTERRUPTING_ITEM).test(line)) {
    return { block: LIST_ITEM.test(line) ? "list" : "other", paragraph: null };
  }
  if (block === null && paragraph === null && !/^(?: {4}|\t)/.test(line)) return { block, paragraph: lineIndex };
  return { block, paragraph };
}

function headingsOf(lines: readonly string[], first: number, trim: Trim = trimBlanks): Heading[] {
  const headings: Heading[] = [];
  let fence: string | null = null;
  let paragraph: number | null = null;
  let block: BlockKind = null;
  let blank = false;
  for (let i = first; i < lines.length; i++) {
    const line = lines[i] as string;
    const mark = /^ {0,3}(`{3,}|~{3,})(.*)$/s.exec(line);
    if (fence !== null) {
      if (closesFence(mark, fence)) {
        fence = null;
        blank = block !== "html";
      }
      continue;
    }
    if (line.trim() === "") {
      paragraph = null;
      blank = true;
      continue;
    }
    if (blank && !isIndentedListContinuation(block, line)) block = null;
    blank = false;
    const openedFence = openingFence(mark);
    const underline = paragraph === null ? undefined : UNDERLINE.exec(line)?.[1];
    const hashes = /^ {0,3}(#{1,6})(?:[ \t]|$)/.exec(line)?.[1];
    if (openedFence !== null) {
      fence = openedFence;
      paragraph = null;
    } else if (underline) {
      headings.push({ line: paragraph as number, level: underline.startsWith("=") ? 1 : 2, underlined: true });
      paragraph = null;
    } else if (hashes) {
      headings.push({ line: i, level: hashes.length, underlined: false });
      paragraph = null;
      if (block !== "html") block = null;
    } else {
      ({ block, paragraph } = stepBodyBlock(line, i, block, paragraph, trim));
    }
  }
  return headings;
}

const bodyStartsAt = (text: string): number => closingLine(text.replace(BOM, "").split("\n")) + 1;

export function sectionsReadDifferentlyBefore(text: string): boolean {
  const unix = toLf(text);
  const lines = unix.split("\n");
  const first = bodyStartsAt(unix);
  return !isDeepStrictEqual(headingsOf(lines, first), headingsOf(lines, first, (part) => part.trim()));
}

function findSection(text: string, heading: string): Section {
  const lines = text.split("\n");
  const offsets: number[] = [0];
  for (const line of lines) offsets.push((offsets[offsets.length - 1] as number) + line.length + 1);
  const headings = headingsOf(lines, bodyStartsAt(text));
  const wanted = heading.trimEnd();
  const matches = headings.filter((h) => !h.underlined && (lines[h.line] as string).trimEnd() === wanted);
  const [match] = matches;
  if (matches.length !== 1 || !match) throw new EditError(matches.length === 0 ? "no-match" : "many-matches", matches.length);
  const next = headings.find((h) => h.line > match.line && h.level <= match.level);
  const at = (line: number): number => Math.min(offsets[line] as number, text.length);
  return { bodyStart: at(match.line + 1), end: next ? at(next.line) : text.length, underlinedNext: next?.underlined ?? false };
}

const endLine = (text: string): string => (text === "" || text.endsWith("\n") ? text : `${text}\n`);

const apart = (before: string, section: Section): string => (section.underlinedNext && !before.endsWith("\n\n") ? `${before}\n` : before);

export function replaceSection(text: string, heading: string, content: string): string {
  const section = findSection(text, heading);
  return apart(endLine(text.slice(0, section.bodyStart)) + endLine(content), section) + text.slice(section.end);
}

export function appendText(text: string, content: string, heading?: string): string {
  const section = heading === undefined ? undefined : findSection(text, heading);
  const end = section?.end ?? text.length;
  const part = text.slice(0, end);
  let length = part.length;
  while (part[length - 1] === "\n") length--;
  const kept = part.slice(0, length);
  const tail = part.slice(kept.length);
  const before = endLine(kept) + content + (content.endsWith("\n") ? tail.slice(1) : tail);
  return (section ? apart(before, section) : before) + text.slice(end);
}
