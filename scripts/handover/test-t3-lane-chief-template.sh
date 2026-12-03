#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TPL="$HERE/../../docs/handover/t3-lane-chief-brief-template.md"
pass=0 fail=0
ok() { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }

if [ -r "$TPL" ]; then ok "template exists"; else bad "template exists"; echo "FAIL: $fail"; exit 1; fi

for phrase in "core bypass" "spend the" "retry once" "blast radius outside the worktree" "do not push" "Never merge"; do
  if grep -qiF "$phrase" "$TPL"; then bad "template avoids '$phrase'"; else ok "template avoids '$phrase'"; fi
done

for needle in "## Your role: operations, not judgement" "signing helper" "OPERATOR-ASK" "another model family than the author" "LANE-IDLE" "pull_request_list"; do
  if grep -qF "$needle" "$TPL"; then ok "template carries '$needle'"; else bad "template carries '$needle'"; fi
done

first_line="$(head -n 1 "$TPL")"
route_kind=""
case "$first_line" in
  "ROUTE: "*) route_kind="$(printf '%s\n' "${first_line#ROUTE: }" | awk '{print $1}')" ;;
esac
if [ -n "$route_kind" ] && [ "$first_line" = "ROUTE: $route_kind" ]; then
  ok "first line is a clean ROUTE: <kind> ($route_kind)"
else
  bad "first line is a clean ROUTE: <kind> (got: '$first_line')"
fi

ROUTE_JS="$HERE/../lanes/route.mjs"
if [ -n "$route_kind" ] && node "$ROUTE_JS" explain "$route_kind" >/dev/null 2>&1; then
  ok "ROUTE kind '$route_kind' is known to route.mjs"
else
  bad "ROUTE kind '$route_kind' is known to route.mjs"
fi

echo "PASS: $pass FAIL: $fail"
[ "$fail" -eq 0 ]
