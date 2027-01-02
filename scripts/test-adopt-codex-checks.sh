#!/usr/bin/env bash
# test-adopt-codex-checks.sh: a project install gives Codex the checks that Claude Code gets.
# Promise: in a project that installs Himmel, Codex refuses what the checks refuse, and an uninstall leaves only the user's own hooks.
set -u
REALPATH="$PATH"
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

CODEX_PLACED="run-hook.sh codex-hook-adapter.sh verify-hooks.js hooks.json"
IN_PLACE='^Codex: checks are in place\. .*type /hooks and approve them; until then Codex runs without them\.$'

ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; }
says() { if grep -qE -- "$2" "$X/adopt.out"; then ok "$1"; else bad "$1: $(grep -E '^(Codex|Claude Code|ERROR)' "$X/adopt.out" | tr '\n' ';')"; fi; }
nothing_placed() {
  local f
  for f in $CODEX_PLACED; do
    if [ -e "$P/.codex/$f" ]; then bad "$1: .codex/$f is there"; return; fi
  done
  ok "$1"
}

inside() { ( cd "$1" && find . -mindepth 1 -maxdepth 1 | sed 's#^\./##' | sort | tr '\n' ' ' ); }

stub() { printf '#!/bin/sh\nexit 0\n' > "$X/bin/$1" && chmod 755 "$X/bin/$1"; }

commit_all() {
  git -C "$P" add -A && git -C "$P" -c user.email=t@t -c user.name=t commit -q --no-verify -m fixture
}

new_case() {
  X="$(mktemp -d "$TMP/codex.XXXXXX")" || exit 1
  new_fixture "$X" || { echo "fixture setup failed" >&2; exit 1; }
  P="$X/home/proj"
  git -C "$P" config user.email t@t && git -C "$P" config user.name t || exit 1
  printf 'hello\n' > "$P/notes.txt"
  commit_all || { echo "fixture commit failed" >&2; exit 1; }
  if [ "${1:-}" != no-node ]; then
    ln -s "$REALNODE" "$X/bin/node" && stub npm || exit 1
  fi
  fixture_env
  unset XDG_STATE_HOME RUN_HOOK_CHAIN_RUN_LOG RUN_HOOK_CHAIN_SKIP_LOG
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

ask() {
  local tool="$1" command="$2" cwd="$3" payload cmd n=0 rc
  : > "$X/answers"
  payload="$(jq -nc --arg t "$tool" --arg c "$command" --arg d "$cwd" '
    {session_id: "0a1b2c3d-0000-4000-8000-000000000001", tool_use_id: "call_adopted1", hook_event_name: "PreToolUse",
     cwd: $d, tool_name: $t, tool_input: {command: $c}}')"
  jq -r --arg t "$tool" '.hooks.PreToolUse[] | select(.matcher as $m | $t | test("^(" + $m + ")$"))
    | .hooks[].command | select(contains(".codex/run-hook.sh"))' "$P/.codex/hooks.json" > "$X/entries" 2>/dev/null
  while IFS= read -r cmd; do
    n=$((n + 1)); rc=0
    ( cd "$cwd" && printf '%s' "$payload" | env HOME="$X/home" PATH="${ASKBIN:+$ASKBIN:}$REALPATH" sh -c "$cmd" ) >> "$X/answers" 2>> "$X/ask.err" || rc=$?
    [ "$rc" -eq 0 ] || echo "\"exit $rc\"" >> "$X/answers"
  done < "$X/entries"
  asked=$n
}

denied() {
  if [ "$asked" -gt 0 ] && jq -es 'all(.[]; type == "object") and any(.[]; .hookSpecificOutput.hookEventName? == "PreToolUse"
      and .hookSpecificOutput.permissionDecision? == "deny")' "$X/answers" >/dev/null 2>&1; then ok "$1"
  else bad "$1: $asked entries, answers: $(head -c 400 "$X/answers")"; fi
}
refused() {
  if [ "$asked" -gt 0 ] && jq -es 'all(.[]; type == "object") and any(.[]; .decision? == "block"
      or .hookSpecificOutput.permissionDecision? == "deny")' "$X/answers" >/dev/null 2>&1; then ok "$1"
  else bad "$1: $asked entries, answers: $(head -c 400 "$X/answers")"; fi
}
passes() {
  if [ "$asked" -gt 0 ] && jq -es 'all(.[]; type == "object" and .decision? != "block"
      and .hookSpecificOutput.permissionDecision? != "deny")' "$X/answers" >/dev/null 2>&1; then ok "$1"
  else bad "$1: $asked entries, answers: $(head -c 400 "$X/answers")"; fi
}

patch_text() { printf '*** Begin Patch\n*** Update File: notes.txt\n@@\n-hello\n+changed\n*** End Patch\n'; }

case_checks() {
  local want f merge
  new_case
  stub codex
  if install_it --commit-install; then
    says "checks: the closing text says what Codex still needs" "$IN_PLACE"
    says "checks: the closing text says what Claude Code has" '^Claude Code: checks are on\.$'
    says "checks: the closing text names what is checked" '^Checked before an agent acts: reading a secrets file, commands that destroy work, editing files while the project is on its main branch, and merging a pull request with open review comments\.$'
    says "checks: the closing text names what only Claude Code has" '^Only with Claude Code: harmless commands run without a question to you\.$'
    says "checks: the closing text names the agents without checks" '^Grok Build, Copilot: the installer sets up no Himmel checks for them; the git hooks still check every commit\.$'

    ask Bash 'cat .env' "$P"
    denied "checks: a shell command that reads a secrets file is denied"
    ask apply_patch "$(patch_text)" "$P"
    denied "checks: an edit on main is denied"
    ask Bash 'ls' "$P"
    passes "checks: an ordinary command passes"
    git -C "$P" remote add origin https://github.com/adopter/project.git || bad "checks: fixture remote"
    printf 'false\n' > "$P/.git/fixture-resolved"
    merge='gh pr merge 42 --squash --match-head-commit aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    for f in codex claude; do printf '{"kind":"avail","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","model":"%s","status":"ok"}\n' "$f"; done > "$P/.git/cr-critic-scores.jsonl"
    git -C "$P" config --local himmel.coderabbit true
    ASKBIN="$R/scripts/tests/merge-gate-bin" ask Bash "$merge" "$P"
    denied "checks: a merge with an open review comment is denied"
    if grep -q 'unresolved CodeRabbit review thread' "$X/answers"; then ok "checks: the answer names the open comment"; else bad "checks: the merge was denied for something else: $(head -c 400 "$X/answers")"; fi
    printf 'true\n' > "$P/.git/fixture-resolved"
    ASKBIN="$R/scripts/tests/merge-gate-bin" ask Bash "$merge" "$P"
    passes "checks: the same merge passes once the comment is resolved"
    if [ -s "$P/.claude/logs/hook-runs.jsonl" ]; then ok "checks: the run log is in the project"; else bad "checks: no run log"; fi

    want="$(bash "$R/scripts/lib/wire-pretooluse-hooks.sh" --print-chain /h | jq -c '[.[].name] | sort')"
    if [ "$(jq -c '[.hooks.PreToolUse[].hooks[].command | capture("--sandbox (?<n>.*)[.]sh$").n] | sort' "$P/.codex/hooks.json")" = "$want" ]; then
      ok "checks: Codex has the checks of the one list, each once"
    else bad "checks: the entries differ from $want"; fi
    for f in $CODEX_PLACED; do
      if git -C "$P" cat-file -e "HEAD:.codex/$f" 2>/dev/null; then ok "checks: the install commit holds .codex/$f"; else bad "checks: .codex/$f is not committed"; fi
    done

    if git -C "$P" worktree add -q -b feat/x "$X/home/wt" >/dev/null 2>&1; then
      ask Bash 'cat .env' "$X/home/wt"
      denied "checks: in a worktree a secrets read is denied"
      ask apply_patch "$(patch_text)" "$X/home/wt"
      passes "checks: in a worktree an edit on a branch passes"
      git -C "$P" worktree remove --force "$X/home/wt" || bad "checks: the fixture worktree stays"
    else bad "checks: fixture worktree"; fi

    cp "$P/.codex/hooks.json" "$X/hooks.first"
    if install_it; then
      if cmp -s "$X/hooks.first" "$P/.codex/hooks.json"; then ok "checks: a second install changes nothing"; else bad "checks: a second install changed hooks.json"; fi
      says "checks: the second install says the same" "$IN_PLACE"
    fi

    for f in scripts/hooks/block-read-secrets.sh .codex/codex-hook-adapter.sh .codex/run-hook.sh; do
      mv "$P/$f" "$X/away"
      ask Bash 'ls' "$P"
      refused "checks: without $f the call is refused"
      mv "$X/away" "$P/$f"
    done

    cp "$P/.codex/hooks.json" "$X/hooks.bundle"
    if bash "$X/home/.himmel/uninstall/scripts/lib/unwire-pretooluse-hooks.sh" --codex "$X/hooks.bundle" > "$X/bundle.out" 2>&1 \
      && ! grep -q run-hook "$X/hooks.bundle"; then ok "checks: the copy of the uninstaller outside the clone takes the checks out"
    else bad "checks: the uninstaller copy: $(tail -n 3 "$X/bundle.out")"; fi

    uninstall_it "checks: the uninstall completes"
    if [ ! -e "$P/.codex" ]; then ok "checks: no .codex folder is left"; else bad "checks: left in .codex: $(inside "$P/.codex")"; fi
    if [ ! -e "$P/.claude/logs" ]; then ok "checks: no run log is left"; else bad "checks: the run log is left"; fi
  fi
  echo DONE
}

case_user() {
  local mine
  new_case
  mkdir "$P/.codex"
  printf 'model = "mine"\n' > "$P/.codex/config.toml"
  cat > "$P/.codex/hooks.json" <<'JSON'
{
  "note": "mine",
  "hooks": {
    "PreToolUse": [
      { "matcher": "Bash", "hooks": [ { "type": "command", "command": "echo mine" } ] }
    ],
    "Stop": [ { "hooks": [ { "type": "command", "command": "echo bye" } ] } ]
  }
}
JSON
  printf '.codex/\n' > "$P/.gitignore"
  commit_all || { echo "fixture commit failed" >&2; exit 1; }
  cp "$P/.codex/hooks.json" "$X/hooks.before"
  cp "$P/.codex/config.toml" "$X/config.before"
  mine='[.hooks.PreToolUse[].hooks[], .hooks.Stop[].hooks[] | .command | select(. == "echo mine" or . == "echo bye")] == ["echo mine", "echo bye"] and .note == "mine"'
  if install_it --commit-install; then
    says "user: a .codex folder is enough, the codex program is not needed" "$IN_PLACE"
    if jq -e "$mine" "$P/.codex/hooks.json" >/dev/null; then ok "user: the own entries survive the install"; else bad "user: the own entries changed"; fi
    ask Bash 'cat .env' "$P"
    denied "user: a secrets read is denied beside the own entries"
    if [ -z "$(git -C "$P" ls-tree -r --name-only HEAD -- .codex)" ] && grep -q 'Git ignores .codex/hooks.json' "$X/adopt.out"; then ok "user: an ignored .codex stays out of the install commit, and the text says so"
    else bad "user: the ignored .codex: $(grep -i 'commit' "$X/adopt.out" | head -n 3)"; fi
    cp "$P/.codex/hooks.json" "$X/hooks.first"
    if install_it; then
      if cmp -s "$X/hooks.first" "$P/.codex/hooks.json"; then ok "user: a second install changes nothing"; else bad "user: a second install changed hooks.json"; fi
    fi
    uninstall_it "user: the uninstall completes"
    if [ "$(jq -S . "$X/hooks.before")" = "$(jq -S . "$P/.codex/hooks.json")" ]; then ok "user: after the uninstall the own hooks are as before"; else bad "user: the own hooks differ: $(cat "$P/.codex/hooks.json")"; fi
    if cmp -s "$X/config.before" "$P/.codex/config.toml"; then ok "user: the other Codex settings are untouched"; else bad "user: config.toml changed"; fi
    if [ "$(inside "$P/.codex")" = "config.toml hooks.json " ]; then ok "user: none of our files is left"; else bad "user: left in .codex: $(inside "$P/.codex")"; fi
  fi
  echo DONE
}

case_broken() {
  new_case
  stub codex
  mkdir "$P/.codex"
  printf '{ "hooks": not json\n' > "$P/.codex/hooks.json"
  cp "$P/.codex/hooks.json" "$X/hooks.before"
  if install_it; then
    if cmp -s "$X/hooks.before" "$P/.codex/hooks.json"; then ok "broken: a file that is not JSON is left alone"; else bad "broken: the file changed"; fi
    says "broken: the closing text says so" '^Codex: this install set up no checks, because .codex/hooks.json or its folder is a link, or it is not a valid hook file\.'
    if [ "$(inside "$P/.codex")" = "hooks.json " ]; then ok "broken: nothing else is placed"; else bad "broken: placed: $(inside "$P/.codex")"; fi
  fi
  echo DONE
}

case_linked() {
  new_case
  stub codex
  mkdir "$P/own-codex"
  ln -s own-codex "$P/.codex"
  if install_it; then
    says "linked: the closing text says so" '^Codex: this install set up no checks, because .codex/hooks.json or its folder is a link'
    if [ -z "$(inside "$P/own-codex")" ]; then ok "linked: nothing is placed through a linked folder"; else bad "linked: placed: $(inside "$P/own-codex")"; fi
  fi
  rm "$P/.codex"
  if install_it; then
    mkdir -p "$X/elsewhere"
    printf 'mine\n' > "$X/elsewhere/hook-runs.jsonl"
    rm -rf "$P/.claude/logs"
    mkdir "$P/.claude/logs"
    ln -s "$X/elsewhere/hook-runs.jsonl" "$P/.claude/logs/hook-runs.jsonl"
    ask Bash 'cat .env' "$P"
    denied "linked: with a linked log file a secrets read is still denied"
    rm -rf "$P/.claude/logs"
    ln -s "$X/elsewhere" "$P/.claude/logs"
    ask Bash 'cat .env' "$P"
    denied "linked: with a linked log folder a secrets read is still denied"
    uninstall_it "linked: the uninstall completes"
    if [ "$(cat "$X/elsewhere/hook-runs.jsonl")" = mine ]; then ok "linked: a log that leads elsewhere is neither written nor emptied"; else bad "linked: a file outside the project changed"; fi
  fi
  echo DONE
}

case_none() {
  new_case
  if install_it; then
    nothing_placed "none: without Codex nothing is placed"
    says "none: the closing text says so" '^Codex: this install set up no checks, because Codex was not found\.'
  fi
  echo DONE
}

case_others() {
  local a
  for a in agy gemini grok; do
    new_case
    rm "$X/bin/claude" && stub "$a" || exit 1
    if install_it; then
      says "others: only $a: Antigravity has the checks" '^Antigravity: checks are in place, except the one before a merge\.$'
      says "others: only $a: the closing text names the agents without checks" '^Grok Build, Copilot: the installer sets up no Himmel checks for them; the git hooks still check every commit\.$'
      says "others: only $a: Claude Code is not called ready" '^Claude Code: checks are in place, but Claude Code was not found on this computer\.$'
      says "others: only $a: Codex has none" '^Codex: this install set up no checks, because Codex was not found\.'
    fi
  done
  echo DONE
}

case_nonode() {
  new_case no-node
  stub codex
  if install_it; then
    nothing_placed "nonode: without Node.js nothing is placed"
    says "nonode: the closing text says so" '^Codex: this install set up no checks, because they need Node\.js\.'
  fi
  echo DONE
}

case_dry() {
  local f
  new_case
  stub codex
  if install_it --dry-run; then
    nothing_placed "dry: a preview places nothing"
    for f in $CODEX_PLACED; do says "dry: the preview names .codex/$f" "\.codex/$f"; done
    says "dry: the closing text speaks of a real install" 'Which agents are checked in this project after a real install'
  fi
  echo DONE
}

cases="checks user broken linked none others nonode dry"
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
