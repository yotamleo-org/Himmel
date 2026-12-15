#!/usr/bin/env bash
# evidence: the temp-path lint accepts the intentional temp-path lines of the three T3 temp dir files and still rejects any other host temp path in them
# not-shown: the T3 temp dir change itself, which a later change to the ticket adds; the lint's own accept and refuse cases, which test-check-no-tmp-literal.sh proves
# mutate: scripts/lint/no-tmp-literal-allow.tsv:61
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-11773.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" || fail "no scratch home"

t="/""tmp"
r="$w/lint-repo"
mkdir -p "$r/scripts/lint" "$r/scripts/evidence/drivers/himmel" "$r/scripts/t3" || fail "no lint repo"
cp "$src/scripts/lint/check-no-tmp-literal.sh" "$src/scripts/lint/no-tmp-literal-allow.tsv" "$r/scripts/lint/" || fail "no lint copy"
g() { env -i PATH="/usr/bin:/bin" HOME="$w/home" git -C "$r" "$@"; }
{ g init -q && g config user.name fixture && g config user.email fixture && g add scripts && g commit -qm base; } || fail "no base commit"

drv="$r/scripts/evidence/drivers/himmel/11773.sh"
gen="$r/scripts/t3/provider-instances.sh"
tst="$r/scripts/t3/test-provider-instances.sh"
printf 'want="CLAUDE_CODE_TMPDIR=%s"\n' "$t" > "$drv" || fail "no driver fixture"
printf '  [{name: "CLAUDE_CODE_TMPDIR", value: "%s"}]\n' "$t" > "$gen" || fail "no generator fixture"
# shellcheck disable=SC2016 # the fixture line must keep its literal dollar signs
printf 'expect_eq "a Claude instance keeps its own tmp" "$(env_of S claudeAgent CLAUDE_CODE_TMPDIR)" %s\n' "$t" > "$tst" || fail "no test fixture"
{ g add scripts && g commit -qm added; } || fail "no added commit"

lint() { (cd "$r" && env -i PATH="/usr/bin:/bin" HOME="$w/home" TMPDIR="$w" bash scripts/lint/check-no-tmp-literal.sh --range HEAD~1 > "$w/lint.out" 2>&1); }

echo "== temp path lint on the three intentional lines"
lint || fail "the lint rejected $(grep -c 'literal tmp path' "$w/lint.out") intentional line(s)"

echo "== temp path lint on a host temp path in the same files"
printf '  [{name: "CLAUDE_CODE_TMPDIR", value: "%s/claude"}]\n' "$t" >> "$gen" || fail "no control write"
{ g add scripts && g commit -qm leak; } || fail "no control commit"
lint
rc=$?
[ "$rc" -eq 1 ] || fail "a host temp path in the file was not rejected (exit $rc)"

echo "EVIDENCE-CLAIM holds"
exit 0
