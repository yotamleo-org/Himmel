#!/usr/bin/env bash
# line-pass.sh [--dry-run] - one short wake to ~/.himmel/state/line/chief-thread for every READY that waits; runs after each state feed.
# --answers runs a separate, explicit pass over answered questions. It sends only a pointer. Exit 9 when question rows are off.
# New row: one LINE. Oldest woken 15 min ago: one LINE STALE per 15 min. Off: ~/.himmel/state/cp/off.line-pass. Exit 1: send or mark failed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
SEND="${LINE_PASS_SEND:-$ROOT/scripts/t3/t3-send.sh}"
DIR="${HOME:?}/.himmel/state/line"
MARK="$DIR/mark"
STALE_SECS=900

dry=0
case "${1:-}" in
    '') ;;
    --dry-run) dry=1 ;;
    --answers)
        [ "$#" -eq 1 ] || exit 2
        [ ! -e "$HOME/.himmel/state/cp/off.line-pass" ] || exit 0
        exec node --no-warnings "$ROOT/scripts/state/questions.mjs" deliver
        ;;
    *) echo "usage: line-pass.sh [--dry-run|--answers]" >&2; exit 2 ;;
esac

[ ! -e "$HOME/.himmel/state/cp/off.line-pass" ] || { echo "line-pass: off"; exit 0; }
command -v node >/dev/null 2>&1 || { echo "line-pass: no node, nothing read"; exit 0; }
out="$(node --no-warnings "$HERE/line-rows.mjs" waiting 2>&1)" || { echo "line-pass: nothing read: ${out##*$'\n'}"; exit 0; }

read -r _ now _ rows _ ms <<<"${out%%$'\n'*}"
old=""
[ ! -r "$MARK" ] || old="$(cat "$MARK")"
last_stale="$(awk '$1 == "stale" { print $2 }' <<<"$old")"

n=0 list="" oldest_ready="" oldest_woke="" fresh=0 newest=0 marks=""
while read -r id pr ready; do
    [ -n "$id" ] || continue
    n=$((n + 1))
    list="$list #$pr"
    woke=""
    case $'\n'"$old"$'\n' in
        *$'\n'"woke $id "*) woke="${old##*"woke $id "}"; woke="${woke%%$'\n'*}" ;;
    esac
    if [ -z "$oldest_ready" ]; then oldest_ready="$ready"; oldest_woke="$woke"; fi
    if [ -z "$woke" ]; then
        fresh=1
        [ "$id" -le "$newest" ] || newest="$id"
        marks="${marks}woke $id $now"$'\n'
    else
        marks="${marks}woke $id $woke"$'\n'
    fi
done <<<"$(tail -n +2 <<<"$out")"

report() { echo "line-pass: ms=$ms rows=$rows waiting=$n sends=$1${2:+ ($2)}"; }
save() {
    local body="$marks${last_stale:+stale $last_stale}"
    body="${body%$'\n'}"
    [ "$dry" -eq 0 ] || return 0
    [ -n "$body" ] || [ -e "$MARK" ] || return 0
    [ "$body" != "$old" ] || return 0
    if ! { mkdir -p "$DIR" && printf '%s\n' "$body" > "$MARK.$$" && mv -f "$MARK.$$" "$MARK"; }; then
        rm -f "$MARK.$$"
        echo "line-pass: cannot write $MARK" >&2
        return 1
    fi
}

msg="" key=""
if [ "$n" -gt 0 ]; then
    msg="$n READY unsigned:$list, oldest $(((now - oldest_ready) / 60)) min"
    if [ "$fresh" -eq 1 ]; then
        msg="LINE $msg"; key="line-wake-$newest"
    elif [ $((now - ${oldest_woke:-$now})) -ge "$STALE_SECS" ] && [ $((now - ${last_stale:-0})) -ge "$STALE_SECS" ]; then
        msg="LINE STALE $msg"; key="line-stale-$((now / STALE_SECS))"; last_stale="$now"
    fi
fi

if [ -z "$key" ]; then
    [ "$n" -gt 0 ] || last_stale=""
    save || exit 1
    report 0
    exit 0
fi

tid=""
[ ! -r "$DIR/chief-thread" ] || read -r tid < "$DIR/chief-thread"
[ -n "$tid" ] || { report 0 "no chief thread"; exit 0; }
if [ "$dry" -eq 1 ]; then
    report 0 "dry run, would send: $msg"
    exit 0
fi
if ! sent="$(printf '%s\n' "$msg" | bash "$SEND" --idempotency-key "$key" "$tid" - 2>&1)"; then
    report 0 "send failed: ${sent##*$'\n'}"
    exit 1
fi
save || exit 1
report 1
