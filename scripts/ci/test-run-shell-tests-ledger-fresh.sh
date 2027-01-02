#!/usr/bin/env bash
# selector: tree-scan
# scripts/ci/test-run-shell-tests-ledger-fresh.sh -- Case 22-fresh, the shards of the 300 longest suites of the committed ledger are balanced.
#
# Split from scripts/ci/test-run-shell-tests.sh so no CI shard is bounded by one
# runner self-test file: the sharder parallelises across FILES. Siblings: test-run-shell-tests.sh (Cases 1-25) and test-run-shell-tests-retry.sh (Cases 26-34).
# Shared fixtures (grepq, pass/fail, the sandboxed lock) are in run-shell-tests-fixture.sh.
#
# Usage: bash scripts/ci/test-run-shell-tests-ledger-fresh.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"

run_lines() { grep -F '[RUN ] ' <<< "$1" | sed 's/^\[RUN \] //'; }

echo "== Case 22-fresh: the 300 longest suites of the committed ledger give balanced shards =="
sb22w=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22w.XXXXXX") || { fail "22w: mktemp failed"; sb22w=""; }
if [ -n "$sb22w" ]; then
fix22w="$sb22w/measured.tsv"
awk -F'\t' '!/^[[:space:]]*(#|$)/' "$RST_FIXTURE_DIR/suite-durations.tsv" > "$sb22w/rows.tsv"
{ awk -F'\t' '$1 == "scripts/handover/chief-kit/test-worker-doc-lock.sh"' "$sb22w/rows.tsv"
  LC_ALL=C sort -t "$(printf '\t')" -k2,2nr -k1,1 "$sb22w/rows.tsv" | awk 'NR <= 300'; } | LC_ALL=C sort -u > "$fix22w"
[ "$(grep -c . "$fix22w")" -ge 300 ] || fail "22w: the durations table gave fewer than 300 rows"
while IFS=$'\t' read -r _p _s; do
  mkdir -p "$sb22w/stubs/$(dirname "$_p")"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$sb22w/stubs/$_p"
  chmod +x "$sb22w/stubs/$_p"
done < "$fix22w"
awk -F'\t' -v r="$sb22w/stubs/" '/^[[:space:]]*#/ { next } { print r $1 "\t" $2 }' \
  "$RST_FIXTURE_DIR/suite-durations.tsv" > "$sb22w/ledger.tsv"
fakebin22w=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22w-fakebin.XXXXXX") || { fail "22w: fakebin mktemp failed"; fakebin22w=""; }
if [ -n "$fakebin22w" ]; then
printf '#!/usr/bin/env bash\necho Darwin\n' > "$fakebin22w/uname"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fakebin22w/sandbox-exec"
chmod +x "$fakebin22w/uname" "$fakebin22w/sandbox-exec"
fi
nfix22w=$(grep -c . "$fix22w")
skip22w=$(awk '/^SKIP_LIST="$/{f=1; next} f && /^"$/{exit} f && /^scripts\//{print $1}' "$RUNNER")
nonlinux22w=$(awk '/^SKIP_LIST_NON_LINUX="$/{f=1; next} f && /^"$/{exit} f && /^scripts\//{print $1}' "$RUNNER")
deny22w=$(awk '!/^[[:space:]]*(#|$)/ { print $1 }' "$RST_FIXTURE_DIR/parallel-deny.txt")
for os22w in "" Darwin Darwin+notool Linux+notool; do
case "$os22w" in *+notool) [ "$(uname -s)" = "Linux" ] || continue ;; esac
tot22w=0; max22w=0; slow22w=0; n22w=0; rc22w=0; capl22w=""
_pass22w="${os22w:-$(uname -s)}"
_uname22w="${_pass22w%%+*}"
_req22w=""
[ "${os22w%+notool}" = "$os22w" ] || _req22w="scripts/handover/chief-kit/test-worker-doc-lock.sh  no-such-tool-22w  # a required tool the host lacks"
_skips22w="$skip22w"
[ "$_uname22w" = "Linux" ] || _skips22w="$skip22w
$nonlinux22w"
nskip22w=$(S22W="$_skips22w" awk -F'\t' 'BEGIN{n=split(ENVIRON["S22W"],a,"\n"); for(i=1;i<=n;i++) k[a[i]]=1} ($1 in k){c++} END{print c+0}' "$fix22w")
nexp22w=$((nfix22w - nskip22w))
_path22w="$PATH"; [ "${os22w%%+*}" != "Darwin" ] || _path22w="$fakebin22w:$PATH"
for _i in 1 2 3 4 5 6 7 8; do
  _out=$(HIMMEL_RUNTIME_PREFLIGHT=0 PATH="$_path22w" SUITE_DURATIONS="$sb22w/ledger.tsv" SUITE_REQUIRE_TOOL="$_req22w" bash "$RUNNER" --list --shard "$_i/8" "$sb22w/stubs" 2>&1) || rc22w=$((rc22w + 1))
  capl22w="$capl22w$_out
"
  _t=0
  while IFS= read -r _p; do
    [ -n "$_p" ] || continue
    _s=$(awk -F'\t' -v k="${_p#"$sb22w"/stubs/}" '$1 == k { print $2 + 0; exit }' "$fix22w")
    [ -n "$_s" ] && n22w=$((n22w + 1))
    while IFS= read -r _g; do
      # shellcheck disable=SC2254  # the list entries are patterns
      case "/${_p#"$sb22w"/stubs/}" in $_g) _s=$(( ${_s:-0} * 4 )); break ;; esac
    done <<< "$deny22w"
    _t=$(( _t + ${_s:-0} ))
    [ "${_s:-0}" -gt "$max22w" ] && max22w=${_s:-0}
  done <<< "$(run_lines "$_out")"
  tot22w=$((tot22w + _t))
  [ "$_t" -gt "$slow22w" ] && slow22w=$_t
done
ncap22w=0
while IFS= read -r _l; do
  _l="${_l#"[SKIP] $sb22w/stubs/"}"
  _p="${_l%% — capability: *}"
  _tool="${_l#* — capability: }"; _tool="${_tool%% not on PATH*}"
  awk -F'\t' -v k="$_p" '$1 == k { f = 1 } END { exit !f }' "$fix22w" || continue
  grep -qxF "$_p" <<< "$_skips22w" && continue
  # shellcheck disable=SC2030
  ( PATH="$_path22w"; command -v "$_tool" >/dev/null 2>&1 ) && continue
  ncap22w=$((ncap22w + 1))
done <<< "$(grep -F "[SKIP] $sb22w/stubs/" <<< "$capl22w" | grep -F ' — capability: ' | sort -u)"
[ "$_uname22w" = "Linux" ] || nexp22w=$((nexp22w - ncap22w))
floor22w=$(( tot22w / 8 )); [ "$max22w" -gt "$floor22w" ] && floor22w=$max22w
bound22w=$(( floor22w * 105 / 100 ))
want22w=$nexp22w; [ "$os22w" != "Linux+notool" ] || want22w=$((nexp22w - 1))
if [ "$rc22w" -eq 0 ] && [ "$n22w" -eq "$want22w" ] && [ "$slow22w" -le "$bound22w" ] \
   && { [ "${os22w%+notool}" = "$os22w" ] || [ "$ncap22w" -eq 1 ]; }; then
  pass "22w (uname=$_pass22w): slowest shard ${slow22w}s is within 5% of the ${floor22w}s floor ($n22w suites, $nskip22w skip-listed, $ncap22w tool-absent)"
else
  fail "22w (uname=$_pass22w): slowest shard ${slow22w}s vs bound ${bound22w}s (floor ${floor22w}s), $n22w of $nexp22w expected suites placed ($nskip22w skip-listed, $ncap22w tool-absent), $rc22w failed shard listings"
fi
done
rm -rf "$sb22w" "$fakebin22w"
fi


rst_tally
