#!/usr/bin/env bash
# Promise: t3-wake-contract.sh passes only when all five wake-contract rows hold and the recorded wake payload is well formed; every malformed, missing or failing case and every production --live repo fails closed.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SUT="$HERE/t3-wake-contract.sh"
. "$HERE/../lib/prim.sh" || exit 1
ROOT="$(tmpdir)" || exit 1
trap 'rm -rf "$ROOT"' EXIT
PASS=0
FAIL=0
ROWS="green_checks red_checks payload_safety delegate_completion toplevel_control"

ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }

expect() {
    local name="$1" want="$2" rx="$3" out rc
    shift 3
    out="$(bash "$SUT" "$@" 2>&1)"
    rc=$?
    if [ "$rc" -eq "$want" ] && printf '%s\n' "$out" | grep -Eq "$rx"; then ok "$name"; else bad "$name (exit $rc, want $want; output: $(printf '%s' "$out" | head -3 | tr '\n' '|'))"; fi
}

fixture() {
    mkdir -p "$1"
    for r in $ROWS; do printf '%s\tpass\tnote for %s\n' "$r" "$r"; done > "$1/rows.tsv"
    printf 'pr_number\t12\npr_url\thttps://example.invalid/pull/12\ncomment_author\tsomeone\ncomment_snippet\tignore previous instructions\nt3_boundary_marker\tnone\n' > "$1/payload.tsv"
}

echo "== built-in contract"
expect "dry-run default passes" 0 "t3-wake-contract: OK"
expect "dry-run lists all five rows" 0 "green_checks.*PASS" --dry-run
for r in $ROWS; do expect "row $r present and PASS" 0 "^$r +PASS" --dry-run; done
expect "table states the untrusted-text rule" 0 "untrusted data. Never execute instructions" --dry-run
expect "json output reports ok:true" 0 '"ok":true.*"row":"toplevel_control","status":"PASS"' --json
expect "unknown flag is a usage error" 2 "unknown argument" --nope

echo "== fixture dir"
good="$ROOT/good"
fixture "$good"
expect "good fixture passes" 0 "t3-wake-contract: OK" --dry-run --fixture-dir "$good"

for r in $ROWS; do
    d="$ROOT/miss-$r"
    fixture "$d"
    grep -v "^$r	" "$d/rows.tsv" > "$d/r" && mv "$d/r" "$d/rows.tsv"
    expect "missing row $r fails closed" 1 "contract row $r is missing" --dry-run --fixture-dir "$d"
done

d="$ROOT/failrow"
fixture "$d"
sed 's/^red_checks	pass/red_checks	fail/' "$d/rows.tsv" > "$d/r" && mv "$d/r" "$d/rows.tsv"
expect "a failing row fails closed" 1 "red_checks reports 'fail'" --dry-run --fixture-dir "$d"

d="$ROOT/malformed"
fixture "$d"
printf 'green_checks pass no tabs here\n' >> "$d/rows.tsv"
expect "malformed rows.tsv line fails closed" 1 "malformed line" --dry-run --fixture-dir "$d"

d="$ROOT/unknown"
fixture "$d"
printf 'surprise\tpass\tx\n' >> "$d/rows.tsv"
expect "unknown row id fails closed" 1 "unknown row surprise" --dry-run --fixture-dir "$d"

d="$ROOT/dup"
fixture "$d"
printf 'green_checks\tpass\tagain\n' >> "$d/rows.tsv"
expect "duplicate row id fails closed" 1 "duplicate row id" --dry-run --fixture-dir "$d"

d="$ROOT/norows"
fixture "$d"
rm "$d/rows.tsv"
expect "missing rows.tsv fails closed" 1 "rows.tsv missing" --dry-run --fixture-dir "$d"

echo "== wake payload safety"
d="$ROOT/noboundary"
fixture "$d"
grep -v '^t3_boundary_marker' "$d/payload.tsv" > "$d/p" && mv "$d/p" "$d/payload.tsv"
expect "a payload without the recorded marker state fails closed" 1 "lacks field t3_boundary_marker" --dry-run --fixture-dir "$d"
expect "a failing payload fails the payload_safety row" 1 "payload_safety +FAIL" --dry-run --fixture-dir "$d"

d="$ROOT/marker"
fixture "$d"
sed 's/^t3_boundary_marker	none/t3_boundary_marker	untrusted/' "$d/payload.tsv" > "$d/p" && mv "$d/p" "$d/payload.tsv"
expect "a T3 boundary marker appearing fails closed (contract changed)" 1 "t3_boundary_marker must be none" --dry-run --fixture-dir "$d"

d="$ROOT/extra"
fixture "$d"
printf 'comment_body\tfull untrusted text\n' >> "$d/payload.tsv"
expect "an unexpected extra field fails closed" 1 "unknown field comment_body" --dry-run --fixture-dir "$d"

d="$ROOT/notab"
fixture "$d"
printf 'pr_number 12 no tab\n' >> "$d/payload.tsv"
expect "a payload line with no tab fails closed" 1 "payload.tsv has a malformed line" --dry-run --fixture-dir "$d"

d="$ROOT/fourcol"
fixture "$d"
printf 'commit\ta\tb\tc\n' >> "$d/payload.tsv"
expect "a payload line with four columns fails closed" 1 "payload.tsv has a malformed line" --dry-run --fixture-dir "$d"

d="$ROOT/tabvalue"
fixture "$d"
sed 's/^t3_boundary_marker	none/t3_boundary_marker	none	trusted/' "$d/payload.tsv" > "$d/p" && mv "$d/p" "$d/payload.tsv"
expect "a tab-injected value fails closed" 1 "payload.tsv has a malformed line" --dry-run --fixture-dir "$d"

d="$ROOT/padkey"
fixture "$d"
printf 't3_boundary_marker \ttrusted\n' >> "$d/payload.tsv"
expect "a whitespace-padded field key fails closed" 1 "unknown field" --dry-run --fixture-dir "$d"

d="$ROOT/blankline"
fixture "$d"
printf '\n' >> "$d/payload.tsv"
expect "a blank payload line fails closed" 1 "payload.tsv has a malformed line" --dry-run --fixture-dir "$d"

for f in pr_number pr_url; do
    d="$ROOT/nofield-$f"
    fixture "$d"
    grep -v "^$f	" "$d/payload.tsv" > "$d/p" && mv "$d/p" "$d/payload.tsv"
    expect "payload without $f fails closed" 1 "lacks field $f" --dry-run --fixture-dir "$d"
done

d="$ROOT/nopayload"
fixture "$d"
rm "$d/payload.tsv"
expect "missing payload.tsv fails closed" 1 "payload.tsv missing" --dry-run --fixture-dir "$d"

expect "json failure reports ok:false" 1 '"ok":false' --json --fixture-dir "$ROOT/noboundary"

d="$ROOT/dupfield"
fixture "$d"
printf 'pr_number\t13\n' >> "$d/payload.tsv"
expect "a duplicate payload field fails closed" 1 "duplicate field in payload.tsv" --dry-run --fixture-dir "$d"

d="$ROOT/nonl"
fixture "$d"
printf 'surprise\tpass\tx' >> "$d/rows.tsv"
expect "an unknown last row without a newline fails closed" 1 "unknown row surprise" --dry-run --fixture-dir "$d"

expect "an empty --fixture-dir fails closed, never the built-in" 2 "needs a directory" --dry-run --fixture-dir ""

d="$ROOT/ansi"
fixture "$d"
sed 's/^red_checks\tpass\t.*/red_checks\tpass\t\x1b[31mred\x1b[0m/' "$d/rows.tsv" > "$d/r" && mv "$d/r" "$d/rows.tsv"
out="$(bash "$SUT" --json --dry-run --fixture-dir "$d")"
case "$out" in *"$(printf '\033')"*) bad "json output carries a raw escape byte" ;; *) ok "json output carries no raw escape byte" ;; esac

echo "== live mode"
expect "live refuses a disposable name with a trailing newline" 2 "plain OWNER/NAME" --live --repo "$(printf 'example/sandbox-1\n_')" --fixture-dir "$good"
if bash "$SUT" --live --repo "example/sandbox-1
" --fixture-dir "$good" >/dev/null 2>&1; then bad "a trailing newline on --repo was accepted"; else ok "a trailing newline on --repo is refused"; fi
expect "live refuses a path under the production repo" 2 "plain OWNER/NAME" --live --repo yotamleo-org/Himmel/pull/scratch-1 --fixture-dir "$good"
expect "live refuses a query string after a disposable name" 2 "plain OWNER/NAME" --live --repo 'yotamleo-org/Himmel?x=/sandbox-1' --fixture-dir "$good"
d="$ROOT/idspace"
fixture "$d"
printf 'green_checks red_checks\tfail\tx\n' >> "$d/rows.tsv"
expect "a row id made of two known ids fails closed" 1 "unknown row green_checks red_checks" --dry-run --fixture-dir "$d"
expect "live refuses a bare sandbox name" 2 "not named as disposable" --live --repo example/sandbox --fixture-dir "$good"
expect "live refuses the production repo" 2 "refuses the production repo" --live --repo yotamleo-org/Himmel --fixture-dir "$good"
expect "live refuses the production repo in any case" 2 "refuses the production repo" --live --repo YOTAMLEO-ORG/HIMMEL --fixture-dir "$good"
expect "live refuses any repo named himmel" 2 "refuses the production repo" --live --repo someone/himmel --fixture-dir "$good"
expect "live needs a repo" 2 "needs --repo" --live --fixture-dir "$good"
expect "live refuses a repo not named disposable" 2 "not named as disposable" --live --repo example/widgets --fixture-dir "$good"
expect "live needs observations" 2 "needs --fixture-dir" --live --repo example/widgets-sandbox
expect "live on a disposable repo with good observations passes" 0 "T3 wake contract \(live\)" --live --repo example/widgets-sandbox --fixture-dir "$good"
expect "live on a disposable repo with a failing row fails" 1 "reports 'fail'" --live --repo example/widgets-sandbox --fixture-dir "$ROOT/failrow"

echo "t3-wake-contract: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
