#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # SEQS is read and SEED set by the sourced testlib
# test-adopt-sequences-b.sh — seeded install/uninstall SEQUENCE driver, part 2 of 9; part 1 documents the verbs.
# Usage: bash scripts/test-adopt-sequences-b.sh [--seed N] [--only ID] [--seq "A U ..."] [--keep DIR]
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js settings-template.json
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

SEQS=(
  "uninstall-on-clean||U A U"
  "strict-residue||A P S W"
)
run_sequences
