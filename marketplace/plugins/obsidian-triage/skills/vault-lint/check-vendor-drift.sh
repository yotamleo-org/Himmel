#!/usr/bin/env bash
# check-vendor-drift.sh - tells whether upstream wiki-lint changed since vault-lint was forked from it.
set -euo pipefail

case "${1:-}" in
  -h|--help)
    cat <<'EOF'
check-vendor-drift.sh - tells whether upstream wiki-lint changed since vault-lint was forked from it.

Usage:
  check-vendor-drift.sh            report drift on stderr, exit 0
  check-vendor-drift.sh --strict   exit 1 on drift

If the upstream plugin is not installed on this computer, or a file to compare is
missing, the check is skipped with exit 0, also with --strict. Needs python. If python is missing or a JSON
file it reads is malformed, the check stops with an error code, also without
--strict.
EOF
    exit 0 ;;
esac

STRICT=0
if [ "${1:-}" = "--strict" ]; then
  STRICT=1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
UPSTREAM_JSON="$SCRIPT_DIR/UPSTREAM.json"

if [ ! -f "$UPSTREAM_JSON" ]; then
  echo "vault-lint drift-check: UPSTREAM.json not found at $UPSTREAM_JSON — skipping" >&2
  exit 0
fi

CO="$HOME/.claude/plugins/cache/claude-obsidian-marketplace/claude-obsidian"
INSTALLED_VERSION=""
INSTALLED_PLUGINS="$HOME/.claude/plugins/installed_plugins.json"
if [ -f "$INSTALLED_PLUGINS" ]; then
  INSTALLED_VERSION="$(python -c "
import json, sys
rows = json.load(open(sys.argv[1])).get('plugins', {}).get('claude-obsidian@himmel', [])
record = next((r for r in rows if r.get('scope') == 'user'), rows[0] if rows else {})
print(record.get('version', ''))
" "$INSTALLED_PLUGINS")"
fi
HIMMEL_CACHE="$HOME/.claude/plugins/cache/himmel/claude-obsidian"
if [ -n "$INSTALLED_VERSION" ] && [ -d "$HIMMEL_CACHE/$INSTALLED_VERSION" ]; then
  CO="$HIMMEL_CACHE"
else
  INSTALLED_VERSION=""
fi
if [ ! -d "$CO" ]; then
  echo "vault-lint drift-check: upstream cache not installed locally ($CO) — skipping" >&2
  exit 0
fi

SKILL_PATH=""
AGENT_PATH=""
for vdir in "$CO"/*/; do
  if [ -n "$INSTALLED_VERSION" ] && [ "${vdir%/}" != "$CO/$INSTALLED_VERSION" ]; then
    continue
  fi
  if [ -f "${vdir}skills/wiki-lint/SKILL.md" ]; then
    SKILL_PATH="${vdir}skills/wiki-lint/SKILL.md"
  fi
  if [ -f "${vdir}agents/wiki-lint.md" ]; then
    AGENT_PATH="${vdir}agents/wiki-lint.md"
  fi
done

if [ -z "$SKILL_PATH" ] || [ -z "$AGENT_PATH" ]; then
  echo "vault-lint drift-check: wiki-lint files not found in cache — skipping" >&2
  exit 0
fi

sha256_of() {
  python -c "import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())" "$1"
}

WANT_SKILL="$(python -c "import json,sys; d=json.load(open(sys.argv[1])); print(next(f['sha256'] for f in d['files'] if 'SKILL.md' in f['path']))" "$UPSTREAM_JSON")"
WANT_AGENT="$(python -c "import json,sys; d=json.load(open(sys.argv[1])); print(next(f['sha256'] for f in d['files'] if 'wiki-lint.md' in f['path']))" "$UPSTREAM_JSON")"

GOT_SKILL="$(sha256_of "$SKILL_PATH")"
GOT_AGENT="$(sha256_of "$AGENT_PATH")"

DRIFT=0
SKILL_DRIFT=0
AGENT_DRIFT=0
if [ "$GOT_SKILL" != "$WANT_SKILL" ]; then DRIFT=1; SKILL_DRIFT=1; fi
if [ "$GOT_AGENT" != "$WANT_AGENT" ]; then DRIFT=1; AGENT_DRIFT=1; fi
if [ "$DRIFT" -eq 1 ]; then
  echo "vault-lint: upstream wiki-lint changed since fork — review for new checks" >&2
  if [ "$SKILL_DRIFT" -eq 1 ]; then
    echo "  skills/wiki-lint/SKILL.md: want=$WANT_SKILL got=$GOT_SKILL" >&2
  fi
  if [ "$AGENT_DRIFT" -eq 1 ]; then
    echo "  agents/wiki-lint.md: want=$WANT_AGENT got=$GOT_AGENT" >&2
  fi
fi

if [ "$DRIFT" -eq 0 ]; then
  echo "vault-lint drift-check: in sync with upstream wiki-lint"
  exit 0
fi

if [ "$STRICT" -eq 1 ]; then
  exit 1
fi

exit 0
