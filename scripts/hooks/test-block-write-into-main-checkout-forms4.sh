#!/usr/bin/env bash
# Tests: scripts/hooks/block-write-into-main-checkout.sh
# shellcheck disable=SC2154  # pass/fail are defined by the sourced lib
# shellcheck source=lib-test-write-fence.sh
. "$(dirname "$0")/lib-test-write-fence.sh" || exit 1
# shellcheck source=fixtures/block-write-into-main-checkout-forms.sh
. "$(dirname "$0")/fixtures/block-write-into-main-checkout-forms.sh" || exit 1

_forms_home
_forms_loops
_forms_tmp
_forms_linear
_forms_nested
_forms_payloads

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
