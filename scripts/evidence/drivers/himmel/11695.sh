#!/usr/bin/env bash
# evidence: the Cost page shows a Fable card that lists each login's current week with its Fable used, weekly used and the hours to its reset (3h and 52h for the two fixture logins).
# not-shown: the bun-side buildLoginWeeks that reads the verdict ledger (cost.test.ts proves it in CI) and the server route that serves the model
# mutate: scripts/config-ui/public/cost.js::return `<tr><td>${esc(String(l.account).slice(0, 8))}</td><td class="n">${used(l.fable_used)}</td><td class="n">${used(l.weekly_used)}</td>` +
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v node >/dev/null 2>&1 || fail "node is not on PATH"
[ -f scripts/config-ui/public/cost.js ] || fail "run this driver from the repository root"

w="$(mktemp -d "${TMPDIR:?}/ev-11695.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/probe.mjs" <<'EOF'
import { pathToFileURL } from "node:url";
const { renderCost } = await import(pathToFileURL(process.argv[2]).href);
const at = (hours) => new Date(Date.now() + hours * 3_600_000).toISOString();
const login = (account, resetIn, weekly, fable, seen) => ({ account, reset_at: at(resetIn), weekly_used: weekly, fable_used: fable, fable_reset_at: at(resetIn), seen_at: at(seen) });
const past = { account: "aaaaaaaaaaaaaaaa", week: "2026-12-11T00:00:00Z", used_at_reset: 44, window: "fable", fable_usd: 12.3, fable_calls: 5, mixed_usd: null, mixed_calls: 0, spare_runs: 1, routed_runs: 2, unrouted_runs: 0, spare_usd: null };
const fable = { state: "ok", reading: null, basis: "fixture", rows: [past], logins: [login("aaaaaaaaaaaaaaaa", 3, 61, 17, -2), login("bbbbbbbbbbbbbbbb", 52, 88, 46, -1)] };
process.stdout.write(renderCost({ state: "nodata", basis: "", coverageNote: "", fable }, {}));
EOF

html="$(node "$w/probe.mjs" "$PWD/scripts/config-ui/public/cost.js" 2>&1)" || fail "the page did not render"

bad=""
for want in "Fable by login" aaaaaaaa bbbbbbbb "resets in 3h" "resets in 52h" "17%" "61%" "46%" "88%"; do
    case "$html" in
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
