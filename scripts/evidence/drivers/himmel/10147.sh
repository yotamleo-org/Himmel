#!/usr/bin/env bash
# evidence: The adopt and uninstall sequence tests no longer read the operator's own policy config, so an operator who has the Telegram bridge and the luna cadence switched on still sees the sequences pass.
# not-shown: A CI runner (it has no operator config), the macOS run and the other eight sequences, which the suite's own run covers.
# mutate: scripts/tests/testlib-adopt-sequences.sh:184
# billed-exempt: hermetic Check 25 driver; runs the adopt sequence fixture with a stubbed claude and never calls a model
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

base="$(mktemp -d "$HOME/ev10147.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
cfg="$base/operator-config.json"
printf '{"version":1,"bridge":{"enabled":true},"luna":{"cadence":{"enabled":true}}}\n' > "$cfg" || setup_error config
echo "an operator policy config with the bridge and the luna cadence switched on is in reach of the run"

out="$(HIMMEL_LUNA_CONFIG_PATH="$cfg" TMPDIR="$base" bash scripts/test-adopt-sequences.sh --only install-uninstall-user 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -E '^(ok|FAIL|sequences:)' | cut -c1-160
grep -q '^ok    install-uninstall-user' <<< "$out" || fail "the sequence read the operator config and went red"
[ "$rc" -eq 0 ] || fail "the sequence run exited $rc"

echo "EVIDENCE-CLAIM holds"
