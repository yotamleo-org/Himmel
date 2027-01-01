#!/usr/bin/env bash
# Usage: set-impl-family.sh <family> [<branch>] | --model <id> --source <s> --actor <a> --worktree <path> | --author none --source <s> --actor chief --worktree <path> | --void <source> --model <id> --actor chief --worktree <path>
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
exec bash "$here/../handover/set-impl-family.sh" "$@"
