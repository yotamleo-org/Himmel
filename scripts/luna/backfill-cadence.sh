#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAME=himmel-luna-backfill
RUNNER_DIR="$HOME/.claude/luna-backfill-cadence"
RUNNER="$RUNNER_DIR/run.sh"
OFF="$RUNNER_DIR/.operator-disarmed"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
PLIST="$HOME/Library/LaunchAgents/$NAME.plist"
DOMAIN="gui/$(id -u)"

case "$(uname -s)" in
    Linux) platform=linux; scheduler=systemctl ;;
    Darwin) platform=macos; scheduler=launchctl ;;
    *) echo "backfill cadence: unsupported platform"; exit 0 ;;
esac

guard() {
    bash "$HERE/../lib/test-run-guard" check --tool "$scheduler" backfill-cadence "$RUNNER_DIR" "$UNIT_DIR" "$PLIST"
}

systemd_quote() {
    local value="$1"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    value="${value//%/%%}"
    value="${value//\$/\$\$}"
    printf '"%s"' "$value"
}

arm() {
    local auto=0 vault="${LUNA_VAULT_PATH:-$HOME/Documents/luna}" root common bash_bin
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --auto) auto=1; shift ;;
            --vault) [ "$#" -ge 2 ] || return 2; vault="$2"; shift 2 ;;
            *) return 2 ;;
        esac
    done
    if [ "$auto" -eq 1 ]; then
        if [ -f "$OFF" ]; then echo "operator disarmed"; return 0; fi
        if [ "$platform" = linux ] && [ -f "$UNIT_DIR/$NAME.timer" ] &&
            systemctl --user is-enabled --quiet "$NAME.timer"; then echo "already armed"; return 0; fi
        if [ "$platform" = macos ] && [ -f "$PLIST" ] &&
            launchctl print "$DOMAIN/$NAME" >/dev/null 2>&1; then echo "already armed"; return 0; fi
        if [ ! -d "$vault/.obsidian" ]; then echo "no luna vault; skipped"; return 0; fi
    fi
    vault="$(cd "$vault" && pwd -P)" || return 2
    common="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)" || return 2
    root="$(dirname "$common")"
    bash_bin="$(command -v bash)" || return 2
    command -v "$scheduler" >/dev/null 2>&1 || return 2
    guard || return "$?"
    mkdir -p "$RUNNER_DIR" || return 1
    {
        printf '#!/usr/bin/env bash\nexport PATH=%q\n' "$PATH"
        printf '[ ! -f %q ] || exit 0\n' "$OFF"
        printf 'exec %q %q --source all --all --luna-vault-path %q\n' "$bash_bin" "$root/scripts/luna/backfill-sessions.sh" "$vault"
    } > "$RUNNER" || return 1
    chmod 700 "$RUNNER" || return 1
    if [ "$platform" = linux ]; then
        mkdir -p "$UNIT_DIR" || return 1
        cat > "$UNIT_DIR/$NAME.service" <<EOF || return 1
[Unit]
Description=Luna session backfill
[Service]
Type=oneshot
ExecStart=$(systemd_quote "$RUNNER")
Nice=10
IOSchedulingClass=idle
EOF
        cat > "$UNIT_DIR/$NAME.timer" <<EOF || return 1
[Unit]
Description=Hourly Luna session backfill
[Timer]
OnCalendar=hourly
Persistent=true
[Install]
WantedBy=timers.target
EOF
        systemctl --user daemon-reload &&
            systemctl --user enable --now "$NAME.timer" || return 1
    else
        mkdir -p "$(dirname "$PLIST")" || return 1
        python3 -I - "$PLIST" "$NAME" "$RUNNER" <<'PY' || return 1
import plistlib
import sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump({"Label": sys.argv[2], "ProgramArguments": [sys.argv[3]],
                   "StartInterval": 3600, "Nice": 10, "LowPriorityIO": True}, f)
PY
        launchctl bootout "$DOMAIN/$NAME" >/dev/null 2>&1 || true
        launchctl enable "$DOMAIN/$NAME" && launchctl bootstrap "$DOMAIN" "$PLIST" || return 1
    fi
    rm -f "$OFF" || return 1
    echo "armed hourly"
}

disarm() {
    guard || return "$?"
    mkdir -p "$RUNNER_DIR" && : > "$OFF" || return 1
    if [ "$platform" = linux ]; then
        if [ -f "$UNIT_DIR/$NAME.timer" ]; then
            systemctl --user disable --now "$NAME.timer" || return 1
            rm -f "$UNIT_DIR/$NAME.timer" "$UNIT_DIR/$NAME.service" || return 1
            systemctl --user daemon-reload || return 1
        fi
    else
        if [ -f "$PLIST" ]; then
            launchctl disable "$DOMAIN/$NAME" || return 1
            launchctl bootout "$DOMAIN/$NAME" >/dev/null 2>&1 || true
            rm -f "$PLIST" || return 1
        fi
    fi
    echo "disarmed"
}

case "${1:-}" in
    arm) shift; arm "$@" ;;
    disarm) disarm ;;
    *) echo "Usage: backfill-cadence.sh arm [--auto] [--vault PATH] | disarm" >&2; exit 2 ;;
esac
