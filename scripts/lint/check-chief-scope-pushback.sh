#!/usr/bin/env bash
set -uo pipefail

USAGE="usage: check-chief-scope-pushback.sh <operator-ask-file> <chief-reply-file>"

[ $# -eq 2 ] || { echo "$USAGE" >&2; exit 2; }
ask="$1"; reply="$2"
for f in "$ask" "$reply"; do
    [ -f "$f" ] || { echo "check-chief-scope-pushback: no such file: $f" >&2; exit 2; }
done

TRIGGER='(scope change|change (of|in) scope|change of plan|change the plan|pivot|new ask|instead of|switch(ing)? (to|over)|also (add|do|build|include)|while you.?re at it|drop (that|this)|expand (it|this|the))'

if ! LC_ALL=C grep -Eiq "$TRIGGER" "$ask"; then
    exit 0
fi

missing=""
for label in Cost Split; do
    LC_ALL=C grep -Eiq "^[[:space:]]*([-*][[:space:]]+)?${label}:[[:space:]]*[^[:space:]]" "$reply" || missing="$missing $label:"
done

if [ -n "$missing" ]; then
    echo "$reply: reply to a scope change lacks${missing} line (Cost: what stops, slips, grows; Split: ship what is done, file the rest)"
    exit 1
fi
exit 0
