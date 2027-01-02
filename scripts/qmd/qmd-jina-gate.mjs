#!/usr/bin/env node
// qmd-jina-gate.mjs - refuse a remote qmd model for any index that holds a collection the egress matrix denies for that provider. Usage: node qmd-jina-gate.mjs [--resolve] <index.yml> [<index.sqlite>] | --provider <index.yml>. Exit 0 allowed (also when no role is remote), 3 refused (egress or maintenance), 2 usage/unreadable.
// Every remote role (`openai:` URI off loopback; remote when EITHER the config or QMD_EMBED_MODEL, QMD_RERANK_MODEL, QMD_GENERATE_MODEL names one; base URL config-first via QMD_OPENAI_BASE_URL) x every collection must be allowed by the shared egress-matrix-eval.mjs for <corpus> x <provider> x <purpose> via qmd-collection-corpus.json; an unmapped collection is denied, and a PINNED provider accepts only its pinned model per role.
// A collection is also refused when its path overlaps a PHI root (equal, inside or containing: the graphify fence lists phi-roots and egress-denylist under CLAUDE_GLM_CONFIG_DIR, a `.salus` marker at the path or an ancestor, every salus collection in the sibling index configs), and when it would index a folder below it that carries the name of a salus collection (its `ignore` list leaves the folder out; the public himmel tree is exempt). `--provider` checks nothing: it prints the provider this gate resolves for the base URL (openrouter, local, openai-unconfigured, openai-unparseable, <host>-insecure-<scheme>, <host>-unrecognised) and exits 0, so a caller that sends a key reads the host the same way.
import { execFileSync } from "node:child_process";
import { accessSync, constants, existsSync, lstatSync, readdirSync, readFileSync, realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { salusModelRefusals } from "../lib/salus-model-blocklist.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const evalCli = join(here, "..", "guardrails", "egress-matrix-eval.mjs");
const collectionFilesCli = join(here, "..", "lib", "qmd-collection-files.py");
const PINNED = { openrouter: { embed: "openai:qwen/qwen3-embedding-8b", rerank: "openai:cohere/rerank-4-fast", generate: "openai:google/gemini-2.5-flash-lite" } };
const PURPOSE = { embed: "embedding", rerank: "rerank", generate: "query-expansion" };
const ENV_ROLE = { embed: "QMD_EMBED_MODEL", rerank: "QMD_RERANK_MODEL", generate: "QMD_GENERATE_MODEL" };

const args = process.argv.slice(2);
let rwFallback = false;
if (args[0] === "--rw-fallback") {
  rwFallback = true;
  args.shift();
}
let cfgPath, dbPath;
if (args[0] === "--resolve") {
  [, cfgPath, dbPath] = args;
  for (let d = resolve(process.cwd()), prev = ""; d !== prev; prev = d, d = dirname(d)) {
    const hit = ["index.yaml", "index.yml"].map((n) => join(d, ".qmd", n)).find((f) => existsSync(f));
    if (hit) { cfgPath = hit; dbPath = join(dirname(hit), "index.sqlite"); break; }
  }
} else if (args[0] === "--provider") {
  [, cfgPath] = args;
} else {
  [cfgPath, dbPath] = args;
}
if (!cfgPath) {
  process.stderr.write("qmd-jina-gate: need <index.yml>\n");
  process.exit(2);
}

let text, map;
try {
  text = readFileSync(cfgPath, "utf8").replace(/^﻿/, "");
  map = JSON.parse(readFileSync(join(here, "qmd-collection-corpus.json"), "utf8")).collections;
} catch (e) {
  process.stderr.write(`qmd-jina-gate: cannot read ${e?.path ?? cfgPath}: ${e?.message ?? e}\n`);
  process.exit(2);
}

const unquote = (s) => s.replace(/\s+#.*$/, "").trim().replace(/^(['"])(.*)\1$/, "$2");
function collectionPaths(txt) {
  const out = {};
  let inCols = false, indent0 = 0, cur = "";
  for (const line of txt.split("\n")) {
    if (/^\s*(#.*)?$/.test(line)) continue;
    if (/^\S/.test(line)) { inCols = /^collections:\s*(#.*)?$/.test(line); indent0 = 0; cur = ""; continue; }
    if (!inCols) continue;
    const ind = line.length - line.trimStart().length;
    if (!indent0) indent0 = ind;
    const t = line.trim();
    if (ind === indent0) {
      const m = t.match(/^("[^"]+"|'[^']+'|[^\s:#]+):\s*(#.*)?$/);
      cur = m ? unquote(m[1]) : "";
    } else if (cur && !(cur in out)) {
      const pm = t.match(/^path:\s*(.+)$/);
      if (pm) out[cur] = unquote(pm[1]);
    }
  }
  return out;
}
const expand = (p) => (p === "~" || p.startsWith("~/") ? join(homedir(), p.slice(1)) : p);
const lc = (p) => p.toLowerCase();
const forms = (p) => {
  const abs = resolve(expand(p));
  const out = [lc(abs)];
  try { out.push(lc(realpathSync(abs))); } catch { }
  return out;
};
const SKIP_DIRS = new Set([".git", "node_modules"]);
function hasMarkerBelow(dir, depth = 6) {
  if (depth < 0) return false;
  let ents;
  try { ents = readdirSync(dir, { withFileTypes: true }); } catch (e) { return e?.code !== "ENOENT"; }
  if (ents.some((e) => e.name === ".salus")) return true;
  return ents.some((e) => e.isDirectory() && !SKIP_DIRS.has(e.name) && hasMarkerBelow(join(dir, e.name), depth - 1));
}
const UNINDEXED_DIRS = new Set(["node_modules", ".git", ".cache", "vendor", "dist", "build"]);
function namedFolders(root, names) {
  const found = [];
  const walk = (rel, top) => {
    let ents;
    try { ents = readdirSync(join(root, rel), { withFileTypes: true }); } catch (e) { if (e?.code === "ENOENT") return; throw e; }
    if (top) top.probes.push(`${rel}/new-note.md`, `${rel}/new-folder/new-note.md`);
    for (const e of ents) {
      const sub = rel ? `${rel}/${e.name}` : e.name;
      if (e.isDirectory()) {
        if (e.name.startsWith(".") || UNINDEXED_DIRS.has(e.name)) continue;
        let inside = top;
        if (!inside && names.has(lc(e.name))) found.push(inside = { rel: sub, probes: [] });
        walk(sub, inside);
      } else if (top && e.isFile() && !e.name.startsWith(".")) top.probes.push(sub);
    }
  };
  walk("", null);
  return found;
}
const wouldIndex = (col, paths) =>
  execFileSync("python3", ["-I", collectionFilesCli, "--config", cfgPath, col, "--deleted", ...paths], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }) !== "";
const under = (a, b) => a === b || a.startsWith(b.endsWith(sep) ? b : b + sep);
const overlaps = (a, b) => under(a, b) || under(b, a);

const collections = [];
const models = {};
const unsupported = [];
const modelsUnreadable = [];
let section = "";
let childIndent = 0;
let seenTop = false;
for (const line of text.split(/\r?\n/)) {
  if (/^\s*(#.*)?$/.test(line)) continue;
  const inline = line.match(/^(collections|models):\s*([^#\s].*)$/);
  if (inline && inline[1] === "models" && /^(null|\{\})\s*(#.*)?$/.test(inline[2])) { section = ""; seenTop = true; continue; }
  if (inline) {
    seenTop = true;
    unsupported.push(`"${inline[1]}:" uses a flow/inline value`);
    if (inline[1] === "models") modelsUnreadable.push("inline models value (text withheld)");
    section = "";
    continue;
  }
  const top = line.match(/^([A-Za-z_][\w-]*):\s*(#.*)?$/);
  if (top) { section = top[1]; childIndent = 0; seenTop = true; continue; }
  if (/^\S/.test(line)) {
    seenTop = true;
    if (/^["']\s*(collections|models)\s*["']\s*:/.test(line)) modelsUnreadable.push("quoted top-level key (text withheld)");
    else if (/^(["'])(?:(?!\1).)*\\(?:(?!\1).)*\1\s*:/.test(line)) modelsUnreadable.push("escaped quoted top-level key (text withheld)");
    else if (/^(collections|models):/.test(line)) modelsUnreadable.push("unparsed collections/models key line (text withheld)");
    else if (!/^[A-Za-z_][\w-]*:(\s|$)/.test(line)) modelsUnreadable.push("unrecognised top-level key syntax (text withheld)");
    section = "";
    continue;
  }
  const indent = line.length - line.trimStart().length;
  if (!seenTop) { modelsUnreadable.push("indented line before the first top-level key (text withheld)"); continue; }
  if (section !== "collections" && section !== "models") continue;
  if (!childIndent) childIndent = indent;
  if (indent !== childIndent) continue;
  if (section === "collections") {
    const m = line.trim().match(/^("[^"]+"|'[^']+'|[^\s:#]+):\s*(#.*)?$/);
    if (m) collections.push(unquote(m[1]));
    else unsupported.push("unparsed collections entry (text withheld)");
  } else {
    const m = line.trim().match(/^(["']?)([A-Za-z_]+)\1:\s*(.+)$/);
    if (m) models[m[2]] = unquote(m[3]);
    else modelsUnreadable.push("unparsed models entry (text withheld)");
  }
}

const cfgCollections = collections.slice();
const dbProblems = [];
if (dbPath) {
  let canonical = resolve(dbPath);
  try { canonical = realpathSync(dbPath); } catch { canonical = resolve(dbPath); }
  const markers = [
    process.env.QMD_MAINTENANCE_MARKER || join(process.env.XDG_CACHE_HOME || join(homedir(), ".cache"), "qmd", ".maintenance.lock.marker"),
    join(dirname(resolve(dbPath)), ".maintenance.marker"),
    join(dirname(canonical), ".maintenance.marker"),
  ];
  for (const marker of markers) {
    try {
      lstatSync(marker);
      process.stderr.write(`qmd-jina-gate: maintenance active (${marker}); retry after maintenance completes\n`);
      process.exit(3);
    } catch (err) {
      if (err.code !== "ENOENT") {
        process.stderr.write(`qmd-jina-gate: cannot verify maintenance marker ${marker}\n`);
        process.exit(3);
      }
    }
  }
}
if (dbPath && existsSync(dbPath)) {
  const query = "SELECT DISTINCT collection FROM documents WHERE active = 1;";
  let out;
  try {
    out = execFileSync("sqlite3", ["-init", "/dev/null", "-readonly", dbPath, query], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
  } catch {
    if (rwFallback) {
      try {
        const uriPath = realpathSync(dbPath).replace(/%/g, "%25").replace(/\?/g, "%3F").replace(/#/g, "%23").replace(/\n/g, "%0A");
        out = execFileSync("sqlite3", ["-init", "/dev/null", `file://${uriPath}?mode=rw`, query], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
      } catch {
        out = undefined;
      }
    }
  }
  if (typeof out === "string") {
    for (const c of out.split("\n").map((x) => x.trim()).filter(Boolean)) if (!collections.includes(c)) collections.push(c);
  } else {
    dbProblems.push(`cannot read the active collections of ${dbPath} (sqlite3 missing or unreadable database)`);
  }
}

const baseUrl = models.openai_base_url || process.env.QMD_OPENAI_BASE_URL || "";
const urlHasUserinfo = (() => { try { const u = new URL(baseUrl); return !!(u.username || u.password); } catch { return false; } })();
const shownBase = (() => { try { const u = new URL(baseUrl); return `${u.protocol}//${u.host}`; } catch { return "(unparseable URL, text withheld)"; } })();
function providerOf() {
  if (!baseUrl) return "openai-unconfigured";
  let url;
  try { url = new URL(baseUrl); } catch { return "openai-unparseable"; }
  const host = url.hostname.replace(/^\[|\]$/g, "");
  if (["localhost", "127.0.0.1", "::1"].includes(host)) return null;
  if (url.protocol !== "https:") return `${host}-insecure-${url.protocol.replace(":", "")}`;
  if (host === "openrouter.ai") return "openrouter";
  return `${host}-unrecognised`;
}

if (args[0] === "--provider") {
  process.stdout.write(`${providerOf() ?? "local"}\n`);
  process.exit(0);
}

const isLocalModel = (u) =>
  u === "" || (!u.includes("\\") && (/^hf:/.test(u) || /^(\/|~\/|\.\/)/.test(u) || (/\.gguf$/i.test(u) && !/^[A-Za-z][\w+.-]*:/.test(u))));

const holdsSalus = collections.some((c) => (map[c] ?? []).includes("salus"));
const refusals = [];
let remoteRoles = 0;
for (const [role, purpose] of Object.entries(PURPOSE)) {
  if (isLocalModel(models[role] ?? "") && isLocalModel(process.env[ENV_ROLE[role]] ?? "")) continue;
  remoteRoles++;
  const provider = providerOf();
  if (provider === null) continue;
  if (provider.includes("-insecure-")) {
    refusals.push(`${role} endpoint ${shownBase} is not https and not loopback`);
    continue;
  }
  if (provider === "openai-unconfigured" || provider === "openai-unparseable") {
    refusals.push(`${role} has a remote model but the base URL is ${provider === "openai-unconfigured" ? "not set" : "not a valid URL"} (models.openai_base_url or QMD_OPENAI_BASE_URL)`);
    continue;
  }
  if (provider.endsWith("-unrecognised")) {
    refusals.push(`${role} endpoint ${shownBase} is not a recognised provider (openrouter)`);
    continue;
  }
  if (urlHasUserinfo && !refusals.some((r) => r.startsWith("the base URL carries")))
    refusals.push("the base URL carries credentials (userinfo): the provider key belongs only in the qmd service's environment (QMD_OPENAI_API_KEY)");
  if (process.env.QMD_GATE_REQUIRE_KEY === "1" && !process.env.QMD_OPENAI_API_KEY
      && !refusals.some((r) => r.includes("no provider key")))
    refusals.push("a remote model is configured but no provider key is in this process environment (QMD_OPENAI_API_KEY): the service would send content unauthenticated");
  if (PINNED[provider]) {
    const pin = PINNED[provider][role];
    for (const value of [models[role] ?? "", process.env[ENV_ROLE[role]] ?? ""]) {
      if (isLocalModel(value) || value === pin) continue;
      refusals.push(pin
        ? `${role} model "${value}" is not the pinned ${provider} model ${pin}`
        : `${role} on ${provider} has no pinned model (remote ${role} refused)`);
    }
  }
  if (provider === "openrouter" && holdsSalus) {
    const remote = [...new Set([models[role] ?? "", process.env[ENV_ROLE[role]] ?? ""])].filter((v) => !isLocalModel(v));
    refusals.push(...salusModelRefusals(remote.map((v) => [`${role} model`, v.replace(/^openai:/i, "")])));
  }
  for (const col of collections) {
    const corpora = map[col];
    if (!corpora) {
      refusals.push(`collection "${col}" has no corpus mapping (unmapped = denied) for ${role} on ${provider}`);
      continue;
    }
    for (const corpus of corpora) {
      let verdict = "deny";
      try {
        verdict = execFileSync(process.execPath, [evalCli, corpus, provider, purpose], { encoding: "utf8" }).split("\t")[0];
      } catch { }
      if (verdict !== "allow" && verdict !== "allow+log")
        refusals.push(`collection "${col}" (corpus ${corpus}) is ${verdict} for ${provider} ${purpose} (models.${role})`);
    }
  }
}

function present(f) {
  try { lstatSync(f); return true; } catch (e) { return e?.code !== "ENOENT"; }
}
function dirProvable(d) {
  while (!present(d)) {
    if (dirname(d) === d) return true;
    d = dirname(d);
  }
  try {
    if (!statSync(d).isDirectory()) return false;
    accessSync(d, constants.X_OK);
    return true;
  } catch { return false; }
}

const pathRefusals = [];
if (remoteRoles > 0) {
  const roots = [];
  const cfgDir = process.env.CLAUDE_GLM_CONFIG_DIR || join(homedir(), ".config", "claude-glm");
  try {
    if (!dirProvable(cfgDir)) throw new Error("unprovable");
    if (existsSync(cfgDir)) accessSync(cfgDir, constants.R_OK | constants.X_OK);
  } catch { pathRefusals.push(`cannot read the claude-glm config dir ${cfgDir} (the PHI root lists cannot be proven absent)`); }
  for (const name of ["phi-roots", "egress-denylist"]) {
    const f = join(cfgDir, name);
    if (!present(f)) continue;
    try {
      accessSync(f, constants.R_OK);
      for (let l of readFileSync(f, "utf8").split("\n")) {
        l = l.replace(/\r$/, "").trim();
        if (l && !l.startsWith("#")) roots.push(l.replace(/\/+$/, "") || sep);
      }
    } catch { pathRefusals.push(`cannot read the PHI root list ${f}`); }
  }
  const sibDirs = [...new Set([process.env.QMD_CONFIG_DIR || join(homedir(), ".config", "qmd"), dirname(resolve(cfgPath))])];
  for (const sibDir of sibDirs) {
    let names = [];
    try { names = readdirSync(sibDir).filter((x) => x.endsWith(".yml")); }
    catch (e) { if (e?.code !== "ENOENT") pathRefusals.push(`cannot list the sibling index configs in ${sibDir}`); }
    for (const f of names) {
      const full = join(sibDir, f);
      if (resolve(full) === resolve(cfgPath)) continue;
      try {
        for (const [name, p] of Object.entries(collectionPaths(readFileSync(full, "utf8"))))
          if ((map[name] ?? []).includes("salus")) roots.push(p);
      } catch { pathRefusals.push(`cannot read the sibling index config ${full}`); }
    }
  }
  const rootForms = roots.flatMap(forms);
  const own = collectionPaths(text);
  const salusNames = new Set(Object.keys(map).filter((c) => map[c].includes("salus")).map(lc));
  for (const col of collections) {
    if (cfgCollections.includes(col) || (map[col] ?? []).includes("salus")) continue;
    pathRefusals.push(`collection "${col}" exists only in the index database: it has no configured path to check against the PHI roots`);
  }
  for (const col of cfgCollections) {
    if ((map[col] ?? []).includes("salus")) continue;
    const p = own[col];
    if (!p) { pathRefusals.push(`collection "${col}" has no path to check against the PHI roots`); continue; }
    let marked = false;
    const lexical = resolve(expand(p));
    let real = lexical;
    try { real = realpathSync(lexical); } catch { }
    for (const start of new Set([lexical, real])) {
      for (let d = start, prev = ""; d !== prev && !marked; prev = d, d = dirname(d)) if (existsSync(join(d, ".salus"))) marked = true;
    }
    if (marked) pathRefusals.push(`collection "${col}" path ${p} is inside a .salus vault`);
    else if (hasMarkerBelow(real)) pathRefusals.push(`collection "${col}" path ${p} contains a .salus vault`);
    else if (forms(p).some((a) => rootForms.some((b) => overlaps(a, b)))) pathRefusals.push(`collection "${col}" path ${p} overlaps a PHI root (salus)`);
    if ((map[col] ?? []).every((c) => c === "himmel-code")) continue;
    try {
      for (const { rel, probes } of namedFolders(real, salusNames))
        if (wouldIndex(col, probes)) pathRefusals.push(`collection "${col}" would index the private folder ${rel}: add "${rel}/**" to the ignore list of this collection in ${cfgPath}, then run scripts/luna/qmd-reindex.sh`);
    } catch { pathRefusals.push(`collection "${col}" path ${p} cannot be checked for private folders`); }
  }
}
refusals.push(...pathRefusals);

if (holdsSalus) {
  for (const role of ["embed", "rerank"]) {
    const v = models[role] ?? "";
    if (v === "" || !(isLocalModel(v) || (/^openai:/.test(v) && providerOf() === null))) refusals.push(`a salus index needs an explicit local models.${role} (hf: URI or a .gguf path)`);
  }
}

const fileRemote = (text.replace(/#.*$/gm, "").match(/openai(?::|\\x3a|\\u003a|\\U0000003a)/gi) ?? []).length;
const fileRoleRemote = Object.keys(PURPOSE).filter((r) => !isLocalModel(models[r] ?? "")).length;
if (fileRemote > fileRoleRemote) refusals.push(`${fileRemote - fileRoleRemote} "openai:" model URI(s) in the config are not under models.embed/rerank/generate in a supported layout`);
if (remoteRoles > 0 && models.openai_api_key) refusals.push("models.openai_api_key is set in the config: the provider key belongs only in the launching shell's environment (QMD_OPENAI_API_KEY)");
if (remoteRoles > 0) for (const p of dbProblems) refusals.push(p);
for (const u of modelsUnreadable) refusals.push(`unsupported config layout: ${u}`);
if (remoteRoles > 0) {
  for (const u of unsupported) refusals.push(`unsupported config layout: ${u}`);
  if (collections.length === 0) refusals.push("a remote model is configured but no collections could be read to check");
}

if (refusals.length) {
  process.stderr.write(`qmd-jina-gate: REFUSED ${cfgPath}\n`);
  for (const r of refusals) process.stderr.write(`  - ${r}\n`);
  process.stderr.write("  Keep a denied collection (salus) in its own index on local models: qmd --index salus (docs/internals/egress-matrix.md).\n");
  process.exit(3);
}
process.stdout.write(`qmd-jina-gate: OK ${cfgPath}\n`);
