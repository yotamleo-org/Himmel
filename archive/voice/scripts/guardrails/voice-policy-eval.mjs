#!/usr/bin/env node
// voice-policy-eval.mjs — CLI over voice-policy.json, first-match-wins like egress-matrix-eval.mjs; unknown -> confirm.
// Usage: node voice-policy-eval.mjs <action>; prints "<verdict>\t<why>", exit 0 clean, 2 on bad args or unreadable policy.
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { isMain } from "../lib/is-main.mjs";

export function evaluate(policy, act) {
  for (const r of policy.rules) {
    if (r.action !== "*" && r.action !== act) continue;
    // Anything not explicitly allow/deny collapses to confirm. An unrecognised
    // verdict must not read as permission.
    const verdict =
      r.verdict === "allow" ? "allow" :
      r.verdict === "deny" ? "deny" :
      "confirm";
    return { verdict, why: r.why || "", rule: r };
  }
  return { verdict: policy.default ?? "confirm", why: "default (no rule matched)", rule: null };
}

// CLI only when run directly. Without this guard, importing evaluate() from a
// test runs the arg check and exits 2 before a single assertion executes.
if (isMain(import.meta.url)) {
  const [action] = process.argv.slice(2);
  if (!action) {
    process.stderr.write("voice-policy-eval: need <action>\n");
    process.exit(2);
  }
  let p;
  try {
    const path = join(dirname(fileURLToPath(import.meta.url)), "voice-policy.json");
    p = JSON.parse(readFileSync(path, "utf8"));
  } catch (e) {
    process.stderr.write(`voice-policy-eval: cannot read policy: ${e?.message ?? e}\n`);
    process.exit(2);
  }
  const { verdict, why } = evaluate(p, action);
  process.stdout.write(`${verdict}\t${why}\n`);
}
