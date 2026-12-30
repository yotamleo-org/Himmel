#!/usr/bin/env bash
# Sourced; it sets no shell option. A made-up home whose sessions scripts/lib/session_pick.py lets a count open.
#
#   made_up_home <home>        <home> is the absolute path that the run gets as HOME; builds the main checkout, two worktrees,
#                              the marks and the ticket copy at the places where session_pick.py looks, and sets:
#     MUH_PLAIN MUH_PRIVATE    a plain worktree, and one with the marker .salus
#     MUH_MARKS                the folder of marks, with one foreign mark in it
#     MUH_DIR                  the name of the record folder of the plain worktree
#   and writes a made-up list of private names, without which no session may be opened; HIMMEL_LEAK_DENYLIST names it
#   made_up_dir <folder>       prints the name of the record folder of a session begun in <folder>

made_up_dir() { printf '%s' "$1" | LC_ALL=C tr -c 'A-Za-z0-9' '-'; }

_made_up_git() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    git -C "$1/Documents/github/himmel" -c user.name=fixture -c user.email=fixture "${@:2}" >/dev/null 2>&1
}

# shellcheck disable=SC2034
made_up_home() {
  local home="$1" trees="$1/.t3/worktrees/himmel"
  MUH_PLAIN="$trees/plain"; MUH_PRIVATE="$trees/private"
  MUH_MARKS="$home/.himmel/phi-taint"
  MUH_DIR="$(made_up_dir "$MUH_PLAIN")"
  mkdir -p "$home/Documents/github/himmel" "$trees" "$MUH_MARKS" "$home/.himmel/state/jira-mirror/HIMMEL" "$home/.claude/projects" || return 1
  _made_up_git "$home" init -q && _made_up_git "$home" commit -q --allow-empty -m start || return 1
  _made_up_git "$home" worktree add -q --detach "$MUH_PLAIN" && _made_up_git "$home" worktree add -q --detach "$MUH_PRIVATE" || return 1
  : >"$MUH_PRIVATE/.salus"
  : >"$MUH_MARKS/00000000-0000-4000-8000-00000000ffff"
  export HIMMEL_LEAK_DENYLIST="$home/.claude/himmel-leak-denylist.txt"
  printf '# made up\nstation-one\n' >"$HIMMEL_LEAK_DENYLIST"
}
