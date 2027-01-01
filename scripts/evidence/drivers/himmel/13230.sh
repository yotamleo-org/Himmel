#!/usr/bin/env bash
# evidence: One `owe.sh replace` hands an owed row to another owner: the new row keeps the ticket key, the old row is closed and names it, and no other row stays open. Needs you shows a card for the ready operator row alone, and reads a damaged ledger as unread, never as nothing to do (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/config-ui/status-asks.ts::if (r.action !== "next-step") return
# tools: bun
# not-shown: the lock under two writers at once and a write cut by a full disk (https://man7.org)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
owe=scripts/handover/chief-kit/owe.sh
[ -f "$owe" ] || fail "no owed-ledger script at this ref"

. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT

bash "$owe" add --bucket "$w" --chief demo --kind step --key ACME-1 --text "check the report" \
    --metadata '{"actor":"operator"}' >/dev/null || fail "cannot file the first row"
bash "$owe" replace --bucket "$w" --id o1 --chief demo --text "check the report" \
    --metadata '{"actor":"chief"}' >/dev/null 2>&1
rc=$?
echo "owe.sh replace: exit $rc"

open="$(jq -rs '[.[] | select(.op == "close") | .ref] as $c
    | [.[] | select(.op == "add" and (.id as $i | $c | index($i) | not)) | "\(.id) owner=\(.actor) key=\(.key)"] | join(", ")' "$w/owed.jsonl")" ||
    fail "cannot read the ledger"
closed="$(jq -rs '[.[] | select(.op == "close") | "\(.ref) replaced by \(.superseded_by)"] | join(", ")' "$w/owed.jsonl")" ||
    fail "cannot read the ledger"
echo "open: $open"
echo "closed: ${closed:-none}"

[ "$rc" -eq 0 ] || fail "replace was refused"
[ "$open" = "o2 owner=chief key=ACME-1" ] || fail "the open row is not the corrected one"
[ "$closed" = "o1 replaced by o2" ] || fail "the old row does not name its successor"

mkdir -p "$w/bucket" "$w/home" "$w/handover"
cat > "$w/page.mjs" <<'EOF'
import { appendFileSync, writeFileSync } from "node:fs";
const [repo, w] = process.argv.slice(2);
const { startServer } = await import(`${repo}/scripts/config-ui/server.ts`);
const { needsPage } = await import(`${repo}/scripts/config-ui/public/status-notes.js`);
class El {
  children = []; dataset = {};
  append(...kids) { this.children.push(...kids); }
  setAttribute() {}
  set textContent(v) { this.children = [v]; }
  get textContent() { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(" "); }
  cards() { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(c.dataset.ask ? [c.dataset.ask] : []), ...c.cards()])); }
}
globalThis.document = { createElement: () => new El() };
const ledger = `${w}/bucket/owed.jsonl`, row = (id, more) => `${JSON.stringify({ op: "add", id, kind: "step", actor: "operator", key: "ACME-1", text: `check ${id}`, ...more })}\n`;
const filled = { next_action: "Send the message", capability: "own-account", due: "2030-01-01" };
writeFileSync(ledger, row("o1", { action: "next-step", ...filled }) + row("o2", filled));
const token = "t".repeat(64), none = `${w}/none`;
const s = startServer({ onIdle: () => {}, port: 0, token, env: { PATH: process.env.PATH, HOME: `${w}/home`, HANDOVER_DIR: `${w}/handover`, HIMMEL_BUCKET_DIR: `${w}/bucket`, HIMMEL_CONFIG_DIR: `${w}/conf`,
  NODE_ENV: "test", HIMMEL_STATE_DB_DIR: none, HIMMEL_JIRA_MIRROR: none, HIMMEL_REPO: none, T3CODE_HOME: none, GH_CMD: none, GH_REPO: "o/n", CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on" } });
try {
  for (const when of ["whole", "damaged"]) {
    if (when === "damaged") appendFileSync(ledger, '{"op":"add","id":"o3"');
    const r = await fetch(`http://127.0.0.1:${s.port}/api/status?part=needs`, { headers: { "x-himmel-token": token } });
    const needs = await r.json(), page = needsPage(needs.owed ? needs : needs.asks);
    const says = (words) => (page.textContent.includes(words) ? "yes" : "no");
    console.log(`${when} ledger: cards ${page.cards()}, says nothing to do: ${says("Nothing needs you")}, says unread: ${says("This list could not be read")}`);
  }
} finally { s.stop(); }
process.exit(0);
EOF
seen="$(bun "$w/page.mjs" "$PWD" "$w")" || fail "the Needs you page did not run"
echo "$seen"
[ "$seen" = "whole ledger: cards o1, says nothing to do: no, says unread: no
damaged ledger: cards o1, says nothing to do: no, says unread: yes" ] || fail "Needs you does not show the ready row alone, or reads a damaged ledger as done"
echo "EVIDENCE-CLAIM holds"
