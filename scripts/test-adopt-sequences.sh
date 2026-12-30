#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # SEQS is read and SEED set by the sourced testlib
# Chains adopt and uninstall steps in a fixture home and checks the result after every step.
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js settings-template.json
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

SEQS=(
  "reinstall-reuninstall-user||A U A U"
  "purge-state||A X"
  "fail-inject-3-then-uninstall||F3 S W"
  "control-broken-restore||A B U"
  "repeat-after-stop-edit-between||G PF E P H.gitignore"
  "repeat-edit-during-stop-and-copy||G PE P H.gitignore COPY P H.gitignore"
)

run_sequences
