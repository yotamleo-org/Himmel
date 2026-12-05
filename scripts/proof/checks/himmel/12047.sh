#!/usr/bin/env bash
# expires: 2026-12-14
# needs: station
since=2026-11-30
unlock=2026-12-07
now="$(date -u +%F)"
vdir="$PROOF_BUCKET/verdicts"
[ -d "$vdir" ] || { echo "no verdicts folder at $vdir"; exit 2; }
[[ "$now" < "$unlock" ]] && { echo "the week of verdicts after $since is not over: it ends $unlock, today is $now"; exit 2; }
all="$TMPDIR/verdict-lines.tsv"
: > "$all" || { echo "cannot write the verdict list"; exit 2; }
ref="$TMPDIR/since-1130"
TZ=UTC touch -t 202611300000 "$ref" || { echo "cannot make the reference file"; exit 2; }
unreadable=0
for f in "$vdir"/*/*.md; do
    [ -f "$f" ] || continue
    qid="${f%/*}"
    qid="${qid##*/}"
    rec="$(awk -v q="$qid" '
        /^written-at: / && w == "" { w = substr($0, 13); sub(/\r$/, "", w) }
        /^pr: [0-9]+\r?$/ && p == "" { p = $2; sub(/\r$/, "", p) }
        /^\*\*(NO-GO|GO)\*\* for head `[0-9a-f]{40}`\.?\r?$/ && v == "" {
            v = ($0 ~ /^\*\*NO-GO/) ? "NO-GO" : "GO"
            n = index($0, "`"); h = substr($0, n + 1, 40)
        }
        END { if (v != "" && p != "" && w != "") print v "\t" p "\t" h "\t" q "\t" w }
    ' "$f")" || { echo "cannot read the verdict $f"; exit 2; }
    if [ -n "$rec" ]; then
        printf '%s\n' "$rec" >> "$all" || { echo "cannot append to the verdict list"; exit 2; }
    elif [ "$f" -nt "$ref" ]; then
        unreadable=$((unreadable + 1))
        echo "no verdict line or no pr line to read in $f"
    fi
done
[ "$unreadable" -eq 0 ] || { echo "$unreadable verdict file(s) written since $since could not be read, so a NO-GO in them cannot be ruled out"; exit 2; }
awk -F '\t' -v since="$since" '$5 >= since' "$all" > "$all.win" || { echo "cannot filter the verdict list"; exit 2; }
all="$all.win"
total="$(wc -l < "$all" | tr -d ' ')"
[ "$total" -gt 0 ] || { echo "no verdict written since $since under $vdir"; exit 2; }
repeats="$TMPDIR/repeats.txt"
awk -F '\t' '$1 == "NO-GO" {
    k = $2 " " $3
    if (!((k SUBSEP $4) in seen)) { seen[k SUBSEP $4] = 1; n[k]++; who[k] = who[k] " " $4 }
} END { for (k in n) if (n[k] > 1) print "PR " k " NO-GO from" who[k] }' "$all" > "$repeats" || { echo "cannot count the NO-GO records"; exit 2; }
nogo="$(awk -F '\t' '$1 == "NO-GO"' "$all" | wc -l | tr -d ' ')"
echo "$total verdict records written since $since, $nogo of them NO-GO, read on $now"
if [ -s "$repeats" ]; then
    echo "repeat NO-GO at one head from more than one judge:"
    cat "$repeats"
    exit 1
fi
echo "no PR head holds a NO-GO from more than one judge"
exit 0
