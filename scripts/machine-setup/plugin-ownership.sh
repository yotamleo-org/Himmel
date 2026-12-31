#!/usr/bin/env bash

_PLUGIN_OWNERSHIP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

_plugin_ownership_read() {
  local scope="$1" list owned other units u spec why verdict since ledger inst late file paths p here gone lines
  set +e +u
  set +o pipefail
  # shellcheck source=../lib/provenance-read.sh
  . "$_PLUGIN_OWNERSHIP_DIR/../lib/provenance-read.sh" || return 1
  prov_read_load >/dev/null 2>&1 || return 1
  trap prov_read_cleanup EXIT
  if [ "$PROV_READ_STATE" != ok ]; then
    jq -cn --arg w "${PROV_READ_REASON:-$PROV_READ_STATE}" '{why:$w, owned:[], other:{}}'
    return 0
  fi
  if [ "$PROV_READ_BAD_ROWS" != 0 ]; then
    jq -cn --arg w "the install record has $PROV_READ_BAD_ROWS unreadable line(s)" '{why:$w, owned:[], other:{}}'
    return 0
  fi
  list="$(mktemp "$PROV_READ_FOLD.XXXXXX")" || return 1
  prov_read_owned "$list" || { rm -f "$list"; return 1; }
  owned="$(awk -F'\t' -v s="$scope" '$1=="plugin" && $3==s {print $2}' "$list" | jq -Rsc 'split("\n") | map(rtrimstr("\r") | select(length>0))')"
  rm -f "$list"
  ledger="$(prov_ledger_path)" || return 1
  file="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
  paths="$(jq -R -r 'try (fromjson | select(.op == "register" and .kind == "plugin") | .path | strings) catch empty' "$ledger" | tr -d '\r' | sort -u)" || return 1
  here=""
  gone=""
  while IFS= read -r p; do
    case "$p" in /*|[A-Za-z]:/*) ;; *) gone="$gone$p"$'\n'; continue ;; esac
    if [ "$p" -ef "$file" ]; then here="$here$p"$'\n'
    elif [ ! -e "$p" ]; then gone="$gone$p"$'\n'
    fi
  done <<<"$paths"
  here="$(jq -Rsc 'split("\n") | map(select(length>0))' <<<"$here")" || return 1
  gone="$(jq -Rsc 'split("\n") | map(select(length>0))' <<<"$gone")" || return 1
  lines="$(jq -R -s -c --arg s "$scope" --argjson here "$here" --argjson gone "$gone" '
    def written_for_this_file: .path as $p | any($here[]; . == $p);
    split("\n") | map(try fromjson catch null) | map(select(. != null)) | to_entries
    | (map(select(.value.op == "uninstall-begin") | .key) | max // -1) as $last
    | map(select(.value.op == "register" and .value.kind == "plugin" and .value.cli_scope == $s and (.value.unit | type) == "string"))
    | { since: ([ .[] | select(.key > $last) | .value | select(.preexisted == false and written_for_this_file) | {key: .unit, value: .t} ] | from_entries),
        elsewhere: (map(.value) | group_by(.unit) | map(select(any(.[]; written_for_this_file) | not)
          | {key: .[0].unit, value: (
              [ .[] | .path | strings | select(length > 0) ] as $p
              | if ($p | length) == 0 then "its install record line names no settings file"
                elif any($p[]; . as $x | any($gone[]; . == $x) | not) then "the install record has it for another settings file"
                else "its install record line names a settings file that cannot be found" end)}) | from_entries),
        before: (map(.value) | group_by(.unit) | map([ .[] | select(written_for_this_file) ]
          | select(length > 0 and all(.[]; .preexisted == true)) | .[0].unit)) }' "$ledger")" || return 1
  since="$(jq -c '.since' <<<"$lines")" || return 1
  inst="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
  late="$(jq -c --arg s "$scope" --slurpfile f "$inst" '
    def secs: try (sub("[.][0-9]+Z$"; "Z") | fromdateiso8601) catch null;
    def margin_for_a_line_written_after_the_install_in_whole_seconds: 2;
    def longest_time_between_an_install_and_its_record_line: 3600;
    ($f[0].plugins | objects) as $all
    | with_entries(.key as $k | (.value | secs) as $line | .value = (
        [$all[$k] | arrays | .[] | objects | select(.scope == $s) | .installedAt | secs] as $at
        | if ($at | length) == 0 then "Claude Code lists no install of it at user scope, so its install time is unknown"
          elif $line == null or any($at[]; . == null) then "its install time at user scope cannot be read"
          elif ($at | max) > $line + margin_for_a_line_written_after_the_install_in_whole_seconds then "it was installed again after himmel installed it"
          elif ($at | max) < $line - longest_time_between_an_install_and_its_record_line then "its install time is more than an hour before the record line"
          else "" end))' <<<"$since" 2>/dev/null)" || late=""
  if [ -z "$late" ]; then
    why="Claude Code's installed_plugins.json cannot be read, so its install time is unknown"
    [ -e "$inst" ] || why="Claude Code's installed_plugins.json is missing, so its install time is unknown"
    late="$(jq -c --arg w "$why" 'with_entries(.value = $w)' <<<"$since")" || return 1
  fi
  other='{}'
  units="$(prov_read_units --kind plugin)" || return 1
  units="$(jq -c --arg s "$scope" 'select((.fields.cli_scope // "") == $s)' <<<"$units")" || return 1
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    spec="$(jq -r '.unit // ""' <<<"$u")" || return 1
    spec=${spec%$'\r'}
    why=""
    if [ "$(jq -r '.fields.preexisted | type' <<<"$u" | tr -d '\r')" != boolean ]; then
      why="the install record does not say whether it was there before himmel"
    elif jq -e --arg k "$spec" '.elsewhere | has($k)' <<<"$lines" >/dev/null; then
      why="$(jq -r --arg k "$spec" '.elsewhere[$k]' <<<"$lines")" || return 1
      why=${why%$'\r'}
    elif [ "$(jq -r '.ours' <<<"$u" | tr -d '\r')" != true ]; then
      why="it was there before himmel"
    elif jq -e --arg k "$spec" '.before | index([$k]) != null' <<<"$lines" >/dev/null; then
      why="it was there before himmel"
    elif ! jq -e --arg k "$spec" 'has($k)' <<<"$since" >/dev/null; then
      why="himmel has not installed it since it was last uninstalled"
    elif ! jq -e --arg k "$spec" 'index($k) != null' <<<"$owned" >/dev/null; then
      verdict="$(prov_read_verdict "$u" 2>/dev/null)"
      why="the install record no longer matches it (${verdict:-unreadable})"
    else
      why="$(jq -r --arg k "$spec" '.[$k]' <<<"$late")" || return 1
      why=${why%$'\r'}
    fi
    [ -n "$why" ] || continue
    owned="$(jq -c --arg k "$spec" 'map(select(. != $k))' <<<"$owned")"
    other="$(jq -c --arg k "$spec" --arg w "$why" '.[$k] = $w' <<<"$other")"
  done <<<"$units"
  jq -cn --argjson o "$owned" --argjson x "$other" '{why:"", owned:$o, other:$x}'
}

plugin_ownership_json() {
  local out
  out="$(_plugin_ownership_read "${1:-user}")" || out=""
  if ! jq -e '(.owned | type) == "array"' <<<"$out" >/dev/null 2>&1; then
    out='{"why":"the install record could not be read","owned":[],"other":{}}'
  fi
  printf '%s\n' "$out"
}
