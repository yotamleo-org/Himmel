#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # SEQS is read and SEED set by the sourced testlib
# test-adopt-sequences-e.sh — seeded install/uninstall SEQUENCE driver, part 5 of 7; part 1 documents the verbs.
# Usage: bash scripts/test-adopt-sequences-e.sh [--seed N] [--only ID] [--seq "A U ..."] [--keep DIR]
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js settings-template.json
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

SEQS=()
for g in 1 2 3; do
  SEQS+=("generated-seed-${SEED}-${g}||$(gen_seq $(( SEED + g )))")
done

run_sequences
