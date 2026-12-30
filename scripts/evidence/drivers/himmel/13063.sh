#!/usr/bin/env bash
# evidence: the check-name scan takes its helper library from its own checkout, so it can scan a tree that does not hold one.
# verify: fix
# mutate: scripts/one-shot/no-himmel-check-names.sh::. "$HERE/../lib/prim.sh" || exit 1
set -u
# not-shown: the names GitHub reports as check runs on a real PR (https://docs.github.com/rest/checks), and the note wording and suite assertions the affected shell suites cover

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$PWD}"
cd "$ROOT" || fail "no checkout"
scan="$PWD/scripts/one-shot/no-himmel-check-names.sh"
[ -f "$scan" ] || fail "no scan script at this ref"

[ -n "${TMPDIR:-}" ] || fail "no TMPDIR"
tmp="$(mktemp -d "$TMPDIR/ev-scan.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'find "$tmp" -delete 2>/dev/null' EXIT
tree="$tmp/tree"
mkdir -p "$tree/scripts/ci/fixtures" "$tree/scripts/cr" "$tmp/home"
cp scripts/ci/fixtures/ci-go-gate-required-contexts.txt scripts/ci/fixtures/generic-check-names.txt "$tree/scripts/ci/fixtures/" || fail "cannot copy the name lists"
printf 'PORTABLE_FILES=(\n  scripts/adopt.sh\n)\n' > "$tree/scripts/adopt.sh"
env HOME="$tmp/home" git -C "$tree" init -q || fail "cannot make a tree"
env HOME="$tmp/home" git -C "$tree" add -A || fail "cannot index the tree"

echo "1. scan a tree with no scripts/lib"
out="$(env HOME="$tmp/home" NO_HIMMEL_NAMES_ROOT="$tree" bash "$scan" 2>/dev/null </dev/null)"
rc=$?
echo "   scan exit: $rc"

[ "$rc" = 0 ] || fail "the scan did not finish on a tree without a helper library"
grep -q '^ok: control:' <<<"$out" || fail "the scan's control did not run"
echo "EVIDENCE-CLAIM holds"
