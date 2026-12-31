#!/usr/bin/env bash
# testlib-config-isolation.sh — sourced by test suites that blank HANDOVER_DIR.
isolate_himmel_config() {
    [ -n "${1-}" ] || { echo "isolate_himmel_config: no directory given" >&2; return 1; }
    mkdir -p "$1/himmel-config" || return 1
    export HIMMEL_CONFIG_DIR="$1/himmel-config"
}
