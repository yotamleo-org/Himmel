#!/usr/bin/env node
// openrouter-host-proxy.mjs — host-only loopback forwarder: the one place OPENROUTER_TEST_API_KEY lives.
// Usage: openrouter-host-proxy.mjs --check-egress <matrix> [path...] | --matrix <m> --port-file <f> [options]
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import http from "node:http";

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

const argv = process.argv.slice(2);
if (argv[0] === "--check-egress") {
  egress(argv[1], argv.slice(2));
  process.exit(0);
}

const verifyDir = process.env.HIMMEL_VERIFY_DIR || path.join(os.homedir(), ".himmel", "verify");
const opt = { allow: [], dailyLog: path.join(verifyDir, "openrouter-daily-spend.jsonl"), maxTokens: 128, maxRequests: 24, maxRunUsd: 0.25, minCredit: 0.5, dailyMax: 1, ttl: 900, priceIn: 1, priceOut: 5, upstream: "https://openrouter.ai/api/v1" };
for (let i = 0; i < argv.length; i += 2) {
  const k = argv[i], v = argv[i + 1];
  if (v === undefined) die(2, "missing value for " + k);
  if (k === "--matrix") opt.matrix = v;
  else if (k === "--port-file") opt.portFile = v;
  else if (k === "--parent-pid") opt.parent = Number(v);
  else if (k === "--allow-model") opt.allow.push(v);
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
  else die(2, "unknown option " + k);
}
for (const k of ["maxRequests", "maxRunUsd", "maxTokens", "minCredit", "dailyMax", "ttl", "priceIn", "priceOut"]) {
  if (!Number.isFinite(opt[k]) || opt[k] < 0) die(2, "bad numeric option " + k);
}
if (!opt.matrix || !opt.portFile) die(2, "--matrix and --port-file are required");
if (opt.allow.length < 1) die(2, "at least one --allow-model is required");
for (const m of opt.allow) if (!/^[A-Za-z0-9._-]+\/[A-Za-z0-9._:-]+$/.test(m)) die(2, "bad model slug");
if (!/^https:\/\/openrouter\.ai\//.test(opt.upstream + "/") && !/^http:\/\/(127\.0\.0\.1|localhost)(:|\/)/.test(opt.upstream + "/")) {
  die(3, "REFUSED - upstream must be https://openrouter.ai or loopback");
}
egress(opt.matrix, []);
if (!KEY) die(2, "OPENROUTER_TEST_API_KEY did not resolve; nothing started");

const today = () => new Date().toISOString().slice(0, 10);
const readDaily = () => {
  if (!opt.dailyLog || !fs.existsSync(opt.dailyLog)) return 0;
  let sum = 0;
  for (const l of fs.readFileSync(opt.dailyLog, "utf8").split("\n")) {
    try { const r = JSON.parse(l); if (r.date === today() && Number.isFinite(r.usd)) sum += r.usd; } catch (_) {}
  }
  return sum;
};
const appendDaily = (row) => {
  if (!opt.dailyLog) return;
  fs.mkdirSync(path.dirname(opt.dailyLog), { recursive: true, mode: 0o700 });
  fs.appendFileSync(opt.dailyLog, JSON.stringify(row) + "\n", { mode: 0o600 });
};
const logLine = (o) => {
  if (!opt.log) return;
  fs.appendFileSync(opt.log, redact(JSON.stringify({ ts: new Date().toISOString(), ...o })) + "\n", { mode: 0o600 });
};
const upstreamGet = async (p) => {
  const r = await fetch(opt.upstream + p, { headers: { Authorization: "Bearer " + KEY }, signal: AbortSignal.timeout(8000) });
  if (!r.ok) return null;
  try { return await r.json(); } catch (_) { return null; }
};

const spentToday = readDaily();
if (spentToday >= opt.dailyMax) die(5, "daily spend $" + spentToday.toFixed(4) + " already at MAX_DAILY_USD=" + opt.dailyMax);
const credits = await upstreamGet("/credits").catch(() => null);
const remaining = credits && credits.data ? Number(credits.data.total_credits) - Number(credits.data.total_usage) : NaN;
if (!Number.isFinite(remaining)) die(5, "remaining credit UNKNOWN; refusing");
if (remaining < opt.minCredit) die(5, "remaining credit $" + remaining.toFixed(2) + " is below OPENROUTER_MIN_CREDIT_USD=" + opt.minCredit);
const keyInfo = await upstreamGet("/key").catch(() => null);
if (!keyInfo || !keyInfo.data) die(5, "key limit UNKNOWN; refusing");
const limit = keyInfo.data.limit_remaining;
if (limit !== null && limit !== undefined && !(Number(limit) >= opt.minCredit)) die(5, "key limit_remaining $" + limit + " is below OPENROUTER_MIN_CREDIT_USD=" + opt.minCredit);

const token = "CANARY-OR-RUN-" + crypto.randomBytes(16).toString("hex");
const ALLOWED_KEYS = new Set(["model", "messages", "max_tokens", "temperature", "tools", "tool_choice", "provider", "reasoning"]);
let requests = 0, spent = 0, queue = Promise.resolve();

const estimate = (b) => {
  const chars = JSON.stringify(b.messages || []).length + JSON.stringify(b.tools || []).length;
  return (Math.ceil(chars / 3) * opt.priceIn + b.max_tokens * opt.priceOut) / 1e6;
};
const tokenOk = (got) => {
  const a = Buffer.from(String(got || "")), b = Buffer.from(token);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
};

async function forward(body) {
  const b = JSON.parse(body);
  if (!b || typeof b !== "object" || Array.isArray(b)) return [400, "body must be a JSON object"];
  for (const k of Object.keys(b)) if (!ALLOWED_KEYS.has(k)) return [400, "field not allowed: " + k];
  if (!opt.allow.includes(b.model)) return [403, "model not pinned for this run"];
  if (!Number.isInteger(b.max_tokens) || b.max_tokens < 1 || b.max_tokens > opt.maxTokens) return [400, "max_tokens must be 1.." + opt.maxTokens];
  if (!Array.isArray(b.messages) || b.messages.length < 1 || JSON.stringify(b.messages).length > 2400) return [400, "messages missing or too long"];
  if (b.reasoning !== undefined && JSON.stringify(b.reasoning) !== '{"enabled":false}') return [400, "reasoning may only be {enabled:false}"];
  if (b.tools !== undefined && (!Array.isArray(b.tools) || b.tools.length > 2)) return [400, "tools must be an array of at most 2"];
  const order = b.provider && Array.isArray(b.provider.order) ? b.provider.order.filter((x) => typeof x === "string" && /^[A-Za-z0-9 ._-]{1,40}$/.test(x)).slice(0, 2) : [];
  if (order.length < 1) return [400, "provider.order is required: no open-ended routing"];
  if (requests >= opt.maxRequests) return [429, "run request cap reached"];
  const worst = estimate(b);
  if (spent + worst > opt.maxRunUsd) return [429, "run USD cap reached"];
  if (spentToday + spent + worst > opt.dailyMax) return [429, "daily USD cap reached"];
  requests += 1;
  const out = { ...b, provider: { order, allow_fallbacks: false }, usage: { include: true }, stream: false };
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
    logLine({ model: b.model, status: 502, ms: Date.now() - t0, err: e && e.name });
    return [502, "upstream request failed"];
  }
  let usd = 0, pt = 0, ct = 0;
  try {
    const u = JSON.parse(text).usage || {};
    pt = Number(u.prompt_tokens) || 0; ct = Number(u.completion_tokens) || 0;
    usd = typeof u.cost === "number" ? u.cost : (pt * opt.priceIn + ct * opt.priceOut) / 1e6;
  } catch (_) {}
  if (res.ok && usd === 0) usd = worst;
  spent += usd;
  appendDaily({ v: 1, ts: new Date().toISOString(), host: os.hostname(), source: "openrouter-host-proxy", kind: "openrouter-spend", date: today(), model: b.model, usd });
  logLine({ model: b.model, status: res.status, ms: Date.now() - t0, prompt_tokens: pt, completion_tokens: ct, usd });
  return [res.status, redact(text), true];
}

const server = http.createServer((req, res) => {
  const reply = (code, text, raw) => {
    res.writeHead(code, { "Content-Type": "application/json" });
    res.end(raw ? text : JSON.stringify({ error: text }));
  };
  if (!tokenOk(req.headers["x-slim-token"])) return reply(403, "bad run token");
  if (req.method !== "POST" || req.url !== "/chat/completions") return reply(404, "only POST /chat/completions");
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
  say("openrouter-host-proxy: listening on 127.0.0.1:" + server.address().port + ", " + opt.allow.length + " pinned model(s), caps " + opt.maxRequests + " requests / $" + opt.maxRunUsd + " per run");
});
