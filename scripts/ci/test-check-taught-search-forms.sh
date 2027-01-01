#!/usr/bin/env bash
# shellcheck disable=SC2016  # the backticks are literal text in the planted fixtures
# Smoke test for scripts/ci/check-taught-search-forms.sh: the taught files keep a working
# search form, and a planted bare form is refused.
#
# Usage: bash scripts/ci/test-check-taught-search-forms.sh
set -uo pipefail

CHECK="$(cd "$(dirname "$0")" && pwd)/check-taught-search-forms.sh"
FAILED=0
T="$(mktemp -d "${TMPDIR:-/tmp}/taught-forms.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT

expect() {
    local label=$1 want=$2 got=$3
    if [ "$got" = "$want" ]; then
        echo "PASS $label (rc=$got)"
    else
        echo "FAIL $label - expected rc=$want, got rc=$got"
        FAILED=$((FAILED + 1))
    fi
}

run() { bash "$CHECK" "$@" >/dev/null 2>&1; echo $?; }

expect "the taught files pass" 0 "$(run)"
REPO="$(cd "$(dirname "$CHECK")/../.." && pwd)"
expect "AGENTS.md teaches the qmd wrapper form" 0 "$(grep -q -F 'bash scripts/lib/qmd-bounded.sh query -c' "$REPO/AGENTS.md"; echo $?)"
TAUGHT_SPECS="$(sed -n "/^TAUGHT='/,/'\$/p" "$CHECK" | sed -e "s/^TAUGHT='//" -e "s/'\$//")"
fake_root() {
    local r=$1 f
    mkdir -p "$r/scripts/ci"
    cp "$CHECK" "$r/scripts/ci/check-taught-search-forms.sh"
    while IFS= read -r f; do
        mkdir -p "$(dirname "$r/$f")"
        printf 'bash scripts/lib/qmd-bounded.sh query -c luna "x"\n' >"$r/$f"
    done <<<"$TAUGHT_SPECS"
}
run_fake() { bash "$1/scripts/ci/check-taught-search-forms.sh" >/dev/null 2>&1; echo $?; }
fake_root "$T/fake-ok"
expect "default mode: a clean fake root passes" 0 "$(run_fake "$T/fake-ok")"
fake_root "$T/fake-bare"
printf 'qmd query "x"\n' >"$T/fake-bare/docs/token-economy.md"
expect "default mode: a bare form in a listed file fails" 1 "$(run_fake "$T/fake-bare")"
fake_root "$T/fake-empty"
: >"$T/fake-empty/docs/handover/running-a-chief.md"
expect "default mode: an emptied listed file cannot be evaluated" 2 "$(run_fake "$T/fake-empty")"

taught_n="$(printf '%s\n' "$TAUGHT_SPECS" | grep -c .)"
expect "the TAUGHT list was read" 0 "$(grep -q . <<<"$TAUGHT_SPECS"; echo $?)"
expect "the judge brief template is on the TAUGHT list" 0 "$(grep -qxF docs/handover/judge-brief-template.md <<<"$TAUGHT_SPECS"; echo $?)"
mutated=0
while IFS= read -r f; do
    fake_root "$T/mut-bare-$mutated"
    printf 'qmd query "x"\n' >"$T/mut-bare-$mutated/$f"
    expect "default mode: a bare form planted in $f fails" 1 "$(run_fake "$T/mut-bare-$mutated")"
    fake_root "$T/mut-empty-$mutated"
    : >"$T/mut-empty-$mutated/$f"
    expect "default mode: emptying $f cannot be evaluated" 2 "$(run_fake "$T/mut-empty-$mutated")"
    mutated=$((mutated + 1))
done <<<"$TAUGHT_SPECS"
expect "default mode: the control mutated every TAUGHT entry" "$taught_n" "$mutated"

mkdir -p "$T/partial-awk"
printf '#!/bin/sh\nIFS= read -r line; printf "%%s\\n" "$line"; exit 1\n' >"$T/partial-awk/awk"
chmod +x "$T/partial-awk/awk"
printf 'clean line\nqmd query "x"\n' >"$T/partial.md"
expect "the line-join awk failing after partial output fails closed" 2 "$(PATH="$T/partial-awk:$PATH" bash "$CHECK" "$T/partial.md" >/dev/null 2>&1; echo $?)"
printf 'Search with:\n\nqmd query "question"\n' >"$T/bare-query.md"
expect "a planted bare qmd query fails" 1 "$(run "$T/bare-query.md")"
printf 'Try `qmd search keywords` first.\n' >"$T/bare-search.md"
expect "a planted bare qmd search in prose fails" 1 "$(run "$T/bare-search.md")"
printf '$ qmd vsearch "x"\n' >"$T/bare-vsearch.md"
expect "a planted bare qmd vsearch fails" 1 "$(run "$T/bare-vsearch.md")"
printf 'qmd \\\n  query -c luna "x"\n' >"$T/bare-continued.md"
expect "a bare qmd query split over a shell line continuation fails" 1 "$(run "$T/bare-continued.md")"
printf 'bash scripts/lib/qmd-bounded.sh \\\n  query -c luna "x"\n' >"$T/ok-continued.md"
expect "the wrapper form split over a shell line continuation passes" 0 "$(run "$T/ok-continued.md")"

printf 'bash scripts/lib/qmd-bounded.sh query -c luna "question"\n' >"$T/ok-wrapper.md"
expect "the qmd wrapper form passes" 0 "$(run "$T/ok-wrapper.md")"
printf 'use mcp__qmd__query or qmd get "#abc"\n' >"$T/ok-mcp.md"
expect "an MCP tool name and a non-search verb pass" 0 "$(run "$T/ok-mcp.md")"
printf 'qmd_bounded 60 qmd query x\n' >"$T/ok-sourced.md"
expect "a qmd_bounded call in a sourced script passes" 0 "$(run "$T/ok-sourced.md")"
printf 'the refused form is qmd query x <!-- taught-form-ok -->\n' >"$T/ok-marked.md"
expect "a marked mention of the refused form passes" 0 "$(run "$T/ok-marked.md")"

printf 'use mcp__qmd__query or qmd query x\n' >"$T/mixed-mcp.md"
expect "a bare form beside an MCP tool name fails" 1 "$(run "$T/mixed-mcp.md")"
printf 'qmd_bounded 60 qmd query x, then qmd search y\n' >"$T/mixed-sourced.md"
expect "a bare form beside a qmd_bounded call fails" 1 "$(run "$T/mixed-sourced.md")"

printf 'x\n' >"$T/unreadable.md"
chmod 000 "$T/unreadable.md"
if [ -r "$T/unreadable.md" ]; then
    echo "SKIP an unreadable file fails closed (this user reads mode 000 files)"
else
    expect "an unreadable file fails closed" 2 "$(run "$T/unreadable.md")"
fi

expect "a missing file fails closed" 2 "$(run "$T/no-such-file.md")"

if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "$FAILED FAILED"
exit 1
