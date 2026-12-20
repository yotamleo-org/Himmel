#!/usr/bin/env bash
# evidence: check-ci.sh --except-context is honoured only where the checkout holds the maintainer fixture that lists the name: with the fixture the flag is taken silently, and a checkout without it ignores the flag with one note.
# verify: feature
# mutate: scripts/check-ci.sh:415
set -u
# not-shown: the exit status against a real PR's required status checks and merge state (https://docs.github.com/rest/checks), and the other files the change edits (cr-first-release classes, the outside-security audit, comment wording)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$PWD}"
cd "$ROOT" || fail "no checkout"
[ -f scripts/check-ci.sh ] || fail "no check-ci.sh at this ref"

tmp="$(mktemp -d "${TMPDIR:?}/ev-except.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'find "$tmp" -delete 2>/dev/null' EXIT
bin="$tmp/bin"; log="$tmp/calls.log"
mkdir -p "$bin" "$tmp/home" "$tmp/kept" "$tmp/bare"
printf '#!/bin/sh\necho "gh $*" >> "%s"\nexit 1\n' "$log" > "$bin/gh"
chmod +x "$bin/gh"
cp -R scripts "$tmp/kept/scripts" || fail "cannot copy the scripts tree"
cp -R scripts "$tmp/bare/scripts" || fail "cannot copy the scripts tree"
rm -f "$tmp/bare/scripts/ci/fixtures/maintainer-except-contexts.txt"

note="--except-context 'codeowner-review-gate' ignored"
notes=0
run_in() {
    : > "$log"
    err="$(env HOME="$tmp/home" PATH="$bin:/usr/bin:/bin" GIT_CEILING_DIRECTORIES="$tmp" timeout 60 \
        bash "$tmp/$1/scripts/check-ci.sh" 7 --grace 0 --settle 0 --except-context codeowner-review-gate 2>&1 >/dev/null </dev/null)"
    notes="$(printf '%s\n' "$err" | grep -cF -- "$note")"
    [ -s "$log" ] || fail "the $1 run stopped before reaching gh"
}

echo "1. a checkout holding the maintainer fixture"
run_in kept
echo "   ignored-flag notes: $notes"
kept_notes="$notes"

echo "2. the same checkout without the fixture"
run_in bare
echo "   ignored-flag notes: $notes"

[ "$kept_notes" = 0 ] || fail "the listed name was ignored in the checkout that holds the fixture"
[ "$notes" = 1 ] || fail "a checkout without the fixture still honoured the flag"
echo "EVIDENCE-CLAIM holds"
