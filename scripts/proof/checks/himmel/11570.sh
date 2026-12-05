#!/usr/bin/env bash
# expires: 2026-12-19
# needs: station
dir=.claude/commands
[ -d "$dir" ] || { echo "no $dir folder here: this is not a checkout of the repo"; exit 2; }
bad=0
good=0
for name in afk-shift check-ci clean clean_garden context-hop fork-resync graph-publish graph-refresh handover-flush handover-pr-open luna-backfill profile prose-audit; do
    file="$dir/$name.md"
    if [ ! -f "$file" ]; then
        echo "$name: no command file"
        bad=$((bad + 1))
        continue
    fi
    hint="$(awk 'NR == 1 { if ($0 != "---") exit; next } /^---[ \t]*$/ { closed = 1; exit } /^argument-hint:/ && h == "" { h = $0; sub(/^argument-hint:[ \t]*/, "", h) } END { if (closed) print h }' "$file")"
    case "$hint" in
        \"*\"|\'*\') good=$((good + 1)) ;;
        "") echo "$name: no argument-hint in its header"; bad=$((bad + 1)) ;;
        *) echo "$name: argument-hint is not a quoted value: $hint"; bad=$((bad + 1)) ;;
    esac
done
echo "$good of 13 commands carry a quoted argument-hint in a closed header (the static read of the hint a session shows)"
[ "$bad" -eq 0 ] || exit 1
exit 0
