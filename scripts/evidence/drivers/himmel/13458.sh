#!/usr/bin/env bash
# evidence: the settings page says a plugin change is for Claude Code only, and each action's preview names the same moment as its row (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/config-ui/public/render.js::"plugin.enable": "the next Claude Code session
# tools: bun
# not-shown: the other corrected sentences, which the page tests read, and the look of the page (https://github.com/yotamleo-org/Himmel)
set -u

setup() { echo "setup: $1"; exit 2; }
[ -f scripts/config-ui/actions.ts ] && [ -f scripts/config-ui/public/render.js ] || setup "the settings page sources are absent"
command -v bun >/dev/null || setup "bun is absent"
[ -n "${TMPDIR:-}" ] || setup "no scratch root"
w="$(mktemp -d "${TMPDIR}/ev-13458.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat > "$w/check.ts" <<'TS' || setup "could not write checker"
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const at = (p: string) => pathToFileURL(join(process.argv[2], p)).href;
const { buildTable } = await import(at("scripts/config-ui/actions.ts"));
const { settingsEffect } = await import(at("scripts/config-ui/public/render.js"));
const table = buildTable({ root: "/r", cadenceRoot: "/h", himmelctl: "/h/bin.js", plugins: ["p@himmel"], lanes: ["codex"] });
const ONLY = "the next Claude Code session (Claude Code only)";
const bad: string[] = [];
for (const [action, spec] of table) {
  const row = settingsEffect(action);
  console.log(`   ${action}: preview "${spec.effect}" / row "${row}"`);
  if (spec.effect !== row) bad.push(`${action} differs`);
  if (/^(plugin\.|profile\.)/.test(action) && (row !== ONLY || spec.effect !== ONLY)) bad.push(`${action} does not say Claude Code only`);
}
if (settingsEffect("config.tracker") !== "the next read of your tickets and the next doctor run") { console.log("setup: the control row changed"); process.exit(2); }
if (bad.length) { console.log(`EVIDENCE-CLAIM fails: ${bad.join(", ")}`); process.exit(1); }
console.log("EVIDENCE-CLAIM holds");
TS
bun "$w/check.ts" "$PWD"
