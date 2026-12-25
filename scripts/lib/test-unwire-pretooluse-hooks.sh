#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-unwire-pretooluse-hooks.sh -- hermetic tests for unwire-pretooluse-hooks.sh.
# Covers: removes only the UNIVERSAL himmel stanzas; SC12 (a SessionStart sibling
# like check-update-available survives); HIMMEL-DEV-ONLY PreToolUse hooks survive;
# idempotent; absent -> no-op; invalid JSON refused; --scope project --target.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
unwire="$here/unwire-pretooluse-hooks.sh"
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

td="$(mktemp -d)"

mk() {
  printf '%s' '{
    "hooks": {
      "PreToolUse": [
        {"matcher":"Bash","hooks":[
          {"type":"command","command":"bash C:/h/scripts/hooks/auto-approve-safe-bash.sh"},
          {"type":"command","command":"bash /opt/rtk-hook-guard.sh"}
        ]},
        {"matcher":"Edit|Write|MultiEdit|NotebookEdit","hooks":[{"type":"command","command":"bash C:/h/scripts/hooks/block-edit-on-main.sh"}]},
        {"matcher":"Bash|PowerShell|Read|Grep","hooks":[{"type":"command","command":"bash C:/h/scripts/hooks/block-read-secrets.sh"}]},
        {"matcher":"*","hooks":[{"type":"command","command":"bash C:/h/scripts/hooks/auto-arm-on-cap.sh"}]}
      ],
      "SessionStart": [
        {"hooks":[
          {"type":"command","command":"bash C:/h/scripts/hooks/check-update-available.sh"},
          {"type":"command","command":"bash C:/h/scripts/hooks/inject-initiative.sh"}
        ]}
      ]
    }
  }' > "$1"
}

s1="$td/s1.json"; mk "$s1"
bash "$unwire" "$s1" >/dev/null
check "trio removed (auto-approve)" "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("auto-approve-safe-bash"))] | length' "$s1")" "0"
check "trio removed (block-edit)"   "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("block-edit-on-main"))] | length' "$s1")" "0"
check "trio removed (block-read)"   "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("block-read-secrets"))] | length' "$s1")" "0"
check "rtk guard survives"          "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("rtk-hook-guard"))] | length' "$s1")" "1"
check "dev-only auto-arm survives"  "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("auto-arm-on-cap"))] | length' "$s1")" "1"

check "inject-initiative removed"   "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))] | length' "$s1")" "0"
check "SC12 sibling survives"       "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("check-update-available"))] | length' "$s1")" "1"
check "SessionStart stanza kept"    "$(jq '.hooks.SessionStart | length' "$s1")" "1"

s3="$td/s3.json"
printf '%s' '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash C:/h/scripts/hooks/inject-initiative.sh"}]}]}}' > "$s3"
bash "$unwire" "$s3" >/dev/null
check "empty SessionStart stanza pruned" "$(jq '.hooks.SessionStart | length' "$s3")" "0"

b1="$(cat "$s1")"
bash "$unwire" "$s1" >/dev/null
check "idempotent re-run" "$(cat "$s1")" "$b1"

s5="$td/missing.json"
bash "$unwire" "$s5" >/dev/null 2>&1
check "absent -> rc 0" "$?" "0"
check "absent -> not created" "$([ -f "$s5" ] && echo yes || echo no)" "no"

s6="$td/s6.json"; printf '%s' 'nope {' > "$s6"
if bash "$unwire" "$s6" >/dev/null 2>&1; then echo "FAIL: invalid JSON not refused"; fails=$((fails+1)); else echo "ok - refuses invalid JSON"; fi
check "invalid file unchanged" "$(cat "$s6")" "nope {"

proj="$td/proj"; mkdir -p "$proj/.claude"
mk "$proj/.claude/settings.json"
bash "$unwire" --scope project --target "$proj" >/dev/null
check "project-scope unwire (trio gone)" "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("auto-approve-safe-bash"))] | length' "$proj/.claude/settings.json")" "0"
check "project-scope dev hook kept"      "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("auto-arm-on-cap"))] | length' "$proj/.claude/settings.json")" "1"

s8="$td/s8.json"; mk "$s8"; b8="$(cat "$s8")"
bash "$unwire" "$s8" 1 >/dev/null
check "dry-run no mutation" "$(cat "$s8")" "$b8"

s9="$td/s9.json"
printf '%s' '{
  "hooks": {
    "PreToolUse": [
      {"matcher":"Bash","hooks":[{"type":"command","command":"if [ -f \"C:/h/scripts/hooks/auto-approve-safe-bash.sh\" ]; then bash \"C:/h/scripts/hooks/auto-approve-safe-bash.sh\"; else echo \"himmel: hook script missing (C:/h/scripts/hooks/auto-approve-safe-bash.sh) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)\" >&2; exit 0; fi"}]},
      {"matcher":"Edit|Write|MultiEdit|NotebookEdit","hooks":[{"type":"command","command":"if [ -f \"C:/h/scripts/hooks/block-edit-on-main.sh\" ]; then bash \"C:/h/scripts/hooks/block-edit-on-main.sh\"; else echo \"himmel: hook script missing (C:/h/scripts/hooks/block-edit-on-main.sh) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)\" >&2; exit 0; fi"}]},
      {"matcher":"Bash|PowerShell|Read|Grep","hooks":[{"type":"command","command":"if [ -f \"C:/h/scripts/hooks/block-read-secrets.sh\" ]; then bash \"C:/h/scripts/hooks/block-read-secrets.sh\"; else echo \"himmel: hook script missing (C:/h/scripts/hooks/block-read-secrets.sh) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)\" >&2; exit 0; fi"}]}
    ],
    "SessionStart": [
      {"hooks":[{"type":"command","command":"if [ -f \"C:/h/scripts/hooks/inject-initiative.sh\" ]; then bash \"C:/h/scripts/hooks/inject-initiative.sh\"; else echo \"himmel: hook script missing (C:/h/scripts/hooks/inject-initiative.sh) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)\" >&2; exit 0; fi"}]}
    ]
  }
}' > "$s9"
bash "$unwire" "$s9" >/dev/null
check "new shape: trio removed (auto-approve)" "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("auto-approve-safe-bash"))] | length' "$s9")" "0"
check "new shape: trio removed (block-edit)"   "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("block-edit-on-main"))] | length' "$s9")" "0"
check "new shape: trio removed (block-read)"   "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("block-read-secrets"))] | length' "$s9")" "0"
check "new shape: inject-initiative removed"   "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))] | length' "$s9")" "0"

mkdir -p "$td/cwd"
unse() { ( cd "$td/cwd" && bash "$unwire" --sessionend "$@" ); }
se_cmds() { jq -c '[.hooks.SessionEnd[]?.hooks[]?.command]' "$1"; }
mk_se() {
  printf '%s' '{
    "hooks": {
      "PreToolUse": [{"matcher":"Bash","hooks":[{"type":"command","command":"bash C:/h/scripts/hooks/auto-approve-safe-bash.sh"}]}],
      "SessionEnd": [
        {"hooks":[{"type":"command","command":"echo theirs"}]},
        {"hooks":[{"type":"command","command":"bash C:/h/scripts/hooks/end-session-wiki.sh","timeout":99}]},
        {"hooks":[{"type":"command","command":"if [ -f \"C:/h/scripts/hooks/end-session-wiki.sh\" ]; then bash \"C:/h/scripts/hooks/end-session-wiki.sh\"; fi","shell":"bash","timeout":30}]}
      ]
    }
  }' > "$1"
}

sa="$td/sa.json"; mk_se "$sa"
bash "$unwire" "$sa" >/dev/null; unse "$sa" >/dev/null
check "sessionend_unwire_only_ours: theirs kept, both ours gone" "$(se_cmds "$sa")" '["echo theirs"]'
check "sessionend_unwire_only_ours: trio gone with it" "$(jq '[.hooks.PreToolUse[]?.hooks[]?] | length' "$sa")" "0"
sb="$td/sb.json"
printf '%s' '{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"bash C:/h/scripts/hooks/end-session-wiki.sh"}]}]}}' > "$sb"
unse "$sb" >/dev/null
check "sessionend_unwire_only_ours: an emptied SessionEnd is deleted" "$(jq -c '.hooks | has("SessionEnd")' "$sb")" "false"

st="$td/st.json"; mk_se "$st"
bash "$unwire" "$st" >/dev/null
check "sessionend_toggle_off_leaves_it" "$(jq '[.hooks.SessionEnd[].hooks[]] | length' "$st")" "3"
mkdir -p "$td/rem/.claude"; mk_se "$td/rem/.claude/settings.json"
( cd "$td/cwd" && bash "$unwire" --scope project --target "$td/rem" >/dev/null )
check "sessionend_remediation_leaves_it" "$(jq '[.hooks.SessionEnd[].hooks[]] | length' "$td/rem/.claude/settings.json")" "3"

sg="$td/sg.json"
printf '%s' '{"hooks":{"SessionEnd":[{"matcher":"x","hooks":[{"type":"command","command":"echo a"},{"type":"command","command":"bash C:/h/scripts/hooks/end-session-wiki.sh"}]}]}}' > "$sg"
unse "$sg" >/dev/null
check "sessionend_shared_group_kept" "$(jq -c '[.hooks.SessionEnd[0].matcher, (.hooks.SessionEnd[0].hooks | map(.command))]' "$sg")" '["x",["echo a"]]'

sn="$td/sn.json"; printf '%s' '{"hooks":{}}' > "$sn"
check "sessionend: a row when nothing is there" "$(unse "$sn")" "  removed himmel SessionEnd hook (if present) -> $sn"
check "sessionend: dry-run row" "$(unse "$sn" 1)" "DRY: remove himmel SessionEnd hook from $sn"
check "sessionend: absent file is a no-op" "$(unse "$td/none.json"; echo "rc=$?")" "rc=0"
check "sessionend: absent file is not created" "$([ -e "$td/none.json" ] && echo yes || echo no)" "no"

for hv in '[]' '"x"' '1'; do
  sh="$td/nonobj.json"; jq -n --argjson h "$hv" '{hooks: $h}' > "$sh"; cp "$sh" "$sh.before"
  unse "$sh" >/dev/null; rc=$?
  check "sessionend_nonobject_hooks_untouched: hooks=$hv file byte-identical" "$(cmp -s "$sh" "$sh.before" && echo same || echo changed)" "same"
  check "sessionend_nonobject_hooks_untouched: hooks=$hv rc" "$rc" "0"
  check "sessionend_nonobject_hooks_untouched: hooks=$hv no temp left" "$([ -e "$sh.unwirehooks.tmp" ] && echo yes || echo no)" "no"
  bash "$unwire" "$sh" >/dev/null; rc=$?
  check "trio_nonobject_hooks_untouched: hooks=$hv file byte-identical" "$(cmp -s "$sh" "$sh.before" && echo same || echo changed)" "same"
  check "trio_nonobject_hooks_untouched: hooks=$hv rc" "$rc" "0"
done

sf="$td/jqfail.json"; printf '%s\n' '{"hooks":{"SessionEnd":[1]}}' > "$sf"; cp "$sf" "$sf.before"
out=$(unse "$sf" 2>/dev/null); rc=$?
check "sessionend_jq_failure_not_success: rc" "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
check "sessionend_jq_failure_not_success: no success row" "$(printf '%s' "$out" | grep -c 'removed himmel SessionEnd hook')" "0"
check "sessionend_jq_failure_not_success: file untouched" "$(cmp -s "$sf" "$sf.before" && echo same || echo changed)" "same"
check "sessionend_jq_failure_not_success: no temp left" "$([ -e "$sf.unwirehooks.tmp" ] && echo yes || echo no)" "no"
tf="$td/jqfail-trio.json"; printf '%s\n' '{"hooks":{"PreToolUse":"x"}}' > "$tf"; cp "$tf" "$tf.before"
out=$(bash "$unwire" "$tf" 2>/dev/null); rc=$?
check "trio_jq_failure_not_success: rc" "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
check "trio_jq_failure_not_success: no success row" "$(printf '%s' "$out" | grep -c 'removed UNIVERSAL himmel hooks')" "0"
check "trio_jq_failure_not_success: file untouched" "$(cmp -s "$tf" "$tf.before" && echo same || echo changed)" "same"
check "trio_jq_failure_not_success: no temp left" "$([ -e "$tf.unwirehooks.tmp" ] && echo yes || echo no)" "no"

mkc() {
  # shellcheck disable=SC2016  # literal $CLAUDE_PROJECT_DIR, as adopt writes it
  printf '%s' '{"hooks":{"PreToolUse":[
    {"matcher":"Bash","hooks":[
      {"type":"command","command":"bash \"$CLAUDE_PROJECT_DIR\"/scripts/hooks/auto-approve-safe-bash.sh"},
      {"type":"command","command":"bash \"$CLAUDE_PROJECT_DIR\"/scripts/hooks/block-unresolved-cr-merge.sh","timeout":120},
      {"type":"command","command":"bash /opt/rtk-hook-guard.sh"}]},
    {"matcher":"Edit|Write|MultiEdit|NotebookEdit","hooks":[{"type":"command","command":"bash \"$CLAUDE_PROJECT_DIR\"/scripts/hooks/block-edit-on-main.sh"}]},
    {"matcher":"Bash|PowerShell|Read|Grep","hooks":[{"type":"command","command":"bash \"$CLAUDE_PROJECT_DIR\"/scripts/hooks/block-read-secrets.sh"}]}
  ]}}' > "$1"
}
cmds() { jq -r '[.hooks.PreToolUse[].hooks[].command | capture("hooks/(?<n>[a-z-]+)[.]sh|(?<o>rtk-hook-guard)") | (.n // .o)] | sort | join(",")' "$1"; }
sc="$td/chain.json"; mkc "$sc"
bash "$unwire" "$sc" >/dev/null
check "chain_default_removes_only_trio" "$(cmds "$sc")" "block-unresolved-cr-merge,rtk-hook-guard"
sc2="$td/chain2.json"; mkc "$sc2"
bash "$unwire" "$sc2" 0 --chain >/dev/null
check "chain_flag_removes_all" "$(cmds "$sc2")" "rtk-hook-guard"
sc3="$td/chain3.json"; mkc "$sc3"; mkdir -p "$td/cproj/.claude"; cp "$sc3" "$td/cproj/.claude/settings.json"
bash "$unwire" --scope project --target "$td/cproj" --chain >/dev/null
check "chain_flag_project_scope" "$(cmds "$td/cproj/.claude/settings.json")" "rtk-hook-guard"

sline="$here/unwire-statusline.sh"
slj='{"statusLine":{"type":"command","command":"bash /h/scripts/where-are-we/statusline.sh"}}'
for how in chain sessionend statusline; do
  d="$td/link-$how"; mkdir -p "$d"
  case "$how" in
    chain)      mkc "$d/s.json"; tmpname=unwirehooks; run=(bash "$unwire" "$d/s.json" 0 --chain) ;;
    sessionend) mk "$d/s.json"; tmpname=unwirehooks; run=(bash "$unwire" --sessionend "$d/s.json") ;;
    statusline) printf '%s' "$slj" > "$d/s.json"; tmpname=unwiresl; run=(bash "$sline" "$d/s.json") ;;
  esac
  printf 'keep' > "$d/victim"
  ln -s "$d/victim" "$d/s.json.$tmpname.tmp"
  "${run[@]}" >/dev/null 2>&1
  check "$how: a planted temp-name link is not written through" "$(cat "$d/victim")" "keep"
  mv "$d/s.json" "$d/real.json"; ln -sf "$d/real.json" "$d/s.json"
  real_before=$(cat "$d/real.json")
  "${run[@]}" >/dev/null 2>&1
  check "$how: a symlinked target is refused" "$?" "1"
  check "$how: a symlinked target is left unchanged" "$(cat "$d/real.json")" "$real_before"
done

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
for how in chain sessionend sessionstart; do
  d="$td/mode-$how"; mkdir -p "$d"
  case "$how" in
    chain)        mkc "$d/s.json"; run=(bash "$unwire" "$d/s.json" 0 --chain) ;;
    sessionend)   printf '%s' '{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"bash /h/scripts/hooks/end-session-wiki.sh"}]}]}}' > "$d/s.json"; run=(bash "$unwire" --sessionend "$d/s.json") ;;
    sessionstart) mk "$d/s.json"; run=(bash "$unwire" --sessionstart "$d/s.json") ;;
  esac
  chmod 640 "$d/s.json"; before="$(cat "$d/s.json")"
  "${run[@]}" >/dev/null 2>&1
  check "$how: the unwrite changed the file" "$([ "$(cat "$d/s.json")" != "$before" ] && echo yes || echo no)" "yes"
  check "$how: the unwrite keeps the settings file mode" "$(mode_of "$d/s.json")" "640"
  check "$how: no temp file is left beside the settings" "$(find "$d" -maxdepth 1 -name '.settings-write.*' | wc -l | tr -d ' ')" "0"
done

rm -rf "$td"
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
