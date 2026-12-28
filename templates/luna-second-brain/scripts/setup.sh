#!/usr/bin/env bash
# New-machine setup for the luna-brain repo. Run once after cloning: bash scripts/setup.sh [--medical]
# --medical (alias --salus) also applies the salus medical-vault overlay; see _profiles/salus/README.md.
set -e

trap 'echo "setup interrupted by signal" >&2; exit 130' INT TERM

MEDICAL=0
for _arg in "$@"; do
  case "$_arg" in
    --medical|--salus) MEDICAL=1 ;;
    *) echo "setup: unknown arg '$_arg' (supported: --medical)" >&2; exit 2 ;;
  esac
done

TEMPLATE_CLAUDE_BLOB=1f6f2b22ee7ac91998b27e26a446fb6d09ee3b90
seed_template_base() {
  [ -f _CLAUDE.md ] && [ ! -f .vault-template.base/_CLAUDE.md ] || return 0
  mkdir -p .vault-template.base
  cp _CLAUDE.md ".vault-template.base/_CLAUDE.md.new.$$"
  if [ "$(git hash-object --no-filters ".vault-template.base/_CLAUDE.md.new.$$" 2>/dev/null)" = "$TEMPLATE_CLAUDE_BLOB" ]; then
    mv ".vault-template.base/_CLAUDE.md.new.$$" .vault-template.base/_CLAUDE.md
  else
    rm -f ".vault-template.base/_CLAUDE.md.new.$$"
    rmdir .vault-template.base 2>/dev/null || true
    echo "[0/6] _CLAUDE.md differs from the template's: no merge base recorded, so an upgrade keeps your text."
  fi
}

if git rev-parse --show-toplevel >/dev/null 2>&1; then
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  cd "$REPO_ROOT"
  git rev-parse -q --verify HEAD >/dev/null 2>&1 || seed_template_base
  if [ -n "$(git remote)" ]; then
    :
  elif [ ! -f "$REPO_ROOT/.single-writer" ]; then
    touch "$REPO_ROOT/.single-writer"
    echo "[0/6] Local-only vault: created .single-writer (commits/pushes go to main by design)."
  fi
else
  REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  cd "$REPO_ROOT"
  git init -b main >/dev/null 2>&1 || { git init >/dev/null 2>&1 && git symbolic-ref HEAD refs/heads/main; }
  seed_template_base
  git add .gitignore 2>/dev/null || true
  for _p in .env.example .gitattributes .pre-commit-config.yaml .vault-template.json \
            README.md _CLAUDE.md CLAUDE.md AGENTS.md index.md log.md scripts marketplace docs _Templates \
            00-Inbox 10-Projects 20-Areas 30-Resources 40-Archive 50-Journal 60-Maps; do
    [ -e "$REPO_ROOT/$_p" ] && git add "$_p"
  done
  if [ -d "$REPO_ROOT/.obsidian" ]; then
    git add -- .obsidian ':(exclude).obsidian/plugins/*/data.json' \
      || echo "[0/6] WARNING: could not stage .obsidian into the scaffold commit." >&2
  fi
  touch "$REPO_ROOT/.single-writer"
  if git commit -q -m "chore: initial luna-brain scaffold" >/dev/null 2>&1; then
    echo "[0/6] Initialized git repo (main) + committed scaffold; created .single-writer marker."
  else
    echo "[0/6] Initialized git repo (main) + created .single-writer, but the scaffold commit did NOT land" >&2
    echo "      (git user.name/email unset, or a hook blocked it). The scaffold is still staged." >&2
    echo "      Set a git identity before enabling autosync. SKIP= is needed because the" >&2
    echo "      scaffold holds PR-lane paths and this first commit belongs on main." >&2
    echo "      Then run: SKIP=pr-lane-isolation git commit -m \"chore: initial luna-brain scaffold\"" >&2
  fi
fi

mkdir -p "$HOME/.local/bin"
export PATH="$HOME/.local/bin:$PATH"

echo "==> luna-brain setup"
echo ""

echo "[1/6] Verifying foundational tools on PATH..."
_missing=()
for _tool in bash git python3; do
  if ! command -v "$_tool" >/dev/null 2>&1; then
    _missing+=("$_tool")
  fi
done

if [ "${#_missing[@]}" -gt 0 ]; then
  echo "ERROR: missing required tools: ${_missing[*]}" >&2
  echo "  Install hints:" >&2
  for _tool in "${_missing[@]}"; do
    case "$_tool" in
      bash)    echo "    bash      — brew install bash (macOS) | already-default (Linux/GitBash)" >&2 ;;
      git)     echo "    git       — https://git-scm.com (includes Git Bash on Windows)" >&2 ;;
      python3) echo "    python3   — 3.10+; system python on most distros, brew install python on macOS" >&2 ;;
    esac
  done
  exit 1
fi
echo "  All foundational tools present."

if ! command -v pre-commit >/dev/null 2>&1 \
  && ! command -v uv >/dev/null 2>&1 \
  && ! command -v pipx >/dev/null 2>&1; then
  echo "ERROR: need uv or pipx to install pre-commit (PEP 668 blocks raw pip on most 2025+ distros)." >&2
  echo "  Install uv: curl -LsSf https://astral.sh/uv/install.sh | sh" >&2
  exit 1
fi
echo "  uv/pipx available for pre-commit install."
echo ""

echo "[2/6] Resolving USER_SLUG..."
_user_slug_manual=0
_slug_rc=0
_resolved_slug=$(bash "$REPO_ROOT/scripts/lib/check-user-slug.sh") || _slug_rc=$?
if [ "$_slug_rc" -eq 0 ]; then
  export USER_SLUG="$_resolved_slug"
else
  _user_slug_manual=1
  if [ "$_slug_rc" -ne 3 ]; then
    echo "  WARNING: check-user-slug.sh exited rc=$_slug_rc (expected 0 or 3); treating USER_SLUG as unresolved." >&2
  fi
fi
echo ""

echo "[3/6] Installing pre-commit..."
if command -v pre-commit >/dev/null 2>&1; then
  echo "  pre-commit already on PATH — skipping install"
elif command -v uv >/dev/null 2>&1; then
  uv tool install pre-commit --quiet
elif command -v pipx >/dev/null 2>&1; then
  pipx install pre-commit
else
  echo "ERROR: need uv or pipx to install pre-commit (PEP 668 blocks raw pip on most 2025+ distros)." >&2
  echo "  Install uv: curl -LsSf https://astral.sh/uv/install.sh | sh" >&2
  exit 1
fi

echo "[4/6] Installing git hooks (pre-commit, pre-push, commit-msg)..."
bash "$REPO_ROOT/scripts/hooks/install-nostash-hooks.sh"
pre-commit install --hook-type pre-push

echo "[5/6] Checking .env..."
if [ ! -f ".env" ]; then
  if [ -f ".env.example" ]; then
    cp .env.example .env
    echo "  Created .env from .env.example — edit if you want to override defaults."
  else
    echo "  No .env.example found — skipping"
  fi
else
  echo "  .env already exists — skipping"
fi

echo "[6/6] Handover root + vault sanity..."
# shellcheck source=lib/handover-path.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/handover-path.sh"
_mode=$(handover_mode)
if _root=$(handover_root_ensure); then
  echo "  Handover mode: $_mode  root: $_root"
else
  echo "  WARNING: handover root unresolvable (HANDOVER_DIR set to a missing path?)." >&2
  echo "  Unset HANDOVER_DIR or point it at an existing directory." >&2
fi

_missing_dirs=()
for _d in 00-Inbox 10-Projects 20-Areas 30-Resources 40-Archive 50-Journal 60-Maps _Templates; do
  if [ ! -d "$REPO_ROOT/$_d" ]; then
    _missing_dirs+=("$_d")
  fi
done
if [ "${#_missing_dirs[@]}" -gt 0 ]; then
  echo "  WARNING: vault PARA dirs missing: ${_missing_dirs[*]}" >&2
  echo "  Re-clone or re-create the scaffold before using vault commands." >&2
else
  echo "  Vault PARA dirs present."
fi

if [ "$MEDICAL" -eq 1 ]; then
  echo "[7/7] Applying salus medical-vault overlay..."
  # shellcheck source=lib/salus-overlay.sh
  # shellcheck disable=SC1091
  . "$REPO_ROOT/scripts/lib/salus-overlay.sh"
  if apply_salus_overlay "$REPO_ROOT"; then
    echo "  salus overlay applied (medic skill + egress floor + skin scaffolds + .salus-profile)."
  else
    echo "  ERROR: salus overlay not found — is this the luna template?" >&2
    exit 1
  fi
fi

echo ""
echo "Setup complete."
echo ""
if [ "$_user_slug_manual" -eq 1 ]; then
  echo "STILL MANUAL: USER_SLUG did not resolve (see [2/6] above)."
  echo "  Handover bucket paths and scratch dir names stay un-derivable until you"
  echo "  set USER_SLUG (env or .env) or a git identity (git config --global"
  echo "  user.name) — no re-run of setup is needed once you do."
  echo ""
fi
echo "Next steps:"
echo "  1. (optional) Edit .env to override USER_SLUG / HANDOVER_DIR defaults."
echo "  2. pre-commit run --all-files     # verify all hooks green"
echo ""
echo "Session capture (end-session-wiki):"
echo "  Claude Code can auto-capture each session into THIS vault. Configure it"
echo "  in each CODE repo whose sessions you want captured here — easiest via:"
echo ""
echo "       /end-session-wiki-setup        # run from the code repo; writes the config"
echo ""
echo "  Target precedence (first match wins): per-repo vault_path (abs path) >"
echo "  per-repo vault NAME (distributable; ~/.claude/luna-vaults.json or the"
echo "  ~/Documents/<name> convention) > LUNA_VAULT_PATH env > default ~/Documents/luna."
echo "  This vault's name for BY-NAME routing: $(basename "$REPO_ROOT")"
echo "  Full guide: docs/luna/end-session-wiki.md"
echo ""
echo "Open the vault folder in Obsidian to start using it."
