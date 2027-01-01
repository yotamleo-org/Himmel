#!/usr/bin/env bash
# schedule-resume.sh — emit a scheduler command to relaunch claude after a usage-cooldown gap.
# Exit: 0 command printed or help, 2 invalid arguments, missing file, profile resolution failure, or unsupported platform.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
schedule-resume.sh — print a scheduler command to relaunch claude with a handover resume prompt.

Does not execute the command: prints it for the operator to review and run.
Uses 'at' on Linux and macOS when installed, or falls back to a crontab line
(warning that crontab entries recur daily until removed).

Usage:
  schedule-resume.sh <RESUME_TIME_LOCAL> <HANDOVER_PATH>
  schedule-resume.sh -h | --help

Arguments:
  RESUME_TIME_LOCAL  Two-digit 24-hour local time (HH:MM, 00:00 to 23:59).
  HANDOVER_PATH      Existing handover file to reference in the resume prompt
                     and resolve the plugin profile and MCP allowlist from.
  -h, --help         Show this help and exit 0.

Exit codes:
  0  Scheduler command printed (or --help).
  2  Missing or malformed arguments, handover file not found, plugin/MCP
     profile resolution failed, or unsupported platform.
EOF
        exit 0 ;;
esac

if [ "$#" -lt 2 ]; then
    cat >&2 <<EOF
usage: bash scripts/handover/schedule-resume.sh <RESUME_TIME_LOCAL> <HANDOVER_PATH>
example: bash scripts/handover/schedule-resume.sh 07:22 handovers/<USER_SLUG>/himmel/epics/PROJ-70-example/next-session-12.md
EOF
    exit 2
fi

RESUME_TIME="$1"
HANDOVER_PATH="$2"

if ! [[ "$RESUME_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
    echo "ERROR: RESUME_TIME must be HH:MM (24h), got: $RESUME_TIME" >&2
    exit 2
fi

if [ ! -f "$HANDOVER_PATH" ]; then
    echo "ERROR: handover file not found: $HANDOVER_PATH" >&2
    exit 2
fi

RESUME_PROMPT="load $HANDOVER_PATH overnight mode. Apply the Launch preamble standing instructions in docs/handover/afk-mode.md before Phase 1."

detect_platform() {
    case "${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}" in
        linux*|Linux*)   echo "linux" ;;
        darwin*|Darwin*) echo "macos" ;;
        *)               echo "unknown" ;;
    esac
}

platform=$(detect_platform)

SR_LANES="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lanes" && pwd)"
SR_PROFILE=$(bash "$SR_LANES/role-profile.sh" "$HANDOVER_PATH" 2>/dev/null) || SR_PROFILE=user
SR_SETTINGS=$(bash "$SR_LANES/profile-settings.sh" "$SR_PROFILE") || {
    echo "ERROR: plugin profile '$SR_PROFILE' did not resolve; refusing to emit a full-plugin-set resume" >&2
    exit 2
}
SR_MCP=$(bash "$SR_LANES/profile-settings.sh" "$SR_PROFILE" --mcp-config) || {
    echo "ERROR: plugin profile '$SR_PROFILE' MCP allowlist did not resolve; refusing to emit a resume with every user MCP server" >&2
    exit 2
}
_sr_dq_escape() {
    # shellcheck disable=SC2016
    printf '%s\n' "$1" | sed 's/[\\"$`]/\\&/g'
}
_sr_cron_escape() {
    local s
    s="$(printf '%s\n' "$1" | sed 's/%/\\%/g')"
    _sr_dq_escape "$s"
}
SR_SETTINGS_AT="$(_sr_dq_escape "$SR_SETTINGS")"
SR_SETTINGS_CRON="$(_sr_cron_escape "$SR_SETTINGS_AT")"
SR_PROMPT_AT="$(_sr_dq_escape "$RESUME_PROMPT")"
SR_PROMPT_CRON="$(_sr_cron_escape "$SR_PROMPT_AT")"
SR_MCP_AT=""
SR_MCP_CRON=""
if [ -n "$SR_MCP" ]; then
    SR_MCP_AT=" --mcp-config \"$(_sr_dq_escape "$SR_MCP")\" --strict-mcp-config"
    SR_MCP_CRON="$(_sr_cron_escape "$SR_MCP_AT")"
fi

case "$platform" in
    linux|macos)
            # launch-guard-ok: deferred to follow-up g
        if command -v at >/dev/null 2>&1; then
            cat <<EOF
# Step 1 - schedule via 'at':
at $RESUME_TIME <<'CMD'
claude --settings "$SR_SETTINGS_AT"$SR_MCP_AT "$SR_PROMPT_AT"
CMD

# To inspect / cancel:
#   atq                    # list pending
#   atrm <job-id>          # remove
EOF
        else
            hh="${RESUME_TIME%:*}"
            # launch-guard-ok: deferred to follow-up g
            mm="${RESUME_TIME#*:}"
            SR_MARK="HIMMEL-Resume-manual-$(date +%s)-$$"
            cat <<EOF
# WARNING: 'at' is not installed; falling back to crontab. crontab entries
# are RECURRING - this fires daily at $RESUME_TIME until you remove it.
# Step 1 - add a one-line entry to your crontab:
e=\$(mktemp -t himmel-resume.XXXXXX) && { t=\$(export LC_ALL=C; crontab -l 2>"\$e"); case "\$?:\$t:\$(cat "\$e"; rm -f "\$e")" in 0:*|"1::no crontab for \$(id -un)"|"1::crontab: no crontab for \$(id -un)") ;; *) echo "cannot read the crontab, nothing changed"; false ;; esac; } && printf '%s\n' \${t:+"\$t"} "$mm $hh * * * claude --settings \"$SR_SETTINGS_CRON\"$SR_MCP_CRON \"$SR_PROMPT_CRON\" # $SR_MARK" | crontab -

# Step 2 - REMOVE the entry after it has fired once:
t=\$(crontab -l) && printf '%s\n' "\$t" | grep -v '# $SR_MARK\$' | crontab -

# To install 'at' for one-shot scheduling instead:
#   Debian/Ubuntu:  sudo apt install at && sudo systemctl enable --now atd
#   macOS:          'at' is preinstalled; enable atd via 'sudo launchctl load -w /System/Library/LaunchDaemons/com.apple.atrun.plist'
EOF
        fi
        ;;
    *)
        echo "ERROR: unknown platform (OSTYPE=$OSTYPE) - cannot emit scheduler command" >&2
        echo "Supported: Linux, macOS." >&2
        exit 2
        ;;
esac

cat <<EOF

---
Verify before running:
- Resume time: $RESUME_TIME (your local time)
- Handover:    $HANDOVER_PATH
- Prompt:      $RESUME_PROMPT
- Platform:    $platform

For sessions that must survive even local-machine death, prefer a remote
agent via /schedule (see docs/handover/afk-mode.md Phase 6.5).
EOF
