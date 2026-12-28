#!/usr/bin/env bash
# Gate regression: bot.pid (and the stale-kill) must fire ONLY when
# TELEGRAM_OWN_POLLER=1. A non-owner session must not write bot.pid, so it
# can never steal the single getUpdates slot from the owner.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v bun >/dev/null || { echo "SKIP: bun not on PATH"; exit 0; }

SERVER_DIR="$HERE"
if [ ! -d "$HERE/node_modules" ]; then
  SERVER_DIR="$(mktemp -d "${TMPDIR:-/tmp}/poller-gate-deps.XXXXXX")" || { echo "FAIL: mktemp"; exit 1; }
  trap 'rm -rf "$SERVER_DIR"' EXIT
  cp "$HERE/server.ts" "$HERE/package.json" "$HERE/bun.lock" "$SERVER_DIR/"
  if ! out="$( cd "$SERVER_DIR" && bun install --frozen-lockfile --no-summary 2>&1 )"; then
    # shellcheck source=../../../../scripts/lib/tests/suite-refuse.sh
    # shellcheck disable=SC1091
    . "$HERE/../../../scripts/lib/tests/suite-refuse.sh"
    printf '%s\n' "$out" | tail -n 20
    # shellcheck disable=SC2329
    fetch_was_reachable() { ! grep -qE 'ConnectionRefused|ConnectionClosed|FailedToOpenSocket|DNSResolveFailed|ENOTFOUND|EAI_AGAIN|ENETUNREACH|cannot write files to cache directory.*EROFS' <<<"$out" || grep -q 'frozen' <<<"$out"; }
    if suite_lacks "whole suite: needs the plugin's packages, which bun install fetches from the network" fetch_was_reachable; then exit 0; fi
    echo "FAIL: bun install of the plugin deps failed"
    exit 1
  fi
fi

export HTTPS_PROXY="http://127.0.0.1:9" HTTP_PROXY="http://127.0.0.1:9" ALL_PROXY="http://127.0.0.1:9"
export https_proxy="$HTTPS_PROXY" http_proxy="$HTTP_PROXY" all_proxy="$ALL_PROXY"
unset NO_PROXY no_proxy

run_case() {
  local own="$1" tmp pid before after
  tmp="$(mktemp -d)"
  TELEGRAM_STATE_DIR="$tmp" TELEGRAM_BOT_TOKEN="123:DUMMY" \
    TELEGRAM_OWN_POLLER="$own" bun "$SERVER_DIR/server.ts" < <(sleep 5) >/dev/null 2>&1 &
  pid=$!
  sleep 2
  kill -0 "$pid" 2>/dev/null || { echo "DEAD/DEAD"; rm -rf "$tmp"; return; }
  if [ -f "$tmp/bot.pid" ]; then before="PID_WRITTEN"; else before="NO_PID"; fi
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  if [ -f "$tmp/bot.pid" ]; then after="LEFT"; else after="REMOVED"; fi
  rm -rf "$tmp"
  echo "$before/$after"
}

reap_case() {
  local tmp a b verdict
  tmp="$(mktemp -d)"
  TELEGRAM_STATE_DIR="$tmp" TELEGRAM_BOT_TOKEN="123:DUMMY" \
    TELEGRAM_OWN_POLLER=1 bun "$SERVER_DIR/server.ts" < <(sleep 25 & echo $! > "$tmp/a.stdin"; wait) >/dev/null 2>&1 &
  a=$!
  sleep 3
  TELEGRAM_STATE_DIR="$tmp" TELEGRAM_BOT_TOKEN="123:DUMMY" \
    TELEGRAM_OWN_POLLER=1 bun "$SERVER_DIR/server.ts" < <(sleep 25 & echo $! > "$tmp/b.stdin"; wait) >/dev/null 2>&1 &
  b=$!
  sleep 4
  if ! kill -0 "$b" 2>/dev/null; then verdict="B_DEAD"
  elif kill -0 "$a" 2>/dev/null; then verdict="ALIVE"
  else verdict="REAPED"; fi
  kill "$a" "$b" 2>/dev/null || true
  kill "$(cat "$tmp/a.stdin" 2>/dev/null)" "$(cat "$tmp/b.stdin" 2>/dev/null)" 2>/dev/null || true
  wait "$a" "$b" 2>/dev/null || true
  rm -rf "$tmp"
  echo "$verdict"
}

owner="$(run_case 1)"
nonowner="$(run_case '')"
reaped="$(reap_case)"

fail=0
[ "$owner" = "PID_WRITTEN/REMOVED" ] || { echo "FAIL: owner (OWN_POLLER=1) must write bot.pid and remove it on shutdown (got $owner)"; fail=1; }
[ "$nonowner" = "NO_PID/REMOVED" ]   || { echo "FAIL: non-owner (OWN_POLLER unset) wrote bot.pid (got $nonowner) — would steal the slot"; fail=1; }
[ "$reaped" = "REAPED" ]     || { echo "FAIL: a second owner did NOT reap the stale poller (got $reaped) — two live getUpdates consumers"; fail=1; }
[ "$fail" -eq 0 ] && echo "PASS: poller gate writes bot.pid only for the owner, and a second owner reaps the first"
exit "$fail"
