#!/usr/bin/env bash
# Starts a project's checks for one Antigravity call. Each argument is "<Claude tools>=<check file>".
# Antigravity reads any output as an answer: a pass prints nothing, a refusal is one JSON line, both exit 0.
set -u
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C

jq() { HOME=/dev/null command jq "$@"; }
repair="Run the himmel install for this project again."

refuse() {
  printf '%s' "$1" | jq -Rsc '{decision: "deny", reason: .}' 2>/dev/null ||
    printf '%s\n' '{"decision":"deny","reason":"himmel: the checks of this project need jq, so the call was refused. Install jq, then run the himmel install for this project again."}'
  exit 0
}

[ $# -gt 0 ] || refuse "himmel: no check was named for this project, so the call was refused. $repair"
root="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)" ||
  refuse "himmel: the folder of this project's checks cannot be read, so the call was refused. $repair"
export CLAUDE_PROJECT_DIR="$root"
tools="$root/scripts/harnesses/antigravity.json"
[ -r "$tools" ] || refuse "himmel: $tools is missing, so the call was refused. $repair"

# shellcheck disable=SC2016  # a jq program
plan="$(jq -rs --slurpfile harness "$tools" --arg home "${HOME:-}" '
  def text: type == "string" and length > 0;
  def plain: if test("^file:(//)?/(?!/)[^%?#]*\\z"; "i") then sub("^file:(//)?"; ""; "i") else . end;
  def no($why): "refuse", "himmel: \($why), so the call was refused.";
  (if length == 1 then .[0] else error("not one call") end)
  | .cwd as $cwd | .toolCall.name as $name | (.toolCall.args // {}) as $args
  | $harness[0].tool_map.tools as $tools
  | if ($name | text | not) or ($args | type) != "object" or ($cwd | text and startswith("/") | not) then
      no("this call names no tool, arguments or folder that the checks can read")
    elif $tools | has($name) then
      ($tools[$name].keys // {}) as $keys
      | if any($keys | to_entries[]; .value == "file_path" and ($args[.key] | text and (plain | test("^file:"; "i")))) then
          no("\($name) names its file by an address that the checks cannot read, not by a plain path")
        elif all($keys | keys[]; $args[.] | text) then
          $tools[$name].claude,
          ({hook_event_name: "PreToolUse", session_id: (.conversationId // ""), tool_use_id: (.toolCall.id // ""),
            cwd: $cwd, tool_name: $tools[$name].claude,
            tool_input: (reduce ($keys | to_entries[]) as $k ($args;
              .[$k.value] = ($args[$k.key]
                | if $k.value != "file_path" then . else plain end
                | if $k.value != "file_path" or startswith("/") then .
                  elif startswith("~/") then $home + .[1:]
                  else $cwd + "/" + . end)))} | tojson)
        else no("\($name) came without \($keys | keys | join(", "))") end
    elif ($name | startswith("mcp_")) or ($name | IN("call_mcp_tool", "list_resources", "search_web", "send_message",
        "ask_question", "exit_plan_mode", "update_steps", "schedule", "swarm", "run_workflow", "define_subagent", "manage_subagents")) then "pass"
    elif $name == "manage_task" and ($args.Action | IN("list", "status", "kill")) then "pass"
    elif $name == "read_resource" and ($args.Uri | text and test("^(?!file:)[a-z][a-z0-9+.-]*:"; "i")) then "pass"
    else no("the checks of this project cannot read a \($name) call like this one") end
' 2>/dev/null)" || refuse "himmel: the checks could not read this call, so it was refused. If this happens again: $repair"

nl='
'
tool="${plan%%"$nl"*}"
call="${plan#*"$nl"}"
case "$tool" in
  pass) exit 0 ;;
  refuse) refuse "$call Use run_command, read_file, edit_file or write_file." ;;
  '') refuse "himmel: the checks could not read this call, so it was refused. If this happens again: $repair" ;;
esac

cd "$(printf '%s' "$call" | jq -r .cwd)" 2>/dev/null ||
  refuse "himmel: the folder of this call cannot be opened, so the call was refused."

ran=0
for entry in "$@"; do
  case "|${entry%%=*}|" in *"|$tool|"*) ;; *) continue ;; esac
  ran=1
  name="${entry#*=}"
  check="$root/scripts/hooks/$name"
  [ -r "$check" ] || refuse "himmel: the check $name is missing, so the call was refused. $repair"
  code=0
  said="$(printf '%s' "$call" | bash "$check" 2>&1)" || code=$?
  if [ "$code" -eq 0 ] &&
    ! printf '%s\n' "$said" | grep -Eq '"permissionDecision"[[:space:]]*:[[:space:]]*"deny"|"decision"[[:space:]]*:[[:space:]]*"block"'; then
    continue
  fi
  case "$code" in
    0|2) refuse "${said:-himmel: the check $name refused this call and gave no reason.}" ;;
    *) refuse "himmel: the check $name could not run (exit $code), so the call was refused. $repair $said" ;;
  esac
done
[ "$ran" -eq 1 ] || [ "$tool" = Agent ] || refuse "himmel: no check of this project covers a $tool call, so it was refused. $repair"
exit 0
