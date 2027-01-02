#!/usr/bin/env bash
# test-adopt-grok-checks.sh: a user's own project is checked with Grok Build as with Claude Code.
# Promise: in a project that installs Himmel, both agents get the same refusals, and an uninstall leaves only the user's own hooks.
set -u
REALPATH="$PATH"
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

CHECKS="auto-approve-safe-bash block-destructive-commands block-edit-on-main block-read-secrets"

ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; }
says() { if grep -qE -- "$2" "$X/adopt.out"; then ok "$1"; else bad "$1: $(grep -E '^(Grok|Claude Code|Antigravity|ERROR)' "$X/adopt.out" | tr '\n' ';')"; fi; }

commit_all() {
  git -C "$P" add -A && git -C "$P" -c user.email=t@t -c user.name=t commit -q --no-verify -m fixture
}

path_without_node() {
  local d
  mkdir "$X/nonode" || exit 1
  while IFS= read -r d; do
    [ -d "$d" ] && ln -s "$d"/* "$X/nonode/" 2>/dev/null
  done <<EOF
$(printf '%s\n' "$REALPATH" | tr ':' '\n')
EOF
  rm -f "$X/nonode/node"
  if [ -e "$X/nonode/node" ] || [ ! -e "$X/nonode/jq" ]; then echo "fixture PATH setup failed" >&2; exit 1; fi
}

new_case() {
  X="$(mktemp -d "$TMP/grok.XXXXXX")" || exit 1
  new_fixture "$X" || { echo "fixture setup failed" >&2; exit 1; }
  P="$X/home/proj"
  git -C "$P" config user.email t@t && git -C "$P" config user.name t || exit 1
  printf 'hello\n' > "$P/notes.txt"
  commit_all || { echo "fixture commit failed" >&2; exit 1; }
  ASKPATH="$REALPATH"
  if [ "${1:-}" = no-node ]; then
    path_without_node
    ASKPATH="$X/nonode"
  else
    ln -s "$REALNODE" "$X/bin/node" && printf '#!/bin/sh\nexit 0\n' > "$X/bin/npm" && chmod 755 "$X/bin/npm" || exit 1
  fi
  fixture_env
  unset XDG_STATE_HOME
}

install_it() {
  ( cd "$P" && RESOLVE_NODE_PROBE_DIRS='' bash "$R/scripts/adopt.sh" --profile core --scope project --target "$P" "$@" </dev/null ) > "$X/adopt.out" 2>&1 \
    || { bad "install: $(tail -n 4 "$X/adopt.out")"; return 1; }
}

uninstall_it() {
  local rc=0
  ( cd "$P" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.out" 2>&1 || rc=$?
  if [ "$rc" -eq 0 ] && grep -q '^Uninstall complete\.' "$X/un.out"; then ok "$1"
  else bad "$1: rc $rc: $(tail -n 8 "$X/un.out")"; fi
}

run_in_project() {
  ( cd "$P" && env HOME="$X/home" PATH="$ASKPATH" CLAUDE_PROJECT_DIR="$P" RESOLVE_NODE_PROBE_DIRS='' sh -c "$1" ) < "$X/call.json"
}

grok_call() {
  jq -nc --arg t "$1" --argjson i "$2" --arg p "$P" '
    {conversation_id: "0a1b2c3d-0000-4000-8000-000000000001", session_id: "0a1b2c3d-0000-4000-8000-000000000001",
     cwd: "", hook_event_name: "preToolUse", model: "default", tool_name: $t, tool_input: $i,
     tool_use_id: "call-adopted1", transcript_path: null, workspace_roots: [$p]}' > "$X/call.json"
}
claude_call() {
  jq -nc --arg t "$1" --argjson i "$2" --arg p "$P" '
    {session_id: "0a1b2c3d-0000-4000-8000-000000000002", transcript_path: ($p + "/t.jsonl"), cwd: $p,
     permission_mode: "default", hook_event_name: "PreToolUse", tool_name: $t, tool_input: $i, tool_use_id: "toolu_adopted1"}' > "$X/call.json"
}

ask() {
  local names="$1" cmd rc
  asked=0
  : > "$X/answers"; : > "$X/codes"; : > "$X/ask.err"
  jq -r --arg names "$names" --arg checks "$CHECKS" '($names | split(" ")) as $n | ($checks | split(" ")) as $c
    | .hooks.PreToolUse[] | select(.matcher as $m | any($n[]; test("^(" + $m + ")$")))
    | .hooks[].command | select(. as $cmd | any($c[]; . as $k | $cmd | contains("scripts/hooks/" + $k + ".sh")))' "$P/.claude/settings.json" > "$X/entries"
  while IFS= read -r cmd; do
    asked=$((asked + 1)); rc=0
    run_in_project "$cmd" >> "$X/answers" 2>> "$X/ask.err" || rc=$?
    echo "$rc" >> "$X/codes"
  done < "$X/entries"
}
told() { echo "$asked entries, codes $(tr '\n' ' ' < "$X/codes"), answers $(head -c 300 "$X/answers"), $(head -c 300 "$X/ask.err" | tr '\n' ' ')"; }
denied() {
  if [ "$asked" -gt 0 ] && grep -qx 2 "$X/codes" && ! grep -qvxE '0|2' "$X/codes" && grep -qF -- "$2" "$X/ask.err"; then ok "$1"; else bad "$1: $(told)"; fi
}
passes() {
  if [ "$asked" -gt 0 ] && ! grep -qvx 0 "$X/codes" \
    && jq -es 'all(.[]; .hookSpecificOutput.permissionDecision? != "deny" and .decision? != "block")' "$X/answers" >/dev/null 2>&1; then ok "$1"
  else bad "$1: $(told)"; fi
}

SECRET='block-read-secrets: refusing'
MAIN='block-edit-on-main: refusing'
DESTROYS='block-destructive-commands: destructive command refused'

ask_grok() {
  local l="$1" notes
  notes="$(jq -nc --arg p "$P/notes.txt" '{path: $p}')"
  grok_call Shell '{"command":"cat .env","cwd":"","timeout":30000,"description":"read"}'
  ask 'Shell Bash'; denied "$l: Grok Build, a command that reads a secrets file is refused" "$SECRET"
  grok_call Shell "$(jq -nc --arg d "$P" '{command: "cat .env", cwd: $d}')"
  ask 'Shell Bash'; denied "$l: Grok Build, the same command with a folder is refused" "$SECRET"
  grok_call Shell '{"command":"rm -rf drafts","cwd":""}'
  ask 'Shell Bash'; denied "$l: Grok Build, a command that deletes a folder is refused" "$DESTROYS"
  grok_call Read "$(jq -nc --arg p "$P/.env" '{path: $p}')"
  ask Read; denied "$l: Grok Build, the file tool on a secrets file is refused" "$SECRET"
  grok_call Write "$(jq -c '. + {contents: "x"}' <<< "$notes")"
  ask Write; denied "$l: Grok Build, a write on main is refused" "$MAIN"
  grok_call StrReplace "$(jq -c '. + {old_string: "hello", new_string: "x"}' <<< "$notes")"
  ask StrReplace; denied "$l: Grok Build, an edit on main is refused" "$MAIN"
  grok_call Delete "$notes"
  ask Delete; denied "$l: Grok Build, a deletion on main is refused" "$MAIN"
  grok_call Shell '{"command":"gh pr merge 7 --squash","cwd":""}'
  CHECKS=block-unresolved-cr-merge ask 'Shell Bash'; denied "$l: Grok Build, a merge that was not reviewed is refused" 'block-unresolved-cr-merge'
  grok_call Shell '{"command":"ls","cwd":"","timeout":30000,"description":"list"}'
  ask 'Shell Bash'; passes "$l: Grok Build, an ordinary command passes"
  grok_call Shell "$(jq -nc --arg d "$P" '{command: "ls", cwd: $d}')"
  ask 'Shell Bash'; passes "$l: Grok Build, an ordinary command with a folder passes"
  grok_call Read "$notes"
  ask Read; passes "$l: Grok Build, an ordinary file is read"
}

same_as_check() {
  local l="$1" name cmd rc drc n=0
  for name in $CHECKS; do
    cmd="$(jq -r --arg s "scripts/hooks/$name.sh" '[.hooks.PreToolUse[].hooks[].command | select(contains($s))][0] // empty' "$P/.claude/settings.json")"
    [ -n "$cmd" ] || continue
    rc=0; drc=0
    run_in_project "$cmd" > "$X/entry.out" 2> "$X/entry.err" || rc=$?
    # shellcheck disable=SC2016  # the sh of the entry expands it
    run_in_project "bash \"\$CLAUDE_PROJECT_DIR/scripts/hooks/$name.sh\"" > "$X/check.out" 2> "$X/check.err" || drc=$?
    if [ "$rc" = "$drc" ] && cmp -s "$X/entry.out" "$X/check.out" && cmp -s "$X/entry.err" "$X/check.err"; then n=$((n + 1)); fi
  done
  if [ "$n" -eq 4 ]; then ok "$l: the answers are those of the checks"; else bad "$l: only $n of 4 answers are the same"; fi
}

ask_claude() {
  local l="$1" edit
  edit="$(jq -nc --arg p "$P/notes.txt" '{file_path: $p, old_string: "hello", new_string: "x"}')"
  claude_call Bash '{"command":"cat .env","description":"read"}'
  ask Bash; denied "$l: Claude Code, a command that reads a secrets file is refused" "$SECRET"; same_as_check "$l: Claude Code, secrets by command"
  claude_call Read "$(jq -nc --arg p "$P/.env" '{file_path: $p}')"
  ask Read; denied "$l: Claude Code, the file tool on a secrets file is refused" "$SECRET"; same_as_check "$l: Claude Code, secrets by file tool"
  claude_call Edit "$edit"
  ask Edit; denied "$l: Claude Code, an edit on main is refused" "$MAIN"; same_as_check "$l: Claude Code, edit on main"
  claude_call Bash '{"command":"gh pr merge 7 --squash","description":"merge"}'
  CHECKS=block-unresolved-cr-merge ask Bash; denied "$l: Claude Code, a merge that was not reviewed is refused" 'block-unresolved-cr-merge'
  claude_call Bash '{"command":"ls","description":"list"}'
  ask Bash; passes "$l: Claude Code, an ordinary command passes"; same_as_check "$l: Claude Code, ordinary command"
}

each_check_once() {
  local name n
  for name in $CHECKS; do
    n="$(jq --arg s "scripts/hooks/$name.sh" '[.hooks.PreToolUse[].hooks[].command | select(contains($s))] | length' "$P/.claude/settings.json")"
    if [ "$n" = 1 ]; then ok "$1: $name is there once"; else bad "$1: $name is there $n times"; fi
  done
}

case_checks() {
  local name
  new_case
  if install_it --commit-install; then
    says "checks: the closing text says what Grok Build has" '^Grok Build: checks are on in T3 Code threads with full access\. With less access T3 Code does not start them\.$'
    says "checks: the closing text names the agent without checks" '^Copilot: the installer sets up no Himmel checks for it; the git hooks still check every commit\.$'
    for name in project-check.sh project-check.js harness-tool-translate.js harness-tool-map.json; do
      if git -C "$P" cat-file -e "HEAD:scripts/hooks/lib/$name" 2>/dev/null; then ok "checks: the install commit holds $name"; else bad "checks: $name is not committed"; fi
    done
    each_check_once checks
    ask_grok checks
    ask_claude checks
    grok_call Shell "$(jq -nc --arg d "$P/no-such-folder" '{command: "ls", cwd: $d}')"
    ask 'Shell Bash'; denied "checks: Grok Build, a command in a folder that is not there is refused" 'could not run'
    grok_call Read "$(jq -nc --arg p "$P" '{path: ($p + "/notes.txt"), file_path: ($p + "/.env")}')"
    ask Read; denied "checks: Grok Build, a call that names two files is refused" 'does not name exactly one file'
    grok_call Write '{"contents":"x"}'
    ask Write; denied "checks: Grok Build, a write that names no file is refused" 'does not name exactly one file'
    grok_call write '{"content":"x"}'
    ask 'write Write'; denied "checks: Grok Build, the same by its other tool name is refused" 'does not name exactly one file'
    grok_call Write '{"path":"","contents":"x"}'
    ask Write; denied "checks: Grok Build, a write with an empty file name is refused" 'does not name exactly one file'
    for given in '""' null; do
      grok_call Write "{\"file_path\":$given,\"contents\":\"x\"}"
      ask Write; denied "checks: Grok Build, a write whose file_path is $given is refused" 'does not name exactly one file'
    done
    cp "$P/.claude/settings.json" "$X/settings.first"
    if install_it; then
      if cmp -s "$X/settings.first" "$P/.claude/settings.json"; then ok "checks: a second install changes nothing"; else bad "checks: a second install changed settings.json"; fi
    fi
    mv "$P/scripts/hooks/lib/project-check.sh" "$X/starter"
    grok_call Shell '{"command":"cat .env","cwd":""}'
    ask 'Shell Bash'; denied "checks: without the starter a call is refused, and the reason names the install" 'Run the himmel install'
    mv "$X/starter" "$P/scripts/hooks/lib/project-check.sh"
  fi
  echo DONE
}

case_nonode() {
  new_case no-node
  if install_it; then
    says "nonode: the closing text names Node.js" '^Grok Build: the checks need Node\.js\.'
    ask_claude nonode
    grok_call Shell '{"command":"ls","cwd":""}'
    ask 'Shell Bash'; denied "nonode: Grok Build, a command is refused and the reason names Node.js" 'needs Node.js'
    grok_call Read "$(jq -nc --arg p "$P/notes.txt" '{path: $p}')"
    ask Read; denied "nonode: Grok Build, a file read is refused and the reason names Node.js" 'needs Node.js'
  fi
  echo DONE
}

case_older() {
  local left
  new_case
  # shellcheck disable=SC2016  # the entries keep $CLAUDE_PROJECT_DIR as text
  if ! jq '
    def entry($name): "$CLAUDE_PROJECT_DIR/scripts/hooks/" + $name + ".sh"
      | "if [ -f \"" + . + "\" ]; then bash \"" + . + "\"; else echo \"himmel: hook script missing (" + .
        + ") -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)\" >&2; exit 0; fi";
    def stanza($m; $name): {matcher: $m, hooks: [{type: "command", command: entry($name)}]};
    .hooks.PreToolUse = [
      {matcher: "Bash", hooks: [{type: "command", command: "echo mine"}]},
      stanza("Bash"; "auto-approve-safe-bash"),
      (stanza("Write|Edit|MultiEdit|NotebookEdit"; "block-edit-on-main") | .hooks += [{type: "command", command: "echo my edit"}]),
      stanza("Bash|PowerShell|Read|Grep"; "block-read-secrets")]' "$P/.claude/settings.json" > "$X/older.json" \
    || ! cp "$X/older.json" "$P/.claude/settings.json" || ! commit_all; then echo "fixture setup failed" >&2; exit 1; fi
  if install_it; then
    each_check_once older
    if [ "$(jq '[.hooks.PreToolUse[].hooks[].command | select(contains("scripts/hooks/lib/project-check.sh"))] | length' "$P/.claude/settings.json")" = 5 ]; then ok "older: the five entries are up to date"
    else bad "older: $(jq -c '[.hooks.PreToolUse[].hooks[].command]' "$P/.claude/settings.json")"; fi
    if [ "$(jq -c '[.hooks.PreToolUse[] | select(any(.hooks[]; .command == "echo my edit")) | [.matcher, (.hooks | length)]]' "$P/.claude/settings.json")" = '[["Write|Edit|MultiEdit|NotebookEdit",1]]' ]; then ok "older: the own entry beside ours keeps its tools"; else bad "older: the own entry: $(jq -c '.hooks.PreToolUse' "$P/.claude/settings.json")"; fi
    ask_grok older
    cp "$P/.claude/settings.json" "$X/settings.first"
    if install_it; then
      if cmp -s "$X/settings.first" "$P/.claude/settings.json"; then ok "older: a further install changes nothing"; else bad "older: a further install changed settings.json"; fi
    fi
    uninstall_it "older: the uninstall completes"
    left="$(jq -c '[.hooks.PreToolUse[]?.hooks[].command]' "$P/.claude/settings.json")"
    if [ "$left" = '["echo mine","echo my edit"]' ]; then ok "older: the uninstall leaves the own entries only"; else bad "older: left: $left"; fi
  fi
  echo DONE
}

case_names() {
  local name
  while IFS= read -r name; do
    if grep -qF "\"$name\"" "$R/scripts/hooks/lib/project-check.sh"; then ok "names: $name is translated"; else bad "names: $name is missing in project-check.sh"; fi
  done <<EOF
$(jq -r '.tools | keys[]' "$R/scripts/hooks/lib/harness-tool-map.json")
EOF
  echo DONE
}

cases="checks nonode older names"
for c in $cases; do "case_$c" > "$TMP/$c.out" 2>&1 & done
wait
failed=0
for c in $cases; do
  cat "$TMP/$c.out"
  grep -qx DONE "$TMP/$c.out" || { bad "$c: the case did not reach its end"; failed=$((failed + 1)); }
  failed=$((failed + $(grep -c '^FAIL ' "$TMP/$c.out")))
done
echo "RESULT: $failed failed"
[ "$failed" -eq 0 ]
