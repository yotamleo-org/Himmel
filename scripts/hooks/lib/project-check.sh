# shellcheck shell=bash
# Runs one check of a project: bash project-check.sh <check.sh>, the tool call on stdin.
# A call of Grok Build reaches the check in the form Claude Code uses.
set -u

if ! { [ -r "${BASH_SOURCE[0]%/*}/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/hook-jq.sh"; } 2>/dev/null; then echo "project-check.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

here="${BASH_SOURCE[0]%/*}"
call="$(cat; printf x)"
call="${call%x}"

form="$(printf '%s' "$call" | jq -r '
  if type == "object" and (.toolInputTruncated == true
      or (.tool_name | IN("Shell", "StrReplace", "Delete", "EditNotebook",
        "run_terminal_command", "read_file", "grep", "search_replace", "write"))
      or ((.tool_name | IN("Read", "Write", "Edit", "MultiEdit")) and (.tool_input | type) == "object" and (.tool_input | has("path") or (.file_path // "") == "")))
  then "translate" else "claude" end' 2>/dev/null)"

if [ "$form" != translate ]; then
  printf '%s' "$call" 2>/dev/null | bash "$1"
  exit
fi

# shellcheck source=scripts/lib/resolve-node.sh
# shellcheck disable=SC1091
if ! { [ -r "$here/../../lib/resolve-node.sh" ] && . "$here/../../lib/resolve-node.sh" && node="$(resolve_node)"; }; then
  echo "himmel: ${1##*/} needs Node.js to check this call, so the call was refused. Install Node.js and try again." >&2
  exit 2
fi
printf '%s' "$call" | "$node" "$here/project-check.js" "$1" || exit 2
