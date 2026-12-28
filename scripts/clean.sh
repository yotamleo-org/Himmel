#!/usr/bin/env bash
# Forwards worktree.sh prune flags, including --only <path|branch>, --only-allow-unmerged, --dry-run and --verbose.
# Prune ignores --no-install and rejects --no-prune.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$SCRIPT_DIR/worktree.sh" prune "$@"
