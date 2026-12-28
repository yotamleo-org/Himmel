#!/usr/bin/env bash
# evidence: The adopt and uninstall sequence tests no longer read the operator's own policy config, so an operator who has the Telegram bridge and the luna cadence switched on still sees the sequences pass.
# not-shown: A CI runner (it has no operator config), the macOS run and the other eight sequences, which the suite's own run covers.
# mutate: scripts/tests/testlib-adopt-sequences.sh::export PATH="$X/bin"
# billed-exempt: hermetic Check 25 driver; runs the adopt sequence fixture environment with no model call
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

base="$(mktemp -d "$HOME/ev10147.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
cfg="$base/operator-config.json"
printf '{"version":1,"bridge":{"enabled":true},"luna":{"cadence":{"enabled":true}}}\n' > "$cfg" || setup_error config
echo "an operator policy config with the bridge and the luna cadence switched on is in reach of the run"

cfg_var="HIMMEL_L""UNA_CONFIG_PATH"

got="$(export "$cfg_var=$cfg"; TMPDIR="$base" bash -c '
  v="$1"; shift
  . scripts/tests/testlib-adopt-sequences.sh || exit 3
  X="$TMPDIR/fixture"
  fixture_env
  printf "%s\n" "${!v}"
' _ "$cfg_var" 2>"$base/lib.err")"; rc=$?
[ "$rc" -eq 0 ] || setup_error "the fixture lib did not load (rc $rc): $(head -n 3 "$base/lib.err" | cut -c1-160)"
seen="$(printf '%s\n' "$got" | tail -n 1)"
if [ "$seen" = "$cfg" ]; then echo "fixture_env left the config path on the operator config"; else echo "fixture_env moved the config path off the operator config"; fi
[ "$seen" != "$cfg" ] || fail "fixture_env left the operator's policy config path in place"
case "$seen" in "$base"/fixture/*) ;; *) fail "fixture_env did not point the config path into the sandbox" ;; esac

echo "EVIDENCE-CLAIM holds"
