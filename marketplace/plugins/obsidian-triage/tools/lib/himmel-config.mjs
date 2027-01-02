/** himmel-config.mjs: where Himmel and its config.json stand, and the Firecrawl server set there. */
import { existsSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { homedir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const OWN = fileURLToPath(new URL("../../../../../", import.meta.url));
/** Himmel's folder: the one this file stands in, or HIMMEL_REPO for an installed copy of the plugin. */
export const ROOT = existsSync(join(OWN, "scripts/guardrails/egress-matrix-eval.mjs")) ? OWN : process.env.HIMMEL_REPO || OWN;

export function configFile() {
  const home = join(ROOT, "scripts/lib/policy-home.cjs");
  return existsSync(home) ? createRequire(import.meta.url)(home).policyConfigPath() : join(homedir(), ".himmel", "config.json");
}

/** egress.firecrawl_base_url, else FIRECRAWL_BASE_URL, else undefined (the hosted server). Throws when the setting cannot be read. */
export function firecrawlBaseUrl(env) {
  const file = configFile();
  const url = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")).egress?.firecrawl_base_url : undefined;
  if (url === undefined || url === null) return (env.FIRECRAWL_BASE_URL || "").trim() || undefined;
  if (typeof url !== "string" || !url.startsWith("https://")) throw new Error("egress.firecrawl_base_url in config.json must be an https address");
  return url;
}
