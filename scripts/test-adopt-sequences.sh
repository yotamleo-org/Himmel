#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # SEQS is read and SEED set by the sourced testlib
# The per-step suites (test-adopt.sh, test-uninstall*.sh) prove
# each step alone; install-sequence bugs only show when steps are chained.
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js settings-template.json
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

SEQS=(
  "reinstall-reuninstall-user||A U A U"
  "purge-state||A X"
  "fail-inject-3-then-uninstall||F3 S W"
  "control-broken-restore||A B U"
)

run_sequences
