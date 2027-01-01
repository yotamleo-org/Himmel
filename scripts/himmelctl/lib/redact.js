'use strict';

const fs = require('fs');
const path = require('path');

const REDACTED = '‹redacted›';

const TOKEN_SHAPES = [
  /ghs_[A-Za-z0-9_.-]{100,}/g,
  /\bgh[pousr]_[A-Za-z0-9]{20,}\b/g,
  /\bgithub_pat_[A-Za-z0-9_]{20,}\b/g,
  /\bxox[abprs]-[A-Za-z0-9-]{10,}\b/g,
  /\bAKIA[0-9A-Z]{16}\b/g,
  /\bsk-[A-Za-z0-9_-]{16,}\b/g,
  /\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*\b/g,
  /\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{12,}/gi,
];
const LATE_SHAPES = [
  /(?:\bgh[pousr]_|gh[pousr]_(?=[A-Za-z0-9]{36}|(?=[A-Za-z]{0,19}[0-9])[A-Za-z0-9]{20}))[A-Za-z0-9]{20,}/g,
  /(?:\bgithub_pat_|github_pat_(?=[A-Za-z0-9]{20}))[A-Za-z0-9_]{20,}/g,
  /xox[abprs]-[A-Za-z0-9-]{10,}/g,
  /(?<![A-Z])AKIA[0-9A-Z]{16,}/g,
  /(?<![A-Za-z])sk-[A-Za-z0-9_-]{16,}\b/g,
  /(?<![A-Za-z])eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*\b/g,
  /(?<![A-Za-z])(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{12,}/gi,
];
const SECRET_ASSIGN = /\b([A-Za-z0-9_]*(?:TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|COOKIE|CREDENTIAL)[A-Za-z0-9_]*)(\s*[=:]\s*)(?!‹)(["']?)[^\s"',;)]{4,}\3/gi;
const LONG_RUN = /(?<![A-Za-z0-9/_.-])[A-Za-z0-9_-]{32,}(?![A-Za-z0-9/_.-])/g;

const MORE = '\uFDD0';
const SETTING = '(?:--[a-z]|[a-z]+://|(?:[A-Z][A-Z0-9]*|[a-z]{1,11})=[\\w‹$/.]|(?:[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+|[a-z]+(?:_[a-z]+)+)\\s*[:=])';
const PART = '[A-Za-z0-9._~+/=‹›-]';
const REST = new RegExp(`${MORE}(\\s+)(?!${SETTING})(?=${PART}{12}|(?=${PART}{4})${PART}*(?:[0-9+/~‹]|[a-z][A-Z]))${PART}+`, 'g');
const REST_LATE = new RegExp(`(?<![A-Za-z])((?:Bearer|Basic)\\s+)(?![\\w-]+=${REDACTED}(?!${PART}))${PART}{12,}`, 'gi');
const REST_JOINED = new RegExp(`(?<=${REDACTED})${REDACTED}${PART}+`, 'g');
const JOINED = new RegExp(`${MORE}(?!\\s)`, 'g');
const NAME = `${SETTING}|[A-Za-z][\\w.-]*(?:\\s*:\\s|\\s+=\\s|=[\\w‹$/])`;
const PROSE = `(?:(?:tokens?|auth|header|scheme)|(?<=[\\r\\n]\\s*)[A-Za-z][a-z]+|[A-Za-z][a-z]+(?=[.,:!?]?[^\\S\\r\\n]+[a-z]+(?:[\\s.,:;!?]|$)))[.,:;!?]?(?!${PART})`;
const REST_SHORT = new RegExp(`${MORE}(?:(\\s+)(?=${PART}{4})(?!${NAME}|${PROSE})${PART}+)?`, 'g');
const KEPT = new RegExp(`${MORE}([^\\S\\r\\n]+(?![A-Z][A-Z0-9_]*=)[A-Za-z][\\w.-]*=)(?=\\w)${PART}{4,}`, 'g');
const OPEN = '\uFDD1';
const CUT = '\uFDD2';
const KEYED = '\\b(?=[A-Za-z0-9_]*?(?:TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|COOKIE|CREDENTIAL))[A-Za-z0-9_]+';
const QUOTE_OPENS = new RegExp(`${KEYED}\\\\*["']?\\s*[=:]\\s*\\\\*["']`, 'gi');
const QUOTED = new RegExp(`(["'])${OPEN}(?:(?!\\1)(?:[^\\\\\\r\\n]|\\\\.)){4,}`, 'y');
const OPENER = new RegExp(`(?<!\\\\)\\\\*["']${OPEN}`, 'g');
const LINE_END = '\\n[^\\S\\n]*(?:\\n|(?:export\\s+|set\\s+)?[A-Za-z_][\\w.-]*[^\\S\\n]*[=:][^\\S\\n]*(?:[\\w‹$/]|["\'](?=\uFDD1?[^\\s,;)}\\]\uFDD1])))';
const QUOTED_NEXT = new RegExp(`(${MORE}\\s+\\\\*(["']))(?!${SETTING})[^\\s"'\\\\${MORE}]{4,}(?=\\\\*\\2(?!\\s*[:=]))`, 'g');
const LINES = new RegExp(`(["'])${OPEN}(?:(?!\\1|${LINE_END})(?:[^\\\\]|\\\\[\\s\\S])){4,8000}(?=\\1(?![A-Za-z0-9]))`, 'y');
const DEEP = new RegExp(`(\\\\+(["']))${OPEN}(?:(?!\\2|\\\\\\2|\\1)(?:\\\\+[^\\\\\\r\\n]|[^\\\\\\r\\n])){4,}`, 'y');
const NEXT = '[A-Za-z][\\w.-]+(?:=(?![=\\s,;)]|$)|:)';
const SHORT_HEAD = new RegExp(`${KEYED}\\s*[=:]\\s*(?=[^\\s"']{4})(?!\\d{1,3}(?:,\\d{3})+(?!\\w))(?:(?:‹[^\\s"',;)‹${CUT}]*){1,8}|[^\\s"',;)‹${CUT}]{1,3})(?=[,;)][^\\s"',;)])`, 'gi');
const TAIL = new RegExp(`([^\\s"',;)‹›=:${CUT}]{1,3})?${CUT}((?:[,;)]+(?!${NEXT}|[.:!?\\]}>|]*(?:[\\s"']|$))[^\\s"',;)]+)+)?`, 'g');
const PAIR = '[^\\s;"\',=]+=[^\\s;"\']*';
const FIRST_PAIR = '[^\\s;"\',=]{1,256}=[^\\s;"\']{0,512}';
const PAIRS = new RegExp(`(\\b(?=[A-Za-z0-9_]*?COOKIE)[A-Za-z0-9_]+\\s*:\\s*)(?:${REDACTED}|${FIRST_PAIR})(?:;\\s*(?:${PAIR}|HttpOnly|Secure|Partitioned))+`, 'gi');
const BARE_PART = '(?:[^\\s"\'\\\\{}[\\],;)]|\\\\[^\\s"\'\\\\])';
const BARE = new RegExp(`(${KEYED}\\\\*["']\\s*[=:]\\s*)(?!(?:true|false|null|undefined|none)(?![\\w-]))((?:(?:Bearer|Basic)[^\\S\\r\\n]+)?${BARE_PART}{4,}(?:[,;)](?!${NEXT})${BARE_PART}+)*)`, 'gi');
const DASHED = '\\b[A-Za-z0-9_]*[Aa][Pp][Ii]-[Kk][Ee][Yy][A-Za-z0-9_]*\\\\*["\']?\\s*[=:]\\s*';
const WORD = '[A-Za-z][a-z]{0,10}[.,:;!?]?(?=[\\s"\'\\\\)\\]}]|$)';
const SCHEME = '[\\w-]{0,64}(?:[Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc])';
const DASHED_OPENS = new RegExp(`${DASHED}\\\\*["']`, 'g');
const DASHED_SCHEME = new RegExp(`(${DASHED})${SCHEME}[^\\S\\r\\n]+(?!${NAME}|${PROSE})${BARE_PART}{4,}`, 'g');
const DASHED_BARE = new RegExp(`(${DASHED})(?!(?<!--[\\w-]{0,80}=)${WORD})${BARE_PART}{4,}(?:[,;)](?!${NEXT})${BARE_PART}+)*`, 'g');
const anyCase = (w) => w.replace(/[A-Z]/g, (c) => `[${c}${c.toLowerCase()}]`);
const HELD = `\\b[A-Za-z0-9_]{0,64}${anyCase('(?:TOKEN|SECRET|PASSWORD|PASSWD|API[_-]?KEY|COOKIE|CREDENTIAL)')}[A-Za-z0-9_]{0,64}`;
const TAILED = `(?:${HELD}(?:-[A-Za-z0-9_]{1,64}){1,8}\\\\*["']?\\s*(?:=>|[=:])\\s*|${HELD}\\\\*["']?\\s*=>\\s*)`;
const PLAIN_END = /-(?:count|budget|limit|type|expiry|name|id|file|scan|check|sync|tool|policy|manager|doc|launch|query|output|stub|backed|nonempty|f1)\\*["']?\s*(?:=>|[=:])\s*\\*["']?$/i;
const COUNTS = /tokens|token_?(?:count|budget|limit|usage|used|total)/i;
const KEYLIKE = /^(?=[^\s"'\\/.:,;]*[0-9])(?=[^\s"'\\/.:,;]*[A-Za-z])[^\s"'\\/.:,;]{12,}(?![^\s"'\\,;)\]}.:])/;
const CODE = /^[A-Za-z_][A-Za-z_]*[.(]/;
const kept = (lead, value) => (PLAIN_END.test(lead) && !KEYLIKE.test(value)) || (COUNTS.test(lead) && /^[\d.]+(?=$|[\s"'\\;)\]}]|,(?![^\s"'\\,;)\]}]*[A-Za-z]))/.test(value)) || (/=>\s*$/.test(lead) && CODE.test(value));
const TAILED_OPENS = new RegExp(`${TAILED}\\\\*["']`, 'g');
const TAILED_SCHEME = new RegExp(`(${TAILED})${SCHEME}[^\\S\\r\\n]+(?!${NAME}|${PROSE})${BARE_PART}{4,}`, 'g');
const TAILED_BARE = new RegExp(`(${TAILED})(?!(?<!--[\\w-]{0,80}=)${WORD})(${BARE_PART}{4,}(?:[,;)](?!${NEXT})${BARE_PART}+)*)`, 'g');
const LIST_ITEMS = /(?:\\*"[^"\\\r\n]*\\*"|\\*'[^'\\\r\n]*\\*'|[^\s,"'\\[\]{}=:;]+)/.source;
const LIST_OPENS = new RegExp(`(${HELD}(?:-[A-Za-z0-9_]{1,64}){0,8}\\\\*["']?\\s*(?:=>|[=:])\\s*\\[)((?:\\s*${LIST_ITEMS}\\s*,){0,200}(?:\\s*${LIST_ITEMS})?\\s*)(?=\\])`, 'g');
const LIST_ITEM = /(\\*(["']))((?:(?!\\*\2)(?:\\.|[^\\\r\n]))*)(\\*\2)|[^\s,"'\\]+/g;
const ONE_WORD = /^[A-Za-z][a-z]{0,10}$/;
const hideItems = (_m, lead, items) => lead + items.replace(LIST_ITEM, (item, open, _q, inner, close) => {
  const value = open ? inner : item;
  if (value.length < 4 || ONE_WORD.test(value) || value.includes('‹') || (!open && !PASSWORD_NAMES.test(lead) && COUNTS.test(lead) && /^[\d.]+$/.test(value))) return item;
  return open ? open + REDACTED + close : REDACTED;
});
const NAMED_NEXT = { '"': /[^"\r\n]*(?="\s*[=:])/y, "'": /[^'\r\n]*(?='\s*[=:])/y };
const SECRET_WORD = /token|secret|passw(?:or)?d|api[_-]?key|cookie|credential/i;
const named = (all, at) => {
  const re = NAMED_NEXT[all[at - 1]];
  re.lastIndex = at;
  if (!re.test(all)) return false;
  let end = re.lastIndex;
  while (all[end - 1] === '\\') end--;
  let from = end;
  while (/[\w-]/.test(all[from - 1] || '')) from--;
  return SECRET_WORD.test(all.slice(from, end));
};
const marks = (s) => s.replace(TAILED_OPENS, (m, at, all) => (named(all, at + m.length) || kept(m, all.slice(at + m.length, at + m.length + 200)) ? m : m + OPEN));
const MASK = REDACTED;
const SIGNED_NAME = new RegExp(`(${HELD})((?:-[A-Za-z0-9_]{1,64}){0,8})\\\\*["']?[^\\S\\r\\n]*(=>|:=|={1,3}|:)`, 'g');
const inScope = (name, tail, sign, first) => sign === '=>' || tail !== '' || first === '[' || (name.includes('-') && `"'\\`.includes(first));
const stick = (re, s, i) => {
  re.lastIndex = i;
  return re.exec(s);
};
const GAP = /\s*/y;
const SIGN = /\s*(?:=>|:=|={1,3}|:)/y;
const ITEM_GAP = /[\s,]*/y;
const QUOTE = /(\\*)(["'])/y;
const SLASHES = /\\+/y;
const FIELD = /(?![\w.-]*(?:token|secret|passw|pwd|api[_-]?key|credential|auth|cookie))[A-Za-z][\w.-]*(?::|=(?!=|[,;)\]}]?(?!\S)))/iy;
const JOINS = /(?![A-Za-z][\w.-]*[=:])[^\s"'\\,;)\]}]/y;
const NEST = /[([{)\]}]|\\*["']|\\+|\n[^\S\n]*\n/g;
const COUNT_NAMES = /tokens|token[_-]?(?:count|budget|limit|usage|used|total)/i;
const PASSWORD_NAMES = /passw|pwd/i;
const HARMLESS = /^(?:true|false|null|none|nil|undefined|yes|no|on|off|set|unset|empty|missing|required|optional|invalid|expired|denied|failed|passed|done|ok|clean|strict|ready|started|updated|nothing|unauthorized|forbidden|string|number|boolean|bearer|basic)[.!?]?$/i;
const harmless = (name, value, quoted) => value === '' || value === MASK || (!PASSWORD_NAMES.test(name) && (HARMLESS.test(value) || (!quoted && COUNT_NAMES.test(name) && /^\d+$/.test(value))));
function quoted(s, i) {
  const [open, slashes, q] = stick(QUOTE, s, i);
  const from = i + open.length;
  for (let j = s.indexOf(q, from); j >= 0; j = s.indexOf(q, j + 1)) {
    let n = 0;
    while (j - n > from && s[j - n - 1] === '\\') n++;
    if (slashes ? n === slashes.length : n % 2 === 0) return [from, slashes ? j - n : j, j + 1];
  }
  if (!/[^\s,;)\]}]/.test(s[from] || '')) return [from, from, from];
  const line = s.indexOf('\n', from);
  return line < 0 ? [from, s.length, s.length] : [from, line, line];
}
function nested(s, i) {
  let depth = 0;
  NEST.lastIndex = i;
  for (let m; (m = NEST.exec(s));) {
    const c = m[0];
    if (c[0] === '\n') return m.index;
    if ('([{'.includes(c)) depth++;
    else if (')]}'.includes(c)) {
      if (--depth === 0) return m.index + 1;
    } else if (!c.endsWith('\\')) NEST.lastIndex = quoted(s, m.index)[2];
  }
  return s.length;
}
function bare(s, i, inList) {
  let j = i;
  while (j < s.length) {
    const c = s[j];
    if (c === '"' || c === "'" || c === '\\') {
      if (!stick(QUOTE, s, j)) j += stick(SLASHES, s, j)[0].length;
      else if (j > i && '=>:+.('.includes(s[j - 1])) j = quoted(s, j)[2];
      else break;
    } else if ('([{'.includes(c)) j = nested(s, j);
    else if (/[\s)\]}]/.test(c) || ((c === ',' || c === ';') && (inList || !stick(JOINS, s, j + 1)))) break;
    else j++;
  }
  return j;
}
function piece(s, i, inList) {
  if (!stick(QUOTE, s, i)) {
    const end = bare(s, i, inList);
    return [i, end, end];
  }
  const found = quoted(s, i);
  if (!/[+.\w]/.test(s[found[2]] || '')) return found;
  const end = bare(s, found[2], inList);
  return [i, end, end];
}
function readValue(s, start, name, found) {
  let i = start;
  let depth = 0;
  while (i < s.length) {
    if (depth) {
      const gap = stick(ITEM_GAP, s, i)[0];
      if (/\n[^\S\n]*\n/.test(gap)) break;
      i += gap.length;
      if (s[i] === ']') {
        i++;
        if (!--depth) break;
        continue;
      }
    }
    if (s[i] === '[') {
      depth++;
      i++;
      continue;
    }
    const [from, to, end] = piece(s, i, depth > 0);
    if (end === i) {
      if (!depth) break;
      i++;
      continue;
    }
    const value = s.slice(from, to);
    if (!harmless(name, value, /["']/.test(s[from - 1] || ''))) found.push([from, to]);
    i = end;
    const next = stick(SIGN, s, i);
    if (next) i += next[0].length;
    else if (!depth && !/(?:bearer|basic|=>|:|[^=]=)$/i.test(value)) break;
    if (!depth) i += stick(GAP, s, i)[0].length;
    if (!depth && !next && /[^=]=$/.test(value) && stick(FIELD, s, i)) break;
  }
  return i;
}
function readValues(s) {
  const found = [];
  let covered = 0;
  SIGNED_NAME.lastIndex = 0;
  for (let m; (m = SIGNED_NAME.exec(s));) {
    const [, name, tail, sign] = m;
    const i = SIGNED_NAME.lastIndex + stick(GAP, s, SIGNED_NAME.lastIndex)[0].length;
    if (i >= covered && inScope(name, tail, sign, s[i])) covered = readValue(s, i, name + tail, found);
  }
  return found.map(([from, to]) => s.slice(from, to));
}
const WORDED = /[\w-]/;
function hideRead(out, values) {
  const pieces = new Map();
  for (const value of values) {
    for (const piece of out.includes(value) ? [value] : value.split(/[\s"'\\]+|‹redacted›/).filter((word) => !HARMLESS.test(word))) {
      const key = piece.slice(0, 4);
      if (piece.length >= 4) pieces.set(key, (pieces.get(key) || new Set()).add(piece));
    }
  }
  if (!pieces.size) return out;
  let text = '';
  let done = 0;
  for (let i = 0; i + 4 <= out.length; i++) {
    if (i < done || WORDED.test(out[i - 1] || '')) continue;
    let end = 0;
    for (const piece of pieces.get(out.slice(i, i + 4)) || []) {
      if (i + piece.length > end && out.startsWith(piece, i) && !WORDED.test(out[i + piece.length] || '')) end = i + piece.length;
    }
    if (end) {
      text += out.slice(done, i) + MASK;
      done = end;
    }
  }
  return text + out.slice(done);
}
const SIGNED = new RegExp(`(${REDACTED}\\s+\\\\*(["']))(?=[^"'\\s\\\\]{16})[^0-9"'\\s\\\\]*(?:[0-9]+[^0-9"'\\s\\\\]+){2}[0-9]+[^0-9"'\\s\\\\][^"'\\s\\\\]*(?=\\\\*\\2\\s*[:=])`, 'g');
const VOICED = /((?<![A-Za-z])(?:[Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc])\s+\\*(["']))(?=[^"'\s\\]*(?:[0-9+]|[a-z][A-Z]|=\\*["']))(?=[^"'\s\\]*[A-Za-z])[^"'\s\\]{12,}(?=\\*\2)/g;
const mask = (m) => REDACTED + (/(?:Bearer|Basic)$/i.test(m) ? MORE : '');

const MCP_TOOL = /^mcp__([A-Za-z0-9_-]+)__([A-Za-z0-9_-]+)$/;
function isMcpToolName(run) {
  const m = MCP_TOOL.exec(run);
  return !!m && m[1].length < 32 && (m[2].length < 32 || (run.length <= 64 && isPlainToolSegment(m[1].replace(/-/g, '_')) && isPlainToolSegment(m[2])));
}
function isPlainToolSegment(tool) {
  let ids = 0;
  return tool.split('_').every((s) => /^[A-Za-z][a-z]{0,14}$/.test(s) || (SHORT_ID.test(s) && ++ids <= 2));
}

const WORD_SEGMENT =/^(?:[A-Za-z][a-z]*|[A-Z]+|[0-9]+)$/;
const SHORT_ID = /^[A-Za-z0-9]{1,5}$/;
const UUID_SHAPE = /(?:^|-)[A-Za-z0-9]{8}(?:-[A-Za-z0-9]{4}){3}-[A-Za-z0-9]{12}(?:-|$)/;
const HEX_NONCE = /^[0-9a-f]{6,}$/;
function isSessionName(run) {
  if (UUID_SHAPE.test(run)) return false;
  const segs = run.split('-');
  if (segs.some((s) => HEX_NONCE.test(s))) return false;
  if (segs.length < 3 || segs.some((s) => s === '' || !/^[A-Za-z0-9]+$/.test(s))) return false;
  let ids = 0;
  for (const s of segs) {
    if (WORD_SEGMENT.test(s)) continue;
    if (!SHORT_ID.test(s) || ++ids > 2) return false;
  }
  return true;
}

function escapeRe(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

const SECRET_KEY = /TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|PRIVATE_?KEY|COOKIE|CREDENTIAL/i;
const SWITCH_WORD = /^(?:on|off|true|false|yes|no|enabled|disabled|[01])$/i;
const MIN_LITERAL = 3;
const SHORT_LITERAL = 6;
function unquote(v) {
  return v.replace(/^["']+/, '').replace(/["']+$/, '');
}
function secretValues(obj) {
  return Object.entries(obj || {})
    .filter(([k, v]) => SECRET_KEY.test(k) && typeof v === 'string')
    .map(([, v]) => unquote(v))
    .filter((v) => v.length >= MIN_LITERAL && !SWITCH_WORD.test(v));
}
function closeIdx(str, q) {
  for (let i = 0; i < str.length; i++) {
    if (q === '"' && str[i] === '\\') { i++; continue; }
    if (str[i] === q) return i;
  }
  return -1;
}
function multilineValues(raw) {
  const out = [];
  const lines = String(raw).split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const m = /^\s*(?:export\s+)?([A-Za-z0-9_]+)\s*=\s*(["'])(.*)$/.exec(lines[i]);
    if (!m || !SECRET_KEY.test(m[1]) || closeIdx(m[3], m[2]) !== -1) continue;
    out.push(m[3]);
    for (let j = i + 1; j < lines.length; j++) {
      const end = closeIdx(lines[j], m[2]);
      out.push(end === -1 ? lines[j] : lines[j].slice(0, end));
      if (end !== -1) { i = j; break; }
    }
  }
  return out.map((v) => v.trim()).filter((v) => v.length >= MIN_LITERAL);
}
function envValues(raw, parseDotEnv, extraEnv) {
  let parsed = {};
  try { parsed = parseDotEnv(raw) || {}; } catch { parsed = {}; }
  return secretValues(parsed).concat(multilineValues(raw), secretValues(extraEnv));
}

function storeLiterals(files, parseDotEnv, mcpDir) {
  const out = [];
  for (const f of files || []) {
    try { out.push(...envValues(fs.readFileSync(f, 'utf8'), parseDotEnv)); } catch { }
  }
  let servers = [];
  try { servers = fs.readdirSync(mcpDir); } catch { }
  for (const server of servers) {
    let keys = [];
    try { keys = fs.readdirSync(path.join(mcpDir, server)); } catch { continue; }
    for (const key of keys) {
      try { const v = fs.readFileSync(path.join(mcpDir, server, key), 'utf8').trim(); if (v.length >= MIN_LITERAL) out.push(v); } catch { }
    }
  }
  return out;
}

function hideQuoted(s) {
  const spans = [];
  for (const { 0: opener, index } of s.matchAll(OPENER)) {
    const lengths = (opener[0] === '\\' ? [DEEP] : [LINES, QUOTED]).map((re) => { re.lastIndex = index; const hit = re.exec(s); return hit ? hit[0].length : 0; });
    const length = Math.max(...lengths);
    if (length) spans.push([index + opener.length, index + length]);
  }
  let out = '';
  let at = 0;
  for (const [from, to] of spans) {
    if (from >= at) out += s.slice(at, from) + REDACTED;
    at = Math.max(at, to);
  }
  return (out + s.slice(at)).split(OPEN).join('');
}

function redact(input, opts) {
  const out = redactShapes(input, opts);
  if (typeof input !== 'string' || (opts && opts.idKey)) return out;
  return hideRead(out, readValues(input));
}

function redactShapes(input, opts) {
  if (typeof input !== 'string' || input === '') return input;
  let s = input;
  const literals = ((opts && opts.literals) || []).filter((v) => typeof v === 'string' && v.length >= MIN_LITERAL);
  for (const v of literals.slice().sort((a, b) => b.length - a.length)) {
    const body = escapeRe(v);
    s = s.replace(new RegExp(v.length < SHORT_LITERAL ? `(?<![A-Za-z0-9])${body}(?![A-Za-z0-9])` : body, 'g'), REDACTED);
  }
  for (const re of TOKEN_SHAPES) s = s.replace(re, REDACTED);
  if (!(opts && opts.idKey)) {
    s = s.replace(SECRET_ASSIGN, (m, name, sep, quote, at, all) => name + sep + mask(m) + (!quote && /[,;)]/.test(all[at + m.length] || '') ? CUT : ''));
    s = s.replace(SHORT_HEAD, `$&${CUT}`);
    s = s.replace(QUOTE_OPENS, `$&${OPEN}`);
    s = marks(s.replace(DASHED_OPENS, (m, at, all) => (named(all, at + m.length) ? m : m + OPEN)));
    s = s.replace(LONG_RUN, (m) => (/^[0-9a-f]+$/i.test(m) || !(/[A-Za-z]/.test(m) && /[0-9]/.test(m)) || isSessionName(m) || isMcpToolName(m) ? m : mask(m)));
  }
  for (const re of LATE_SHAPES) s = s.replace(re, REDACTED);
  s = s.replace(REST, `$1${REDACTED}`).replace(JOINED, '');
  s = s.replace(REST_LATE, `$1${REDACTED}`).replace(REST_JOINED, REDACTED);
  s = s.replace(KEPT, `$1${REDACTED}`);
  s = s.replace(QUOTED_NEXT, `$1${REDACTED}`);
  s = s.replace(REST_SHORT, (_m, gap) => (gap ? gap + REDACTED : ''));
  s = hideQuoted(s);
  s = s.replace(TAIL, (_m, head, tail, at, all) => (tail ? (!head && all[at - 1] === '›' ? '' : REDACTED) : head || ''));
  if (opts && opts.idKey) return s;
  s = s.replace(PAIRS, `$1${REDACTED}`);
  s = s.replace(BARE, (m, name, value) => (/^[\d.]+$/.test(value) && COUNTS.test(name) ? m : name + REDACTED));
  s = hideQuoted(s.replace(DASHED_OPENS, `$&${OPEN}`));
  s = s.replace(DASHED_SCHEME, `$1${REDACTED}`).replace(DASHED_BARE, `$1${REDACTED}`);
  s = s.replace(TAILED_SCHEME, `$1${REDACTED}`).replace(TAILED_BARE, (m, lead, value) => (kept(lead, value) ? m : lead + REDACTED));
  return s.replace(LIST_OPENS, hideItems).replace(SIGNED, `$1${REDACTED}`).replace(VOICED, `$1${REDACTED}`);
}

function redactMemo(s, opts) {
  const memo = opts && opts.memo;
  if (!memo) return redact(s, opts);
  const key = (opts.idKey ? '1' : '0') + s;
  let out = memo.get(key);
  if (out === undefined) {
    if (memo.size >= 200000) memo.clear();
    memo.set(key, out = redact(s, opts));
  }
  return out;
}

function redactDeep(v, opts) {
  if (typeof v === 'string') return redactMemo(v, opts);
  if (Array.isArray(v)) return v.map((x) => redactDeep(x, opts));
  if (v && typeof v === 'object') {
    const out = {};
    for (const k of Object.keys(v)) out[k] = k === 'id' && typeof v[k] === 'string' ? redactMemo(v[k], Object.assign({}, opts, { idKey: true })) : redactDeep(v[k], opts);
    return out;
  }
  return v;
}

module.exports = { redact, redactDeep, envValues, storeLiterals, REDACTED };
