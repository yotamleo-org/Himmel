#!/usr/bin/env bash
# advisory-rows.sh: prints the advisory critic rows (slug, model) for the minerva panel lanes.
set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
case "${1:-}" in
  -h|--help)
cat <<'EOF'
Usage: advisory-rows.sh [<critics.json>]

Prints "slug<TAB>model" per selected row: the free rows, or the paid rows when the
registry has no free one. Nothing when the registry is empty or unreadable; the caller
treats that as a no-op panel. The Claude critic stays the gate, this panel is advisory.

The default is the critics.json beside this script (or ../cr/critics.json), not the operator's local overlay:
the advisory panel is adopter-neutral and reproducible.
EOF
    exit 0 ;;
esac
if [ -n "${1:-}" ]; then
  REG="$1"
elif [ -f "$SCRIPT_DIR/critics.json" ]; then
  REG="$SCRIPT_DIR/critics.json"
else
  REG="$SCRIPT_DIR/../cr/critics.json"
fi

REG="$REG" node -e '
  const fs = require("fs");
  let panel = [];
  try { panel = JSON.parse(fs.readFileSync(process.env.REG, "utf8")).panel || []; }
  catch (e) { panel = []; }
  const rows = panel.filter(r => r && typeof r === "object");
  const free = rows.filter(r => r.tier === "free");
  const chosen = free.length ? free : rows.filter(r => r.tier === "paid");
  const out = chosen.filter(r => r.slug && r.model).map(r => r.slug + "\t" + r.model).join("\n");
  // Trailing newline when non-empty so naive line-readers never drop the last
  // row (matches the per-row newline of the console.log enumeration this replaces).
  process.stdout.write(out ? out + "\n" : "");
'
