#!/usr/bin/env bash
# test-requirements-resolve.sh fails closed when HIMMEL_REQUIRE_UV=1 (set by the CI
# shards): a missing uv or an unreachable index is a FAIL, not a SKIP. Without the
# flag both stay a SKIP. One index miss is retried. Hermetic: uv, curl and sleep
# are stubs on a PATH that holds only the tools the suite calls.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
suite="$here/test-requirements-resolve.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/requirements-resolve-ci.XXXXXX")" || exit 1; trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0
ok() { echo "  PASS  $1"; pass=$((pass + 1)); }
no() { echo "  FAIL  $1"; fail=$((fail + 1)); }

bash_bin="$(command -v bash)"
mkbin() {
  local bin="$tmp/$1"; mkdir -p "$bin"
  for t in bash dirname mktemp rm sed grep cat diff; do ln -s "$(command -v "$t")" "$bin/$t"; done
  cat > "$bin/curl" <<'EOF'
#!/usr/bin/env bash
n=$(( $(cat "$CURL_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$CURL_COUNT" # read-sink-ok: hermetic test stub, counter file the test itself set under its mktemp dir
[ "$n" -gt "${CURL_FAILS:-0}" ] || exit 7
EOF
  printf '#!/usr/bin/env bash\nexit 0\n' > "$bin/sleep"
  chmod 755 "$bin/curl" "$bin/sleep"
  ln -s "$(command -v env)" "$bin/env"
}
mkbin nouv
mkbin withuv
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/withuv/uv"; chmod 755 "$tmp/withuv/uv"

run() {
  rm -f "$tmp/curl-calls"
  out=$(env -i PATH="$tmp/$1" HOME="$tmp" TMPDIR="$tmp" HIMMEL_REQUIRE_UV="$2" CURL_FAILS="$3" CURL_COUNT="$tmp/curl-calls" \
    "$bash_bin" "$suite" 2>&1); rc=$?
}

# Law: a check that can run runs; one that cannot fails when it is required and skips
# when it is not. The stub uv writes no lock, so a check that runs ends with results and rc 1.
for uv in nouv withuv; do
  for required in 1 ""; do
    for misses in 0 1 2 99; do
      run "$uv" "$required" "$misses"
      calls="$(cat "$tmp/curl-calls" 2>/dev/null || echo 0)"
      reason="package index"
      if [ "$uv" = nouv ]; then reason="uv"; want="blocked, 0 index calls"
      elif [ "$misses" = 0 ]; then want="ran, 1 index calls"
      elif [ "$misses" = 1 ]; then want="ran, 2 index calls"
      else want="blocked, 2 index calls"; fi
      if [ -n "$required" ]; then want="${want/blocked/failed}"; else want="${want/blocked/skipped}"; fi
      if [ "$rc" = 1 ] && grep -q '^Results: ' <<< "$out" && ! grep -q 'SKIP\|HIMMEL_REQUIRE_UV' <<< "$out"; then got="ran"
      elif [ "$rc" = 1 ] && grep -q "^  FAIL  $reason" <<< "$out" && ! grep -q 'SKIP' <<< "$out"; then got="failed"
      elif [ "$rc" = 0 ] && grep -q "^SKIP: $reason" <<< "$out"; then got="skipped"
      else got="unknown (rc=$rc: $out)"; fi
      got="$got, $calls index calls"
      label="$uv, required=${required:-no}, $misses index misses: $want"
      if [ "$got" = "$want" ]; then ok "$label"; else no "$label (got $got)"; fi
    done
  done
done

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
