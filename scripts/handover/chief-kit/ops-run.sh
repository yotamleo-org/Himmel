#!/usr/bin/env bash
# scripts/handover/chief-kit/ops-run.sh — run one allowlisted chief-kit script and return one verdict line.
# Platform guard: Linux bash 3.2+ (timeout from coreutils; node for board.mjs).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT="${OPS_KIT_DIR:-$HERE}"
OUT_DIR="${OPS_OUT_DIR:-${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/himmel-ops-$(id -u)}"

if [ "$#" -eq 1 ]; then
    case "$1" in
        -h|--help)
            cat <<'EOF'
ops-run.sh — run one allowlisted chief-kit script and print one verdict line.

Usage:
  ops-run.sh <script> [args...]
  ops-run.sh -h | --help

Allowlisted scripts (basename only; paths and unlisted names are refused):
  ready-check.sh, close-wrapped-worker.sh, worker-event.sh, wrap-merged.sh,
  action-zero.sh (--acquire is refused), next-dispatchable.sh, board.mjs,
  check-ci.sh

Output (one line on stdout):
  OPS <script> rc=<n> <PASS|FAIL|ESCALATE|TIMEOUT> out=<file> :: <fact>
  OPS <script> rc=2 REFUSED <reason>

Full command output is written to <file>. <fact> is the leading verdict phrase
on the last non-blank output line (READY-CHECK PASS|FAIL, COVERAGE-LINT
PASS|FAIL, HANDLED, ESCALATE, CLOSABLE, WITHHELD), or "see out file".

Environment:
  OPS_OUT_DIR   Directory for output files (private to you, not a symlink; default:
                XDG_RUNTIME_DIR or the system temp folder, subdir himmel-ops-<uid>)
  OPS_TIMEOUT   Timeout in seconds (default: 300)

Exit codes:
  0        child script passed
  2        usage, help, or refused (unlisted script, missing file, bad out dir)
  10       child script returned ESCALATE
  124,137  timed out
  other    child script's own exit code (FAIL; can be 2 as well)
EOF
            exit 2 ;;
    esac
fi

[ "$#" -ge 1 ] || { echo "usage: ops-run.sh <script> [args...]" >&2; exit 2; }
name="$1"; shift

refuse() {
    safe="$(printf '%s' "$name" | tr -c 'A-Za-z0-9._-' '?' | cut -c1-40)"
    echo "OPS $safe rc=2 REFUSED $1"
    exit 2
}

case "$name" in
    ready-check.sh|close-wrapped-worker.sh|worker-event.sh|wrap-merged.sh|action-zero.sh|next-dispatchable.sh|board.mjs|check-ci.sh) ;;
    *) refuse "not-on-allowlist" ;;
esac
if [ "$name" = "action-zero.sh" ]; then
    for a in "$@"; do [ "$a" = "--acquire" ] && refuse "action-zero --acquire (a lock would be the ops session's)"; done
fi
dir="$KIT"
[ "$name" = "check-ci.sh" ] && dir="${OPS_CI_DIR:-$HERE/../..}"
[ -f "$dir/$name" ] || refuse "script-missing"

[ -L "$OUT_DIR" ] && refuse "out-dir-is-symlink"
[ -d "$OUT_DIR" ] || mkdir -m 700 "$OUT_DIR" || refuse "no-out-dir"
[ -O "$OUT_DIR" ] && [ ! -L "$OUT_DIR" ] || refuse "out-dir-not-ours"
case "$(stat -c %a "$OUT_DIR")" in
    [0-7]00) ;;
    *) refuse "out-dir-not-private" ;;
esac
out="$(mktemp "$OUT_DIR/$name.XXXXXX")" || refuse "no-out-file"

case "$name" in
    *.mjs) timeout --kill-after=5 "${OPS_TIMEOUT:-300}" node "$dir/$name" "$@" >"$out" 2>&1 ;;
    *)     timeout --kill-after=5 "${OPS_TIMEOUT:-300}" bash "$dir/$name" "$@" >"$out" 2>&1 ;;
esac
rc=$?

case "$rc" in
    0) verdict=PASS ;;
    10) verdict=ESCALATE ;;
    124|137) verdict=TIMEOUT ;;
    *) verdict=FAIL ;;
esac

last="$(grep -v '^[[:space:]]*$' "$out" | tail -n 1 | tr -d '\000-\010\013-\037')"
fact="$(printf '%s' "$last" | sed -E -n 's/^((READY-CHECK|COVERAGE-LINT) (PASS|FAIL)|HANDLED|ESCALATE|CLOSABLE|WITHHELD)([^A-Za-z0-9_-].*)?$/\1/p')"
[ -n "$fact" ] || fact="see out file"

echo "OPS $name rc=$rc $verdict out=$out :: $fact"
exit "$rc"
