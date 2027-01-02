#!/usr/bin/env node
// Usage: critic-pair.cjs context|dispatch|candidates|state|split|quote-check|verdicts ...; one JSON line on stdout, exit 0, 1 read or config failure, 2 usage.
"use strict";

const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const { execFileSync } = require("node:child_process");
const { familyOf } = require("../lib/model-family.cjs");
const { normalizeFileAnchor, normalizeClaim } = require("../cr/finding-fingerprint.js");
const { filterRows } = require("../cr/ledger-amend-auth.js");

class ConfigError extends Error {}

const gitEnv = () => Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_")));
const gitOut = (args) => execFileSync("git", args, { encoding: "utf8", env: gitEnv(), stdio: ["ignore", "pipe", "ignore"] }); // git-env-ok: gitEnv() drops every GIT_* name

const sha256 = (text) => crypto.createHash("sha256").update(text, "utf8").digest("hex");
const canon = (v) => {
  if (Array.isArray(v)) return "[" + v.map(canon).join(",") + "]";
  if (v !== null && typeof v === "object") {
    return "{" + Object.keys(v).sort().filter((k) => v[k] !== undefined).map((k) => JSON.stringify(k) + ":" + canon(v[k])).join(",") + "}";
  }
  return JSON.stringify(v);
};
const isObj = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const full = (h) => typeof h === "string" && /^[0-9a-f]{40}$/.test(h);

const LASTING = new Set(["quota-5h", "quota-long", "auth"]);
const TRANSIENT = new Set(["timeout", "rate-limit", "hermes-gateway-down", "http-5xx", "upstream-error",
  "empty-response", "panel-deadline", "fallback-budget", "pair-reserve"]);
const INVALID = new Set(["usage-error", "critic-skipped", "critic-broke", "http-4xx", "malformed-output",
  "codex-dispatch-refused"]);
function reasonClass(word) {
  if (typeof word !== "string" || word === "") return "invalid";
  if (LASTING.has(word)) return "lasting";
  if (TRANSIENT.has(word)) return "transient";
  if (INVALID.has(word) || /^generic-rc-\d+$/.test(word)) return "invalid";
  return "invalid";
}

function baseRegistry(anchorDir) {
  const lib = path.join(anchorDir, "scripts", "lib", "critics-config.sh");
  let resolved;
  try {
    resolved = JSON.parse(execFileSync("bash", ["-c", '. "$1" && critics_config_resolve "$2"', "_", lib, path.join(anchorDir, "scripts", "cr")],
      { encoding: "utf8", env: Object.assign(gitEnv(), { CRITICS_LOCAL_JSON: "/dev/null/no-overlay" }), stdio: ["ignore", "pipe", "ignore"] }));
  } catch {
    throw new ConfigError("the base registry cannot be resolved");
  }
  const file = resolved && resolved.files && resolved.files.base;
  if (typeof file !== "string" || file === "") throw new ConfigError("the resolver names no base file");
  let text;
  try {
    if (file.endsWith("@main")) {
      const common = gitOut(["-C", path.dirname(lib), "rev-parse", "--path-format=absolute", "--git-common-dir"]).trim();
      text = gitOut(["--git-dir=" + common, "show", "refs/heads/main:" + file.match(/scripts\/(?:cr|handover)\/critics\.json(?=@main$)/)[0]]);
    } else {
      text = fs.readFileSync(file, "utf8");
    }
    const reg = JSON.parse(text);
    if (!isObj(reg)) throw new Error("not an object");
    return reg;
  } catch {
    throw new ConfigError("the base registry file cannot be read or parsed");
  }
}

const panelRows = (reg) => (Array.isArray(reg.panel) ? reg.panel : []).filter((r) => isObj(r) && typeof r.slug === "string");
const standbyRows = (reg) => (Array.isArray(reg.standby) ? reg.standby : []).filter((r) => isObj(r) && typeof r.slug === "string");
const isHardPanel = (r) => (r.mode === undefined || r.mode === "hard") && r.provider !== "github-app";

function roles(row, reg) {
  const slug = typeof row === "string" ? row : row && row.slug;
  const p = panelRows(reg).find((r) => r.slug === slug);
  if (p) {
    if (!isHardPanel(p)) return [];
    if (Object.prototype.hasOwnProperty.call(p, "roles")) throw new ConfigError("a hard row may not carry roles: " + slug);
    return ["hard"];
  }
  const s = standbyRows(reg).find((r) => r.slug === slug);
  if (!s) return [];
  if (!Object.prototype.hasOwnProperty.call(s, "roles")) return ["standby"];
  const ok = Array.isArray(s.roles) && s.roles.length > 0 && s.roles.every((x) => x === "standby" || x === "pair");
  if (!ok) throw new ConfigError("roles of " + slug + " must be a non-empty subset of standby, pair");
  return s.roles.slice();
}

const isGemini = (provider) => provider === "gemini-api";

function exactModel(name) {
  if (!/^[a-z]+$/.test(name)) return name;
  try {
    return execFileSync("bash", [path.join(__dirname, "..", "cr", "critic-model.sh"), name], { encoding: "utf8", env: gitEnv(), stdio: ["ignore", "pipe", "ignore"] }).trim();
  } catch {
    throw new ConfigError("the model list names no model for " + name);
  }
}

function buildRecord(row, originNwo) {
  const fb = Array.isArray(row.fallback_models) ? row.fallback_models : (row.fallback_model ? [row.fallback_model] : []);
  const first = row.route_provider || row.provider;
  if (typeof row.model !== "string" || row.model === "" || typeof first !== "string" || first === "") {
    throw new ConfigError("row " + row.slug + " lacks a model or a provider");
  }
  const attempt = (n, model, provider) => ({
    n, model, provider,
    effort: isGemini(provider) ? null : (row.effort === undefined ? null : row.effort),
    max_budget_usd: isGemini(provider) ? (typeof row.max_budget_usd === "number" ? row.max_budget_usd : null) : null,
  });
  const attempts = [attempt(1, exactModel(row.model), first)];
  fb.forEach((m, i) => attempts.push(attempt(i + 2, m, row.fallback_provider || first)));
  const keep = row.standby_reserve_usd;
  if (attempts.some((a) => isGemini(a.provider))) {
    if (typeof keep !== "number" || !Number.isFinite(keep) || keep <= 0) throw new ConfigError("row " + row.slug + " needs standby_reserve_usd");
    for (const a of attempts) {
      const b = a.max_budget_usd;
      if (isGemini(a.provider) && !(typeof b === "number" && Number.isFinite(b) && b > 0 && Math.round(b * 100) / 100 === b)) {
        throw new ConfigError("row " + row.slug + " needs a finite positive max_budget_usd in whole cents on its gemini-api route");
      }
    }
  }
  const rec = {
    slug: row.slug,
    origin_nwo: row.origin_nwo === undefined ? null : row.origin_nwo,
    fallback_trigger: row.fallback_trigger === undefined ? null : row.fallback_trigger,
    keep_usd: typeof keep === "number" ? keep : null,
    attempts,
  };
  rec.sha256 = sha256(canon(rec));
  return rec;
}

function normNwo(v) {
  const s = String(v == null ? "" : v).trim();
  const m = /^(?:https:\/\/(?:[^/@]+@)?|ssh:\/\/git@|git@)github\.com[:/]([^/]+\/[^/]+?)(?:\.git)?\/?$/.exec(s);
  return (m ? m[1] : s).toLowerCase();
}

const DISPATCH_FIELDS = ["model", "provider", "route_provider", "effort", "fallback_models", "fallback_model", "fallback_provider",
  "fallback_trigger", "max_budget_usd", "standby_reserve_usd", "origin_nwo"];
const isClaudeRoute = (r) => /^claude/.test(String(r.route_provider || r.provider || ""));

function context({ root, branch, head, slotJson, baseRegistry: reg, families, originUrl, anchor, env }) {
  const procEnv = env || process.env;
  const hardRows = panelRows(reg).filter(isHardPanel);
  const standby = standbyRows(reg);
  hardRows.forEach((r) => roles(r, reg));
  const standbyRoles = new Map(standby.map((r) => [r.slug, roles(r, reg)]));
  const baseAll = hardRows.map((r) => r.slug).concat(standby.map((r) => r.slug));
  const origin = normNwo(originUrl);
  const baseRows = [];
  for (const r of hardRows) baseRows.push({ row: r, roles: ["hard"] });
  for (const r of standby) if (standbyRoles.get(r.slug).includes("pair")) baseRows.push({ row: r, roles: standbyRoles.get(r.slug) });
  const rowsOut = baseRows.map(({ row, roles: rl }) => ({
    slug: row.slug, roles: rl, family: familyOf(row.model), origin_nwo: row.origin_nwo === undefined ? null : row.origin_nwo,
    dispatch: buildRecord(row, origin),
  }));
  const resolved = slotJson && isObj(slotJson) ? slotJson : null;
  const slots = {};
  const baseBySlug = new Map(hardRows.concat(standby).map((r) => [r.slug, r]));
  for (const slug of baseAll) {
    const b = baseBySlug.get(slug);
    const isStandby = standby.some((s) => s.slug === slug);
    let disabled = false, equal = true;
    if (resolved) {
      const list = isStandby ? resolved.standby : resolved.panel;
      const r = (Array.isArray(list) ? list : []).find((x) => x && x.slug === slug);
      disabled = !r || (!isStandby && !(r.mode === "hard" && r.provider !== "github-app"));
      if (r) {
        equal = DISPATCH_FIELDS.every((f) => canon(r[f]) === canon(b[f])) && !(isClaudeRoute(b) && procEnv.CR_CLAUDE_CRITIC_EFFORT);
      } else equal = false;
    }
    slots[slug] = { disabled, base_equal: equal };
  }
  return {
    root, branch, head, anchor: anchor || null, origin_nwo: origin, authors: (families || []).slice().sort(),
    base_all: baseAll, base_rows: rowsOut, slot_sha256: sha256(canon(rowsOut)), slots,
  };
}

function dispatch(ctx, slug, reg) {
  if (!ctx.base_all.includes(slug)) throw new ConfigError("slug " + slug + " is not in base_all");
  const eager = ctx.base_rows.find((r) => r.slug === slug);
  if (eager) return eager.dispatch;
  const regUse = reg || baseRegistry(ctx.anchor || defaultAnchor());
  const row = panelRows(regUse).concat(standbyRows(regUse)).find((r) => r.slug === slug);
  if (!row) throw new ConfigError("slug " + slug + " is not in the base registry");
  return buildRecord(row, ctx.origin_nwo);
}

function candidates(ctx, accepted) {
  const acc = accepted || [];
  const slugs = new Set(acc.map((a) => a.slug));
  const excluded = new Set(ctx.authors);
  for (const a of acc) {
    const f = familyOf(a.responding_model);
    if (f) excluded.add(f);
  }
  const out = [];
  for (const r of ctx.base_rows) {
    if (slugs.has(r.slug) || r.family === null || excluded.has(r.family)) continue;
    if (r.origin_nwo !== null && String(r.origin_nwo).toLowerCase() !== ctx.origin_nwo) continue;
    const slot = ctx.slots[r.slug] || {};
    if (slot.disabled) throw new ConfigError("candidate " + r.slug + " is disabled by the overlay");
    out.push({ slug: r.slug, family: r.family, base_equal: slot.base_equal !== false, dispatch_sha256: r.dispatch.sha256 });
  }
  return out;
}

function effective(rows, branch, head, slug) {
  let last = null;
  for (const o of rows) {
    if (!o || o.kind !== "avail" || o.branch !== branch || o.head !== head || o.model !== slug) continue;
    last = o;
  }
  if (!last) return null;
  const why = String(last.reason || "").trim().toLowerCase();
  if (last.status === "unavailable" && (why === "record-failed" || why === "certify-refused")) return null;
  return last;
}

function attemptsOf(rows, ctx, slug, run, digest) {
  return rows.filter((o) => o && o.kind === "attempt" && o.branch === ctx.branch && o.head === ctx.head && o.model === slug &&
    o.run === run && (digest === undefined || o.dispatch === digest));
}

function outcome(slug, run, rows, ctx, reg) {
  let digest;
  try { digest = dispatch(ctx, slug, reg).sha256; } catch { digest = null; }
  const atts = digest === null ? [] : attemptsOf(rows, ctx, slug, run, digest);
  const list = atts.map((o) => ({ attempt: o.attempt === undefined ? null : o.attempt, responding_model: o.responding_model || "", status: o.status, reason: o.reason || "" }));
  const avail = effective(rows, ctx.branch, ctx.head, slug);
  let invalid = list.length === 0 || !avail || avail.status !== "unavailable";
  let transient = false, lasting = list.length > 0;
  for (const a of list) {
    if (a.status === "ok" || a.status === "skipped") invalid = true;
    else if (a.status === "timeout" || a.status === "stopped") { transient = true; lasting = false; }
    else if (a.status === "error") {
      const c = reasonClass(a.reason);
      if (c === "invalid") invalid = true;
      else if (c === "transient") { transient = true; lasting = false; }
    } else invalid = true;
  }
  const cls = invalid ? "invalid" : transient ? "transient" : lasting ? "lasting" : "invalid";
  return { class: cls, attempts: list };
}

const SCOPE_RE = /^(single off|single base=([0-9a-f]{40})|pair (blast|trust) base=([0-9a-f]{40}) [^\n]+|pair refused base=([0-9a-f]{40}|none) [^\n]+)$/;
function parseScope(line) {
  const m = SCOPE_RE.exec(String(line));
  if (!m) return { kind: "invalid" };
  if (line === "single off") return { kind: "off" };
  if (m[2]) return { kind: "single", base: m[2] };
  if (m[3]) return { kind: m[3], base: m[4] };
  return { kind: "refused", base: m[5] };
}

const memberOf = (m) => (isObj(m) ? { slug: m.slug, responding_model: m.responding_model, family: m.family } : null);
const bad = (why, extra) => Object.assign({ state: "incomplete", why, first: null, second: null, reason: "" }, extra || {});

function pairState(rows, ctx, scopeLine, reg) {
  const scope = parseScope(scopeLine);
  if (scope.kind === "invalid") return bad("scope-line-invalid");
  if (scope.kind === "off" || scope.kind === "single") return { state: "missing", why: "not-required", first: null, second: null, reason: "" };
  const pairs = rows.filter((o) => o && o.kind === "pair" && o.branch === ctx.branch && o.head === ctx.head);
  const row = pairs[pairs.length - 1];
  if (!row) {
    if (rows.some((o) => o && o.kind === "pair" && o.head === ctx.head)) return bad("pair-row-other-branch");
    return { state: "missing", why: "no-pair-row", first: null, second: null, reason: "" };
  }
  if (row.result === "incomplete") return bad(String(row.reason || "incomplete"), { reason: String(row.reason || "") });
  if (row.result !== "met" && row.result !== "degraded") return bad("result-invalid");
  if (scope.base === "none") return bad("no-base");
  if (row.result === "degraded" && scope.kind === "refused") return bad("degrade-on-refused");
  if (row.base !== scope.base) return bad("base-changed");
  if (canon((Array.isArray(row.authors) ? row.authors : []).slice().sort()) !== canon(ctx.authors.slice().sort())) return bad("authors-changed");
  if (row.slot_sha256 !== ctx.slot_sha256) return bad("slot-changed");

  const checkMember = (m, needDigest) => {
    if (!isObj(m) || typeof m.slug !== "string") return "member-missing";
    if (!ctx.base_all.includes(m.slug)) return "member-not-base";
    const atts = rows.filter((o) => o && o.kind === "attempt" && o.branch === ctx.branch && o.head === ctx.head && o.model === m.slug &&
      o.run === row.run && o.status === "ok");
    if (atts.length === 0) return "no-attempt";
    const hit = atts.find((o) => o.responding_model === m.responding_model);
    if (!hit) return "responding-model-mismatch";
    const fam = familyOf(m.responding_model);
    if (!fam || fam !== m.family) return "family-mismatch";
    if (ctx.authors.includes(fam)) return "author-family";
    if (needDigest) {
      let want;
      try { want = dispatch(ctx, m.slug, reg).sha256; } catch { return "config-error"; }
      if (!atts.some((o) => o.responding_model === m.responding_model && o.dispatch === want)) return "second-record-missing";
    }
    const av = effective(rows, ctx.branch, ctx.head, m.slug);
    if (!av || av.status !== "ok") return "avail-not-ok";
    return "";
  };
  const done = (state, first, second, reason) => ({ state, why: "", first: memberOf(first), second: memberOf(second), reason: reason || "" });

  if (row.result === "met") {
    const f = row.first, s = row.second;
    let why = checkMember(f, false);
    if (why) return bad("first-" + why);
    if (!isObj(s) || typeof s.slug !== "string") return bad("second-member-missing");
    if (s.slug === f.slug) return bad("same-slug");
    if (s.family === f.family) return bad("same-family");
    why = checkMember(s, true);
    if (why) return bad("second-" + why);
    let cands;
    try { cands = candidates(ctx, [{ slug: f.slug, responding_model: f.responding_model }]); } catch { return bad("config-error"); }
    if (!cands.some((c) => c.slug === s.slug)) return bad("second-not-candidate");
    return done("met", f, s, row.reason);
  }

  const reason = row.reason;
  const tried = reason === "floor-only" ? [] : [{ slug: row.first && row.first.slug, responding_model: row.first && row.first.responding_model }];
  if (reason === "one-family" || reason === "members-failed") {
    const why = checkMember(row.first, false);
    if (why) return bad("first-" + why);
  } else if (reason === "floor-only") {
    if (!isObj(row.floor) || typeof row.floor.slug !== "string") return bad("floor-missing");
    if (row.first) return bad("floor-only-has-first");
    if (row.floor.slug !== "claude") return bad("floor-slug-invalid");
    const fa = effective(rows, ctx.branch, ctx.head, "claude-floor");
    if (!fa || fa.status !== "ok") return bad("floor-avail-not-ok");
  } else return bad("reason-invalid");
  let want;
  try { want = candidates(ctx, reason === "floor-only" ? [] : tried); } catch { return bad("config-error"); }
  const got = Array.isArray(row.candidates) ? row.candidates : [];
  if (canon(got.map((c) => c && c.slug)) !== canon(want.map((c) => c.slug))) return bad("candidates-mismatch");
  if (reason === "one-family" && want.length !== 0) return bad("candidates-mismatch");
  if (reason === "members-failed" && want.length === 0) return bad("candidates-mismatch");
  for (let i = 0; i < want.length; i++) {
    const o = outcome(want[i].slug, row.run, rows, ctx, reg);
    if (got[i].outcome !== o.class) return bad("outcome-mismatch");
    if (o.class !== "lasting") return bad("candidate-not-lasting");
    if (got[i].dispatch_sha256 !== want[i].dispatch_sha256) return bad("candidates-mismatch");
  }
  if (ctx.single_family_error) return bad("single-family-config-error");
  if (ctx.single_family && !rows.some((o) => o && o.kind === "judge-go" && o.status === "ok" && typeof o.source === "string" && o.source !== "" && !o.source.includes("/delta-noop-") && o.branch === ctx.branch && o.head === ctx.head)) {
    return bad("single-family-degrade");
  }
  return done("degraded", row.first, null, reason);
}

function declaredSingleFamily(script) {
  const out = execFileSync("bash", [script || path.join(__dirname, "single-family.sh")], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
  const m = /^mode=(\w+) family=(\w+)/.exec(out);
  if (!m) throw new Error("single-family.sh emitted no mode line");
  return m[1] === "declared" ? m[2] : null;
}

const lineOf = (f) => {
  const n = typeof f.line === "number" ? f.line : /^\d+$/.test(String(f.line == null ? "" : f.line)) ? Number(f.line) : NaN;
  return Number.isInteger(n) && n > 0 ? n : null;
};
const located = (f) => normalizeFileAnchor(f.file) !== "" && lineOf(f) !== null;
function agree(a, b) {
  if (!a || !b || a.slug === b.slug || a.dropped === true || b.dropped === true) return false;
  if (!located(a) || !located(b)) return false;
  if (normalizeFileAnchor(a.file) !== normalizeFileAnchor(b.file)) return false;
  return Math.abs(lineOf(a) - lineOf(b)) <= 5;
}

const globRe = (g) => new RegExp("^" + g.replace(/[.+^${}()|[\]\\]/g, "\\$&").replace(/\*\*\//g, "\u0001").replace(/\*\*/g, "\u0002")
  .replace(/\*/g, "[^/]*").replace(/\?/g, "[^/]").replace(/\u0001/g, "(?:.*/)?").replace(/\u0002/g, ".*") + "$");
function classOf(finding, catalog) {
  const file = normalizeFileAnchor(finding.file);
  if (!file || typeof finding.text !== "string") return null;
  for (const c of (catalog && catalog.classes) || []) {
    if (!c.match || !(c.globs || []).some((g) => globRe(g).test(file))) continue;
    try { if (new RegExp(c.match, "i").test(finding.text)) return c.id; } catch { }
  }
  return null;
}
const claimKey = (f) => normalizeFileAnchor(f.file) + "\u001f" + normalizeClaim(f.text);

function escapeClasses(rows, catalog) {
  const live = filterRows(rows.filter(Boolean));
  const findings = new Map();
  const key = (branch, head, id, art, persp) => [branch || "", head, id, art || "diff", persp || "off"].join("\u0001");
  for (const o of live) {
    if (o.kind === "finding") findings.set(key(o.branch, o.head, o.finding_id, o.artifact, o.perspective), { row: o, set: {} });
  }
  const amends = live.filter((o) => o.kind === "amend" && isObj(o.set));
  for (const o of amends) {
    if (o.branch) continue;
    for (const [k, v] of findings) {
      const [, head, id, art, persp] = k.split("\u0001");
      if (head === o.target_head && id === o.finding_id && art === (o.artifact || "diff") && persp === (o.perspective || "off")) Object.assign(v.set, o.set);
    }
  }
  for (const o of amends) {
    if (!o.branch) continue;
    const hit = findings.get(key(o.branch, o.target_head, o.finding_id, o.artifact, o.perspective)) ||
      findings.get(key("", o.target_head, o.finding_id, o.artifact, o.perspective));
    if (hit) Object.assign(hit.set, o.set);
  }
  const classes = new Set(), claims = new Set();
  for (const { row, set } of findings.values()) {
    const fu = set.fu_class !== undefined ? set.fu_class : row.fu_class;
    if (fu !== "escape") continue;
    const text = set.text !== undefined ? set.text : row.text;
    const f = { file: set.file !== undefined ? set.file : row.file, text };
    const id = set.class && set.class !== "unattributed" ? set.class : classOf(f, catalog);
    if (id) classes.add(id);
    if (typeof text === "string" && text !== "") claims.add(claimKey(f));
  }
  return { classes: [...classes].sort(), claims: [...claims].sort() };
}

function escapeBasis(finding, escape, catalog) {
  const id = classOf(finding, catalog);
  if (id && escape.classes.includes(id)) return "class:" + id;
  if (typeof finding.text === "string" && finding.text !== "" && escape.claims.includes(claimKey(finding))) return "claim";
  return null;
}
const escapeClass = (finding, escape, catalog) => escapeBasis(finding, escape, catalog) !== null;

function split(findings, accepted, escape, catalog) {
  const mine = [], passthrough = [];
  for (const f of findings) (accepted.includes(f.slug) ? mine : passthrough).push(f);
  const out = { agreed: [], singletons: [], advisory: [], retained: [], other: [], passthrough };
  const blocking = (f) => f.severity === "crit" || f.severity === "imp" || f.basis !== null;
  const enriched = mine.map((f) => Object.assign({}, f, { basis: escapeBasis(f, escape, catalog) }));
  for (const f of enriched) {
    if (f.severity === "sug" && f.basis !== null) out.retained.push(f);
  }
  const agreedIds = new Set();
  for (const a of enriched) {
    for (const b of enriched) {
      if (a === b || !agree(a, b)) continue;
      if (blocking(a) || blocking(b)) {
        if (blocking(a)) agreedIds.add(a);
        if (blocking(b)) agreedIds.add(b);
      }
    }
  }
  for (const f of enriched) {
    if (blocking(f)) {
      if (agreedIds.has(f)) out.agreed.push(f);
      else if (f.dispositioned === true) out.other.push(f);
      else out.singletons.push(f);
    } else if (f.severity === "sug") out.advisory.push(f);
    else out.other.push(f);
  }
  return out;
}

const ws = (s) => String(s == null ? "" : s).replace(/\s+/g, " ").trim();
function quoteOk(headText, finding, refutation) {
  const fl = lineOf(finding || {});
  if (!finding || normalizeFileAnchor(finding.file) === "" || fl === null) return { ok: false, why: "no-location" };
  const r = refutation || {};
  const rl = lineOf(r);
  if (normalizeFileAnchor(r.file) !== normalizeFileAnchor(finding.file)) return { ok: false, why: "other-file" };
  if (rl === null || Math.abs(rl - fl) > 40) return { ok: false, why: "too-far-from-finding" };
  if (typeof headText !== "string") return { ok: false, why: "file-missing" };
  const quote = ws(r.quote);
  if (quote.length < 12) return { ok: false, why: "quote-short" };
  const lines = headText.split("\n");
  const window = ws(lines.slice(Math.max(0, rl - 1 - 3), rl + 3).join("\n"));
  if (!window.includes(quote)) return { ok: false, why: "quote-not-near" };
  return { ok: true, why: "" };
}

const STOP = new Set(["the", "and", "for", "that", "this", "with", "not", "are", "from", "but", "has", "have", "was", "will", "can",
  "its", "line", "code", "file", "function", "because", "since", "which", "when", "then", "than", "there", "here", "what", "does",
  "doesn", "also", "only", "into", "over", "such", "some", "any", "all", "one", "out", "use", "used", "uses", "would", "should",
  "could", "may", "might", "being", "been", "were", "your", "you", "they", "them", "their", "claim", "finding", "wrong", "incorrect"]);
function reasonOk(finding, refutation) {
  const r = refutation || {};
  const quote = ws(r.quote), reason = ws(r.reason);
  const stripped = ws(quote === "" ? reason : reason.split(quote).join(" "));
  if (reason === "") return { ok: false, why: "reason-empty" };
  if (stripped.length < 20) return { ok: false, why: "reason-short" };
  const text = ws(finding && finding.text);
  if (text.toLowerCase().includes(reason.toLowerCase()) || text.toLowerCase().includes(stripped.toLowerCase())) return { ok: false, why: "reason-in-finding" };
  const tokens = (s) => (s.match(/[A-Za-z0-9_\-./]{3,}/g) || []).map((t) => t.toLowerCase()).filter((t) => !STOP.has(t));
  const have = new Set(tokens(text));
  const names = tokens(stripped).some((t) => have.has(t));
  const lineNo = lineOf(finding || {});
  const line = lineNo !== null && new RegExp("(^|[^0-9])" + lineNo + "([^0-9]|$)").test(stripped);
  if (!names && !line) return { ok: false, why: "reason-generic" };
  return { ok: true, why: "" };
}

function parseVerdicts(text, ids) {
  const known = new Set(ids), seen = new Set(), out = {};
  const unquote = (q) => q.replace(/^(["'`])(.*)\1$/s, "$2");
  for (const line of String(text == null ? "" : text).split(/\r?\n/)) {
    const t = line.trim();
    let id = null, v = null, m;
    if ((m = /^CONFIRM\s+(\S+)\s*$/.exec(t))) { id = m[1]; v = { verdict: "confirm" }; }
    else if ((m = /^REFUTE\s+(\S+)\s+(\S+?):(\d+)\s+(.+)$/.exec(t))) {
      const rest = m[4], wrapped = /^["'`]/.test(rest);
      let quote = null, reason = null, s;
      for (let i = wrapped ? 1 : rest.length; i < rest.length && quote === null; i++) {
        if (rest[i] === rest[0] && (s = /^\s+—\s+(.+)$/.exec(rest.slice(i + 1)))) { quote = rest.slice(1, i); reason = s[1]; }
      }
      if (quote === null && (s = /^(.+?)\s+—\s+(.+)$/.exec(rest))) { quote = unquote(s[1].trim()); reason = s[2]; }
      if (quote !== null) {
        id = m[1];
        v = { verdict: "refute", file: m[2], line: Number(m[3]), quote: quote.trim(), reason: reason.trim() };
      }
    }
    if (id === null || !known.has(id)) continue;
    if (seen.has(id)) { delete out[id]; continue; }
    seen.add(id);
    out[id] = v;
  }
  return out;
}

function readJson(file) { return JSON.parse(fs.readFileSync(file, "utf8")); }
function readLedger(file, strict = false) {
  try {
    const lines = fs.readFileSync(file, "utf8").split("\n").filter(Boolean);
    if (strict) {
      const rows = lines.map(JSON.parse);
      if (!rows.every(isObj)) throw new ConfigError("invalid ledger row");
      return rows;
    }
    return lines.map((l) => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean);
  } catch (e) {
    if (e.code === "ENOENT") return [];
    throw e;
  }
}
function defaultAnchor() {
  const env = process.env.HIMMEL_REPO;
  if (env) {
    if (!path.isAbsolute(env) || !fs.existsSync(path.join(env, "scripts", "lib", "pair-scope.sh"))) throw new ConfigError("HIMMEL_REPO is not a usable anchor");
    return env;
  }
  return path.resolve(__dirname, "..", "..");
}
function ledgerPath(ctx) {
  if (process.env.CR_LEDGER) return process.env.CR_LEDGER;
  const common = gitOut(["-C", ctx.root, "rev-parse", "--path-format=absolute", "--git-common-dir"]).trim();
  return path.join(common, "cr-critic-scores.jsonl");
}
class UsageError extends Error {}
function opts(argv, allowed) {
  const o = {};
  for (let i = 0; i < argv.length; i += 2) {
    const k = argv[i];
    if (!k.startsWith("--") || !allowed.includes(k.slice(2)) || i + 1 >= argv.length) throw new UsageError("bad option " + k);
    o[k.slice(2)] = argv[i + 1];
  }
  return o;
}
const need = (o, ...names) => { for (const n of names) if (o[n] === undefined) throw new UsageError("missing --" + n); };
const parseAccepted = (s) => (s ? s.split(",").filter(Boolean).map((p) => { const i = p.indexOf("="); if (i < 1) throw new UsageError("bad --accepted"); return { slug: p.slice(0, i), responding_model: p.slice(i + 1) }; }) : []);

function main(argv) {
  const [verb, ...rest] = argv;
  const print = (v) => process.stdout.write(JSON.stringify(v) + "\n");
  switch (verb) {
    case "context": {
      const o = opts(rest, ["root", "branch", "head", "slot-json", "families", "origin", "anchor"]);
      need(o, "root", "branch", "head", "slot-json", "families", "origin");
      const anchor = o.anchor || defaultAnchor();
      print(context({ root: o.root, branch: o.branch, head: o.head, slotJson: readJson(o["slot-json"]), baseRegistry: baseRegistry(anchor),
        families: o.families.split(",").filter(Boolean), originUrl: o.origin, anchor }));
      return 0;
    }
    case "dispatch": {
      const o = opts(rest, ["context", "slot", "slug"]);
      need(o, "context");
      const slug = o.slot !== undefined ? o.slot : o.slug;
      if (slug === undefined) throw new UsageError("missing --slot");
      print(dispatch(readJson(o.context), slug));
      return 0;
    }
    case "candidates": {
      const o = opts(rest, ["context", "accepted"]);
      need(o, "context");
      print({ candidates: candidates(readJson(o.context), parseAccepted(o.accepted)) });
      return 0;
    }
    case "state": {
      const o = opts(rest, ["context", "scope", "carry", "carry-scope", "carry-judged"]);
      need(o, "context", "scope");
      const ctx = readJson(o.context);
      try { ctx.single_family = declaredSingleFamily(); } catch { ctx.single_family_error = true; }
      const rows = readLedger(ledgerPath(ctx), true);
      const atTip = rows.filter((r) => String(r.head || "").length >= 7 && ctx.head.startsWith(r.head));
      const carriedRow = (r) => r.kind === "avail" && /trivial-descendant of reviewed head [0-9a-f]{7,40}/.test(String(r.detail || ""));
      const sinceCarry = atTip.slice(atTip.map(carriedRow).lastIndexOf(true) + 1);
      const ownRound = sinceCarry.some((r) => r.kind === "finding" || (r.kind === "avail" && !carriedRow(r)));
      const carry = o.carry && !atTip.some((r) => r.kind === "pair" && r.branch === ctx.branch) &&
        (o["carry-judged"] === "1" || !ownRound);
      if (carry) need(o, "carry-scope");
      print(carry ? pairState(rows, { ...ctx, head: o.carry }, o["carry-scope"]) : pairState(rows, ctx, o.scope));
      return 0;
    }
    case "split": {
      const o = opts(rest, ["findings", "accepted", "ledger", "catalog"]);
      need(o, "findings", "accepted", "ledger", "catalog");
      const catalog = readJson(o.catalog);
      print(split(readJson(o.findings), o.accepted.split(",").filter(Boolean), escapeClasses(readLedger(o.ledger), catalog), catalog));
      return 0;
    }
    case "quote-check": {
      const o = opts(rest, ["root", "head", "finding", "refutation"]);
      need(o, "root", "head", "finding", "refutation");
      const finding = JSON.parse(o.finding), refutation = JSON.parse(o.refutation);
      let text = null;
      try {
        text = gitOut(["-C", o.root, "show", o.head + ":" + normalizeFileAnchor(refutation.file)]);
      } catch { text = null; }
      const q = quoteOk(text, finding, refutation), r = reasonOk(finding, refutation);
      print({ ok: q.ok && r.ok, why: q.ok ? r.why : q.why, quote: q, reason: r });
      return 0;
    }
    case "verdicts": {
      const o = opts(rest, ["ids"]);
      need(o, "ids");
      print({ verdicts: parseVerdicts(fs.readFileSync(0, "utf8"), o.ids.split(",").filter(Boolean)) });
      return 0;
    }
    default:
      throw new UsageError("verb must be context|dispatch|candidates|state|split|quote-check|verdicts");
  }
}

module.exports = { declaredSingleFamily, ConfigError, context, roles, dispatch, candidates, outcome, effective, pairState, agree, escapeClasses,
  escapeClass, escapeBasis, split, quoteOk, reasonOk, parseVerdicts, baseRegistry, reasonClass, parseScope };

if (require.main === module) {
  try {
    process.exitCode = main(process.argv.slice(2));
  } catch (e) {
    if (e instanceof UsageError) { process.stderr.write("critic-pair: " + e.message + "\n"); process.exit(2); }
    process.stderr.write("critic-pair: " + (e && e.message ? e.message : String(e)) + "\n");
    process.exit(1);
  }
}
