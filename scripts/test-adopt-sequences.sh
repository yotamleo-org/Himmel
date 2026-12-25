#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # SEQS is read and SEED set by the sourced testlib
# Chains adopt and uninstall steps in a fixture home and checks the result after every step.
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js settings-template.json
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

SEQS=(
  "install-uninstall-user||A U"
  "install-uninstall-project||P U"
  "reinstall-reuninstall-user||A U A U"
  "both-scopes-one-uninstall||A P U"
  "project-then-user||P A U U"
  "purge-state||A X"
  "fail-inject-3-then-uninstall||F3 S W"
  "fail-inject-9-then-uninstall||F9 U"
  "control-broken-restore||A B U"
  "repeat-after-stopped-project||G PF P C"
  "repeat-after-stop-edit-between||G PF E P H.gitignore"
  "repeat-after-stop-edit-before||G E PF P H.gitignore"
)

run_sequences
