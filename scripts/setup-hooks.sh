#!/usr/bin/env bash
set -e

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

[ "$#" -eq 0 ] || { echo "setup-hooks: unknown arg: $1" >&2; exit 2; }

if command -v python3 >/dev/null 2>&1; then
  PYTHON=python3
elif command -v python >/dev/null 2>&1; then
  PYTHON=python
else
  echo "ERROR: python/python3 not found. Install Python 3.10+ first." >&2
  exit 1
fi

echo "==> Installing pre-commit..."
$PYTHON -m pip install pre-commit --quiet

echo "==> Installing git hooks..."
$PYTHON -m pre_commit install
$PYTHON -m pre_commit install --hook-type pre-push
if ! bash "$SCRIPT_DIR/hooks/install-cr-pre-push-legacy.sh"; then
  echo "  WARNING: CR pre-push legacy hook not installed (see above). Setup continues; the push-time self-heal retries this install on first push." >&2
fi
$PYTHON -m pre_commit install --hook-type commit-msg
if ! bash "$SCRIPT_DIR/hooks/install-main-ref-transaction.sh"; then
  echo "  WARNING: main-branch reference-transaction guard not installed (see above). Setup continues." >&2
fi
if ! bash "$SCRIPT_DIR/hooks/install-worktree-owner-hook.sh"; then
  echo "  WARNING: worktree owner hook not installed (see above). Setup continues; new worktrees get no owner record." >&2
fi

echo "==> Done. Run '$PYTHON -m pre_commit run --all-files' to validate all hooks now."
