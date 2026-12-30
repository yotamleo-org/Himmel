#!/usr/bin/env bash
# evidence: with the activation file present, the Telegram grants loader reads a signed document as managed and locks on a tampered or missing one, never falling back to unmanaged; a new control.db gets the committed schema and one with a missing trigger is refused (https://bun.sh/docs/cli/test)
# not-shown: no live bridge or plugin calls the loader yet; the foreign-schema case, the schema constraints and the production root-owner check are covered by the bun suites (https://bun.sh/docs/cli/test)
# verify: feature
# mutate: scripts/telegram/authz.ts::need(verify(null, Buffer.concat([Buffer.from(SIGNING_DOMAIN), bytes]), key, signature), "bad-signature");
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
[ -f "$repo/scripts/telegram/authz.ts" ] || fail "no grants loader"
w="$(mktemp -d "${TMPDIR:?}/ev-tg-stg0a.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w"

cat > "$w/probe.mjs" <<'JS'
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import { chmodSync, realpathSync, unlinkSync, writeFileSync } from "node:fs";

const [repo, scratch] = process.argv.slice(2);
const dir = realpathSync(scratch);
const { loadGrants, SIGNING_DOMAIN } = await import(`${repo}/scripts/telegram/authz.ts`);
const { publicKey, privateKey } = generateKeyPairSync("ed25519");
const raw = publicKey.export({ format: "der", type: "spki" }).subarray(12);
const keyId = createHash("sha256").update(raw).digest("hex").slice(0, 16);
const put = (name, body) => {
  writeFileSync(`${dir}/${name}`, body);
  chmodSync(`${dir}/${name}`, 0o644);
};
const doc = {
  schema: 2, seq: 1, issued_event: 2, issued_at: "2026-12-19T10:00:00Z", station_id: "st_ev", operator: "111",
  bots: {}, external: {}, roots: {}, routes: [],
  roles: { main: [], bridge: [], monitor: [], relay: [], notice: [], pending: [] },
};
const bytes = Buffer.from(JSON.stringify(doc));
const envelope = {
  v: 1, key_id: keyId,
  sig: sign(null, Buffer.concat([Buffer.from(SIGNING_DOMAIN), bytes]), privateKey).toString("base64url"),
  doc_b64: bytes.toString("base64url"),
};
put("telegram.activated", "himmel-telegram-activated v1\n");
put("approval.pub", `ed25519 ${keyId} ${raw.toString("base64url")}\n`);
put("access.json", '{"allowFrom":["999"]}');
const load = () => loadGrants("1", { path: `${dir}/approval.pub`, checkOwner: false }, {
  stationId: "st_ev", grantsPath: `${dir}/himmel-grants.json`, accessPath: `${dir}/access.json`, sudoConfigPath: `${dir}/none`,
});
const show = async (label) => {
  const ctx = await load();
  console.log(`${label}: mode ${ctx.mode}, operator ${ctx.operator ?? "none"}`);
};
put("himmel-grants.json", JSON.stringify(envelope));
await show("signed grants");
const other = Buffer.from(JSON.stringify({ ...doc, operator: "555" })).toString("base64url");
put("himmel-grants.json", JSON.stringify({ ...envelope, doc_b64: other }));
await show("tampered grants");
unlinkSync(`${dir}/himmel-grants.json`);
await show("missing grants");
const { openControlDb, checkControlDb } = await import(`${repo}/scripts/telegram/testlib-control-schema.ts`);
const db = openControlDb(`${dir}/control.db`);
console.log("new control db: accepted");
db.exec("DROP TRIGGER telegram_operator_no_delete");
let verdict = "accepted";
try { checkControlDb(db); } catch { verdict = "refused"; }
db.close();
console.log(`control db missing a trigger: ${verdict}`);
JS

out="$(bun "$w/probe.mjs" "$repo" "$w" 2>&1)" || fail "the probe did not run"
printf '%s\n' "$out"
want="signed grants: mode managed, operator 111
tampered grants: mode locked, operator none
missing grants: mode locked, operator none
new control db: accepted
control db missing a trigger: refused"
[ "$out" = "$want" ] || fail "the loader or the schema check gave another answer"

echo "EVIDENCE-CLAIM holds"
