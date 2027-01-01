#!/usr/bin/env bash
# doctor-go-checks.sh — sourced by himmel-doctor.sh: C157, how many checks before a shell command the placed Go program can answer for this checkout.

_go_sum() {
    local got
    [ -f "$1" ] && [ -r "$1" ] || return 0
    if command -v sha256sum >/dev/null 2>&1; then got="$(sha256sum < "$1")"; else got="$(shasum -a 256 < "$1")"; fi
    printf '%s' "${got%% *}"
}

_go_pinned() {
    local system=''
    case "$(uname -sm)" in
        'Linux x86_64') system=linux_amd64 ;;
        'Linux aarch64') system=linux_arm64 ;;
        'Darwin arm64') system=darwin_arm64 ;;
        'Darwin x86_64') system=darwin_amd64 ;;
    esac
    awk -v own="export PHASE_PIN_PROGRAM_$system=" '
        index($0, "export PHASE_PIN_PROGRAM=") == 1 { program = substr($0, 26) }
        index($0, "export PHASE_PIN_PROGRAM_") == 1 { if (!systems++) program = ""; if (index($0, own) == 1) program = substr($0, length(own) + 1) }
        END { print program }
    ' "$1"
}

go_check_answers() {
    local id=C157-go-answers program="${HOME:-}/.himmel/phase/himmel" list="$REPO_ROOT/scripts/himmel/phase/shell-chain.checks"
    local pin sheet check rows why="" himmel="$REPO_ROOT/scripts/himmel" blob rel same all=0 good=0 behind=""
    local fix="build it from main and place it in your own terminal (sessions may not): bash scripts/himmel/phase-program.sh on <built-file> <sha256>"
    [ -f "$program" ] || { emit OK "$id" "the Go program is not switched on here; the checks before a shell command run as scripts"; return; }
    [ -s "$list" ] || { emit INFO "$id" "not checked: $list is missing or empty" "git checkout HEAD -- scripts/himmel/phase"; return; }
    pin="$REPO_ROOT/scripts/hooks/lib/phase-pin.sh"
    if [ ! -f "$pin" ] || [ ! -r "$pin" ]; then
        why="$pin is missing" fix="git checkout HEAD -- scripts/hooks/lib/phase-pin.sh"
    elif [ "$(_go_sum "$program")" != "$(_go_pinned "$pin")" ]; then
        why="the program here is not the one this checkout names"
    elif [ ! -x "$program" ]; then
        why="the program here may not be started" fix="in your own terminal: chmod 755 ~/.himmel/phase/himmel"
    elif ! grep -qxF "export PHASE_PIN_WRAPPER=$(_go_sum "$himmel/phase-entry.sh")" "$pin" ||
        ! grep -qxF "export PHASE_PIN_ENTRY='shell-chain $(_go_sum "$himmel/phase/shell-chain.json") $(_go_sum "$list")'" "$pin"; then
        why="the starter or its list is missing or not the one the pin file names" fix="git checkout HEAD -- scripts/himmel scripts/hooks/lib/phase-pin.sh"
    fi
    sheet="$(LC_ALL=C grep -aE '^(check [A-Za-z0-9._-]+\.sh|[0-9a-f]{64} [0-9a-f]{40} [^ ]+)$' "$program")"
    while IFS= read -r check || [ -n "$check" ]; do
        all=$((all + 1)) same=1
        rows="$(awk -v c="$check" '$1 == "check" { on = ($2 == c); next } on { print $2, $3 }' <<< "$sheet")"
        [ -n "$rows" ] || same=0
        while read -r blob rel; do
            [ -n "$rel" ] || continue
            [ -f "$REPO_ROOT/$rel" ] && [ "$(git hash-object --no-filters -- "$REPO_ROOT/$rel")" = "$blob" ] || same=0
        done <<< "$rows"
        if [ "$same" = 1 ]; then good=$((good + 1)); else behind="$behind, ${check%.sh}"; fi
    done < "$list"
    if [ -n "$why" ]; then
        emit WARN "$id" "Go answers: 0 of $all checks before a shell command; $why, so all run as slower scripts" "$fix"
    elif [ "$good" -lt "$all" ]; then
        emit WARN "$id" "Go answers: $good of $all checks before a shell command; these run as slower scripts because their files changed after the program was built: ${behind#, }" "$fix"
    else
        emit OK "$id" "Go answers: $good of $all checks before a shell command"
    fi
}
