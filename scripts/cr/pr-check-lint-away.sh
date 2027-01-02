#!/usr/bin/env bash
# Usage: pr-check-lint-away.sh <address of the public repository>, at the top of a checkout whose HEAD^1 is on its main branch: the light lints of HEAD on the machine named in PREPUBLISH_LINT_AT.
# Exit: 0 clean, 1 red, both with the text of lint-changed.sh on stdout; 3 no machine is named; 75 no answer, the reason is the last line on stderr.
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 75
host=$(bash "$here/pr-check-offbox.sh" lint-at) || { echo "the setting for the lint machine cannot be read" >&2; exit 75; }
[ -n "$host" ] || exit 3
# shellcheck source=scripts/lib/prim.sh
. "$here/../lib/prim.sh" || exit 75
# shellcheck source=scripts/lib/git-clean.sh
. "$here/../lib/git-clean.sh" || exit 75
git_env_scrub
no() { echo "$host gives no answer for the lints: $1" >&2; exit 75; }
[[ "${1:-}" =~ ^https://[A-Za-z0-9._/-]+$ ]] || no "the repository has no plain https address"
if ! { own=$(git config user.email) && by=$(git log --format='%ae%n%ce' 'HEAD^1..HEAD^2'); } || grep -vxF -- "$own" <<< "$by" > /dev/null; then
    no "the change holds commits of somebody else, and only your own go there"
fi
t=$(tmpdir) || no "no scratch folder"
trap 'rm -rf "$t"' EXIT
d=.himmel-lint.$(date +%s).$$
mkdir -p "$t/$d" || no "no scratch folder"
if ! { base=$(git rev-parse --verify -q 'HEAD^1') &&
    commit=$(git log --format=%B "$base..HEAD" | git -c user.name=himmel -c user.email=himmel@localhost commit-tree 'HEAD^{tree}' -p "$base") &&
    printf '%s\n^%s\n' "$commit" "$base" | git pack-objects -q --thin --revs --stdout > "$t/$d/pack" &&
    git show "$base:scripts/ci/lint-changed.sh" > "$t/$d/lint-changed.sh" &&
    cp "$here/pr-check-lint-there.py" "$t/$d/"; }; then no "the change cannot be packed"; fi
# shellcheck disable=SC2016
there='find "$HOME" -maxdepth 1 -name ".himmel-lint.*" -mtime +0 -exec rm -rf {} +; tar -xf - -C "$HOME" && PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$HOME/.bun/bin:$PATH" SHELL_LINT_SKIP_SHELLCHECK=1 python3 -I "$HOME/$d/pr-check-lint-there.py" "$HOME/$d"'
if ! tar -cf - -C "$t" "$d" |
    timeout -k 2 300 ssh -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5 "$host" "d=$d; $there $base $commit $1" > "$t/said" 2> "$t/err"; then no "$(tail -n 1 "$t/err" | cut -c1-200)"; fi
case "$(tail -n 1 "$t/said")" in
    "LINTED 0") rc=0 ;;
    "LINTED 1") rc=1 ;;
    *) no "$(tail -n 1 "$t/err" | cut -c1-200)" ;;
esac
sed '$d' "$t/said" > "$t/text"
if grep -qE '^FAIL [a-z0-9-]+ \(exit ([02-9]|1[0-9])' "$t/text"; then no "a lint could not run there"; fi
cat "$t/text"
exit "$rc"
