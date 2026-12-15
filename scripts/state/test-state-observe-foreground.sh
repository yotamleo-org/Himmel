#!/usr/bin/env bash
# Promise: inside a systemd unit (INVOCATION_ID set) observe.sh, run the way tick.sh runs it under a 2 s group timeout, still finishes its ingest drain, outside the caller's process group and cgroup; outside a unit it still drains detached.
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

TREE="$W/tr\$ee"
mkdir -p "$TREE/scripts/state" "$W/home" "$W/db/spool" "$W/shim"
cp "$SRC" "$TREE/scripts/state/observe.sh"
cat >"$TREE/scripts/state/himmel-state.mjs" <<'JS'
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const w = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
fs.appendFileSync(`${w}/ingest.calls`, 'x');
const calls = fs.readFileSync(`${w}/ingest.calls`, 'utf8').length;
fs.appendFileSync(`${w}/ingest.seen`, fs.readdirSync(`${w}/db/spool`).filter((f) => f.endsWith('.obs')).map((f) => `${f}\n`).join(''));
if (calls === 1) {
  const stat = fs.readFileSync('/proc/self/stat', 'utf8').split(') ')[1].split(' ');
  fs.writeFileSync(`${w}/ingest.pgrp`, stat[2]);
  fs.writeFileSync(`${w}/ingest.cgroup`, fs.readFileSync('/proc/self/cgroup', 'utf8'));
  fs.writeFileSync(`${w}/ingest.env`, ['JIRA_PROJECT_KEY', 'TICKET_STATUS_STATE_DIR', 'HIMMEL_JIRA_MIRROR'].map((k) => `${k}=${process.env[k] ?? ''}`).join('\n'));
  await new Promise((r) => setTimeout(r, 3500));
}
if (calls >= 4) {
  for (const f of fs.readdirSync(`${w}/db/spool`)) if (f.endsWith('.obs')) fs.rmSync(`${w}/db/spool/${f}`, { recursive: true, force: true });
  fs.writeFileSync(`${w}/ingest.done`, '1');
}
JS
cat >"$W/shim/systemd-run" <<SHIM
#!/bin/sh
awk '{ sub(/^.*\\) /, ""); split(\$0, a, " "); print a[3] }' "/proc/\$PPID/stat" >"$W/caller.pgrp"
exit 1
SHIM
chmod 700 "$W/db" "$W/db/spool" "$W/shim/systemd-run"
printf '1 1\n' >"$W/db/active"
chmod 600 "$W/db/active"

tick_shaped_observe() {
  rm -f "$W/ingest.pgrp" "$W/ingest.cgroup" "$W/ingest.env" "$W/ingest.done" "$W/ingest.calls" "$W/caller.pgrp"
  local mono
  mono="$(cut -d' ' -f1 /proc/uptime)"
  # shellcheck disable=SC2016
  env -u INVOCATION_ID ${1:+INVOCATION_ID="$1"} ${2:+PATH="$W/shim:$PATH"} HOME="$W/home" HIMMEL_TMP_ROOT="$base" HIMMEL_STATE_DB_DIR="$W/db" GH_REPO=o/n JIRA_PROJECT_KEY=HIM TICKET_STATUS_STATE_DIR="$W/tsdir" HIMMEL_JIRA_MIRROR="$W/mirror" \
    timeout -k 1 2 bash -c 'exec bash "$1/scripts/state/observe.sh" --repo-dir "$2" --read-ok 1 --limit 200 --tick-elapsed 1 --mono0 "$3"' _ "$TREE" "$W" "$mono" </dev/null >/dev/null 2>&1
}
wait_done() {
  local n=0
  until [ -e "$W/ingest.done" ] || [ "$n" -ge 150 ]; do
    sleep 0.1
    n=$((n + 1))
  done
  [ -e "$W/ingest.done" ]
}
my_pgrp="$(awk '{ sub(/^.*\) /, ""); split($0, a, " "); print a[3] }' /proc/self/stat)"
my_cgroup="$(cat /proc/self/cgroup)"
have_user_manager=0
systemctl --user show-environment >/dev/null 2>&1 && have_user_manager=1

echo "# unit, tick-shaped 2 s timeout"
tick_shaped_observe test
rc=$?
if [ "$rc" -eq 0 ]; then ok "unit: observe.sh returned before the 2 s timeout"; else bad "unit: observe.sh exited $rc"; fi
if wait_done; then ok "unit: the drain finished after the 2 s group timeout"; else bad "unit: the drain did not finish after the 2 s group timeout"; fi
if [ "$(wc -c <"$W/ingest.calls")" -eq 4 ]; then ok "unit: the wrapper relaunched the drain until the spool was empty"; else bad "unit: the wrapper ran ingest $(wc -c <"$W/ingest.calls") times, not 4"; fi
if [ -s "$W/ingest.pgrp" ] && [ "$(cat "$W/ingest.pgrp")" != "$my_pgrp" ]; then ok "unit: the drain ran outside the caller's process group"; else bad "unit: the drain shared the caller's process group"; fi
if [ "$have_user_manager" = 1 ]; then
  if [ -s "$W/ingest.cgroup" ] && [ "$(cat "$W/ingest.cgroup")" != "$my_cgroup" ]; then ok "unit: the drain ran outside the caller's cgroup"; else bad "unit: the drain shared the caller's cgroup"; fi
else
  echo "ok - unit: no user systemd manager here; the fallback case below covers this host"
fi

echo "# unit, systemd-run --user failing"
tick_shaped_observe test shim
rc=$?
if [ "$rc" -eq 0 ]; then ok "fallback: observe.sh returned before the 2 s timeout"; else bad "fallback: observe.sh exited $rc"; fi
if wait_done; then ok "fallback: the drain finished after the 2 s group timeout"; else bad "fallback: the drain did not finish after the 2 s group timeout"; fi
if [ -s "$W/ingest.pgrp" ] && [ -s "$W/caller.pgrp" ] && [ "$(cat "$W/ingest.pgrp")" != "$(cat "$W/caller.pgrp")" ]; then ok "fallback: the drain ran outside the observer's process group"; else bad "fallback: the drain shared the observer's process group"; fi

echo "# real oneshot unit teardown (KillMode=control-group)"
if [ "$have_user_manager" = 1 ]; then
  cat >"$W/oneshot.sh" <<'EOS'
#!/bin/bash
mono="$(cut -d' ' -f1 /proc/uptime)"
timeout -k 1 2 bash -c 'exec bash "$1/scripts/state/observe.sh" --repo-dir "$2" --read-ok 1 --limit 200 --tick-elapsed 1 --mono0 "$3"' _ "$OBS_TREE" "$OBS_W" "$mono" </dev/null >/dev/null 2>&1
EOS
  rm -f "$W/ingest.pgrp" "$W/ingest.cgroup" "$W/ingest.env" "$W/ingest.done" "$W/ingest.calls"
  systemd-run --user --wait --collect --quiet -p Type=oneshot -p KillMode=control-group --unit="himmel-obs-test-$$-$RANDOM" \
    --setenv=OBS_TREE="$TREE" --setenv=OBS_W="$W" --setenv=HOME="$W/home" --setenv=HIMMEL_TMP_ROOT="$base" \
    --setenv=HIMMEL_STATE_DB_DIR="$W/db" --setenv=GH_REPO=o/n --setenv=JIRA_PROJECT_KEY=HIM --setenv=TICKET_STATUS_STATE_DIR="$W/tsdir" --setenv=HIMMEL_JIRA_MIRROR="$W/mirror" --setenv=PATH="$PATH" bash "$W/oneshot.sh" >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then ok "teardown: the oneshot unit succeeded, so observe.sh returned before the 2 s timeout"; else bad "teardown: the oneshot unit exited $rc"; fi
  if wait_done; then ok "teardown: the drain finished after the oneshot unit was torn down"; else bad "teardown: the drain was killed by the oneshot unit's teardown"; fi
  want="$(printf 'JIRA_PROJECT_KEY=HIM\nTICKET_STATUS_STATE_DIR=%s\nHIMMEL_JIRA_MIRROR=%s' "$W/tsdir" "$W/mirror")"
  if [ "$(cat "$W/ingest.env" 2>/dev/null)" = "$want" ]; then ok "teardown: the unit-path ingest received the three Jira variables"; else bad "teardown: the unit-path ingest lost a Jira variable"; fi
  runs=0
  [ ! -e "$W/ingest.calls" ] || runs="$(wc -c <"$W/ingest.calls")"
  if [ "$runs" -eq 4 ]; then ok "teardown: ingest ran four times through an anchor path holding a dollar sign"; else bad "teardown: ingest did not run four times"; fi
else
  echo "skip - the teardown case needs a systemd user manager, and this host has none"
fi

echo "# systemd-run hangs past the caller bound: the staged observation is already durable and the next observer drains it"
mkdir -p "$W/hang"
printf '#!/bin/sh\nprintf entered >>"%s"\nsleep 30\n' "$W/hang.entered" >"$W/hang/systemd-run"
chmod 700 "$W/hang/systemd-run"
rm -f "$W/ingest.pgrp" "$W/ingest.cgroup" "$W/ingest.env" "$W/ingest.done" "$W/ingest.calls" "$W/ingest.seen" "$W/caller.pgrp" "$W/hang.entered"
rm -rf "$W/db/spool"/*
mono="$(cut -d' ' -f1 /proc/uptime)"
t0="$(date +%s%N)"
# shellcheck disable=SC2016
env -u INVOCATION_ID INVOCATION_ID=test PATH="$W/hang:$PATH" HOME="$W/home" HIMMEL_TMP_ROOT="$base" HIMMEL_STATE_DB_DIR="$W/db" GH_REPO=o/n JIRA_PROJECT_KEY=HIM TICKET_STATUS_STATE_DIR="$W/tsdir" HIMMEL_JIRA_MIRROR="$W/mirror" \
  timeout -k 1 2 bash -c 'exec bash "$1/scripts/state/observe.sh" --repo-dir "$2" --read-ok 1 --limit 200 --tick-elapsed 1 --mono0 "$3"' _ "$TREE" "$W" "$mono" </dev/null >/dev/null 2>&1
hang_rc=$?
t1="$(date +%s%N)"
if [ -s "$W/hang.entered" ]; then ok "hang: the observer reached the launcher before the bound fired"; else bad "hang: the observer never invoked the launcher"; fi
if [ "$hang_rc" -eq 124 ] || [ "$hang_rc" -eq 137 ]; then ok "hang: the 2 s bound ended the observer (exit $hang_rc)"; else bad "hang: the observer exited $hang_rc, not by the bound"; fi
if [ $(((t1 - t0) / 1000000)) -le 3500 ]; then ok "hang: the caller was released within 3.5 s"; else bad "hang: the caller took $(((t1 - t0) / 1000000)) ms"; fi
shopt -s nullglob
obs=("$W/db/spool"/*.obs); tmps=("$W/db/spool"/*.tmp)
shopt -u nullglob
if [ "${#obs[@]}" -eq 1 ] && [ "${#tmps[@]}" -eq 0 ]; then ok "hang: the observation sits in the spool as one finished entry, no half-written one"; else bad "hang: spool holds ${#obs[@]} entries and ${#tmps[@]} partial ones"; fi
staged_name="${obs[0]##*/}"
if [ -e "$W/ingest.calls" ]; then bad "hang: ingest ran although the launcher never returned"; else ok "hang: no ingest ran, so no ingest run was left open"; fi
tick_shaped_observe test shim
if wait_done; then ok "hang: the next observer's drain finished"; else bad "hang: the next observer's drain never finished"; fi
if [ -n "$staged_name" ] && grep -qxF -- "$staged_name" "$W/ingest.seen" 2>/dev/null; then ok "hang: the ingest was handed the very entry the killed observer staged ($staged_name)"; else bad "hang: the ingest never saw the staged entry $staged_name"; fi
shopt -s nullglob
left=("$W/db/spool"/*.obs "$W/db/spool"/*.tmp "$W/db/spool"/*.drop)
shopt -u nullglob
if [ "${#left[@]}" -eq 0 ]; then ok "hang: nothing is left in the spool and nothing was dropped"; else bad "hang: ${#left[@]} spool entries remain"; fi

echo "# no unit"
tick_shaped_observe ""
rc=$?
if [ "$rc" -eq 0 ]; then ok "no unit: observe.sh returned before the 2 s timeout"; else bad "no unit: observe.sh exited $rc"; fi
if [ -e "$W/ingest.done" ]; then bad "no unit: the drain ran in the foreground"; else ok "no unit: observe.sh returned before the drain finished"; fi
if wait_done; then ok "no unit: the detached drain still completed"; else bad "no unit: the detached drain never completed"; fi

if [ "$fails" -eq 0 ]; then echo "PASS"; else echo "$fails failed"; exit 1; fi
