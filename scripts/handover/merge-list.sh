#!/usr/bin/env bash
# merge-list.sh <pr> [<pr> ...]: merge-on-green.sh --go for each PR in order, stopping at the first refusal.
# Prints merged, refused with code N, or not started per PR. --jira-transition is passed when the GO says contract=yes.
# Exit: 0 all merged; 2 wrong arguments, nothing started; 13 head unreadable; 17 no GO at head; else merge-on-green.sh's code.
set -uo pipefail
LC_ALL=C

usage() { echo "usage: merge-list.sh <pr> [<pr> ...] (PR numbers, digits only, each once)" >&2; exit 2; }
[ "$#" -gt 0 ] || usage
seen=" "
for pr in "$@"; do
    [[ $pr =~ ^[1-9][0-9]*$ ]] || usage
    case "$seen" in *" $pr "*) usage ;; esac
    seen="$seen$pr "
done

REPO="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)" || exit 2
cd "$REPO" || exit 2
# shellcheck source=../lib/handover-path.sh
. "$REPO/scripts/lib/handover-path.sh" || exit 2
# shellcheck source=../lib/go-gate.sh
. "$REPO/scripts/lib/go-gate.sh" || exit 2
GH_BIN="$REPO/scripts/lib/gh-read.sh"
[ -f "$GH_BIN" ] || GH_BIN=gh
GOROOT="$(go_resolve_root "$REPO")" || { echo "merge-list: cannot resolve the handover root; nothing started" >&2; exit 2; }

stopped=0
report=""
for pr in "$@"; do
    if [ "$stopped" -ne 0 ]; then
        report="${report}PR #$pr: not started"$'\n'
        continue
    fi
    rc=0 why=""
    head="$("$GH_BIN" pr view "$pr" --json headRefOid --jq .headRefOid </dev/null)" || head=""
    go="$GOROOT/.locks/go/$pr.$head"
    if ! [[ $head =~ ^[0-9a-f]{40}$ ]]; then
        rc=13 why=" (cannot read the PR head)"
    elif [ ! -f "$go" ]; then
        rc=17 why=" (no GO file at head $head)"
    else
        jt=""
        [ "$(sed -n 's/^contract=//p' "$go" | head -n 1)" != yes ] || jt=--jira-transition
        bash scripts/handover/merge-on-green.sh "$pr" ${jt:+"$jt"} --go "$go" </dev/null || rc=$?
    fi
    if [ "$rc" -eq 0 ]; then
        report="${report}PR #$pr: merged"$'\n'
    else
        report="${report}PR #$pr: refused with code $rc$why"$'\n'
        stopped=$rc
    fi
done
printf '%s' "$report"
exit "$stopped"
