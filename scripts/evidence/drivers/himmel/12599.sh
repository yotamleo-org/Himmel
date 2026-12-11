#!/usr/bin/env bash
# evidence: a starter (core profile) project install records qmd-binary, qmd-himmel-collection and qmd-daemon as desired, so himmelctl status probes them instead of printing "not enabled for this target".
# not-shown: the derivation only: that an install writes these rows into state, the probe results on a real machine with bun, the ~3 GB qmd download, and an install recorded before this change (it keeps its old rows until installed again)
# not-shown: qmd-index, which stays luna/all because it probes the luna and skills collections a starter install never registers
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-12599.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/fh" "$w/proj"
export HOME="$w/fh"
export HIMMELCTL_CACHE_DIR="$w/cache"

if ! command -v node >/dev/null 2>&1; then
    echo "EVIDENCE-CLAIM fails: node is missing"
    exit 1
fi

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
ids="qmd-binary qmd-himmel-collection qmd-daemon" # t13b-ok: manifest row ids only, starts nothing
rows="$(cd "$w/proj" && node -e '
const state = require(process.argv[1]);
const manifest = JSON.parse(require("fs").readFileSync(process.argv[2], "utf8"));
const answers = { role: "adopter", tier: "standard", scope: "project", vault: { mode: "none", path: "" }, handover: { mode: "none", path: "" }, pluginSet: "lean", lanes: [], alwaysOn: false };
const target = state.deriveTarget(manifest, answers);
console.log("profile=" + target.profile + " scope=" + target.scope);
for (const id of process.argv[3].split(" ")) {
  const item = target.items[id];
  console.log(id + " " + (item && item.enabled ? "desired" : "not enabled for this target (profile/scope)"));
}
' "$repo/scripts/himmelctl/lib/state.js" "$repo/scripts/install/manifest.json" "$ids")"

echo "1. starter answers (vault none, project scope) derived against scripts/install/manifest.json"
printf '%s\n' "$rows" | sed 's/^/   /'

desired="$(printf '%s\n' "$rows" | grep -c ' desired$')"
if [ "$desired" -ne 3 ]; then
    echo "EVIDENCE-CLAIM fails: $desired of 3 qmd rows a starter install wires are desired for the target"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0
