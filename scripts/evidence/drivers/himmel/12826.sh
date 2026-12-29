#!/usr/bin/env bash
# evidence: the fleet runtime no longer offers the retired claudex lane, and a live lane still parses
# verify: fix
# mutate: scripts/lib/fleet_runtime.py::parser.add_argument('--lane', choices=['native', 'openrouter', 'deepseek', 'api'], default='native')
# not-shown: a real worker launch; only the argparse choices refusal is driven (https://docs.python.org/3/library/argparse.html#choices)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$(pwd)"
w="$(mktemp -d "${TMPDIR:?}/ev-12826.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w"
printf '# worker\n' > "$w/brief.md"

parse() { python3 -I "$repo/scripts/lib/fleet_runtime.py" unlaunched --doc "$w/brief.md" --lane "$1" 2>&1; }

out="$(parse claudex)"
rc=$?
echo "$out"
[ "$rc" = 2 ] || fail "the parser took --lane claudex (rc=$rc)"
case "$out" in *"invalid choice: 'claudex'"*) ;; *) fail "the parser refused for another reason" ;; esac
echo "retired lane: refused"

parse deepseek || fail "the live deepseek lane was refused"
echo "live lane: accepted"
echo "EVIDENCE-CLAIM holds"
exit 0
