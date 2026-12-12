#!/usr/bin/env node
// clip-lookup-cli.mjs — runbook shim over clip-lookup.mjs.
// Prints one JSON line ({path,status,enriched,enrichment_state,pending_stages} | null); exit 0 always.
import { findHarvestedClipForUrl, scanNewerThanWatermark, resolveVaultRoot } from "./lib/clip-lookup.mjs";
const args = process.argv.slice(2);
const vi = args.indexOf("--vault");
const vaultRaw = vi >= 0 ? args[vi + 1] : undefined;
const vault = vaultRaw && !vaultRaw.startsWith("--") ? vaultRaw : undefined;
const rest = args.filter((a, i) => a !== "--vault" && args[i - 1] !== "--vault");
let out = null;
try {
  if (rest[0] === "--newer") {
    const root = resolveVaultRoot(vault ? { vault } : {});
    out = root ? scanNewerThanWatermark(root, { terms: rest.slice(1) }) : null;
  } else {
    const url = rest.find((a) => !a.startsWith("--"));
    out = findHarvestedClipForUrl(vault ? { vault } : null, url);
  }
} catch { out = null; }
process.stdout.write(JSON.stringify(out) + "\n");
process.exit(0);
