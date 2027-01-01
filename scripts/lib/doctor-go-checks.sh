#!/usr/bin/env bash
# doctor-go-checks.sh — sourced by himmel-doctor.sh: C157, how many checks before a shell command the placed Go program can answer for this checkout.

check_c157_go_answers() {
    local id=C157-go-answers program="${HOME:-}/.himmel/phase/himmel" list="$REPO_ROOT/scripts/himmel/phase/shell-chain.checks"
    local pin sum sheet check rows blob rel same all=0 good=0 behind=""
    local fix="build it from main and place it in your own terminal (sessions may not): bash scripts/himmel/phase-program.sh on <built-file> <sha256>"
    [ -f "$program" ] || { emit OK "$id" "the Go program is not switched on here; the checks before a shell command run as scripts"; return; }
    [ -s "$list" ] || { emit INFO "$id" "not checked: $list is missing or empty" "git checkout HEAD -- scripts/himmel/phase"; return; }
    pin="$REPO_ROOT/scripts/hooks/lib/phase-pin.sh"
    [ -r "$pin" ] || { emit INFO "$id" "not checked: $pin is missing" "git checkout HEAD -- scripts/hooks/lib/phase-pin.sh"; return; }
    pin="$(sed -n 's/^export PHASE_PIN_PROGRAM=//p' "$pin")"
    if command -v sha256sum >/dev/null 2>&1; then sum="$(sha256sum < "$program")"; else sum="$(shasum -a 256 < "$program")"; fi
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
    if [ "${sum%% *}" != "$pin" ]; then
        emit WARN "$id" "Go answers: 0 of $all checks before a shell command; the program here is not the one this checkout names, so all run as slower scripts" "$fix"
    elif [ "$good" -lt "$all" ]; then
        emit WARN "$id" "Go answers: $good of $all checks before a shell command; these run as slower scripts because their files changed after the program was built: ${behind#, }" "$fix"
    else
        emit OK "$id" "Go answers: $good of $all checks before a shell command"
    fi
}
