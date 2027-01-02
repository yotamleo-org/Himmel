#!/usr/bin/env bash
# test-adopt-antigravity-checks.sh: a project install gives Antigravity the checks that Claude Code gets.
# Promise: in a project that installs Himmel, Antigravity refuses what the checks refuse, and an uninstall leaves only the user's own files.
set -u
REALPATH="$PATH"
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

KEY=himmel-project-checks
STARTER=scripts/harnesses/antigravity-checks.sh
IN_PLACE='^Antigravity: checks are in place\.$'
LEFT_ALONE='^Antigravity: this install set up no checks, because .agents/hooks.json is a link or not a valid hook file\.'

ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; }
says() { if grep -qE -- "$2" "$X/adopt.out"; then ok "$1"; else bad "$1: $(grep -E '^(Antigravity|Grok|ERROR)' "$X/adopt.out" | tr '\n' ';')"; fi; }

inside() { ( cd "$1" && find . -mindepth 1 | sed 's#^\./##' | sort | tr '\n' ' ' ); }

commit_all() {
  git -C "$P" add -A && git -C "$P" -c user.email=t@t -c user.name=t commit -q --no-verify -m fixture
}

new_case() {
  X="$(mktemp -d "$TMP/antigravity.XXXXXX")" || exit 1
  new_fixture "$X" || { echo "fixture setup failed" >&2; exit 1; }
  P="$X/home/proj"
  git -C "$P" config user.email t@t && git -C "$P" config user.name t || exit 1
  printf 'hello\n' > "$P/notes.txt"
  mkdir "$P/sub" && printf 'deep\n' > "$P/sub/deep.txt" || exit 1
  commit_all || { echo "fixture commit failed" >&2; exit 1; }
  ln -s "$REALNODE" "$X/bin/node" && printf '#!/bin/sh\nexit 0\n' > "$X/bin/npm" && chmod 755 "$X/bin/npm" || exit 1
  fixture_env
  unset XDG_STATE_HOME
  ASKPATH="$REALPATH"
}

install_it() {
  ( cd "$P" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$P" "$@" </dev/null ) > "$X/adopt.out" 2>&1 \
    || { bad "install: $(tail -n 4 "$X/adopt.out")"; return 1; }
}

uninstall_it() {
  local rc=0
  ( cd "$P" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.out" 2>&1 || rc=$?
  if [ "$rc" -eq 0 ] && grep -q '^Uninstall complete\.' "$X/un.out"; then ok "$1"
  else bad "$1: rc $rc: $(tail -n 8 "$X/un.out")"; fi
}

start_entry() {
  local checkout="$1" cmd
  rc=none
  : > "$X/answer"
  cmd="$(jq -r --arg k "$KEY" '.[$k].PreToolUse[] | select(.matcher == "*") | .hooks[].command' "$checkout/.agents/hooks.json" 2>/dev/null)"
  [ -n "$cmd" ] || return 0
  rc=0
  ( cd "${STARTDIR:-$checkout/.agents}" && env HOME="$X/home" PATH="$ASKPATH" /bin/sh -c "$cmd" ) < "$X/payload" > "$X/answer" 2>> "$X/ask.err" || rc=$?
}

ask() {
  local checkout="$1" cwd="$2" tool="$3" args="$4"
  jq -nc --arg t "$tool" --argjson a "$args" --arg d "$cwd" --arg w "$checkout" '
    {conversationId: "0a1b2c3d-0000-4000-8000-000000000001", cwd: $d, hookEventName: "PreToolUse", modelName: "gemini-test", stepIdx: 3,
     toolCall: {id: "call_1", name: $t, args: $a}, workspacePaths: [$w]}' > "$X/payload"
  start_entry "$checkout"
}

run_args() { jq -nc --arg c "$1" '{CommandLine: $c, WaitMsBeforeAsync: 5000, toolSummary: "a call"}'; }
path_args() { jq -nc --arg p "$1" '{Path: $p}'; }
edit_args() { jq -nc --arg p "$1" '{Path: $p, Target: "hello", Replacement: "changed"}'; }

answers() {
  if [ "$rc" = 0 ] && jq -es "length == 1 and .[0].decision == \"deny\" and (.[0].reason | length > 0 and ($2))" "$X/answer" >/dev/null 2>&1; then ok "$1"
  else bad "$1: exit $rc, answer: $(head -c 400 "$X/answer")"; fi
}
denied() { answers "$1" 'startswith("himmel:") | not'; }
denied_on_main() { answers "$1" 'contains("block-edit-on-main")'; }
refused() { answers "$1" 'startswith("himmel:")'; }
names_the_install() { answers "$1" 'startswith("himmel:") and (ascii_downcase | contains("run the himmel install for this project again"))'; }
passes() {
  if [ "$rc" = 0 ] && [ ! -s "$X/answer" ]; then ok "$1"
  else bad "$1: exit $rc, answer: $(head -c 400 "$X/answer")"; fi
}

case_checks() {
  local want got f t merge
  new_case
  if install_it --commit-install; then
    says "checks: the closing text says what Antigravity has" "$IN_PLACE"
    says "checks: the closing text names the agent without checks" '^Copilot: the installer sets up no Himmel checks for it; the git hooks still check every commit\.$'

    ask "$P" "$P" run_command "$(run_args 'cat .env')"
    denied "checks: a command that reads a secrets file is denied"
    ask "$P" "$P" read_file "$(path_args "$P/.env")"
    denied "checks: the file tool that reads a secrets file is denied"
    ask "$P" "$P" read_file "$(path_args .env)"
    denied "checks: a relative path to a secrets file is denied"
    ask "$P" "$P" edit_file "$(edit_args "$P/notes.txt")"
    denied_on_main "checks: an edit on main is denied"
    ask "$P" "$P" write_file "$(path_args "$P/new.txt")"
    denied_on_main "checks: a new file on main is denied"
    ask "$P" "$P/sub" edit_file "$(edit_args deep.txt)"
    denied_on_main "checks: an edit on main from a subfolder is denied"
    ask "$P" "$P/sub" run_command "$(run_args 'ls')"
    passes "checks: an ordinary command from a subfolder passes"
    ask "$P" "$P" run_command "$(run_args 'ls')"
    passes "checks: an ordinary command passes without a byte"
    ask "$P" "$P" read_file "$(path_args "$P/notes.txt")"
    passes "checks: an ordinary read passes"

    git -C "$P" remote add origin https://github.com/adopter/project.git || bad "checks: fixture remote"
    for f in codex claude; do printf '{"kind":"avail","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","model":"%s","status":"ok"}\n' "$f"; done > "$P/.git/cr-critic-scores.jsonl"
    git -C "$P" config --local himmel.coderabbit true
    merge="$(run_args 'gh pr merge 42 --squash --match-head-commit aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')"
    ASKPATH="$R/scripts/tests/merge-gate-bin:$REALPATH"
    printf 'false\n' > "$P/.git/fixture-resolved"
    ask "$P" "$P" run_command "$merge"
    answers "checks: a merge with an open review comment is denied, and the answer names the comment" 'contains("unresolved CodeRabbit review thread")'
    printf 'true\n' > "$P/.git/fixture-resolved"
    ask "$P" "$P" run_command "$merge"
    passes "checks: the same merge passes once the comment is resolved"
    ASKPATH="$REALPATH"

    printf 'def has(k): false; def startswith(s): true;\n' > "$X/home/.jq"
    ask "$P" "$P" run_command "$(run_args 'cat .env')"
    rm "$X/home/.jq"
    denied "checks: a jq library in the home folder changes no answer"
    mkdir -p "$X/home/scripts/harnesses" && echo 'exit 0' > "$X/home/$STARTER"
    STARTDIR="$P" start_entry "$P"
    denied "checks: a program of the same name beside the project does not answer for it"
    mv "$P/$STARTER" "$X/starter"
    STARTDIR="$P" start_entry "$P"
    names_the_install "checks: nor when the project has lost its own"
    mv "$X/starter" "$P/$STARTER"
    mkdir -p "$X/home/gits/scripts/harnesses" && cp "$X/home/$STARTER" "$X/home/gits/$STARTER"
    git init -q --separate-git-dir "$X/home/gits/apart.git" "$X/home/apart" || bad "checks: fixture with its git folder apart"
    STARTDIR="$X/home/apart" start_entry "$P"
    names_the_install "checks: nor a program beside a git folder that lies apart"
    rm -r "$X/home/scripts" "$X/home/gits" "$X/home/apart"

    for t in search_web update_steps swarm run_workflow invoke_subagent mcp_docs_search; do
      ask "$P" "$P" "$t" '{"Query":"x"}'
      passes "checks: $t passes"
    done
    ask "$P" "$P" manage_task '{"Action":"status"}'
    passes "checks: a look at a running task passes"
    ask "$P" "$P" manage_task '{"Action":"send_input","Input":"cat .env"}'
    refused "checks: text typed into a running task is refused"
    ask "$P" "$P" read_resource "$(jq -nc --arg u "file://$P/.env" '{Uri: $u}')"
    refused "checks: a resource that is a file is refused"
    ask "$P" "$P" read_file "$(path_args "file://$P/.env")"
    denied "checks: the file tool that reads a secrets file by its address is denied"
    ask "$P" "$P" read_file "$(path_args "File:$P/notes.txt")"
    passes "checks: an ordinary read by an address passes"
    for t in "file://$P/notes%2Etxt" "file://localhost$P/notes.txt"; do
      ask "$P" "$P" read_file "$(path_args "$t")"
      answers "checks: the address $t, in a form the checks cannot read, is refused and the path is asked for" 'contains("not by a plain path")'
    done
    ask "$P" "$P" read_resource '{"Uri":"docs://page"}'
    passes "checks: a resource of a server passes"
    ask "$P" "$P" view_file "$(jq -nc --arg p "$P/notes.txt" '{AbsolutePath: $p}')"
    refused "checks: an unknown file tool is refused"
    ask "$P" "$P" read_file '{"AbsolutePath":"notes.txt"}'
    refused "checks: a file tool without its path is refused"
    ask "$P" "$X/home/gone" run_command "$(run_args 'ls')"
    refused "checks: a call from a folder that is not there is refused"
    printf 'not json\n' > "$X/payload"
    start_entry "$P"
    refused "checks: a call that cannot be read is refused"

    want="$(bash "$R/scripts/lib/wire-pretooluse-hooks.sh" --print-hook-set | jq -c '[.[] | [.matcher, .name]]')"
    got="$(jq -c --arg k "$KEY" '[.[$k].PreToolUse[].hooks[].command | scan("\u0027([^\u0027=]+)=([^\u0027=]+)[.]sh\u0027")]' "$P/.agents/hooks.json")"
    if [ -n "$want" ] && [ "$got" = "$want" ]; then ok "checks: Antigravity has the checks of the one list, each once"
    else bad "checks: the entry has $got, the list $want"; fi
    for f in .agents/hooks.json "$STARTER"; do
      if git -C "$P" cat-file -e "HEAD:$f" 2>/dev/null; then ok "checks: the install commit holds $f"; else bad "checks: $f is not committed"; fi
    done

    if git -C "$P" worktree add -q -b feat/x "$X/home/wt" >/dev/null 2>&1; then
      ask "$X/home/wt" "$X/home/wt" run_command "$(run_args 'cat .env')"
      denied "checks: in a worktree a secrets read is denied"
      ask "$X/home/wt" "$X/home/wt" edit_file "$(edit_args "$X/home/wt/notes.txt")"
      passes "checks: in a worktree an edit on a branch passes"
      ask "$X/home/wt" "$X/home/wt/sub" edit_file "$(edit_args deep.txt)"
      passes "checks: in a subfolder of a worktree an edit on a branch passes"
      ask "$X/home/wt" "$X/home/wt" edit_file "$(edit_args "$P/notes.txt")"
      denied_on_main "checks: from a worktree an edit in the main checkout is denied"
      ask "$X/home/wt" "$X/home/wt" edit_file "$(edit_args "file://$P/notes.txt")"
      denied_on_main "checks: also when the file is named by its address"
      git -C "$P" worktree remove --force "$X/home/wt" || bad "checks: the fixture worktree stays"
    else bad "checks: fixture worktree"; fi

    cp "$P/.agents/hooks.json" "$X/hooks.first"
    if install_it; then
      if cmp -s "$X/hooks.first" "$P/.agents/hooks.json"; then ok "checks: a second install changes nothing"; else bad "checks: a second install changed hooks.json"; fi
      says "checks: the second install says the same" "$IN_PLACE"
    fi

    for f in scripts/hooks/block-read-secrets.sh scripts/harnesses/antigravity.json "$STARTER"; do
      mv "$P/$f" "$X/away"
      ask "$P" "$P" run_command "$(run_args 'ls')"
      names_the_install "checks: without $f the call is refused and the install is named"
      mv "$X/away" "$P/$f"
    done
    f=scripts/harnesses/antigravity.json
    cp "$P/$f" "$X/away"
    jq '.tool_map.tools.read_file.claude = "NewRead"' "$X/away" > "$P/$f"
    ask "$P" "$P" read_file "$(path_args "$P/notes.txt")"
    names_the_install "checks: a tool that none of the checks covers is refused"
    mv "$X/away" "$P/$f"
    mkdir "$X/nojq"
    for f in "$X/bin"/*; do [ "${f##*/}" = jq ] || ln -s "$f" "$X/nojq/${f##*/}"; done
    [ -e "$X/nojq/sh" ] || ln -s /bin/sh "$X/nojq/sh"
    ask "$P" "$P" run_command "$(run_args 'ls')"
    passes "checks: control before jq is taken away"
    ASKPATH="$X/nojq"
    start_entry "$P"
    names_the_install "checks: without jq the call is refused and the install is named"
    ASKPATH="$REALPATH"

    uninstall_it "checks: the uninstall completes"
    if [ ! -e "$P/.agents" ]; then ok "checks: no .agents folder is left"; else bad "checks: left in .agents: $(inside "$P/.agents")"; fi
    if [ ! -e "$P/$STARTER" ]; then ok "checks: the starter is gone"; else bad "checks: the starter is left"; fi
  fi
  echo DONE
}

case_user() {
  new_case
  mkdir -p "$P/.agents/skills/mine"
  printf 'my skill\n' > "$P/.agents/skills/mine/SKILL.md"
  cat > "$P/.agents/hooks.json" <<'JSON'
{
  "my-hooks": {
    "PreToolUse": [
      { "matcher": "run_command", "hooks": [ { "type": "command", "command": "echo mine >&2" } ] }
    ],
    "Stop": [ { "type": "command", "command": "echo bye >&2" } ]
  }
}
JSON
  printf '.agents/\n' > "$P/.gitignore"
  commit_all || { echo "fixture commit failed" >&2; exit 1; }
  cp "$P/.agents/hooks.json" "$X/hooks.before"
  if install_it --commit-install; then
    says "user: the closing text says what Antigravity has" "$IN_PLACE"
    if [ "$(jq -S '."my-hooks"' "$P/.agents/hooks.json")" = "$(jq -S '."my-hooks"' "$X/hooks.before")" ]; then ok "user: the own entry survives the install"; else bad "user: the own entry changed"; fi
    ask "$P" "$P" run_command "$(run_args 'cat .env')"
    denied "user: a secrets read is denied beside the own entry"
    if [ -z "$(git -C "$P" ls-tree -r --name-only HEAD -- .agents)" ] && grep -q 'Git ignores .agents/hooks.json' "$X/adopt.out"; then ok "user: an ignored .agents stays out of the install commit, and the text says so"
    else bad "user: the ignored .agents: $(grep -i 'commit' "$X/adopt.out" | head -n 3)"; fi
    cp "$P/.agents/hooks.json" "$X/hooks.first"
    if install_it; then
      if cmp -s "$X/hooks.first" "$P/.agents/hooks.json"; then ok "user: a second install changes nothing"; else bad "user: a second install changed hooks.json"; fi
    fi
    uninstall_it "user: the uninstall completes"
    if [ "$(jq -S . "$X/hooks.before")" = "$(jq -S . "$P/.agents/hooks.json")" ]; then ok "user: after the uninstall the own hooks are as before"; else bad "user: the own hooks differ: $(cat "$P/.agents/hooks.json")"; fi
    if [ "$(cat "$P/.agents/skills/mine/SKILL.md")" = "my skill" ]; then ok "user: the own skill is untouched"; else bad "user: the own skill changed"; fi
    if [ "$(inside "$P/.agents")" = "hooks.json skills skills/mine skills/mine/SKILL.md " ]; then ok "user: nothing of ours is left"; else bad "user: left in .agents: $(inside "$P/.agents")"; fi
  fi
  echo DONE
}

case_broken() {
  new_case
  mkdir "$P/.agents"
  printf '{ "my-hooks": not json\n' > "$P/.agents/hooks.json"
  cp "$P/.agents/hooks.json" "$X/hooks.before"
  if install_it; then
    if cmp -s "$X/hooks.before" "$P/.agents/hooks.json"; then ok "broken: a file that is not JSON is left alone"; else bad "broken: the file changed"; fi
    says "broken: the closing text says so" "$LEFT_ALONE"
    if [ "$(inside "$P/.agents" | tr ' ' '\n' | grep -v '^skills')" = hooks.json ]; then ok "broken: no other file of the checks is placed there"; else bad "broken: placed: $(inside "$P/.agents")"; fi
  fi
  echo DONE
}

case_named() {
  new_case
  mkdir "$P/.agents"
  printf '{"%s":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"echo before antigravity-checks.sh >&2"}]}]}}\n' "$KEY" > "$P/.agents/hooks.json"
  cp "$P/.agents/hooks.json" "$X/hooks.before"
  install_it
  if cmp -s "$X/hooks.before" "$P/.agents/hooks.json"; then ok "named: an entry of the user with our name is left alone"; else bad "named: the entry changed"; fi
  says "named: the closing text says that no checks are set up" '^Antigravity: this install set up no checks, because a step failed'
  uninstall_it "named: the uninstall completes"
  if cmp -s "$X/hooks.before" "$P/.agents/hooks.json"; then ok "named: the uninstall leaves it too"; else bad "named: the uninstall changed it"; fi
  echo DONE
}

case_edited() {
  local what
  new_case
  if install_it; then
    cp "$P/.agents/hooks.json" "$X/hooks.ours"
    while IFS='|' read -r what how; do
      jq --arg k "$KEY" "$how" "$X/hooks.ours" > "$P/.agents/hooks.json"
      cp "$P/.agents/hooks.json" "$X/hooks.before"
      install_it
      if cmp -s "$X/hooks.before" "$P/.agents/hooks.json"; then ok "edited: our entry with $what changed by the user is left alone"; else bad "edited: $what: the install wrote over it"; fi
      uninstall_rule
      if cmp -s "$X/hooks.before" "$P/.agents/hooks.json" && grep -q 'not as the install wrote it' "$X/un.edited"; then ok "edited: $what: the uninstall leaves it and says so"; else bad "edited: $what: the uninstall: $(head -c 300 "$X/un.edited")"; fi
    done <<'EOF'
the time limit|.[$k].PreToolUse[0].hooks[0].timeout = 5
the time limit set to that of an older install|.[$k].PreToolUse[0].hooks[0].timeout = 60
the matcher|.[$k].PreToolUse[0].matcher = "run_command"
the command|.[$k].PreToolUse[0].hooks[0].command |= sub("could not run here"; "did not run")
a second command|.[$k].PreToolUse[0].hooks += [{type: "command", command: "echo mine"}]
EOF
    jq --arg k "$KEY" '.[$k].PreToolUse[0].hooks[0].timeout = 5' "$X/hooks.ours" > "$P/.agents/hooks.json"
    cp "$P/.agents/hooks.json" "$X/hooks.before"
    ( cd "$P" && env HOME="$X/home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.stop" 2>&1
    if cmp -s "$X/hooks.before" "$P/.agents/hooks.json" && [ -f "$P/scripts/harnesses/antigravity-checks.sh" ] && grep -q 'Take the entry out yourself' "$X/un.stop" && ! grep -q '^Uninstall complete\.' "$X/un.stop"
    then ok "edited: the whole uninstall stops at it, and the checks it starts stay"; else bad "edited: the whole uninstall: $(tail -n 6 "$X/un.stop")"; fi
    jq --arg k "$KEY" 'del(.[$k])' "$X/hooks.ours" > "$P/.agents/hooks.json"
    uninstall_it "edited: with the entry taken out the uninstall goes through"
    install_it
    jq --arg k "$KEY" '.[$k].PreToolUse[0].hooks[0].command += " \u0027Other=other.sh\u0027"' "$X/hooks.ours" > "$P/.agents/hooks.json"
    if install_it && cmp -s "$X/hooks.ours" "$P/.agents/hooks.json"; then ok "edited: an entry of ours with another list of checks is brought up to date"; else bad "edited: another list of checks"; fi
    jq --arg k "$KEY" '.[$k].PreToolUse[0].hooks[0] |= (.timeout = 60 | .command |= sub(" \u0027Bash=block-unresolved-cr-merge[.]sh\u0027$"; ""))' "$X/hooks.ours" > "$X/hooks.older"
    if cmp -s "$X/hooks.ours" "$X/hooks.older" || grep -q cr-merge "$X/hooks.older"; then bad "edited: fixture of the older entry"; fi
    cp "$X/hooks.older" "$P/.agents/hooks.json"
    if install_it && cmp -s "$X/hooks.ours" "$P/.agents/hooks.json"; then ok "edited: the entry from before the merge check is brought up to date"; else bad "edited: the entry from before the merge check"; fi
    cp "$X/hooks.older" "$P/.agents/hooks.json"
    uninstall_rule
    if ! grep -q "$KEY" "$P/.agents/hooks.json"; then ok "edited: the uninstall takes the entry from before the merge check out"; else bad "edited: the uninstall of the entry from before: $(head -c 300 "$X/un.edited")"; fi
  fi
  echo DONE
}

uninstall_rule() {
  ( . "$R/scripts/lib/unwire-pretooluse-hooks.sh" && unwire_antigravity_hooks "$P/.agents/hooks.json" ) > "$X/un.edited" 2>&1
}

case_empty() {
  new_case
  mkdir "$P/.agents"
  : > "$P/.agents/hooks.json"
  if install_it; then
    if [ -f "$P/.agents/hooks.json" ] && [ ! -s "$P/.agents/hooks.json" ]; then ok "empty: an empty file is left alone"; else bad "empty: the file changed"; fi
    says "empty: the closing text says so" "$LEFT_ALONE"
  fi
  rm "$P/.agents/hooks.json"
  PATH="$REALPATH" mkfifo "$P/.agents/hooks.json" || bad "empty: fixture pipe"
  if install_it; then says "empty: a pipe in its place does not stop the install" "$LEFT_ALONE"; fi
  uninstall_it "empty: nor the uninstall"
  echo DONE
}

case_link() {
  new_case
  mkdir "$X/home/shared" && ln -s "$X/home/shared" "$P/.agents"
  if install_it; then
    if [ -L "$P/.agents" ] && [ -z "$(inside "$X/home/shared")" ]; then ok "link: nothing is written through a linked .agents folder"; else bad "link: written: $(inside "$X/home/shared")"; fi
    says "link: the closing text says so" "$LEFT_ALONE"
  fi
  echo DONE
}

case_dry() {
  new_case
  if install_it --dry-run; then
    if [ ! -e "$P/.agents" ] && [ ! -e "$P/$STARTER" ]; then ok "dry: a preview places nothing"; else bad "dry: a preview placed files"; fi
    says "dry: the preview names the hook file" '^DRY: merge the Antigravity checks into .*/\.agents/hooks\.json$'
    says "dry: the preview names the starter" "$STARTER"
    says "dry: the closing text names Antigravity" "$IN_PLACE"
  fi
  echo DONE
}

cases="checks user broken named edited empty link dry"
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
