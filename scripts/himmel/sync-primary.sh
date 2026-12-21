#!/usr/bin/env bash
# scripts/himmel/sync-primary.sh - move the primary checkout to a revision, installing its locked runtime BEFORE HEAD advances.
# standalone-cli: operator — run by hand or by an update path to sync the primary checkout; a failed locked install leaves HEAD untouched.
# Usage: sync-primary.sh [--rev <rev>] [--approve-off-anchor <sha>] [--archive-dir <dir>]. Platform guard: POSIX bash 3.2+, Linux or macOS (git).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"

die()   { echo "sync-primary: $*" >&2; exit 1; }
usage() { echo "usage: sync-primary.sh [--rev <rev>] [--approve-off-anchor <full-sha>] [--archive-dir <dir>]" >&2; exit 2; }

rev="" approved="" archive_dir=""
while [ $# -gt 0 ]; do
    case "$1" in
        --rev)                [ $# -ge 2 ] || usage; rev=$2; shift 2 ;;
        --approve-off-anchor) [ $# -ge 2 ] || usage; approved=$2; shift 2 ;;
        --archive-dir)        [ $# -ge 2 ] || usage; archive_dir=$2; shift 2 ;;
        *) usage ;;
    esac
done

primary=$(bash "$HERE/station-record.sh" show | awk -F= '$1 == "primary" { print substr($0, 9); exit }') || die "no station record"
[ -n "$primary" ] && [ -d "$primary" ] || die "the station record names no primary checkout"

git -C "$primary" fetch --quiet origin || die "fetch from origin failed; HEAD untouched"
[ -n "$rev" ] || rev=refs/remotes/origin/main
full=$(git -C "$primary" rev-parse --verify --quiet "$rev^{commit}") || die "unknown revision $rev"

gate=(bash "$HERE/station-record.sh" check-rev "$full")
[ -z "$approved" ] || gate+=(--approve-off-anchor "$approved")
"${gate[@]}" || exit $?

tmp="$(tmpdir)" || die "cannot create a scratch directory"
trap 'rm -rf "$tmp"' EXIT
if git -C "$primary" show "$full:scripts/himmel/runtime.pointer" > "$tmp/pointer" 2>/dev/null \
    && grep -qx 'locked=1' "$tmp/pointer"; then
    install=(bash "$HERE/install-runtime.sh" --pointer "$tmp/pointer")
    [ -z "$archive_dir" ] || install+=(--archive-dir "$archive_dir")
    "${install[@]}" || die "locked runtime install failed; HEAD and the active runtime are untouched"
else
    echo "sync-primary: $full has no locked runtime; install skipped"
fi

git -C "$primary" merge --ff-only --quiet "$full" || die "cannot fast-forward $primary to $full"
echo "sync-primary: $primary at $full"
