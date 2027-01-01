#!/usr/bin/env bash
# evidence: an API account that expires in 9 days with 40 percent unspent is flagged in the credit summary and on the Cost page, a fully spent one is not, and an unreadable credit file reads unknown (https://bun.sh/docs/cli/test)
# not-shown: a live chief tick on the station, the server's cost route and a rendered browser page; the rows read fixture files through the module and the pure renderer (https://bun.sh/docs/cli/test)
# mutate: scripts/lib/api-credit-state.mjs::alert: projected * 100n
# verify: fix
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

echo "credit summary rows: the expiry tests of api-credit-state.test.mjs"
out="$(node --test --test-reporter=tap --test-name-pattern='^expiry:' scripts/lib/api-credit-state.test.mjs 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(not ok|# (pass|fail) )'
[ "$rc" -eq 0 ] || fail "the expiry unit rows exited $rc: $(grep -m1 '^not ok' <<<"$out")"
grep -qx '# pass 7' <<<"$out" || fail "the seven expiry unit rows did not all pass"

echo "Cost page rows: the summary of fixture files through the page's renderer"
out="$(node --input-type=module - 2>&1 <<'JS'
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
const { creditExpiry } = await import("./scripts/lib/api-credit-state.mjs");
const { renderCost } = await import("./scripts/config-ui/public/cost.js");

const DAY = 86400, now = Math.floor(Date.now() / 1000);
const dir = mkdtempSync(join(tmpdir(), "cost-credit-"));
const config = join(dir, "config.json"), snapshot = join(dir, "snapshot.json");
const identity = (a) => ({ organization_id: `org-${a}`, cycle_id: "c" });
const write = (path, accounts, extra) => writeFileSync(path, JSON.stringify({ version: 1, ...extra, accounts }));
write(config, Object.fromEntries(["A", "B"].map((a) => [a, { ...identity(a), cap_usd: "50.00", reset_at: "2099-01-01T00:00:00Z" }])),
  { ledger_path: join(dir, "ledger.json") });
write(snapshot, Object.fromEntries([["A", "0"], ["B", "20.00"]].map(([a, remaining]) => [a, { ...identity(a),
  grant_usd: "50.00", remaining_usd: remaining, starts_at: now - 21 * DAY, expires_at: now + 9 * DAY, observed_at: now,
  reconciled_spent_usd: "0", exclusive_org: true, discrepancy: false, source: "operator-console-snapshot" }])));
const env = { HOME: dir, HIMMEL_API_CREDIT_CONFIG: config, HIMMEL_API_CREDIT_SNAPSHOT: snapshot };
const page = () => renderCost({ state: "nodata", phases: [], models: [], calls: 0, basis: "b", coverageNote: "c", credit: creditExpiry(env) }, {});

let html = page();
assert.match(html, /data-credit="B" data-state="alert"><td>B<\/td><td><span class="pill warn">/, "the expiring account is not an alert row");
assert.match(html, /data-credit="A" data-state="ok"/, "the spent account is not an ok row");
assert.equal(html.match(/spend before it lapses/g).length, 1, "not exactly one warning");
console.log("row 1: the account expiring unspent is flagged, the spent one is not");

writeFileSync(config, "{");
html = page();
assert.ok(html.includes("unknown (unreadable-state)") && !html.includes("on track"), "an unreadable credit file does not read unknown");
console.log("row 2: an unreadable credit file reads unknown");
rmSync(dir, { recursive: true, force: true });
JS
)"
rc=$?
printf '%s\n' "$out" | grep '^row '
[ "$rc" -eq 0 ] || fail "the Cost page rows exited $rc: $(grep -m1 -E 'Error' <<<"$out")"
echo "EVIDENCE-CLAIM holds"
