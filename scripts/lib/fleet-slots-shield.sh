#!/usr/bin/env bash
# scripts/lib/fleet-slots-shield.sh. Sourced by the arm-resume
# test suites (scripts/handover/test-arm-resume*.sh, test-worker-lifecycle.sh).
#

fleet_slots_resolve() {
  printf '%s' "${HIMMEL_FLEET_SLOTS:-${XDG_RUNTIME_DIR:-/tmp}/himmel-fleet-$(id -u)}"
}

fleet_slots_assert_isolated() {
  local tmp="${1:?fleet_slots_assert_isolated: suite TMP required}" resolved
  resolved="$(fleet_slots_resolve)"
  case "$resolved" in
    "$tmp"/?*) return 0 ;;
  esac
  echo "FAIL fleet-slots isolation: bank-preflight would reserve in '$resolved', outside the suite TMP '$tmp' — a test run must never take a real FLEET_CAP slot" >&2
  return 1
}

fleet_slots_shield() {
  local tmp="${1:?fleet_slots_shield: suite TMP required}"
  export HIMMEL_FLEET_SLOTS="$tmp/fleet-slots"
  fleet_slots_assert_isolated "$tmp"
}
