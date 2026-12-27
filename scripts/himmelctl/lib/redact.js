'use strict';

const fs = require('fs');
const path = require('path');

const REDACTED = '‹redacted›';

const TOKEN_SHAPES = [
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
const SETTING = '(?:--[a-z]|[a-z]+://|(?:[A-Z][A-Z0-9]*|[a-z]{1,11})=[\\w‹$/]|(?:[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+|[a-z]+(?:_[a-z]+)+)\\s*[:=])';
const PART = '[A-Za-z0-9._~+/=‹›-]';
const REST = new RegExp(`${MORE}(?:(\\s+)(?!${SETTING})(?=${PART}{12}|(?=${PART}{4})${PART}*(?:[0-9+/~‹]|[a-z][A-Z]))${PART}+)?`, 'g');
const REST_LATE = new RegExp(`(?<![A-Za-z])((?:Bearer|Basic)\\s+)(?![\\w-]+=${REDACTED}(?!${PART}))${PART}{12,}`, 'gi');
const REST_JOINED = new RegExp(`(?<=${REDACTED})${REDACTED}${PART}+`, 'g');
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
const MIN_LITERAL = 3;
const SHORT_LITERAL = 6;
function unquote(v) {
  return v.replace(/^["']+/, '').replace(/["']+$/, '');
}
function secretValues(obj) {
  return Object.entries(obj || {})
    .filter(([k, v]) => SECRET_KEY.test(k) && typeof v === 'string')
    .map(([, v]) => unquote(v))
    .filter((v) => v.length >= MIN_LITERAL);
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

function redact(input, opts) {
  if (typeof input !== 'string' || input === '') return input;
  let s = input;
  const literals = ((opts && opts.literals) || []).filter((v) => typeof v === 'string' && v.length >= MIN_LITERAL);
  for (const v of literals.slice().sort((a, b) => b.length - a.length)) {
    const body = escapeRe(v);
    s = s.replace(new RegExp(v.length < SHORT_LITERAL ? `(?<![A-Za-z0-9])${body}(?![A-Za-z0-9])` : body, 'g'), REDACTED);
  }
  for (const re of TOKEN_SHAPES) s = s.replace(re, REDACTED);
  if (!(opts && opts.idKey)) {
    s = s.replace(SECRET_ASSIGN, (m, name, sep) => `${name}${sep}${mask(m)}`);
    s = s.replace(LONG_RUN, (m) => (/^[0-9a-f]+$/i.test(m) || !(/[A-Za-z]/.test(m) && /[0-9]/.test(m)) || isSessionName(m) || isMcpToolName(m) ? m : mask(m)));
  }
  for (const re of LATE_SHAPES) s = s.replace(re, REDACTED);
  s = s.replace(REST, (_m, gap) => (gap ? gap + REDACTED : ''));
  return s.replace(REST_LATE, `$1${REDACTED}`).replace(REST_JOINED, REDACTED);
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
