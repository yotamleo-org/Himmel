// the behaviour keys (docs/internals/config-layers.md) set in ~/.himmel/himmel.conf.local and ~/.himmel/himmel.conf, as one map.
import { homedir } from "node:os";
import { readConfigVar } from "../himmelctl/lib/behaviour-config.js";
import configKeys from "../himmelctl/lib/config-keys.json";

type Env = Record<string, string | undefined>;

// the himmel.conf keys scripts/lib/load-dotenv.sh serves (_himmel_key_class "config", minus the env-only ones), from the one key list the wizard pins to it.
const CONF_KEYS = configKeys.keys
  .filter((k: { name: string; class: string; envOnly?: boolean }) => k.class === "config" && !k.envOnly)
  .map((k: { name: string }) => k.name);

export function readConfLayers(env: Env): Record<string, string> {
  const opts = { home: env.HOME || homedir(), env: { ...env, HIMMEL_CONFIG_DIR: undefined } };
  const out: Record<string, string> = {};
  for (const k of CONF_KEYS) {
    let value = "";
    try { value = readConfigVar(k, null, opts).value; } catch { continue; }
    if (value) out[k] = value;
  }
  return out;
}
