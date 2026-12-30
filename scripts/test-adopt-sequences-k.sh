#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # SEQS is read and SEED set by the sourced testlib
# test-adopt-sequences-k.sh — seeded install/uninstall SEQUENCE driver, one part; test-adopt-sequences.sh documents the verbs.
# Usage: bash scripts/test-adopt-sequences-k.sh [--seed N] [--only ID] [--seq "A U ..."] [--keep DIR]
# selector: names adopt.sh uninstall.sh himmel-doctor.sh bin.js settings-template.json
set -u
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"

SEQS=(
  "uninstall-on-clean||U A U"
  "declined-restore|xfail-declined-restore|N A T U"
)

run_sequences
