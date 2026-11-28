#!/usr/bin/env node
// follow-web.mjs — X-follow-list scorer: a WEB
// verification rung for the claim kinds github (follow-verify.mjs) can't
// cover. Pure — takes an injected `webFn` backend, no network of its own.
//
// Dependency contract (mirrors follow-verify.mjs's ghFn/headFn seam):
//   webFn(query) -> { found: boolean, url?, title?, snippet? }  (sync OR async)
//     Searches the open web for `query` and returns the top hit. The real
//     impl is `makeFirecrawlWebFn` (firecrawl /v2/search); tests stub it
//     directly, and the CLI can inject a hermetic FOLLOW_WEB_FIXTURE map
//     (see makeWebFn).
//
// Why a WEB rung: github-linked claims already verify via `gh api`
// (follow-verify.mjs), but most accounts' evidence is non-github —
// courses, product/tool sites, "founder of <startup>", blog posts. Those
// can only be checked against the open web. This rung upgrades exactly
// those claims from `unverified` to `verified` when the web corroborates
// them, and NEVER otherwise — grounded, not trusting. A webFn error, an
// empty result, or a result whose text doesn't corroborate the claim all
// leave the claim `unverified` (we never fabricate evidence).
//
// Composition: run this AFTER follow-verify.mjs's verifyClaims. It only
// touches web-verifiable kinds (course/role/product/tool/url) that are
// still `unverified`; claims already `verified`/`contradicted` by the
// github/headFn/account rungs are passed through untouched (no downgrade),
// and repo/followers claims (owned by other rungs) are never web-checked.

import { appendFileSync, existsSync, mkdirSync, readFileSync, realpathSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { spawnSync } from "node:child_process";
import { homedir, hostname } from "node:os";
import { dirname, join, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { createRequire } from "node:module";

export const WEB_VERIFIABLE_KINDS = new Set(["course", "role", "product", "tool", "url"]);

export const FIRECRAWL_DEFAULT_BASE_URL = "https://api.firecrawl.dev";
export const FIRECRAWL_DEFAULT_BUDGET = 20;
export const FIRECRAWL_DEFAULT_MAX_CREDITS = 5;
export const SCRAPE_BACKEND_NAMES = ["local-headless", "jina", "firecrawl"];
const FIRECRAWL_TIMEOUT_MS = 20000;

export const DEEPSEEK_DEFAULT_BASE_URL = "https://api.deepseek.com";
export const DEEPSEEK_DEFAULT_BUDGET = 20;
const DEEPSEEK_TIMEOUT_MS = 20000;
const DEEPSEEK_CALL_USD = 0.00075;
const DEEPSEEK_QUERY_MAX = 128;
const DEEPSEEK_FETCH_CHARS = 2000;

export const QMD_DEFAULT_COLLECTION = "luna";
export const QMD_DEFAULT_BUDGET = 40;
export const QMD_DEFAULT_MIN_SCORE = 0.5;
const QMD_TIMEOUT_MS = 20000;

export const CLI_DEFAULT_BUDGET = 20;
const CLI_DEFAULT_TIMEOUT_MS = 30000;

export const HERMES_DEFAULT_BUDGET = 15;
const HERMES_DEFAULT_TIMEOUT_MS = 60000;
export const HERMES_DEFAULT_TOOLSET = "web";

const STOPWORDS = new Set([
  "http", "https", "www", "com", "org", "net", "the", "and", "for", "with",
  "from", "this", "that", "founder", "cofounder", "course", "works", "work",
  "product", "tool", "builder", "building", "author", "creator", "maker",
]);

function salientTokens(text) {
  const spaced = String(text || "").replace(/([a-z0-9])([A-Z])/g, "$1 $2");
  return (spaced.toLowerCase().match(/[a-z0-9]{4,}/g) || []).filter((t) => !STOPWORDS.has(t));
}

function corroborates(claim, result) {
  const url = result.url || "";
  if (!url) return false;
  const hay = `${url} ${result.title || ""} ${result.snippet || ""}`.toLowerCase();
  const toks = salientTokens(claim.text);
  if (toks.length === 0) return false;
  return toks.some((t) => hay.includes(t));
}

/**
 * Cross-check `dossier.claims` against the open web via `webFn`. Returns a
 * NEW claims array (each claim + `status`). Only web-verifiable kinds that
 * are still `unverified` are probed; a claim becomes `verified` when webFn
 * returns `found:true` AND the result corroborates the claim text, else it
 * stays `unverified`. Claims already `verified`/`contradicted`, non-web
 * kinds, and every claim are otherwise passed through unchanged. A missing
 * `webFn` (web rung off) is a no-op — all claims pass through as-is.
 */
export async function verifyWebClaims(dossier, { webFn } = {}) {
  const claims = (dossier && dossier.claims) || [];
  if (!webFn) return claims.map((c) => ({ ...c }));

  const handle = dossier && dossier.handle ? String(dossier.handle) : "";
  const out = [];
  for (const claim of claims) {
    if (
      !WEB_VERIFIABLE_KINDS.has(claim.kind) ||
      claim.status === "verified" ||
      claim.status === "contradicted"
    ) {
      out.push({ ...claim });
      continue;
    }
    let status = "unverified";
    try {
      const claimText = String(claim.text || "").trim();
      const query = handle ? `X/Twitter account @${handle}: ${claimText}` : claimText;
      const result = await webFn(query);
      if (result && result.found && corroborates(claim, result)) {
        status = "verified";
      }
    } catch {
      status = "unverified";
    }
    out.push({ ...claim, status });
  }
  return out;
}

/**
 * Compose an array of webFns (nulls skipped) into a single webFn that tries
 * each in order and returns the FIRST `{found:true}` (short-circuit), falling
 * through to the next on a miss OR a thrown error (per-backend errors are
 * swallowed and treated as a miss). When every backend misses, returns
 * `{found:false}`. This is the free-first fallback: cheap local backends come
 * first, metered ones last, and the chain stops the moment one corroborates.
 */
export function chainWebFns(fns) {
  const active = (fns || []).filter(Boolean);
  return async function chainedWebFn(query) {
    for (const fn of active) {
      try {
        const r = await fn(query);
        if (r && r.found) return r;
      } catch {
      }
    }
    return { found: false };
  };
}

/**
 * Per-call Firecrawl ledger — same JSONL file and shape as
 * harvest-clip-body-batch.py's ledger_append. One line: ts, call_site,
 * endpoint (path only), credits, ok. Never the key, the query or any result.
 * HIMMEL_FIRECRAWL_LEDGER overrides the ~/.himmel/state/ default; a write
 * failure never breaks the search.
 */
export function ledgerAppend(callSite, endpoint, credits, ok = true, env = process.env, reason = null) {
  try {
    const lp = (env.HIMMEL_FIRECRAWL_LEDGER || "").trim() ||
      join(env.HOME || homedir(), ".himmel", "state", "firecrawl-ledger.jsonl");
    mkdirSync(dirname(lp), { recursive: true });
    const ts = new Date().toISOString().replace(/\.\d+Z$/, "Z");
    appendFileSync(lp, JSON.stringify({
      v: 1, ts, host: hostname(), source: "firecrawl", kind: "call",
      call_site: callSite, endpoint, credits, ok, ...(reason ? { reason } : {}),
    }) + "\n");
  } catch { }
}

const UNAVAILABLE_BODY = /insufficient credits|out of credits|credits? (?:have been )?exhausted|quota|payment required|upgrade your plan/i;

export function classifyUnavailable(status, body) {
  if (status === 401 || status === 403) return "auth";
  if (status === 429) return "rate-limited";
  if (UNAVAILABLE_BODY.test(body || "") || status === 402) return "exhausted";
  return null;
}

function parkedPath(env) {
  return (env.HIMMEL_FIRECRAWL_PARKED || "").trim() ||
    join(env.HOME || homedir(), ".himmel", "state", "firecrawl-parked.jsonl");
}

export function parkedAppend(kind, fields = {}, env = process.env) {
  try {
    const pp = parkedPath(env);
    mkdirSync(dirname(pp), { recursive: true });
    const ts = new Date().toISOString().replace(/\.\d+Z$/, "Z");
    appendFileSync(pp, JSON.stringify({ v: 1, ts, host: hostname(), source: "firecrawl", kind, ...fields }) + "\n");
  } catch { }
}

function parkedFold(env) {
  const out = { unavailable: false, webItems: new Set() };
  let lines = [];
  try { lines = readFileSync(parkedPath(env), "utf8").split("\n"); } catch { return out; }
  for (const line of lines) {
    let r;
    try { r = JSON.parse(line); } catch { continue; }
    if (!r || typeof r !== "object") continue;
    if (r.kind === "unavailable") out.unavailable = true;
    else if (r.kind === "available") { out.unavailable = false; out.webItems.clear(); }
    else if (r.kind === "parked" && r.call_site === "follow-web") out.webItems.add(r.item);
  }
  return out;
}

const FIRECRAWL_SEARCH_COST = 1;

/**
 * Build a firecrawl-backed `webFn(query) -> {found,url,title,snippet}`.
 * Returns null when `apiKey` is falsy (web rung disabled). Budget-capped:
 * after `budget` searches it returns `{found:false}` without spending a
 * credit. Any HTTP/parse failure resolves to `{found:false}` (never throws
 * into verifyWebClaims — which would only be caught as `unverified` anyway).
 */
export function makeFirecrawlWebFn({ apiKey, baseUrl, budget = FIRECRAWL_DEFAULT_BUDGET, maxCredits = FIRECRAWL_DEFAULT_MAX_CREDITS } = {}) {
  if (!apiKey) return null;
  const base = (baseUrl || FIRECRAWL_DEFAULT_BASE_URL).replace(/\/+$/, "");
  let remaining = budget;
  let unavailable = null;
  let wasUnavailable;
  const parkedSeen = new Set();

  const park = (query) => {
    const item = createHash("sha256").update(query).digest("hex").slice(0, 12);
    if (parkedSeen.has(item)) return;
    parkedSeen.add(item);
    if (parkedFold(process.env).webItems.has(item)) return;
    parkedAppend("parked", { call_site: "follow-web", item, reason: unavailable });
  };

  const tripCeiling = (what) => {
    remaining = 0;
    console.error(`follow-web: search unavailable: ${what} (ceiling ${maxCredits}); firecrawl search disabled for the rest of this run`);
  };

  return async function firecrawlWebFn(query) {
    if (unavailable) { park(query); return { found: false }; }
    if (remaining <= 0) return { found: false };
    remaining -= 1;
    if (wasUnavailable === undefined) wasUnavailable = parkedFold(process.env).unavailable;

    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), FIRECRAWL_TIMEOUT_MS);
    let ledgered = false;
    try {
      const r = await fetch(`${base}/v2/search`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${apiKey}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ query, limit: 3 }),
        signal: ctrl.signal,
      });
      if (!r.ok) {
        ledgered = true;
        let errBody = "";
        try { errBody = String(await r.text()).slice(0, 500); } catch { }
        const reason = classifyUnavailable(r.status, errBody);
        ledgerAppend("follow-web", "/v2/search", 0, false, process.env, reason);
        if (reason) {
          unavailable = reason;
          remaining = 0;
          console.error(`follow-web: firecrawl unavailable (${reason}); search disabled for the rest of this run, queries parked (deferred: firecrawl-unavailable)`);
          parkedAppend("unavailable", { call_site: "follow-web", reason });
          park(query);
        }
        return { found: false };
      }
      let data;
      try {
        data = await r.json();
      } catch {
        ledgered = true;
        ledgerAppend("follow-web", "/v2/search", FIRECRAWL_SEARCH_COST, false);
        if (FIRECRAWL_SEARCH_COST > maxCredits) tripCeiling(`a firecrawl search cost ${FIRECRAWL_SEARCH_COST} credits`);
        return { found: false };
      }
      ledgered = true;
      const unreadable = !!data && typeof data === "object" && "creditsUsed" in data && !Number.isInteger(data.creditsUsed);
      const credits = data && Number.isInteger(data.creditsUsed) ? data.creditsUsed : FIRECRAWL_SEARCH_COST;
      ledgerAppend("follow-web", "/v2/search", credits, !!data && data.success !== false);
      if (unreadable) tripCeiling("a firecrawl search reported a non-integer creditsUsed");
      else if (credits > maxCredits) tripCeiling(`a firecrawl search cost ${credits} credits`);
      if (data && data.success === false) {
        const reason = classifyUnavailable(null, JSON.stringify(data).slice(0, 500));
        if (reason) {
          unavailable = reason;
          remaining = 0;
          console.error(`follow-web: firecrawl unavailable (${reason}); search disabled for the rest of this run, queries parked (deferred: firecrawl-unavailable)`);
          parkedAppend("unavailable", { call_site: "follow-web", reason });
          park(query);
        }
      }
      if (!data || data.success === false) return { found: false };
      if (wasUnavailable) { wasUnavailable = false; parkedAppend("available", { call_site: "follow-web" }); }
      const results = Array.isArray(data.data)
        ? data.data
        : data.data && Array.isArray(data.data.web)
          ? data.data.web
          : [];
      const top = results[0];
      if (!top || !top.url) return { found: false };
      return {
        found: true,
        url: top.url,
        title: top.title || "",
        snippet: top.description || top.snippet || top.markdown || "",
      };
    } catch {
      if (!ledgered) ledgerAppend("follow-web", "/v2/search", 0, false);
      return { found: false };
    } finally {
      clearTimeout(t);
    }
  };
}

function listedPhiRoots(env) {
  const dir = (env.CLAUDE_GLM_CONFIG_DIR || "").trim() || join(env.HOME || homedir(), ".config", "claude-glm");
  const roots = [];
  for (const name of ["phi-roots", "egress-denylist"]) {
    let text;
    try { text = readFileSync(join(dir, name), "utf8"); } catch (e) {
      if (e && e.code === "ENOENT") continue;
      return null;
    }
    for (const line of text.split("\n")) {
      const t = line.trim();
      if (!t || t.startsWith("#")) continue;
      try { roots.push(realpathSync(t)); } catch { roots.push(t); }
    }
  }
  return roots;
}

/**
 * Egress-matrix corpus of a vault root: "salus", "luna-clippings", or null
 * (unmapped: no root, not a directory, or no Clippings/ dir inside it).
 */
export function classifyVaultCorpus(root, env = process.env) {
  if (!root) return null;
  let real;
  try {
    real = realpathSync(root);
    if (!statSync(real).isDirectory()) return null;
  } catch { return null; }
  const listed = listedPhiRoots(env);
  if (listed === null) return "salus";
  let clip;
  try {
    clip = realpathSync(join(real, "Clippings"));
    if (!statSync(clip).isDirectory()) return null;
  } catch { return null; }
  for (const p of [real, clip]) if (isSalusPath(p, listed)) return "salus";
  return "luna-clippings";
}

export function isSalusPath(p, listed) {
  for (let d = p, prev = ""; d !== prev; prev = d, d = dirname(d)) {
    if (existsSync(join(d, ".salus")) || existsSync(join(d, ".salus-profile"))) return true;
  }
  for (const lr of listed) {
    if (lr === sep || p === lr || p.startsWith(lr + sep) || lr.startsWith(p + sep)) return true;
  }
  return false;
}

/**
 * True when a clip file may be read and sent to a search rung: its realpath
 * stays under the realpath of Clippings/ and is not a salus path. A symlinked
 * .md can point anywhere, so the directory-level check in classifyVaultCorpus
 * does not cover it. Fails closed (false) on any resolution error.
 */
export function clipFileEgressClear(file, clipRootReal, env = process.env) {
  let real;
  try { real = realpathSync(file); } catch { return false; }
  if (real !== clipRootReal && !real.startsWith(clipRootReal + sep)) return false;
  const listed = listedPhiRoots(env);
  if (listed === null) return false;
  return !isSalusPath(real, listed);
}

function deepseekEgressVerdict(corpus, env) {
  if (!corpus) return { ok: false, why: "content is not mapped to an egress-matrix corpus" };
  const evalCli = fileURLToPath(new URL("../../../../../scripts/guardrails/egress-matrix-eval.mjs", import.meta.url));
  const res = spawnSync(process.execPath, [evalCli, corpus, "deepseek", "enrichment"], { encoding: "utf8", timeout: 10000 });
  if (res.error || res.status !== 0) return { ok: false, why: "egress matrix unreadable" };
  const verdict = String(res.stdout || "").split("\t")[0];
  if (verdict === "allow" || verdict === "allow+log") return { ok: true };
  if (verdict === "conditional" && env.FOLLOW_WEB_DEEPSEEK === "1") return { ok: true };
  return { ok: false, why: `egress matrix verdict for ${corpus} is ${verdict}` };
}

function deepseekLedgerAppend(endpoint, usd, ok, env) {
  try {
    const lp = (env.HIMMEL_FIRECRAWL_LEDGER || "").trim() ||
      join(env.HOME || homedir(), ".himmel", "state", "firecrawl-ledger.jsonl");
    mkdirSync(dirname(lp), { recursive: true });
    const ts = new Date().toISOString().replace(/\.\d+Z$/, "Z");
    appendFileSync(lp, JSON.stringify({
      v: 1, ts, host: hostname(), source: "deepseek", kind: "call",
      call_site: "follow-web", endpoint, credits: 0, usd, ok,
    }) + "\n");
  } catch { }
}

/**
 * Build a DeepSeek-backed `webFn(query) -> {found,url,title,snippet}`. Returns
 * null unless FOLLOW_WEB_DEEPSEEK=1, DEEPSEEK_API_KEY is set and the egress
 * matrix allows the root's corpus. Budget-capped; a 401/402/403/429 disables
 * the rung for the rest of the run. Fetch (top hit, first 2000 chars) is used
 * only when the search hit carries no snippet or summary. Never throws.
 */
export function makeDeepseekWebFn(env = process.env, { vaultRoot } = {}) {
  if (env.FOLLOW_WEB_DEEPSEEK !== "1") return null;
  const apiKey = (env.DEEPSEEK_API_KEY || "").trim();
  if (!apiKey) return null;
  const verdict = deepseekEgressVerdict(classifyVaultCorpus(vaultRoot || (env.FOLLOW_WEB_VAULT_ROOT || "").trim(), env), env);
  if (!verdict.ok) {
    console.error(`follow-web: deepseek refused: ${verdict.why}`);
    return null;
  }
  const base = ((env.DEEPSEEK_BASE_URL || "").trim() || DEEPSEEK_DEFAULT_BASE_URL).replace(/\/+$/, "");
  let remaining = envNonNegInt(env, "FOLLOW_WEB_DEEPSEEK_BUDGET", DEEPSEEK_DEFAULT_BUDGET);
  let disabled = false;

  const post = async (path, body) => {
    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), DEEPSEEK_TIMEOUT_MS);
    try {
      const r = await fetch(`${base}${path}`, {
        method: "POST",
        headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json" },
        body: JSON.stringify(body),
        signal: ctrl.signal,
      });
      let data = null;
      if (r.ok) { try { data = await r.json(); } catch { data = null; } }
      return { status: r.status, data };
    } catch {
      return null;
    } finally {
      clearTimeout(t);
    }
  };

  return async function deepseekWebFn(query) {
    if (disabled || remaining <= 0) return { found: false };
    remaining -= 1;
    const res = await post("/v1/tools/search", { query: String(query).slice(0, DEEPSEEK_QUERY_MAX), count: 3 });
    if (!res) { deepseekLedgerAppend("/v1/tools/search", 0, false, env); return { found: false }; }
    if (res.status < 200 || res.status >= 300) {
      deepseekLedgerAppend("/v1/tools/search", 0, false, env);
      if ([401, 402, 403, 429].includes(res.status)) {
        disabled = true;
        console.error(`follow-web: deepseek unavailable (HTTP ${res.status}); search disabled for the rest of this run`);
      }
      return { found: false };
    }
    const results = res.data && Array.isArray(res.data.results) ? res.data.results : [];
    const top = results[0];
    deepseekLedgerAppend("/v1/tools/search", DEEPSEEK_CALL_USD, true, env);
    if (!top || !top.url) return { found: false };
    let snippet = top.snippet || top.summary || "";
    if (!snippet) {
      const f = await post("/v1/tools/fetch", { url: top.url });
      const fetched = !!f && f.status >= 200 && f.status < 300;
      deepseekLedgerAppend("/v1/tools/fetch", fetched ? DEEPSEEK_CALL_USD : 0, fetched, env);
      if (f && [401, 402, 403, 429].includes(f.status)) {
        disabled = true;
        console.error(`follow-web: deepseek unavailable (HTTP ${f.status}); search disabled for the rest of this run`);
      }
      snippet = f && f.data && typeof f.data.content === "string" ? f.data.content.slice(0, DEEPSEEK_FETCH_CHARS) : "";
    }
    return { found: true, url: top.url, title: top.title || "", snippet };
  };
}

function qmdInvoker(env) {
  const bunRoot = env.BUN_INSTALL || join(homedir(), ".bun");
  const bunQmd = join(bunRoot, "install", "global", "node_modules", "@tobilu", "qmd", "dist", "cli", "qmd.js");
  if (existsSync(bunQmd)) return { file: "bun", pre: [bunQmd] };
  return { file: "qmd", pre: [] };
}

/**
 * Build a qmd-backed `webFn(query) -> {found,url,title,snippet}`. Returns null
 * unless `FOLLOW_WEB_QMD` is set (default OFF). Budget-capped: after `budget`
 * lookups it returns `{found:false}` without spawning. Any spawn/parse failure
 * resolves to `{found:false}` (never throws). Maps the top `qmd search --json`
 * hit's `file`/`title`/`snippet` into the webFn contract; verifyWebClaims then
 * still requires a claim-specific token in that evidence before verifying.
 */
export function makeQmdWebFn(env = process.env) {
  if (!env.FOLLOW_WEB_QMD) return null;
  const collection = (env.FOLLOW_WEB_QMD_COLLECTION || "").trim() || QMD_DEFAULT_COLLECTION;
  const minScore = parseFloat(env.FOLLOW_WEB_QMD_MIN_SCORE || "") || QMD_DEFAULT_MIN_SCORE;
  let remaining = parseInt(env.FOLLOW_WEB_QMD_BUDGET || "", 10) || QMD_DEFAULT_BUDGET;
  const inv = qmdInvoker(env);

  return function qmdWebFn(query) {
    if (remaining <= 0) return { found: false };
    remaining -= 1;
    try {
      const res = spawnSync(
        inv.file,
        [...inv.pre, "search", query, "--json", "-c", collection, "--min-score", String(minScore), "-n", "1"],
        { encoding: "utf8", timeout: QMD_TIMEOUT_MS, maxBuffer: 8 * 1024 * 1024 },
      );
      if (res.error || res.status !== 0 || !res.stdout) return { found: false };
      const arr = JSON.parse(res.stdout);
      const top = Array.isArray(arr) ? arr[0] : null;
      if (!top || !top.file) return { found: false };
      return { found: true, url: top.file, title: top.title || "", snippet: top.snippet || "" };
    } catch {
      return { found: false };
    }
  };
}

function extractJsonObject(text) {
  const s = String(text || "");
  const start = s.indexOf("{");
  if (start === -1) return null;
  let depth = 0, inStr = false, esc = false;
  for (let i = start; i < s.length; i += 1) {
    const ch = s[i];
    if (esc) { esc = false; continue; }
    if (ch === "\\") { esc = true; continue; }
    if (ch === '"') { inStr = !inStr; continue; }
    if (inStr) continue;
    if (ch === "{") depth += 1;
    else if (ch === "}") { depth -= 1; if (depth === 0) return s.slice(start, i + 1); }
  }
  return null;
}

function webFactCheckPrompt(query) {
  return (
    "You are a web fact-checker. Search the web to verify this claim about a " +
    "person or online account. Reply with ONLY a single JSON object and nothing " +
    'else, exactly this shape: {"found":boolean,"url":string,"title":string,"snippet":string}. ' +
    'Set "found" true ONLY if a real web page corroborates the claim; otherwise ' +
    'false with empty strings. Claim: ' + query
  );
}

function parseWebFactStdout(stdout) {
  const objText = extractJsonObject(stdout);
  if (!objText) return { found: false };
  let parsed;
  try {
    parsed = JSON.parse(objText);
  } catch {
    return { found: false };
  }
  if (!parsed || !parsed.found) return { found: false };
  return { found: true, url: parsed.url || "", title: parsed.title || "", snippet: parsed.snippet || "" };
}

/**
 * Build a generalized external-CLI-backed `webFn(query) -> {found,url,title,
 * snippet}`. The operator sets FOLLOW_WEB_CLI to
 * the command (bare name or absolute path) and FOLLOW_WEB_CLI_ARGS to
 * whatever flags run one headless prompt; the prompt is passed as the LAST arg.
 * Returns null unless FOLLOW_WEB_CLI is set (default OFF); agy is refused
 * because Antigravity work requires the guarded T3 thread lane. Budget-capped: after
 * `budget` calls it returns `{found:false}` without spawning. Any spawn error /
 * nonzero status / non-JSON reply resolves to `{found:false}` (never throws).
 * verifyWebClaims still requires a claim-specific token in the returned evidence.
 */
export function makeCliWebFn(env = process.env) {
  const cmd = (env.FOLLOW_WEB_CLI || "").trim();
  if (!cmd) return null;
  if (/^agy(?:\.exe|\.cmd)?$/i.test(cmd.replace(/\\/g, "/").split("/").pop())) return null;
  const extra = (env.FOLLOW_WEB_CLI_ARGS || "").trim();
  const preArgs = extra ? extra.split(/\s+/) : [];
  let remaining = parseInt(env.FOLLOW_WEB_CLI_BUDGET || "", 10) || CLI_DEFAULT_BUDGET;
  const timeout = parseInt(env.FOLLOW_WEB_CLI_TIMEOUT_MS || "", 10) || CLI_DEFAULT_TIMEOUT_MS;

  return function cliWebFn(query) {
    if (remaining <= 0) return { found: false };
    remaining -= 1;
    try {
      const res = spawnSync(cmd, [...preArgs, webFactCheckPrompt(query)], {
        encoding: "utf8",
        timeout,
        maxBuffer: 8 * 1024 * 1024,
      });
      if (res.error || res.status !== 0 || !res.stdout) return { found: false };
      return parseWebFactStdout(res.stdout);
    } catch {
      return { found: false };
    }
  };
}

/**
 * Build a hermes-backed `webFn(query) -> {found,url,title,snippet}` via the
 * repo's multi-provider chokepoint scripts/hermes/invoke.sh. Returns null unless
 * FOLLOW_WEB_HERMES is truthy (default OFF — an unconfigured run never fans
 * hermes calls). The default `todo` toolset has NO network, so the run passes a
 * web-search toolset (FOLLOW_WEB_HERMES_TOOLSET, default "web"). Budget-capped;
 * any spawn/parse failure resolves to `{found:false}` (never throws).
 */
export function makeHermesWebFn(env = process.env) {
  if (!env.FOLLOW_WEB_HERMES) return null;
  const scriptPath = fileURLToPath(new URL("../../../../../scripts/hermes/invoke.sh", import.meta.url));
  const bashBin = createRequire(import.meta.url)("../../../../../scripts/hooks/run-hook-with-bash.js").resolveBash();
  if (!bashBin) return null;
  const toolset = (env.FOLLOW_WEB_HERMES_TOOLSET || "").trim() || HERMES_DEFAULT_TOOLSET;
  const model = (env.FOLLOW_WEB_HERMES_MODEL || "").trim();
  let remaining = parseInt(env.FOLLOW_WEB_HERMES_BUDGET || "", 10) || HERMES_DEFAULT_BUDGET;
  const timeout = parseInt(env.FOLLOW_WEB_HERMES_TIMEOUT_MS || "", 10) || HERMES_DEFAULT_TIMEOUT_MS;

  return function hermesWebFn(query) {
    if (remaining <= 0) return { found: false };
    remaining -= 1;
    const args = [scriptPath, "--toolsets", toolset];
    if (model) args.push("--model", model);
    args.push(webFactCheckPrompt(query));
    try {
      const res = spawnSync(bashBin, args, { encoding: "utf8", timeout, maxBuffer: 8 * 1024 * 1024 });
      if (res.error || res.status !== 0 || !res.stdout) return { found: false };
      return parseWebFactStdout(res.stdout);
    } catch {
      return { found: false };
    }
  };
}

function readFixtureEnv(name, env) {
  const raw = env[name];
  if (raw == null || raw === "") return null;
  try {
    if (existsSync(raw)) return readFileSync(raw, "utf8");
  } catch {
  }
  return raw;
}

/**
 * Build a webFn from a FOLLOW_WEB_FIXTURE JSON map (query -> result object).
 * `raw` is the JSON text (map of exact query string -> {found,url,title,
 * snippet}). An unknown query resolves to `{found:false}` (a miss, not an
 * error) so a fixture only needs the queries a test cares about.
 */
export function makeFixtureWebFn(raw) {
  const map = JSON.parse(raw);
  return (query) => (query in map ? map[query] : { found: false });
}

function envNonNegInt(env, key, fallback) {
  const raw = (env[key] || "").trim();
  if (!raw) return fallback;
  if (!/^[0-9]+$/.test(raw)) throw new Error(`${key} must be a non-negative integer, got '${raw}'`);
  return parseInt(raw, 10);
}

function scrapeDenyList(env) {
  const names = (env.HARVEST_SCRAPE_DENY || "").split(",").map((n) => n.trim()).filter(Boolean);
  const unknown = names.filter((n) => n !== "all" && !SCRAPE_BACKEND_NAMES.includes(n));
  if (unknown.length) {
    throw new Error(`unknown HARVEST_SCRAPE_DENY ${unknown.join(",")} (valid: ${SCRAPE_BACKEND_NAMES.join(", ")}, all)`);
  }
  return names;
}

/**
 * Resolve the webFn the CLI should use, fixture-first, then a FREE-FIRST
 * fallback chain (mirrors follow-list-score.mjs's makeFetchFn precedence):
 *   FOLLOW_WEB_FIXTURE set -> hermetic fixture-backed webFn (tests/CI).
 *   else -> chainWebFns of the enabled backends, tried in order:
 *     1. qmd    (FREE local vault BM25)     — gated on FOLLOW_WEB_QMD
 *     2. cli    (external prompt-in/JSON CLI) — gated on FOLLOW_WEB_CLI
 *     3. hermes (multi-provider agent)       — gated on FOLLOW_WEB_HERMES
 *     4. deepseek (OPT-IN, PRC-hosted)       — gated on FOLLOW_WEB_DEEPSEEK=1 + DEEPSEEK_API_KEY
 *     5. firecrawl (metered, LAST)           — gated on FIRECRAWL_API_KEY
 *   Each backend is independently budget-capped; the chain returns the first
 *   `{found:true}` and only reaches firecrawl when the free rungs miss.
 *   If NO backend is enabled -> null (web rung OFF; verifyWebClaims no-ops).
 * The parent passes the result straight to verifyWebClaims(dossier,{webFn}).
 */
export function makeWebFn(env = process.env, { vaultRoot } = {}) {
  const fixtureRaw = readFixtureEnv("FOLLOW_WEB_FIXTURE", env);
  if (fixtureRaw != null) return makeFixtureWebFn(fixtureRaw);

  const apiKey = (env.FIRECRAWL_API_KEY || "").trim();
  const baseUrl = (env.FIRECRAWL_BASE_URL || "").trim() || undefined;
  const fcBudget = (env.FOLLOW_WEB_BUDGET || "").trim()
    ? envNonNegInt(env, "FOLLOW_WEB_BUDGET", FIRECRAWL_DEFAULT_BUDGET)
    : envNonNegInt(env, "HARVEST_FIRECRAWL_BUDGET", FIRECRAWL_DEFAULT_BUDGET);
  const maxCredits = envNonNegInt(env, "HARVEST_FIRECRAWL_MAX_CREDITS", FIRECRAWL_DEFAULT_MAX_CREDITS);

  const denied = scrapeDenyList(env);
  const fcDenied = denied.includes("all") || denied.includes("firecrawl");
  if (fcDenied && apiKey) {
    console.error("follow-web: search unavailable: firecrawl is denied by HARVEST_SCRAPE_DENY");
  }

  const hermesDenied = denied.includes("all");
  if (hermesDenied && (env.FOLLOW_WEB_HERMES || "").trim()) {
    console.error("follow-web: search unavailable: the hermes rung is denied by HARVEST_SCRAPE_DENY=all");
  }

  const chain = [
    makeQmdWebFn(env),
    makeCliWebFn(env),
    hermesDenied ? null : makeHermesWebFn(env),
    hermesDenied ? null : makeDeepseekWebFn(env, { vaultRoot }),
    fcDenied ? null : makeFirecrawlWebFn({ apiKey, baseUrl, budget: fcBudget, maxCredits }),
  ].filter(Boolean);

  if (chain.length === 0) return null;
  return chainWebFns(chain);
}
