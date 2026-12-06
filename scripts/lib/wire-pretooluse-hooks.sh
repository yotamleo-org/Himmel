#!/usr/bin/env bash
# wire-pretooluse-hooks.sh -- merge himmel's UNIVERSAL hooks into a Claude Code
# settings.json idempotently (HIMMEL install/uninstall symmetry). Extracted from
# adopt.sh's wire_settings so setup.sh and adopt.sh share ONE implementation.
#
# Three functions (wire_sessionend_hook, below, is the third):
#   wire_pretooluse_hooks <settings> <prefix> [<dry_run>]
#       Wire the PreToolUse trio (auto-approve-safe-bash, block-edit-on-main,
#       block-read-secrets), each as its own matcher stanza.
#   wire_sessionstart_hook <settings> <prefix> <hook-basename> [<dry_run>]
#       Wire ONE SessionStart hook object (e.g. inject-initiative.sh) into the
#       shared SessionStart hooks[] array.
#   wire_anchor_trio <settings> <anchor> <node> <bash> [<dry_run>]
#       Wire the anchor trio (the user-scope commands, node and bash baked in)
#       into <settings>, normally a project's gitignored settings.local.json.
#   repair_pretooluse_matchers <settings> <specs JSON>
#       adopt --repair-matchers: give a himmel hook whose stanzas leave one of
#       its canonical tools uncovered the canonical matcher (a shared stanza
#       loses the entry to a new canonical one); adopter entries never change.
#
# The hook-set list (WIRE_HOOK_SET_JSON) names every PreToolUse hook of the
# adopted chain: the trio, then the merge gate. `aliases` is append-only, so a
# renamed hook stays findable by unwire; test-hook-set-list.sh holds that every
# name in this file's and adopt.sh's history is in it. Read-only views (JSON,
# no writes):
#   --print-hook-set                                  the list
#   --print-chain <prefix>                            the chain specs
#   --print-trio <anchor> [--node <p>] [--bash <p>]   the anchor trio specs
#
# $prefix = command path prefix (literal, e.g. '$CLAUDE_PROJECT_DIR' for project
# scope or the himmel abs path for user scope). The hook path is FORWARD-SLASHED
# and QUOTED in the command: an unquoted Windows backslash path
# (`bash C:\Users\...\X.sh`) collapses when the hook command is parsed by a shell
# (`\U`->`U`), so the hook silently never fires.
#
# The command is a SHELL string, so the path is also SHELL-ESCAPED for the
# double-quoted context it lands in -- see WIRE_HOOK_CMD_JQ below.
#
# Dedup is by hook BASENAME with REPLACE semantics: re-running overwrites a
# previously-wired (incl. broken backslash, or moved-clone) himmel hook rather
# than appending a duplicate -- so a re-run repairs a bad install and never
# double-wires, even when the clone path changed (SC8).
#
# The PreToolUse block MERGES; it is never regenerated. himmel
# owns exactly ONE field of an entry it installed -- that entry's `command`
# string, which is what makes the moved-clone/backslash repair above possible.
# A hook registered under two DISTINCT matchers keeps BOTH registrations (dedup
# is per matcher, not per hook); only a repeat under a
# matcher that already carries it is dropped as a double-wire.
# Everything else belongs to the adopter and survives byte-for-byte: the
# stanza's `matcher` (never collapsed to the canonical string), the stanza's
# POSITION in the array, the entry's `timeout` and any other key it carries,
# and every foreign stanza or co-located foreign entry. A canonical stanza is
# APPENDED only for a himmel hook the target carries no entry for at all.
# Before this, the trio was deleted and three canonical stanzas re-appended --
# which silently rewrote a hand-curated hook block on any adopter who had one
# (the 2026-09-09 dogfood incident: matchers dropped, timeouts 60 -> 15).
#
# Reads NO script globals (the dry-run flag is an explicit param). Requires jq.
# Source it to call the functions directly, or invoke via bash (the BASH_SOURCE
# guard below dispatches `wire-pretooluse-hooks.sh <settings> <prefix>`).
set -euo pipefail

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
'

WIRE_HOOK_SET_JSON='[
  {"name":"auto-approve-safe-bash","matcher":"Bash","script":"scripts/hooks/auto-approve-safe-bash.sh","aliases":[]},
  {"name":"block-edit-on-main","matcher":"Edit|Write|MultiEdit|NotebookEdit","script":"scripts/hooks/block-edit-on-main.sh","aliases":[]},
  {"name":"block-read-secrets","matcher":"Bash|PowerShell|Read|Grep","script":"scripts/hooks/block-read-secrets.sh","aliases":[]},
  {"name":"block-unresolved-cr-merge","matcher":"Bash","script":"scripts/hooks/block-unresolved-cr-merge.sh","aliases":[]}
]'
WIRE_MERGE_GATE_NAME=block-unresolved-cr-merge

# shellcheck disable=SC2016  # a jq program: $set/$gate/$pfx/$e/$cmd are jq bindings
WIRE_CHAIN_SPECS_JQ='
  def ownpat($e): "scripts/hooks/(" + (([$e.name] + $e.aliases) | join("|")) + ")[.]sh";
  def gatecmd($s):
    "if [ -r \"$CLAUDE_PROJECT_DIR/" + $s + "\" ]; then bash \"$CLAUDE_PROJECT_DIR/" + $s
    + "\"; else echo \"himmel: merge gate missing -- re-run adopt.sh\" >&2; exit 2; fi";
  [ $set[] as $e
    | (if $e.name == $gate then gatecmd($e.script) else hookcmd($pfx; $e.name + ".sh") end) as $cmd
    | { name: $e.name, pat: ownpat($e), cmd: $cmd,
        stanza: { matcher: $e.matcher,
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

# shellcheck disable=SC2016  # a jq program: $spec/$st/$h/$r/$acc/$m/$specs are jq bindings, not shell expansions
WIRE_PRETOOLUSE_MERGE_JQ='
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
          out: (.out + (if ($r.hooks | length) > 0 then [$st | .hooks = $r.hooks] else [] end))}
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
  printf '%s\n' "$out" > "$settings.repair.tmp" && mv "$settings.repair.tmp" "$settings" || return 1
  echo "  repaired PreToolUse matchers -> $settings"
}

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

wire_anchor_trio() {
  local settings="$1" anchor="$2" node="$3" bashp="$4" dry_run="${5:-0}" specs
  command -v jq >/dev/null 2>&1 || { echo "wire-pretooluse-hooks: jq required" >&2; return 1; }
  specs=$(wire_trio_specs "$anchor" "$node" "$bashp") || return 1
  _wire_pretooluse_specs "$settings" "$specs" "$dry_run" \
    "DRY: merge the anchor guard trio into $settings (anchor: $anchor)"
}

_wire_pretooluse_specs() {
  local settings="$1" specs="$2" dry_run="$3" dry_msg="$4"
  if [[ "$dry_run" -eq 1 ]]; then
    echo "$dry_msg"
    return
  fi
  mkdir -p "$(dirname "$settings")"
  local base="{}"
  [[ -f "$settings" ]] && base=$(cat "$settings")
  if [ -n "$(printf '%s' "$base" | tr -d '[:space:]')" ] && ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
    echo "wire-pretooluse-hooks: $settings is not valid JSON -- refusing to overwrite" >&2
    return 1
  fi
  [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ] && base="{}"
  if printf '%s' "$base" | jq --argjson specs "$specs" "$WIRE_PRETOOLUSE_MERGE_JQ" \
    > "$settings.wirehooks.tmp" && mv "$settings.wirehooks.tmp" "$settings"; then
    local rows
    # shellcheck disable=SC2016  # a jq program: $pre/$specs/$spec/$st/$old are jq bindings
    rows=$(jq -c --argjson pre "$base" --argjson specs "$specs" '
      def carries($spec): (.hooks // []) | any(.[]; ((.command // "") | test($spec.pat)));
      ($pre.hooks.PreToolUse // []) as $pre_arr
      | ($pre.hooks.PreToolUse == null) as $cc
      | (.hooks.PreToolUse // []) as $post_arr
      | [ $specs[] as $spec
          | $post_arr[] | select(carries($spec)) as $st
          | ($pre_arr | map(select(carries($spec) and (.matcher == $st.matcher))) | .[0]) as $old
          | { pre: $old, post: $st, cc: $cc,
              op: (if $old == null then "insert" elif $old == $st then "noop" else "replace" end) } ]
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
  local settings="$1" prefix="$2" basename="$3" dry_run="${4:-0}"
  command -v jq >/dev/null 2>&1 || { echo "wire-pretooluse-hooks: jq required" >&2; return 1; }
  # shellcheck disable=SC1003
  local pfx="${prefix//'\'//}"
  if [[ "$dry_run" -eq 1 ]]; then
    echo "DRY: merge SessionStart hook $basename into $settings (prefix: $prefix)"
    return
  fi
  mkdir -p "$(dirname "$settings")"
  local base="{}"
  [[ -f "$settings" ]] && base=$(cat "$settings")
  if [ -n "$(printf '%s' "$base" | tr -d '[:space:]')" ] && ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
    echo "wire-pretooluse-hooks: $settings is not valid JSON -- refusing to overwrite" >&2
    return 1
  fi
  [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ] && base="{}"
  # shellcheck disable=SC2016  # a jq program: $pfx/$hook/$cmd are jq bindings
  if printf '%s' "$base" | jq --arg pfx "$pfx" --arg hook "$basename" \
    "$WIRE_HOOK_CMD_JQ"'
    hookcmd($pfx; $hook) as $cmd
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
  ' > "$settings.wirehooks.tmp" && mv "$settings.wirehooks.tmp" "$settings"; then
    local rows
    # shellcheck disable=SC2016  # a jq program: $pre/$pfx/$hook/$cmd/$old/$new are jq bindings
    rows=$(jq -c --argjson pre "$base" --arg pfx "$pfx" --arg hook "$basename" \
      "$WIRE_HOOK_CMD_JQ"'
      def objs($doc): [($doc.hooks.SessionStart // [])[] | (.hooks // [])[]];
      hookcmd($pfx; $hook) as $cmd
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
  ' > "$settings.wirehooks.tmp" && mv "$settings.wirehooks.tmp" "$settings"; then
    _wire_hooks_record_container "$settings" "$base" \
      || echo "wire-pretooluse-hooks: warning: provenance record failed (the SessionEnd hook is wired; uninstall will keep the hooks object)" >&2
  else
    rm -f "$settings.wirehooks.tmp"
    return 1
  fi
  echo "  wired SessionEnd end-session-wiki.sh -> $settings"
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "${1:-}" = "--print-hook-set" ]; then
    printf '%s\n' "$WIRE_HOOK_SET_JSON" | jq -c .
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
  else
    if [ "$#" -lt 2 ]; then
      echo "usage: wire-pretooluse-hooks.sh <settings-json-path> <command-prefix> [<dry_run>]" >&2
      exit 2
    fi
    wire_pretooluse_hooks "$1" "$2" "${3:-0}"
  fi
fi
