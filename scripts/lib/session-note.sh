#!/usr/bin/env bash
# session-note.sh — Pure markdown renderer for end-session-wiki session notes.

without_cut_keys() {
    HOME=/dev/null jq -Rsj '
        200000 as $reach
        | "[A-Za-z0-9+/=]" as $c
        | "(?=[A-Za-z]*(?:[0-9+/=]|[A-Za-z][A-Z])|[A-Z](?!\($c)))" as $keylike
        | "(?:[\\s\"\u0027`,>]|\\\\+(?:[nrt]|\\n))*" as $gap
        | "(?:[ \\t\\r\"\u0027`,>]|\\\\+r)*(?:\\n|\\\\+n)[ \\t>\"\u0027`]*" as $newline
        | "(?!\($c)|[ \\t]*[^\\s\"\u0027`,>\\\\…])" as $lineend
        | "(?=[A-Za-z/]*[0-9+=]|[A-Za-z]*[a-z][A-Z]|[A-Z]{20})\($c){20,}(?!\($c)|[._-][A-Za-z0-9])" as $long
        | "(?:Proc-Type|DEK-Info|Version|Comment|Charset|Hash): [^\\n\\\\]*" as $header
        | "^(?![ \\t\"\u0027`,>]+/)(?>(?:\($gap)(?:\($header)|\($long))|\($newline)(?:\($c){20,}|(?!EOF(?!\($c)))\($keylike)\($c){1,19})\($lineend))*)(?:\($gap)-----END[A-Z0-9 _]*-*)?" as $after
        | "(?:[\\s\"\u0027`,>]|[nrt\\n]\\\\+)*" as $gap
        | "[ \\t>\"\u0027`]*(?:\\n|n\\\\+)(?:[ \\t\\r\"\u0027`,>]|r\\\\+)*" as $newline
        | "(?=[ \\t>\"\u0027`]*(?:\\n|n\\\\|$))" as $linestart
        | "(?=[A-Za-z]*(?:[0-9+/=]|[A-Z][A-Za-z])|[A-Z](?!\($c)))" as $keylike
        | "(?=[A-Za-z/]*[0-9+=]|[A-Za-z]*[A-Z][a-z]|[A-Z]{20})\($c){20,}?(?=[nrt]\\\\|[^A-Za-z0-9+/=]|$)" as $long
        | "(?>(?:\($gap)\($long)|\($newline)(?:\($c){20,}?|\($keylike)\($c){1,19}?)\($linestart)))" as $lines
        | "^(?:\($newline)\($c){1,19}?\($linestart)\($lines)*|(?:\($gap)\($c){1,19}(?=\($gap)\($long)))?\($lines)+)" as $before
        | def taken($pattern): [match($pattern).length][0] // 0;
          def part($opened; $closes):
            join("")
            | if $opened and $closes and length <= $reach and (contains("-----BEGIN ") | not) then ""
              else
                (if $opened then .[(.[:$reach] | taken($after)):] else . end)
                | (if $closes then .[:length - (.[-$reach:] | explode | reverse | implode | taken($before))] + $gone else . end)
              end;
          split("PRIVATE KEY") as $pieces
        | reduce $pieces[1:][] as $next ({out: [], opened: false, text: [], last: $pieces[0]};
            ([.last[-200:] | match("-----(BEGIN|END) [A-Z0-9 _]*$")][0]) as $mark
            | ($next | ltrimstr(" BLOCK") | startswith("-----")) as $dashes
            | if $mark.captures[0].string == "END" or $dashes then
                ($mark.captures[0].string == "END") as $closes
                | .opened as $opened
                | .out += [(.text + [.last[:(.last | length) - ($mark.length // 0)]] | part($opened; $closes))]
                | if $closes then . else .out += [$gone] end
                | .opened = ($closes | not) | .text = []
                | .last = ($next | ltrimstr(" BLOCK") | ltrimstr("-----"))
              else .text += [.last, "PRIVATE KEY"] | .last = $next end)
        | .opened as $opened
        | (.out + [.text + [.last] | part($opened; false)]) | join("")' --arg gone "(removed by the secret scan)"
}

_scan_report() (
    if gitleaks stdin --help >/dev/null 2>&1 </dev/null; then
        gitleaks stdin --no-banner --log-level fatal "$@" --report-format json --report-path -
        exit
    fi
    # shellcheck source=scripts/lib/prim.sh
    . "$(dirname "${BASH_SOURCE[0]}")/prim.sh" && dir="$(tmpdir)" || exit 3
    trap 'rm -rf "$dir"' EXIT
    trap 'exit 3' HUP INT TERM
    cat > "$dir/note" || exit 3
    gitleaks detect --no-git --source "$dir/note" --no-banner --log-level fatal "$@" --report-format json --report-path "$dir/report"
    rc=$?
    [ ! -s "$dir/report" ] || cat "$dir/report" || exit 3
    exit "$rc"
)

without_secrets() {
    local dir="$1" text found next _
    text="$(cat; printf x)"; text="${text%x}"
    case "$text" in *"PRIVATE KEY"*)
        next="$(printf '%s' "$text" | without_cut_keys && printf x)" || { printf '(removed by the secret scan)'; return 4; }
        text="${next%x}" ;;
    esac
    command -v gitleaks >/dev/null || { echo "session-note: gitleaks is not installed, so the secret scan did not run" >&2; return 3; }
    while [ -n "$dir" ] && [ ! -f "$dir/.gitleaks.toml" ]; do
        case "$dir" in */*) dir="${dir%/*}" ;; *) dir="" ;; esac
    done
    for _ in 1 2 3 4 5 6 7 8 9; do
        if found="$(printf '%s' "$text" | _scan_report ${dir:+--config "$dir/.gitleaks.toml"})"; then
            printf '%s' "$text"
            return 0
        fi
        if [ -z "$found" ]; then
            echo "session-note: the secret scan failed, so the text was not scanned" >&2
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

without_left_out_paths() {
    local here known=1 folders="" name lists list more rc
    here="$(dirname "${BASH_SOURCE[0]}")"
    # shellcheck source=scripts/guardrails/phi-egress-lib.sh
    . "$here/../guardrails/phi-egress-lib.sh" || return 1
    for name in phi-roots egress-denylist; do
        rc=0
        lists="$(_guard_phi_list_paths "$name")" || rc=$?
        [ "$rc" -ne 3 ] || continue
        [ "$rc" -eq 0 ] || { known=0; continue; }
        while IFS= read -r list; do
            more="$(_guard_phi_list_entries "$list")" || known=0
            folders="$folders
$more"
        done <<<"$lists"
    done
    python3 -I -B "$here/left_out_paths.py" "$known" "$folders" "$@"
}

_without_hidden() {
    local note
    note="$(without_left_out_paths "${WORKTREE_ABS:-}" note "$1")" || return 5
    printf '%s\n' "$note" | without_secrets "${NOTE_VAULT:-}"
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
    preamble="Auto-captured session in repo [[${REPO_NAME}]] on branch \`${BRANCH}\`. Filed by the end-session-wiki hook (epic #7 / task #26)."

    local files_raw="${FILES_RAW:-}" files_count="${FILES_COUNT:-0}" files_before files_dropped=0
    if [ -z "$files_raw" ] && [ -n "${EDITED_PATHS:-}" ]; then
        files_raw="$EDITED_PATHS"
    fi
    if [ -n "$files_raw" ]; then
        files_before="$(printf '%s\n' "$files_raw" | grep -c '.')"
        files_raw="$(printf '%s\n' "$files_raw" | without_left_out_paths "${WORKTREE_ABS:-}" drop)" || return 5
        files_count="$(printf '%s\n' "$files_raw" | grep -c '.')"
        [ "$files_count" -eq "$files_before" ] || files_dropped=1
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

    sed -E 's/R-[0-9a-fA-F]{32}/[nonce]/g' <<EOF | _without_hidden "$files_dropped"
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
