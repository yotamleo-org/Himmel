#!/usr/bin/env bash
# session-note.sh — Pure markdown renderer for end-session-wiki session notes.

without_cut_keys() {
    HOME=/dev/null jq -Rsj '
        "PRIVATE KEY(?: BLOCK)?" as $name
        | "(?:-----BEGIN [A-Z0-9 _]*)?\($name)-----" as $open
        | "-----END [A-Z0-9 _]*\($name)(?:-----)?" as $close
        | "(?:[\\s\"\u0027`,>]|\\\\+(?:[nrt]|\\n))*" as $gap
        | "(?:[ \\t\\r\"\u0027`,>]|\\\\+r)*(?:\\n|\\\\+n)[ \\t>\"\u0027`]*" as $newline
        | "(?=[A-Za-z]*(?:[0-9+/=]|[a-z][A-Z])|[A-Z]+(?![a-z]))" as $keylike
        | "\($keylike)[A-Za-z0-9+/=]{20,}" as $long
        | "\($keylike)[A-Za-z0-9+/=]{1,19}(?![A-Za-z0-9+/=]|[ \\t]*[^\\s\"\u0027`,\\\\…])" as $short
        | "(?:Proc-Type|DEK-Info|Version|Comment|Charset|Hash): [^\\n\\\\]*" as $header
        | "(?>(?:\($gap)(?:\($header)|\($long))|\($newline)\($short))*)" as $body
        | gsub("\($open)(?:[^-]|-(?!----BEGIN ))*?\($close)"
            + "|\($open)\($body)(?:\($gap)-----END[A-Z0-9 _]*-*)?"
            + "|(?:(?<![A-Za-z0-9+/=])(?:\($long)|\($short))\($body)\($gap))?\($close)"; "(removed by the secret scan)")'
}

without_secrets() {
    local dir="$1" text found next _
    text="$(cat; printf x)"; text="${text%x}"
    case "$text" in *"PRIVATE KEY"*)
        next="$(printf '%s' "$text" | without_cut_keys && printf x)" || { printf '(removed by the secret scan)'; return 4; }
        text="${next%x}" ;;
    esac
    command -v gitleaks >/dev/null || { echo "session-note: gitleaks is not installed, so the secret scan did not run" >&2; printf '%s' "$text"; return 3; }
    while [ -n "$dir" ] && [ ! -f "$dir/.gitleaks.toml" ]; do
        case "$dir" in */*) dir="${dir%/*}" ;; *) dir="" ;; esac
    done
    for _ in 1 2 3 4 5 6 7 8 9; do
        if found="$(printf '%s' "$text" | gitleaks stdin --no-banner --log-level fatal ${dir:+--config "$dir/.gitleaks.toml"} --report-format json --report-path -)"; then
            printf '%s' "$text"
            return 0
        fi
        if [ -z "$found" ]; then
            echo "session-note: the secret scan failed, so the text was not scanned" >&2
            printf '%s' "$text"
            return 3
        fi
        next="$(printf '%s' "$text" | HOME=/dev/null jq -Rsj --slurpfile found <(printf '%s' "$found") '
            "(removed by the secret scan)" as $gone | . as $text | $found[0] as $hits
            | reduce ([$hits[].Secret | select(. != "")] | unique[]) as $s (.; split($s) | join($gone))
            | if . != $text then . else
                [$hits[] | range(.StartLine - 1; .EndLine)] as $lines
                | split("\n") | to_entries | map(if IN(.key; $lines[]) then $gone else .value end) | join("\n")
              end' && printf x)" || break
        text="${next%x}"
    done
    printf '(removed by the secret scan)'
    return 4
}

render_session_note() {
    local summary="" summary_src="${FINAL_TURN:-}"
    [ -n "$summary_src" ] || summary_src="${LAST_ASSISTANT:-}"
    if [ -n "$summary_src" ]; then
        summary="$(printf '%s\n' "$summary_src" | awk '
            NF == 0 { next }
            seen == 0 && ((tolower($0) ~ /reminder/ && tolower($0) ~ /taskcreate/) || tolower($0) ~ /system-reminder/) { next }
            seen == 0 && (tolower($0) ~ /^(sure|okay|ok|alright|got it|understood|perfect|great|done)[[:punct:][:space:]]*$/) { next }
            { seen = 1; print }
        ' | head -n 4)"
    fi
    if [ -z "$summary" ]; then
        if [ -n "${KEPT_COMMANDS:-}" ]; then
            local _ncmd
            _ncmd="$(printf '%s\n' "$KEPT_COMMANDS" | awk 'NF' | wc -l | tr -d ' ')"
            summary="_Tool-only session: ${_ncmd} command(s) run, no prose turn captured._"
        else
            summary="_Transcript unavailable; auto-summary not generated._ (speculation)"
        fi
    fi

    local preamble
    preamble="Auto-captured Claude Code session in repo [[${REPO_NAME}]] on branch \`${BRANCH}\`. Filed by the end-session-wiki hook (epic #7 / task #26)."

    local files_raw="${FILES_RAW:-}" files_count="${FILES_COUNT:-0}"
    if [ -z "$files_raw" ] && [ -n "${EDITED_PATHS:-}" ]; then
        files_raw="$EDITED_PATHS"
        files_count="$(printf '%s\n' "$files_raw" | grep -c '.')"
    fi
    local files_section=""
    if [ "$files_count" -gt 0 ]; then
        local shown
        # shellcheck disable=SC2016  # backtick chars in sed replacement are literal markdown
        shown="$(printf '%s\n' "$files_raw" | head -n 50 | sed 's/^/- `/; s/$/`/')"
        files_section="$shown"
        if [ "$files_count" -gt 50 ]; then
            local remain
            remain=$(( files_count - 50 ))
            files_section="${files_section}
- _+${remain} more (use git log to inspect)_"
        fi
    fi
    if [ -n "${COMMITS_RAW:-}" ]; then
        # shellcheck disable=SC2016  # backtick chars in sed replacement are literal markdown
        files_section="${files_section:+${files_section}
}$(printf '%s\n' "$COMMITS_RAW" | sed 's/`/'"'"'/g; s/^\([^ ]*\) \(.*\)$/- commit `\1` `\2`/')"
    fi
    [ -n "$files_section" ] || files_section="_None._"

    local cmds_section
    cmds_section='```bash'
    if [ -n "${KEPT_COMMANDS:-}" ]; then
        cmds_section="${cmds_section}
${KEPT_COMMANDS}"
    fi
    cmds_section="${cmds_section}
\`\`\`"

    local raw_section=""
    if [ "${TRANSCRIPT_READABLE:-0}" -eq 1 ] && [ -n "${LAST_ASSISTANT:-}" ]; then
        local raw_body
        raw_body="$(printf '%s\n' "$LAST_ASSISTANT" | sed 's/^/> /')"
        raw_section="> [!note]- Raw conversation
${raw_body}"
    else
        raw_section="> [!note]- Raw conversation
> _Transcript unavailable._"
    fi

    sed -E 's/R-[0-9a-fA-F]{32}/[nonce]/g' <<EOF | without_secrets "${NOTE_VAULT:-}" || [ $? = 3 ]
---
date: ${NOW_ISO}
type: session
repo: ${REPO_NAME}
branch: ${BRANCH}
worktree: ${WORKTREE_ABS}
duration_minutes: ${DURATION_MINUTES}
files_touched: ${files_count}
tags:
  - session
  - autocapture
ai-first: true
session_id: ${SESSION_ID}
source: ${SOURCE}
crystallized: ${CRYSTALLIZED:-false}
crystallized_at: ${CRYSTALLIZED_AT:-}
---

${preamble}

## Summary

${summary}

## Decisions

_None._

## Files Touched

${files_section}

## Commands

${cmds_section}

## Follow-ups

_None._

## Raw Conversation

${raw_section}
EOF
}
