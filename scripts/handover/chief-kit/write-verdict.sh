#!/usr/bin/env bash
# Usage: write-verdict.sh <qid> <GO|NO-GO> <head> --pr <n> --evidence-file <path> [--judge <name>] [--branch <name>] [--prior <GO|NO-GO>] [--repo <owner/name>] [--model <id>] [--effort <level>] [--route-id <id>] [--thread-id <id> --provider <id> [--verify-route]] [--delta-noop <judged-head>] [--lane] [--cause <ci|outside-code|authority|thin-question|defect>] [--supersedes <qid>/<name>:<sha256> ...] [--ruling <decision id>] [--tests-by-github [--suite-skip <test> ...]]
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/../../cr/anchor-handoff.sh" || exit 2
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "write-verdict: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/chief-kit/write-verdict.sh || exit 96
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
exec "$BASH" "$here/../write-verdict.sh" "$@"
