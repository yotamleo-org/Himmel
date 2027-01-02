#!/usr/bin/env bash
# test-adopt-protected-branches.sh: a project install protects the branches that the project names.
# Promise: in a project that installs Himmel, a branch named under protectedBranches takes no commit, no push and no edit by an agent, and main stays protected.
set -u
REALPATH="$PATH"
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

failed=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; failed=$((failed + 1)); }

X="$TMP/install"
if ! mkdir "$X" || ! new_fixture "$X"; then fail 'the project for the install could not be made'; fi
P="$X/home/proj"
for t in codex npm gitleaks; do printf '#!/bin/sh\nexit 0\n' > "$X/bin/$t" && chmod 755 "$X/bin/$t"; done
ln -s "$REALNODE" "$X/bin/node"
git -C "$P" config user.email t@t
git -C "$P" config user.name t
git -C "$P" config commit.gpgsign false
fixture_env
unset HIMMEL_PROTECTED_BRANCHES EDIT_ON_MAIN_OK BRANCH_NAME_OK
( cd "$P" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$P" --commit-install </dev/null ) > "$X/out" 2>&1 \
  || fail "the install did not work: $(tail -n 6 "$X/out")"
export PATH="$X/bin:$REALPATH"
git init -q --bare "$X/remote.git"
git -C "$P" remote add origin "$X/remote.git"
for b in trunk release/1 feat/x; do git -C "$P" worktree add -q -b "$b" "$X/home/${b%/*}" >/dev/null 2>&1 || fail "no worktree for $b"; done

commit() { git -C "$1" commit --allow-empty -m 'test: ACME-1 [#1] a change' > "$X/said" 2>&1; }
push() { git -C "$1" push "${@:3}" origin "HEAD:refs/heads/$2" > "$X/said" 2>&1; }
edit() { # agent dir: the checks the install wired for this agent see an edit of a file in dir
  local file payload cmd tool n=0 said=0
  case "$1" in
    claude)
      tool=Edit; file="$P/.claude/settings.json"
      payload="$(jq -nc --arg d "$2" '{hook_event_name: "PreToolUse", cwd: $d, tool_name: "Edit", tool_input: {file_path: ($d + "/notes.txt"), old_string: "a", new_string: "b"}}')" ;;
    codex)
      tool=apply_patch; file="$P/.codex/hooks.json"
      payload="$(jq -nc --arg d "$2" '{session_id: "0a1b2c3d-0000-4000-8000-000000000001", tool_use_id: "call_1", hook_event_name: "PreToolUse", cwd: $d, tool_name: "apply_patch", tool_input: {command: "*** Begin Patch\n*** Add File: notes.txt\n+changed\n*** End Patch\n"}}')" ;;
  esac
  : > "$X/said"
  jq -r --arg t "$tool" '.hooks.PreToolUse[] | select(.matcher as $m | $t | test("^(" + $m + ")$")) | .hooks[].command' "$file" > "$X/entries"
  while IFS= read -r cmd; do
    n=$((n + 1))
    ( cd "$2" && printf '%s' "$payload" | env CLAUDE_PROJECT_DIR="$P" sh -c "$cmd" ) >> "$X/said" 2>&1 || said=1
  done < "$X/entries"
  [ "$n" -gt 0 ] || { echo 'no check is wired for an edit' >> "$X/said"; return 0; }
  ! grep -qE '"permissionDecision": *"deny"' "$X/said" || said=1
  return "$said"
}
passes() {
  if "${@:2}"; then ok "$1"; else bad "$1: $(head -c 400 "$X/said")"; fi
}
refused() {
  if "${@:3}"; then bad "$1: it went through: $(head -c 300 "$X/said")"
  elif grep -qF -- "$2" "$X/said"; then ok "$1"
  else bad "$1: refused for something else: $(head -c 400 "$X/said")"; fi
}

T="$X/home/trunk"
passes 'nothing named: a commit on trunk passes' commit "$T"
BRANCH_NAME_OK=1 passes 'nothing named: a push to trunk passes' push "$T" trunk
commit "$T" || fail 'trunk has nothing left to push'
for a in claude codex; do passes "nothing named: an edit on trunk passes ($a)" edit "$a" "$T"; done

mkdir -p "$P/.himmel"
for from in config.json packs.conf; do
  rm -f "$P/.himmel/config.json" "$P/.himmel/packs.conf"
  case "$from" in
    config.json) printf '{\n  "protectedBranches": [\n    "trunk",\n    "release/*"\n  ],\n  "packs": ["core"]\n}\n' > "$P/.himmel/config.json" ;;
    packs.conf) printf 'packs = core\nprotectedBranches = trunk, release/*\n' > "$P/.himmel/packs.conf" ;;
  esac
  refused "$from: a commit on trunk is refused" "Committing directly on 'trunk' is not allowed" commit "$T"
  refused "$from: a commit on release/1 is refused" "Committing directly on 'release/1' is not allowed" commit "$X/home/release"
  refused "$from: a push to trunk is refused" "Direct push to 'trunk' is not allowed" push "$T" trunk
  refused "$from: a push over the history of trunk is refused" "Force-push to 'trunk' is not allowed" push "$X/home/feat" trunk --force
  for a in claude codex; do
    refused "$from: an edit on trunk is refused ($a)" "'trunk', a protected branch" edit "$a" "$T"
    passes "$from: an edit on a branch of its own passes ($a)" edit "$a" "$X/home/feat"
  done
  passes "$from: a commit on a branch of its own passes" commit "$X/home/feat"
  passes "$from: a push of a branch of its own passes" push "$X/home/feat" feat/x
  refused "$from: main stays protected from a commit" "Committing directly on 'main' is not allowed" commit "$P"
  refused "$from: main stays protected from a push" "Direct push to 'main' is not allowed" push "$X/home/feat" main
  refused "$from: main stays protected from an edit" 'its repo is on main/master.' edit claude "$P"
done

echo "RESULT: $failed failed"
[ "$failed" -eq 0 ]
