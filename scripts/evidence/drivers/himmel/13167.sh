#!/usr/bin/env bash
# evidence: the T3 launch preflight refuses a build brief that names a guard-loaded file and carries no resume_cwd, refuses a build brief with no Writes line, and says so when the guard file check is skipped
# verify: fix
# mutate: scripts/handover/chief-kit/brief-lint.sh::|| root="$guard_root"
# not-shown: a real T3 thread launch and a worker locked out by its own PreToolUse hooks (https://docs.anthropic.com/en/docs/claude-code/hooks); the briefs are synthetic and only the preflight runs
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-13167.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/repo"
export HOME="$w/home" LAUNCH_PREFLIGHT_NO_FETCH=1

pf() { out="$(bash scripts/t3/launch-preflight.sh check "$@" --repo "$w/repo" 2>&1)"; rc=$?; echo "   rc=$rc"; }
says() { case "$out" in *"$1"*) ;; *) fail "$2: $(printf '%s' "$out" | sed "s|$w|<scratch>|g" | sed -n 1p)" ;; esac; }

printf 'ROUTE: build\n\n# a guard edit\n\n> **Writes:** scripts/lib/bash-ast.sh\n' > "$w/guard.md"
printf 'ROUTE: build\n\n# a build\n' > "$w/nowrites.md"
printf 'ROUTE: build\n\n# no guard file\n\n> **Writes:** scripts/cr/review-round.sh\n' > "$w/control.md"
printf 'ROUTE: research\n\n# reads only\n' > "$w/research.md"

echo "1. build brief names scripts/lib/bash-ast.sh, no resume_cwd, ordinary instance -> refused"
pf "$w/guard.md"
[ "$rc" -eq 1 ] || fail "a brief that names a guard-loaded file was not refused (rc $rc)"
says "PREFLIGHT GUARD-LIB" "the refusal is not the guard file check"
says "scripts/lib/bash-ast.sh (run by " "the refusal does not name the file and its guard"

echo "2. the same brief with the maintainer-hooks profile -> passes"
pf "$w/guard.md" --profile maintainer-hooks
[ "$rc" -eq 0 ] || fail "maintainer-hooks was refused (rc $rc)"
says "PREFLIGHT OK" "maintainer-hooks did not read OK"

echo "3. build brief with no Writes line -> refused, and the message says what to add"
pf "$w/nowrites.md"
[ "$rc" -eq 1 ] || fail "a build brief with no Writes line was not refused (rc $rc)"
says 'no filled Writes line: add' "the refusal does not say what to add"

echo "4. control: a brief that names only scripts/cr/review-round.sh -> passes with no guard line"
pf "$w/control.md"
[ "$rc" -eq 0 ] || fail "a brief that touches no guard file was refused (rc $rc)"
[ "$out" = "PREFLIGHT OK" ] || fail "the control printed more than PREFLIGHT OK"

echo "5. nothing to check -> passes and prints the skip with its reason"
pf "$w/research.md"
[ "$rc" -eq 0 ] || fail "a brief that is no build was refused (rc $rc)"
says "PREFLIGHT WARN GUARD-LIB skipped=no-writes-line" "the skipped check was silent"

echo "EVIDENCE-CLAIM holds"
exit 0
