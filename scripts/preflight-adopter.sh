#!/usr/bin/env bash
# preflight-adopter.sh: check-only adopter preflight, run before adopt.sh (--help).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
HIMMEL_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
export HIMMEL_ROOT

STRICT=0
NO_VAULT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --strict) STRICT=1; shift ;;
    --no-vault) NO_VAULT=1; shift ;;
    -h|--help)
      cat <<'EOF'
preflight-adopter.sh: check-only adopter preflight. Run it before adopt.sh to see the
common fresh-machine gaps (uv/pipx, npm, unbuilt scripts/jira/dist) in one pass.
Programs that only some jobs want (ffmpeg, rg, fd, shellcheck, timeout) are named
with the command that installs them; they are no warning.
It fixes nothing and, without --strict, exits 0 even with warnings.

Usage:
  bash scripts/preflight-adopter.sh [--strict] [--no-vault]

  --strict    exit 1 on any warning
  --no-vault  skip the uv/pipx check, which only the luna vault's pre-commit
              install needs
EOF
      exit 0
      ;;
    *) echo "ERROR: unknown flag: $1" >&2; exit 2 ;;
  esac
done

# shellcheck source=lib/preflight-adopter.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/preflight-adopter.sh"

echo "==> himmel adopter preflight (check-only)"

warns=0
if [ "$NO_VAULT" -eq 0 ]; then
  preflight_check_uv_pipx     || warns=$((warns + 1))
fi
preflight_check_npm_invocable || warns=$((warns + 1))
preflight_check_jira_dist     || warns=$((warns + 1))
# shellcheck source=setup/ensure-tools.sh
# shellcheck disable=SC1091
( . "$SCRIPT_DIR/setup/ensure-tools.sh"; ensure_name_wanted ffmpeg rg fd shellcheck timeout )

if [ "$warns" -gt 0 ]; then
  echo "──── $warns warning(s). adopt.sh will warn on these too."
  echo "──── Re-run with --strict to exit non-zero on any warning."
else
  echo "──── preflight clean (0 warnings)."
fi

if [ "$STRICT" -eq 1 ] && [ "$warns" -gt 0 ]; then
  exit 1
fi
exit 0
