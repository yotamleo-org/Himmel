#!/usr/bin/env bash
# marketplace/plugins/obsidian-triage/tools/ensure-deps.sh — dependency preflight for
# this tools/ directory (a git-derived copy, e.g. the plugin cache, has no node_modules).
set -u -o pipefail

TOOLS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MARKER="$TOOLS_DIR/node_modules/js-yaml/package.json"

if [ -f "$MARKER" ]; then
  exit 0
fi

echo "ensure-deps: js-yaml not found under $TOOLS_DIR/node_modules - installing..." >&2

if ! command -v npm >/dev/null 2>&1; then
  echo "ensure-deps: FAILED - npm not on PATH, cannot install tool deps." >&2
  echo "  Remediation: install Node.js (bundles npm), then re-run, or by hand:" >&2
  echo "    (cd \"$TOOLS_DIR\" && PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm install --no-audit --no-fund)" >&2
  exit 1
fi

LOCK_DIR="$TOOLS_DIR/.ensure-deps.lock"
_locked=0
_waited=0
while [ "$_waited" -lt 120 ]; do
  # prim-ok: the plugin installs without scripts/lib, so prim.sh is absent; the wait is bounded (120 s) and the lock spans the rest of the script, which with_lock does not
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    _locked=1
    trap 'rmdir "$LOCK_DIR" 2>/dev/null' EXIT
    break
  fi
  if [ -f "$MARKER" ]; then exit 0; fi
  sleep 1
  _waited=$((_waited + 1))
done
if [ "$_locked" -ne 1 ]; then
  echo "ensure-deps: FAILED - could not acquire the install lock at $LOCK_DIR after 120s." >&2
  echo "  Remediation: if no npm install is running, remove the stale lock and retry:" >&2
  echo "    rmdir \"$LOCK_DIR\"" >&2
  exit 1
fi
if [ -f "$MARKER" ]; then exit 0; fi

if ! ( cd "$TOOLS_DIR" && PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm install --no-audit --no-fund ); then
  echo "ensure-deps: FAILED - npm install did not complete in $TOOLS_DIR." >&2
  echo "  Remediation: check network/npm-registry access, then retry:" >&2
  echo "    (cd \"$TOOLS_DIR\" && PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm install)" >&2
  exit 1
fi

if [ ! -f "$MARKER" ]; then
  echo "ensure-deps: FAILED - npm install reported success but js-yaml is still missing." >&2
  echo "  Remediation: inspect $TOOLS_DIR/package.json and retry manually." >&2
  exit 1
fi

echo "ensure-deps: js-yaml installed OK." >&2
exit 0
