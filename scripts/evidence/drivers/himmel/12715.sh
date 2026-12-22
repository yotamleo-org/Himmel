#!/usr/bin/env bash
# evidence: Where setsid is missing (macOS) the not-ready test's slow-escape seam still starts its child in a new session, so the escape row exercises a real process-group escape instead of dying on a missing binary.
# verify: fix
# mutate: scripts/handover/chief-kit/test-not-ready.sh::    os.setsid()
# not-shown: The full test-not-ready.sh suite on macOS (run on the Mac mini) and the other changed and skipped suite rows (https://docs.python.org/3/library/os.html#os.setsid)
# billed-exempt: Check 25 evidence driver runs a local python fork, no call leaves the machine
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

src=scripts/handover/chief-kit/test-not-ready.sh
[ -f "$src" ] || setup_error "missing $src"
command -v python3 >/dev/null 2>&1 || setup_error python3

base="$(mktemp -d "${TMPDIR:-$HOME}/ev12715.XXXXXX")" || setup_error tmpdir # prim-ok: private fixture dir
trap 'rm -rf -- "$base"' EXIT
base="$(cd "$base" && pwd -P)" || setup_error tmpdir

awk '/^        exec python3 -I -c /{f=1} f{print} f && /marker-child"$/{exit}' "$src" > "$base/raw.sh" || setup_error extract
[ -s "$base/raw.sh" ] || fail "the setsid-less fallback is not in $src"
body="$(cat "$base/raw.sh")"
body="${body/exec python3/python3}"
body="${body/sleep 12; :/ps -o pgid= -p \$\$ > \\\"\$0.pg\\\"; :}"
printf '%s\n' "$body" > "$base/fallback.sh"

FIXTURE="$base" bash "$base/fallback.sh" || fail "the fallback exited non-zero"
[ -f "$base/marker-child.up" ] || fail "the escaped child never started"
echo "the fallback started the escaped child without setsid"
[ -s "$base/marker-child.pg" ] || fail "the escaped child recorded no process group"
child_pgid="$(tr -d ' \n' < "$base/marker-child.pg")"
my_pgid="$(ps -o pgid= -p $$ | tr -d ' ')"
echo "   child left the caller's process group: $([ "$child_pgid" != "$my_pgid" ] && echo yes || echo no)"
[ "$child_pgid" != "$my_pgid" ] || fail "the child stayed in the caller's process group"

echo "EVIDENCE-CLAIM holds"
