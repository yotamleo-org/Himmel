#!/usr/bin/env bash
# evidence: renderHealth links the Trends section header to the Fleet Trends tab and renders the unknown roll-up job state with a How to fill it link to cadences docs.
# verify: fix
# mutate: scripts/config-ui/public/health.js::q.set("tab", "trends");
# not-shown: live browser navigation into /agui/#tab=trends (https://playwright.dev), covered by config-ui unit and e2e suites
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/public/health.js ] || fail "health.js missing"
command -v bun >/dev/null || fail "bun is not installed"

w="$(mktemp -d "${TMPDIR:?}/ev-9737.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat > "$w/check.mjs" <<'EOF'
const repo = process.argv[2];
const { renderHealth } = await import(`${repo}/scripts/config-ui/public/health.js`);
const { docsHref } = await import(`${repo}/scripts/config-ui/public/nav.js`);
const html = renderHealth(null, {
  bank: { state: "absent" }, workers: { state: "absent" }, monitoring: { state: "absent" },
  mode: { state: "absent" }, rollup: { state: "absent", reason: "x", job: "unknown" },
}, { fleetHref: "/agui/#t=tok123" });
const hasTrendsLink = /<h2 id="h-trends"><a href="\/agui\/#t=tok123&amp;tab=trends"[^>]*>Trends<\/a><\/h2>/.test(html);
const wantDocs = `<a href="${docsHref("/cadences/")}"`;
const hasDocsLink = html.includes(wantDocs) && html.includes(">How to fill it</a>");
console.log(JSON.stringify({ hasTrendsLink, hasDocsLink }));
if (!hasTrendsLink || !hasDocsLink) process.exit(1);
EOF

out="$(bun "$w/check.mjs" "$PWD" 2>&1)" || fail "$out"
echo "$out"
echo "EVIDENCE-CLAIM holds"
