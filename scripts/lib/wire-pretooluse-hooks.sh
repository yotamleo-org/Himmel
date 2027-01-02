#!/usr/bin/env bash
# wire-pretooluse-hooks.sh -- merge himmel's UNIVERSAL hooks into a Claude Code
# settings.json idempotently (HIMMEL install/uninstall symmetry). The
# PreToolUse hooks are wired, each as its own matcher stanza.
set -euo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "wire-pretooluse-hooks.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

# shellcheck disable=SC2016  # a jq program: $p/$pfx/$rel are jq bindings, not shell expansions
WIRE_HOOK_CMD_JQ='
  def shesc($p):
    $p | split("\\") | join("\\\\")
       | split("\"") | join("\\\"")
       | split("$")  | join("\\$")
       | split("`")  | join("\\`");
  def hookcmd($pfx; $rel):
    ((if $pfx == "$CLAUDE_PROJECT_DIR" then $pfx else shesc($pfx) end)
      + "/scripts/hooks/" + shesc($rel)) as $p
    | "if [ -f \"" + $p + "\" ]; then bash \"" + $p
      + "\"; else echo \"himmel: hook script missing (" + $p
      + ") -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)\" >&2; exit 0; fi";
  def usercmd($pfx; $node; $bash; $rel):
    (shesc($pfx) + "/scripts/hooks/guardrail-skip-in-himmel.js") as $skip
    | "if [ -x \"" + shesc($node) + "\" ] && [ -f \"" + $skip + "\" ]; then GUARDRAIL_BASH=\"" + shesc($bash) + "\" \""
      + shesc($node) + "\" \"" + $skip + "\" \"" + shesc($pfx) + "/scripts/hooks/" + shesc($rel) + "\"; el" + hookcmd($pfx; $rel);
  def started($check):
    "$CLAUDE_PROJECT_DIR/scripts/hooks/lib/project-check.sh" as $starter
    | "if [ -f \"" + $starter + "\" ]; then bash \"" + $starter + "\" " + $check
      + "; else echo \"himmel: " + $starter + " is missing, so the call was refused. Run the himmel install for this project again.\" >&2; exit 2; fi";
  def projectcmd($rel):
    hookcmd("$CLAUDE_PROJECT_DIR"; $rel)
    | sub("then bash (?<check>\"[^\"]+\");"; "then " + started(.check) + ";");
'

WIRE_HOOK_SET_JSON='[
  {"name":"auto-approve-safe-bash","matcher":"Bash","script":"scripts/hooks/auto-approve-safe-bash.sh","aliases":[]},
  {"name":"block-edit-on-main","matcher":"Edit|Write|MultiEdit|NotebookEdit","script":"scripts/hooks/block-edit-on-main.sh","aliases":[]},
  {"name":"block-read-secrets","matcher":"Bash|Read|Grep","script":"scripts/hooks/block-read-secrets.sh","aliases":[]},
  {"name":"block-unresolved-cr-merge","matcher":"Bash","script":"scripts/hooks/block-unresolved-cr-merge.sh","aliases":[]}
]'
WIRE_MERGE_GATE_NAME=block-unresolved-cr-merge
WIRE_STARTER_FILES_JSON='[
  "scripts/hooks/lib/project-check.sh",
  "scripts/hooks/lib/hook-jq.sh",
  "scripts/hooks/lib/project-check.js",
  "scripts/hooks/lib/harness-tool-translate.js",
  "scripts/hooks/lib/harness-tool-map.json",
  "scripts/lib/resolve-node.sh"
]'

# shellcheck disable=SC2016  # a jq program: $set/$gate/$pfx/$e/$cmd are jq bindings
WIRE_CHAIN_SPECS_JQ='
  def ownpat($e): "scripts/hooks/(" + (([$e.name] + $e.aliases) | join("|")) + ")[.]sh";
  def gatecmd($s):
    "if [ -r \"$CLAUDE_PROJECT_DIR/" + $s + "\" ]; then " + started("\"$CLAUDE_PROJECT_DIR/" + $s + "\"")
    + "; else echo \"himmel: merge gate missing -- re-run adopt.sh\" >&2; exit 2; fi";
  ($pfx == "$CLAUDE_PROJECT_DIR") as $project
  | [ $set[] as $e
    | (if $e.name == $gate then gatecmd($e.script)
       elif $project then projectcmd($e.name + ".sh")
       else hookcmd($pfx; $e.name + ".sh") end) as $cmd
    | (if $project and $e.name == "block-edit-on-main" then "StrReplace|Delete|EditNotebook" else "" end) as $more
    | { name: $e.name, pat: ownpat($e), cmd: $cmd, more: $more,
        stanza: { matcher: ($e.matcher + (if $more == "" then "" else "|" + $more end)),
                  hooks: [ { type: "command", command: $cmd }
                           + (if $e.name == $gate then { timeout: 120 } else {} end) ] } } ]
'

# shellcheck disable=SC2016  # a jq program: $set/$gate/$anchor/$node/$bash/$e/$cmd are jq bindings
WIRE_TRIO_SPECS_JQ='
  def ownpat($e): "guardrail-skip-in-himmel[.]js\" \"[^\"]*scripts/hooks/(" + (([$e.name] + $e.aliases) | join("|")) + ")[.]sh\"$";
  [ $set[] | select(.name != $gate) as $e
    | ("GUARDRAIL_BASH=" + ($bash | tojson) + " " + ($node | tojson) + " "
       + (($anchor + "/scripts/hooks/guardrail-skip-in-himmel.js") | tojson) + " "
       + (($anchor + "/" + $e.script) | tojson)) as $cmd
    | { name: $e.name, pat: ownpat($e), cmd: $cmd,
        stanza: { matcher: $e.matcher, hooks: [ { type: "command", command: $cmd } ] } } ]
'

# shellcheck disable=SC2016  # a jq program: $set/$gate/$codex/$m/$t/$e/$cmd are jq bindings, the rest is text for sh
WIRE_CODEX_SPECS_JQ='
  def codexmatcher($m):
    ($m | split("|")) as $t
    | $t + [ $codex[0].tool_map.tools | to_entries[]
             | select((.value.claude | IN($t[])) and (.key | IN($t[]) | not)) | .key ]
    | join("|");
  def codexcmd($script):
    "sh -c \u0027for r in \"$(git rev-parse --show-toplevel)\" \"$(git rev-parse --git-common-dir)/..\" \"$PWD\"; do [ -f \"$r/.codex/run-hook.sh\" ] && break; done 2>/dev/null; "
    + "bash \"$r/.codex/run-hook.sh\" \"$@\" || printf \"%s\\n\" \"{\\\"decision\\\":\\\"block\\\",\\\"reason\\\":\\\"himmel: the checks of this project could not run here, so the call was refused. Run the himmel install for this project again.\\\"}\"\u0027"
    + " run-hook.sh --sandbox " + $script;
  def literal: gsub("(?<c>[^A-Za-z0-9 ])"; "\\" + .c);
  [ $set[] as $e
    | codexcmd($e.script | sub("^.*/"; "")) as $cmd
    | { name: $e.name,
        pat: ("\\A" + (codexcmd("") | literal) + "(" + ([$e.name, $e.aliases[]] | join("|")) + ")[.]sh\\z"),
        cmd: $cmd,
        stanza: { matcher: codexmatcher($e.matcher), hooks: [ { type: "command", command: $cmd, timeout: (if $e.name == $gate then 120 else 60 end) } ] } } ]
'

WIRE_ANTIGRAVITY_KEY=himmel-project-checks
# shellcheck disable=SC2016  # a jq program: $spec/$cmd/$head/$own are jq bindings
WIRE_ANTIGRAVITY_OURS_JQ='
  def ours($spec): ($spec.PreToolUse[0].hooks[0].command) as $cmd
    | ($cmd | sub("( \u0027[^\u0027]*\u0027)+\\z"; "")) as $head
    | (.PreToolUse?[0]?.hooks?[0]?.command? // "") as $own
    | ($own | type == "string" and startswith($head) and (.[($head | length):] | test("\\A( \u0027[^\u0027]*\u0027)+\\z")))
      and ((try (.PreToolUse[0].hooks[0] |= (.command = $cmd | if .timeout == 60 and ($own | contains("block-unresolved-cr-merge.sh") | not) then .timeout = $spec.PreToolUse[0].hooks[0].timeout else . end)) catch null) == $spec);
'
# shellcheck disable=SC2016  # a jq program: $set is a jq binding, the rest is text for sh
WIRE_ANTIGRAVITY_SPEC_JQ='
  "sh -c \u0027{ g=\"$(git rev-parse --path-format=absolute --git-common-dir)\"; for r in \"$(git rev-parse --show-toplevel)\" \"$g/..\"; do [ -n \"$g\" ] && [ -f \"$r/scripts/harnesses/antigravity-checks.sh\" ] && [ \"$(git -C \"$r\" rev-parse --path-format=absolute --git-common-dir)\" = \"$g\" ] && break; r=; done; } 2>/dev/null; "
  + "bash \"$r/scripts/harnesses/antigravity-checks.sh\" \"$@\" || printf \"%s\\n\" \"{\\\"decision\\\":\\\"deny\\\",\\\"reason\\\":\\\"himmel: the checks of this project could not run here, so the call was refused. Run the himmel install for this project again.\\\"}\"\u0027"
  + " antigravity-checks.sh"
  + ([ $set[] | " \u0027\(.matcher)=\(.script | sub("^.*/"; ""))\u0027" ] | add)
  | { PreToolUse: [ { matcher: "*", hooks: [ { type: "command", command: ., timeout: 180 } ] } ] }
'

wire_chain_specs() {
  # shellcheck disable=SC1003
  local pfx="${1//'\'//}"
  jq -n --arg pfx "$pfx" --argjson set "$WIRE_HOOK_SET_JSON" --arg gate "$WIRE_MERGE_GATE_NAME" \
    "$WIRE_HOOK_CMD_JQ$WIRE_CHAIN_SPECS_JQ"
}

wire_trio_specs() {
  local anchor="${1%/}"
  jq -n --arg anchor "$anchor" --arg node "$2" --arg bash "$3" \
    --argjson set "$WIRE_HOOK_SET_JSON" --arg gate "$WIRE_MERGE_GATE_NAME" "$WIRE_TRIO_SPECS_JQ"
}

wire_codex_specs() {
  jq -n --argjson set "$WIRE_HOOK_SET_JSON" --arg gate "$WIRE_MERGE_GATE_NAME" \
    --slurpfile codex "$(dirname "${BASH_SOURCE[0]}")/../harnesses/codex.json" "$WIRE_CODEX_SPECS_JQ"
}

wire_antigravity_spec() {
  jq -nc --argjson set "$WIRE_HOOK_SET_JSON" "$WIRE_ANTIGRAVITY_SPEC_JQ"
}

# shellcheck disable=SC2016  # a jq program: $spec/$st/$h/$r/$acc/$m/$specs are jq bindings, not shell expansions
WIRE_PRETOOLUSE_MERGE_JQ='
  def current($spec):
    def ours: (.command // "") | test($spec.pat);
    ((.matcher // "") | split("|")) as $has
    | (($spec.more // "" | split("|")) - $has) as $missing
    | if $missing != [] and any($has[]; . == "Edit" or . == "Write") and any(.hooks[]; ours)
    then (select(any(.hooks[]; ours | not)) | .hooks |= map(select(ours | not))),
      (.hooks |= map(select(ours)) | .matcher += "|" + ($missing | join("|")))
    else . end;
  def wire($spec):
    (reduce .[] as $st ({seen: [], out: []};
       ($st.matcher) as $m
       | (reduce ($st.hooks // [])[] as $h ({seen: .seen, hooks: []};
            if (($h.command // "") | test($spec.pat))
            then (if (.seen | any(. == $m))
                  then .
                  else {seen: (.seen + [$m]), hooks: (.hooks + [$h | .command = $spec.cmd])}
                  end)
            else {seen: .seen, hooks: (.hooks + [$h])}
            end)) as $r
       | {seen: $r.seen,
          out: (.out + (if ($r.hooks | length) > 0 then [$st | .hooks = $r.hooks | current($spec)] else [] end))}
     )) as $acc
    | if ($acc.seen | length) > 0 then $acc.out else ($acc.out + [$spec.stanza]) end;
  .hooks = (.hooks // {})
  | .hooks.PreToolUse = (reduce $specs[] as $spec ((.hooks.PreToolUse // []); wire($spec)))
'

# shellcheck disable=SC2016  # a jq program: $specs/$spec/$m/$t/$arr/$ms/$h/$i/$first are jq bindings
WIRE_REPAIR_MATCHERS_JQ='
  def covers($m; $t): ($m // "") as $m | ($m == "" or $m == "*" or ($t | test("^(?:" + $m + ")$")));
  def owns($spec): (.command // "") | test($spec.pat);
  def carries($spec): any((.hooks // [])[]; owns($spec));
  def repair($spec):
    . as $arr
    | [ $arr[] | select(carries($spec)) | .matcher ] as $ms
    | ($spec.stanza.matcher | split("|")) as $tools
    | if ($ms | length) == 0 or all($tools[]; . as $t | any($ms[]; covers(.; $t))) then $arr
      else
        ([ $arr | to_entries[] | select(.value | carries($spec)) | .key ] | .[0]) as $first
        | ([ $arr[$first].hooks[] | select(owns($spec)) ] | .[0]) as $h
        | (all($arr[$first].hooks[]; owns($spec))) as $alone
        | [ $arr | to_entries[]
            | if .key == $first and $alone then .value | .matcher = $spec.stanza.matcher | .hooks = [$h]
              elif (.value | carries($spec)) then (.value | .hooks |= map(select(owns($spec) | not)))
                | select((.hooks | length) > 0)
              else .value end ]
          + (if $alone then [] else [ { matcher: $spec.stanza.matcher, hooks: [$h] } ] end)
      end;
  if (.hooks.PreToolUse | type) == "array"
  then .hooks.PreToolUse = (reduce $specs[] as $spec (.hooks.PreToolUse; repair($spec)))
  else . end
'

repair_pretooluse_matchers() {
  local settings="$1" specs="$2" dry="${3:-0}" out
  [[ -f "$settings" ]] || return 0
  out=$(jq --argjson specs "$specs" "$WIRE_REPAIR_MATCHERS_JQ" "$settings") || {
    echo "wire-pretooluse-hooks: $settings is not valid JSON -- not repaired" >&2; return 1; }
  if [ "$(printf '%s' "$out" | jq -cS .)" = "$(jq -cS . "$settings")" ]; then
    echo "  matchers already cover every tool -> $settings"
    return 0
  fi
  if [ "$dry" = 1 ]; then
    echo "DRY: repair PreToolUse matchers -> $settings"
    return 0
  fi
  printf '%s\n' "$out" | atomic_settings_write "$settings" || return 1
  echo "  repaired PreToolUse matchers -> $settings"
}

# shellcheck source=scripts/lib/settings-write.sh
. "$(dirname "${BASH_SOURCE[0]}")/settings-write.sh"
# shellcheck source=scripts/lib/provenance.sh
. "$(dirname "${BASH_SOURCE[0]}")/provenance.sh"
# shellcheck source=scripts/lib/claude-config-dir.sh
. "$(dirname "${BASH_SOURCE[0]}")/claude-config-dir.sh"

_wire_hooks_scope() {
  local d c
  d="$(cd "$(dirname "$1")" && pwd -P)"
  for c in "$(claude_config_dir)" "$HOME/.claude"; do
    if [ -n "$c" ] && [ "$d" = "$(cd "$c" 2>/dev/null && pwd -P)" ]; then echo user; return 0; fi
  done
  echo project
}

_wire_hooks_record() {
  local settings="$1" unit="$2" rows="$3" scope r op old new cc
  local -a pre
  scope="$(_wire_hooks_scope "$settings")" || return 1
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    op="$(printf '%s' "$r" | jq -r .op)"
    old="$(printf '%s' "$r" | jq -c .pre)"
    new="$(printf '%s' "$r" | jq -c .post)"
    cc="$(printf '%s' "$r" | jq -r .cc)"
    case "$op" in
      insert)  pre=(--pre-absent) ;;
      noop)    pre=(--pre-json "$old") ;;
      *)       pre=(--pre-json "$old" --backup) ;;
    esac
    prov_record "$op" json-elem "$settings" --unit "$unit" --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-pretooluse-hooks.sh \
      --field "container_created=$cc" \
      --field "elem_sha=$(jq -nc --arg s "$(prov_sha_json "$new")" '$s')" \
      "${pre[@]}" --post-json "$new" || return 1
  done <<< "$rows"
}

_wire_hooks_record_container() {
  local settings="$1" base="$2" scope hooks_pre
  hooks_pre="$(printf '%s' "$base" | jq -c 'select(type == "object" and has("hooks")) | .hooks')"
  [ -z "$hooks_pre" ] || [ "$hooks_pre" = null ] || return 0
  scope="$(_wire_hooks_scope "$settings")" || return 1
  if [ -z "$hooks_pre" ]; then
    prov_record create json-key "$settings" --unit /hooks --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-pretooluse-hooks.sh --pre-absent \
      --post-json "$(jq -c .hooks "$settings")"
  else
    prov_record replace json-key "$settings" --unit /hooks --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-pretooluse-hooks.sh --pre-json null --backup \
      --post-json "$(jq -c .hooks "$settings")"
  fi
}

wire_pretooluse_hooks() {
  local settings="$1" prefix="$2" dry_run="${3:-0}"
  command -v jq >/dev/null 2>&1 || { echo "wire-pretooluse-hooks: jq required" >&2; return 1; }
  local specs
  specs=$(wire_chain_specs "$prefix" | jq -c --arg gate "$WIRE_MERGE_GATE_NAME" 'map(select(.name != $gate))') || return 1
  _wire_pretooluse_specs "$settings" "$specs" "$dry_run" \
    "DRY: merge 3 PreToolUse hook stanzas into $settings (prefix: $prefix)"
}

wire_user_hooks() {
  local settings="$1" clone="$2" dry_run="${3:-0}" node bashp specs
  command -v jq >/dev/null 2>&1 || { echo "wire-pretooluse-hooks: jq required" >&2; return 1; }
  node="$(command -v node || true)"; bashp="$(command -v bash || true)"
  case "$node" in
    ''|/usr/bin/node|/bin/node|/usr/local/bin/node|/opt/homebrew/bin/node) ;;
    *) node="$("$node" -p 'process.execPath.split(path.sep).join("/")' 2>/dev/null || true)" ;;
  esac
  if [[ -z "$node" ]]; then
    wire_pretooluse_hooks "$settings" "$clone" "$dry_run" || return 1
    wire_sessionstart_hook "$settings" "$clone" inject-initiative.sh "$dry_run"
    return
  fi
  # shellcheck disable=SC1003
  local pfx="${clone//'\'//}"
  # shellcheck disable=SC2016  # a jq program: $pfx/$node/$bash/$gate/$cmd are jq bindings
  specs=$(wire_chain_specs "$clone" | jq -c --arg gate "$WIRE_MERGE_GATE_NAME" --arg pfx "$pfx" --arg node "$node" --arg bash "$bashp" \
    "$WIRE_HOOK_CMD_JQ"'map(select(.name != $gate) | usercmd($pfx; $node; $bash; .name + ".sh") as $cmd
      | .cmd = $cmd | .stanza.hooks[0].command = $cmd)') || return 1
  _wire_pretooluse_specs "$settings" "$specs" "$dry_run" \
    "DRY: merge 3 PreToolUse hook stanzas into $settings (prefix: $clone)" || return 1
  wire_sessionstart_hook "$settings" "$clone" inject-initiative.sh "$dry_run" "$node" "$bashp"
}

wire_anchor_trio() {
  local settings="$1" anchor="$2" node="$3" bashp="$4" dry_run="${5:-0}" specs
  command -v jq >/dev/null 2>&1 || { echo "wire-pretooluse-hooks: jq required" >&2; return 1; }
  specs=$(wire_trio_specs "$anchor" "$node" "$bashp") || return 1
  _wire_pretooluse_specs "$settings" "$specs" "$dry_run" \
    "DRY: merge the anchor guard trio into $settings (anchor: $anchor)"
}

wire_codex_hooks() {
  local settings="$1" dry_run="${2:-0}" specs
  specs=$(wire_codex_specs) || return 1
  repair_pretooluse_matchers "$settings" "$specs" "$dry_run" >/dev/null || return 1
  _wire_pretooluse_specs "$settings" "$specs" "$dry_run" "DRY: merge the Codex checks into $settings"
}

wire_antigravity_hooks() {
  local settings="$1" dry_run="${2:-0}" spec base="" old op=insert
  local -a pre=(--pre-absent)
  spec=$(wire_antigravity_spec) || return 1
  settings_link_refused "$settings" && return 1
  if [[ -e "$settings" ]]; then base=$(cat "$settings") || return 1; fi
  base=$(jq -cs '.[0] // {}' <<<"$base") || return 1
  # shellcheck disable=SC2016  # a jq program: $k is a jq binding
  old=$(jq -c --arg k "$WIRE_ANTIGRAVITY_KEY" '.[$k] // empty' <<<"$base") || return 1
  # shellcheck disable=SC2016  # a jq program: $spec is a jq binding
  if [[ -n "$old" ]] && jq -e --argjson spec "$spec" '. == $spec' <<<"$old" >/dev/null; then
    echo "  the Antigravity checks are already in $settings"
    return 0
  fi
  if [[ -n "$old" ]] && ! jq -e --argjson spec "$spec" "$WIRE_ANTIGRAVITY_OURS_JQ"' ours($spec)' <<<"$old" >/dev/null; then
    echo "wire-pretooluse-hooks: $settings has an entry of your own named $WIRE_ANTIGRAVITY_KEY -- give it another name, then install again" >&2
    return 1
  fi
  if [[ "$dry_run" -eq 1 ]]; then
    echo "DRY: merge the Antigravity checks into $settings"
    return 0
  fi
  if [[ -n "$old" ]]; then op=replace; pre=(--pre-json "$old" --backup); fi
  mkdir -p "$(dirname "$settings")" || return 1
  # shellcheck disable=SC2016  # a jq program: $k/$spec are jq bindings
  jq --arg k "$WIRE_ANTIGRAVITY_KEY" --argjson spec "$spec" '.[$k] = $spec' <<<"$base" \
    | atomic_settings_write "$settings" || return 1
  prov_record "$op" json-key "$settings" --unit "/$WIRE_ANTIGRAVITY_KEY" --scope project --class code \
    --row project-settings --writer wire-pretooluse-hooks.sh "${pre[@]}" --post-json "$spec" \
    || echo "wire-pretooluse-hooks: warning: provenance record failed (the Antigravity checks are wired)" >&2
  echo "  wired the Antigravity checks -> $settings"
}

_wire_pretooluse_specs() {
  local settings="$1" specs="$2" dry_run="$3" dry_msg="$4"
  if [[ "$dry_run" -eq 1 ]]; then
    echo "$dry_msg"
    return
  fi
  settings_link_refused "$settings" && return 1
  mkdir -p "$(dirname "$settings")"
  local base="{}"
  [[ -f "$settings" ]] && base=$(cat "$settings")
  if [ -n "$(printf '%s' "$base" | tr -d '[:space:]')" ] && ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
    echo "wire-pretooluse-hooks: $settings is not valid JSON -- refusing to overwrite" >&2
    return 1
  fi
  [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ] && base="{}"
  if printf '%s' "$base" | jq --argjson specs "$specs" "$WIRE_PRETOOLUSE_MERGE_JQ" \
    | atomic_settings_write "$settings"; then
    local rows
    # shellcheck disable=SC2016  # a jq program: $pre/$specs/$spec/$st/$old are jq bindings
    rows=$(jq -c --argjson pre "$base" --argjson specs "$specs" '
      def carries($spec): (.hooks // []) | any(.[]; ((.command // "") | test($spec.pat)));
      def older($spec): all(.hooks[]; (.command // "") | test($spec.pat) and contains("\"$CLAUDE_PROJECT_DIR/scripts/hooks/"));
      ($pre.hooks.PreToolUse // []) as $pre_arr
      | ($pre.hooks.PreToolUse == null) as $cc
      | (.hooks.PreToolUse // []) as $post_arr
      | [ $specs[] as $spec
          | $post_arr[] | select(carries($spec)) as $st
          | ($pre_arr | map(select(carries($spec) and (.matcher == $st.matcher))) | .[0]) as $old
          | { pre: $old, post: $st, cc: $cc,
              op: (if $old == null then "insert" elif $old == $st then "noop"
                   elif ($old | older($spec)) then "insert" else "replace" end) } ]
      | unique_by(.post) | .[]
    ' "$settings") \
      && _wire_hooks_record_container "$settings" "$base" \
      && _wire_hooks_record "$settings" /hooks/PreToolUse "$rows" \
      || echo "wire-pretooluse-hooks: warning: provenance record failed (the hooks are wired; uninstall will keep them)" >&2
  else
    return 1
  fi
  echo "  wired PreToolUse hooks -> $settings"
}

wire_sessionstart_hook() {
  local settings="$1" prefix="$2" basename="$3" dry_run="${4:-0}" node="${5:-}" bashp="${6:-}"
  command -v jq >/dev/null 2>&1 || { echo "wire-pretooluse-hooks: jq required" >&2; return 1; }
  # shellcheck disable=SC1003
  local pfx="${prefix//'\'//}"
  if [[ "$dry_run" -eq 1 ]]; then
    echo "DRY: merge SessionStart hook $basename into $settings (prefix: $prefix)"
    return
  fi
  settings_link_refused "$settings" && return 1
  mkdir -p "$(dirname "$settings")"
  local base="{}"
  [[ -f "$settings" ]] && base=$(cat "$settings")
  if [ -n "$(printf '%s' "$base" | tr -d '[:space:]')" ] && ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
    echo "wire-pretooluse-hooks: $settings is not valid JSON -- refusing to overwrite" >&2
    return 1
  fi
  [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ] && base="{}"
  # shellcheck disable=SC2016  # a jq program: $pfx/$hook/$cmd are jq bindings
  if printf '%s' "$base" | jq --arg pfx "$pfx" --arg hook "$basename" --arg node "$node" --arg bash "$bashp" \
    "$WIRE_HOOK_CMD_JQ"'
    (if $node == "" then hookcmd($pfx; $hook) else usercmd($pfx; $node; $bash; $hook) end) as $cmd
    | ("scripts/hooks/" + shesc($hook)) as $needle
    | ("scripts/hooks/" + $hook) as $legacy
    | .hooks = (.hooks // {})
    | .hooks.SessionStart = ((.hooks.SessionStart // [])
        | map(.hooks = ((.hooks // [])
            | map(select((.command // "") | (contains($needle) or contains($legacy)) | not))))
        | map(select((.hooks | length) > 0)))
    | (.hooks.SessionStart | map(has("matcher") | not) | index(true)) as $idx
    | if $idx == null
      then .hooks.SessionStart += [{"hooks":[{"type":"command","command":$cmd}]}]
      else .hooks.SessionStart[$idx].hooks += [{"type":"command","command":$cmd}]
      end
  ' | atomic_settings_write "$settings"; then
    local rows
    # shellcheck disable=SC2016  # a jq program: $pre/$pfx/$hook/$cmd/$old/$new are jq bindings
    rows=$(jq -c --argjson pre "$base" --arg pfx "$pfx" --arg hook "$basename" --arg node "$node" --arg bash "$bashp" \
      "$WIRE_HOOK_CMD_JQ"'
      def objs($doc): [($doc.hooks.SessionStart // [])[] | (.hooks // [])[]];
      (if $node == "" then hookcmd($pfx; $hook) else usercmd($pfx; $node; $bash; $hook) end) as $cmd
      | ("scripts/hooks/" + shesc($hook)) as $needle
      | ("scripts/hooks/" + $hook) as $legacy
      | (objs($pre) | map(select((.command // "") | (contains($needle) or contains($legacy)))) | .[0]) as $old
      | (objs(.) | map(select(.command == $cmd)) | .[0]) as $new
      | select($new != null)
      | { pre: $old, post: $new, cc: ($pre.hooks.SessionStart == null),
          op: (if $old == null then "insert" elif $old == $new then "noop" else "replace" end) }
    ' "$settings") \
      && _wire_hooks_record_container "$settings" "$base" \
      && _wire_hooks_record "$settings" /hooks/SessionStart "$rows" \
      || echo "wire-pretooluse-hooks: warning: provenance record failed (the hook is wired; uninstall will keep it)" >&2
  else
    return 1
  fi
  echo "  wired SessionStart $basename -> $settings"
}

wire_sessionend_hook() {
  local settings="$1" clone="$2" dry_run="${3:-0}" se_pat
  command -v jq >/dev/null 2>&1 || { echo "wire-pretooluse-hooks: jq required" >&2; return 1; }
  # shellcheck disable=SC1003
  local pfx="${clone//'\'//}"
  if [[ "$dry_run" -eq 1 ]]; then
    echo "DRY: merge SessionEnd hook end-session-wiki.sh into $settings (prefix: $clone)"
    return
  fi
  se_pat="$( . "$(dirname "${BASH_SOURCE[0]}")/unwire-pretooluse-hooks.sh" >/dev/null 2>&1; printf '%s' "${_UNWIRE_SE_PAT:-}" )"
  [ -n "$se_pat" ] || { echo "wire-pretooluse-hooks: no SessionEnd pattern from unwire-pretooluse-hooks.sh" >&2; return 1; }
  settings_link_refused "$settings" && return 1
  mkdir -p "$(dirname "$settings")"
  local base="{}"
  [[ -f "$settings" ]] && base=$(cat "$settings") # read-sink-ok: the caller-named settings.json under the operator-selected target, merged in place
  if [ -n "$(printf '%s' "$base" | tr -d '[:space:]')" ] && ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
    echo "wire-pretooluse-hooks: $settings is not valid JSON -- refusing to overwrite" >&2
    return 1
  fi
  [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ] && base="{}"
  # shellcheck disable=SC2016  # a jq program: $pfx/$pat/$cmd/$acc/$g/$h are jq bindings
  if printf '%s' "$base" | jq --arg pfx "$pfx" --arg pat "$se_pat" \
    "$WIRE_HOOK_CMD_JQ"'
    hookcmd($pfx; "end-session-wiki.sh") as $cmd
    | .hooks = (.hooks // {})
    | (reduce (.hooks.SessionEnd // [])[] as $g ({seen: false, out: []};
        (reduce ($g.hooks // [])[] as $h ({seen: .seen, hooks: []};
            if (($h.command // "") | test($pat))
            then (if .seen then . else {seen: true, hooks: (.hooks + [$h | .command = $cmd])} end)
            else {seen: .seen, hooks: (.hooks + [$h])}
            end)) as $r
        | {seen: $r.seen,
           out: (.out + (if ($r.hooks | length) > 0 or ($g.hooks // [] | length) == 0 then [$g | .hooks = $r.hooks] else [] end))}
      )) as $acc
    | .hooks.SessionEnd = (if $acc.seen then $acc.out
        else ($acc.out + [{"hooks":[{"type":"command","command":$cmd,"shell":"bash","timeout":30}]}]) end)
  ' | atomic_settings_write "$settings"; then
    _wire_hooks_record_container "$settings" "$base" \
      || echo "wire-pretooluse-hooks: warning: provenance record failed (the SessionEnd hook is wired; uninstall will keep the hooks object)" >&2
  else
    return 1
  fi
  echo "  wired SessionEnd end-session-wiki.sh -> $settings"
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "${1:-}" = "--print-hook-set" ]; then
    printf '%s\n' "$WIRE_HOOK_SET_JSON" | jq -c .
  elif [ "${1:-}" = "--print-starter-files" ]; then
    printf '%s\n' "$WIRE_STARTER_FILES_JSON" | jq -c .
  elif [ "${1:-}" = "--print-chain" ]; then
    [ "$#" -eq 2 ] || { echo "usage: wire-pretooluse-hooks.sh --print-chain <prefix>" >&2; exit 2; }
    wire_chain_specs "$2" | jq -c .
  elif [ "${1:-}" = "--print-trio" ]; then
    [ "$#" -ge 2 ] || { echo "usage: wire-pretooluse-hooks.sh --print-trio <anchor> [--node <p>] [--bash <p>]" >&2; exit 2; }
    anchor="$2"; shift 2
    node_p="$(command -v node || true)"; bash_p="$(command -v bash || true)"
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --node) [ "$#" -ge 2 ] || exit 2; node_p="$2"; shift 2 ;;
        --bash) [ "$#" -ge 2 ] || exit 2; bash_p="$2"; shift 2 ;;
        *) echo "wire-pretooluse-hooks: unknown flag: $1" >&2; exit 2 ;;
      esac
    done
    wire_trio_specs "$anchor" "$node_p" "$bash_p" | jq -c .
  elif [ "${1:-}" = "--sessionend" ]; then
    shift
    if [ "$#" -lt 2 ]; then
      echo "usage: wire-pretooluse-hooks.sh --sessionend <settings> <clone> [<dry_run>]" >&2
      exit 2
    fi
    wire_sessionend_hook "$1" "$2" "${3:-0}"
  elif [ "${1:-}" = "--sessionstart" ]; then
    shift
    if [ "$#" -lt 3 ]; then
      echo "usage: wire-pretooluse-hooks.sh --sessionstart <settings> <prefix> <hook-basename> [<dry_run>]" >&2
      exit 2
    fi
    wire_sessionstart_hook "$1" "$2" "$3" "${4:-0}"
  elif [ "${1:-}" = "--user" ]; then
    shift
    if [ "$#" -lt 2 ]; then
      echo "usage: wire-pretooluse-hooks.sh --user <settings> <clone> [<dry_run>]" >&2
      exit 2
    fi
    wire_user_hooks "$1" "$2" "${3:-0}"
  else
    if [ "$#" -lt 2 ]; then
      echo "usage: wire-pretooluse-hooks.sh <settings-json-path> <command-prefix> [<dry_run>]" >&2
      exit 2
    fi
    wire_pretooluse_hooks "$1" "$2" "${3:-0}"
  fi
fi
