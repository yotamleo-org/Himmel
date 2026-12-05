#!/usr/bin/env bash
# expires: 2026-12-20
# needs: station
want=ed544160103ecb5408d8ebdbe4de852eee1d10bb
owe=scripts/handover/chief-kit/owe.sh
all="$TMPDIR/owed-all.tsv"
open="$TMPDIR/owed-open.tsv"
bash "$owe" list --bucket "$PROOF_BUCKET" --all > "$all" || { echo "owe.sh list --all failed"; exit 2; }
bash "$owe" list --bucket "$PROOF_BUCKET" > "$open" || { echo "owe.sh list failed"; exit 2; }
row="$(awk -F '\t' '$1 == "o987"' "$all")"
[ -n "$row" ] || { echo "row o987 is not in the owed ledger"; exit 2; }
state="$(awk -F '\t' '$1 == "o987" { found = 1 } END { print found ? "open" : "closed" }' "$open")" || { echo "could not read the open rows"; exit 2; }
case "$state" in
    open) echo "row o987 is still open: it has no closing key to read"; exit 2 ;;
    closed) ;;
    *) echo "could not read the open rows"; exit 2 ;;
esac
key="$(printf '%s\n' "$row" | cut -f4)"
echo "owed view, row o987 (closed): key $key"
if [ "${#key}" -ge 7 ] && [ "${want#"$key"}" != "$want" ]; then
    echo "row o987 reads sha $key, the start of $want"
    exit 0
fi
if git cat-file -e "$want^{commit}" 2>/dev/null; then
    echo "sha $want is a commit here; owe.sh correct has not set it on row o987"
else
    echo "sha $want is not a commit in this checkout"
fi
exit 2
