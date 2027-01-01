#!/usr/bin/env bash
# scripts/lib/fleet-reservation-key.sh.

fleet_hash_key() { printf '%s' "$1" | cksum | awk '{print $1}'; }

fleet_reservation_key() {
  case "$1" in
    */*|.*) fleet_hash_key "$1"; return 0 ;;
  esac
  if [ "$(printf '%s' "$1" | LC_ALL=C wc -c | tr -d ' ')" -gt 255 ]; then
    fleet_hash_key "$1"
  else
    printf '%s' "$1"
  fi
}
