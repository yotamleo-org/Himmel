#!/usr/bin/env bash
# evidence: the bypass-launchd suite's first section (a billed request launches only on the operator's go code) passes when the scratch home sits behind a symlink, as macOS /tmp does.
# not-shown: the rest of the suite (about 40 minutes), a real macOS runner, and the BSD-like shim section.
# mutate: scripts/station-ops/test-bypass-launchd.sh:25
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree=$PWD
suite="$tree/scripts/station-ops/test-bypass-launchd.sh"
[ -f "$suite" ] || fail "run this driver from the repository root"
command -v jq >/dev/null 2>&1 || fail "jq is missing"
work="$(mktemp -d "${TMPDIR:?}/ev-10617.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
work="$(cd "$work" && pwd -P)" || fail "no scratch directory"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/real/himmel_tmp" || fail "no scratch roots"
ln -s "$work/real" "$work/home" || fail "no symlinked home"

end="$(grep -n '^echo "== api_account= carries' "$suite" | head -n 1 | cut -d: -f1)"
[ -n "$end" ] || fail "the first section's end marker is gone from the suite"
# shellcheck disable=SC2016 # the appended line expands inside the slice, not here
{ head -n $((end - 1)) "$suite" | sed 's|^REPO_ROOT=.*|REPO_ROOT="${EV_TREE:?}"|'; echo 'stop; echo "SLICE passed=$PASS failed=$FAIL"'; } >"$work/slice.sh"

echo "1. the suite's first section, with HOME behind a symlink"
out="$(cd "$tree" && EV_TREE="$tree" HOME="$work/home" bash "$work/slice.sh" 2>&1)"
echo "$out" | grep -E '^  (PASS|FAIL)  |^SLICE ' | sed 's/^  //'
passed="$(printf '%s\n' "$out" | sed -n 's/^SLICE passed=\([0-9]*\) failed=\([0-9]*\)$/\1 \2/p')"
[ -n "$passed" ] || { printf '%s\n' "$out" | sed "s|$work|<work>|g"; fail "the section did not finish"; }
[ "${passed#* }" = 0 ] || { printf '%s\n' "$out" | grep -o 'REFUSED malformed: [a-z, -]*' | sort -u; fail "rows failed behind the symlinked home"; }
[ "${passed% *}" -ge 4 ] || fail "too few rows ran"
echo "EVIDENCE-CLAIM holds"
