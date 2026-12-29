#!/usr/bin/env bash
# verify: fix
# mutate: scripts/lint/check-ruff.sh::exit bad
# evidence: A Python finding that is not on the list turns the lint check red and names the file and rule, and the lint job calls that check.
# not-shown: ruff itself does not run here (a stand-in reports the findings); the CI job and the CI image do not run here
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd -P)" || fail "no checkout"
grep -q '^scripts/lint/test-check-ruff\.sh' "$src/scripts/ci/suite-tiers.tsv" || fail "no suite for a Python lint check is listed"
grep -qF 'bash scripts/lint/check-ruff.sh' "$src/.github/workflows/ci.yml" || fail "the lint job does not call a Python lint check"
echo "1. the check's suite is listed and the lint job calls the check"
check="$src/scripts/lint/check-ruff.sh"
[ -f "$check" ] || fail "no Python lint check in this version"

tmp="$(mktemp -d "${TMPDIR:?}/ev-14420.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
repo="$tmp/repo"
{ mkdir -p "$repo/scripts/lint" && git -C "$repo" init -q && : >"$repo/a.py" && git -C "$repo" add -f a.py; } || fail "no example repository"
repo="$(cd "$repo" && pwd -P)"
printf 'a.py\tF401\t1\n' >"$repo/scripts/lint/ruff-baseline.tsv"
printf '#!/bin/sh\ncat "%s/findings.json"\n' "$tmp" >"$tmp/ruff" || fail "no stand-in for ruff"
chmod +x "$tmp/ruff" || fail "no stand-in for ruff"
one="{\"filename\":\"$repo/a.py\",\"code\":\"F401\"}"

printf '[%s]' "$one" >"$tmp/findings.json"
(cd "$repo" && RUFF_BIN="$tmp/ruff" bash "$check") || fail "a listed finding is refused"
echo "2. a finding on the list passes"

printf '[%s,%s]' "$one" "$one" >"$tmp/findings.json"
out="$(cd "$repo" && RUFF_BIN="$tmp/ruff" bash "$check")"
rc=$?
echo "$out"
[ "$rc" -eq 1 ] || fail "a new finding is not refused"
grep -qF 'NEW  a.py F401' <<<"$out" || fail "the refusal does not name file and rule"
echo "3. one more finding is refused, naming file and rule"

echo "EVIDENCE-CLAIM holds"
