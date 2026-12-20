#!/usr/bin/env bash
# scripts/one-shot/no-himmel-check-names.sh - no adopter file names a Himmel CI check or workflow.
# standalone-cli: chief — a one-shot removal check run by hand; never a suite, a hook or a CI step
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
root="${NO_HIMMEL_NAMES_ROOT:-$(cd "$HERE/../.." && pwd)}"
EXTRA=(scripts/hooks/check-security-reviewed.sh scripts/lib/cr-first-release.sh)
TOKEN_CHARS='A-Za-z0-9._/-'

scan() {
    local r=$1 portable files names generic n re f hits=""
    portable=$(awk '/^PORTABLE_FILES=\(/{f=1;next} f&&/^\)/{exit} f{print $1}' "$r/scripts/adopt.sh")
    [ -n "$portable" ] || { echo "FAIL: no PORTABLE_FILES parsed from $r/scripts/adopt.sh"; return 2; }
    files=$({ printf '%s\n' "$portable"
              git -C "$r" ls-files scripts/cr | grep -vE '(^|/)(test-[^/]*|[^/]*\.test\.[^/]*)$|/(testdata|fixtures)/'
              printf '%s\n' "${EXTRA[@]}"; } | sort -u)
    generic=$(grep -vE '^[[:space:]]*(#|$)' "$r/scripts/ci/fixtures/generic-check-names.txt") \
        || { echo "FAIL: cannot read generic-check-names.txt"; return 2; }
    names=$(grep -vE '^[[:space:]]*(#|$)' "$r/scripts/ci/fixtures/ci-go-gate-required-contexts.txt" | grep -vxF -- "$generic")
    [ -n "$names" ] || { echo "FAIL: no check names read"; return 2; }
    while IFS= read -r n; do
        # shellcheck disable=SC2016
        re=$(printf '%s' "$n" | sed 's/[][\.*^$()+?{}|]/\\&/g')
        while IFS= read -r f; do
            [ -f "$r/$f" ] || continue
            hits="$hits$(grep -nE "(^|[^$TOKEN_CHARS])${re}((\\.ya?ml)?([^$TOKEN_CHARS]|\$))" "$r/$f" | cut -d: -f1 | sed "s|^|$f:|; s|\$| $n|")"$'\n'
        done <<< "$files"
    done <<< "$names"
    printf '%s' "$hits" | sed '/^$/d'
}

fail=0
out=$(scan "$root") || { printf '%s\n' "$out"; exit 1; }
if [ -n "$out" ]; then
    printf 'FAIL: an adopter file names a Himmel check or workflow:\n%s\n' "$out"
    fail=1
else
    echo "ok: no adopter file names a Himmel check or workflow"
fi

# shellcheck source=../lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 1
ctl=$(tmpdir) || exit 1
trap 'rm -rf "$ctl"' EXIT
mkdir -p "$ctl/scripts/ci/fixtures" "$ctl/scripts/cr" "$ctl/scripts/lib"
cp "$root/scripts/ci/fixtures/ci-go-gate-required-contexts.txt" "$root/scripts/ci/fixtures/generic-check-names.txt" "$ctl/scripts/ci/fixtures/"
printf 'PORTABLE_FILES=(\n  scripts/lib/a.sh\n)\n' > "$ctl/scripts/adopt.sh"
printf 'echo "re-run the commit-lint job"\necho "see pr-title-lint.yml"\necho "check-git-env-scrub.sh and a lint step"\n' > "$ctl/scripts/lib/a.sh"
printf 'echo "wait for codeowner-review-gate"\n' > "$ctl/scripts/cr/b.sh"
printf 'codeowner-review-gate\n' > "$ctl/scripts/cr/test-b.sh"
git -C "$ctl" init -q && git -C "$ctl" add -A || exit 1
got=$(scan "$ctl")
want='scripts/cr/b.sh:1 codeowner-review-gate
scripts/lib/a.sh:1 commit-lint
scripts/lib/a.sh:2 pr-title-lint'
if [ "$(printf '%s\n' "$got" | sort)" = "$want" ]; then
    echo "ok: control: a planted name and its workflow file are caught; a longer word, a generic name and a suite are not"
else
    printf 'FAIL: control scan got:\n%s\nwant:\n%s\n' "$got" "$want"; fail=1
fi
exit "$fail"
