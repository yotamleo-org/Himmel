#!/usr/bin/env bash
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
exec bash "$here/../restart-telegram-bridge.sh" "$@"
