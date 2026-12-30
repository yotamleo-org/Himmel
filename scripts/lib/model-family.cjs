"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { execFileSync } = require("node:child_process");
const { verifyLineage } = require("../cr/ledger-amend-auth.js");

const aliases = new Map([
  ["claude", "anthropic"], ["claude-floor", "anthropic"], ["codex", "openai"],
  ["gemini", "google"], ["gemini-api", "google"], ["grok", "xai"], ["coderabbit", null],
]);
const vendors = new Map([["anthropic", "anthropic"], ["openai", "openai"], ["google", "google"], ["x-ai", "xai"]]);
const tokens = [
  ["anthropic", "claude|opus|sonnet|haiku|fable"], ["openai", "gpt|codex|o1|o3|o4"],
  ["google", "gemini|gemma"], ["xai", "grok|composer"], ["deepseek", "deepseek"],
  ["alibaba", "qwen"], ["zhipu", "glm"], ["moonshot", "kimi"], ["meta", "llama"], ["mistral", "mistral"],
].map(([family, names]) => [family, new RegExp("(?:^|[-_./:])(?:" + names + ")(?=$|[-.:0-9])")]);

function familyOf(name) {
  const id = typeof name === "string" ? name.trim().toLowerCase().replace(/\[[^\[\]]*\]$/, "").trim() : "";
  if (aliases.has(id)) return aliases.get(id);
  const slash = id.indexOf("/");
  const vendor = slash >= 0 ? vendors.get(id.slice(0, slash)) : undefined;
  if (vendor) return vendor;
  const matches = tokens.filter(([, token]) => token.test(id));
  return matches.length === 1 ? matches[0][0] : null;
}

function isLineage(row, branch) {
  return row?.kind === "lineage" && row.branch === branch;
}

function activeLineage(rows, branch) {
  const signedRows = new Set();
  const events = [];
  for (const row of rows) {
    if (!isLineage(row, branch)) continue;
    const verified = verifyLineage(row);
    if (verified) {
      if (signedRows.has(row.lineage_mac)) continue;
      signedRows.add(row.lineage_mac);
    }
    events.push({ row, verified });
  }
  const retired = new Set();
  const active = [];
  for (const { row, verified } of events.reverse()) {
    const key = JSON.stringify([row.source, row.model]);
    if (retired.has(key)) continue;
    if (verified && row.kind_of === "void") retired.add(key);
    else active.push({ row, verified });
  }
  return active.reverse();
}

function latestBySource(active) {
  const state = new Map();
  for (const { row, verified } of active) {
    if (verified) state.set(row.source, row);
  }
  return state;
}

function sourceState(rows, branch) {
  return Object.fromEntries([...latestBySource(activeLineage(rows, branch))]
    .map(([source, { family, model, actor, kind_of }]) => [source, { family, model, actor, kind_of }]));
}

function authors(rows, branch, recordFile) {
  const active = activeLineage(rows, branch);
  const verified = active.filter(entry => entry.verified).map(entry => entry.row);
  const families = new Set(verified.filter(row => row.kind_of === "model" && row.family !== "unknown")
    .map(row => row.family));
  if (recordFile) {
    try {
      const family = familyOf(fs.readFileSync(recordFile, "utf8"));
      if (family) families.add(family);
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
    }
  }
  const unknown = [...latestBySource(active)].filter(([, row]) => row.kind_of === "model" && row.family === "unknown")
    .map(([source]) => source).sort();
  const unverified = active.some(entry => !entry.verified);
  return {
    families: [...families].sort(), unknown, unverified,
    ready: verified.length > 0 && unknown.length === 0 && !unverified,
  };
}

function git(args) {
  return execFileSync("git", args, { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
}

function mode({ key, defaultBranch, tip, branch, rows }) {
  if (key === undefined) return { mode: "legacy", reason: "" };
  const cut = new Date(key + "T00:00:00Z");
  if (!/^\d{4}-\d{2}-\d{2}$/.test(key) || !Number.isFinite(cut.getTime()) || cut.toISOString().slice(0, 10) !== key)
    return { mode: "uncomputable", reason: "cutover-key-invalid" };
  if (rows.some(row => isLineage(row, branch))) return { mode: "family", reason: "" };
  try {
    if (!defaultBranch || !tip) throw new Error("Missing Git ref");
    const base = git(["merge-base", "--", tip, "refs/remotes/origin/" + defaultBranch]);
    const seconds = Number(git(["show", "-s", "--format=%ct", base, "--"]));
    if (!base || !Number.isFinite(seconds)) throw new Error("Invalid merge-base date");
    return { mode: seconds * 1000 >= cut.getTime() ? "family" : "legacy", reason: "" };
  } catch {
    return { mode: "uncomputable", reason: "cut-date-unknown" };
  }
}

function floorEligible(families) {
  return families.length === 1 && families[0] === "anthropic";
}

function accepted(row, families, slot, { head } = {}) {
  if (row?.kind !== "avail" || row.status !== "ok" || !slot.includes(row.model) ||
      (head !== undefined && row.head !== head)) return false;
  const family = familyOf(row.responding_model);
  return family !== null && !families.includes(family);
}

const NOT_A_REVIEW = new Set(["codex-adv", "gemini-floor", "codex-floor", "coderabbit"]);
const NOT_A_LANE = new Set(["claude", "claude-floor", "gemini-floor", "codex-floor", "codex-adv"]);
const OUT_REASONS = new Set(["quota", "quota-5h", "quota-long", "rate-limit"]);
const SKIP_ROWS = new Set(["critic-skipped", "tier-excluded", "keep-one-skipped", "pair-reserve", "same-family-skipped", "standby-skipped"]);
const CARRIED = /^trivial-descendant of reviewed head [0-9a-f]+ \(carried by clear-cr-marker\)$/;
const slugOf = row => typeof row.model === "string" ? row.model.trim().toLowerCase() : "";
const lower = value => typeof value === "string" ? value.trim().toLowerCase() : "";

function lanesOut(avail, emptyPanel = false) {
  const lanes = new Map();
  for (const row of avail) {
    const model = slugOf(row);
    const status = lower(row.status);
    if (!model || NOT_A_LANE.has(model)) continue;
    if (model === "coderabbit" && status === "ok") lanes.delete(model);
    else lanes.set(model, { status, reason: lower(row.reason) });
  }
  const out = [];
  const bad = [];
  for (const [model, { status, reason }] of lanes) {
    if (status === "unavailable" && (OUT_REASONS.has(reason) || (model === "coderabbit" && reason === "vacuous")))
      out.push(model + "(reason=" + reason + ")");
    else bad.push(model + "(status=" + (status || "?") + ",reason=" + (reason || "none") + ")");
  }
  if (!lanes.size && emptyPanel) out.push("empty-panel");
  return { out, bad };
}

function writerReview({ rows, branch, head = "", recordFile, avail = [], floorRead = false, fallback = false,
  requireCross = true, emptyPanel = false }) {
  const active = activeLineage(rows, branch);
  const own = avail.filter(row => !CARRIED.test(String(row.detail || "")));
  const readings = new Map();
  for (const row of own) {
    const model = slugOf(row);
    if (!model) continue;
    if (row.status === "unavailable" && lower(row.reason) === "record-failed") readings.delete(model);
    else if (row.status === "ok" && !NOT_A_REVIEW.has(model) && (model !== "claude-floor" || floorRead)) {
      const family = familyOf(row.responding_model) ?? familyOf(model);
      if (family) readings.set(model, (readings.get(model) ?? new Set()).add(family));
    }
  }
  const lanes = lanesOut(own, emptyPanel);
  const standIn = fallback && floorRead && readings.has("claude-floor") && lanes.out.length && !lanes.bad.length
    ? lanes.out.join(" ") : "";
  const readers = [...new Set([...readings.values()].flatMap(families => [...families]))].sort();
  const result = { applies: false, writers: [], readers, missing: [], standIn, broken: [], way: "" };
  if (!active.some(({ row, verified }) => !verified || row.kind_of === "model")) return result;
  const writers = new Set();
  const broken = [];
  const name = row => "source=" + row.source + " model=" + row.model;
  for (const { row, verified } of active) {
    if (!verified) broken.push("signature does not verify: " + name(row));
    else if (row.kind_of === "model" && row.family !== "unknown") writers.add(row.family);
  }
  for (const [, row] of latestBySource(active)) {
    if (row.kind_of === "model" && row.family === "unknown") broken.push("writer family unknown: " + name(row));
  }
  if (recordFile) {
    try {
      const text = fs.readFileSync(recordFile, "utf8").replace(/\s/g, "").toLowerCase();
      if (!text) throw new Error("empty writer record " + recordFile);
      writers.add(familyOf(text) ?? text);
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
    }
  }
  const families = [...writers].sort();
  const claudeOnlyInstall = !requireCross && floorEligible(families) && own.every(row => {
    const model = slugOf(row);
    return !model || model === "coderabbit" || familyOf(model) === "anthropic" || SKIP_ROWS.has(lower(row.reason));
  });
  const unread = families.includes("anthropic")
    ? (readers.some(family => family !== "anthropic") ? [] : ["anthropic"])
    : families.filter(writer => !readers.some(family => family !== writer));
  const missing = standIn || claudeOnlyInstall ? [] : unread;
  let way = "";
  if (missing.length && families.includes("anthropic")) {
    way = "run /pr-check on the branch: Codex reads it, and the Claude stand-in runs when the lanes are out";
    if (!fallback && lanes.out.length && !lanes.bad.length) way += "; no stand-in while CR_FLOOR_FALLBACK is not claude-only";
  } else if (missing.length) {
    way = "a Claude session that did not write the branch reviews the diff at this head and records: scripts/cr/ledger-append.sh avail --branch "
      + (/^[\w./-]+$/.test(branch) ? branch : "'" + branch.replaceAll("'", "'\\''") + "'") + " --head " + head + " --model claude --status ok, with its findings";
  }
  return { ...result, applies: true, writers: families, missing, broken: [...new Set(broken)], way };
}

function readLedger(file) {
  try {
    return fs.readFileSync(file, "utf8").split("\n").filter(Boolean).map(line => {
      try { return JSON.parse(line); } catch { return null; }
    });
  } catch (error) {
    if (error.code === "ENOENT") return [];
    throw error;
  }
}

function main([verb, name, tip, flag, defaultBranch, ...rest]) {
  if (verb === "family" && name !== undefined && tip === undefined) {
    const family = familyOf(name);
    if (family === null) return 3;
    console.log(family);
    return 0;
  }
  if (!name || rest.length || (verb === "mode"
    ? (!tip || flag !== "--default" || defaultBranch === undefined)
    : (!["source-state", "authors"].includes(verb) || tip !== undefined))) {
    console.error("Usage: model-family.cjs family <name> | authors <branch> | source-state <branch> | mode <branch> <tip> --default <name>");
    return 2;
  }
  try {
    let common;
    if (!process.env.CR_LEDGER || verb === "authors") {
      try { common = git(["rev-parse", "--path-format=absolute", "--git-common-dir"]); }
      catch (error) { if (!process.env.CR_LEDGER) throw error; }
    }
    const rows = readLedger(process.env.CR_LEDGER || path.join(common, "cr-critic-scores.jsonl"));
    let result;
    if (verb === "mode") {
      result = mode({ key: process.env.CR_IMPL_FAMILY_SINCE, defaultBranch, tip, branch: name, rows });
    } else if (verb === "authors") {
      const recordFile = common && gitCheckBranch(name) ? path.join(common, "cr-impl-family", name) : undefined;
      result = authors(rows, name, recordFile);
    } else {
      result = sourceState(rows, name);
    }
    console.log(JSON.stringify(result));
    return 0;
  } catch (error) {
    console.error("model-family: " + error.message);
    return 1;
  }
}

function gitCheckBranch(branch) {
  try {
    git(["check-ref-format", "refs/heads/" + branch]);
    return true;
  } catch {
    return false;
  }
}

module.exports = { familyOf, sourceState, authors, mode, floorEligible, accepted, lanesOut, writerReview };
if (require.main === module) process.exitCode = main(process.argv.slice(2));
