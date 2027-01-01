#!/usr/bin/env bash
# scripts/observability/test-exit-codes.sh - lint for the exit-code registry.
# A script marked "table": true documents its rcs as '#   <n> - <meaning>' header rows; the lint fails when such
# shellcheck disable=SC2016
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
REG="$HERE/exit-codes.json"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/exit-codes-test.XXXXXX")" || { echo "test-exit-codes: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

lint() {
  local reg="$1" script rc miss=0
  while IFS= read -r script; do
    [ -f "$REPO/$script" ] || { echo "$script missing"; miss=1; continue; }
    while IFS= read -r rc; do
      [ -n "$rc" ] || continue
      jq -e --arg s "$script" --arg r "$rc" '.scripts[$s].codes | has($r)' "$reg" >/dev/null || { echo "$script $rc"; miss=1; }
    done < <(sed -nE 's/^#[[:space:]]+([0-9]{1,3})[[:space:]]+(-|—|–)+[[:space:]].*/\1/p' "$REPO/$script" | sort -un)
  done < <(jq -r '.scripts | to_entries[] | select(.value.table == true) | .key' "$reg")
  return $miss
}

echo "registry shape"
check "valid JSON, version 1" 'jq -e ".version == 1 and (.scripts | length) > 0" "$REG" >/dev/null'
check "every class is result, retry, refusal or error, every rc a number with a meaning" \
  'jq -e "[.scripts[].codes | to_entries[] | select((.key | test(\"^[0-9]{1,3}\$\") | not) or (.value.class | IN(\"result\",\"retry\",\"refusal\",\"error\") | not) or ((.value.meaning // \"\") == \"\"))] | length == 0" "$REG" >/dev/null'
check "every seeded script exists" '[ -z "$(jq -r ".scripts | keys[]" "$REG" | while read -r s; do [ -f "$REPO/$s" ] || echo "$s"; done)" ]'
check "basenames are unique (the digest looks scripts up by basename)" \
  '[ "$(jq -r ".scripts | keys[] | split(\"/\") | last" "$REG" | sort | uniq -d | wc -l)" -eq 0 ]'

echo "quiet-run classification"
QR=scripts/quiet-run.sh
# shellcheck disable=SC2034  # read inside the eval'd check strings
MARK='ERR quiet-run-usage:'
check "75 is retry" 'jq -e --arg s "$QR" ".scripts[\$s].codes[\"75\"].class == \"retry\"" "$REG" >/dev/null'
check "rc 2 is not classed by number, so a suite exiting 2 is never read as a usage refusal" \
  'jq -e --arg s "$QR" ".scripts[\$s].codes | has(\"2\") | not" "$REG" >/dev/null'
check "the usage refusal is classed by its marker line" \
  'jq -e --arg s "$QR" --arg m "$MARK" ".scripts[\$s].markers[\$m] | .rc == 2 and .class == \"refusal\" and (.meaning | length) > 0" "$REG" >/dev/null'

FX="$TMP/fx"
mkdir -p "$FX/lib" "$FX/ci"
git -C "$FX" init -q
cp "$REPO/$QR" "$FX/"
cp "$REPO"/scripts/lib/{chokepoint-seam-guard.sh,himmel-tmp.sh,suite-semaphore.sh,proc-tree.sh} "$FX/lib/"
cp "$REPO/scripts/ci/suite-ledger.sh" "$FX/ci/"
printf '#!/usr/bin/env bash\nexit 2\n' >"$FX/test-red2.sh"
qr() { (cd "$FX" && env -u HIMMEL_SUITE_SLOT_HELD HIMMEL_SUITE_SEMAPHORE_DIR="$TMP/sem" HIMMEL_SUITE_LEDGER="$TMP/ledger" bash quiet-run.sh suite -- bash "$1" 2>&1); }
out=$(qr foo.test.ts); rc=$?
check "a usage mistake exits the marker's rc and prints the marker" \
  '[ "$rc" = 2 ] && case "$out" in "$MARK"*) true ;; *) false ;; esac'
out=$(qr test-red2.sh); rc=$?
check "a real suite exiting 2 keeps rc 2 and prints no marker ($out)" \
  '[ "$rc" = 2 ] && case "$out" in *"$MARK"*) false ;; *"exit=2"*) true ;; *) false ;; esac'

echo "lint"
out=$(lint "$REG"); rc=$?
check "the shipped registry documents every table rc ($out)" '[ "$rc" = 0 ]'
jq 'del(.scripts["scripts/check-ci.sh"].codes["6"])' "$REG" >"$TMP/missing.json"
out=$(lint "$TMP/missing.json"); rc=$?
check "RED control: a row removed from the registry fails the lint and names it" '[ "$rc" = 1 ] && [ "$out" = "scripts/check-ci.sh 6" ]'
out=$(export LC_ALL=C; lint "$TMP/missing.json"); rc=$?
check "the same RED control holds under LC_ALL=C (the dash separators are locale-independent)" '[ "$rc" = 1 ] && [ "$out" = "scripts/check-ci.sh 6" ]'

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
