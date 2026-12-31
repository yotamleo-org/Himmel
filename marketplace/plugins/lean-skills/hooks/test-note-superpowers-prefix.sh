#!/usr/bin/env bash
# test-note-superpowers-prefix.sh — suite for the PostToolUse(Skill) prefix-hint
# hook. The suite is the spec.
#
# Why the hook exists: vendored SKILL.md prose cites `superpowers:<name>`, which
# is "Unknown skill" in a lean-skills-only install. Claude Code fires neither
# PreToolUse nor PostToolUseFailure for that validation-time rejection, so the
# only lean lever is to hint when a citing lean-skills skill LOADS.
set -uo pipefail
HOOK_DIR="$(cd "$(dirname "$0")" && pwd)"
PLUGIN_ROOT="$(cd "$HOOK_DIR/.." && pwd)"
SCRIPT="$HOOK_DIR/note-superpowers-prefix.sh"
fail=0
emit() { printf '%s' "$1" | CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" bash "$SCRIPT" 2>/dev/null; }
bad() { echo "FAIL: $1"; fail=1; }

[ -f "$SCRIPT" ] || { bad "hook script missing: $SCRIPT"; echo "1 failure(s)"; exit 1; }

out=$(emit '{"tool_name":"Skill","tool_input":{"skill":"lean-skills:systematic-debugging"}}')
case "$out" in *lean-skills:*) ;; *) bad "qualified citing skill not hinted (got '$out')";; esac
out=$(emit '{"tool_name":"Skill","tool_input":{"skill":"executing-plans"}}')
case "$out" in *lean-skills:*) ;; *) bad "bare citing skill not hinted (got '$out')";; esac

out=$(emit '{"tool_name":"Skill","tool_input":{"skill":"lean-skills:writing-skills"}}')
case "$out" in *'"hookEventName":"PostToolUse"'*'"additionalContext"'*) ;; *) bad "malformed envelope (got '$out')";; esac
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = "1" ] || bad "hint is not one line"
if printf '%s\n' "$out" | grep -qE 'HIMMEL-[0-9]+'; then
  bad "hint exposes an internal ticket id (got '$out')"
fi
if command -v node >/dev/null 2>&1; then
  printf '%s' "$out" | node -e 'const j=JSON.parse(require("fs").readFileSync(0,"utf8"));if(j.hookSpecificOutput.hookEventName!=="PostToolUse"||!j.hookSpecificOutput.additionalContext)process.exit(1)' \
    || bad "envelope is not valid JSON with the expected fields"
fi

out=$(emit '{"tool_name":"Skill","tool_input":{"skill":"lean-skills:grilling"}}')
[ -z "$out" ] || bad "non-citing skill hinted (got '$out')"

out=$(emit '{"tool_name":"Skill","tool_input":{"skill":"superpowers:systematic-debugging"}}')
[ -z "$out" ] || bad "foreign-namespace skill hinted (got '$out')"

out=$(emit '{"tool_name":"Skill","tool_input":{"skill":"no-such-skill"}}')
[ -z "$out" ] || bad "unknown skill hinted (got '$out')"
out=$(emit '{"tool_name":"Skill","tool_input":{"skill":"lean-skills:../hooks"}}')
[ -z "$out" ] || bad "traversal name hinted (got '$out')"

out=$(printf '%s' '{"tool_name":"Skill","tool_input":{"skill":"executing-plans"}}' | LEAN_SKILLS_PREFIX_HINT_DISABLE=1 CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" bash "$SCRIPT" 2>/dev/null)
[ -z "$out" ] || bad "kill switch ignored (got '$out')"

out=$(printf '' | CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" bash "$SCRIPT" 2>/dev/null); rc=$?
{ [ -z "$out" ] && [ "$rc" = "0" ]; } || bad "empty payload (rc=$rc out='$out')"
out=$(emit '{"tool_name":"Skill","tool_input":{}}')
[ -z "$out" ] || bad "missing skill key hinted (got '$out')"
out=$(emit '{"tool_name":"Bash","tool_input":{"command":"echo executing-plans"}}')
[ -z "$out" ] || bad "non-Skill tool hinted (got '$out')"

out=$(emit '{
  "hook_event_name": "PostToolUse",
  "tool_name": "Skill",
  "tool_input": { "skill": "lean-skills:executing-plans" },
  "tool_response": { "skill": "lean-skills:grilling", "success": true }
}')
case "$out" in *lean-skills:*) ;; *) bad "pretty payload / tool_response skill confusion (got '$out')";; esac

HJ="$HOOK_DIR/hooks.json"
if [ -f "$HJ" ] && command -v node >/dev/null 2>&1; then
  node -e '
    const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));
    const e=(j.hooks.PostToolUse||[]).find(x=>x.matcher==="Skill");
    if(!e) process.exit(1);
    if(!e.hooks.some(h=>h.type==="command"&&h.command.includes("note-superpowers-prefix.sh"))) process.exit(2);
  ' "$HJ" || bad "hooks.json does not wire PostToolUse/Skill -> note-superpowers-prefix.sh (rc=$?)"
else
  bad "hooks.json missing (or node absent)"
fi

cited=$(grep -rhoE 'superpowers:[a-z][a-z0-9-]*' "$PLUGIN_ROOT/skills" 2>/dev/null | sed 's/^superpowers://' | sort -u)
[ -n "$cited" ] || bad "closure scan found zero superpowers: citations (vacuous — the tree changed shape?)"
for n in $cited; do
  [ -f "$PLUGIN_ROOT/skills/$n/SKILL.md" ] || bad "vendored tree cites superpowers:$n but skills/$n/SKILL.md is not vendored"
done

devs=$(grep '^deviation=' "$PLUGIN_ROOT/VENDORED.md")
[ -n "$devs" ] || bad "VENDORED.md has no deviation= row (vacuous — the file changed shape?)"
while IFS= read -r row; do
  [ -n "$row" ] || continue
  marker=$(printf '%s' "$row" | sed -n 's/.* marker=\([^ ]*\).*/\1/p')
  [ -n "$marker" ] || { bad "deviation row names no marker=: $row"; continue; }
  files=${row#deviation=}; files=${files%% *}
  for f in $(printf '%s' "$files" | tr ',' ' '); do
    grep -qF -- "$marker" "$PLUGIN_ROOT/$f" 2>/dev/null || bad "VENDORED.md lists a deviation in $f but the file lacks '$marker'"
  done
done <<EOF
$devs
EOF

pins="$PLUGIN_ROOT/../../../scripts/plugin-upstreams.json"
vendored=$(sed -n 's|^vendored_from=mattpocock/skills@\([0-9a-f]*\) .*|\1|p' "$PLUGIN_ROOT/VENDORED.md")
tracked=$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))["mattpocock-skills"].ref' "$pins")
{ [ -n "$vendored" ] && [ "$vendored" = "$tracked" ]; } || bad "VENDORED.md names mattpocock/skills@$vendored but plugin-upstreams.json pins $tracked"
grep -qE "^ +mattpocock-skills +mattpocock/skills +ref $tracked\$" "$PLUGIN_ROOT/VENDORED.md" || bad "VENDORED.md source list does not name ref $tracked"
grep -qF -- "/tree/$tracked/skills/productivity/grilling" "$PLUGIN_ROOT/README.md" || bad "README.md does not link grilling at $tracked"

grep -qF -- "${tracked:0:10}" "$PLUGIN_ROOT/../../../THIRD-PARTY-NOTICES.md" || bad "THIRD-PARTY-NOTICES.md does not name grilling at ${tracked:0:10}"
grilling="$PLUGIN_ROOT/skills/grilling/SKILL.md"
grep -qF "every fact looked up" "$grilling" || bad "grilling lost the 'every fact looked up' stop condition"
grep -qF "Don't block on it" "$grilling" && bad "grilling still asks questions while a helper explores, which upstream removed"

for d in "$PLUGIN_ROOT"/skills/*/; do
  n=$(basename "$d")
  out=$(emit "{\"tool_name\":\"Skill\",\"tool_input\":{\"skill\":\"lean-skills:$n\"}}")
  if grep -rqF 'superpowers:' "$d"; then
    case "$out" in *lean-skills:*) ;; *) bad "$n cites superpowers: but was not hinted";; esac
  else
    [ -z "$out" ] || bad "$n does not cite superpowers: but was hinted"
  fi
done

W="$(mktemp -d "${TMPDIR:-/tmp}/lean-skills.XXXXXX")" || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf "$W"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
git init -q "$W"

mkdir -p "$W/docs" "$W/archive/v2"
printf '# Docs\n' >"$W/docs/plan.md"
printf '# Archive\n' >"$W/archive/plan.md"
ln -s ../archive/v2 "$W/docs/current"
workspace() { bash "$PLUGIN_ROOT/skills/subagent-driven-development/scripts/sdd-workspace" -C "$W" "$1" 2>/dev/null; }
if [ -L "$W/docs/current" ]; then
  docs_ws=$(workspace docs/plan.md)
  linked_ws=$(workspace docs/current/../plan.md)
  [ -n "$docs_ws" ] || bad "sdd-workspace gave no folder for docs/plan.md"
  [ "$linked_ws" != "$docs_ws" ] || bad "a plan named through a link and .. got the workspace of docs/plan.md"
  archive_ws=$(workspace archive/plan.md)
  [ -n "$archive_ws" ] || bad "sdd-workspace gave no folder for archive/plan.md"
  [ "$linked_ws" = "$archive_ws" ] || bad "a plan named through a link and .. did not get the workspace of the file it opens (got '$linked_ws')"
  [ "$(workspace docs/nowhere/../plan.md)" = "$docs_ws" ] || bad "a plan path with .. behind a missing folder no longer resolves"
  rm -r "$W/archive/v2"
  for gone in docs/current/../plan.md docs/current/./../plan.md; do
    gone_ws=$(workspace "$gone"); gone_rc=$?
    { [ "$gone_rc" = 2 ] && [ -z "$gone_ws" ]; } || bad "$gone, a link with no target, was not refused (rc=$gone_rc got '$gone_ws')"
  done
else
  echo "SKIP: this system makes no symlinks"
fi

[ "$fail" = "0" ] && echo "ALL PASS"; exit "$fail"
