#!/usr/bin/env bash
# evidence: ready-check refuses a head whose ledger holds another station's critic row until a bundle signed by that station's trusted key is imported, and then names the station and key on the pass.
# verify: feature
# mutate: scripts/cr/claude-floor.mjs::bad.push(`${station}: ${missing} row(s), ${cause}`);
# not-shown: a second physical station, the live T3 peer fetch and the periodic pass, and macOS; the bundle signature is ed25519 (https://www.rfc-editor.org/rfc/rfc8032).
set -u

ROOT="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"

# shellcheck disable=SC2016
inner='
# shellcheck disable=SC1091
. scripts/handover/chief-kit/tests/testlib-ready-check.sh
setup() { echo "EVIDENCE-SETUP $1"; exit 2; }
claim_fails() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
short() { printf "%s\n" "$1" | sed -E "s/[0-9a-f]{8,}/(id)/g"; }
item4() { printf "%s\n" "$out" | grep -E "^\[(PASS|FAIL)\] 4\." | head -1; }

home="$tmp/ov-home"; mac_home="$tmp/mac-home"; keys="$tmp/ov-keys"; mac_keys="$tmp/mac-keys"; mac="$tmp/mac"
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_TEST_FIXTURE=1 CR_FLOOR_KEY_DIR="$keys" T3CODE_HOME="$tmp/t3-none"
policy_dir() { HOME=$1 bash -c ". \"\$0\" && _himmel_policy_dir" "$PWD/scripts/lib/load-dotenv.sh"; }
mkdir -p "$home" "$mac_home" "$mac" "$tmp/t3-none" || setup "fixture directories"
ov_pd="$(policy_dir "$home")"; mac_pd="$(policy_dir "$mac_home")"
[ -n "$ov_pd" ] && [ -n "$mac_pd" ] && mkdir -p "$ov_pd" "$mac_pd" || setup "policy directories"
printf "%s\n" "{\"station\":{\"id\":\"station-a\"},\"policy\":{}}" > "$ov_pd/config.json"
printf "%s\n" "{\"station\":{\"id\":\"station-b\"},\"policy\":{}}" > "$mac_pd/config.json"
RUN_HOME="$home"
branch="feat/$kpl-100-thing"
row() { printf "{\"kind\":\"avail\",\"ts\":\"2026-01-01T00:00:00Z\",\"branch\":\"%s\",\"head\":\"%s\",\"model\":\"%s\",\"status\":\"ok\",\"station_id\":\"%s\"}\n" "$branch" "$SHA" "$1" "$2"; }
L0="$(row codex station-b)"

reset_stubs
{ row glm station-a; printf "%s\n" "$L0"; } > "$LEDGER"
out="$(run 2>&1)"
line="$(item4)"
[ -n "$line" ] || setup "ready-check printed no item-4 line"
short "uncovered foreign row: $line"
case "$line" in "[PASS]"*) claim_fails "item 4 passed on a foreign row that no verified bundle covers" ;; esac
case "$out" in *"station-b: 1 row(s), no stored bundle"*|*"station-b: 1 row(s), no trust file"*) ;; *) claim_fails "item 4 failed for another reason" ;; esac

floor="$PWD/scripts/cr/claude-floor.mjs"
parity="$PWD/scripts/station-ops/policy-parity.sh"
HOME="$home" node "$floor" init-key >/dev/null || setup "local key"
HOME="$mac_home" CR_FLOOR_KEY_DIR="$mac_keys" node "$floor" init-key >/dev/null || setup "foreign key"
mkdir -p "$keys/trusted" && cp "$mac_keys/signing.pub" "$keys/trusted/station-b.pub" || setup "trust file"
peer="$(HOME="$mac_home" bash "$parity" emit --repo "$REPO")" || setup "peer emit"
report="$(printf "%s\n" "$peer" | HOME="$home" bash "$parity" compare --repo "$REPO" -)" || claim_fails "parity between the two homes: $report"
short "$report"

printf "%s\n" "$L0" > "$LEDGER"
printf "%s\n" "$L0" > "$mac/ledger.jsonl"
HOME="$mac_home" CR_FLOOR_KEY_DIR="$mac_keys" node "$floor" bundle-export "$SHA" "$branch" "$mac/ledger.jsonl" "$mac/h.bundle" || claim_fails "bundle-export refused"
imported="$(cd "$REPO" && HOME="$home" CR_LEDGER="$LEDGER" node "$floor" bundle-import "$mac/h.bundle" 2>&1)" || claim_fails "bundle-import refused: $imported"
short "$imported"
case "$imported" in *"1 rows (1 already present)"*) ;; *) claim_fails "import did not report the row as already present" ;; esac
key="$(node -e "console.log(JSON.parse(require(\"node:fs\").readFileSync(process.argv[1], \"utf8\")).stamp.key_id)" "$mac/h.bundle")"
out="$(run 2>&1)"
line="$(item4)"
short "after import: $line"
case "$line" in "[PASS]"*"; stations: station-b 1 (imported bundle, key $key)") ;; *) claim_fails "item 4 did not pass naming the station and key" ;; esac
echo "EVIDENCE-CLAIM holds"
exit 0
'
cd "$ROOT" || exit 2
exec bash -c "$inner" "$PWD/scripts/handover/chief-kit/evidence-13053"
