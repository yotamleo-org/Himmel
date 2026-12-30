#!/usr/bin/env bash
# enrich-queue-alert.sh <vault> — alert once when the clip enrichment queue (the
# notes doctor check C136 counts) has not fallen for three nights; a fall clears it.
set -u

_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
vault="${1:?usage: enrich-queue-alert.sh <vault>}"
[ -d "$vault/Clippings" ] || { echo "[enrich-queue] no Clippings directory, nothing counted"; exit 0; }
# shellcheck source=../lib/doctor-luna-checks.sh
. "$_here/../lib/doctor-luna-checks.sh" || exit 1

rows="$(_luna_pending_scan "$vault")"
count=0 threads=0 media=0
while IFS=$'\t' read -r f kind _; do
    [ -n "$f" ] || continue
    count=$((count + 1))
    case "$kind" in *t*) threads=$((threads + 1)) ;; esac
    case "$kind" in *m*) media=$((media + 1)) ;; esac
done <<EOF_ROWS
$rows
EOF_ROWS

state="$(_luna_state_dir)/enrich-queue-nights"
today="${ENRICH_QUEUE_TODAY:-$(date +%F)}"
prev="" nights=0 day=""
[ -r "$state" ] && read -r prev nights day < "$state"
case "$prev" in ''|*[!0-9]*) prev="" nights=0 day="" ;; esac
case "$nights" in ''|*[!0-9]*) nights=0 ;; esac
a_clip_is_unreadable() {
    grep -rqF --include='*.md' -e '__no_clip_holds_this__' "$vault/Clippings" 2>/dev/null
    [ $? -gt 1 ]
}
if [ -n "$prev" ] && [ "$count" -lt "$prev" ] && a_clip_is_unreadable; then
    echo "[enrich-queue] a clip could not be read, $count seen; still counted as $prev"
    count=$prev
fi
if [ "$day" = "$today" ]; then
    echo "[enrich-queue] $count pending, already counted tonight"
    exit 0
fi
if [ "$count" = 0 ] || { [ -n "$prev" ] && [ "$count" -lt "$prev" ]; }; then
    nights=0
    bash "$_here/cadence-alert.sh" clear pipeline-harvest-enrich-queue
elif [ -n "$prev" ]; then
    nights=$((nights + 1))
fi
if ! { mkdir -p "$(dirname "$state")" && printf '%s %s %s\n' "$count" "$nights" "$today" > "$state.$$" && mv -f "$state.$$" "$state"; }; then
    echo "[enrich-queue] could not write $state" >&2
    exit 1
fi
echo "[enrich-queue] $count pending (thread $threads, media $media), $nights night(s) without a fall"
if [ "$nights" -ge 3 ]; then
    cause="$count clips still pending, none fewer for $nights nights: $threads wait for a thread, $media for media"
    bash "$_here/cadence-alert.sh" fail pipeline-harvest-enrich-queue queue-not-falling "$state" "$cause" \
        "read the nightly-threads and X-MEDIA-ENRICH lines in pipeline-harvest.log"
fi
