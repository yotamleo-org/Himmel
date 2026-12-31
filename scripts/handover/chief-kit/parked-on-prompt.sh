#!/usr/bin/env bash
# parked-on-prompt.sh — name the workers whose newest trust-ledger row is an
# unanswered permission prompt.
# PLATFORM GUARD: Linux-only chief kit (GNU date -d).
set -uo pipefail

min="${TICK_PARKED_MIN:-5}"
tail_bytes="${TICK_PARKED_TAIL_BYTES:-16777216}"
trust_dir="${HIMMEL_TRUST_LEDGER_DIR:-$HOME/.claude/himmel/trust}"
ledger="$trust_dir/ledger.jsonl"
single=0
docs=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --min) min="${2:-}"; shift; [ "$#" -gt 0 ] && shift ;;
        --ledger) ledger="${2:-}"; single=1; shift; [ "$#" -gt 0 ] && shift ;;
        -h|--help)
            cat <<'HELP'
# parked-on-prompt.sh — name the workers whose newest trust-ledger row is an
# unanswered permission prompt.
#
# A headed worker that trips the auto-mode "3 consecutive actions were blocked"
# dialog sits on a modal nobody can see: its lock heartbeat stays fresh and
# ListAgents reads it as busy. The PermissionRequest / Notification hooks
# (scripts/trust/shadow-ledger.mjs) already write a row when the dialog
# opens, and every later tool call writes another, so a session whose LAST row
# is a prompt and is older than the floor is parked on it.
#
# usage: parked-on-prompt.sh [--min MINUTES] [--ledger FILE] WORKER_SESSION_DOC...
# output (one line): parked=none | parked=<worker>:<age>m[,<worker>:<age>m...]
# <worker> is the doc's basename without .md. A worker is matched by the session ids
# in its doc's frontmatter (`session_ids:`); a doc without any is skipped.
# env: TICK_PARKED_MIN (default 5), TICK_PARKED_TAIL_BYTES (ledger tail
# read, default 16777216), HIMMEL_TRUST_LEDGER_DIR (the ledger's own seam).
#
#
# READ-ONLY. Bash 3.2-compatible. PLATFORM GUARD:
HELP
            exit 0 ;;
        *) docs+=("$1"); shift ;;
    esac
done
case "$min" in ''|*[!0-9]*) min=5 ;; esac
case "$tail_bytes" in ''|*[!0-9]*) tail_bytes=16777216 ;; esac

if [ "${#docs[@]}" -eq 0 ]; then
    echo 'parked=none'
    exit 0
fi
if [ "$single" -eq 1 ]; then
    [ -r "$ledger" ] || { echo 'parked=none'; exit 0; }
elif [ ! -r "$ledger" ] && [ ! -d "$trust_dir/days" ] && [ ! -d "$trust_dir/legacy" ]; then
    echo 'parked=none'
    exit 0
fi

wmain="$(mktemp -t parked-on-prompt.XXXXXX)" || { echo 'parked=?'; exit 0; }
wleg1="$(mktemp -t parked-on-prompt.XXXXXX)" || { rm -f "$wmain"; echo 'parked=?'; exit 0; }
wleg2="$(mktemp -t parked-on-prompt.XXXXXX)" || { rm -f "$wmain" "$wleg1"; echo 'parked=?'; exit 0; }
trap 'rm -f "$wmain" "$wleg1" "$wleg2"' EXIT
windows=()
if [ -r "$ledger" ]; then
    tail -c "$tail_bytes" "$ledger" > "$wmain" 2>/dev/null || { echo 'parked=?'; exit 0; }
    windows+=("$wmain")
fi
if [ "$single" -eq 0 ]; then
    legacy=()
    for f in "$trust_dir"/legacy/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].jsonl; do
        [ -f "$f" ] && legacy+=("$f")
    done
    n=0
    first=$(( ${#legacy[@]} > 2 ? ${#legacy[@]} - 2 : 0 ))
    for f in ${legacy[@]+"${legacy[@]:$first}"}; do
        n=$((n + 1))
        if [ "$n" -eq 1 ]; then w="$wleg1"; else w="$wleg2"; fi
        if tail -c "$tail_bytes" "$f" > "$w"; then windows+=("$w"); fi
    done
fi

newest_row() {
    local sid="$1" cands="" f one
    for f in ${windows[@]+"${windows[@]}"}; do
        one="$(grep -F "\"session_id\":\"$sid\"" "$f" | tail -n 1)"
        [ -n "$one" ] && cands="${cands:+$cands$'\n'}$one"
    done
    if [ "$single" -eq 0 ]; then
        for f in "$trust_dir"/days/*/s-"$sid".jsonl "$trust_dir"/days/*/s-"$sid".*.jsonl; do
            [ -f "$f" ] || continue
            one="$(grep -F "\"session_id\":\"$sid\"" "$f" | tail -n 1)"
            [ -n "$one" ] && cands="${cands:+$cands$'\n'}$one"
        done
    fi
    [ -n "$cands" ] && printf '%s\n' "$cands" | LC_ALL=C sort | tail -n 1
}

now="$(date +%s)"
out=""
for doc in "${docs[@]}"; do
    [ -r "$doc" ] || continue
    sids="$(awk 'NR==1&&$0!="---"{exit} NR>1&&$0=="---"{exit} /^session_ids:/{print;exit}' "$doc" 2>/dev/null | grep -oE '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}')"
    [ -n "$sids" ] || continue
    for sid in $(printf '%s\n' "$sids" | tac); do
        last="$(newest_row "$sid")"
        [ -n "$last" ] || continue
        case "$last" in
            *'"kind":"permission_request"'*|*'"kind":"notification"'*'"notification_type":"permission_prompt"'*) ;;
            *) break ;;
        esac
        ts="$(printf '%s' "$last" | sed -n 's/.*"ts":"\([^"]*\)".*/\1/p')"
        epoch="$(date -d "$ts" +%s 2>/dev/null)" || break  # gnu-ok: Linux-only kit
        age=$(( (now - epoch) / 60 ))
        [ "$age" -ge "$min" ] || break
        label="$(basename "$doc" .md)"
        out="${out:+$out,}$label:${age}m"
        break
    done
done

echo "parked=${out:-none}"
