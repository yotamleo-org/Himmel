"use strict";
const fs = require("fs");
const os = require("os");
const path = require("path");
const cp = require("child_process");

const e = process.env;
const HERE = e.HERE;
const DAY = 86400000;
const PANEL_CUTOFF = Date.parse("2026-11-03T20:38:00Z");
const REAL = new Set(["agreed", "confirmed", "fixed"]);
const GOOD = new Set(["agreed", "confirmed", "fixed"]);
const CMPS = Object.assign(Object.create(null), { ">=": (a, b) => a >= b, "<=": (a, b) => a <= b, ">": (a, b) => a > b, "<": (a, b) => a < b });
const cmpOk = (c) => typeof c === "string" && !!CMPS[c];
const windowOk = (w) => w === undefined || w === null || (Number.isFinite(w) && w >= 0 && w <= 36500);

const fail = (msg, code) => { console.error("cr-round-metrics.sh: " + msg); process.exit(code === undefined ? 2 : code); };
const rate = (n, d) => (d ? Math.round(n * 1000 / d) / 1000 : null);
const rate0 = (n, d) => (d ? Math.round(n * 1000 / d) / 1000 : 0);
const pick = (sorted, q) => (sorted.length ? sorted[Math.max(0, Math.ceil(q * sorted.length) - 1)] : null);
const iso = (ms) => new Date(ms).toISOString();
const writeOut = (text) => {
  const buf = Buffer.from(text);
  for (let off = 0; off < buf.length;) {
    try { off += fs.writeSync(1, buf, off); } catch (err) { if (err.code !== "EAGAIN") throw err; }
  }
};
const readJson = (file, what) => {
  let txt;
  try { txt = fs.readFileSync(file, "utf8"); } catch (err) { fail("cannot read " + what + " " + file + ": " + (err && err.code)); }
  try { return JSON.parse(txt); } catch (err) { fail(what + " " + file + " is not valid JSON"); }
  return null;
};

const SEV = { critical: "crit", crit: "crit", important: "imp", major: "imp", imp: "imp", minor: "sug", suggestion: "sug", sug: "sug" };
const sevOf = (raw) => {
  const k = String(raw == null ? "" : raw).trim().toLowerCase();
  return SEV[k] || k || "unknown";
};
const isGating = (s) => s === "crit" || s === "imp";
const isCR = (m) => /^coderabbit/.test(m || "");
const locatable = (f) => !!f && !/^\(.*\)$/.test(f);

const sliceComplete = (r) => {
  if (r.dropped === true || r.kind === "measurement") return true;
  if (r.kind !== "slice" && r.kind !== "enabler") return false;
  const k = r.keep;
  return !!(k && typeof k.metric === "string" && k.metric && cmpOk(k.cmp) && Number.isFinite(k.threshold)
    && Number.isFinite(k.window_days) && windowOk(k.window_days) && typeof r.baseline === "string" && r.baseline);
};
const sliceMissing = (r) => {
  if (r.kind !== "slice" && r.kind !== "enabler") return "a kind of slice, enabler or measurement";
  const miss = [];
  const k = r.keep;
  if (!(k && typeof k.metric === "string" && k.metric && cmpOk(k.cmp) && Number.isFinite(k.threshold) && Number.isFinite(k.window_days) && windowOk(k.window_days))) miss.push("a keep line");
  if (!(typeof r.baseline === "string" && r.baseline)) miss.push("a baseline");
  if (revertUnreadable(r)) miss.push("a readable revert line");
  return miss.join(" and ");
};
const revertUnreadable = (r) => {
  const c = r.revert;
  if (r.dropped === true || r.kind === "measurement" || c === undefined || c === null) return false;
  return !(typeof c.metric === "string" && c.metric && cmpOk(c.cmp) && Number.isFinite(c.threshold) && windowOk(c.window_days));
};
const rowRegistered = (r) => sliceComplete(r) && !revertUnreadable(r);

function loadSlices(file, explicit) {
  if (!fs.existsSync(file)) {
    if (explicit) fail("cannot read --slices " + file + ": ENOENT");
    return { tickets: [], slices: [] };
  }
  const sf = readJson(file, "--slices");
  if (!sf || typeof sf !== "object" || Array.isArray(sf)) fail("--slices " + file + " is not an object");
  const project = typeof sf.project === "string" && sf.project ? sf.project : "HIMMEL";
  const keyOf = (v) => (/^[0-9]+$/.test(String(v)) ? project + "-" + v : String(v));
  return {
    tickets: (Array.isArray(sf.tickets) ? sf.tickets : []).map(keyOf),
    slices: (Array.isArray(sf.slices) ? sf.slices : []).map((r) => (r && typeof r === "object" ? Object.assign({}, r, { ticket: keyOf(r.ticket) }) : { ticket: "?" })),
  };
}

if (e.CHECK_SLICES) {
  const sf = loadSlices(e.SLICES_FILE, true);
  const byKey = new Map();
  for (const r of sf.slices) byKey.set(r.ticket, (byKey.get(r.ticket) || []).concat(r));
  const bad = [];
  const judge = (k, rows) => {
    if (rows.length > 1) bad.push(k + ": duplicate slice row");
    for (const r of rows) if (!rowRegistered(r)) bad.push(k + ": its row lacks " + sliceMissing(r));
  };
  if (!sf.tickets.length) bad.push("the slice file lists no tickets");
  if (e.HAS_TITLE) {
    const keys = Array.from(new Set(String(e.PR_TITLE || "").match(/\b[A-Z][A-Z0-9]*-\d+\b/g) || [])).filter((k) => sf.tickets.includes(k));
    for (const k of keys) {
      if (!byKey.has(k)) bad.push(k + ": no row in the slice file");
      else judge(k, byKey.get(k));
    }
  } else {
    for (const t of sf.tickets) if (!byKey.has(t)) bad.push(t + ": no row in the slice file");
    for (const [k, rows] of byKey) judge(k, rows);
  }
  if (bad.length) {
    for (const b of bad) console.error("cr-round-metrics: check-slices: " + b);
    process.exit(1);
  }
  console.log("cr-round-metrics: check-slices ok");
  process.exit(0);
}

const now = e.NOW ? Date.parse(e.NOW) : Date.now();
if (!Number.isFinite(now)) fail("--now is not a valid timestamp");
const since = e.SINCE_ARG ? Date.parse(e.SINCE_ARG) : now - Number(e.DAYS) * DAY;
if (e.SINCE_ARG && !Number.isFinite(since)) fail("--since is not a valid timestamp");
if (!Number.isFinite(since) || Number.isNaN(new Date(since).getTime())) fail("--days is out of range");

let raw = "";
try { raw = fs.readFileSync(e.LEDGER, "utf8"); } catch (err) {
  fail("cannot read ledger " + e.LEDGER + ": " + (err && err.code));
}
const records = [];
let skippedLines = 0;
const lines = raw.split("\n").filter(Boolean);
for (const l of lines) {
  try { const r = JSON.parse(l); if (r && typeof r === "object") records.push(r); else skippedLines++; } catch (_) { skippedLines++; }
}
if (skippedLines > 0) console.error("cr-round-metrics.sh: skipped " + skippedLines + " of " + lines.length + " ledger lines (not JSON objects)");
if (lines.length > 0 && records.length === 0) fail("ledger " + e.LEDGER + " has " + lines.length + " lines and none is a record - refusing to report zero");

const CLASSES = [
  ["nul-delimited", /\bNUL\b|null[- ]delimit|-print0|-z\b|xargs -0|\\0/i],
  ["rm-rf-cleanup", /rm -rf|rm -fr|recursive(ly)? (delete|remov)|cleanup (of|on) |trap .*rm\b/i],
  ["vacuous-test", /vacuous|cannot fail|can.?t fail|always passes|never fails|tautolog|assertion .*(no[- ]?op|pass(es)? (regardless|either))/i],
  ["fail-open", /fail[- ]open|fails open|fail[- ]closed|fails closed|swallow(s|ed)? (the )?(error|failure)|on parse error|unparsable|malformed .* (allow|pass)/i],
  ["timeout", /\btime-?outs?\b|\bhangs?\b|\bhung\b|unbounded (wait|loop|retry)|no (deadline|bound)/i],
  ["quoting-tokenization", /unquoted|quoting|quote[sd]? |word[- ]split|tokeni[sz]|glob(bing)?|\beval\b|shell[- ]inject|splits? on (space|whitespace)|IFS/i],
  ["portability", /bash 3\.2|macos|bsd|\bgnu\b|busybox|portab|crlf/i],
  ["docs-drift", /\bdocs?\b.*(stale|out of date|drift|disagree)|stale (doc|comment|reference)|readme|comment (says|claims)/i],
  ["race-lock", /\brace\b|toctou|concurren|\batomic(ally)?\b|\bflock\b|lock (contention|file race)/i],
];
const keywordClass = (text) => {
  for (const [name, re] of CLASSES) if (re.test(text)) return name;
  return "other";
};

const knownRes = [];
let knownLoaded = false;
try {
  const k = JSON.parse(fs.readFileSync(e.KNOWN, "utf8"));
  knownLoaded = true;
  for (const c of (k.classes || [])) {
    if (!c.learning_match) continue;
    try { knownRes.push(new RegExp(c.learning_match, "i")); } catch (_) { void 0; }
  }
} catch (err) {
  if (e.KNOWN_EXPLICIT) fail("cannot load --known " + e.KNOWN + ": " + (err && err.code || "unparsable"));
}

const SEP = String.fromCharCode(31);
function ownerClasses(rows) {
  if (!rows.length || !knownLoaded) return;
  const input = rows.map((r) => JSON.stringify({ finding_id: r.finding_id, file: r.file, text: r.text })).join("\n") + "\n";
  const res = cp.spawnSync("bash", [path.join(HERE, "..", "handover", "known-findings.sh"), "--classify"], {
    input, encoding: "utf8", maxBuffer: 1 << 30, env: Object.assign({}, process.env, { KNOWN_FINDINGS_FILE: e.KNOWN }),
  });
  if (res.status !== 0) fail("known-findings.sh --classify failed: " + String(res.stderr || res.error || "").trim());
  const out = String(res.stdout).split("\n").filter(Boolean);
  if (out.length !== rows.length) fail("known-findings.sh --classify returned " + out.length + " lines for " + rows.length + " findings");
  out.forEach((l, i) => {
    const c = l.slice(l.lastIndexOf("\t") + 1);
    if (c && c !== "unclassified") { rows[i].cls = c; rows[i].owned = true; }
  });
}
function collectAmends(upTo, from) {
  const at = (r) => Date.parse(r.ts);
  const amends = new Map();
  const amendSource = from === undefined ? records : records.filter((r) => at(r) >= from && at(r) <= upTo).sort((x, y) => at(x) - at(y));
  for (const r of amendSource) {
    if (r.kind !== "amend" || !r.set || typeof r.set !== "object") continue;
    if (at(r) > upTo) continue;
    const k = [r.target_head, r.finding_id, r.artifact || "diff", r.perspective || "off"].join(SEP);
    amends.set(k, Object.assign({}, amends.get(k) || {}, r.set));
  }
  return amends;
}

function addFindingRecord(r, upTo, amends, branches, allRows) {
  if (r.kind !== "finding" || !r.branch) return;
  const k = [r.head, r.finding_id, r.artifact || "diff", r.perspective || "off"].join(SEP);
  const eff = amends.has(k) ? Object.assign({}, r, amends.get(k)) : r;
  const ts = Date.parse(r.ts);
  if (!Number.isFinite(ts) || ts > upTo) return;
  let b = branches.get(r.branch);
  if (!b) { b = { name: r.branch, first: ts, heads: new Set(), maxRound: 0, rows: [] }; branches.set(r.branch, b); }
  if (ts < b.first) b.first = ts;
  b.heads.add(r.head);
  const round = /^[1-9][0-9]*$/.test(String(r.round)) ? Number(r.round) : 0;
  if (round > b.maxRound) b.maxRound = round;
  const sev = sevOf(r.severity);
  const row = {
    ts, round, sev, gating: isGating(sev), model: String(r.model || ""), file: r.file, line: r.line, head: r.head,
    finding_id: r.finding_id, text: String(r.text || ""), cls: "other", owned: false,
    verdict: (typeof eff.verdict === "string" && eff.verdict.trim()) || "none",
  };
  b.rows.push(row);
  allRows.push(row);
}

function addCleanAttemptBranches(upTo, branches) {
  for (const r of records) {
    if (r.kind !== "attempt" || r.status !== "ok" || !r.branch || !r.head) continue;
    const ts = Date.parse(r.ts);
    if (!Number.isFinite(ts) || ts > upTo || ts <= PANEL_CUTOFF) continue;
    let b = branches.get(r.branch);
    if (!b) { b = { name: r.branch, first: ts, heads: new Set(), maxRound: 0, rows: [], clean: true }; branches.set(r.branch, b); }
    if (ts < b.first) b.first = ts;
    if (b.clean) b.heads.add(r.head);
  }
}

function buildRaisedElsewhereBefore(ordered) {
  const classBranchFirst = new Map();
  for (const b of ordered) for (const row of b.rows) {
    let m = classBranchFirst.get(row.cls);
    if (!m) { m = new Map(); classBranchFirst.set(row.cls, m); }
    if (!(m.get(b.name) <= row.ts)) m.set(b.name, row.ts);
  }
  return (cls, branch, ts) => {
    for (const [name, first] of classBranchFirst.get(cls)) if (name !== branch && first < ts) return true;
    return false;
  };
}

function collectAvailAndHeads(upTo) {
  const availOk = new Map();
  for (const r of records) {
    if (r.kind !== "avail" || r.status !== "ok" || !r.branch || !r.model) continue;
    const ts = Date.parse(r.ts);
    if (!Number.isFinite(ts) || ts > upTo) continue;
    if (!availOk.has(r.branch)) availOk.set(r.branch, []);
    availOk.get(r.branch).push({ model: r.model, ts });
  }
  const heads = new Map();
  for (const r of records) {
    if (r.kind !== "attempt" || !r.branch) continue;
    const ts = Date.parse(r.ts);
    if (!Number.isFinite(ts) || ts > upTo) continue;
    const k = r.branch + SEP + r.head;
    let h = heads.get(k);
    if (!h) { h = { first: ts, secs: 0 }; heads.set(k, h); }
    if (ts < h.first) h.first = ts;
    if (Number.isFinite(Number(r.duration_secs)) && r.duration_secs !== null && r.duration_secs !== "") h.secs += Number(r.duration_secs);
  }
  return { availOk, heads };
}

function ledgerView(upTo, from) {
  const amends = collectAmends(upTo, from);
  const allRows = [];
  const branches = new Map();
  for (const r of records) addFindingRecord(r, upTo, amends, branches, allRows);
  addCleanAttemptBranches(upTo, branches);

  ownerClasses(allRows);
  for (const r of allRows) if (!r.owned) r.cls = keywordClass(r.text);

  const ordered = Array.from(branches.values()).sort((a, b) => a.first - b.first);
  for (const b of ordered) {
    b.byRound = new Map();
    for (const r of b.rows) if (r.round > 0) {
      if (!b.byRound.has(r.round)) b.byRound.set(r.round, []);
      b.byRound.get(r.round).push(r);
    }
  }
  const raisedElsewhereBefore = buildRaisedElsewhereBefore(ordered);
  const { availOk, heads } = collectAvailAndHeads(upTo);
  return { ordered, raisedElsewhereBefore, availOk, heads };
}
const whole = ledgerView(now);

const rounds = (b) => b.maxRound || b.heads.size;
const isCrOnly = (rs) => {
  const g = rs.filter((r) => r.gating);
  return g.length > 0 && g.every((r) => isCR(r.model));
};
const crOnlyCount = (b) => {
  let n = 0;
  for (const rs of b.byRound.values()) if (isCrOnly(rs)) n++;
  return n;
};
const orderedObject = (obj, cmp) => {
  const out = {};
  for (const k of Object.keys(obj).sort(cmp)) out[k] = obj[k];
  return out;
};
const SEV_ORDER = ["crit", "imp", "sug"];
const sevCmp = (a, b) => {
  const x = SEV_ORDER.indexOf(a), y = SEV_ORDER.indexOf(b);
  if (x >= 0 || y >= 0) return (x < 0 ? 99 : x) - (y < 0 ? 99 : y) || (a < b ? -1 : 1);
  return a < b ? -1 : a > b ? 1 : 0;
};

function tallyWindowFindings(inWindow, raisedElsewhereBefore) {
  const bySev = Object.create(null), byClass = Object.create(null), byVerdict = Object.create(null);
  const classStats = Object.create(null);
  let total = 0, repeats = 0, knownHit = 0, unowned = 0;
  for (const b of inWindow) {
    for (const row of b.rows) {
      total++;
      bySev[row.sev] = (bySev[row.sev] || 0) + 1;
      byClass[row.cls] = (byClass[row.cls] || 0) + 1;
      byVerdict[row.verdict] = (byVerdict[row.verdict] || 0) + 1;
      if (!row.owned) unowned++;
      const s = classStats[row.cls] || (classStats[row.cls] = { findings: 0, rounds: new Set(), repeats: 0, repeatRounds: new Set() });
      s.findings++;
      if (row.round >= 2) s.rounds.add(b.name + "#" + row.round);
      if (row.cls !== "other" && raisedElsewhereBefore(row.cls, b.name, row.ts)) {
        repeats++; s.repeats++; b.repeats = (b.repeats || 0) + 1;
        if (row.round >= 2) s.repeatRounds.add(b.name + "#" + row.round);
      }
      if (knownRes.some((re) => re.test(row.text))) knownHit++;
    }
  }
  return { bySev, byClass, byVerdict, classStats, total, repeats, knownHit, unowned };
}

function roundAndCriticStats(inWindow) {
  let judged = 0, good = 0, lateCr = 0, crOnlyRounds = 0;
  for (const b of inWindow) for (const [n, rs] of b.byRound) {
    const graded = rs.filter((r) => r.gating && r.verdict !== "none");
    if (graded.length) { judged++; if (graded.every((r) => GOOD.has(r.verdict))) good++; }
    if (n >= 2 && rs.some((r) => r.gating && isCR(r.model))) lateCr++;
    if (isCrOnly(rs)) crOnlyRounds++;
  }
  const crit = Object.create(null);
  for (const b of inWindow) for (const r of b.rows) {
    if (!r.gating) continue;
    const c = crit[r.model] || (crit[r.model] = { gating: 0, graded: 0, disproved: 0 });
    c.gating++;
    if (r.verdict !== "none") c.graded++;
    if (r.verdict === "disproved") c.disproved++;
  }
  const gatingDisproved = {};
  for (const m of Object.keys(crit).sort()) gatingDisproved[m] = Object.assign({}, crit[m], { share: rate(crit[m].disproved, crit[m].graded) });
  return { judged, good, lateCr, crOnlyRounds, gatingDisproved };
}

function classRepeatStats(classStats) {
  const rateByClass = {}, b2ByClass = {};
  const b2Rounds = new Set();
  for (const c of Object.keys(classStats).sort()) {
    if (c === "other") continue;
    const s = classStats[c];
    rateByClass[c] = { findings: s.findings, repeats: s.repeats, rate: rate(s.repeats, s.findings) };
    if (s.repeatRounds.size) { b2ByClass[c] = s.repeatRounds.size; for (const r of s.repeatRounds) b2Rounds.add(r); }
  }
  return { rateByClass, b2ByClass, b2Total: b2Rounds.size };
}

function laterReviewerCatches(inWindow, availOk) {
  const by = Object.create(null);
  const ent = (m) => by[m] || (by[m] = { missed: 0, caught: 0 });
  let catches = 0, real = 0;
  for (const b of inWindow) {
    const av = availOk.get(b.name) || [];
    for (const r of b.rows) {
      if (!REAL.has(r.verdict)) continue;
      real++;
      if (!locatable(r.file)) continue;
      const seen = new Set();
      for (const o of b.rows) if (o.model !== r.model && o.ts < r.ts) seen.add(o.model);
      for (const a of av) if (a.model !== r.model && a.ts < r.ts) seen.add(a.model);
      let missedBySomeone = false;
      for (const m of seen) {
        const x = ent(m);
        if (!b.rows.some((o) => o.model === m && o.ts <= r.ts && o.file === r.file && o.line === r.line)) { x.missed++; missedBySomeone = true; }
      }
      if (missedBySomeone) { ent(r.model).caught++; catches++; }
    }
  }
  const byReviewer = {};
  for (const m of Object.keys(by).sort()) byReviewer[m] = by[m];
  return { total: catches, real_findings: real, by_reviewer: byReviewer };
}

function compute(from, to, view_ = whole) {
  const { ordered, raisedElsewhereBefore, availOk, heads } = view_;
  const inWindow = ordered.filter((b) => b.first >= from && b.first <= to);
  const { bySev, byClass, byVerdict, classStats, total, repeats, knownHit, unowned } = tallyWindowFindings(inWindow, raisedElsewhereBefore);
  const vals = inWindow.map(rounds).sort((x, y) => x - y);
  const capBranches = inWindow.filter((b) => rounds(b) >= 4).map((b) => b.name).sort();
  const top = Object.keys(classStats).filter((c) => c !== "other").map((c) => ({
    class: c, findings: classStats[c].findings, rounds_caused: classStats[c].rounds.size,
    repeats: classStats[c].repeats, score: classStats[c].findings * classStats[c].rounds.size,
  })).sort((x, y) => y.score - x.score || y.findings - x.findings || (x.class < y.class ? -1 : 1));

  const view = (eff) => {
    const v = inWindow.map(eff);
    return { one_round_rate: rate(v.filter((x) => x <= 1).length, v.length), cap_hit_rate: rate(v.filter((x) => x >= 4).length, v.length) };
  };
  const views = { all: view(rounds), no_cr_only: view((b) => Math.max(1, rounds(b) - crOnlyCount(b))) };
  const { judged, good, lateCr, crOnlyRounds, gatingDisproved } = roundAndCriticStats(inWindow);
  const { rateByClass, b2ByClass, b2Total } = classRepeatStats(classStats);
  const laterCatches = laterReviewerCatches(inWindow, availOk);

  const secs = [];
  for (const h of heads.values()) if (h.first > PANEL_CUTOFF && h.first >= from && h.first <= to) secs.push(h.secs);
  secs.sort((x, y) => x - y);

  const report = {
    branches: inWindow.length,
    rounds: { p50: vals.length ? pick(vals, 0.5) : 0, p90: vals.length ? pick(vals, 0.9) : 0, max: vals.length ? vals[vals.length - 1] : 0 },
    cap_hits: { count: capBranches.length, branches: capBranches },
    findings: {
      total, per_round: total && inWindow.length ? Math.round(total * 100 / inWindow.reduce((s, b) => s + rounds(b), 0)) / 100 : 0,
      by_severity: orderedObject(bySev, sevCmp),
      by_class: orderedObject(byClass, (x, y) => byClass[y] - byClass[x] || (x < y ? -1 : 1)),
      by_verdict: byVerdict,
    },
    repeat: {
      vs_earlier_prs: { count: repeats, rate: rate0(repeats, total) },
      known_findings: { matched: knownHit, rate: rate0(knownHit, total) },
    },
    top_classes: top,
    one_round_rate: views.all.one_round_rate,
    cap_hit_rate: views.all.cap_hit_rate,
    round_quality: { rate: rate(good, judged), good, judged },
    views,
    cr_only_rounds: crOnlyRounds,
    late_cr_finding_rounds: lateCr,
    gating_disproved_by_critic: gatingDisproved,
    repeat_rate_by_class: rateByClass,
    b2_by_class: b2ByClass,
    b2_total: b2Total,
    unclassified_share: rate(unowned, total),
    later_reviewer_catches: laterCatches,
    panel_secs_per_head: { heads: secs.length, p50: pick(secs, 0.5), p70: pick(secs, 0.7) },
  };
  return { report, inWindow, vals, capBranches, top, total, bySev, knownHit };
}

function escapesSure(from, to) {
  if (!e.ESCAPES_PRS) return null;
  const prs = readJson(e.ESCAPES_PRS, "--escapes-prs");
  if (!Array.isArray(prs)) fail("--escapes-prs " + e.ESCAPES_PRS + " is not a JSON array");
  const sel = prs.filter((p) => p && p.mergedAt && Date.parse(p.mergedAt) >= from && Date.parse(p.mergedAt) <= to);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "cr-round-metrics."));
  try {
    const file = path.join(dir, "prs.json");
    fs.writeFileSync(file, JSON.stringify(sel));
    const args = ["-I", path.join(HERE, "..", "eval", "escapes.py"), "--prs", file, "--until", iso(to), "--cr-ledger", e.LEDGER];
    if (e.ESCAPES_MIRROR) args.push("--mirror", e.ESCAPES_MIRROR);
    const res = cp.spawnSync("python3", args, { encoding: "utf8", maxBuffer: 1 << 28 });
    if (res.status !== 0) fail("escapes.py refused: " + String(res.stderr || res.error || "").trim());
    let row;
    try { row = JSON.parse(res.stdout); } catch (_) { fail("escapes.py printed no JSON row"); }
    const n = row && row.metrics && row.metrics.escapes;
    if (!Number.isFinite(n)) fail("escapes.py row has no escapes count");
    return n;
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

function bundleLines(from, to) {
  const keep = [];
  for (const l of fs.readFileSync(e.CR_BUNDLE, "utf8").split("\n").filter(Boolean)) {
    let b;
    try { b = JSON.parse(l); } catch (_) { fail("--coderabbit-bundle " + e.CR_BUNDLE + " has a line that is not JSON"); }
    if (from !== undefined) {
      const starts = (b && Array.isArray(b.runs) ? b.runs : []).map((x) => Date.parse(x && x.created_at)).filter(Number.isFinite);
      if (!starts.length) continue;
      const at = Math.min.apply(null, starts);
      if (at < from || at > to) continue;
    }
    keep.push({ line: l, pr: b && b.pr });
  }
  return keep;
}

function crSection(from, to) {
  if (!e.CR_BUNDLE) return null;
  const lines = bundleLines(from, to);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "cr-round-metrics."));
  try {
    return crSectionIn(dir, lines, to);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

function crSectionIn(dir, lines, to) {
  const measure = path.join(HERE, "..", "ci", "cr-first-measure.sh");
  const cutoff = to === undefined ? [] : ["--until", iso(to).replace(/\.\d+Z$/, "Z")];
  const run = (file) => {
    const res = cp.spawnSync("bash", [measure, "--bundle", file, ...cutoff], { encoding: "utf8", maxBuffer: 1 << 28 });
    if (res.status !== 0) fail("cr-first-measure.sh --bundle failed: " + String(res.stderr || res.error || "").trim());
    const h = /^cr-first: heads=(\d+) flagged=(\d+) clean=(\d+) skipped=(\d+) rate_limited=(\d+) absent=(\d+)/m.exec(res.stdout);
    if (!h) fail("cr-first-measure.sh printed no heads line");
    const l = /^cr-first: review_latency_min n=(\d+) median=(\S+) p90=(\S+)(?: p70=(\S+))?/m.exec(res.stdout);
    const num = (s) => (s === undefined || !Number.isFinite(parseFloat(s)) ? null : parseFloat(s));
    return {
      heads: { total: +h[1], flagged: +h[2], clean: +h[3], skipped: +h[4], rate_limited: +h[5], absent: +h[6] },
      latency_min: l ? { n: +l[1], p50: num(l[2]), p70: num(l[4]), p90: num(l[3]) } : { n: 0, p50: null, p70: null, p90: null },
    };
  };
  const wholeFile = path.join(dir, "whole.jsonl");
  fs.writeFileSync(wholeFile, lines.map((x) => x.line + "\n").join(""));
  const whole = run(wholeFile);
  const out = { heads: whole.heads, rate_limited: whole.heads.rate_limited, latency_min: whole.latency_min, reviewed_share_by_tier: null, prs_without_files: 0 };
  if (!e.PR_FILES) return out;

  const regexes = (file, what) => {
    let txt;
    try { txt = fs.readFileSync(file, "utf8"); } catch (err) { fail("cannot read " + what + " " + file + ": " + (err && err.code)); }
    return txt.split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#")).map((l) => new RegExp(l));
  };
  const core = regexes(e.CORE_PATHS, "--core-paths");
  const trust = regexes(e.TRUST_PATHS, "--trust-paths");
  const files = new Map();
  let ftxt;
  try { ftxt = fs.readFileSync(e.PR_FILES, "utf8"); } catch (err) { fail("cannot read --pr-files " + e.PR_FILES + ": " + (err && err.code)); }
  for (const l of ftxt.split("\n")) {
    const i = l.indexOf("\t");
    if (i <= 0) continue;
    const pr = l.slice(0, i).trim();
    if (!files.has(pr)) files.set(pr, []);
    files.get(pr).push(l.slice(i + 1).trim());
  }
  const tiers = { deep: { prs: 0, reviewed: 0 }, standard: { prs: 0, reviewed: 0 }, light: { prs: 0, reviewed: 0 } };
  let without = 0, seq = 0;
  for (const x of lines) {
    const fl = files.get(String(x.pr));
    if (!fl) { without++; continue; }
    const tier = fl.some((f) => core.some((re) => re.test(f))) ? "deep" : fl.some((f) => trust.some((re) => re.test(f))) ? "standard" : "light";
    const one = path.join(dir, "pr-" + (seq++) + ".jsonl");
    fs.writeFileSync(one, x.line + "\n");
    const h = run(one).heads;
    tiers[tier].prs++;
    if (h.flagged + h.clean > 0) tiers[tier].reviewed++;
  }
  const res = {};
  for (const t of Object.keys(tiers)) {
    const share = rate(tiers[t].reviewed, tiers[t].prs);
    res[t] = { prs: tiers[t].prs, reviewed: tiers[t].reviewed, share, unreviewed_share: share === null ? null : Math.round((1 - share) * 1000) / 1000 };
  }
  out.reviewed_share_by_tier = res;
  out.prs_without_files = without;
  return out;
}

const getPath = (obj, dotted) => {
  if (typeof dotted !== "string" || !dotted || !hasPath(obj, dotted)) return null;
  let v = obj;
  for (const k of dotted.split(".")) v = v == null ? v : v[k];
  return typeof v === "number" && Number.isFinite(v) ? v : null;
};

const hasPath = (obj, dotted) => {
  let v = obj;
  for (const k of dotted.split(".")) {
    if (v === null || typeof v !== "object" || !Object.prototype.hasOwnProperty.call(v, k)) return false;
    v = v[k];
  }
  return true;
};

function evalSlices() {
  const sf = loadSlices(e.SLICES_FILE, !!e.SLICES_EXPLICIT);
  if (!sf.slices.length) return [];
  let results = [];
  const resFile = e.RESULTS_FILE;
  if (resFile && fs.existsSync(resFile)) {
    for (const l of fs.readFileSync(resFile, "utf8").split("\n").filter(Boolean)) {
      try { const r = JSON.parse(l); if (r && typeof r === "object") results.push(r); } catch (_) { void 0; }
    }
  } else if (e.RESULTS_EXPLICIT) fail("cannot read --results " + resFile + ": ENOENT");
  else results = null;
  const clause = (c, r) => {
    if (c === undefined || c === null) return null;
    const t = !Number.isFinite(c.threshold) ? null : !c.relative ? c.threshold : Number.isFinite(c.baseline_value) ? c.threshold * c.baseline_value : null;
    return { metric: c.metric, cmp: c.cmp, threshold: Number.isFinite(t) ? t : null, window_days: c.window_days };
  };
  const met = (c, value) => value !== null && Number.isFinite(c.threshold) && cmpOk(c.cmp) && CMPS[c.cmp](value, c.threshold);
  return sf.slices.map((r) => {
    const o = { ticket: r.ticket, task: r.task === undefined ? null : r.task, kind: r.kind, baseline: r.baseline === undefined ? null : r.baseline };
    const merged = Date.parse(r.merged_at);
    if (r.dropped === true) return Object.assign(o, { verdict: "dropped" });
    if (r.kind === "measurement") return Object.assign(o, { verdict: "measurement" });
    const keep = clause(r.keep, r);
    if (!keep || !sliceComplete(r)) return Object.assign(o, { verdict: "open", metric: (keep && keep.metric) || null, value: null });
    o.metric = keep.metric; o.cmp = keep.cmp; o.threshold = keep.threshold;
    if (!Number.isFinite(merged)) return Object.assign(o, { verdict: "open", value: null });
    const sliceReport = (to) => Object.assign({}, compute(merged, to, ledgerView(to, merged)).report, { coderabbit: crSection(merged, to) });
    const revertValueOf = (revert, rep, span) => {
      if (!revert || !windowOk(revert.window_days)) return null;
      const w = revert.window_days;
      if (rep && (w === undefined || w === null || (w > 0 && w === span))) return getPath(rep, revert.metric);
      return getPath(sliceReport(w > 0 ? Math.min(merged + w * DAY, now) : now), revert.metric);
    };
    const isBlind = (revert, v) => {
      const blind = !!revert && !(cmpOk(revert.cmp) && Number.isFinite(revert.threshold) && v !== null);
      if (blind) o.unresolvable = (o.unresolvable ? o.unresolvable + "; " : "") + "revert guard " + (revert.metric || "with no metric") + " cannot be evaluated";
      return blind;
    };
    const revertEnd = (revert) => (revert && windowOk(revert.window_days) && revert.window_days > keep.window_days ? merged + revert.window_days * DAY : merged);
    if (r.kind === "enabler") {
      const counted = keep.metric === "testset_baseline_rows_ok";
      if (!counted) o.unresolvable = "metric " + keep.metric + " is not computed by this script";
      const keepTo = keep.window_days > 0 ? Math.min(merged + keep.window_days * DAY, now) : now;
      const n = !counted || results === null ? null : results.filter((x) => x.status === "ok" && Date.parse(x.scored_at) > merged && Date.parse(x.scored_at) <= keepTo).length;
      const revert = clause(r.revert, r);
      const revertValue = revertValueOf(revert);
      const blind = isBlind(revert, revertValue);
      if (revert && met(revert, revertValue)) return Object.assign(o, { value: n, verdict: "revert" });
      return Object.assign(o, { value: n, verdict: !blind && now >= Math.max(merged + keep.window_days * DAY, revertEnd(revert)) && met(keep, n) ? "keep" : "open" });
    }
    const end = merged + keep.window_days * DAY;
    if (end > 8.64e15) return Object.assign(o, { verdict: "open", value: null, unresolvable: "window end exceeds representable date range" });
    const to = Math.min(end, now);
    const rep = sliceReport(to);
    const value = getPath(rep, keep.metric);
    const revert = clause(r.revert, r);
    const revertValue = revertValueOf(revert, rep, keep.window_days);
    Object.assign(o, { value, window_end: iso(end), escapes_sure: escapesSure(merged, to) });
    if (!hasPath(rep, keep.metric)) o.unresolvable = "metric " + keep.metric + " is not computed by this script";
    const blind = isBlind(revert, revertValue);
    if (revert && met(revert, revertValue)) return Object.assign(o, { verdict: "revert" });
    if (blind || now < Math.max(end, revertEnd(revert)) || value === null || keep.threshold === null) return Object.assign(o, { verdict: "open" });
    return Object.assign(o, { verdict: met(keep, value) ? "keep" : "revert" });
  });
}

const main = compute(since, now);
const rep = main.report;

if (e.PER_BRANCH) {
  const list = main.inWindow.slice().sort((x, y) => (x.name < y.name ? -1 : x.name > y.name ? 1 : 0));
  const out = [];
  for (const b of list) {
    const g = Object.create(null);
    for (const r of b.rows) if (r.gating) g[r.model] = (g[r.model] || 0) + 1;
    out.push(JSON.stringify({ branch: b.name, rounds: rounds(b), findings: b.rows.length, gating_by_critic: orderedObject(g), cr_only_rounds: crOnlyCount(b) }));
  }
  writeOut(out.length ? out.join("\n") + "\n" : "");
  process.exit(0);
}

let groups;
if (e.GROUPS_FILE) {
  const map = new Map();
  let gtxt;
  try { gtxt = fs.readFileSync(e.GROUPS_FILE, "utf8"); } catch (err) { fail("cannot read --groups " + e.GROUPS_FILE + ": " + (err && err.code)); }
  for (const l of gtxt.split("\n")) {
    const i = l.indexOf("\t");
    if (i > 0) map.set(l.slice(0, i).trim(), l.slice(i + 1).trim());
  }
  const acc = Object.create(null);
  for (const b of main.inWindow) {
    const g = map.get(b.name) || "ungrouped";
    const a = acc[g] || (acc[g] = { rs: [], findings: 0, repeats: 0 });
    a.rs.push(rounds(b)); a.findings += b.rows.length; a.repeats += b.repeats || 0;
  }
  groups = Object.create(null);
  for (const g of Object.keys(acc).sort()) {
    const v = acc[g].rs.sort((x, y) => x - y);
    groups[g] = { branches: v.length, p50: pick(v, 0.5), p90: pick(v, 0.9), cap_hits: v.filter((r) => r >= 4).length,
      findings: acc[g].findings, repeat_rate: rate0(acc[g].repeats, acc[g].findings) };
  }
}

let criticSplit;
if (e.SPLIT) {
  const explicit = !!e.LAUNCHES;
  const launches = [];
  try {
    const lt = fs.readFileSync(e.LAUNCHES || (e.HOME_DIR + "/.himmel/state/api-credit/" + "launches.jsonl"), "utf8");
    for (const l of lt.split("\n").filter(Boolean)) { try { const r = JSON.parse(l); if (r && r.kind === "critic") launches.push(r); } catch (_) { void 0; } }
  } catch (err) {
    if (explicit) fail("cannot read --launches " + e.LAUNCHES + ": " + (err && err.code));
  }
  const attempts = records.filter((r) => r.kind === "attempt" && r.model === "claude" && r.branch && Number.isFinite(Date.parse(r.ts)) && Date.parse(r.ts) <= now);
  const okAttempts = attempts.filter((r) => r.status === "ok").sort((x, y) => Date.parse(x.ts) - Date.parse(y.ts));
  const criticBranches = new Set(okAttempts.map((r) => r.branch));
  const sameHead = (x, y) => x === y || (Math.min(x.length, y.length) >= 7 && (x.startsWith(y) || y.startsWith(x)));
  const used = new Set(), cost = new Map(), okCalls = new Map(), matchedCalls = new Map();
  for (const a of okAttempts) {
    okCalls.set(a.branch, (okCalls.get(a.branch) || 0) + 1);
    const at = Date.parse(a.ts);
    let best = -1, bestD = 60001;
    let keyed = -1, keyedD = Infinity;
    launches.forEach((l, i) => {
      if (used.has(i) || !l.branch || !l.head || l.branch !== a.branch || !sameHead(String(a.head), l.head)) return;
      const d = Math.abs(Date.parse(l.ts) - at);
      if (d < keyedD || keyed < 0) { keyed = i; keyedD = d; }
    });
    if (keyed >= 0) best = keyed;
    else launches.forEach((l, i) => { if (l.branch || l.head) return; const d = Math.abs(Date.parse(l.ts) - at); if (!used.has(i) && d < bestD) { best = i; bestD = d; } });
    const c = best >= 0 ? Number(launches[best].cost_usd) : NaN;
    if (best >= 0 && Number.isFinite(c)) { used.add(best); cost.set(a.branch, (cost.get(a.branch) || 0) + c); matchedCalls.set(a.branch, (matchedCalls.get(a.branch) || 0) + 1); }
  }
  const unjoined = launches.filter((l, i) => { const t = Date.parse(l.ts); return !used.has(i) && t >= since && t <= now; }).length;
  const inWin = new Set(main.inWindow.map((b) => b.name));
  const stat = (list, withCost) => {
    const v = list.map(rounds).sort((x, y) => x - y);
    const nf = list.reduce((s, b) => s + b.rows.length, 0);
    const o = { branches: v.length, p50: v.length ? pick(v, 0.5) : 0, p90: v.length ? pick(v, 0.9) : 0, cap_hits: v.filter((r) => r >= 4).length,
      findings: nf, repeat_rate: rate0(list.reduce((s, b) => s + (b.repeats || 0), 0), nf) };
    if (withCost) {
      const joined = list.filter((b) => cost.has(b.name));
      const total = joined.reduce((s, b) => s + cost.get(b.name), 0);
      o.cost_joined = joined.length;
      o.cost_usd_total = joined.length ? Math.round(total * 1e6) / 1e6 : null;
      o.cost_usd_per_pr = joined.length ? Math.round(total / joined.length * 1e6) / 1e6 : null;
      const whole = joined.every((b) => matchedCalls.get(b.name) === okCalls.get(b.name));
      o.cost = joined.length ? (joined.length === list.length && whole ? "joined" : "partly unjoined") : "unjoined";
    }
    return o;
  };
  criticSplit = {
    critic: stat(main.inWindow.filter((b) => criticBranches.has(b.name)), true),
    no_critic: stat(main.inWindow.filter((b) => !criticBranches.has(b.name)), false),
    critic_attempts_ok: okAttempts.filter((a) => inWin.has(a.branch)).length,
    critic_attempts_failed: attempts.filter((r) => r.status !== "ok" && r.status !== "skipped" && inWin.has(r.branch)).length,
    launches_unjoined: unjoined,
  };
}

let splits;
if (e.SPLIT_AT) {
  const cuts = String(e.SPLIT_AT).split(",").map((s) => s.trim()).filter(Boolean).map((s) => {
    const t = Date.parse(s);
    if (!Number.isFinite(t)) fail("--split-at has a value that is not a timestamp: " + s);
    return t;
  }).filter((t) => t > since && t <= now).sort((x, y) => x - y);
  const bounds = [since].concat(cuts);
  splits = bounds.map((from, i) => {
    const to = i + 1 < bounds.length ? bounds[i + 1] - 1 : now;
    const r = compute(from, to).report;
    return {
      from: iso(from), to: iso(to), branches: r.branches, one_round_rate: r.one_round_rate, cap_hit_rate: r.cap_hit_rate,
      round_quality: r.round_quality, views: r.views, cr_only_rounds: r.cr_only_rounds, late_cr_finding_rounds: r.late_cr_finding_rounds,
    };
  });
}

const out = Object.assign({
  window_days: e.SINCE_ARG ? null : Number(e.DAYS),
  ledger_lines_skipped: skippedLines,
  since: iso(since),
}, rep, {
  escapes_sure: escapesSure(since, now),
  coderabbit: crSection(),
  slices: evalSlices(),
});
if (splits) out.splits = splits;
if (groups) out.groups = groups;
if (criticSplit) out.critic_split = criticSplit;
console.log(JSON.stringify(out));
const pct = (v) => (v === null ? "n/a" : Math.round(v * 100) + "%");
const bySev = rep.findings.by_severity;
console.log("cr-round-metrics: last " + (e.SINCE_ARG ? "window" : e.DAYS + "d") + ": " + out.branches + " PRs, rounds p50=" + out.rounds.p50 + " p90=" + out.rounds.p90
  + ", cap hits=" + out.cap_hits.count + ", " + rep.findings.total + " findings (crit " + (bySev.crit || 0) + " imp " + (bySev.imp || 0) + " sug " + (bySev.sug || 0)
  + "), repeat vs earlier PRs " + Math.round(out.repeat.vs_earlier_prs.rate * 100) + "%, known-findings re-raised " + main.knownHit
  + ", top class " + (main.top[0] ? main.top[0].class : "none")
  + ", C1 " + pct(rep.one_round_rate) + " C2 " + pct(rep.cap_hit_rate) + " C3 " + pct(rep.round_quality.rate));
