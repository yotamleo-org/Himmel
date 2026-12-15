#!/usr/bin/env bash
# evidence: the temp-path lint accepts the two private sandbox mount lines in run-shell-tests.sh and still rejects any other host temp path there!
# not-shown: the sandboxed test runner itself, which a later change to the ticket adds; the record.sh TSV mutation cases, which test-record.sh proves
# mutate: scripts/lint/no-tmp-literal-allow.tsv:56
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12799.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" || fail "no scratch home"

t="/""tmp"
v="/var/""tmp"
r="$w/lint-repo"
mkdir -p "$r/scripts/lint" "$r/scripts/ci" || fail "no lint repo"
cp "$src/scripts/lint/check-no-tmp-literal.sh" "$src/scripts/lint/no-tmp-literal-allow.tsv" "$r/scripts/lint/" || fail "no lint copy"
g() { env -i PATH="/usr/bin:/bin" HOME="$w/home" git -C "$r" "$@"; }
{ g init -q && g config user.name fixture && g config user.email fixture && g add scripts && g commit -qm base; } || fail "no base commit"

{
    printf '%s\n' '#!/usr/bin/env bash'
    printf '    --tmpfs %s --tmpfs /run)\n' "$t"
    # shellcheck disable=SC2016 # the fixture line must keep its literal dollar signs
    printf '  _sbx=("${_sbx_head[@]}" --bind "$_tmp/.vartmp" %s)\n' "$v"
} > "$r/scripts/ci/run-shell-tests.sh" || fail "no fixture write"
{ g add scripts && g commit -qm added; } || fail "no added commit"

lint() { (cd "$r" && env -i PATH="/usr/bin:/bin" HOME="$w/home" TMPDIR="$w" bash scripts/lint/check-no-tmp-literal.sh --range HEAD~1 > "$w/lint.out" 2>&1); }

echo "== temp path lint on the two sandbox mount lines"
lint || fail "the lint rejected $(grep -c 'literal tmp path' "$w/lint.out") sandbox mount line(s)"

echo "== temp path lint on a host temp path in the same file"
printf 'echo %s/leak\n' "$t" >> "$r/scripts/ci/run-shell-tests.sh" || fail "no control write"
{ g add scripts && g commit -qm leak; } || fail "no control commit"
lint
rc=$?
[ "$rc" -eq 1 ] || fail "a host temp path in the file was not rejected (exit $rc)"

echo "EVIDENCE-CLAIM holds"
exit 0
