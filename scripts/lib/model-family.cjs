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

const NOT_A_REVIEW = new Set(["codex-adv", "claude-floor", "gemini-floor", "codex-floor"]);
const OUT_REASONS = new Set(["quota", "quota-5h", "quota-long", "rate-limit"]);

function lanesOut(lanes) {
  const other = lanes.filter(lane => familyOf(lane.model) !== "anthropic");
  const out = other.every(lane => lane.status === "unavailable" &&
    (OUT_REASONS.has(lane.reason) || (lane.model === "coderabbit" && lane.reason === "vacuous")));
  return out ? other.map(lane => lane.model + "(reason=" + lane.reason + ")").sort().join(" ") : "";
}

function writerReview({ rows, branch, recordFile, responders, lanes = [], requireCross = true }) {
  const active = activeLineage(rows, branch);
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
  let fileWriter = "";
  if (recordFile) {
    try {
      const text = fs.readFileSync(recordFile, "utf8").replace(/\s/g, "").toLowerCase();
      if (!text) throw new Error("empty writer record " + recordFile);
      fileWriter = familyOf(text) ?? text;
      writers.add(fileWriter);
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
    }
  }
  const answered = responders.map(r => {
    const model = typeof r.model === "string" ? r.model.trim().toLowerCase() : "";
    return !model || NOT_A_REVIEW.has(model) ? null : familyOf(r.responding_model) ?? familyOf(model);
  }).filter(family => family !== null);
  const families = [...writers].sort();
  const claudeOnlyInstall = !requireCross && !fileWriter && floorEligible(families) && answered.includes("anthropic") &&
    lanes.every(lane => lane.model === "coderabbit" || familyOf(lane.model) === "anthropic");
  const unread = families.includes("anthropic")
    ? (answered.some(family => family !== "anthropic") ? [] : ["anthropic"])
    : families.filter(writer => !answered.some(family => family !== writer));
  return {
    writers: families,
    readers: [...new Set(answered)].sort(),
    missing: claudeOnlyInstall ? [] : unread,
    lanesOut: lanesOut(lanes),
    fileWriter,
    broken: [...new Set(broken)],
  };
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

module.exports = { familyOf, sourceState, authors, mode, floorEligible, accepted, writerReview };
if (require.main === module) process.exitCode = main(process.argv.slice(2));
