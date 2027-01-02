#!/usr/bin/env bash
# shellcheck disable=SC2015,SC1090
# test-wire-pretooluse-hooks.sh -- hermetic tests for wire-pretooluse-hooks.sh.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
wire="$here/wire-pretooluse-hooks.sh"
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

hookcmd_expect() {
  local p="$1"
  printf 'if [ -f "%s" ]; then bash "%s"; else echo "himmel: hook script missing (%s) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)" >&2; exit 0; fi' "$p" "$p" "$p"
}
shesc() {
  local s="$1"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//\$/\\\$}"; s="${s//\`/\\\`}"
  printf '%s' "$s"
}
hookcmd_expect_escaped() { hookcmd_expect "$(shesc "$1")"; }
warn_expect() {
  printf 'himmel: hook script missing (%s) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)' "$1"
}

td="$(mktemp -d)"
export HIMMEL_PROVENANCE_DIR="$td/prov"

s1="$td/s1.json"
bash "$wire" "$s1" "/srv/himmel" >/dev/null
check "3 PreToolUse stanzas"      "$(jq '.hooks.PreToolUse | length' "$s1")" "3"
check "auto-approve quoted path"  "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$s1")" "$(hookcmd_expect '/srv/himmel/scripts/hooks/auto-approve-safe-bash.sh')"

s3="$td/s3.json"
bash "$wire" "$s3" "/srv/old/himmel" >/dev/null
bash "$wire" "$s3" "/srv/new/himmel" >/dev/null
check "clone-path change: still 3"   "$(jq '.hooks.PreToolUse | length' "$s3")" "3"
check "clone-path change: new path"  "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$s3")" "$(hookcmd_expect '/srv/new/himmel/scripts/hooks/auto-approve-safe-bash.sh')"

s4="$td/s4.json"
printf '%s' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash /opt/rtk-hook-guard.sh"},{"type":"command","command":"bash /old/scripts/hooks/auto-approve-safe-bash.sh"}]}]}}' > "$s4"
bash "$wire" "$s4" "/srv/himmel" >/dev/null
check "rtk guard survives" "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("rtk-hook-guard"))] | length' "$s4")" "1"
check "himmel object replaced (no dup)" "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("auto-approve-safe-bash"))] | length' "$s4")" "1"

s5="$td/s5.json"
printf '%s' '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash /x/scripts/hooks/check-update-available.sh"}]}]}}' > "$s5"
( . "$wire"; wire_sessionstart_hook "$s5" "/srv/himmel" "inject-initiative.sh" 0 >/dev/null )
check "SessionStart stanza count" "$(jq '.hooks.SessionStart | length' "$s5")" "1"
check "sibling check-update kept"  "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("check-update-available"))] | length' "$s5")" "1"
check "inject-initiative added"    "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))] | length' "$s5")" "1"

( . "$wire"; wire_sessionstart_hook "$s5" "/srv/moved/himmel" "inject-initiative.sh" 0 >/dev/null )
check "inject-initiative dedup"    "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))] | length' "$s5")" "1"
check "inject-initiative new path" "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))][0]' "$s5")" "$(hookcmd_expect '/srv/moved/himmel/scripts/hooks/inject-initiative.sh')"

s7="$td/s7.json"
( . "$wire"; wire_sessionstart_hook "$s7" "/srv/himmel" "inject-initiative.sh" 0 >/dev/null )
check "standalone SessionStart created" "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))] | length' "$s7")" "1"

s7b="$td/s7b.json"
bash "$wire" --sessionstart "$s7b" "/srv/himmel" "inject-initiative.sh" >/dev/null
check "--sessionstart CLI wires inject" "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))] | length' "$s7b")" "1"

s8="$td/s8.json"
bash "$wire" "$s8" "/srv/himmel" >/dev/null
b8="$(cat "$s8")"
bash "$wire" "$s8" "/srv/himmel" >/dev/null
check "PreToolUse idempotent" "$(cat "$s8")" "$b8"

s8b="$td/s8b.json"; printf '   \n' > "$s8b"
bash "$wire" "$s8b" "/srv/himmel" >/dev/null
check "whitespace file -> 3 stanzas" "$(jq '.hooks.PreToolUse | length' "$s8b")" "3"
s8c="$td/s8c.json"; printf '\t\n ' > "$s8c"
( . "$wire"; wire_sessionstart_hook "$s8c" "/srv/himmel" "inject-initiative.sh" 0 >/dev/null )
check "whitespace file -> SessionStart inject" "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))] | length' "$s8c")" "1"

s8d="$td/s8d.json"
cat > "$s8d" <<'JSON'
{"hooks":{"PreToolUse":[
  {"matcher":"Edit","hooks":[{"type":"command","command":"bash \"/old/scripts/hooks/block-edit-on-main.sh\""}]},
  {"matcher":"Write","hooks":[{"type":"command","command":"bash \"/old/scripts/hooks/block-edit-on-main.sh\""}]}
]}}
JSON
bash "$wire" "$s8d" "/srv/himmel" >/dev/null
check "distinct matchers: Edit registration kept" \
  "$(jq -r '[.hooks.PreToolUse[] | select(.matcher=="Edit") | .hooks[].command | select(test("block-edit-on-main"))] | length' "$s8d")" "1"
check "distinct matchers: Write registration kept" \
  "$(jq -r '[.hooks.PreToolUse[] | select(.matcher=="Write") | .hooks[].command | select(test("block-edit-on-main"))] | length' "$s8d")" "1"
check "distinct matchers: both repointed at this install" \
  "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("block-edit-on-main")) | select(test("/srv/himmel"))] | length' "$s8d")" "2"
check "distinct matchers: no canonical stanza appended" \
  "$(jq -r '[.hooks.PreToolUse[] | select(.matcher=="Edit|Write|MultiEdit|NotebookEdit")] | length' "$s8d")" "0"

s8e="$td/s8e.json"
cat > "$s8e" <<'JSON'
{"hooks":{"PreToolUse":[
  {"matcher":"Edit","hooks":[
    {"type":"command","command":"bash \"/old/scripts/hooks/block-edit-on-main.sh\""},
    {"type":"command","command":"bash \"/other/scripts/hooks/block-edit-on-main.sh\""}
  ]}
]}}
JSON
bash "$wire" "$s8e" "/srv/himmel" >/dev/null
check "same matcher twice: deduped to one" \
  "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("block-edit-on-main"))] | length' "$s8e")" "1"

s8f="$td/s8f.json"
printf '%s' '{}' > "$s8f"
bash "$wire" "$s8f" '/opt/we"ird/clone' >/dev/null 2>&1 || true
check "quote in prefix: block still wired" "$(jq -r '.hooks.PreToolUse | length' "$s8f" 2>/dev/null)" "3"
cmd8f=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$s8f" 2>/dev/null)
if bash -n -c "$cmd8f" 2>/dev/null; then echo "ok - quote in prefix: command parses as shell"
else echo "FAIL - quote in prefix: command does not parse as shell: [$cmd8f]"; fails=$((fails+1)); fi
check "quote in prefix: path round-trips through the shell" \
  "$(bash -c "$cmd8f" 2>&1 1>/dev/null)" \
  "$(warn_expect '/opt/we"ird/clone/scripts/hooks/auto-approve-safe-bash.sh')"
s8f2="$td/s8f2.json"
( . "$wire"; wire_sessionstart_hook "$s8f2" '/opt/we"ird/clone' "inject-initiative.sh" 0 >/dev/null 2>&1 ) || true
cmd8f2=$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$s8f2" 2>/dev/null)
if bash -n -c "$cmd8f2" 2>/dev/null; then echo "ok - quote in prefix: SessionStart command parses as shell"
else echo "FAIL - quote in prefix: SessionStart command does not parse as shell: [$cmd8f2]"; fails=$((fails+1)); fi
check "quote in prefix: SessionStart path round-trips" \
  "$(bash -c "$cmd8f2" 2>&1 1>/dev/null)" \
  "$(warn_expect '/opt/we"ird/clone/scripts/hooks/inject-initiative.sh')"

s8f3="$td/s8f3.json"
( . "$wire"; wire_sessionstart_hook "$s8f3" "/srv/himmel" 'we"ird-hook.sh' 0 >/dev/null 2>&1 ) || true
cmd8f3=$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$s8f3" 2>/dev/null)
if bash -n -c "$cmd8f3" 2>/dev/null; then echo "ok - quote in basename: command parses as shell"
else echo "FAIL - quote in basename: command does not parse as shell: [$cmd8f3]"; fails=$((fails+1)); fi
check "quote in basename: path round-trips through the shell" \
  "$(bash -c "$cmd8f3" 2>&1 1>/dev/null)" \
  "$(warn_expect '/srv/himmel/scripts/hooks/we"ird-hook.sh')"
( . "$wire"; wire_sessionstart_hook "$s8f3" "/srv/moved" 'we"ird-hook.sh' 0 >/dev/null 2>&1 ) || true
check "quote in basename: re-wire dedups (no double-wire)" \
  "$(jq -r '[.hooks.SessionStart[].hooks[]] | length' "$s8f3" 2>/dev/null)" "1"
check "quote in basename: re-wire repoints at the new clone path" \
  "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$s8f3" 2>/dev/null)" \
  "$(hookcmd_expect_escaped '/srv/moved/scripts/hooks/we"ird-hook.sh')"

s8f4="$td/s8f4.json"
legacy_cmd='bash "/srv/old/scripts/hooks/we"ird-hook.sh"'
jq -n --arg cmd "$legacy_cmd" \
  '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":$cmd}]}]}}' > "$s8f4"
( . "$wire"; wire_sessionstart_hook "$s8f4" "/srv/himmel" 'we"ird-hook.sh' 0 >/dev/null 2>&1 ) || true
check "legacy raw basename: dedup replaces, not appends" \
  "$(jq -r '[.hooks.SessionStart[].hooks[]] | length' "$s8f4" 2>/dev/null)" "1"
check "legacy raw basename: repointed to the escaped command" \
  "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$s8f4" 2>/dev/null)" \
  "$(hookcmd_expect_escaped '/srv/himmel/scripts/hooks/we"ird-hook.sh')"

s8g="$td/s8g.json"
bash "$wire" "$s8g" '$CLAUDE_PROJECT_DIR' >/dev/null
# shellcheck disable=SC2016  # the literal, UNEXPANDED $CLAUDE_PROJECT_DIR is the assertion
check "project scope: unexpanded \$CLAUDE_PROJECT_DIR kept verbatim" \
  "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$s8g")" \
  "$(hookcmd_expect '$CLAUDE_PROJECT_DIR/scripts/hooks/auto-approve-safe-bash.sh' | sed 's#then bash \("[^"]*"\);#then if [ -f "$CLAUDE_PROJECT_DIR/scripts/hooks/lib/project-check.sh" ]; then bash "$CLAUDE_PROJECT_DIR/scripts/hooks/lib/project-check.sh" \1; else echo "himmel: $CLAUDE_PROJECT_DIR/scripts/hooks/lib/project-check.sh is missing, so the call was refused. Run the himmel install for this project again." >\&2; exit 2; fi;#')"
s8g2="$td/s8g2.json"
# shellcheck disable=SC2016  # the literal, UNEXPANDED $CLAUDE_PROJECT_DIR is the assertion
( . "$wire"; wire_sessionstart_hook "$s8g2" '$CLAUDE_PROJECT_DIR' "inject-initiative.sh" 0 >/dev/null )
# shellcheck disable=SC2016  # the literal, UNEXPANDED $CLAUDE_PROJECT_DIR is the assertion
check "project scope: SessionStart keeps the literal too" \
  "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$s8g2")" \
  "$(hookcmd_expect '$CLAUDE_PROJECT_DIR/scripts/hooks/inject-initiative.sh')"

u="$td/user.json"; clone="$(cd "$here/../.." && pwd)"
printf '%s' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash \"/old/scripts/hooks/auto-approve-safe-bash.sh\""}]}],"SessionStart":[{"hooks":[{"type":"command","command":"bash \"/old/scripts/hooks/inject-initiative.sh\""}]}]}}' > "$u"
bash "$wire" --user "$u" "$clone" >/dev/null; first="$(cat "$u")"; bash "$wire" --user "$u" "$clone" >/dev/null
check "user: each hook once, all through the wrapper" \
  "$(jq -r '[.hooks[][].hooks[].command] | "\(length) \(map(select(contains("guardrail-skip-in-himmel.js"))) | length) \(map(select(contains("/old/"))) | length)"' "$u")" "4 4 0"
check "user: a second run changes nothing" "$(cat "$u")" "$first"
mkdir -p "$td/links"; real="$(node -p 'process.execPath.split(path.sep).join("/")')"; ln -s "$real" "$td/links/node"
PATH="$td/links:$PATH" bash "$wire" --user "$td/links.json" "$clone" >/dev/null
check "user: a link to node is written as the program behind it" \
  "$(jq -r '[.hooks[][].hooks[].command | capture("^if \\[ -x \"(?<n>[^\"]+)\"").n] | unique | join(",")' "$td/links.json")" "$real"
mkdir -p "$td/names/.claude" "$td/silent/.claude" "$td/fake/scripts/hooks/lib"
echo '{"hooks":"inject-initiative.sh block-edit-on-main.sh"}' > "$td/names/.claude/settings.json"; echo '{}' > "$td/silent/.claude/settings.json"
cp "$clone/scripts/hooks/guardrail-skip-in-himmel.js" "$td/fake/scripts/hooks/"; cp -R "$clone/scripts/hooks/lib/." "$td/fake/scripts/hooks/lib/"
for h in inject-initiative block-edit-on-main; do printf 'cat >/dev/null; echo ran; exit 2\n' > "$td/fake/scripts/hooks/$h.sh"; done
f="$td/fake.json"; bash "$wire" --user "$f" "$td/fake" >/dev/null
for h in inject-initiative block-edit-on-main; do
  c="$(jq -r --arg h "$h" '.hooks[][].hooks[].command | select(contains($h))' "$f")"
  for p in names silent; do
    out="$(echo '{"tool_name":"Edit","tool_input":{}}' | CLAUDE_PROJECT_DIR="$td/$p" bash -c "$c" 2>/dev/null)"; rc=$?
    want="ran 2"; [ "$p" = silent ] || want=" 0"
    check "user: $h in a project that is $p" "$out $rc" "$want"
  done
  gone="$(printf '%s' "$c" | sed "s#\"[^\"]*/node\"#\"$td/no/node\"#g")"
  out="$(echo '{"tool_name":"Edit","tool_input":{}}' | CLAUDE_PROJECT_DIR="$td/silent" bash -c "$gone" 2>/dev/null)"; rc=$?
  check "user: $h still runs when that node is gone" "$out $rc" "ran 2"
done

s9="$td/s9.json"
printf '%s' 'nope {' > "$s9"
if bash "$wire" "$s9" "/srv/himmel" >/dev/null 2>&1; then
  echo "FAIL: invalid JSON not refused"; fails=$((fails+1))
else
  echo "ok - refuses invalid JSON"
fi
check "invalid file unchanged" "$(cat "$s9")" "nope {"

s10="$td/s10.json"
bash "$wire" "$s10" "$td/gone-clone" >/dev/null
cmd10=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$s10")
out10=$(bash -c "$cmd10" 2>&1 1>/dev/null); rc10=$?
check "missing script: exits 0" "$rc10" "0"
check "missing script: warns on stderr" "$out10" "$(warn_expect "$td/gone-clone/scripts/hooks/auto-approve-safe-bash.sh")"

mkdir -p "$td/cwd" "$td/home"
se() { ( cd "$td/cwd" && bash "$wire" --sessionend "$@" >/dev/null 2>&1 ); }
se_n() { jq '[.hooks.SessionEnd[]?.hooks[]? | select((.command // "") | test("scripts/hooks/end-session-wiki[.]sh"))] | length' "$1"; }

sep="$td/se-proj/.claude/settings.json"
# shellcheck disable=SC2016  # the literal, UNEXPANDED $CLAUDE_PROJECT_DIR is the argument
pd='$CLAUDE_PROJECT_DIR'
se "$sep" "$pd"; se "$sep" "$pd"
check "sessionend_wired_once: project scope" "$(se_n "$sep")" "1"
# shellcheck disable=SC2016  # the literal, UNEXPANDED $CLAUDE_PROJECT_DIR is the assertion
check "sessionend_wired_once: project command" "$(jq -r '.hooks.SessionEnd[0].hooks[0].command' "$sep")" "$(hookcmd_expect '$CLAUDE_PROJECT_DIR/scripts/hooks/end-session-wiki.sh')"
check "sessionend_wired_once: shell and timeout" "$(jq -c '.hooks.SessionEnd[0].hooks[0] | [.type, .shell, .timeout]' "$sep")" '["command","bash",30]'
seu="$td/home/.claude/settings.json"
( cd "$td/cwd" && env -u CLAUDE_CONFIG_DIR HOME="$td/home" bash "$wire" --sessionend "$seu" /opt/himmel >/dev/null 2>&1
  env -u CLAUDE_CONFIG_DIR HOME="$td/home" bash "$wire" --sessionend "$seu" /opt/himmel >/dev/null 2>&1 )
check "sessionend_wired_once: user scope" "$(se_n "$seu")" "1"
check "sessionend_wired_once: nothing written in the cwd" "$(ls -A "$td/cwd")" ""

ses="$td/se-timeout.json"
printf '%s' '{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"bash /old/scripts/hooks/end-session-wiki.sh","timeout":99,"statusMessage":"mine"}]}]}}' > "$ses"
se "$ses" /opt/himmel
check "sessionend_keeps_timeout: timeout" "$(jq '.hooks.SessionEnd[0].hooks[0].timeout' "$ses")" "99"
check "sessionend_keeps_timeout: other key" "$(jq -r '.hooks.SessionEnd[0].hooks[0].statusMessage' "$ses")" "mine"
check "sessionend_keeps_timeout: command moved" "$(jq -r '.hooks.SessionEnd[0].hooks[0].command' "$ses")" "$(hookcmd_expect '/opt/himmel/scripts/hooks/end-session-wiki.sh')"
check "sessionend_keeps_timeout: still one" "$(se_n "$ses")" "1"

seo="$td/se-others.json"
printf '%s' '{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"echo theirs"}]}]}}' > "$seo"
se "$seo" /opt/himmel; se "$seo" /opt/himmel
check "sessionend_keeps_others: theirs kept" "$(jq '[.hooks.SessionEnd[].hooks[] | select(.command == "echo theirs")] | length' "$seo")" "1"
check "sessionend_keeps_others: ours once" "$(se_n "$seo")" "1"

sesg="$td/se-shared.json"
printf '%s' '{"hooks":{"SessionEnd":[{"matcher":"x","hooks":[{"type":"command","command":"echo a"},{"type":"command","command":"bash /old/scripts/hooks/end-session-wiki.sh"}]}]}}' > "$sesg"
se "$sesg" /opt/himmel
check "sessionend_shared_group_wire_kept: one group" "$(jq '.hooks.SessionEnd | length' "$sesg")" "1"
check "sessionend_shared_group_wire_kept: both hooks, matcher kept" "$(jq -c '[.hooks.SessionEnd[0].matcher, (.hooks.SessionEnd[0].hooks | length), .hooks.SessionEnd[0].hooks[0].command]' "$sesg")" '["x",2,"echo a"]'

se2="$td/se-two.json"
printf '%s' '{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"bash /a/scripts/hooks/end-session-wiki.sh","timeout":5}]},{"hooks":[{"type":"command","command":"bash /b/scripts/hooks/end-session-wiki.sh"}]}]}}' > "$se2"
se "$se2" /opt/himmel
check "sessionend_two_hand_entries: one entry" "$(se_n "$se2")" "1"
check "sessionend_two_hand_entries: first kept (timeout)" "$(jq '.hooks.SessionEnd[0].hooks[0].timeout' "$se2")" "5"

mkdir -p "$td/a b/scripts/hooks"; printf 'echo ran-with-space\n' > "$td/a b/scripts/hooks/end-session-wiki.sh"
sesp="$td/se-space.json"
se "$sesp" "$td/a b"
check "sessionend_path_with_space: runs" "$(bash -c "$(jq -r '.hooks.SessionEnd[0].hooks[0].command' "$sesp")" 2>&1)" "ran-with-space"

for hv in '[]' '"x"' '1'; do
  sen="$td/se-nonobj.json"; jq -n --argjson h "$hv" '{hooks: $h}' > "$sen"; cp "$sen" "$sen.before"
  ( cd "$td/cwd" && bash "$wire" --sessionend "$sen" /opt/himmel >/dev/null 2>&1 ); rc=$?
  check "sessionend_nonobject_hooks_no_temp: hooks=$hv rc" "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
  check "sessionend_nonobject_hooks_no_temp: hooks=$hv file untouched" "$(cmp -s "$sen" "$sen.before" && echo same || echo changed)" "same"
  check "sessionend_nonobject_hooks_no_temp: hooks=$hv no temp left" "$([ -e "$sen.wirehooks.tmp" ] && echo yes || echo no)" "no"
done

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
for how in pretooluse sessionend sessionstart; do
  case "$how" in
    pretooluse) wrun() { bash "$wire" "$1" /opt/himmel; } ;;
    sessionend) wrun() { bash "$wire" --sessionend "$1" /opt/himmel; } ;;
    sessionstart) wrun() { bash "$wire" --sessionstart "$1" /opt/himmel inject-initiative.sh; } ;;
  esac
  d="$td/writer-$how"; mkdir -p "$d"
  printf '{"model":"x"}\n' > "$d/s.json"; chmod 640 "$d/s.json"
  wrun "$d/s.json" >/dev/null 2>&1
  check "$how: the settings file keeps its mode" "$(mode_of "$d/s.json")" "640"
  check "$how: the write took effect" "$(jq -r '.model' "$d/s.json")" "x"
  printf '{"model":"y"}\n' > "$d/p.json"; printf 'keep' > "$d/victim"
  ln -s "$d/victim" "$d/p.json.wirehooks.tmp"
  wrun "$d/p.json" >/dev/null 2>&1
  check "$how: a planted temp-name link is not written through" "$(cat "$d/victim")" "keep"
  check "$how: a planted temp-name link does not stop the write" "$(jq -r '.model' "$d/p.json")" "y"
  check "$how: no temp file is left beside the settings" "$(find "$d" -maxdepth 1 -name '.settings-write.*' | wc -l | tr -d ' ')" "0"
  printf '{"model":"z"}\n' > "$d/real.json"; ln -s "$d/real.json" "$d/l.json"
  err="$(wrun "$d/l.json" 2>&1 >/dev/null)"; rc=$?
  check "$how: a symlinked settings file is refused" "$([ "$rc" -ne 0 ] && echo refused || echo written)" "refused"
  check "$how: a symlinked settings file is not written through" "$(jq -c . "$d/real.json")" '{"model":"z"}'
  check "$how: the symlink itself is left in place" "$([ -L "$d/l.json" ] && echo link || echo replaced)" "link"
  case "$err" in *"link to $d/real.json"*"Run this step against"*"turn the link into a file"*) got=named ;; *) got="$err" ;; esac
  check "$how: the refusal names the target and both ways on" "$got" "named"
done

d="$td/writer-repair"; mkdir -p "$d"
rspecs="$(bash -c '. "$1" && wire_chain_specs /opt/himmel' _ "$wire")"
repair() { bash -c '. "$1" && repair_pretooluse_matchers "$2" "$3"' _ "$wire" "$1" "$rspecs"; }
narrow() {
  bash "$wire" "$1" /opt/himmel >/dev/null 2>&1
  jq '(.hooks.PreToolUse[] | select(.hooks[0].command | test("block-edit-on-main")) | .matcher) = "Edit"' "$1" > "$1.narrow"
  cat "$1.narrow" > "$1"; rm -f "$1.narrow"; chmod "$2" "$1"
}
edit_matcher() { jq -r '.hooks.PreToolUse[] | select(.hooks[0].command | test("block-edit-on-main")) | .matcher' "$1"; }
narrow "$d/s.json" 640
printf 'keep' > "$d/victim"; ln -s "$d/victim" "$d/s.json.repair.tmp"
check "repair: the matcher is narrow before" "$(edit_matcher "$d/s.json")" "Edit"
repair "$d/s.json" >/dev/null 2>&1
check "repair: the matcher covers every edit tool again" "$(edit_matcher "$d/s.json" | tr '|' '\n' | grep -cxE 'Edit|Write|MultiEdit|NotebookEdit')" "4"
check "repair: the settings file keeps its mode" "$(mode_of "$d/s.json")" "640"
check "repair: a link at the old temp name is not written through" "$(cat "$d/victim")" "keep"
narrow "$d/real.json" 640; before="$(cat "$d/real.json")"
check "repair: the linked case starts narrow" "$(edit_matcher "$d/real.json")" "Edit"; ln -s "$d/real.json" "$d/l.json"
repair "$d/l.json" >/dev/null 2>&1; rc=$?
check "repair: a linked settings file is refused" "$([ "$rc" -ne 0 ] && echo refused || echo written)" "refused"
check "repair: a linked settings file and its target stay as they were" "$([ -L "$d/l.json" ] && [ "$(cat "$d/real.json")" = "$before" ] && echo same || echo changed)" "same"

d="$td/project-matcher"; mkdir -p "$d"
# shellcheck disable=SC2016  # the settings keep $CLAUDE_PROJECT_DIR as text
project='$CLAUDE_PROJECT_DIR'
rspecs="$(bash -c '. "$1" && wire_chain_specs "$2"' _ "$wire" "$project")"
all='Delete Edit EditNotebook MultiEdit NotebookEdit StrReplace Write'
for older in 'Edit|Write' 'Edit|Write|MultiEdit|NotebookEdit|apply_patch'; do
  bash "$wire" "$d/p.json" "$project" >/dev/null 2>&1
  jq --arg m "$older" '(.hooks.PreToolUse[] | select(.hooks[0].command | test("block-edit-on-main")) | .matcher) = $m' "$d/p.json" > "$d/o.json"; cat "$d/o.json" > "$d/p.json"
  bash "$wire" "$d/p.json" "$project" >/dev/null 2>&1
  check "project: a further install adds the tools of Grok Build to $older" "$(edit_matcher "$d/p.json")" "$older|StrReplace|Delete|EditNotebook"
  cp "$d/p.json" "$d/once.json"; bash "$wire" "$d/p.json" "$project" >/dev/null 2>&1
  check "project: and does it once for $older" "$(cmp "$d/once.json" "$d/p.json" && echo same)" "same"
done
jq '(.hooks.PreToolUse[] | select(.hooks[0].command | test("block-edit-on-main")) | .matcher) = "Edit|Write|StrReplace"' "$d/p.json" > "$d/r.json"
repair "$d/r.json" >/dev/null 2>&1
check "project: the repair names every edit tool, also those of Grok Build" "$(edit_matcher "$d/r.json" | tr '|' '\n' | sort | paste -sd ' ' -)" "$all"

printf '{"hooks":[]}\n' > "$td/nojson.json"
errj="$(bash "$wire" --sessionend "$td/nojson.json" /opt/himmel 2>&1 >/dev/null)"
check "a filter that fails is not blamed on the settings file" "$(printf '%s\n' "$errj" | grep -c "no usable JSON was produced for $td/nojson.json; the file is unchanged")" "1"

d="$td/writer-direct"; mkdir -p "$d/bin"
writer="$(dirname "$wire")/settings-write.sh"
put() { printf '%s\n' "$1" | bash -c '. "$1" && atomic_settings_write "$2"' _ "$writer" "$2" >/dev/null 2>&1; }
left() { jq -cs . "$d/t.json" 2>/dev/null || cat "$d/t.json"; }
for bad in '{"a":2} {"b":3}' '[1]' '"s"'; do
  printf '{"a":1}\n' > "$d/t.json"; put "$bad" "$d/t.json"; rc=$?
  check "writer: output $bad is refused" "$rc:$(left)" '1:[{"a":1}]'
done
printf '{"a":1} {"broken"\n' > "$d/t.json"; put '{"a":2}' "$d/t.json"; rc=$?
check "writer: a target that is not one JSON value is left alone" "$rc:$(cat "$d/t.json")" '1:{"a":1} {"broken"'
for tool in chmod stat; do
  printf '#!/bin/sh\nexit 1\n' > "$d/bin/$tool"; chmod +x "$d/bin/$tool"
  printf '{"a":1}\n' > "$d/t.json"; PATH="$d/bin:$PATH" put '{"a":2}' "$d/t.json"; rc=$?
  rm -f "$d/bin/$tool"
  check "writer: a failing $tool leaves the target unchanged" "$rc:$(left)" '1:[{"a":1}]'
done
if command -v setfacl >/dev/null 2>&1; then
  printf '{"a":1}\n' > "$d/t.json"
  if setfacl -m u:nobody:r "$d/t.json" 2>/dev/null; then
    put '{"a":2}' "$d/t.json"
    check "writer: an access list survives the write" "$(getfacl -cp "$d/t.json" | grep -c '^user:nobody:r--$'):$(left)" '1:[{"a":2}]'
  fi
fi
printf '{"a":1}\n' > "$d/t.json"; chmod 444 "$d/t.json"; put '{"a":2}' "$d/t.json"; rc=$?
check "writer: a read-only target is replaced and stays read-only" "$rc:$(left):$(stat -c %a "$d/t.json" 2>/dev/null || stat -f %Lp "$d/t.json")" '0:[{"a":2}]:444'
check "writer: no temp file is left" "$(find "$d" -maxdepth 1 -name '.settings-write.*' | wc -l | tr -d ' ')" "0"

rm -rf "$td"
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
