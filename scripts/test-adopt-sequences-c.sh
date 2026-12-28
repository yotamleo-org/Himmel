#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # SEQS is read and the run state set by the sourced testlib
# test-adopt-sequences-c.sh — seeded install/uninstall SEQUENCE driver, the version-floor and held-commit rows; run_seq in tests/testlib-adopt-sequences.sh reads the verbs.
# Usage: bash scripts/test-adopt-sequences-c.sh [--seed N] [--only ID] [--seq "A U ..."] [--keep DIR]
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js settings-template.json
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

SEQS=(
  "floor-old-user||RA2.1.294 A"
  "floor-old-project||G RP2.1.294 P C"
  "floor-unreadable-user||RA A"
  "floor-unreadable-project||G RP P C"
  "floor-exact-user||M A"
  "floor-exact-project||G M P C"
  "floor-no-claude-user||ZA"
  "floor-no-claude-project||ZP"
  "repeat-after-held-commit||G E P H.gitignore K P C"
  "repeat-after-stop-edit-before||G E PF P H.gitignore"
  "repeat-after-stopped-project||G PF P C SAVE E P H.gitignore UNDO P C LEGACY P C EXEC P H.gitignore"
)

run_sequences
