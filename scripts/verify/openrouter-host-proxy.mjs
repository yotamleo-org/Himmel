#!/usr/bin/env node
// openrouter-host-proxy.mjs — host-only loopback forwarder: the one place OPENROUTER_TEST_API_KEY lives.
// Usage: openrouter-host-proxy.mjs --check-egress <matrix> [path...] | --check-dataset <file> <max-cases> <max-tokens> | --matrix <m> --port-file <f> [options]
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import http from "node:http";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

const KEY = process.env.OPENROUTER_TEST_API_KEY || "";
const redact = (s) => {
  s = String(s);
  if (KEY) s = s.split(KEY).join("[redacted]");
  return s.replace(/sk-or-[A-Za-z0-9_-]{8,}/g, "[redacted]");
};
const say = (m) => process.stderr.write(redact(m) + "\n");
const die = (code, m) => { say("openrouter-host-proxy: " + m); process.exit(code); };

const realOrResolved = (p) => {
  let cur = path.resolve(p); const tail = [];
  for (;;) {
    try { return path.join(fs.realpathSync(cur), ...tail.reverse()); } catch (_) {}
    const up = path.dirname(cur);
    if (up === cur) return path.resolve(p);
    tail.push(path.basename(cur)); cur = up;
  }
};
const under = (p, root) => !!root && (p === root || p.startsWith(root + path.sep));
const listRoots = (file) => {
  if (!fs.existsSync(file)) return [];
  let txt;
  try { txt = fs.readFileSync(file, "utf8"); } catch (_) { die(3, "guard config " + file + " exists but is unreadable; failing closed"); }
  return txt.split(/\r?\n/).map((l) => l.trim().replace(/\/+$/, "")).filter(Boolean);
};
const vaultReason = (p) => {
  const r = realOrResolved(p);
  for (const v of [process.env.LUNA_VAULT_PATH, process.env.LUNA_VAULT, process.env.HANDOVER_DIR]) {
    if (v && under(r, realOrResolved(v))) return "under a vault or handover root";
  }
  const cfg = path.join(os.homedir(), ".config", "claude-glm");
  for (const f of ["phi-roots", "egress-denylist"]) {
    for (const root of listRoots(path.join(cfg, f))) if (under(r, realOrResolved(root))) return "under a " + f + " root";
  }
  let d = fs.existsSync(r) && fs.statSync(r).isDirectory() ? r : path.dirname(r);
  for (;;) {
    try { if (fs.statSync(path.join(d, ".obsidian")).isDirectory()) return "inside an Obsidian vault"; } catch (_) {}
    if (fs.existsSync(path.join(d, ".salus")) || fs.existsSync(path.join(d, ".salus-profile"))) return "inside a salus or PHI root";
    if (path.dirname(d) === d) break;
    d = path.dirname(d);
  }
  return null;
};

function egress(matrixPath, paths) {
  for (const p of paths) {
    const why = vaultReason(p);
    if (why) die(3, "REFUSED - path " + p + " is " + why + "; vault content never goes through OpenRouter");
  }
  let M;
  try { M = JSON.parse(fs.readFileSync(matrixPath, "utf8")); }
  catch (_) { die(3, "egress matrix unreadable (" + matrixPath + "); failing closed"); }
  if (!M.providers || !Object.prototype.hasOwnProperty.call(M.providers, "openrouter")) {
    die(3, "REFUSED - provider openrouter is not declared in the egress matrix");
  }
  let match = null;
  for (const r of (M.rules || [])) {
    if (r.provider !== "openrouter") continue;
    if (!(r.corpus === "*" || r.corpus === "himmel-code")) continue;
    if (!(r.purpose === "*" || r.purpose === "inference")) continue;
    match = r; break;
  }
  if (!match || !(match.verdict === "allow" || match.verdict === "allow+log")) {
    die(3, "REFUSED - no egress-matrix cell allows openrouter for himmel-code inference" + (match ? " (first match is " + match.verdict + ")" : ""));
  }
}

const KINDS = ["json-output", "tool-use", "hook-refusal", "receipt", "verdict", "diff-summary", "error-recovery"];
const PERSONAL = /\/home\/|\/Users\/|luna|obsidian|salus|sk-|ghp_|AKIA|xox[bp]-|BEGIN [A-Z ]*PRIVATE|[A-Za-z0-9._-]+@[A-Za-z0-9.-]+\.[a-z]{2,}/i;
function loadDataset(file, maxCases, maxTok) {
  let lines;
  try { lines = fs.readFileSync(file, "utf8").split("\n").filter((l) => l.trim() !== ""); }
  catch (e) { die(4, "dataset unreadable: " + file); }
  if (lines.length < 1) die(4, "dataset is empty");
  if (lines.length > maxCases) die(5, "dataset has " + lines.length + " cases, over MAX_CASES=" + maxCases);
  const ids = new Set(), cases = [];
  lines.forEach((l, i) => {
    const at = "case " + (i + 1) + ": ";
    let c;
    try { c = JSON.parse(l); } catch (_) { die(4, at + "not valid JSON"); }
    if (!c || typeof c !== "object" || Array.isArray(c)) die(4, at + "not an object");
    if (typeof c.id !== "string" || !/^[a-z0-9-]+$/.test(c.id)) die(4, at + "id must match [a-z0-9-]+");
    if (ids.has(c.id)) die(4, at + "duplicate id " + c.id);
    ids.add(c.id);
    if (!KINDS.includes(c.kind)) die(4, at + "kind must be one of " + KINDS.join(","));
    if (typeof c.prompt !== "string" || c.prompt.length < 1 || c.prompt.length > 600) die(4, at + "prompt must be 1..600 chars (about 150 tokens)");
    if (PERSONAL.test(l) || PERSONAL.test(JSON.stringify(c))) die(4, at + "personal-data or secret shape in the case");
    if (!Number.isInteger(c.max_tokens) || c.max_tokens < 1 || c.max_tokens > Math.min(128, maxTok)) die(4, at + "max_tokens must be an integer in 1.." + Math.min(128, maxTok));
    if (c.tools !== undefined && (!Array.isArray(c.tools) || c.tools.length < 1 || c.tools.length > 2)) die(4, at + "tools must be an array of 1..2");
    const e = c.expect;
    if (!e || typeof e !== "object") die(4, at + "expect missing");
    if (e.type === "json_subset") {
      if (!e.value || typeof e.value !== "object" || Array.isArray(e.value)) die(4, at + "json_subset.value must be an object");
    } else if (e.type === "regex") {
      if (typeof e.pattern !== "string") die(4, at + "regex.pattern must be a string");
      if (!["trimmed", "last_line"].includes(e.scope)) die(4, at + "regex.scope must be trimmed or last_line");
      try { new RegExp(e.pattern); } catch (_) { die(4, at + "regex.pattern does not compile"); }
    } else if (e.type === "tool_call") {
      if (!c.tools) die(4, at + "tool_call needs tools");
      if (typeof e.name !== "string" || !Array.isArray(e.args_keys)) die(4, at + "tool_call needs name and args_keys");
    } else die(4, at + "expect.type must be json_subset, regex or tool_call");
    cases.push(c);
  });
  return cases;
}

const argv = process.argv.slice(2);
if (argv[0] === "--check-dataset") {
  loadDataset(argv[1], Number(argv[2]), Number(argv[3]));
  process.exit(0);
}
if (argv[0] === "--check-egress") {
  egress(argv[1], argv.slice(2));
  process.exit(0);
}

const verifyDir = process.env.HIMMEL_VERIFY_DIR || path.join(os.homedir(), ".himmel", "verify");
const opt = { pins: new Map(), dailyLog: path.join(verifyDir, "openrouter-daily-spend.jsonl"), maxTokens: 128, maxRequests: 24, maxRunUsd: 0.25, minCredit: 0.5, dailyMax: 1, ttl: 900, priceIn: 1, priceOut: 5, upstream: "https://openrouter.ai/api/v1" };
for (let i = 0; i < argv.length; i += 2) {
  const k = argv[i], v = argv[i + 1];
  if (v === undefined) die(2, "missing value for " + k);
  if (k === "--matrix") opt.matrix = v;
  else if (k === "--port-file") opt.portFile = v;
  else if (k === "--parent-pid") opt.parent = Number(v);
  else if (k === "--pin") { const [model, provider] = v.split("="); opt.pins.set(model, provider || ""); }
  else if (k === "--dataset") opt.dataset = v;
  else if (k === "--max-requests") opt.maxRequests = Number(v);
  else if (k === "--max-run-usd") opt.maxRunUsd = Number(v);
  else if (k === "--max-tokens") opt.maxTokens = Math.min(128, Number(v));
  else if (k === "--min-credit") opt.minCredit = Number(v);
  else if (k === "--daily-max") opt.dailyMax = Number(v);
  else if (k === "--daily-log") opt.dailyLog = v;
  else if (k === "--log") opt.log = v;
  else if (k === "--ttl") opt.ttl = Number(v);
  else if (k === "--price-in") opt.priceIn = Number(v);
  else if (k === "--price-out") opt.priceOut = Number(v);
  else if (k === "--upstream") opt.upstream = v.replace(/\/+$/, "");
  else if (k === "--dispatch-check") opt.dispatchCheck = v;
  else die(2, "unknown option " + k);
}
for (const k of ["maxRequests", "maxRunUsd", "maxTokens", "minCredit", "dailyMax", "ttl", "priceIn", "priceOut"]) {
  if (!Number.isFinite(opt[k]) || opt[k] < 0) die(2, "bad numeric option " + k);
}
if (!opt.matrix || !opt.portFile) die(2, "--matrix and --port-file are required");
if (opt.pins.size < 1 || !opt.dataset) die(2, "--dataset and at least one --pin model=Provider are required");
for (const [m, p] of opt.pins) if (!/^[A-Za-z0-9._-]+\/[A-Za-z0-9._:-]+$/.test(m) || !/^[A-Za-z0-9 ._-]{1,40}$/.test(p)) die(2, "bad pin");
const adaptiveOnly = (m) => {
  const v = /^anthropic\/claude-(?:opus|sonnet)-(\d+)(?:\.(\d+))?(?![\d.])/.exec(m);
  return !!v && (Number(v[1]) > 5 || (Number(v[1]) === 5 && Number(v[2] ?? 0) >= 6));
};
for (const m of opt.pins.keys()) {
  if (adaptiveOnly(m)) die(2, "pin " + m + " answers HTTP 400 to this run's temperature 0, disabled reasoning and forced tool choice (Opus and Sonnet 5.6 and later); pin a model that accepts them");
}
if (!/^https:\/\/openrouter\.ai\//.test(opt.upstream + "/") && !/^http:\/\/(127\.0\.0\.1|localhost)(:|\/)/.test(opt.upstream + "/")) {
  die(3, "REFUSED - upstream must be https://openrouter.ai or loopback");
}
egress(opt.matrix, [opt.dataset]);
const checkout = fs.realpathSync(fileURLToPath(new URL("../..", import.meta.url)));
if (!under(realOrResolved(opt.dataset), checkout)) die(3, "REFUSED - the dataset must come from this checkout (the egress cell covers himmel-code)");
const cases = new Map(loadDataset(opt.dataset, Infinity, opt.maxTokens).map((c) => [c.id, c]));
if (!KEY) die(2, "OPENROUTER_TEST_API_KEY did not resolve; nothing started");

const today = () => new Date().toISOString().slice(0, 10);
const readDaily = (date = today()) => {
  if (!opt.dailyLog || !fs.existsSync(opt.dailyLog)) return 0;
  let sum = 0;
  for (const l of fs.readFileSync(opt.dailyLog, "utf8").split("\n")) {
    try { const r = JSON.parse(l); if (r.date === date && Number.isFinite(r.usd)) sum += r.usd; } catch (_) {}
  }
  return sum;
};
const appendDaily = (row) => {
  if (!opt.dailyLog) return;
  fs.mkdirSync(path.dirname(opt.dailyLog), { recursive: true, mode: 0o700 });
  fs.appendFileSync(opt.dailyLog, JSON.stringify(row) + "\n", { mode: 0o600 });
};
const spend = (model, usd, date = today()) => appendDaily({ v: 1, ts: new Date().toISOString(), host: os.hostname(), source: "openrouter-host-proxy", kind: "openrouter-spend", date, model, usd });
const logLine = (o) => {
  if (!opt.log) return;
  fs.appendFileSync(opt.log, redact(JSON.stringify({ ts: new Date().toISOString(), ...o })) + "\n", { mode: 0o600 });
};
const upstreamGet = async (p) => {
  const r = await fetch(opt.upstream + p, { headers: { Authorization: "Bearer " + KEY }, signal: AbortSignal.timeout(8000) });
  if (!r.ok) return null;
  try { return await r.json(); } catch (_) { return null; }
};

const lease = () => new Promise((resolve) => {
  if (!opt.dispatchCheck) return resolve(async () => {});
  let out = "", done = false, child, timer;
  const settle = (ok) => {
    if (done) return;
    done = true;
    clearTimeout(timer);
    if (!ok) { if (child) child.kill("SIGKILL"); return resolve(null); }
    resolve(() => new Promise((res) => {
      if (child.exitCode !== null || child.signalCode !== null) return res();
      const t = setTimeout(() => child.kill("SIGKILL"), 5000);
      child.on("close", () => { clearTimeout(t); res(); });
      child.stdin.end();
    }));
  };
  try { child = spawn(path.resolve(opt.dispatchCheck), [], { env: { PATH: process.env.PATH || "/usr/bin:/bin", HOME: process.env.HOME || "" }, stdio: ["pipe", "pipe", "ignore"] }); }
  catch (_) { return settle(false); }
  timer = setTimeout(() => settle(false), 5000);
  child.stdin.on("error", () => {});
  child.on("error", () => settle(false));
  child.on("close", () => settle(false));
  child.stdout.on("data", (d) => {
    out += d;
    if (out === "allow\n") settle(true);
    else if (!"allow\n".startsWith(out)) settle(false);
  });
});
const leasedGet = async (p) => {
  const release = await lease();
  if (!release) die(5, "dispatch check refused GET " + p + "; nothing started");
  try { return await upstreamGet(p).catch(() => null); } finally { await release(); }
};

const spentToday = readDaily();
if (spentToday >= opt.dailyMax) die(5, "daily spend $" + spentToday.toFixed(4) + " already at MAX_DAILY_USD=" + opt.dailyMax);
const credits = await leasedGet("/credits");
const remaining = credits && credits.data ? Number(credits.data.total_credits) - Number(credits.data.total_usage) : NaN;
if (!Number.isFinite(remaining)) die(5, "remaining credit UNKNOWN; refusing");
if (remaining < opt.minCredit) die(5, "remaining credit $" + remaining.toFixed(2) + " is below OPENROUTER_MIN_CREDIT_USD=" + opt.minCredit);
const keyInfo = await leasedGet("/key");
if (!keyInfo || !keyInfo.data) die(5, "key limit UNKNOWN; refusing");
const limit = keyInfo.data.limit_remaining;
if (typeof limit !== "number") die(5, "the key has no spending limit; set a monthly cap on the test key at OpenRouter");
if (!(limit >= opt.minCredit)) die(5, "key limit_remaining $" + limit + " is below OPENROUTER_MIN_CREDIT_USD=" + opt.minCredit);
try { spend("none", 0); } catch (_) { die(5, "daily spend log is not writable; refusing"); }

const token = "CANARY-OR-RUN-" + crypto.randomBytes(16).toString("hex");
let requests = 0, spent = 0, queue = Promise.resolve();

const estimate = (c) => ((Math.ceil((c.prompt.length + JSON.stringify(c.tools || []).length) / 3) + 600) * opt.priceIn + c.max_tokens * opt.priceOut) / 1e6;
const tokenOk = (got) => {
  const a = Buffer.from(String(got || "")), b = Buffer.from(token);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
};

async function forward(body) {
  const b = JSON.parse(body);
  if (!b || typeof b !== "object" || Array.isArray(b)) return [400, "body must be a JSON object"];
  for (const k of Object.keys(b)) if (!["model", "case", "provider", "digest"].includes(k)) return [400, "field not allowed: " + k];
  const provider = opt.pins.get(b.model);
  if (!provider) return [403, "model not pinned for this run"];
  const c = cases.get(b.case);
  if (!c) return [403, "case is not in the dataset"];
  if (b.provider !== provider) return [403, "provider is not the one pinned on the host"];
  if (b.digest !== crypto.createHash("sha256").update(JSON.stringify(c)).digest("hex")) return [409, "the caller's case differs from the host dataset"];
  if (requests >= opt.maxRequests) return [429, "run request cap reached"];
  const worst = estimate(c);
  if (spent + worst > opt.maxRunUsd) return [429, "run USD cap reached"];
  const out = { model: b.model, messages: [{ role: "user", content: c.prompt }], max_tokens: c.max_tokens, temperature: 0, reasoning: { enabled: false }, provider: { order: [provider], allow_fallbacks: false, max_price: { prompt: opt.priceIn, completion: opt.priceOut } }, usage: { include: true }, stream: false };
  if (c.tools) { out.tools = c.tools; out.tool_choice = { type: "function", function: { name: c.tools[0].function.name } }; }
  const release = await lease();
  if (!release) {
    logLine({ model: b.model, status: 403, ms: 0, usd: 0, usd_source: "not-sent" });
    return [403, "dispatch check refused; nothing sent"];
  }
  try { return await send(b, c, out, worst); } finally { await release(); }
}

async function send(b, c, out, worst) {
  const date = today();
  try { spend(b.model, worst, date); } catch (_) { return [500, "daily spend log is not writable; nothing sent"]; }
  if (readDaily(date) > opt.dailyMax) {
    try { spend(b.model, -worst, date); } catch (_) {}
    return [429, "daily USD cap reached"];
  }
  requests += 1;
  const t0 = Date.now();
  let res, text;
  try {
    res = await fetch(opt.upstream + "/chat/completions", {
      method: "POST",
      headers: { Authorization: "Bearer " + KEY, "Content-Type": "application/json" },
      body: JSON.stringify(out),
      signal: AbortSignal.timeout(60000),
    });
    text = await res.text();
  } catch (e) {
    spent += worst;
    logLine({ model: b.model, status: 502, ms: Date.now() - t0, err: e && e.name, usd: worst, usd_source: "transport-worst-case" });
    return [502, "upstream request failed"];
  }
  let usd = res.ok ? worst : 0, pt = 0, ct = 0, source = res.ok ? "worst-case" : "error-zero";
  try {
    const u = JSON.parse(text).usage || {};
    pt = Number(u.prompt_tokens) || 0; ct = Number(u.completion_tokens) || 0;
    if (typeof u.cost === "number") { usd = u.cost; source = "upstream"; }
  } catch (_) {}
  spent += usd;
  try { spend(b.model, usd - worst, date); } catch (_) {}
  logLine({ model: b.model, status: res.status, ms: Date.now() - t0, prompt_tokens: pt, completion_tokens: ct, usd, usd_source: source });
  return [res.status, redact(text), true];
}

const server = http.createServer((req, res) => {
  const reply = (code, text, raw) => {
    res.writeHead(code, { "Content-Type": "application/json" });
    res.end(raw ? text : JSON.stringify({ error: text }));
  };
  if (!tokenOk(req.headers["x-slim-token"])) return reply(403, "bad run token");
  if (req.method !== "POST" || req.url !== "/case") return reply(404, "only POST /case");
  const chunks = []; let size = 0;
  req.on("data", (d) => { size += d.length; if (size > 16384) { reply(413, "body too large"); req.destroy(); } else chunks.push(d); });
  req.on("end", () => {
    if (res.writableEnded) return;
    queue = queue.then(() => forward(Buffer.concat(chunks).toString("utf8")))
      .then(([code, text, raw]) => reply(code, text, raw), () => reply(400, "bad request"));
  });
});

const stop = (code) => {
  logLine({ event: "exit", requests, spent_usd: Number(spent.toFixed(6)) });
  server.close();
  process.exit(code);
};
process.on("SIGTERM", () => stop(0));
process.on("SIGINT", () => stop(0));
setTimeout(() => stop(0), opt.ttl * 1000).unref();
if (Number.isInteger(opt.parent) && opt.parent > 1) {
  setInterval(() => { try { process.kill(opt.parent, 0); } catch (_) { stop(0); } }, 500).unref(); // t13b-ok: parent watchdog inside a short-lived proxy that its ttl ends
}

server.listen(0, "127.0.0.1", () => {
  fs.mkdirSync(path.dirname(path.resolve(opt.portFile)), { recursive: true, mode: 0o700 });
  const tmp = opt.portFile + ".tmp";
  fs.writeFileSync(tmp, JSON.stringify({ port: server.address().port, token }), { mode: 0o600 });
  fs.renameSync(tmp, opt.portFile);
  say("openrouter-host-proxy: listening on 127.0.0.1:" + server.address().port + ", " + opt.pins.size + " pinned model(s), caps " + opt.maxRequests + " requests / $" + opt.maxRunUsd + " per run");
});
