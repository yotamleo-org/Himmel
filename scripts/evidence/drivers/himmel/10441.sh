#!/usr/bin/env bash
# verify: feature
# evidence: A bypass daemon started with --renew auto moves its lease end to seven days from now once it is inside the renew window, and one started with --renew tap does the same only after the operator's go code; each run writes a private expiry record naming the end and the renew form.
# not-shown: the remote-setup status text and the config-ui Remote setup tile that read this record, which their own suites cover; a real Telegram bridge, which the stand-in send script replaces
# mutate: scripts/station-ops/bypass-launchd.sh:1018
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src=scripts/station-ops/bypass-launchd.sh
[ -f "$src" ] || fail "$src is absent at this commit"
command -v jq > /dev/null 2>&1 || { echo "setup: jq is missing"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-10441.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private scratch dir
dpid=""
# shellcheck disable=SC2329 # run by the EXIT trap
cleanup() { [ -z "$dpid" ] || kill "$dpid" 2> /dev/null; rm -rf "$w"; }
trap cleanup EXIT
unset XDG_CONFIG_HOME XDG_CACHE_HOME CLAUDECODE
export HOME="$w/home"
mkdir -p "$HOME"

cat > "$w/send" <<'STUB'
#!/bin/bash
printf '%s\n' "$1" >> "$EV_DIR/sent"
STUB
cat > "$w/launcher" <<'STUB'
#!/bin/bash
exit 0
STUB
chmod +x "$w/send" "$w/launcher"

root=$PWD
repo="$w/repo"
mkdir -p "$repo/scripts/station-ops" "$repo/scripts/himmelctl/lib" "$repo/scripts/lanes"
cp "$root/$src" "$repo/$src"
cp "$root/scripts/himmelctl/lib/bypass-flags.json" "$repo/scripts/himmelctl/lib/"
cp "$root/scripts/lanes/routing-table.json" "$repo/scripts/lanes/"
[ ! -f "$root/scripts/station-ops/bypass-flag-tiers.tsv" ] || cp "$root/scripts/station-ops/bypass-flag-tiers.tsv" "$repo/scripts/station-ops/"
ln -s "$root/scripts/lib" "$repo/scripts/lib"
ln -s "$root/scripts/handover" "$repo/scripts/handover"
{ git -C "$repo" init -q && git -C "$repo" add -A && git -C "$repo" -c user.name=ev -c user.email=ev@invalid commit -q -m seed; } || { echo "setup: no seed repository"; exit 2; }

until_day=$(date -u -d '+3 days' +%F 2> /dev/null || date -u -v+3d +%F) # gnu-ok: BSD date fallback on the right
week=604800

start() {
    d="$w/$1"
    q="$d/bucket/bypass-queue"
    logf="$q/daemon.log" # t13b-ok: the log file the bypass system under test writes, this driver starts no service
    mkdir -p "$q" "$d/bridge" "$d/run"
    printf '{"allowFrom": ["4242"]}\n' > "$d/access.json"
    : > "$d/bridge/inbound.jsonl"
    : > "$d/sent"
    env EV_DIR="$d" BYPASSD_SEND="$w/send" BYPASSD_LAUNCHER="$w/launcher" BYPASSD_POLL=0.1 BYPASSD_SETTLE=0.5 \
        BYPASSD_RENEW_WINDOW=400000 BRIDGE_ROOT="$d/bridge" TELEGRAM_ACCESS_PATH="$d/access.json" XDG_RUNTIME_DIR="$d/run" \
        bash "$repo/$src" --bucket "$d/bucket" --until "$until_day" --renew "$2" > "$d/run.out" 2>&1 &
    dpid=$!
}
stop() { touch "$q/stop"; wait "$dpid" 2> /dev/null; dpid=""; }
waitfor() { local _; for _ in $(seq 100); do grep -qF -- "$2" "$1" 2> /dev/null && return 0; sleep 0.1; done; return 1; }
field() { sed -n "s/^$1=//p" "$q/.expiry" 2> /dev/null | head -n 1; }
in_week() { local now; now=$(date +%s); [ "${1:-0}" -le $((now + week)) ] && [ "${1:-0}" -ge $((now + week - 300)) ]; }
until_epoch() { date -u -d "$until_day 00:00:00" +%s 2> /dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' "$until_day 00:00:00" +%s; } # gnu-ok: BSD date fallback on the right

bad=""

echo "1. --renew auto, inside the renew window: the lease end moves to seven days from now"
start auto auto
waitfor "$logf" "RENEWED auto" || bad="$bad auto-never-renewed"
exp=$(field expires)
echo "   expires=${exp:-<none>} renew=$(field renew)"
in_week "$exp" || bad="$bad auto-end-not-seven-days"
[ "${exp:-0}" -gt "$(until_epoch)" ] || bad="$bad auto-end-not-later-than-until"
[ "$(field renew)" = auto ] || bad="$bad auto-form-not-recorded"
mode=$(stat -c %a "$q/.expiry" 2> /dev/null || stat -f %Lp "$q/.expiry" 2> /dev/null) # gnu-ok: BSD stat fallback on the right
[ "$mode" = 600 ] || bad="$bad expiry-not-private"
stop

echo "2. --renew tap: nothing renews before the operator's go, and the go renews"
start tap tap
waitfor "$d/sent" "renew away launches" || bad="$bad tap-never-asked"
code=$(sed -n 's/^go \([A-Z2-9]\{6\}\) .*renew.*$/\1/p' "$d/sent" | tail -n 1)
echo "   asked with a ${#code}-character code"
sleep 1
grep -q 'RENEWED' "$logf" 2> /dev/null && bad="$bad tap-renewed-before-go"
printf '{"from": 4242, "chat_id": 4242, "text": "go %s", "forwarded": false}\n' "$code" >> "$d/bridge/inbound.jsonl"
waitfor "$logf" "RENEWED tap" || bad="$bad tap-go-not-taken"
exp=$(field expires)
echo "   expires=${exp:-<none>} renew=$(field renew)"
in_week "$exp" || bad="$bad tap-end-not-seven-days"
[ "$(field renew)" = tap ] || bad="$bad tap-form-not-recorded"
stop

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
