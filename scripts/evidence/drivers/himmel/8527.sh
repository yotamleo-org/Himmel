#!/usr/bin/env bash
# evidence: the chief moves a line in the database, a new process reads its rank, owner and reason after two feeds, and rollback returns that order to the file
# not-shown: the live store, identity checks and the Status page, which has its own Chromium journey
# verify: feature
# mutate: scripts/state/lines.mjs::switchOrder(verb, words[0], opts);
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/state/lines.mjs ] || fail "this revision has no order command"
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || exit 2
mkdir "$w/home" || exit 2
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state"
node scripts/state/himmel-state.mjs enable >/dev/null || exit 2
printf '%s\n' '{"order":"order.md"}' > "$w/work-import.json"
cat > "$w/order.md" <<'ORDER'
## In front: today
| # | What | Owner |
|---|---|---|
| 1 | Bind | desk |
## Behind: tomorrow
| # | What | Owner |
|---|---|---|
| 2 | Print | desk |
ORDER
cp "$w/order.md" "$w/initial" || exit 2
order() { node scripts/state/lines.mjs "$@"; }
order cutover "$w" --by first --owner desk > "$w/taken" || fail "cannot import the tables"
id="$(jq -er '.[1].id' "$w/taken")" || fail "missing second line"
order shift --front "$id" --owner printer --by first --why ready || fail "could not move the second line"
for turn in 1 2; do
    node scripts/state/import-work.mjs "$w" || fail "feed $turn failed"
done
cmp -s "$w/initial" "$w/order.md" || fail "file changed"
order show > "$w/order" || fail "cannot read the order"
jq -e --arg id "$id" 'length == 2 and (.[0] | .id == $id and .rank == 1 and .place == "front" and .owner == "printer" and .why == "ready")' "$w/order" || fail "wrong first line"
order rollback "$w" --by second > "$w/back" || fail "cannot export"
jq -es 'length == 2 and .[0] == .[1]' "$w/order" "$w/back" || fail "order changed on export"
grep -F '| 1 | Print |' "$w/order.md" || fail "moved line missing from file"
echo "EVIDENCE-CLAIM holds"
