#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # SEQS is read and SEED set by the sourced testlib
# test-adopt-sequences-j.sh — seeded install/uninstall SEQUENCE driver, one part; test-adopt-sequences.sh documents the verbs.
# Usage: bash scripts/test-adopt-sequences-j.sh [--seed N] [--only ID] [--seq "A U ..."] [--keep DIR]
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js settings-template.json
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

SEQS=(
  "install-uninstall-user||A U"
  "fail-inject-9-then-uninstall||F9 U"
)

run_sequences
