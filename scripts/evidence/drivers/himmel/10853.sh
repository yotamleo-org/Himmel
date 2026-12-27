#!/usr/bin/env bash
# evidence: An exit code the header does not list is refused at commit (the old clear-review-marker.sh header lacks exit 96), and so is a new baseline row.
# verify: feature
# mutate: scripts/lint/exit-parity.sh::for (c in used) if
# not-shown: The CI step, which runs the same script over the merge range (https://docs.github.com/en/actions).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lint="$PWD/scripts/lint/exit-parity.sh"
entry='bash scripts/lint/exit-parity.sh --staged --baseline scripts/lint/exit-parity-baseline.tsv'
w="$(mktemp -d "${TMPDIR:?}/ev-10853.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

[ -f "$lint" ] || fail "no check compares a script's Exit header with its exit codes"
grep -qF "entry: $entry" .pre-commit-config.yaml || fail "pre-commit does not run the check"
node scripts/lanes/lane-guide-parity.mjs || fail "the lane facts disagree with the lane list"

git init -q "$w/repo" || fail "setup: git init"
cd "$w/repo" || fail "setup: no repository"
git config user.email t@t || fail "setup: git config"
git config user.name t || fail "setup: git config"
mkdir -p scripts/lint scripts/cr
: > scripts/lint/exit-parity-baseline.tsv
git add -A || fail "setup: git add"
git commit -qm base || fail "setup: base commit"

old=scripts/cr/clear-review-marker.sh
marker() {
  {
    echo '#!/usr/bin/env bash'
    cat <<'EOF'
# Exit codes (--check-findings reads, never clears: 0, 10, 12, 14 and 15 mean what
# its Usage entry above says, and 11 is the same missing tool as below):
#   0   marker cleared (or --dry-run passed, or no marker — nothing to do)
#   10  usage error
#   11  required tool or component missing (git / node / the branch-lock lib)
#   12  cannot resolve the branch, its tip, or the marker path, or the branch
#       is not the one checked out in cwd — refused
#   13  the branch tip, the marker SHA/lane/remote binding changed while the
#       gates ran, or a concurrent marker writer holds the branch lock —
#       re-run /pr-check
EOF
    [ -z "$1" ] || echo "$1"
    cat <<'EOF'
chokepoint_seam_guard scripts/cr/clear-review-marker.sh || exit 96
exit 10
exit 11
exit 12
exit 13
exit 14
exit 15
EOF
  } > "$old"
  git add -A || fail "setup: git add"
}
check() { out="$(bash "$lint" --staged --baseline scripts/lint/exit-parity-baseline.tsv 2>&1)"; rc=$?; echo "$1 -> rc $rc"; echo "$out"; }

marker ''
check "1. the header and seam guard of clear-review-marker.sh as they were at 147213f608"
[ "$rc" = 1 ] || fail "the undocumented exit 96 passed"
grep -q "does not list 96" <<<"$out" || fail "the refusal does not name 96"

printf '%s\t96\tundocumented\n' "$old" > scripts/lint/exit-parity-baseline.tsv
git add -A || fail "setup: git add"
check "2. the same, with a baseline row added for it"
[ "$rc" = 1 ] || fail "a new baseline row was accepted"
grep -q "new baseline row" <<<"$out" || fail "the refusal does not name the row"

: > scripts/lint/exit-parity-baseline.tsv
marker '#   96  the seam guard refused'
check "3. the same text once the header names 96"
[ "$rc" = 0 ] || fail "a header that names 96 was refused"

echo "EVIDENCE-CLAIM holds"
