#!/usr/bin/env bash
# dependency-readiness.sh — read-only WARN-only readiness gate for skills that
# depend on an external API key.
#
# Sourced by /himmel-doctor C17 (scripts/himmel-doctor.sh) and by
# himmel-update's dependency-readiness advisory step (scripts/himmel-update.sh).
# Exposes:
#   dependency_readiness_scan  — declaration-map-driven presence check, both
#                                 drift directions, emits READY-DRIFT lines.
#
# Motivating case (2026-07-29 skill-hygiene audit): a
# `~/.config/obsidian-second-brain/.env` credentials file had existed for six
# weeks while `docs/tooling-catalog.md` still called the research toolkit
# "disabled" — a stale doc misinforming an entire investigation into whether
# `/x-read` was safe to keep. That investigation then found the credentials
# file itself was presence-without-validity: no active XAI/Perplexity
# subscription behind it. So **presence-only checking is the floor here, not
# a guarantee the key actually works** — a cheap opt-in validity probe (hit a
# free/cheap endpoint) is deliberately deferred to a follow-up ticket, not
# built into this default path. No network calls happen in this file.
#
# Declaration map is a pipe-delimited table (Bash 3.2-safe — no associative
# arrays): <skill-command-name>|<required-env-key>|<catalog-grep-term>.
# Extend this table when a new external-API-backed skill/command lands.
#
# SOURCEABLE-only: no `set -e`, no side effects at source time.

DEPENDENCY_READINESS_MAP='
x-read|XAI_API_KEY|XAI
x-pulse|XAI_API_KEY|XAI
youtube|XAI_API_KEY|XAI
research|PERPLEXITY_API_KEY|Perplexity
research-deep|PERPLEXITY_API_KEY|Perplexity
notebooklm|GEMINI_API_KEY|Gemini
'

dependency_readiness_scan() {
    local cmds_dir env_file catalog
    cmds_dir="${DEP_READY_COMMANDS_DIR:-${CLAUDE_DIR:-$HOME/.claude}/commands}"
    env_file="${DEP_READY_ENV_FILE:-$HOME/.config/obsidian-second-brain/.env}"
    catalog="${DEP_READY_CATALOG:-${REPO_ROOT:-.}/docs/tooling-catalog.md}"

    local skill key term cmd_file keyed
    while IFS='|' read -r skill key term; do
        [ -n "$skill" ] || continue
        cmd_file="$cmds_dir/$skill.md"
        [ -f "$cmd_file" ] || continue

        keyed=0
        if [ -f "$env_file" ] && grep -qE "^${key}=.+" "$env_file" 2>/dev/null \
            && ! grep -qE "^${key}=[\"']?[[:space:]]*[\"']?\$" "$env_file" 2>/dev/null; then
            keyed=1
        fi

        if [ "$keyed" -eq 0 ]; then
            echo "READY-DRIFT key-missing $skill $key"
            continue
        fi

        if [ -f "$catalog" ] && grep -i "disabled" "$catalog" 2>/dev/null | grep -i "toolkit" | grep -qi "$term"; then
            echo "READY-DRIFT doc-disabled $skill $key"
        fi
    done <<EOF
$DEPENDENCY_READINESS_MAP
EOF
    return 0
}
