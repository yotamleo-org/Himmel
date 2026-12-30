#!/usr/bin/env bash
# evidence: a worker whose Results end in BLOCKED reads BLOCKED even when a later section's bullet names another marker, and a doc with no Results section is still read whole.
# verify: fix
# mutate: scripts/lib/worker-tail-status.sh::*/*) [ ! -r "${BASH_SOURCE[0]%/*}/status-marker.sh" ]
# not-shown: the chief board over real pull requests (https://cli.github.com/manual/gh_pr_list) and the wrap gate that call the reader, the holds summary count, the manifest note and the two documentation pages, which the unit suites and the diff cover
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
helper="$PWD/scripts/lib/worker-tail-status.sh"
[ -f "$helper" ] || fail "no status reader"
w=$(mktemp -d "${TMPDIR:?}/ev-9640.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

printf '# t\n\n## Results\n\n- 09:00 LIVE - go\n- 10:00 BLOCKED - need a ruling\n\n## Resume\n\n- wait for the WRAPPED bullet before closing\n' > "$w/later.md"
printf '# t\n\n## Notes\n\n- 09:00 READY - no Results section\n' > "$w/free.md"
read_tail() { bash -c '. "$1" && worker_tail_status "$2"' _ "$helper" "$1"; }
later=$(read_tail "$w/later.md")
free=$(read_tail "$w/free.md")
echo "-- a BLOCKED Results tail followed by a section naming WRAPPED reads: ${later:-nothing}"
echo "-- a doc with no Results section reads: ${free:-nothing}"

[ "$later" = BLOCKED ] || fail "the later section masked the Results tail"
[ "$free" = READY ] || fail "a doc with no Results section was not read"
echo "EVIDENCE-CLAIM holds"
