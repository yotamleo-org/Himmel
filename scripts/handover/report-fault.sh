#!/usr/bin/env bash
# report-fault.sh - append one redacted agent-fault row to a JSONL file; see docs/internals/enforcement.md.
# Usage: report-fault.sh --kind env|credential|tool-silent|guard-fp|safety-refusal --surface NAME --summary TEXT [--ticket K-N] [--lane L] [--model M] [--session S] | --count
# Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FILE="${HIMMEL_AGENT_FAULTS_FILE:-${HOME:-.}/.himmel/state/agent-faults.jsonl}"
KINDS="env credential tool-silent guard-fp safety-refusal"

die() { printf 'report-fault: %s\n' "$1" >&2; exit 2; }

now() {
    if [ -n "${HIMMEL_FAULT_NOW:-}" ]; then printf '%s' "$HIMMEL_FAULT_NOW"; else date +%s; fi
}

count_24h() {
    local cutoff k n
    cutoff=$(( $(now) - 86400 ))
    for k in $KINDS hook-crash hook-timeout; do
        n=0
        if [ -f "$FILE" ]; then
            n=$(awk -v c="$cutoff" -v k="$k" '
                index($0, "\"kind\":\"" k "\"") && match($0, /"ts":[0-9]+/) { if (substr($0, RSTART + 5, RLENGTH - 5) + 0 >= c) n++ }
                END { print n + 0 }' "$FILE") || die "cannot read $FILE"
        fi
        printf '%s=%s\n' "$k" "$n"
    done
}

kind=""; surface=""; summary=""; ticket="${HIMMEL_TICKET:-}"
lane="${HIMMEL_LANE:-unknown}"; model="${HIMMEL_MODEL:-unknown}"; session="${HIMMEL_BUS_NAME:-unknown}"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --count) { [ "$#" -eq 1 ] && [ -z "$kind$surface$summary" ]; } || die "--count takes no other argument"; count_24h; exit 0 ;;
        --kind|--surface|--summary|--ticket|--lane|--model|--session)
            [ "$#" -ge 2 ] || die "$1 needs a value"
            case "$1" in
                --kind) kind="$2" ;; --surface) surface="$2" ;; --summary) summary="$2" ;;
                --ticket) ticket="$2" ;; --lane) lane="$2" ;; --model) model="$2" ;; --session) session="$2" ;;
            esac
            shift 2 ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "$kind" ] || die "--kind is required"
case "$kind" in env|credential|tool-silent|guard-fp|safety-refusal) ;; *) die "--kind must be one of: $KINDS" ;; esac
[ -n "$surface" ] || die "--surface is required"
[ -n "$summary" ] || die "--summary is required"
[[ $surface =~ ^[A-Za-z0-9._:-]{1,64}$ ]] || die "--surface must be a short name (letters, digits, . _ : -), not a path"
[ -z "$ticket" ] || [[ $ticket =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || die "--ticket must look like KEY-123"
for v in "$lane" "$session"; do
    [[ $v =~ ^[A-Za-z0-9._:@+-]{1,64}$ ]] || die "--lane and --session take a short plain name"
done
[[ $model =~ ^[A-Za-z0-9._:@+-]{1,64}(/[A-Za-z0-9._:@+-]{1,64})?$ ]] || die "--model takes a short plain name or vendor/name"

# shellcheck source=../lib/redact.sh
. "$HERE/../lib/redact.sh" || die "cannot load redact.sh"
summary=$(printf '%s' "$summary" | tr '\t\n\r\v\f' '     ' | tr -cd '\040-\176') || die "redaction failed, nothing written"
summary=$(redact "$summary") || die "redaction failed, nothing written"
summary=$(printf '%s' "$summary" | tr -cd '\040-\176' | sed -E 's#[^[:space:]]*/[^[:space:]]*#[path]#g' | cut -c1-160) || die "redaction failed, nothing written"
summary=$(printf '%s' "$summary" | sed -E 's/\\/\\\\/g; s/"/\\"/g') || die "redaction failed, nothing written"

epoch=$(now)
if [ -f "$FILE" ]; then
    last=$(grep -F "\"kind\":\"$kind\",\"surface\":\"$surface\"" "$FILE" | tail -n 1 | sed -nE 's/^\{"ts":([0-9]+),.*/\1/p')
    if [ -n "$last" ] && [ $(( epoch - last )) -lt 60 ]; then
        echo "deduped"
        exit 0
    fi
fi

umask 077
mkdir -p "$(dirname "$FILE")" || die "cannot create $(dirname "$FILE")"
host=$(uname -n | tr -c 'A-Za-z0-9._-' '_')
printf '{"ts":%s,"v":1,"host":"%s","source":"report-fault","lane":"%s","model":"%s","session":"%s","ticket":"%s","kind":"%s","surface":"%s","summary":"%s"}\n' \
    "$epoch" "$host" "$lane" "$model" "$session" "$ticket" "$kind" "$surface" "$summary" >> "$FILE" || die "cannot append to $FILE"
echo "reported $kind $surface"
