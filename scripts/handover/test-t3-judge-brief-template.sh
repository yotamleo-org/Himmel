#!/usr/bin/env bash
set -u
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" >/dev/null && pwd)"
TPL="$HERE/../../docs/handover/t3-judge-brief-template.md"
ROUTE_JS="$HERE/../lanes/route.mjs"
. "$HERE/../lib/prim.sh" || exit 1
work=$(tmpdir) || exit 1
trap 'rm -rf "$work"' EXIT
export HOME="$work" HIMMEL_POLICY_FOLLOWS_HOME=1
pass=0 fail=0
ok() { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }

if [ -r "$TPL" ]; then ok "template exists"; else bad "template exists"; echo "FAIL: $fail"; exit 1; fi

check_forbidden() {
  local text="$1" phrase="$2" rc=0
  printf '%s\n' "$text" | tr '\r\n\t' '   ' | tr -s ' ' | grep -iF "$phrase" >/dev/null || rc=$?
  [ "$rc" -eq 1 ]
}

check_route_line() {
  local line="$1" kind="" explain_out=""
  line="${line%$'\r'}"
  [ "$line" = "ROUTE: judge {{PHASE}} {{DELTA_CLASS}} {{HEAD}}" ] || return 1
  kind="$(printf '%s\n' "${line#ROUTE: }" | awk '{print $1}')"
  [ "$kind" = "judge" ] || return 1
  explain_out="$(node "$ROUTE_JS" explain "$kind" 2>/dev/null)" || return 1
  printf '%s\n' "$explain_out" | jq -e '.rows[0].family == "judge"' >/dev/null 2>&1
}

TPL_TEXT="$(cat "$TPL")"

for phrase in "core bypass" "spend the" "retry once" "blast radius outside the worktree" "{{BUCKET}}"; do
  if check_forbidden "$TPL_TEXT" "$phrase"; then
    ok "template avoids '$phrase'"
  else
    bad "template avoids '$phrase'"
  fi
done

for needle in \
  "ROUTE: judge {{PHASE}} {{DELTA_CLASS}} {{HEAD}}" \
  "Blind, not thin" \
  "another model family than the PR author" \
  "launch-record.sh" \
  "verify-judge-route.mjs" \
  "ceiling-lookup.sh" \
  "judge-dir.sh\" --t3" \
  "write-verdict.sh" \
  "--thread-id" \
  "--provider" \
  "--route-id" \
  "## Ticket coverage" \
  "**The proof:**" \
  "impacted-suites.sh" \
  "{{STATE_DIR}}" \
  "t3_thread_send"; do
  if grep -qF -- "$needle" "$TPL"; then ok "template carries '$needle'"; else bad "template carries '$needle'"; fi
done

first_line="$(head -n 1 "$TPL")"
if check_route_line "$first_line"; then
  ok "first line is valid judge ROUTE line"
else
  bad "first line is valid judge ROUTE line (got: '${first_line%$'\r'}')"
fi
if ! check_route_line "ROUTE: judge"; then
  ok "negative control: truncated 'ROUTE: judge' is rejected"
else
  bad "negative control: truncated 'ROUTE: judge' was accepted"
fi

if check_forbidden "$(printf 'Please do not\nuse {{BUCKET}}.')" "{{BUCKET}}"; then
  bad "negative control: stale {{BUCKET}} rejected"
else
  ok "negative control: stale {{BUCKET}} rejected"
fi

if check_route_line "ROUTE: build"; then
  bad "negative control: non-judge ROUTE: build rejected"
else
  ok "negative control: non-judge ROUTE: build rejected"
fi

if check_route_line "ROUTE: unknown-kind"; then
  bad "negative control: unknown ROUTE kind rejected"
else
  ok "negative control: unknown ROUTE kind rejected"
fi

echo "PASS: $pass FAIL: $fail"
[ "$fail" -eq 0 ]
