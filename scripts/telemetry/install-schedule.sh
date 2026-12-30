#!/usr/bin/env bash
# standalone-cli: chief — generate opt-in systemd timer/service and macOS launchd plist for telemetry backup/ingest
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail

die() { printf '%s\n' "$*" >&2; exit 1; }
platform="$(uname -s | tr '[:upper:]' '[:lower:]')" || exit 1
node="$(command -v node || true)"
dest=""
print=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --platform) [ "$#" -ge 2 ] || die "missing platform"; platform="$2"; shift 2 ;;
        --node) [ "$#" -ge 2 ] || die "missing node path"; node="$2"; shift 2 ;;
        --dest-dir) [ "$#" -ge 2 ] || die "missing destination"; dest="$2"; shift 2 ;;
        --print) print=1; shift ;;
        --activate) die "activation is not supported by this generator; operator installation required" ;;
        *) die "unknown argument: $1" ;;
    esac
done
case "$platform" in linux|darwin) ;; *) die "unsupported platform: $platform" ;; esac
case "$node" in /*) ;; *) die "node must be an absolute executable" ;; esac
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)" || exit 1
cli="$repo/scripts/telemetry/telemetry-cli.mjs"
[ -f "$node" ] && [ -x "$node" ] && [ -f "$cli" ] && [ -x "$cli" ] || die "missing executable node or telemetry CLI"
case "$node$cli" in *[!a-zA-Z0-9_./@\ -]*) die "unsupported character in executable path" ;; esac
[ "$print" -eq 1 ] || [ -n "$dest" ] || die "choose --print or --dest-dir"
[ "$print" -eq 0 ] || [ -z "$dest" ] || die "choose only one output mode"
if [ -n "$dest" ]; then mkdir -p "$dest" || exit 1; fi

emit() {
    if [ "$print" -eq 1 ]; then printf '\n--- %s ---\n' "$1"; cat
    else (umask 077; set -o noclobber; cat > "$dest/$1"); fi
}
linux_unit() {
    local name="$1" command="$2" calendar="$3" args=""
    if [ "$command" = ingest-all-once ]; then args=" --repo \"$repo\""; fi
    emit "$name.service" <<UNIT || return 1
[Unit]
Description=Himmel telemetry $command

[Service]
Type=oneshot
ExecStart="$node" "$cli" $command$args
Nice=19
IOSchedulingClass=idle
UNIT
    emit "$name.timer" <<UNIT
[Unit]
Description=Himmel telemetry $command schedule

[Timer]
OnCalendar=$calendar
Persistent=true

[Install]
WantedBy=timers.target
UNIT
}
darwin_unit() {
    local name="$1" command="$2" interval="$3" args=""
    if [ "$command" = ingest-all-once ]; then args="<string>--repo</string><string>$repo</string>"; fi
    emit "$name.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$name</string>
  <key>ProgramArguments</key>
  <array><string>$node</string><string>$cli</string><string>$command</string>$args</array>
  $interval
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>19</integer>
</dict>
</plist>
PLIST
}
case "$platform" in
    linux)
        linux_unit himmel-telemetry-backup backup 'daily UTC' &&
            linux_unit himmel-telemetry-ingest ingest-all-once '*:0/15' || exit 1 ;;
    darwin)
        darwin_unit org.himmel.telemetry-backup backup '<key>StartCalendarInterval</key><dict><key>Hour</key><integer>0</integer><key>Minute</key><integer>0</integer></dict>' &&
            darwin_unit org.himmel.telemetry-ingest ingest-all-once '<key>StartInterval</key><integer>900</integer>' || exit 1 ;;
esac
