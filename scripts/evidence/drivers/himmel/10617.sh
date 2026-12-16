#!/usr/bin/env bash
# evidence: the bypass-launchd suite's 7-day-cap row builds its far-future --until date with a fallback that works under BSD date (no -d), and the suite's first section (a billed request launches only on the operator's go code) passes when the scratch home sits behind a symlink, as a macOS temp dir does.
# not-shown: the rest of the suite (about 40 minutes), a real macOS runner, and the BSD-like shim section.
# mutate: scripts/station-ops/test-bypass-launchd.sh:420
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree=$PWD
suite="$tree/scripts/station-ops/test-bypass-launchd.sh"
[ -f "$suite" ] || fail "run this driver from the repository root"
command -v jq >/dev/null 2>&1 || fail "jq is missing"
work="$(mktemp -d "${TMPDIR:?}/ev-10617.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
work="$(CDPATH='' cd -- "$work" && pwd -P)" || fail "no scratch directory"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/real/himmel_tmp" || fail "no scratch roots"
ln -s "$work/real" "$work/home" || fail "no symlinked home"

end="$(grep -n '^echo "== api_account= carries' "$suite" | head -n 1 | cut -d: -f1)"
[ -n "$end" ] || fail "the first section's end marker is gone from the suite"
# shellcheck disable=SC2016
{ head -n $((end - 1)) "$suite" | sed 's|^REPO_ROOT=.*|REPO_ROOT="${EV_TREE:?}"|'; echo 'stop; echo "SLICE passed=$PASS failed=$FAIL"'; } >"$work/slice.sh"

echo "1. the suite's first section, with HOME behind a symlink"
out="$(cd "$tree" && EV_TREE="$tree" HOME="$work/home" bash "$work/slice.sh" 2>&1)"
echo "$out" | grep -E '^  (PASS|FAIL)  |^SLICE ' | sed 's/^  //'
passed="$(printf '%s\n' "$out" | sed -n 's/^SLICE passed=\([0-9]*\) failed=\([0-9]*\)$/\1 \2/p')"
[ -n "$passed" ] || { printf '%s\n' "${out//"$work"/<work>}"; fail "the section did not finish"; }
[ "${passed#* }" = 0 ] || { printf '%s\n' "$out" | grep -o 'REFUSED malformed: [a-z, -]*' | sort -u; fail "rows failed behind the symlinked home"; }
[ "${passed% *}" -ge 4 ] || fail "too few rows ran"

echo "2. the 7-day-cap row's far --until date, under a date that rejects -d like BSD date"
real_date="$(command -v date)"
mkdir -p "$work/bsd" || fail "no shim directory"
# shellcheck disable=SC2016
printf '#!/bin/sh\nu=; v=; out=\nwhile [ $# -gt 0 ]; do case $1 in -d) echo "date: illegal option -- d" >&2; exit 1 ;; -u) u=-u ;; -v*) v=${1#-v} ;; +*) out=$1 ;; esac; shift; done\n[ -n "$v" ] || exec %s $u ${out:+"$out"}\nn=${v#+}; n=${n%%[dD]}\n%s -u -v+0d +%%s >/dev/null 2>&1 && exec %s $u -v"+${n}d" ${out:+"$out"}\nexec %s $u -d "$n days" ${out:+"$out"}\n' "$real_date" "$real_date" "$real_date" "$real_date" >"$work/bsd/date"
chmod +x "$work/bsd/date"
line="$(sed -n '420p' "$suite")"
# shellcheck disable=SC2016
expr="$(printf '%s\n' "$line" | sed -n 's/.*--until "\(\$(date [^)]*)\)".*/\1/p')"
[ -n "$expr" ] || fail "the far --until date expression is gone from the suite's line 420"
[ "$(PATH="$work/bsd:$PATH" bash -c 'command -v date')" = "$work/bsd/date" ] || fail "the date shim is not the date the suite row resolves"
far="$(PATH="$work/bsd:$PATH" bash -c "printf '%s' \"$expr\"" 2>"$work/far.err")"
[[ $far =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { cat "$work/far.err"; fail "the far --until date did not build under a date without -d (got '$far')"; }
echo "far date built: ok"
echo "EVIDENCE-CLAIM holds"
