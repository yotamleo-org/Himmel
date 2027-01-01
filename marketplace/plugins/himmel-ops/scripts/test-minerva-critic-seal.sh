#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016 # cond && pass || fail: pass and fail always return 0; the fixtures hold literal backticks and the prose holds <placeholders>
# Tests that minerva seals each critic return to the bytes the critic read.
# Usage: bash marketplace/plugins/himmel-ops/scripts/test-minerva-critic-seal.sh
# Exit: 0 all rows pass, 1 a row failed, 2 a missing tool (bun, git, jq, node, python3).
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY CLAUDE_PLUGIN_ROOT

REPO_ROOT="$(cd "$(dirname "$0")/../../../.." && pwd -P)"
SKILL="$REPO_ROOT/marketplace/plugins/himmel-ops/skills/minerva/SKILL.md"
CHOKE_HOOK="$REPO_ROOT/scripts/hooks/block-chokepoint-env-prefix.sh"
LITERAL_HOOK="$REPO_ROOT/scripts/hooks/guard-pr-check-literal.sh"
SETTINGS_HOOK="$REPO_ROOT/scripts/hooks/block-edit-live-settings.sh"
ROUTE="$REPO_ROOT/scripts/telegram/chief-route.ts"
GEN="$REPO_ROOT/scripts/telegram/spec-page-gen.py"
SEALSH="$REPO_ROOT/scripts/handover/critic-seal.sh"

for tool in bun git jq node python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "FATAL: $tool is needed"; exit 2; }
done
[ -f "$SKILL" ] || { echo "FATAL: $SKILL not found"; exit 2; }

PASS=0 FAIL=0
pass() { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        got: %s\n' "$2"; FAIL=$((FAIL+1)); }
has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1" "$3" ;; esac; }
lacks() { case "$3" in *"$2"*) fail "$1" "$3" ;; *) pass "$1" ;; esac; }

T="$(mktemp -d "${TMPDIR:-/tmp}/minerva-critic-seal.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT

sha() { sha256sum "$1" | cut -d' ' -f1; }
g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main -c commit.gpgsign=false "$@"; }

site_text() { awk -v n="$1" '
  /# >>> himmel resolver/ { c++; if (c == n) f = 1 }
  f && g { print; exit }
  f { print }
  f && /# <<< himmel resolver/ { g = 1 }' "$SKILL"; }
BLOCK="$(site_text 2)"
line_of() { grep -m1 "^[[:space:]]*$1" "$SKILL" | sed 's/^[[:space:]]*//'; }
CORELINE="$(line_of 'node <himmel>/scripts/jira/dist/index.js release core-check')"
GENLINE="$(line_of 'python3 -I <himmel>/scripts/telegram/spec-page-gen.py')"
SEALLINE="$(line_of 'bash <himmel>/scripts/handover/critic-seal.sh')"

P_PATHS="<the build's paths>"
P_SPECBASE='<spec-file minus .md>'
P_FILE='<file under review>'
PATHS='marketplace/plugins/himmel-ops/skills/minerva/SKILL.md,marketplace/plugins/himmel-ops/.claude-plugin/plugin.json,marketplace/plugins/himmel-ops/scripts/test-minerva-critic-seal.sh,docs/handover/chief-sections/telegram-files.md'
fill() {
  local t="$1"
  t="${t//'<himmel>'/$2}"; t="${t//"$P_PATHS"/$PATHS}"; t="${t//'<ticket>'/KEY-1}"
  t="${t//"$P_SPECBASE"/${3%.md}}"; t="${t//'<spec-file>'/$3}"
  t="${t//'<verdict-file>'/$4}"; t="${t//"$P_FILE"/$5}"; t="${t//'<sha the critic quoted>'/$6}"
  printf '%s' "$t"
}

newfix() {
  F="$T/$1"; S="$F/specs"; BR="$F/bridge"
  SPEC="$S/designs/ACME-1-x.md"; HTML="$S/designs/ACME-1-x.html"; PLAN="$S/plans/ACME-1-x.md"
  mkdir -p "$S/designs" "$S/plans" "$S/decisions" "$BR"
  printf '# Fixture spec\n\n## Diagrams\n\n```svg\n<svg viewBox="0 0 10 10" xmlns="http://www.w3.org/2000/svg"><rect x="1" y="1" width="8" height="8"/></svg>\n```\n\n## After\n\nText after the diagram.\n' > "$SPEC"
  printf '# Fixture plan\n\n## Task 1\n\nDo it.\n' > "$PLAN"
}
gen_page() {
  if [ "${1:-}" != direct ] && [ -n "$GENLINE" ]; then
    bash -c "$(fill "$GENLINE" "$REPO_ROOT" "$SPEC" "" "" "")" >/dev/null 2>&1
  else
    python3 -I "$GEN" "$SPEC" "$HTML" >/dev/null 2>&1
  fi
}
ret() {
  local file="$1" verdict="$2" name; shift 2; name="$(basename "$file")"
  { echo "Canned critic return for $name."; [ -z "${RET_EXTRA:-}" ] || echo "$RET_EXTRA"; while [ $# -ge 2 ]; do printf 'READ-SHA256 %s %s\n' "$1" "$2"; shift 2; done; printf '\n%s\n' "$verdict"; } > "$file"
}
retspec() { QS_MD="$(sha "$SPEC")"; QS_HTML="$(sha "$HTML")"; ret "$SPEC.critic-spec-r$1.md" "$2" "$QS_MD" "$SPEC" "$QS_HTML" "$HTML"; }
retplan() { QP_PLAN="$(sha "$PLAN")"; QP_SPEC="$(sha "$SPEC")"; ret "$SPEC.critic-plan-r$1.md" "$2" "$QP_PLAN" "$PLAN" "$QP_SPEC" "$SPEC"; }
stub() { printf 'Earlier round.\n\n%s\n' "$2" > "$SPEC.critic-$1.md"; }
NO_SEAL_COMMAND=127
seedfix() { [ -f "$S/ledgers/spec-rounds/manifest.json" ] || bun "$ROUTE" round-seed --all "$S" >/dev/null 2>&1 || echo "seedfix: round-seed failed in $S" >&2; }
seal1() {
  seedfix
  if [ "${DIRECT:-}" = 1 ]; then SEALOUT="$(bash "$SEALSH" "$1" "$2" "$3" 2>&1)"; SEALRC=$?
  elif [ -z "$SEALLINE" ]; then SEALOUT="no seal command in SKILL.md"; SEALRC=$NO_SEAL_COMMAND
  else SEALOUT="$(bash -c "$(fill "$SEALLINE" "$REPO_ROOT" "$SPEC" "$1" "$2" "$3")" 2>&1)"; SEALRC=$?
  fi
}
sealspec() { seal1 "$SPEC.critic-spec-r$1.md" "$SPEC" "$QS_MD"; seal1 "$SPEC.critic-spec-r$1.md" "$HTML" "$QS_HTML"; }
sealplan() { seal1 "$SPEC.critic-plan-r$1.md" "$PLAN" "$QP_PLAN"; seal1 "$SPEC.critic-plan-r$1.md" "$SPEC" "$QP_SPEC"; }
send() {
  seedfix
  SOUT="$(BRIDGE_ROOT="$BR" bun "$ROUTE" send-file --sign 1 "$1" 2>&1)"; SRC=$?
  QUEUED=""; [ "$SRC" -eq 0 ] && QUEUED="${SOUT##*queued }"
}
accepted() { send "$2"; [ "$SRC" -eq 0 ] && pass "$1" || fail "$1" "$SOUT"; }
refused() { send "$2"; if [ "$SRC" -ne 0 ]; then has "$1" "$3" "$SOUT"; else fail "$1" "accepted: $SOUT"; fi; }

echo "== a: the seal step leaves one CONTENT-SHA256 line per file, above the verdict line =="
newfix a; gen_page; retspec 1 "SPEC CLEAN"; retplan 1 "PLAN CLEAN"
if [ -z "$SEALLINE" ]; then fail "a: the seal command is in SKILL.md (a bash line starting bash <himmel>/scripts/handover/critic-seal.sh)"; else
  sealspec 1; [ "$SEALRC" -eq 0 ] || fail "a: sealing the spec return" "$SEALOUT"
  sealplan 1; [ "$SEALRC" -eq 0 ] || fail "a: sealing the plan return" "$SEALOUT"
  for r in "$SPEC.critic-spec-r1.md" "$SPEC.critic-plan-r1.md"; do
    n="$(grep -c '^CONTENT-SHA256 ' "$r")"; tail2="$(grep -v '^$' "$r" | tail -n 2 | head -n 1)"; last="$(grep -v '^$' "$r" | tail -n 1)"
    [ "$n" = 2 ] && pass "a: $(basename "$r") has one seal per file" || fail "a: $(basename "$r") has one seal per file" "$n lines"
    case "$tail2:$last" in CONTENT-SHA256\ *:*CLEAN) pass "a: the seals sit just above the verdict line of $(basename "$r")" ;; *) fail "a: the seals sit just above the verdict line of $(basename "$r")" "$tail2 / $last" ;; esac
  done
fi

echo "== b: send-file accepts the .md and the generated .html with no hand seal =="
newfix b; gen_page; retspec 1 "SPEC CLEAN"; retplan 1 "PLAN CLEAN"
[ -n "$GENLINE" ] && pass "b: the generator line is in SKILL.md" || fail "b: the generator line is in SKILL.md (a bash line starting python3 -I <himmel>/scripts/telegram/spec-page-gen.py)"
[ -n "$SEALLINE" ] && { sealspec 1; sealplan 1; } || fail "b: the seal command is in SKILL.md"
accepted "b: the .md is accepted" "$SPEC"
accepted "b: the generated .html is accepted" "$HTML"
[ -n "$QUEUED" ] && [ -f "$QUEUED" ] && pass "b: the fixture outbox holds the page" || fail "b: the fixture outbox holds the page" "${QUEUED:-nothing queued}"

echo "== c: a byte added after the seal is refused, naming the change =="
newfix c; gen_page; retspec 1 "SPEC CLEAN"; retplan 1 "PLAN CLEAN"
[ -n "$SEALLINE" ] && { sealspec 1; sealplan 1; } || fail "c: the seal command is in SKILL.md"
printf 'x' >> "$SPEC"
refused "c: the edited spec is refused, with the hash mismatch message" "$SPEC" "changed since"

echo "== d: control, a return from before this change is refused for having no seal =="
newfix d; gen_page direct; retspec 1 "SPEC CLEAN"; retplan 1 "PLAN CLEAN"
refused "d: no seal line is refused as such, not as a missing plan critic" "$HTML" "has no CONTENT-SHA256"

echo "== e: each extracted text is allowed by both hooks; the refused shapes are denied =="
newfix e
hook() {
  local payload; payload="$(jq -cn --arg c "$2" --arg d "$REPO_ROOT" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')"
  HOUT="$(printf '%s' "$payload" | env -u ENV_PREFIX_GUARD_OK -u CHOKEPOINT_REGISTRY bash "$1" 2>"$T/herr")"; HRC=$?; HERR="$(cat "$T/herr")"
  HDEC="$(printf '%s' "$HOUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null || true)"
}
allow() { hook "$2" "$3"; [ "$HRC" -eq 0 ] && [ "$HDEC" != deny ] && pass "$1" || fail "$1" "rc=$HRC decision=$HDEC $HERR"; }
deny() { hook "$2" "$3"; [ "$HRC" -eq 2 ] && pass "$1" || fail "$1" "rc=$HRC decision=$HDEC ${HERR%%$'\n'*}"; }
ESEAL="$(printf '%064d' 0)"
SITE1="$(site_text 1)"; SITE2="$(site_text 2)"; SITE3="$(site_text 3)"
if [ -z "$SITE1" ] || [ -z "$SITE2" ] || [ -z "$SITE3" ] || [ -z "$CORELINE" ] || [ -z "$GENLINE" ] || [ -z "$SEALLINE" ]; then
  fail "e: all six texts are in SKILL.md" "site1=${#SITE1} site2=${#SITE2} site3=${#SITE3} core=${#CORELINE} gen=${#GENLINE} seal=${#SEALLINE} bytes"
else
  for h in "$CHOKE_HOOK" "$LITERAL_HOOK" "$SETTINGS_HOOK"; do
    allow "e: the Mode site text is allowed by $(basename "$h")" "$h" "$SITE1"
    allow "e: the seal site text is allowed by $(basename "$h")" "$h" "$SITE2"
    allow "e: the Terminal site text is allowed by $(basename "$h")" "$h" "$SITE3"
  done
  for h in "$CHOKE_HOOK" "$LITERAL_HOOK"; do
    allow "e: the core-check command is allowed by $(basename "$h")" "$h" "$(fill "$CORELINE" "$REPO_ROOT" "$SPEC" "" "" "")"
    allow "e: the generator line is allowed by $(basename "$h")" "$h" "$(fill "$GENLINE" "$REPO_ROOT" "$SPEC" "" "" "")"
    allow "e: the seal command is allowed by $(basename "$h")" "$h" "$(fill "$SEALLINE" "$REPO_ROOT" "$SPEC" "$SPEC.critic-spec-r1.md" "$SPEC" "$ESEAL")"
  done
  R4='A="$(node <himmel>/scripts/jira/dist/index.js release core-check --paths <the build'\''s paths> --key <ticket> --core-paths <himmel>/scripts/ci/core-paths.txt 2>&1)"; case "$A" in "NOT-CORE "*) echo "no page: $A" ;; *) echo "page: $A" ;; esac'
  LOOP='H=""; for H in "${HIMMEL_REPO:-}" "$(git rev-parse --show-toplevel 2>/dev/null)" "$HOME/Documents/github/himmel"; do
  [ -f "$H/scripts/handover/critic-seal.sh" ] && { echo "$H"; break; }
done'
  deny "e: the seal by a variable path is denied by the second hook" "$LITERAL_HOOK" "bash \"\$R/scripts/handover/critic-seal.sh\" /s/v /s/x.md $ESEAL"
  deny "e: an env prefix on merge-on-green is denied by the first hook" "$CHOKE_HOOK" "ARMAUTOMERGE=1 bash scripts/handover/merge-on-green.sh"
  deny "e: the r4 decision line is denied by the second hook" "$LITERAL_HOOK" "$(fill "$R4" "$REPO_ROOT" "$SPEC" "" "" "")"
  deny "e: the refused loop is denied by the second hook" "$LITERAL_HOOK" "$LOOP"
fi

echo "== f: the prose carries the steps =="
flat() { tr '\n' ' ' | tr -s ' '; }
STAGE2="$(awk '/^## Stage 2/{f=1;next} /^## /{f=0} f' "$SKILL" | flat)"
STAGE4="$(awk '/^## Stage 4/{f=1;next} /^## /{f=0} f' "$SKILL" | flat)"
for w in 'READ-SHA256' 'bash <himmel>/scripts/handover/critic-seal.sh' 'exactly `NOT-CORE <ticket>`' 'a refused command' 'as an `svg` fence under' 'give the critic no hash yourself' 'write that line by hand'; do
  case "$STAGE2" in *"$w"*) pass "f: Stage 2 holds: $w" ;; *) fail "f: Stage 2 holds: $w" ;; esac
done
for w in 'critic-seal.sh' 'minerva-trace-lint.sh'; do
  case "$STAGE4" in *"$w"*) pass "f: Stage 4 names $w" ;; *) fail "f: Stage 4 names $w" ;; esac
done
for w in 'sign-shape' '--lint'; do
  case "$STAGE2" in *"$w"*) pass "f: Stage 2 holds: $w" ;; *) fail "f: Stage 2 holds: $w" ;; esac
done
w='sign-shape <spec> --plan <plan> --lint'
case "$STAGE4" in *"$w"*) pass "f: Stage 4 names $w" ;; *) fail "f: Stage 4 names $w" ;; esac
for w in 'critic writes its return to the verdict file itself' 'hands back only the verdict file path, its `READ-SHA256` lines and its verdict line' 'never copy the return into your own context to save it'; do
  case "$STAGE2" in *"$w"*) pass "f: Stage 2 holds: $w" ;; *) fail "f: Stage 2 holds: $w" ;; esac
done
w="write the critic's return verbatim"
case "$STAGE2" in *"$w"*) fail "f: Stage 2 no longer has the writer copy the return: $w" ;; *) pass "f: Stage 2 no longer has the writer copy the return" ;; esac
w='the plan critic writes its return itself'
case "$STAGE4" in *"$w"*) pass "f: Stage 4 holds: $w" ;; *) fail "f: Stage 4 holds: $w" ;; esac
TERMINAL="$(awk '/^## Terminal/{f=1;next} /^## /{f=0} f' "$SKILL" | flat)"
for w in 'sign-check' 'READY-TO-SIGN'; do
  case "$TERMINAL" in *"$w"*) pass "f: Terminal holds: $w" ;; *) fail "f: Terminal holds: $w" ;; esac
done
BRIEF="$(flat < "$REPO_ROOT/docs/handover/worker-brief-template.md")"
for w in 'sign-shape' '--lint' 'sign-check' 'READY-TO-SIGN spec='; do
  case "$BRIEF" in *"$w"*) pass "f: the brief template holds: $w" ;; *) fail "f: the brief template holds: $w" ;; esac
done

echo "== g: a return with no quoted sha is refused and the file is unchanged =="
newfix g; gen_page; QS_MD="$(sha "$SPEC")"; QS_HTML="$(sha "$HTML")"
ret "$SPEC.critic-spec-r1.md" "SPEC CLEAN"
cp "$SPEC.critic-spec-r1.md" "$T/g-before"
seal1 "$SPEC.critic-spec-r1.md" "$SPEC" "$QS_MD"
if [ "$SEALRC" -eq "$NO_SEAL_COMMAND" ]; then fail "g: the seal command is in SKILL.md"; else
  [ "$SEALRC" -ne 0 ] && pass "g: the seal step is refused" || fail "g: the seal step is refused" "rc=$SEALRC"
  has "g: the refusal says the return does not quote it" "does not quote" "$SEALOUT"
fi
cmp -s "$T/g-before" "$SPEC.critic-spec-r1.md" && pass "g: the return is unchanged" || fail "g: the return is unchanged"

echo "== h: control, a partial seal passes for the file sealed (the ceiling) =="
newfix h; gen_page direct; retspec 1 "SPEC CLEAN"; retplan 1 "PLAN CLEAN"
DIRECT=1 seal1 "$SPEC.critic-spec-r1.md" "$SPEC" "$QS_MD"
DIRECT=1 seal1 "$SPEC.critic-plan-r1.md" "$PLAN" "$QP_PLAN"
accepted "h: the .md is accepted" "$SPEC"
accepted "h: the plan is accepted" "$PLAN"
refused "h: the .html, sealed by no critic, is refused" "$HTML" "has no seal for the bytes"

echo "== i: the checkout block prints HIMMEL_REPO's checkout, or stops with the hint, whatever the cwd or HOME =="
PRIM="$T/prim"; WT="$T/wt"; OUT="$T/outside"; HOMEFX="$T/home"; EMPTYHOME="$T/emptyhome"; TMPCO="$T/tmpco"
mkdir -p "$PRIM/scripts/lib" "$PRIM/scripts/ci" "$OUT" "$HOMEFX/Documents/github/himmel/scripts/lib" "$EMPTYHOME" "$TMPCO/scripts/lib"
: > "$PRIM/scripts/lib/initiative-workers.sh"; echo 'x' > "$PRIM/scripts/ci/core-paths.txt"; : > "$HOMEFX/Documents/github/himmel/scripts/lib/initiative-workers.sh"; : > "$TMPCO/scripts/lib/initiative-workers.sh"
g init -q "$PRIM"; g -C "$PRIM" add -A; g -C "$PRIM" commit -qm base; g -C "$PRIM" worktree add -q -b wt "$WT"
blockrun() {
  ( cd "$1" && GIT_CEILING_DIRECTORIES="$T" HOME="$2" env -u HIMMEL_REPO ${3:+HIMMEL_REPO="$3"} bash -c "$BLOCK" 2>/dev/null )
}
blockfull() {
  ( cd "$1" && GIT_CEILING_DIRECTORIES="$T" HOME="$2" env -u HIMMEL_REPO ${3:+HIMMEL_REPO="$3"} bash -c "$BLOCK" >"$T/bout" 2>"$T/berr" ); BRC=$?
  BOUT="$(cat "$T/bout")"; BERR="$(cat "$T/berr")"
}
stops() {
  blockfull "$2" "$3"
  if [ "$BRC" -eq 1 ] && [ -z "$BOUT" ]; then has "$1" "minerva: HIMMEL_REPO is unset" "$BERR"; else fail "$1" "rc=$BRC stdout=$BOUT"; fi
}
if [ -z "$BLOCK" ]; then fail "i: the checkout block is in SKILL.md (markers # >>> / # <<< himmel resolver)"; else
  [ "$(blockrun "$OUT" "$EMPTYHOME" "$PRIM")" = "$PRIM" ] && pass "i: HIMMEL_REPO set: the primary" || fail "i: HIMMEL_REPO set: the primary" "$(blockrun "$OUT" "$EMPTYHOME" "$PRIM")"
  [ "$(blockrun "$OUT" "$EMPTYHOME" "$TMPCO")" = "$TMPCO" ] && pass "i: HIMMEL_REPO set to a temp checkout, cwd outside: that path" || fail "i: HIMMEL_REPO set to a temp checkout, cwd outside: that path" "$(blockrun "$OUT" "$EMPTYHOME" "$TMPCO")"
  stops "i: unset, in the primary: rc 1, the hint, no stdout" "$PRIM" "$EMPTYHOME"
  stops "i: unset, in a worktree: rc 1, the hint, no stdout" "$WT" "$EMPTYHOME"
  stops "i: unset, outside any checkout, HOME holds one: rc 1, the hint, no stdout" "$OUT" "$HOMEFX"
  stops "i: no checkout anywhere: rc 1, the hint, no stdout" "$OUT" "$EMPTYHOME"
fi

echo "== j: at the cap =="
newfix j; gen_page; for r in 1 2 3 4; do stub spec-r$r "SPEC FINDINGS 1"; done; retspec 5 "SPEC FINDINGS 1"
if [ -z "$SEALLINE" ]; then fail "j: the seal command is in SKILL.md"; else
  sealspec 5
  refused "j: spec r5 FINDINGS, no plan critic file: refused" "$HTML" "no plan critic file"
  retplan 1 "PLAN FINDINGS 1"; sealplan 1
  refused "j: plan r1 FINDINGS: refused" "$HTML" "not 'PLAN CLEAN'"
  retplan 2 "PLAN CLEAN"; sealplan 2
  accepted "j: plan r2 CLEAN: accepted" "$HTML"
  has "j: it opens with the findings block" 'open-findings' "$(cat "$QUEUED" 2>/dev/null)"
  retplan 3 "PLAN CLEAN"; sealplan 3; retplan 4 "PLAN CLEAN"; sealplan 4
  retplan 5 "PLAN FINDINGS 1"; sealplan 5
  accepted "j: plan r5 FINDINGS: accepted" "$HTML"
  newfix j2; gen_page; for r in 1 2 3 4; do stub spec-r$r "SPEC FINDINGS 1"; done; retspec 5 "SPEC CLEAN"; sealspec 5; retplan 1 "PLAN CLEAN"; sealplan 1
  accepted "j: spec r5 CLEAN: accepted" "$HTML"
  lacks "j: with no findings block" 'open-findings' "$(cat "$QUEUED" 2>/dev/null)"
fi

echo "== k: an edited spec, the plan critic's seal, and operator records =="
newfix k; gen_page; retspec 1 "SPEC CLEAN"; retplan 1 "PLAN CLEAN"
if [ -z "$SEALLINE" ]; then fail "k: the seal command is in SKILL.md"; else
  sealspec 1; sealplan 1
  printf '\nAn edit.\n' >> "$SPEC"; gen_page; retspec 2 "SPEC CLEAN"; sealspec 2
  refused "k: the spec critic re-read it, the plan critic's seal holds: refused naming the plan critic" "$HTML" "changed since the plan critic read it"
  ret "$SPEC.critic-plan-r1.md" "PLAN CLEAN" "$QP_PLAN" "$PLAN"; seal1 "$SPEC.critic-plan-r1.md" "$PLAN" "$QP_PLAN"
  accepted "k: no spec seal on the plan return: accepted (the ceiling)" "$HTML"
  newfix k2; gen_page; for r in 1 2 3 4; do stub spec-r$r "SPEC FINDINGS 1"; done; retspec 5 "SPEC CLEAN"; sealspec 5
  stub plan-r1 "PLAN FINDINGS 1"; retplan 2 "PLAN CLEAN"; sealplan 2
  cp "$SPEC" "$T/k-spec-bytes"
  accepted "k: at the cap, unedited: accepted" "$HTML"
  printf 'x' >> "$SPEC"
  refused "k: at the cap, an edit: refused" "$HTML" "changed since the spec critic read it"
  cp "$T/k-spec-bytes" "$SPEC"
  accepted "k: the sealed bytes put back: accepted" "$HTML"
  newfix k3; gen_page; for r in 1 2 3 4; do stub spec-r$r "SPEC FINDINGS 1"; stub plan-r$r "PLAN FINDINGS 1"; done
  seedfix
  retspec 5 "SPEC FINDINGS 1"; sealspec 5; retplan 5 "PLAN FINDINGS 1"; sealplan 5
  FIXKEY="$(basename "$SPEC")"; FIXKEY="${FIXKEY%-x.md}"
  RET_EXTRA="$(bun "$ROUTE" closure-pack "$FIXKEY" spec --specs "$S" | sed -n -e 1p -e "s/^NAMED-CHECK /NAMED-FIXED /p")" retspec 6 "SPEC CLEAN"; sealspec 6
  [ "$SEALRC" -eq 0 ] && pass "k: round 6 after a blocking round 5: the spec return is sealed with no record" || fail "k: round 6 after a blocking round 5: the spec return is sealed with no record" "$SEALOUT"
  RET_EXTRA="$(bun "$ROUTE" closure-pack "$FIXKEY" plan --specs "$S" | sed -n -e 1p -e "s/^NAMED-CHECK /NAMED-FIXED /p")" retplan 6 "PLAN CLEAN"; sealplan 6; [ "$SEALRC" -eq 0 ] && pass "k: the plan critic's round 6 is sealed too" || fail "k: the plan critic's round 6 is sealed too" "$SEALOUT"
  accepted "k: both critics at r6: accepted" "$HTML"
  printf 'decision 7\n' > "$SPEC.operator-round-r7.md"; printf 'verbatim\n' > "$S/decisions/verbatim-decision-7-x.txt"
  retspec 7 "SPEC CLEAN"; sealspec 7
  [ "$SEALRC" -ne 0 ] && has "k: round 7 with an operator-round file: the seal is refused, naming the record it needs" "ACME-1 writer round 7 needs a round-critical record with the operator's words" "$SEALOUT" || fail "k: round 7 with an operator-round file: the seal is refused" "$SEALOUT"
fi

echo "== l: the core-check command reaches the primary's CLI from a worktree =="
CANNED="$T/canned.txt"; mkdir -p "$PRIM/scripts/jira/dist"
printf 'process.stdout.write(require("fs").readFileSync(%s, "utf8"));\n' "$(printf '%s' "$CANNED" | jq -Rs .)" > "$PRIM/scripts/jira/dist/index.js"
if [ -z "$BLOCK" ] || [ -z "$CORELINE" ]; then fail "l: the checkout block and the core-check command are in SKILL.md"; else
  lrun() { ( cd "$WT" && GIT_CEILING_DIRECTORIES="$T" HOME="$EMPTYHOME" env -u HIMMEL_REPO bash -c "$(fill "$CORELINE" "$(blockrun "$WT" "$EMPTYHOME" "$PRIM")" "$SPEC" "" "" "")" 2>&1 ); }
  for ans in CORE UNKNOWN REVIEW BYPASS NOT-CORE; do
    printf 'a line before the answer\n%s KEY-1 some/path\n' "$ans" > "$CANNED"
    got="$(lrun)"; [ "${got##*$'\n'}" = "$ans KEY-1 some/path" ] && pass "l: $ans is the last output line" || fail "l: $ans is the last output line" "$got"
  done
  rm -f "$PRIM/scripts/jira/dist/index.js"; printf 'NOT-CORE KEY-1\n' > "$CANNED"
  got="$(lrun)"
  has "l: with the fake removed, node's module error" "Cannot find module" "$got"
  lacks "l: with the fake removed, no NOT-CORE answer" "NOT-CORE KEY-1" "$got"
fi

echo "== m: foreign repo runs Minerva's moved helpers with chief-kit and cr absent =="
MFGN="$T/foreign-repo"; HFX="$T/himmel-no-old"; PCACHE="$T/plugin-cache"
mkdir -p "$MFGN/specs/design" "$HFX/scripts/handover" "$PCACHE"
cp "$REPO_ROOT/scripts/handover/critic-seal.sh" "$REPO_ROOT/scripts/handover/critic-policy.ts" "$REPO_ROOT/scripts/handover/critic-findings.py" "$HFX/scripts/handover/"
for sub in lib telegram lanes jira; do
  ln -s "$REPO_ROOT/scripts/$sub" "$HFX/scripts/$sub"
done
[ -e "$REPO_ROOT/node_modules" ] && ln -s "$REPO_ROOT/node_modules" "$HFX/node_modules"
[ -f "$REPO_ROOT/package.json" ] && ln -s "$REPO_ROOT/package.json" "$HFX/package.json"
cp "$REPO_ROOT/marketplace/plugins/himmel-ops/scripts/minerva-spec-gate.sh" "$PCACHE/minerva-spec-gate.sh"
[ ! -e "$HFX/scripts/handover/chief-kit" ] && [ ! -e "$HFX/scripts/cr" ] && pass "m: fixture checkout omits scripts/handover/chief-kit and scripts/cr" || fail "m: fixture checkout omits old folders"
MSPEC="$MFGN/specs/design/ACME-1-foreign.md"
{
  printf -- '---\ntickets: ACME-1\n---\n'
  cat "$REPO_ROOT/marketplace/plugins/himmel-ops/scripts/fixtures/minerva-readiness/spec.md"
  printf '\n## Invariants\n\nnone\n'
} > "$MSPEC"
cp "$REPO_ROOT/marketplace/plugins/himmel-ops/scripts/fixtures/minerva-readiness/estimate.json" "$MFGN/specs/design/estimate.json"
g init -q "$MFGN"; g -C "$MFGN" add -A; g -C "$MFGN" commit -qm init
MHEAD="$(g -C "$MFGN" rev-parse HEAD)"
bun "$HFX/scripts/telegram/chief-route.ts" round-seed --all "$MFGN/specs" >/dev/null 2>&1 || fail "m: round-seed foreign specs"
MSHA="$(sha "$MSPEC")"
MREQ="$MFGN/request.json"
jq -cn --arg sp "$MSPEC" --arg sr "$MFGN" --arg sh "$MHEAD" --arg hs "$MSHA" \
  '{schema:1,operation_id:"foreign-r1",kind:"spec",spec_path:$sp,source_repo:$sr,source_head:$sh,artifacts:[{path:$sp,sha256:$hs}],requested_round:1}' > "$MREQ"
M_POLICY_CMD="$(python3 -I -c 'import re,sys; m=re.search(r"`(bun <HIMMEL_REPO>/[^`]*critic-policy\.ts check <REQUEST\.json>)`", open(sys.argv[1]).read()); print(m.group(1) if m else "")' "$SKILL")"
M_NORM_CMD="$(python3 -I -c 'import re,sys; m=re.search(r"`(python3 <HIMMEL_REPO>/[^`]*critic-findings\.py normalize[^`]*)`", open(sys.argv[1]).read()); print(m.group(1) if m else "")' "$SKILL")"
M_SEAL_CMD="$(grep -m1 -E '^[[:space:]]*bash <himmel>/[^[:space:]]*critic-seal\.sh ' "$SKILL" | sed 's/^[[:space:]]*//')"
MVER="$MSPEC.critic-spec-r1.md"
{
  cat "$REPO_ROOT/marketplace/plugins/himmel-ops/scripts/fixtures/minerva-readiness/verdict-spec-clean.md" | sed '$d'
  printf 'READ-SHA256 %s %s\n\nSPEC CLEAN\n' "$MSHA" "$MSPEC"
} > "$MVER"
if [ -z "$M_POLICY_CMD" ]; then fail "m: SKILL.md carries a critic-policy.ts check command"; else
  mpcmd="${M_POLICY_CMD//'<HIMMEL_REPO>'/$HFX}"; mpcmd="${mpcmd//'<REQUEST.json>'/$MREQ}"
  mpout="$(cd "$MFGN" && HIMMEL_REPO="$HFX" bash -c "$mpcmd" 2>&1)"; mprc=$?
  [ "$mprc" -eq 0 ] && has "m: SKILL.md critic-policy.ts check succeeds from foreign repo without chief-kit" '"action":"eligible"' "$mpout" \
    || fail "m: SKILL.md critic-policy.ts check succeeds from foreign repo without chief-kit" "rc=$mprc out=$mpout"
fi
if [ -z "$M_SEAL_CMD" ]; then fail "m: SKILL.md carries a critic-seal.sh command"; else
  mscmd="$(fill "$M_SEAL_CMD" "$HFX" "$MSPEC" "$MVER" "$MSPEC" "$MSHA")"
  msout="$(cd "$MFGN" && HIMMEL_REPO="$HFX" bash -c "$mscmd" 2>&1)"; msrc=$?
  [ "$msrc" -eq 0 ] && grep -q '^CONTENT-SHA256 ' "$MVER" \
    && pass "m: SKILL.md critic-seal.sh seals verdict from foreign repo without chief-kit" \
    || fail "m: SKILL.md critic-seal.sh seals verdict from foreign repo without chief-kit" "rc=$msrc out=$msout"
fi
if [ -z "$M_NORM_CMD" ]; then fail "m: SKILL.md carries a critic-findings.py normalize command"; else
  mncmd="${M_NORM_CMD//'<HIMMEL_REPO>'/$HFX}"; mncmd="${mncmd//'<spec>'/$MSPEC}"
  mncmd="${mncmd//'--kind K'/--kind spec}"; mncmd="${mncmd//'--round n'/--round 1}"
  mncmd="${mncmd//'<return file>'/$MVER}"
  mnout="$(cd "$MFGN" && HIMMEL_REPO="$HFX" bash -c "$mncmd" 2>&1)"; mnrc=$?
  [ "$mnrc" -eq 0 ] && [ -f "$MVER.finding-index.json" ] \
    && pass "m: SKILL.md critic-findings.py normalize succeeds from foreign repo without chief-kit" \
    || fail "m: SKILL.md critic-findings.py normalize succeeds from foreign repo without chief-kit" "rc=$mnrc out=$mnout"
fi
MPREV="$T/m-prev.json"; MBUNDLE="$MFGN/specs/design/intake-r2.json"; MMAN="$MFGN/specs/design/manifest-r2.json"
jq -cn --arg p "$MVER" --arg h "$(sha "$MVER")" '{schema:1,verdicts:[{path:$p,sha256:$h}]}' > "$MPREV"
if [ ! -f "$MVER.finding-index.json" ]; then
  python3 -I "$HFX/scripts/handover/critic-findings.py" normalize --spec "$MSPEC" --kind spec --round 1 --verdict "$MVER" --out "$MVER.finding-index.json" >/dev/null 2>&1 || true
fi
python3 -I "$HFX/scripts/handover/critic-findings.py" bundle --spec "$MSPEC" --previous-verdicts "$MPREV" --out "$MBUNDLE" >/dev/null 2>&1 \
  || fail "m: bundle created with moved critic-findings.py"
jq -cn --arg sp "$MSPEC" --arg sph "$MSHA" --arg sh "$MHEAD" \
  --arg est "$MFGN/specs/design/estimate.json" --arg esth "$(sha "$MFGN/specs/design/estimate.json")" \
  --arg bnd "$MBUNDLE" --arg bndh "$(sha "$MBUNDLE")" \
  --arg vp "$MVER" --arg vh "$(sha "$MVER")" \
  '{schema:1,critic_kind:"spec",round:2,artifact:{path:$sp,sha256:$sph},companion:null,source_head:$sh,estimate:{path:$est,sha256:$esth},finding_intake:{path:$bnd,sha256:$bndh},previous_verdicts:[{path:$vp,sha256:$vh}],previous_findings:[],dispositions:[],unresolved_rulings:[]}' > "$MMAN"
mgout="$(cd "$MFGN" && HIMMEL_REPO="$HFX" bash "$PCACHE/minerva-spec-gate.sh" "$MSPEC" --readiness "$MMAN" --source-head "$MHEAD" 2>&1)"; mgrc=$?
[ "$mgrc" -eq 0 ] && has "m: plugin-cache minerva-spec-gate.sh --readiness succeeds from foreign repo without chief-kit" '"state":"ready"' "$mgout" \
  || fail "m: plugin-cache minerva-spec-gate.sh --readiness succeeds from foreign repo without chief-kit" "rc=$mgrc out=$mgout"

echo "== n: Minerva advisory-rows invocation works with scripts/cr/advisory-rows.sh absent =="
N_ADV_BLOCK="$(python3 -I -c '
import re, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    text = fh.read()
blocks = re.findall(r"```bash\n(.*?)\n```", text, re.S)
matches = [b for b in blocks if "advisory-rows.sh" in b]
print(matches[0] if len(matches) == 1 else "")
' "$SKILL")"
if [ -z "$N_ADV_BLOCK" ]; then
  fail "n: SKILL.md carries one bash block invoking advisory-rows.sh"
else
  pass "n: SKILL.md carries one bash block invoking advisory-rows.sh"
  N_EXP="$(bash "$REPO_ROOT/scripts/handover/advisory-rows.sh" "$REPO_ROOT/scripts/handover/critics.json")"
  [ -n "$N_EXP" ] && pass "n: real critics.json yields at least one advisory row" || fail "n: real critics.json yields at least one advisory row"
  NFIX="$T/advisory-no-cr-script"
  mkdir -p "$NFIX/scripts/handover" "$NFIX/scripts/cr"
  cp "$REPO_ROOT/scripts/handover/advisory-rows.sh" "$NFIX/scripts/handover/advisory-rows.sh"
  cp "$REPO_ROOT/scripts/handover/critics.json" "$NFIX/scripts/cr/critics.json"
  g init -q "$NFIX"
  [ ! -e "$NFIX/scripts/cr/advisory-rows.sh" ] && pass "n: fixture checkout omits scripts/cr/advisory-rows.sh" || fail "n: fixture checkout omits scripts/cr/advisory-rows.sh"
  nout="$(cd "$NFIX" && GIT_CEILING_DIRECTORIES="$T" bash -euo pipefail -c "$N_ADV_BLOCK" 2>&1)"; nrc=$?
  [ "$nrc" -eq 0 ] && [ "$nout" = "$N_EXP" ] \
    && pass "n: SKILL.md advisory-rows block emits expected rows with scripts/cr/advisory-rows.sh absent" \
    || fail "n: SKILL.md advisory-rows block emits expected rows with scripts/cr/advisory-rows.sh absent" "rc=$nrc out=$nout"
  NFIX2="$T/advisory-no-cr-dir"
  mkdir -p "$NFIX2/scripts/handover"
  cp "$REPO_ROOT/scripts/handover/advisory-rows.sh" "$NFIX2/scripts/handover/advisory-rows.sh"
  cp "$REPO_ROOT/scripts/handover/critics.json" "$NFIX2/scripts/handover/critics.json"
  g init -q "$NFIX2"
  [ ! -e "$NFIX2/scripts/cr" ] && pass "n: second fixture omits scripts/cr completely" || fail "n: second fixture omits scripts/cr completely"
  n2out="$(cd "$NFIX2" && GIT_CEILING_DIRECTORIES="$T" bash -euo pipefail -c "$N_ADV_BLOCK" 2>&1)"; n2rc=$?
  [ "$n2rc" -eq 0 ] && [ "$n2out" = "$N_EXP" ] \
    && pass "n: SKILL.md advisory-rows block also resolves scripts/handover/critics.json with scripts/cr absent" \
    || fail "n: SKILL.md advisory-rows block also resolves scripts/handover/critics.json with scripts/cr absent" "rc=$n2rc out=$n2out"
fi

echo
printf 'passed=%d failed=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
