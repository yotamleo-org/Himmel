#!/usr/bin/env bash
# expires: 2026-12-16
# needs: station
dir="$PROOF_BUCKET/specs/decisions"
[ -d "$dir" ] || { echo "no decisions folder at $dir"; exit 2; }
ref="$TMPDIR/since-1127"
TZ=UTC touch -t 202611270000 "$ref" || { echo "cannot make the reference file"; exit 2; }
valid=0
bad=0
names=""
for f in "$dir"/verbatim-decision-*-operator-*.txt; do
    [ -f "$f" ] && [ "$f" -nt "$ref" ] || continue
    state="$(awk '
        function norm(s) { s = tolower(s); gsub(/[ \t\r]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }
        NR == 1 { if ($0 !~ /^Question: ./) { skipped = 1; exit } ; inhead = 1; next }
        inhead && /^[ \t\r]*$/ { inhead = 0; next }
        inhead && /^Asked: ./ { next }
        inhead && /^Ask: ./ { asks++; next }
        inhead && /^Option: / { line = substr($0, 9); at = index(line, " = "); if (at > 1) { opts[++no] = norm(substr(line, 1, at - 1)); next } ; bad = 1; next }
        inhead { bad = 1; next }
        !inhead && !got && $0 !~ /^[ \t\r]*$/ { got = 1; ans = norm($0) }
        END {
            if (skipped || NR == 0) { print "skip"; exit }
            if (bad || asks < 1 || no < 2) { print "bad"; exit }
            if (!got) { print "pending"; exit }
            for (i = 1; i <= no; i++) if (opts[i] == ans) { print "valid"; exit }
            print "bad"
        }
    ' "$f")" || { echo "cannot read $f"; exit 2; }
    case "$state" in
        valid) valid=$((valid + 1)); [ "$valid" -gt 5 ] || names="$names ${f##*/}" ;;
        bad) bad=$((bad + 1)); echo "malformed question record: ${f##*/}" ;;
    esac
done
echo "$valid valid short-answer record(s), $bad malformed under $dir since 2026-11-27"
[ "$bad" -eq 0 ] || exit 1
[ "$valid" -gt 0 ] || { echo "no answered question record (an answer equal to a listed option) yet"; exit 2; }
echo "first records:$names"
exit 0
