#!/usr/bin/env bash
# Promise: inside a systemd unit (INVOCATION_ID set) observe.sh finishes its ingest drain before it exits and leaves no child; outside one it still drains detached.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$(uname -s)" != Linux ]; then
  echo "SKIP - observe.sh needs flock and /proc (Linux)"
  exit 0
fi
SRC="${OBSERVE_SRC:-$REPO/scripts/state/observe.sh}"
base="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
mkdir -p "$base" || exit 1
W="$(mktemp -d "$base/obs-fg.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }

mkdir -p "$W/tree/scripts/state" "$W/home" "$W/db/spool"
cp "$SRC" "$W/tree/scripts/state/observe.sh"
cat >"$W/tree/scripts/state/himmel-state.mjs" <<'JS'
import fs from 'node:fs';
const w = process.env.OBS_FG_W;
fs.writeFileSync(`${w}/ingest.pid`, String(process.pid));
await new Promise((r) => setTimeout(r, 1500));
for (const f of fs.readdirSync(`${w}/db/spool`)) if (f.endsWith('.obs')) fs.rmSync(`${w}/db/spool/${f}`, { recursive: true, force: true });
fs.writeFileSync(`${w}/ingest.done`, '1');
JS
chmod 700 "$W/db" "$W/db/spool"
printf '1 1\n' >"$W/db/active"
chmod 600 "$W/db/active"

run_observe() {
  rm -f "$W/ingest.pid" "$W/ingest.done"
  local mono
  mono="$(cut -d' ' -f1 /proc/uptime)"
  env -u INVOCATION_ID ${1:+INVOCATION_ID="$1"} HOME="$W/home" HIMMEL_TMP_ROOT="$base" HIMMEL_STATE_DB_DIR="$W/db" \
    OBS_FG_W="$W" GH_REPO=o/n \
    bash "$W/tree/scripts/state/observe.sh" --repo-dir "$W" --read-ok 1 --limit 200 --tick-elapsed 1 --mono0 "$mono" </dev/null >/dev/null 2>&1
}
alive() { [ -s "$W/ingest.pid" ] && kill -0 "$(cat "$W/ingest.pid")" 2>/dev/null; }

run_observe test
if [ -e "$W/ingest.done" ]; then ok "unit: the drain completed before observe.sh exited"; else bad "unit: the drain had not completed when observe.sh exited"; fi
sleep 0.5
if alive; then bad "unit: an ingest child survived observe.sh"; else ok "unit: no ingest child survived observe.sh"; fi

run_observe ""
if [ -e "$W/ingest.done" ]; then bad "no unit: the drain ran in the foreground"; else ok "no unit: observe.sh returned before the drain finished"; fi
n=0
until [ -e "$W/ingest.done" ] || [ "$n" -ge 100 ]; do
  sleep 0.1
  n=$((n + 1))
done
if [ -e "$W/ingest.done" ]; then ok "no unit: the detached drain still completed"; else bad "no unit: the detached drain never completed"; fi

if [ "$fails" -eq 0 ]; then echo "PASS"; else echo "$fails failed"; exit 1; fi
