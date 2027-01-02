"use strict";
const fs = require("fs");
const path = require("path");
const cp = require("child_process");

const LIST = JSON.parse(fs.readFileSync(path.join(__dirname, "approved-user-scope.json"), "utf8"));

function checkoutRoots(repoRoot) {
  repoRoot = path.resolve(repoRoot);
  const roots = [repoRoot];
  try {
    const common = cp.execFileSync("git", ["-C", repoRoot, "rev-parse", "--path-format=absolute", "--git-common-dir"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
    if (common.endsWith("/.git") && !roots.includes(common.slice(0, -5))) roots.push(common.slice(0, -5));
  } catch (e) { return roots; }
  return roots;
}

function handoverRootFromHandoverDir(primary) {
  const script = '. "$1/load-dotenv.sh" && . "$1/handover-path.sh" || exit 2; load_dotenv --root "$2" HANDOVER_DIR; [ -n "${HANDOVER_DIR:-}" ] || exit 3; handover_root';
  try {
    const out = cp.execFileSync("bash", ["-c", script, "user-scope-filter", __dirname, primary], { cwd: primary, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
    return path.isAbsolute(out) && !out.includes("\n") ? out : "";
  } catch (e) { return ""; }
}

function approvedAllow(repoRoot) {
  const ok = new Set();
  const roots = checkoutRoots(repoRoot);
  const ho = LIST.allowRules.some((r) => r.includes("<handover-root>")) ? handoverRootFromHandoverDir(roots[roots.length - 1]) : "";
  for (const rule of LIST.allowRules) {
    if (rule.includes("<handover-root>") && !ho) continue;
    const r = rule.split("<handover-root>").join(ho);
    for (const root of roots) ok.add(r.split("<himmel-path>").join(root));
  }
  return ok;
}

function hookCommands(settings) {
  const out = [];
  const hooks = settings && settings.hooks && typeof settings.hooks === "object" ? settings.hooks : {};
  for (const groups of Object.values(hooks)) {
    if (!Array.isArray(groups)) continue;
    for (const group of groups) for (const h of (group && Array.isArray(group.hooks) ? group.hooks : [])) if (h) out.push((h.type === undefined || h.type === "command") && typeof h.command === "string" ? { command: h.command } : { label: "non-command hook of type " + (typeof h.type === "string" ? h.type : "unknown") });
  }
  return out;
}

const INTERPRETERS = new Set(["bash", "sh", "zsh", "node", "env", "python", "python3", "bun"]);

const SYSTEM_BIN = new Set(["/usr/bin", "/bin", "/usr/local/bin", "/opt/homebrew/bin"]);

const INSTALLER_GUARD = /^if \[ -f "([^"$`\\\r\n]+)" \]; then bash "\1"; else echo "himmel: hook script missing \(\1\) -- re-run the install \(himmelctl install\) or unwire it \(himmelctl uninstall\)" >&2; exit 0; fi$/;
const USER_GUARD = /^if \[ -x "([^"$`\\\r\n]+)" \] && \[ -f "([^"$`\\\r\n]+\/guardrail-skip-in-himmel\.js)" \]; then GUARDRAIL_BASH="([^"$`\\\r\n]+)" "\1" "\2" "([^"$`\\\r\n]+)"; el(if \[ -f "\4" \]; .+)$/;

const isProgram = (file, name) => (path.basename(file) === name && SYSTEM_BIN.has(path.dirname(file))) || (name === "node" && file === process.execPath.split(path.sep).join("/"));

const isApprovedScript = (file, roots) => path.isAbsolute(file) && !file.split("/").includes("..") && roots.some((r) => file.startsWith(r + "/")) && LIST.hookScripts.includes(path.basename(file));

function invokesApproved(command, repoRoot) {
  const wrapped = USER_GUARD.exec(command);
  if (wrapped) {
    const [, node, skip, bash, , plain] = wrapped;
    return isProgram(node, "node") && isProgram(bash, "bash") && INSTALLER_GUARD.test(plain)
      && isApprovedScript(skip, checkoutRoots(repoRoot)) && invokesApproved(plain, repoRoot);
  }
  const guarded = INSTALLER_GUARD.exec(command);
  if (!guarded && /[;&|<>`\n\r]|\$\(/.test(command)) return false;
  if (guarded) command = 'bash "' + guarded[1] + '"';
  const roots = checkoutRoots(repoRoot);
  const words = (command.match(/"[^"]*"|'[^']*'|\S+/g) || []).map((w) => w.replace(/^["']|["']$/g, ""));
  let scripts = 0;
  for (const w of words) {
    if (w.startsWith("-")) {
      if (!/^(--[a-z][a-z0-9-]*|-[A-Za-z]{1,3})$/.test(w)) return false;
      continue;
    }
    if (/^[A-Za-z_]\w*=/.test(w)) continue;
    if (INTERPRETERS.has(path.basename(w)) && (!w.includes("/") || SYSTEM_BIN.has(path.dirname(w)))) continue;
    if (!isApprovedScript(w, roots)) return false;
    scripts++;
  }
  return scripts > 0;
}

const MORE = "\uFDD0";
const PART = "[^\\s\"')\uFDD0\uFDD4]";
const SETTING = "(?:--[a-z]|[a-z]+://|(?:[A-Z][A-Z0-9]*|[a-z]{1,11})=[\\w*$/.]|(?:[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+|[a-z]+(?:_[a-z]+)+)\\s*[:=])";
const REST = new RegExp(`${MORE}(\\s+)(?!${SETTING})(?=${PART}{12}|(?=${PART}{4})${PART}*(?:[0-9+/~*]|[a-z][A-Z]))${PART}+`, "g");
const REST_LATE = new RegExp(`(?<![A-Za-z])((?:[Bb]earer|BEARER|[Bb]asic|BASIC)\\s+)(?!${SETTING})(?=${PART}{12}|${PART}*\\*{3}${PART})(?=${PART}*(?:[0-9+*]|[a-z][A-Z])|[A-Za-z]{16})${PART}+`, "g");
const NAME = `${SETTING}|[A-Za-z][\\w.-]*(?:\\s*:\\s|\\s+=\\s|=[\\w*$/])`;
const PROSE = `(?:(?:tokens?|auth|header|scheme|${[...INTERPRETERS].join("|")})|(?<=[\\r\\n]\\s*)[A-Za-z][a-z]+|[A-Za-z][a-z]+(?=[.,:!?]?[^\\S\\r\\n]+[a-z]+(?:[\\s.,:;!?]|$)))[.,:;!?]?(?!${PART})`;
const KEPT = new RegExp(`${MORE}([^\\S\\r\\n]+(?![A-Z][A-Z0-9_]*=)[A-Za-z][\\w.-]*=)(?=\\w)${PART}{4,}`, "g");
const REST_SHORT = new RegExp(`${MORE}(?:(\\s+)(?=${PART}{4})(?!${NAME}|${PROSE})${PART}+)?`, "g");
const WORDY = "[A-Za-z][a-z]+(?:tions?|ments?|ings?|ness|[ai]ble|ally|ity|ities|tures?|[ae]nces?|ical|ships?|graphy|ated|ized)(?![A-Za-z])";
const REST_WIDE = new RegExp(`(?<![A-Za-z])((?:[Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc])\\s+)(?!${SETTING})(?=${PART}{12}|${PART}*\\*{3}${PART})(?=${PART}*(?:[0-9+*]|[a-z][A-Z])|[A-Za-z]{16}|(?!${WORDY})[A-Za-z]{12,15}(?![\\w+/~-]))${PART}+`, "g");
const QUOTED_NEXT = new RegExp(`(${MORE}\\s+(?:\\*{3})?\\\\*(["']))(?!${SETTING})[^\\s"'\\\\${MORE}]{4,}(?=\\\\*\\2(?!\\s*[:=]))`, "g");
const TWICE = /((?<![A-Za-z])(?:bearer|basic)\s+[\w-]{0,64}(?:bearer|basic)\s+)(?![A-Za-z0-9._~+/-]*(?:bearer|basic))(?![A-Za-z0-9._~+/-]*(?:token|secret|passw(?:or)?d|api[_-]?key|credential|auth))(?=[^\s"'=:]*[0-9])(?=[^\s"'=:]*[A-Za-z])[A-Za-z0-9._~+/-]{8,}={0,2}(?![A-Za-z0-9._~+/=:-]|[\x22\x27]?\s*[=:])/gi;
const VOICED = /((?<![A-Za-z])(?:[Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc])\s+\\*(["']))(?=[^"'\s\\]*(?:[0-9+]|[a-z][A-Z]|=\\*["']))(?=[^"'\s\\]*[A-Za-z])[^"'\s\\]{12,}(?=\\*\2)/g;
const LIST_OPENS = /((?:token|secret|passw(?:or)?d|api[_-]?key|credential|auth)[\w-]{0,64}\\*["']?\s*(?:=>|[=:])\s*\[)((?:\s*(?:\\*"[^"\\\r\n]*\\*"|\\*'[^'\\\r\n]*\\*'|[^\s,"'\\[\]{}=:;]+)\s*,){0,200}(?:\s*(?:\\*"[^"\\\r\n]*\\*"|\\*'[^'\\\r\n]*\\*'|[^\s,"'\\[\]{}=:;]+))?\s*)(?=\])/gi;
const LIST_ITEM = /(\\*(["']))((?:(?!\\*\2)(?:\\.|[^\\\r\n]))*)(\\*\2)|[^\s,"'\\]+/g;
const hideItems = (_m, lead, items) => lead + items.replace(LIST_ITEM, (item, open, _q, inner, close) => {
  const value = open ? inner : item;
  if (value.length < 4 || /(?:bearer|basic)$/i.test(value) || /^[A-Za-z][a-z]{0,10}$/.test(value) || (!open && !PASSWORD_NAMES.test(lead) && /tokens/i.test(lead) && /^[\d.]+$/.test(value))) return item;
  return open ? open + "***" + close : "***";
});
const ARROW = "\uFDD3";
const FLAGGED = "\uFDD4";
const mask = (_m, name, value) => name + "***" + (value === ">" ? ARROW : "") + (value === "=***" + ARROW ? FLAGGED : "") + (/(?:Bearer|Basic|\uFDD0)$/i.test(value) ? MORE : "");

const MASK = "***";
const SIGNED_NAME = /((?:token|secret|passw(?:or)?d|api[_-]?key|credential|auth)\w{0,64})((?:-\w{1,64}){0,8})\\*["']?\s*(=>|:=|={1,3}|:)/gi;
const inScope = (name, tail, sign, first) => sign === "=>" || first === "[";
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
    for (const piece of out.includes(value) ? [value] : value.split(/[\s"'\\]+|\*{3}/).filter((word) => !HARMLESS.test(word))) {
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
function redact(text) {
  const plain = String(text).replace(/[\u0000-\u001f\u007f-\u009f]/g, " ");
  return hideRead(redactShapes(plain), readValues(plain));
}

function redactShapes(text) {
  return text
    .replace(/(\b[a-z][a-z0-9+.-]*:\/\/)[^\s/@]+@/gi, "$1***@")
    .replace(TWICE, "$1***")
    .replace(LIST_OPENS, hideItems)
    .replace(/\b(Bearer|Basic)\s+[^\s"')]+/gi, "$1 ***")
    .replace(/(\b[\w-]*(?:token|secret|passw(?:or)?d|api[_-]?key|credential|auth)[\w-]*["']?\s*[=:]\s*)("(?:[^"\\]|\\.)*"?|'[^']*'?|[^\s"')]+)/gi, mask)
    .replace(/(--?[\w-]*(?:token|secret|passw(?:or)?d|api[_-]?key)[\w-]*\s+)("(?:[^"\\]|\\.)*"?|'[^']*'?|[^\s-]\S*)/gi, mask)
    .replace(/ghs_[A-Za-z0-9_.-]{100,}|(?:(?<![A-Z])AKIA|(?<![A-Za-z])sk-|gh[pos]_(?=[A-Za-z0-9]{36}|(?=[A-Za-z]{0,19}[0-9])[A-Za-z0-9]{20})|github_pat_(?=[A-Za-z0-9]{20})|xox[abp]-|\b(?:sk|pk|ghp|gho|ghs|github_pat|xox[abp]))[-_A-Za-z0-9]{12,}/g, "***")
    .replace(REST, "$1***")
    .replace(REST_LATE, "$1***")
    .replace(QUOTED_NEXT, "$1***")
    .replace(REST_SHORT, (m, gap) => (gap ? gap + "***" : m))
    .replace(REST_WIDE, "$1***")
    .replace(KEPT, "$1***")
    .replace(VOICED, "$1***")
    .replace(/(=\*{3}\uFDD3\s*)(\\+["'](?![^"'\r\n]*\uFDD3)(?:(?!\\+["'])[^"'\r\n])*|"(?:[^"\\]|\\.)*"?|'[^']*'?|[^\s"')\uFDD3]+)/g, "$1***")
    .replace(/(\uFDD4\s*)(\\+["'](?:(?!\\+["'])[^"'\r\n])*|"(?:[^"\\]|\\.)*"?|'[^']*'?|[^\s"')\uFDD3\uFDD4]+)/g, "$1***")
    .split(FLAGGED).join("")
    .split(MORE).join("")
    .split(ARROW).join("");
}

function scan(settings, repoRoot, opts) {
  const o = opts || {};
  const items = [];
  const ok = approvedAllow(repoRoot);
  const allow = settings && settings.permissions && Array.isArray(settings.permissions.allow) ? settings.permissions.allow : [];
  for (const rule of allow) items.push(["allow", String(rule), ok.has(rule)]);
  const env = settings && settings.env && typeof settings.env === "object" ? settings.env : {};
  for (const key of Object.keys(env)) items.push(["env", key, !LIST.forbiddenEnv.includes(key.toUpperCase())]);
  if (!o.noHooks) for (const h of hookCommands(settings)) items.push(h.label ? ["hook", h.label, false] : ["hook", h.command, invokesApproved(h.command, repoRoot)]);
  if (o.skillsDir && fs.existsSync(o.skillsDir)) for (const name of fs.readdirSync(o.skillsDir).sort().filter((n) => !n.startsWith(".") || fs.existsSync(path.join(o.skillsDir, n, "SKILL.md")))) items.push(["skill", name, LIST.skills.includes(name)]);
  return items;
}

function findings(settings, repoRoot, opts) {
  return scan(settings, repoRoot, opts).filter((i) => !i[2]).map((i) => [i[0], i[1]]);
}

function sanitize(settings, repoRoot, opts) {
  const o = opts || {};
  if (settings.permissions && Array.isArray(settings.permissions.allow)) {
    const ok = approvedAllow(repoRoot);
    settings.permissions.allow = o.dropAllAllow ? [] : settings.permissions.allow.filter((rule) => ok.has(rule));
  }
  if (settings.env) for (const key of Object.keys(settings.env)) if (LIST.forbiddenEnv.includes(key.toUpperCase())) delete settings.env[key];
  return settings;
}

module.exports = { findings, scan, sanitize, redact };

if (require.main === module) {
  const [mode, file, repoRoot, ...rest] = process.argv.slice(2);
  if (mode !== "check" || !file || !repoRoot) { console.error("usage: user-scope-filter.cjs check <settings.json> <repoRoot> [--no-hooks] [--skills <dir>]"); process.exit(2); }
  let settings = {};
  if (fs.existsSync(file)) {
    try { settings = JSON.parse(fs.readFileSync(file, "utf8")); } catch (e) { console.error("not valid JSON: " + file); process.exit(3); }
  }
  const i = rest.indexOf("--skills");
  for (const [kind, item] of findings(settings, repoRoot, { noHooks: rest.includes("--no-hooks"), skillsDir: i >= 0 ? rest[i + 1] : "" })) console.log(kind + "\t" + redact(item));
}
