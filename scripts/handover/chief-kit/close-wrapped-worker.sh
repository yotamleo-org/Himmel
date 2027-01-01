#!/usr/bin/env bash
# Usage: close-wrapped-worker.sh [--check] [--finished] [--chief | --fleet <manifest>] <worker-doc> | [--check] --sweep --fleet <manifest> | [--check] --reap-window <pid>
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
exec bash "$here/../close-wrapped-worker.sh" "$@"
