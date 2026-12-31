#!/usr/bin/env bash
set -uo pipefail

USAGE="usage: check-chief-scope-pushback.sh <operator-ask-file> <chief-reply-file>"

[ $# -eq 2 ] || { echo "$USAGE" >&2; exit 2; }
ask="$1"; reply="$2"
for f in "$ask" "$reply"; do
    [ -f "$f" ] && [ -r "$f" ] || { echo "check-chief-scope-pushback: cannot read: $f" >&2; exit 2; }
done

STATUS_OPENER='^[[:space:]]*(how|what|where|when|why|who|status|is|are)([^a-z]|$)'
PROPOSAL_OPENER='^[[:space:]]*(how|what) (about|if)([^a-z]|$)'
TRIGGER='(scope change|change (of|in) scope|change of plan|change the plan|pivot|new ask|instead of|switch(ing)? (to|over)|also (add|do|build|include|fix)|(add|include|build|cover|handle|fix|support) [^.?!]* (too|as well)|while you.?re at it|drop (that|this)|expand (it|this|the))'

scanned="$(LC_ALL=C tr '[:upper:]' '[:lower:]' < "$ask" | LC_ALL=C sed -E "/$STATUS_OPENER/ { /$PROPOSAL_OPENER/! s/^[^.?!]*[.?!]?//; }")" || { echo "check-chief-scope-pushback: cannot scan: $ask" >&2; exit 2; }

LC_ALL=C grep -Eq "$TRIGGER" < <(printf '%s\n' "$scanned")
case $? in
    0) ;;
    1) exit 0 ;;
    *) echo "check-chief-scope-pushback: cannot scan: $ask" >&2; exit 2 ;;
esac

missing=""
for label in Cost Split; do
    LC_ALL=C grep -Eiq "^[[:space:]]*([-*][[:space:]]+)?${label}:[[:space:]]*[^[:space:]]" "$reply" || missing="$missing $label:"
done

if [ -n "$missing" ]; then
    echo "$reply: reply to a scope change lacks${missing} line (Cost: what stops, slips, grows; Split: ship what is done, file the rest)"
    exit 1
fi
exit 0
