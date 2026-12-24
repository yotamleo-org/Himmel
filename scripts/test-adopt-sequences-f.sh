#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # SEQS is read and SEED set by the sourced testlib
# test-adopt-sequences-f.sh — seeded install/uninstall SEQUENCE driver, part 6 of 9; part 1 documents the verbs.
# Usage: bash scripts/test-adopt-sequences-f.sh [--seed N] [--only ID] [--seq "A U ..."] [--keep DIR]
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js settings-template.json
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

SEQS=(
  "declined-restore|xfail-declined-restore|N A T U"
  "reinstall-reuninstall|xfail-reinstall|A U D A W"
)

run_sequences
