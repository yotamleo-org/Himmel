#!/usr/bin/env bash
# Usage: critic-model.sh <model>
# Prints the model id a reviewer row stands for; exit 2: no answer.
# A Claude short name (opus) is looked up in the model list at main, not in the branch's; the checkout's list answers only where no main exists.
set -uo pipefail
name="${1:?usage: critic-model.sh <model>}"
case "$name" in haiku|sonnet|opus|fable) ;; *) printf '%s\n' "$name"; exit 0 ;; esac
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)" || exit 2
# shellcheck source=scripts/lib/git-clean.sh
. "$root/scripts/lib/git-clean.sh" || exit 2
reader="$root/scripts/lib/supported-models.cjs"
list="$(node "$reader" path)" || exit 2
main=""
[ ! -e "$root/.git" ] || main="$({ git_clean -C "$root" for-each-ref --format='%(refname)' refs/heads/main | sed '/^refs\/heads\/main\//d'; } 2>&1)" || exit 2
case "$main" in
  refs/heads/main) text="$(git_clean -C "$root" show "refs/heads/main:$list")" || exit 2 ;;
  '') text="$(cat "$root/$list")" || exit 2 ;;
  *) echo "critic-model.sh: cannot read main: $main" >&2; exit 2 ;;
esac
printf '%s' "$text" | node -e '
const id = require(process.argv[1]).shortNames({ file: "/dev/stdin" })[process.argv[2]];
if (!id) throw new Error("the model list has no " + process.argv[2]);
console.log(id);' "$reader" "$name" || { echo "critic-model.sh: no model for $name" >&2; exit 2; }
