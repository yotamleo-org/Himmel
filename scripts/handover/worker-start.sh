#!/usr/bin/env bash
# worker-start.sh <doc> <base sha> effort=<level> model=<id>: a worker's whole
# startup in one call: queue lock, HEAD and base ancestry, bank read, LIVE bullet.
set -uo pipefail

usage() { echo "usage: worker-start.sh <doc> <base sha> effort=<level> model=<id>" >&2; exit 2; }
[ "$#" -eq 4 ] || usage
doc="$1" base="$2" effort="$3" model="$4"
case "$effort" in effort=?*) ;; *) usage ;; esac
case "$model" in model=?*) ;; *) usage ;; esac

here="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 2
# shellcheck source=scripts/lib/git-clean.sh disable=SC1091
. "$here/../lib/git-clean.sh" || exit 2
# shellcheck source=scripts/lib/canon-path.sh disable=SC1091
. "$here/../lib/canon-path.sh" || exit 2
git_env_scrub
common="$(git -C "$here" rev-parse --path-format=absolute --git-common-dir)" || exit 2
primary="$(canon_path "$(dirname -- "$common")")" || exit 2
top="$(git rev-parse --show-toplevel)" || exit 2
top="$(canon_path "$top")" || exit 2
if [ "$top" = "$primary" ]; then
    echo "worker-start: the working directory is the primary checkout $primary; run from your own worktree" >&2
    exit 2
fi

out="$(bash "$here/queue-lock.sh" acquire "$doc")" || exit "$?"
# shellcheck disable=SC2016
token="$(printf '%s\n' "$out" | sed -n 's/^release-token: `\(.*\)`$/\1/p' | tail -n 1)"
[ -n "$token" ] || { echo "worker-start: queue-lock.sh printed no release token" >&2; exit 1; }

fail() {
    echo "worker-start: $1 failed" >&2
    if bash "$here/queue-lock.sh" release "$doc" "$token" >/dev/null; then
        echo "worker-start: the lock is released; run this command again" >&2
    else
        echo "worker-start: the lock release failed; report BLOCKED with release-token: \`$token\`" >&2
    fi
    exit 1
}

trap 'fail "interrupted"' INT TERM HUP
head="$(git log -1 --format=%H)" || fail "git log"
rc=0
git merge-base --is-ancestor "$base" HEAD || rc=$?
[ "$rc" -le 1 ] || fail "git merge-base"
verdict="$(bash "$here/../lib/usage-preflight.sh")" || fail "usage-preflight.sh"
verdict="${verdict##*$'\n'}"
[ -n "$verdict" ] || fail "usage-preflight.sh"
bash "$here/chief-kit/append-results.sh" "$doc" \
    "LIVE — started, $effort $model, lock release-token \`$token\`; HEAD $head, base ancestor rc=$rc; usage-preflight $verdict" \
    || fail "append-results.sh"

# shellcheck disable=SC2016
printf 'release-token: `%s`\nHEAD %s\nbase ancestor rc=%s\nusage-preflight %s\n' "$token" "$head" "$rc" "$verdict"
