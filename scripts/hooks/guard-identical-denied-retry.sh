#!/usr/bin/env bash
# guard-identical-denied-retry.sh — PreToolUse hook (matcher "Bash"): deny a THIRD
# byte-identical Bash command once two earlier attempts of it were refused in this
# folder in this session, and point at the way out (himmel-ops:stuck-playbook).
#
# WHY: "two refusals of one command, then the stuck-playbook" is prose, and agents
# retry the same refused bytes anyway (traj/identical-retry telemetry). A third
# identical retry burns a turn and teaches nothing, so the harness refuses it.
#
# DETECTION: scans only the TAIL of the session transcript (last 4 MiB, last 400
# lines) for Bash tool_use rows with the same identity as the current call: a
# byte-identical input.command AND the same run_in_background, timeout and
# dangerouslyDisableSandbox (a call differing in any of them is a different call, so
# the backgrounded re-issue a foreground guard prescribes is never a repeat), and pairs each with its tool_result (same tool_use_id). A result counts as
# a denial when it is_error, does not start with "Exit code" (that is a command that
# ran and failed) and matches DENIAL_RE. DENIAL_RE and the "Exit code" rule are the
# ones in scripts/eval/lane-quality/trajectory.py (DENIAL_RE, denied()); the
# identical-retry meaning is denial_list() there. A result that is NOT a denial means
# the command ran, so it resets the count. Deny when the count is 2 or more.
#
# NO-VERDICT: two results judged nothing: auto mode's "The server-side auto mode
# classifier gave no verdict", and a PreToolUse refusal whose first line, after the
# harness's prefix, is a fixed "no answer" text of the harness, run-node.sh or
# run-hook-with-bash.js (judged_nothing below; a new such text belongs there). Each is
# neutral: it neither adds to the count nor resets it, so the same call can be sent
# again. Only those fixed texts are matched; any other wording is judged by the denial
# rules above.
#
# FAIL-OPEN: it runs on every Bash call and may only ever deny the precisely detected
# third identical command. Missing jq, an empty or unparseable payload, a missing or
# unreadable transcript, a tail window with no parseable rows (e.g. one oversized
# line) and every jq error all exit 0 silently.
#
# CLAUDE-ONLY: it parses the Claude Code transcript (tool_use / tool_result rows). The
# Codex wiring in .codex/hooks.json is inert there (no Codex transcript parsing) and
# the hook allows.
#
# No single-run bypass yet: it needs an entry in scripts/himmelctl/lib/bypass-flags.json.
#
# bash 3.2-compatible (no mapfile, no associative arrays).
set -uo pipefail

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-identical-denied-retry.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat 2>/dev/null) || exit 0 # swallow-ok: fail-open hook, an unreadable payload allows
[ -n "$input" ] || exit 0

fields=$(printf '%s' "$input" | jq -r '[.tool_name // "", .transcript_path // ""] | @tsv' 2>/dev/null) || exit 0 # swallow-ok: fail-open hook, an unparseable payload allows
tool=${fields%%$'\t'*}
transcript=${fields#*$'\t'}
[ "$tool" = "Bash" ] || exit 0
[ -n "$transcript" ] && [ -r "$transcript" ] && [ -f "$transcript" ] || exit 0

cmd=$(printf '%s' "$input" | jq -j '(.tool_input.command // empty), "x"' 2>/dev/null) || exit 0 # swallow-ok: fail-open hook, an unparseable payload allows
cmd=${cmd%x}
[ -n "$cmd" ] || exit 0

pcwd=$(printf '%s' "$input" | jq -j '.cwd // ""' 2>/dev/null) || exit 0 # swallow-ok: fail-open hook, an unparseable payload allows

params=$(printf '%s' "$input" | jq -c '.tool_input | {b: (.run_in_background // false), t: (.timeout // null), s: (.dangerouslyDisableSandbox // false)}' 2>/dev/null) || exit 0 # swallow-ok: fail-open hook, an unparseable payload allows
[ -n "$params" ] || exit 0

count=$(
    tail -c 4194304 "$transcript" 2>/dev/null | tail -n 400 2>/dev/null |
    jq -Rsr --arg cmd "$cmd" --argjson params "$params" --arg pcwd "$pcwd" '
      def txt: if (.content|type) == "string" then .content
               elif (.content|type) == "array" then ([.content[]? | .text? // ""] | join(""))
               else "" end;
      def noverdict:
        (.is_error == true)
        and (txt | sub("^\\s+"; "") | startswith("The server-side auto mode classifier gave no verdict"));
      def judged_nothing:
        (.is_error == true)
        and (txt | sub("^\\s+"; "")
             | startswith("PreToolUse:Bash hook error: [")
               and ([ split("]: ")[1:] | join("]: ") | split("\n")[] | select(startswith("run-hook-with-bash: SKIP ") | not) ][0] // ""
                    | test("^(failed|timed out); blocking because onFailure is \"block\"|^run-node\\.sh: (the guard chain ended without a verdict \\(exit |node was not found|stopped before the guards ran)|^himmel: (Node was not found, so |A file of himmel is missing or can'"'"'t be read \\(|The checks ended without an answer \\(code )|^run-hook-with-bash: (the runner failed: |failed to start |DENY [^ ]+ \\((failed to start |its output could not be read: |(the question whether this is a himmel project failed|entry deadline exhausted|budget=[0-9]+ms elapsed=[0-9]+ms|rc=[0-9]+|signal [A-Z0-9]+|exit [0-9]+|no answer within [0-9]+ ms|[0-9]+ ms left in this entry, its window is [0-9]+ ms)\\)))")));
      def denied:
        (.is_error == true)
        and ((txt | sub("^\\s+"; "") | startswith("Exit code")) | not)
        and (txt | test("requires? approval|needs approval|hook error|PreToolUse|permission|denied|refus|blocked|can'"'"'t be checked before it runs|did not consume"; "i"));
      [ split("\n")[] | (try fromjson catch empty) | (.type == "user") as $own | .cwd as $w | .message.content? | arrays | .[] | {$own, $w, it: .} ] as $items
      | reduce $items[] as {$own, $w, $it} ({ids: {}, seen: {}, n: 0};
          if ($it.type? == "tool_use") and ($it.name? == "Bash") and (($it.input.command? // null) == $cmd)
             and ({b: ($it.input.run_in_background? // false), t: ($it.input.timeout? // null), s: ($it.input.dangerouslyDisableSandbox? // false)} == $params)
          then .ids[$it.id] = true
          elif ($it.type? == "tool_result") and (.ids[$it.tool_use_id? // ""] // false)
             and (.seen[$it.tool_use_id] | not)
             and ($own or ($it | denied))
          then .seen[$it.tool_use_id] = true | (if ($it | noverdict) then .
                elif ($it | judged_nothing) then .
                elif ($it | denied)
                   and ($pcwd == "" or $w == null or $w == $pcwd)
                then .n += 1
                elif ($it | denied) then . else .n = 0 end)
          else . end)
      | .n' 2>/dev/null
) || exit 0
case "$count" in
    ''|*[!0-9]*) exit 0 ;;
esac
[ "$count" -ge 2 ] || exit 0

marks="${AFK_GRANT_DIR:-/var/lib/himmel/afk-grants}"
if [ -d "$marks" ] && command -v sha256sum >/dev/null 2>&1; then
    sha=$(printf '%s' "$cmd" | sha256sum 2>/dev/null) || sha=''  # swallow-ok: no hash means no exemption
    sha=${sha%% *}
    if [ "${#sha}" -eq 64 ]; then
        for m in "$marks/$sha".*; do
            if [ -f "$m" ] && [ ! -L "$m" ]; then exit 0; fi
            break
        done
    fi
fi

msg="Refusing a repeat: this exact command was already denied $count times in this folder in this session. Retrying the same bytes will be denied again. Stop and use the stuck-playbook instead (skill himmel-ops:stuck-playbook, docs/internals/stuck-playbook.md): rewrite the command as one different literal command, or route the blocker to the chief."
reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null) || exit 0 # swallow-ok: fail-open hook, no encoder means no deny
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
printf '%s\n' "$msg" >&2
exit 2
