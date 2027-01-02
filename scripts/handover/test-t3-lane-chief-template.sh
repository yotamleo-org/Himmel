#!/usr/bin/env bash
set -u
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" >/dev/null && pwd)"
TPL="$HERE/../../docs/handover/t3-lane-chief-brief-template.md"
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
  printf '%s\n' "$text" | tr '\r\n\t' '   ' | tr -s ' ' | grep -qiF "$phrase" || rc=$?
  [ "$rc" -eq 1 ]
}

check_route_line() {
  local line="$1" kind="" explain_out=""
  line="${line%$'\r'}"
  case "$line" in
    "ROUTE: "*) kind="$(printf '%s\n' "${line#ROUTE: }" | awk '{print $1}')" ;;
  esac
  [ "$line" = "ROUTE: chief-coordination" ] || return 1
  explain_out="$(node "$ROUTE_JS" explain "$kind" 2>/dev/null)" || return 1
  printf '%s\n' "$explain_out" | jq -e '.rows[0].family == "chief"' >/dev/null 2>&1
}

TPL_TEXT="$(cat "$TPL")"

for phrase in "core bypass" "spend the" "retry once" "blast radius outside the worktree" "do not push" "Never merge" "{{BUCKET}}"; do
  if check_forbidden "$TPL_TEXT" "$phrase"; then
    ok "template avoids '$phrase'"
  else
    bad "template avoids '$phrase'"
  fi
done

for needle in \
  "## Your role: operations, not judgement" \
  "delegate_task" \
  "go to the build once a cross-family critic passed" \
  "OPERATOR-ASK" \
  "reversing an operator ruling" \
  "marked for the operator to sign" \
  "merge-on-green.sh" \
  "chief-kit/go.sh" \
  "pull_request_list" \
  "as the worker's lane chief" \
  "{{STATE_DIR}}" \
  "LANE-IDLE"; do
  if grep -qF "$needle" "$TPL"; then ok "template carries '$needle'"; else bad "template carries '$needle'"; fi
done

tpl_flat="$(tr '\n' ' ' < "$TPL" | tr -s ' ')"
for needle in \
  "## Your shard" \
  "its workers, its capacity, its checkpoint" \
  "and its waiter" \
  "resumes this shard alone from that checkpoint" \
  "Escalate one step up only" \
  "main-fleet GO and the merge stay with the main chief" \
  "provider lane authority is retained" \
  "at 3 untransferred approvals pause new approvals"; do
  if grep -qF "$needle" <<< "$tpl_flat"; then
    ok "template shard clause '$needle'"
  else
    bad "template shard clause '$needle'"
  fi
done

cross_family_count="$(grep -cF "another model family than the author" "$TPL" || true)"
if [ "$cross_family_count" -ge 2 ]; then
  ok "cross-family wording covers both critic and judge ($cross_family_count matches)"
else
  bad "cross-family wording covers both critic and judge (got $cross_family_count, need >= 2)"
fi

first_line="$(head -n 1 "$TPL")"
if check_route_line "$first_line"; then
  ok "first line is valid chief ROUTE: chief-coordination"
else
  bad "first line is valid chief ROUTE: chief-coordination (got: '${first_line%$'\r'}')"
fi

if check_forbidden "$(printf 'Please do not\npush this branch.')" "do not push"; then
  bad "negative control: wrapped forbidden phrase rejected"
else
  ok "negative control: wrapped forbidden phrase rejected"
fi

if check_route_line "ROUTE: coordinator foo"; then
  bad "negative control: invalid ROUTE: coordinator rejected"
else
  ok "negative control: invalid ROUTE: coordinator rejected"
fi

if check_route_line "ROUTE: build"; then
  bad "negative control: non-chief ROUTE: build rejected"
else
  ok "negative control: non-chief ROUTE: build rejected"
fi

echo "PASS: $pass FAIL: $fail"
[ "$fail" -eq 0 ]
