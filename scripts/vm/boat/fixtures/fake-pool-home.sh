#!/usr/bin/env bash
# fake-pool-home.sh — sourced by the pool's proof scripts: writes a made-up home's pool settings under the given directory.
pool_settings() { mkdir -p "$1/.himmel/state" && cat >"$1/.himmel/config.json"; }
pool_barred() { mkdir -p "$1/.himmel/state" && echo "$2" >"$1/.himmel/state/never-boat"; }
