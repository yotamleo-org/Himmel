#!/usr/bin/env bash
# evidence: the Cost page's routing table shows each rule's share of helper calls over 100,000 prompt tokens and its Haiku-only share, and marks a rule whose Haiku share is over 20%.
# verify: feature
# mutate: scripts/config-ui/public/cost.js::pct(l.haikuShare == null
# not-shown: a real browser painting the table (the Playwright journey, https://playwright.dev) and the bun-side buildRouteSection that computes the shares
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v node >/dev/null 2>&1 || fail "node is not on PATH"
[ -f scripts/config-ui/public/cost.js ] || fail "run this driver from the repository root"

w="$(mktemp -d "${TMPDIR:?}/ev-12094.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/probe.mjs" <<'EOF'
import { pathToFileURL } from "node:url";
const { renderCost } = await import(pathToFileURL(process.argv[2]).href);
const line = (name, share, haikuShare, flag) => ({ id: name, name, baseline: false, launches: 2, asked: "haiku/low", effective: "haiku/low", drift: 0, pinDrift: 0, pinned: 0, pinUnknown: 0, unknown: 0, share, haikuShare, flag });
const lines = [line("Rule H1", 0.375, 0.25, true), line("Rule H2", 0.125, 0.125, false)];
const html = renderCost({ state: "nodata", basis: "", coverageNote: "", route: { state: "ok", day: "2026-11-08", noRoute: 0, lines, steps: [], notRecorded: [], basis: "" } }, {});
for (const row of html.match(/<tr><td>Rule.*?<\/tr>/g) ?? []) console.log(row.replace(/<\/td>/g, " | ").replace(/<[^>]*>/g, ""));
EOF

rows="$(node "$w/probe.mjs" "$PWD/scripts/config-ui/public/cost.js" 2>&1)" || fail "the page did not render"

bad=""
for want in "Rule H1 | 2 | 37.5% | 25.0% over 20% |" "Rule H2 | 2 | 12.5% | 12.5% |"; do
    case "$rows" in
        *"$want"*) echo "> page shows: $want" ;;
        *) echo "> page lacks: $want"; bad="$bad [missing: $want]" ;;
    esac
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
