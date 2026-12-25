#!/usr/bin/env bash
# shellcheck disable=SC2154  # SEED and the run state are set by the sourced testlib
# test-adopt-sequences-b.sh — seeded install/uninstall SEQUENCE driver, part 2 of 2; part 1 documents the verbs.
# Usage: bash scripts/test-adopt-sequences-b.sh [--seed N] [--only ID] [--seq "A U ..."] [--keep DIR]
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js settings-template.json
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

SEQS=(
  "uninstall-on-clean||U A U"
  "declined-restore|xfail-declined-restore|N A T U"
  "strict-residue||A P S W"
  "reinstall-reuninstall|xfail-reinstall|A U D A W"
  "floor-old-user||RA2.1.294 A"
  "floor-old-project||G RP2.1.294 P C"
  "floor-unreadable-user||RA A"
  "floor-unreadable-project||G RP P C"
  "floor-exact-user||M A"
  "floor-exact-project||G M P C"
  "floor-no-claude-user||ZA"
  "floor-no-claude-project||ZP"
)
for g in 1 2 3; do
  SEQS+=("generated-seed-${SEED}-${g}||$(gen_seq $(( SEED + g )))")
done

run_sequences
