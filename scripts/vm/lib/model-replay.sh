#!/usr/bin/env bash
# model-replay.sh — record-once / replay-without-model for a model-driven check. Source it; bash 3.2 safe.
# Functions: replay_key <model> <input-file>..., replay_valid <cache-dir> <key>, replay_run <cache-dir> <key> <artifact> -- <cmd>...
# HIMMEL_REPLAY_MODE: auto (default) | record | replay-only; a recording replays only when its stored sha256 matches.

# shellcheck disable=SC2034  # REPLAY_MODE_USED / REPLAY_MODEL_CALLS are read by the sourcing caller
replay_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi
}

replay_key() {
  local model="$1" f
  shift
  for f in "$@"; do
    [ -r "$f" ] || { echo "model-replay: key input not readable: $f" >&2; return 2; }
  done
  local parts="model=$model" h
  for f in "$@"; do
    h="$(replay_sha256 < "$f")" && [ -n "$h" ] || { echo "model-replay: cannot hash key input: $f" >&2; return 2; }
    parts="$parts
sha=$h"
  done
  printf '%s\n' "$parts" | replay_sha256
}

replay_valid() {
  local slot="$1/$2"
  [ -s "$slot/artifact" ] && [ -r "$slot/artifact.sha256" ] \
    && [ "$(replay_sha256 < "$slot/artifact")" = "$(cat "$slot/artifact.sha256")" ]
}

replay_run() {
  local cache="$1" key="$2" art="$3" slot mode rc
  shift 3
  [ "${1:-}" = "--" ] && shift
  slot="$cache/$key"
  mode="${HIMMEL_REPLAY_MODE:-auto}"
  REPLAY_MODE_USED="" REPLAY_MODEL_CALLS=0
  case "$mode" in
    auto|record|replay-only) ;;
    *) echo "model-replay: HIMMEL_REPLAY_MODE='$mode' is not auto|record|replay-only; nothing spent" >&2; return 2 ;;
  esac

  if [ "$mode" != record ] && replay_valid "$cache" "$key"; then
    mkdir -p "$(dirname "$art")" && cp "$slot/artifact" "$art" || return 1
    REPLAY_MODE_USED=replay
    return 0
  fi
  if [ "$mode" = replay-only ]; then
    echo "model-replay: no valid recording for $key (replay-only); nothing spent" >&2
    return 4
  fi

  rm -f "$art"
  "$@"
  rc=$?
  REPLAY_MODEL_CALLS=1
  [ "$rc" -eq 0 ] || return "$rc"
  [ -s "$art" ] || { echo "model-replay: the record command wrote no artifact at $art" >&2; return 5; }
  mkdir -p "$slot" || return 1
  rm -f "$slot/artifact.sha256"
  local stage_a stage_s
  stage_a=$(mktemp "$slot/artifact.XXXXXX") || return 1
  stage_s=$(mktemp "$slot/artifact.sha256.XXXXXX") || { rm -f "$stage_a"; return 1; }
  if cp "$art" "$stage_a" && replay_sha256 < "$stage_a" > "$stage_s" \
    && mv "$stage_a" "$slot/artifact" && mv "$stage_s" "$slot/artifact.sha256"; then
    :
  else
    rm -f "$stage_a" "$stage_s"
    return 1
  fi
  REPLAY_MODE_USED=record
  return 0
}
