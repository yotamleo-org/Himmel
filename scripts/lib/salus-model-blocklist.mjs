#!/usr/bin/env node
// salus-model-blocklist.mjs - the user's list of model vendors and models that never see salus content through OpenRouter (egress.openrouter_salus_blocked in the policy config.json). It judges models only: whether salus may use OpenRouter at all stays with egress-matrix.json. Callers apply it to salus content only.
// Usage: node salus-model-blocklist.mjs <label>=<vendor/model>... Exit 0 none blocked, 3 refused (a blocked model, or a list or model name that cannot be read), 2 usage.
import { existsSync, lstatSync, readFileSync, realpathSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname } from "node:path";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
export const BLOCKLIST_KEY = "egress.openrouter_salus_blocked";
const { isBlocklistEntry } = require("./salus-blocklist-entry.cjs");
const isObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);

export function parseBlocklist(doc) {
  if (!isObject(doc)) throw new Error("the config is not a JSON object");
  if (!Object.hasOwn(doc, "egress")) return [];
  if (!isObject(doc.egress)) throw new Error("egress is not an object");
  if (!Object.hasOwn(doc.egress, "openrouter_salus_blocked")) return [];
  const list = doc.egress.openrouter_salus_blocked;
  if (!Array.isArray(list)) throw new Error(`${BLOCKLIST_KEY} is not a list`);
  for (const e of list) if (!isBlocklistEntry(e)) throw new Error(`${BLOCKLIST_KEY} holds ${JSON.stringify(e)}, which is neither a vendor nor a vendor/model name`);
  return list.map((e) => e.toLowerCase());
}

const isDanglingLink = (p) => Boolean(lstatSync(p, { throwIfNoEntry: false })) && !existsSync(p);

export function loadBlocklist(file = require("./policy-home.cjs").policyConfigPath()) {
  let text;
  try { text = readFileSync(file, "utf8"); } catch (e) {
    if (e?.code === "ENOENT" && !isDanglingLink(file) && !isDanglingLink(dirname(file))) return [];
    throw new Error(`cannot read ${file} (${e?.code ?? e})`);
  }
  let doc;
  try { doc = JSON.parse(text); } catch { throw new Error(`${file} is not valid JSON`); }
  return parseBlocklist(doc);
}

const lowerWithoutAliasMark = (model) => String(model).toLowerCase().replace(/^~/, "");
const vendorOf = (name) => name.split("/")[0];

function namesOneVendor(model) {
  const name = lowerWithoutAliasMark(model);
  return name.includes("/") && isBlocklistEntry(name) && vendorOf(name) !== "openrouter";
}

export function blockedBy(list, model) {
  const name = lowerWithoutAliasMark(model);
  const isFloatingAlias = String(model).startsWith("~");
  return list.find((e) => e === name || e === name.split(":")[0] || e === vendorOf(name)
    || (isFloatingAlias && vendorOf(e) === vendorOf(name))) ?? null;
}

export function salusModelRefusals(models) {
  let list;
  try { list = loadBlocklist(); } catch (e) {
    return [`the salus model blocklist cannot be read, so no model is cleared for salus: ${e?.message ?? e}`];
  }
  if (list.length === 0) return [];
  const out = [];
  for (const [label, model] of models) {
    if (!namesOneVendor(model)) {
      out.push(`${label} "${model}" names no vendor, so ${BLOCKLIST_KEY} cannot clear it for salus`);
      continue;
    }
    const hit = blockedBy(list, model);
    if (hit) out.push(`${label} "${model}" is blocked for salus on OpenRouter by "${hit}" in ${BLOCKLIST_KEY}`);
  }
  return out;
}

function main(args) {
  if (args.length === 0 || args.some((a) => !/^[^=]+=/.test(a))) {
    process.stderr.write("usage: salus-model-blocklist.mjs <label>=<vendor/model>...\n");
    return 2;
  }
  const refusals = salusModelRefusals(args.map((a) => [a.slice(0, a.indexOf("=")), a.slice(a.indexOf("=") + 1)]));
  for (const r of refusals) process.stderr.write(`salus-model-blocklist: REFUSED - ${r}\n`);
  return refusals.length ? 3 : 0;
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) process.exitCode = main(process.argv.slice(2));
