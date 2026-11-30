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

function approvedAllow(repoRoot) {
  const ok = new Set();
  for (const rule of LIST.allowRules) for (const root of checkoutRoots(repoRoot)) ok.add(rule.split("<himmel-path>").join(root));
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

function findings(settings, repoRoot, opts) {
  const o = opts || {};
  const found = [];
  const ok = approvedAllow(repoRoot);
  const allow = settings && settings.permissions && Array.isArray(settings.permissions.allow) ? settings.permissions.allow : [];
  for (const rule of allow) if (!ok.has(rule)) found.push(["allow", String(rule)]);
  const env = settings && settings.env && typeof settings.env === "object" ? settings.env : {};
  for (const key of Object.keys(env)) if (LIST.forbiddenEnv.includes(key.toUpperCase())) found.push(["env", key]);
  if (!o.noHooks) for (const h of hookCommands(settings)) {
    if (h.label) found.push(["hook", h.label]);
    else if (!LIST.hookScripts.some((name) => h.command.includes(name))) found.push(["hook", h.command]);
  }
  if (o.skillsDir && fs.existsSync(o.skillsDir)) for (const name of fs.readdirSync(o.skillsDir).sort()) if (!LIST.skills.includes(name)) found.push(["skill", name]);
  return found;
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

module.exports = { findings, sanitize };

if (require.main === module) {
  const [mode, file, repoRoot, ...rest] = process.argv.slice(2);
  if (mode !== "check" || !file || !repoRoot) { console.error("usage: user-scope-filter.cjs check <settings.json> <repoRoot> [--no-hooks] [--skills <dir>]"); process.exit(2); }
  let settings = {};
  if (fs.existsSync(file)) {
    try { settings = JSON.parse(fs.readFileSync(file, "utf8")); } catch (e) { console.error("not valid JSON: " + file); process.exit(3); }
  }
  const i = rest.indexOf("--skills");
  for (const [kind, item] of findings(settings, repoRoot, { noHooks: rest.includes("--no-hooks"), skillsDir: i >= 0 ? rest[i + 1] : "" })) console.log(kind + "\t" + item.replace(/[\u0000-\u001f\u007f-\u009f]/g, " "));
}
