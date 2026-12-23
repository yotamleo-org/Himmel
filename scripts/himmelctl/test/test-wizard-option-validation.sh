#!/usr/bin/env bash
# test-wizard-option-validation.sh: hermetic tests for bin.js's per-subcommand option validation.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

noopCache="$work/noop-cache"; mkdir -p "$noopCache"
noopHome="$work/noop-home"; mkdir -p "$noopHome"
noopCacheW="$(winpath "$noopCache")"

set +e
outA=$(HIMMELCTL_CACHE_DIR="$noopCacheW" HIMMEL_LUNA_CONFIG_PATH="$noopCacheW-luna-config.json" HOME="$noopHome" USERPROFILE="$(winpath "$noopHome")" "$node_bin" "$wizard" status --profile core </dev/null 2>&1); rcA=$?
set -e
[ "$rcA" -eq 2 ] || fail "case a: 'status --profile core' should exit 2 (got rc=$rcA): $outA"
grepq "$outA" -F -- "--profile is not valid with 'status'" \
  || fail "case a: expected a message naming --profile + 'status' (got: $outA)"
echo "ok: case a — 'status --profile' is rejected with exit 2"

set +e
outB=$(HIMMELCTL_CACHE_DIR="$noopCacheW" HIMMEL_LUNA_CONFIG_PATH="$noopCacheW-luna-config.json" HOME="$noopHome" USERPROFILE="$(winpath "$noopHome")" "$node_bin" "$wizard" status --yes </dev/null 2>&1); rcB=$?
set -e
[ "$rcB" -eq 2 ] || fail "case b: 'status --yes' should exit 2 (got rc=$rcB): $outB"
grepq "$outB" -F -- "--yes is not valid with 'status'" \
  || fail "case b: expected a message naming --yes + 'status' (got: $outB)"
echo "ok: case b — 'status --yes' is rejected with exit 2"

set +e
outC=$(HIMMELCTL_CACHE_DIR="$noopCacheW" HIMMEL_LUNA_CONFIG_PATH="$noopCacheW-luna-config.json" HOME="$noopHome" USERPROFILE="$(winpath "$noopHome")" "$node_bin" "$wizard" ensure --json </dev/null 2>&1); rcC=$?
set -e
[ "$rcC" -eq 2 ] || fail "case c: 'ensure --json' should exit 2 (got rc=$rcC): $outC"
grepq "$outC" -F -- "--json is not valid with 'ensure'" \
  || fail "case c: expected a message naming --json + 'ensure' (got: $outC)"
echo "ok: case c — 'ensure --json' is rejected with exit 2"

set +e
outD=$(HIMMELCTL_CACHE_DIR="$noopCacheW" HIMMEL_LUNA_CONFIG_PATH="$noopCacheW-luna-config.json" HOME="$noopHome" USERPROFILE="$(winpath "$noopHome")" "$node_bin" "$wizard" install --items a,b </dev/null 2>&1); rcD=$?
set -e
[ "$rcD" -eq 2 ] || fail "case d: 'install --items a,b' should exit 2 (got rc=$rcD): $outD"
grepq "$outD" -F -- "--items is not valid with 'install'" \
  || fail "case d: expected a message naming --items + 'install' (got: $outD)"
echo "ok: case d — 'install --items' is rejected with exit 2"

set +e
outE=$(HIMMELCTL_CACHE_DIR="$noopCacheW" HIMMEL_LUNA_CONFIG_PATH="$noopCacheW-luna-config.json" HOME="$noopHome" USERPROFILE="$(winpath "$noopHome")" "$node_bin" "$wizard" uninstall --profile core </dev/null 2>&1); rcE=$?
set -e
[ "$rcE" -eq 2 ] || fail "case e: 'uninstall --profile core' should exit 2 (got rc=$rcE): $outE"
grepq "$outE" -F -- "--profile is not valid with 'uninstall'" \
  || fail "case e: expected a message naming --profile + 'uninstall' (got: $outE)"
echo "ok: case e — 'uninstall --profile' is rejected with exit 2"

set +e
outF=$(HIMMELCTL_CACHE_DIR="$noopCacheW" HIMMEL_LUNA_CONFIG_PATH="$noopCacheW-luna-config.json" HOME="$noopHome" USERPROFILE="$(winpath "$noopHome")" "$node_bin" "$wizard" uninstall --items a </dev/null 2>&1); rcF=$?
set -e
[ "$rcF" -eq 2 ] || fail "case f: 'uninstall --items a' should exit 2 (got rc=$rcF): $outF"
grepq "$outF" -F -- "--items is not valid with 'uninstall'" \
  || fail "case f: expected a message naming --items + 'uninstall' (got: $outF)"
echo "ok: case f — 'uninstall --items' is rejected with exit 2"

set +e
outK=$(HIMMELCTL_CACHE_DIR="$noopCacheW" HIMMEL_LUNA_CONFIG_PATH="$noopCacheW-luna-config.json" HOME="$noopHome" USERPROFILE="$(winpath "$noopHome")" "$node_bin" "$wizard" status --contribute </dev/null 2>&1); rcK=$?
set -e
[ "$rcK" -eq 2 ] || fail "case k: 'status --contribute' should exit 2 (got rc=$rcK): $outK"
grepq "$outK" -F -- "--contribute is not valid with 'status'" \
  || fail "case k: expected a message naming --contribute + 'status' (got: $outK)"
echo "ok: case k — 'status --contribute' is rejected with exit 2"

cacheG="$work/cache-g"; mkdir -p "$cacheG"
homeG="$work/home-g"; mkdir -p "$homeG"
set +e
outG1=$(HIMMELCTL_CACHE_DIR="$(winpath "$cacheG")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheG")-luna-config.json" HOME="$homeG" USERPROFILE="$(winpath "$homeG")" \
  "$node_bin" "$wizard" status --items x --json </dev/null 2>&1); rcG1=$?
set -e
[ "$rcG1" -eq 2 ] || fail "case g: 'status --items x --json' should reach cmdStatus and exit 2 for no profile (got rc=$rcG1): $outG1"
grepq "$outG1" -F 'no himmelctl install profile found' \
  || fail "case g: 'status --items x --json' should pass option validation (got: $outG1)"
if grepq "$outG1" -F 'is not valid with'; then
  fail "case g: 'status --items x --json' incorrectly hit the option-validation error (got: $outG1)"
fi

set +e
outG2=$(HIMMELCTL_CACHE_DIR="$(winpath "$cacheG")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheG")-luna-config.json" HOME="$homeG" USERPROFILE="$(winpath "$homeG")" \
  "$node_bin" "$wizard" ensure --items x --profile core --yes --dry-run </dev/null 2>&1); rcG2=$?
set -e
[ "$rcG2" -eq 2 ] || fail "case g: the full valid ensure combo should reach cmdEnsure and exit 2 for no profile (got rc=$rcG2): $outG2"
grepq "$outG2" -F 'no himmelctl install profile found' \
  || fail "case g: the full valid ensure combo should pass option validation (got: $outG2)"
if grepq "$outG2" -F 'is not valid with'; then
  fail "case g: the full valid ensure combo incorrectly hit the option-validation error (got: $outG2)"
fi
echo "ok: case g — 'status --items --json' and every ensure flag together both pass validation and reach their handler"

set +e
outH=$(HIMMELCTL_CACHE_DIR="$noopCacheW" HIMMEL_LUNA_CONFIG_PATH="$noopCacheW-luna-config.json" HOME="$noopHome" USERPROFILE="$(winpath "$noopHome")" "$node_bin" "$wizard" status --bogus-flag </dev/null 2>&1); rcH=$?
set -e
[ "$rcH" -eq 2 ] || fail "case h: an unrecognized flag should exit 2 (got rc=$rcH): $outH"
grepq "$outH" -F 'unknown argument: --bogus-flag' \
  || fail "case h: expected the 'unknown argument' line (got: $outH)"
grepq "$outH" -F "Run 'himmelctl --help' for usage." \
  || fail "case h: expected the usage-pointer line too — BOTH must flush, not just the first (got: $outH)"
echo "ok: case h — an unrecognized flag exits 2 with BOTH diagnostic lines flushed (no truncation under piped output)"

cacheI="$work/cache-i"; mkdir -p "$cacheI"
homeI="$work/home-i"; mkdir -p "$homeI"
set +e
outI=$(HIMMELCTL_CACHE_DIR="$(winpath "$cacheI")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheI")-luna-config.json" HOME="$homeI" USERPROFILE="$(winpath "$homeI")" \
  "$node_bin" "$wizard" --items x --json status </dev/null 2>&1); rcI=$?
set -e
[ "$rcI" -eq 2 ] || fail "case i: '--items x --json status' should reach cmdStatus and exit 2 for no profile (got rc=$rcI): $outI"
grepq "$outI" -F 'no himmelctl install profile found' \
  || fail "case i: '--items x --json status' should pass option validation (got: $outI)"
if grepq "$outI" -F 'is not valid with'; then
  fail "case i: '--items x --json status' incorrectly hit the option-validation error (got: $outI)"
fi
echo "ok: case i — valid flags placed BEFORE the subcommand ('--items x --json status') pass validation and reach cmdStatus"

set +e
outJ=$(HIMMELCTL_CACHE_DIR="$noopCacheW" HIMMEL_LUNA_CONFIG_PATH="$noopCacheW-luna-config.json" HOME="$noopHome" USERPROFILE="$(winpath "$noopHome")" "$node_bin" "$wizard" --profile core status </dev/null 2>&1); rcJ=$?
set -e
[ "$rcJ" -eq 2 ] || fail "case j: '--profile core status' should exit 2 (got rc=$rcJ): $outJ"
grepq "$outJ" -F -- "--profile is not valid with 'status'" \
  || fail "case j: expected the same rejection message as the post-subcommand form (got: $outJ)"
echo "ok: case j — an invalid flag placed BEFORE the subcommand ('--profile core status') is rejected exactly like its post-subcommand form"

set +e
outL=$(HIMMELCTL_CACHE_DIR="$noopCacheW" HIMMEL_LUNA_CONFIG_PATH="$noopCacheW-luna-config.json" HOME="$noopHome" USERPROFILE="$(winpath "$noopHome")" "$node_bin" "$wizard" install --advanced </dev/null 2>&1); rcL=$?
set -e
[ "$rcL" -eq 2 ] || fail "case l: 'install --advanced' should exit 2 (got rc=$rcL): $outL"
grepq "$outL" -F 'unknown argument: --advanced' \
  || fail "case l: expected the 'unknown argument' line for the now-deleted --advanced flag (got: $outL)"
echo "ok: case l — 'install --advanced' is rejected as an unknown argument (the flag was deleted, not just left inert)"

echo "PASS"
