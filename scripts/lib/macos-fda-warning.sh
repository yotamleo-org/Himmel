#!/usr/bin/env bash
# macos-fda-warning.sh — Full Disk Access arm-time warning for macOS cron
# cadences.
#

macos_fda_protected_path() {
    local target="$1" home="${HOME:-}"
    [ -n "$target" ] && [ -n "$home" ] || return 1
    case "$target" in
        "$home/Documents"|"$home/Documents"/*) return 0 ;;
        "$home/Desktop"|"$home/Desktop"/*) return 0 ;;
        "$home/Downloads"|"$home/Downloads"/*) return 0 ;;
        "$home/Library/Mobile Documents"|"$home/Library/Mobile Documents"/*) return 0 ;;
    esac
    return 1
}

macos_fda_warn_if_needed() {
    [ "${PLATFORM:-}" = "macos" ] || return 0
    local targets=""
    if [ "$#" -gt 0 ]; then
        local target
        for target in "$@"; do
            macos_fda_protected_path "$target" || continue
            targets="$targets  - $target
"
        done
        [ -n "$targets" ] || return 0
    fi
    cat <<EOF

  ⚠ Full Disk Access required:
${targets}  /usr/sbin/cron itself needs Full Disk Access, or every fire of this
  cadence fails with "Operation not permitted" — silently, with nothing at
  arm time or in the scheduler saying so. This is not this cadence's own
  target — it's cron's own TCC grant, checked once per station.
  Grant it: System Settings -> Privacy & Security -> Full Disk Access ->
  add /usr/sbin/cron.
  cron's TCC grant state cannot be probed from here — 'himmel-doctor' checks
  a worker's first-fire log for "Operation not permitted" instead of a live probe.
EOF
}
